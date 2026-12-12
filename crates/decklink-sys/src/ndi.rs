//! Safe Rust over the NDI runtime the operator installs. NDI's licence lets an open-source project
//! carry its headers but ties shipping its library to NDI's own terms, so LivePresenter never
//! bundles it: it loads `libndi` from where NDI's installers put it, through the few C functions
//! sending video needs, each declared here as NDI's SDK headers declare it.

use std::ffi::{CString, OsStr, c_char, c_void};
use std::path::{Path, PathBuf};
use std::ptr::NonNull;
use std::sync::Arc;

use libloading::Library;

use crate::{LoadError, trusted_path};

/// Where NDI says to send people for its runtime, and the page an app must link to near where NDI
/// is chosen.
pub const RUNTIME_DOWNLOAD: &str = "https://ndi.link/NDIRedistV6Apple";
pub const ABOUT_LINK: &str = "https://ndi.video";
pub const TRADEMARK: &str = "NDI® is a registered trademark of Vizrt NDI AB";
/// The largest frame a sender takes: 8K DCI, as for DeckLink.
const MAX_WIDTH: u32 = 8192;
const MAX_HEIGHT: u32 = 4320;
const MAX_NAME_BYTES: usize = 253;
const MAX_VERSION_BYTES: usize = 128;
const PROGRESSIVE: i32 = 1;
const SYNTHESIZE_TIMECODE: i64 = i64::MAX;
/// The most sources a list takes, so a runtime claiming millions can't run the engine off.
const MAX_SOURCES: usize = 256;
const COLOR_BGRX_BGRA: i32 = 0;
const BANDWIDTH_HIGHEST: i32 = 100;
const FRAME_VIDEO: i32 = 1;
const FRAME_ERROR: i32 = 4;

const fn fourcc(code: [u8; 4]) -> u32 {
    u32::from_le_bytes(code)
}

type InitializeFn = unsafe extern "C" fn() -> bool;
type DestroyFn = unsafe extern "C" fn();
type VersionFn = unsafe extern "C" fn() -> *const c_char;
type SendCreateFn = unsafe extern "C" fn(*const RawSendCreate) -> *mut c_void;
type SendDestroyFn = unsafe extern "C" fn(*mut c_void);
type SendVideoFn = unsafe extern "C" fn(*mut c_void, *const RawVideoFrame);
type SendAudioFn = unsafe extern "C" fn(*mut c_void, *const RawAudioFrame);
type ConnectionsFn = unsafe extern "C" fn(*mut c_void, u32) -> i32;
type FindCreateFn = unsafe extern "C" fn(*const RawFindCreate) -> *mut c_void;
type FindDestroyFn = unsafe extern "C" fn(*mut c_void);
type FindSourcesFn = unsafe extern "C" fn(*mut c_void, *mut u32) -> *const RawSource;
type RecvCreateFn = unsafe extern "C" fn(*const RawRecvCreate) -> *mut c_void;
type RecvDestroyFn = unsafe extern "C" fn(*mut c_void);
type RecvCaptureFn =
    unsafe extern "C" fn(*mut c_void, *mut RawVideoFrame, *mut c_void, *mut c_void, u32) -> i32;
type RecvFreeVideoFn = unsafe extern "C" fn(*mut c_void, *const RawVideoFrame);

/// `NDIlib_send_create_t`.
#[repr(C)]
struct RawSendCreate {
    name: *const c_char,
    groups: *const c_char,
    clock_video: bool,
    clock_audio: bool,
}

/// `NDIlib_find_create_t`.
#[repr(C)]
struct RawFindCreate {
    show_local_sources: bool,
    groups: *const c_char,
    extra_ips: *const c_char,
}

/// `NDIlib_source_t`.
#[repr(C)]
struct RawSource {
    name: *const c_char,
    url_address: *const c_char,
}

/// `NDIlib_recv_create_v3_t`.
#[repr(C)]
struct RawRecvCreate {
    source: RawSource,
    color_format: i32,
    bandwidth: i32,
    allow_video_fields: bool,
    name: *const c_char,
}

/// `NDIlib_video_frame_v2_t`.
#[repr(C)]
struct RawVideoFrame {
    xres: i32,
    yres: i32,
    fourcc: u32,
    frame_rate_n: i32,
    frame_rate_d: i32,
    picture_aspect_ratio: f32,
    frame_format_type: i32,
    timecode: i64,
    data: *const u8,
    line_stride_in_bytes: i32,
    metadata: *const c_char,
    timestamp: i64,
}

/// `NDIlib_audio_frame_v2_t`: planar 32-bit float.
#[repr(C)]
struct RawAudioFrame {
    sample_rate: i32,
    no_channels: i32,
    no_samples: i32,
    timecode: i64,
    data: *const f32,
    channel_stride_in_bytes: i32,
    metadata: *const c_char,
    timestamp: i64,
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum NdiError {
    #[error("the NDI runtime isn't installed; get it from {RUNTIME_DOWNLOAD}")]
    Missing,
    #[error("refused the NDI runtime at {path}: {why}")]
    Unsafe { path: PathBuf, why: &'static str },
    #[error("the NDI runtime at {path} can't be loaded or lacks {symbol}")]
    Broken { path: PathBuf, symbol: &'static str },
    #[error("the NDI runtime won't start on this Mac")]
    Unsupported,
    #[error("an NDI source name is 1 to {MAX_NAME_BYTES} bytes with no control characters")]
    Name,
    #[error("the NDI runtime couldn't make a sender")]
    Sender,
    #[error("the NDI runtime couldn't look for sources")]
    Finder,
    #[error("the NDI runtime couldn't make a receiver")]
    Receiver,
    #[error("the NDI source went away")]
    Lost,
    #[error("the NDI source sent a frame that isn't 8-bit BGRA within 8K")]
    Frame,
    #[error(
        "a frame of {bytes} bytes doesn't hold {width}x{height} pixels in rows {row_bytes} bytes apart"
    )]
    Short {
        bytes: usize,
        width: u32,
        height: u32,
        row_bytes: u32,
    },
}

#[derive(Debug)]
struct Runtime {
    destroy: DestroyFn,
    send_create: SendCreateFn,
    send_destroy: SendDestroyFn,
    send_video: SendVideoFn,
    send_audio: SendAudioFn,
    connections: ConnectionsFn,
    find_create: FindCreateFn,
    find_destroy: FindDestroyFn,
    find_sources: FindSourcesFn,
    recv_create: RecvCreateFn,
    recv_destroy: RecvDestroyFn,
    recv_capture: RecvCaptureFn,
    recv_free_video: RecvFreeVideoFn,
    _library: Library,
}

impl Drop for Runtime {
    fn drop(&mut self) {
        call_plain(self.destroy);
    }
}

/// A loaded, started NDI runtime. Senders keep it alive, so it stops only after the last one.
#[derive(Debug, Clone)]
pub struct Ndi {
    runtime: Arc<Runtime>,
    path: PathBuf,
    version: String,
}

impl Ndi {
    /// Where NDI's installers put the runtime, the folder NDI's own variable names first.
    #[must_use]
    pub fn installed_paths() -> Vec<PathBuf> {
        let name = libloading::library_filename("ndi");
        let named = ["NDI_RUNTIME_DIR_V6", "NDI_RUNTIME_DIR_V5"]
            .into_iter()
            .filter_map(std::env::var_os)
            .filter(|dir| !dir.is_empty())
            .map(|dir| PathBuf::from(dir).join(&name));
        named
            .chain([
                PathBuf::from("/usr/local/lib").join(&name),
                PathBuf::from("/Library/NDI SDK for Apple/lib/macOS").join(&name),
            ])
            .collect()
    }

    /// Loads and starts the first runtime of `paths` that is there.
    pub fn find(paths: &[PathBuf]) -> Result<Self, NdiError> {
        for path in paths {
            match Self::load(path) {
                Err(NdiError::Missing) => {}
                found => return found,
            }
        }
        Err(NdiError::Missing)
    }

    pub fn load(path: &Path) -> Result<Self, NdiError> {
        let mac = crate::mac_only().map_err(|why| NdiError::Unsafe {
            path: path.to_path_buf(),
            why,
        })?;
        let real = trusted_path(path).map_err(|error| match error {
            LoadError::Unsafe { why, .. } => NdiError::Unsafe {
                path: path.to_path_buf(),
                why,
            },
            _ => NdiError::Missing,
        })?;
        let library = open(&real, mac).ok_or_else(|| NdiError::Broken {
            path: real.clone(),
            symbol: "a library",
        })?;
        let initialize: InitializeFn = symbol(&library, &real, "NDIlib_initialize")?;
        let version: VersionFn = symbol(&library, &real, "NDIlib_version")?;
        let destroy: DestroyFn = symbol(&library, &real, "NDIlib_destroy")?;
        let send_create: SendCreateFn = symbol(&library, &real, "NDIlib_send_create")?;
        let send_destroy: SendDestroyFn = symbol(&library, &real, "NDIlib_send_destroy")?;
        let send_video: SendVideoFn = symbol(&library, &real, "NDIlib_send_send_video_v2")?;
        let send_audio: SendAudioFn = symbol(&library, &real, "NDIlib_send_send_audio_v2")?;
        let connections: ConnectionsFn = symbol(&library, &real, "NDIlib_send_get_no_connections")?;
        let find_create: FindCreateFn = symbol(&library, &real, "NDIlib_find_create_v2")?;
        let find_destroy: FindDestroyFn = symbol(&library, &real, "NDIlib_find_destroy")?;
        let find_sources: FindSourcesFn =
            symbol(&library, &real, "NDIlib_find_get_current_sources")?;
        let recv_create: RecvCreateFn = symbol(&library, &real, "NDIlib_recv_create_v3")?;
        let recv_destroy: RecvDestroyFn = symbol(&library, &real, "NDIlib_recv_destroy")?;
        let recv_capture: RecvCaptureFn = symbol(&library, &real, "NDIlib_recv_capture_v2")?;
        let recv_free_video: RecvFreeVideoFn =
            symbol(&library, &real, "NDIlib_recv_free_video_v2")?;
        if !call_initialize(initialize) {
            return Err(NdiError::Unsupported);
        }
        Ok(Self {
            version: read_version(version),
            runtime: Arc::new(Runtime {
                destroy,
                send_create,
                send_destroy,
                send_video,
                send_audio,
                connections,
                find_create,
                find_destroy,
                find_sources,
                recv_create,
                recv_destroy,
                recv_capture,
                recv_free_video,
                _library: library,
            }),
            path: real,
        })
    }

    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// The runtime's own description of its version, as printable text.
    #[must_use]
    pub fn version(&self) -> &str {
        &self.version
    }

    /// A sender that other machines on the network see as an NDI source called `name`.
    pub fn sender(&self, name: &str) -> Result<Sender, NdiError> {
        if name.is_empty() || name.len() > MAX_NAME_BYTES || name.chars().any(char::is_control) {
            return Err(NdiError::Name);
        }
        let name = CString::new(name).map_err(|_| NdiError::Name)?;
        let create = RawSendCreate {
            name: name.as_ptr(),
            groups: std::ptr::null(),
            clock_video: false,
            clock_audio: false,
        };
        let instance = call_send_create(self.runtime.send_create, &create);
        NonNull::new(instance)
            .map(|instance| Sender {
                runtime: Arc::clone(&self.runtime),
                instance,
                planar: Vec::new(),
            })
            .ok_or(NdiError::Sender)
    }
}

impl Ndi {
    /// Starts looking for NDI sources on the network, this Mac's own included. It finds them over
    /// the next second or so, so make one early and keep it.
    pub fn finder(&self) -> Result<Finder, NdiError> {
        let create = RawFindCreate {
            show_local_sources: true,
            groups: std::ptr::null(),
            extra_ips: std::ptr::null(),
        };
        let instance = call_find_create(self.runtime.find_create, &create);
        NonNull::new(instance)
            .map(|instance| Finder {
                runtime: Arc::clone(&self.runtime),
                instance,
            })
            .ok_or(NdiError::Finder)
    }

    /// A receiver taking the source called `name` as 8-bit BGRA frames.
    pub fn receiver(&self, name: &str) -> Result<Receiver, NdiError> {
        if name.is_empty() || name.len() > MAX_NAME_BYTES || name.chars().any(char::is_control) {
            return Err(NdiError::Name);
        }
        let name = CString::new(name).map_err(|_| NdiError::Name)?;
        let create = RawRecvCreate {
            source: RawSource {
                name: name.as_ptr(),
                url_address: std::ptr::null(),
            },
            color_format: COLOR_BGRX_BGRA,
            bandwidth: BANDWIDTH_HIGHEST,
            allow_video_fields: false,
            name: std::ptr::null(),
        };
        let instance = call_recv_create(self.runtime.recv_create, &create);
        NonNull::new(instance)
            .map(|instance| Receiver {
                runtime: Arc::clone(&self.runtime),
                instance,
            })
            .ok_or(NdiError::Receiver)
    }
}

/// Looks for NDI sources until dropped.
#[derive(Debug)]
pub struct Finder {
    runtime: Arc<Runtime>,
    instance: NonNull<c_void>,
}

// SAFETY: NDI's finder calls may come from any thread; Finder takes `&mut self` for the one call
// whose list the next call frees, so two threads never read it at once.
#[allow(unsafe_code)]
unsafe impl Send for Finder {}

impl Finder {
    /// The names of the sources found so far, leaving out any that aren't 1 to 253 bytes of
    /// printable text.
    pub fn sources(&mut self) -> Vec<String> {
        let mut count = 0;
        let list = call_find_sources(self.runtime.find_sources, self.instance, &mut count);
        if list.is_null() {
            return Vec::new();
        }
        (0..usize::try_from(count).unwrap_or(0).min(MAX_SOURCES))
            .filter_map(|index| {
                let raw = source_name(list, index);
                if raw.is_null() {
                    return None;
                }
                let name = c_str_bounded(raw, MAX_NAME_BYTES + 1);
                let fits = !name.is_empty()
                    && name.len() <= MAX_NAME_BYTES
                    && name.trim() == name
                    && !name.contains(char::REPLACEMENT_CHARACTER)
                    && !name.chars().any(|c| c.is_control() || is_format(c));
                fits.then_some(name)
            })
            .collect()
    }
}

impl Drop for Finder {
    fn drop(&mut self) {
        call_destroy_instance(self.runtime.find_destroy, self.instance);
    }
}

/// Bidi controls and invisible format characters, which would let a source pass as another.
fn is_format(c: char) -> bool {
    matches!(c, '\u{00AD}' | '\u{061C}' | '\u{180E}' | '\u{200B}'..='\u{200F}' | '\u{202A}'..='\u{202E}' | '\u{2060}'..='\u{2069}' | '\u{FEFF}')
}

/// A frame from an NDI source: BGRA rows with no padding.
#[derive(Debug)]
pub struct Picture {
    pub bgra: Vec<u8>,
    pub width: u32,
    pub height: u32,
    /// Frames a second, as NDI gives it: numerator and denominator.
    pub rate: (u32, u32),
}

/// Takes one NDI source until dropped.
#[derive(Debug)]
pub struct Receiver {
    runtime: Arc<Runtime>,
    instance: NonNull<c_void>,
}

// SAFETY: an NDI receiver may be used from any thread, one call at a time, which `&mut self` on
// every call makes sure of.
#[allow(unsafe_code)]
unsafe impl Send for Receiver {}

impl Receiver {
    /// The next frame, waiting up to `within_ms`; None if none came.
    ///
    /// # Errors
    /// The source went away, or sent a frame that isn't 8-bit BGRA within 8K.
    pub fn capture(&mut self, within_ms: u32) -> Result<Option<Picture>, NdiError> {
        let mut frame = RawVideoFrame {
            xres: 0,
            yres: 0,
            fourcc: 0,
            frame_rate_n: 0,
            frame_rate_d: 0,
            picture_aspect_ratio: 0.0,
            frame_format_type: 0,
            timecode: 0,
            data: std::ptr::null(),
            line_stride_in_bytes: 0,
            metadata: std::ptr::null(),
            timestamp: 0,
        };
        match call_recv_capture(
            self.runtime.recv_capture,
            self.instance,
            &mut frame,
            within_ms,
        ) {
            FRAME_VIDEO => {}
            FRAME_ERROR => return Err(NdiError::Lost),
            _ => return Ok(None),
        }
        let picture = copy_picture(&frame);
        call_recv_free_video(self.runtime.recv_free_video, self.instance, &frame);
        picture.map(Some)
    }
}

impl Drop for Receiver {
    fn drop(&mut self) {
        call_destroy_instance(self.runtime.recv_destroy, self.instance);
    }
}

fn copy_picture(frame: &RawVideoFrame) -> Result<Picture, NdiError> {
    let (Ok(width), Ok(height), Ok(stride)) = (
        u32::try_from(frame.xres),
        u32::try_from(frame.yres),
        usize::try_from(frame.line_stride_in_bytes),
    ) else {
        return Err(NdiError::Frame);
    };
    let bgra = [fourcc(*b"BGRA"), fourcc(*b"BGRX")].contains(&frame.fourcc);
    let row = usize::try_from(width).map_err(|_| NdiError::Frame)? * 4;
    let rows = usize::try_from(height).map_err(|_| NdiError::Frame)?;
    if !bgra
        || frame.data.is_null()
        || !(1..=MAX_WIDTH).contains(&width)
        || !(1..=MAX_HEIGHT).contains(&height)
        || stride < row
    {
        return Err(NdiError::Frame);
    }
    let mut out = Vec::with_capacity(row * rows);
    for line in 0..rows {
        out.extend_from_slice(frame_row(frame, line * stride, row));
    }
    if frame.fourcc == fourcc(*b"BGRX") {
        out.iter_mut()
            .skip(3)
            .step_by(4)
            .for_each(|alpha| *alpha = 255);
    }
    let rate = (
        u32::try_from(frame.frame_rate_n).unwrap_or(0),
        u32::try_from(frame.frame_rate_d).unwrap_or(0),
    );
    Ok(Picture {
        bgra: out,
        width,
        height,
        rate,
    })
}

/// One NDI source on the network. Dropping it takes the source away.
#[derive(Debug)]
pub struct Sender {
    runtime: Arc<Runtime>,
    instance: NonNull<c_void>,
    planar: Vec<f32>,
}

impl Sender {
    /// Sends a frame of 8-bit BGRA. With `alpha`, receivers key by its alpha; without, they take
    /// every pixel as opaque.
    pub fn send(
        &mut self,
        bgra: &[u8],
        width: u32,
        height: u32,
        row_bytes: u32,
        alpha: bool,
    ) -> Result<(), NdiError> {
        let short = || NdiError::Short {
            bytes: bgra.len(),
            width,
            height,
            row_bytes,
        };
        let holds = (1..=MAX_WIDTH).contains(&width)
            && (1..=MAX_HEIGHT).contains(&height)
            && width.checked_mul(4).is_some_and(|row| row <= row_bytes)
            && usize::try_from(row_bytes)
                .ok()
                .zip(usize::try_from(height).ok())
                .and_then(|(row, rows)| row.checked_mul(rows))
                .is_some_and(|needed| needed <= bgra.len());
        let (Ok(xres), Ok(yres), Ok(stride), true) = (
            i32::try_from(width),
            i32::try_from(height),
            i32::try_from(row_bytes),
            holds,
        ) else {
            return Err(short());
        };
        let aspect = f32::from(u16::try_from(width).unwrap_or(1))
            / f32::from(u16::try_from(height).unwrap_or(1));
        let frame = RawVideoFrame {
            xres,
            yres,
            fourcc: fourcc(if alpha { *b"BGRA" } else { *b"BGRX" }),
            frame_rate_n: 30_000,
            frame_rate_d: 1_001,
            picture_aspect_ratio: aspect,
            frame_format_type: PROGRESSIVE,
            timecode: SYNTHESIZE_TIMECODE,
            data: bgra.as_ptr(),
            line_stride_in_bytes: stride,
            metadata: std::ptr::null(),
            timestamp: 0,
        };
        call_send_video(self.runtime.send_video, self.instance, &frame);
        Ok(())
    }

    /// Sends interleaved stereo `f32` sound at `rate`, a whole number of frames.
    pub fn send_sound(&mut self, stereo: &[f32], rate: u32) {
        let frames = stereo.len() / 2;
        let (Ok(samples), Ok(rate), Ok(stride)) = (
            i32::try_from(frames),
            i32::try_from(rate),
            i32::try_from(frames * 4),
        ) else {
            return;
        };
        if frames == 0 {
            return;
        }
        self.planar.clear();
        self.planar.extend(stereo.iter().step_by(2));
        self.planar.extend(stereo.iter().skip(1).step_by(2));
        let frame = RawAudioFrame {
            sample_rate: rate,
            no_channels: 2,
            no_samples: samples,
            timecode: SYNTHESIZE_TIMECODE,
            data: self.planar.as_ptr(),
            channel_stride_in_bytes: stride,
            metadata: std::ptr::null(),
            timestamp: 0,
        };
        call_send_audio(self.runtime.send_audio, self.instance, &frame);
    }

    /// How many receivers take this source now.
    pub fn connections(&mut self) -> u32 {
        u32::try_from(call_connections(self.runtime.connections, self.instance)).unwrap_or(0)
    }
}

impl Drop for Sender {
    fn drop(&mut self) {
        call_send_destroy(self.runtime.send_destroy, self.instance);
    }
}

fn read_version(function: VersionFn) -> String {
    let raw = call_version(function);
    if raw.is_null() {
        return "unknown".into();
    }
    let text = c_str_bounded(raw, MAX_VERSION_BYTES * 2);
    let printable: String = text
        .chars()
        .filter(|c| c.is_ascii_graphic() || *c == ' ')
        .take(MAX_VERSION_BYTES)
        .collect();
    if printable.trim().is_empty() {
        "unknown".into()
    } else {
        printable.trim().to_owned()
    }
}

#[allow(unsafe_code)]
fn open(path: &Path, _mac: crate::MacOnly) -> Option<Library> {
    // SAFETY: loading runs the library's initialisers. The path is where NDI's installer put its
    // runtime, or one the operator named, and trusted_path refused it if others could change it.
    unsafe { Library::new(OsStr::new(path)) }.ok()
}

#[allow(unsafe_code)]
fn symbol<T: Copy + 'static>(
    library: &Library,
    path: &Path,
    name: &'static str,
) -> Result<T, NdiError> {
    // SAFETY: T is the exact signature NDI's Processing.NDI.*.h headers declare for `name`, and the
    // pointer copied out is used only while the Runtime that owns `library` is alive.
    let found = unsafe { library.get::<T>(name.as_bytes()) };
    found.map(|symbol| *symbol).map_err(|_| NdiError::Broken {
        path: path.to_path_buf(),
        symbol: name,
    })
}

#[allow(unsafe_code)]
fn call_initialize(function: InitializeFn) -> bool {
    // SAFETY: NDIlib_initialize takes nothing and returns whether the CPU can run NDI.
    unsafe { function() }
}

#[allow(unsafe_code)]
fn call_plain(function: DestroyFn) {
    // SAFETY: NDIlib_destroy takes nothing; it runs once, after every sender has been destroyed.
    unsafe { function() }
}

#[allow(unsafe_code)]
fn call_version(function: VersionFn) -> *const c_char {
    // SAFETY: NDIlib_version takes nothing and returns a static string or null.
    unsafe { function() }
}

/// Reads at most a few hundred bytes of a C string the runtime owns, so one with no end can't
/// run the engine off into memory.
fn c_str_bounded(raw: *const c_char, limit: usize) -> String {
    let mut bytes = Vec::new();
    for offset in 0..limit {
        let byte = read_byte(raw, offset);
        if byte == 0 {
            break;
        }
        bytes.push(byte);
    }
    String::from_utf8_lossy(&bytes).into_owned()
}

#[allow(unsafe_code)]
fn read_byte(raw: *const c_char, offset: usize) -> u8 {
    let at = raw.wrapping_add(offset);
    // SAFETY: `raw` is a non-null string the runtime owns and keeps while the caller reads it:
    // NDIlib_version's, or a source name from NDIlib_find_get_current_sources. c_str_bounded stops
    // at its terminator, so `at` never passes the end of it.
    let byte = unsafe { at.read() };
    u8::from_ne_bytes(byte.to_ne_bytes())
}

#[allow(unsafe_code)]
fn call_send_create(function: SendCreateFn, create: &RawSendCreate) -> *mut c_void {
    // SAFETY: `create` is a live NDIlib_send_create_t whose name is a CString the caller holds
    // until this returns; the runtime copies the name.
    unsafe { function(create) }
}

#[allow(unsafe_code)]
fn call_send_destroy(function: SendDestroyFn, instance: NonNull<c_void>) {
    // SAFETY: `instance` came from NDIlib_send_create and is destroyed once, by Sender's drop.
    unsafe { function(instance.as_ptr()) }
}

#[allow(unsafe_code)]
fn call_send_audio(function: SendAudioFn, instance: NonNull<c_void>, frame: &RawAudioFrame) {
    // SAFETY: Sender::send_sound filled `planar` with no_samples floats per channel, two channels
    // channel_stride bytes apart, and NDIlib_send_send_audio_v2 is done with them when it returns.
    unsafe { function(instance.as_ptr(), frame) }
}

#[allow(unsafe_code)]
fn call_send_video(function: SendVideoFn, instance: NonNull<c_void>, frame: &RawVideoFrame) {
    // SAFETY: Sender::send checked the frame's data holds yres rows of line_stride bytes, and
    // NDIlib_send_send_video_v2 is the synchronous send, done with the data when it returns.
    unsafe { function(instance.as_ptr(), frame) }
}

#[allow(unsafe_code)]
fn call_connections(function: ConnectionsFn, instance: NonNull<c_void>) -> i32 {
    // SAFETY: `instance` is a live sender; a timeout of 0 makes the call return at once.
    unsafe { function(instance.as_ptr(), 0) }
}

#[allow(unsafe_code)]
fn call_find_create(function: FindCreateFn, create: &RawFindCreate) -> *mut c_void {
    // SAFETY: `create` is a live NDIlib_find_create_t with null groups and addresses.
    unsafe { function(create) }
}

#[allow(unsafe_code)]
fn call_find_sources(
    function: FindSourcesFn,
    instance: NonNull<c_void>,
    count: &mut u32,
) -> *const RawSource {
    // SAFETY: `instance` is a live finder; the list it returns stays valid until the next call on
    // it, and Finder::sources copies the names out before returning.
    unsafe { function(instance.as_ptr(), count) }
}

#[allow(unsafe_code)]
fn source_name(list: *const RawSource, index: usize) -> *const c_char {
    let at = list.wrapping_add(index);
    // SAFETY: `list` holds the count NDIlib_find_get_current_sources gave, and `index` is below it.
    unsafe { (*at).name }
}

#[allow(unsafe_code)]
fn call_destroy_instance(function: unsafe extern "C" fn(*mut c_void), instance: NonNull<c_void>) {
    // SAFETY: `instance` came from the matching create call and is destroyed once, by its drop.
    unsafe { function(instance.as_ptr()) }
}

#[allow(unsafe_code)]
fn call_recv_create(function: RecvCreateFn, create: &RawRecvCreate) -> *mut c_void {
    // SAFETY: `create` is a live NDIlib_recv_create_v3_t whose source name is a CString the caller
    // holds until this returns; the runtime copies it.
    unsafe { function(create) }
}

#[allow(unsafe_code)]
fn call_recv_capture(
    function: RecvCaptureFn,
    instance: NonNull<c_void>,
    frame: &mut RawVideoFrame,
    within_ms: u32,
) -> i32 {
    // SAFETY: `instance` is a live receiver and `frame` a frame it may fill; null audio and
    // metadata frames tell it to skip those.
    unsafe {
        function(
            instance.as_ptr(),
            frame,
            std::ptr::null_mut(),
            std::ptr::null_mut(),
            within_ms,
        )
    }
}

#[allow(unsafe_code)]
fn call_recv_free_video(
    function: RecvFreeVideoFn,
    instance: NonNull<c_void>,
    frame: &RawVideoFrame,
) {
    // SAFETY: `frame` was filled by NDIlib_recv_capture_v2 on `instance` and is freed once.
    unsafe { function(instance.as_ptr(), frame) }
}

#[allow(unsafe_code)]
fn frame_row(frame: &RawVideoFrame, start: usize, len: usize) -> &[u8] {
    let at = frame.data.wrapping_add(start);
    // SAFETY: copy_picture checked the frame has yres rows of line_stride bytes, each holding
    // xres BGRA pixels, so start..start+len lies inside the frame the runtime keeps until it's
    // freed, which happens only after the copy.
    unsafe { std::slice::from_raw_parts(at, len) }
}
