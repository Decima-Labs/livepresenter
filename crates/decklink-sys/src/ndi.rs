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

const fn fourcc(code: [u8; 4]) -> u32 {
    u32::from_le_bytes(code)
}

type InitializeFn = unsafe extern "C" fn() -> bool;
type DestroyFn = unsafe extern "C" fn();
type VersionFn = unsafe extern "C" fn() -> *const c_char;
type SendCreateFn = unsafe extern "C" fn(*const RawSendCreate) -> *mut c_void;
type SendDestroyFn = unsafe extern "C" fn(*mut c_void);
type SendVideoFn = unsafe extern "C" fn(*mut c_void, *const RawVideoFrame);
type ConnectionsFn = unsafe extern "C" fn(*mut c_void, u32) -> i32;

/// `NDIlib_send_create_t`.
#[repr(C)]
struct RawSendCreate {
    name: *const c_char,
    groups: *const c_char,
    clock_video: bool,
    clock_audio: bool,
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
    connections: ConnectionsFn,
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
        let real = trusted_path(path).map_err(|error| match error {
            LoadError::Unsafe { why, .. } => NdiError::Unsafe {
                path: path.to_path_buf(),
                why,
            },
            _ => NdiError::Missing,
        })?;
        let library = open(&real).ok_or_else(|| NdiError::Broken {
            path: real.clone(),
            symbol: "a library",
        })?;
        let initialize: InitializeFn = symbol(&library, &real, "NDIlib_initialize")?;
        let version: VersionFn = symbol(&library, &real, "NDIlib_version")?;
        let destroy: DestroyFn = symbol(&library, &real, "NDIlib_destroy")?;
        let send_create: SendCreateFn = symbol(&library, &real, "NDIlib_send_create")?;
        let send_destroy: SendDestroyFn = symbol(&library, &real, "NDIlib_send_destroy")?;
        let send_video: SendVideoFn = symbol(&library, &real, "NDIlib_send_send_video_v2")?;
        let connections: ConnectionsFn = symbol(&library, &real, "NDIlib_send_get_no_connections")?;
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
                connections,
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
            })
            .ok_or(NdiError::Sender)
    }
}

/// One NDI source on the network. Dropping it takes the source away.
#[derive(Debug)]
pub struct Sender {
    runtime: Arc<Runtime>,
    instance: NonNull<c_void>,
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
    let text = c_str_bounded(raw);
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
fn open(path: &Path) -> Option<Library> {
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
fn c_str_bounded(raw: *const c_char) -> String {
    let mut bytes = Vec::new();
    for offset in 0..MAX_VERSION_BYTES * 2 {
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
    // SAFETY: `raw` is NDIlib_version's non-null static string, and c_str_bounded stops at its
    // terminator, so `at` never passes the end of it.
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
