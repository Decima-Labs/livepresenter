#![deny(unsafe_code)]
//! Safe Rust over the DeckLink shim, the narrow C ABI in `shim/livepresenter_decklink.h`. The
//! shim is loaded at run time, so the engine starts on a machine without Desktop Video. Every
//! `unsafe` block carries a `SAFETY:` line and its own `#[allow(unsafe_code)]`.

use std::ffi::OsStr;
#[cfg(unix)]
use std::io::Write;
#[cfg(unix)]
use std::os::unix::fs::{OpenOptionsExt, PermissionsExt};
use std::path::{Path, PathBuf};
use std::time::Duration;

use libloading::Library;

mod host;
pub mod ndi;
#[cfg(target_os = "macos")]
pub mod photo;
#[cfg(not(target_os = "macos"))]
#[path = "photo_elsewhere.rs"]
pub mod photo;
#[cfg(target_os = "macos")]
mod signer;
#[cfg(not(target_os = "macos"))]
#[path = "signer_elsewhere.rs"]
mod signer;

use host::Op;
pub use host::{Crash, HOST_FLAG, requested, serve};

pub const ABI_VERSION: u32 = 6;
pub const MAX_ENDPOINTS: u32 = 256;
pub const MAX_MODES: u32 = 256;
pub const MAX_PROFILES: u32 = 16;
const NAME_BYTES: usize = 128;
const OK: i32 = 0;
const ERR_NO_DRIVER: i32 = -1;
const ERR_OUT_OF_RANGE: i32 = -2;
const ERR_UNSUPPORTED: i32 = -4;
const MODE_INTERLACED: u32 = 1;
/// 8K DCI, the largest frame any DeckLink card outputs.
const MAX_WIDTH: u32 = 8192;
const MAX_HEIGHT: u32 = 4320;
const MAX_FRAMES_PER_SECOND: i64 = 240;

#[repr(C)]
struct RawEndpoint {
    model_name: [u8; NAME_BYTES],
    display_name: [u8; NAME_BYTES],
    persistent_id: u64,
    group_id: u64,
    sub_device_index: u32,
    sub_device_count: u32,
    output_connections: u32,
    duplex: u32,
    keying: u32,
}

impl RawEndpoint {
    const fn zeroed() -> Self {
        Self {
            model_name: [0; NAME_BYTES],
            display_name: [0; NAME_BYTES],
            persistent_id: 0,
            group_id: 0,
            sub_device_index: 0,
            sub_device_count: 0,
            output_connections: 0,
            duplex: 0,
            keying: 0,
        }
    }
}

#[repr(C)]
struct RawMode {
    name: [u8; NAME_BYTES],
    display_mode: u32,
    width: u32,
    height: u32,
    flags: u32,
    frame_duration: i64,
    time_scale: i64,
    connections: u32,
    pixel_formats: u32,
}

impl RawMode {
    const fn zeroed() -> Self {
        Self {
            name: [0; NAME_BYTES],
            display_mode: 0,
            width: 0,
            height: 0,
            flags: 0,
            frame_duration: 0,
            time_scale: 0,
            connections: 0,
            pixel_formats: 0,
        }
    }
}

#[repr(C)]
#[derive(Default)]
struct RawProfile {
    profile_id: u32,
    active: u32,
}

#[repr(C)]
#[derive(Default)]
struct RawHealth {
    reference: u32,
    reference_mode: u32,
    completed: u64,
    late: u64,
    dropped: u64,
}

type AbiVersionFn = unsafe extern "C" fn() -> u32;
type CountFn = unsafe extern "C" fn() -> i32;
type GetFn = unsafe extern "C" fn(u32, *mut RawEndpoint) -> i32;
type ModeCountFn = unsafe extern "C" fn(u64) -> i32;
type ModeGetFn = unsafe extern "C" fn(u32, *mut RawMode) -> i32;
type StartFn = unsafe extern "C" fn(u64, u32, u32, u32, u32) -> i32;
type FrameFn = unsafe extern "C" fn(u64, *const u8, u32, u32, u32) -> i32;
type StopFn = unsafe extern "C" fn(u64) -> i32;
type SoundFn = unsafe extern "C" fn(u64, *const f32, u32) -> i32;
type ProfileCountFn = unsafe extern "C" fn(u64) -> i32;
type ProfileGetFn = unsafe extern "C" fn(u32, *mut RawProfile) -> i32;
type ActivateFn = unsafe extern "C" fn(u64, u32) -> i32;
type HealthFn = unsafe extern "C" fn(u64, *mut RawHealth) -> i32;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Connection {
    Sdi,
    Hdmi,
    OpticalSdi,
    Component,
    Composite,
    SVideo,
}

impl Connection {
    const ALL: [Self; 6] = [
        Self::Sdi,
        Self::Hdmi,
        Self::OpticalSdi,
        Self::Component,
        Self::Composite,
        Self::SVideo,
    ];

    const fn bit(self) -> u32 {
        match self {
            Self::Sdi => 1,
            Self::Hdmi => 1 << 1,
            Self::OpticalSdi => 1 << 2,
            Self::Component => 1 << 3,
            Self::Composite => 1 << 4,
            Self::SVideo => 1 << 5,
        }
    }
}

/// The pixel formats a card sends down the wire; the engine always hands the shim 8-bit BGRA,
/// which the shim converts.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum PixelFormat {
    Yuv8,
    Yuv10,
    Bgra8,
    Rgb10,
}

impl PixelFormat {
    const ALL: [Self; 4] = [Self::Yuv8, Self::Yuv10, Self::Bgra8, Self::Rgb10];

    const fn bit(self) -> u32 {
        match self {
            Self::Yuv8 => 1,
            Self::Yuv10 => 1 << 1,
            Self::Bgra8 => 1 << 2,
            Self::Rgb10 => 1 << 3,
        }
    }
}

/// How an output can key a frame's alpha: over the card's own input, or as a fill and a key on two
/// outputs for a switcher downstream.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Keying {
    Internal,
    External,
}

impl Keying {
    const ALL: [Self; 2] = [Self::Internal, Self::External];

    const fn bit(self) -> u32 {
        match self {
            Self::Internal => 1,
            Self::External => 1 << 1,
        }
    }
}

/// A display mode an output can send, in the connections and pixel formats it can send it in.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Mode {
    /// The four-letter `BMDDisplayMode` code, such as `Hp59`.
    pub code: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub interlaced: bool,
    pub frame_duration: i64,
    pub time_scale: i64,
    pub connections: Vec<Connection>,
    pub formats: Vec<PixelFormat>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Duplex {
    Inactive,
    Half,
    Full,
    Simplex,
}

/// How a card splits into sub-devices, each full or half duplex.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Profile {
    OneFull,
    OneHalf,
    TwoFull,
    TwoHalf,
    FourHalf,
}

impl Profile {
    pub const ALL: [Self; 5] = [
        Self::OneFull,
        Self::OneHalf,
        Self::TwoFull,
        Self::TwoHalf,
        Self::FourHalf,
    ];

    const fn code(self) -> u32 {
        u32::from_be_bytes(match self {
            Self::OneFull => *b"1dfd",
            Self::OneHalf => *b"1dhd",
            Self::TwoFull => *b"2dfd",
            Self::TwoHalf => *b"2dhd",
            Self::FourHalf => *b"4dhd",
        })
    }

    /// How many sub-devices the card has under this profile.
    #[must_use]
    pub const fn outputs(self) -> u32 {
        match self {
            Self::OneFull | Self::OneHalf => 1,
            Self::TwoFull | Self::TwoHalf => 2,
            Self::FourHalf => 4,
        }
    }

    #[must_use]
    pub const fn duplex(self) -> Duplex {
        match self {
            Self::OneFull | Self::TwoFull => Duplex::Full,
            Self::OneHalf | Self::TwoHalf | Self::FourHalf => Duplex::Half,
        }
    }
}

/// Whether a card's reference input (genlock) has a signal and the output is locked to it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reference {
    /// The card has no reference input.
    Unsupported,
    /// No signal on the reference input; the output free-runs.
    None,
    /// A signal the output isn't locked to.
    Unlocked,
    /// Locked to a signal in this four-letter display mode, when the card says which.
    Locked(Option<String>),
}

/// How a running output is doing since it started.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Health {
    pub reference: Reference,
    pub completed: u64,
    /// `None` when the card can't say.
    pub late: Option<u64>,
    /// `None` when the card can't say.
    pub dropped: Option<u64>,
}

/// A profile a card offers, and whether it is the one in use.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct CardProfile {
    pub profile: Profile,
    pub active: bool,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Endpoint {
    pub model: String,
    pub display_name: String,
    pub persistent_id: u64,
    pub group_id: u64,
    pub sub_device_index: u32,
    pub sub_device_count: u32,
    pub connections: Vec<Connection>,
    pub duplex: Duplex,
    pub keying: Vec<Keying>,
}

#[derive(Debug, thiserror::Error)]
pub enum LoadError {
    #[error("no DeckLink shim at {0}")]
    Missing(PathBuf),
    #[error("refused the DeckLink shim at {path}: {why}")]
    Unsafe { path: PathBuf, why: &'static str },
    #[error("couldn't load the DeckLink shim at {path}: {source}")]
    Open {
        path: PathBuf,
        source: libloading::Error,
    },
    #[error("the DeckLink shim at {path} has no {symbol}: {source}")]
    Symbol {
        path: PathBuf,
        symbol: &'static str,
        source: libloading::Error,
    },
    #[error(
        "the DeckLink shim at {path} speaks ABI version {found}, but this engine needs {ABI_VERSION}; install the shim that came with this release"
    )]
    Abi { path: PathBuf, found: u32 },
    #[error("the DeckLink host for the shim at {path} {why}")]
    Host { path: PathBuf, why: String },
    #[error("{0}")]
    Child(String),
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum EnumerateError {
    #[error("{0}")]
    Crashed(Crash),
    #[error("Blackmagic Desktop Video isn't installed; install it to use DeckLink cards")]
    NoDriver,
    #[error("the DeckLink shim claimed {0} devices, more than any machine holds")]
    TooMany(i32),
    #[error("the DeckLink shim failed with code {0}")]
    Failed(i32),
    #[error("the DeckLink shim's endpoint {index} is malformed: {why}")]
    Malformed { index: u32, why: String },
    #[error("the DeckLink shim claimed {0} display modes for one output, more than any card has")]
    TooManyModes(i32),
    #[error("the DeckLink shim's display mode {index} of output {output:016x} is malformed: {why}")]
    MalformedMode {
        output: u64,
        index: u32,
        why: String,
    },
    #[error("the DeckLink shim claimed {0} profiles for one card, more than any card has")]
    TooManyProfiles(i32),
    #[error("the DeckLink shim's profile {index} of card {card:016x} is malformed: {why}")]
    MalformedProfile { card: u64, index: u32, why: String },
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum OutputError {
    #[error("{0}")]
    Crashed(Crash),
    #[error("the DeckLink output isn't there now")]
    Gone,
    #[error("the DeckLink output can't send that connection, mode and pixel format")]
    Unsupported,
    #[error(
        "a frame of {bytes} bytes doesn't hold {width}x{height} pixels in rows {row_bytes} bytes apart"
    )]
    Short {
        bytes: usize,
        width: u32,
        height: u32,
        row_bytes: u32,
    },
    #[error("the DeckLink shim failed with code {0}")]
    Failed(i32),
    #[error("the DeckLink shim's health of the output is malformed: {0}")]
    MalformedHealth(String),
}

#[derive(Debug)]
pub struct Shim {
    path: PathBuf,
    calls: Calls,
}

#[derive(Debug)]
enum Calls {
    Here(Box<Here>),
    Host(host::Host),
}

/// The shim's functions, loaded into this process.
#[derive(Debug)]
struct Here {
    count: CountFn,
    get: GetFn,
    mode_count: ModeCountFn,
    mode_get: ModeGetFn,
    start: StartFn,
    frame: FrameFn,
    stop: StopFn,
    sound: SoundFn,
    profile_count: ProfileCountFn,
    profile_get: ProfileGetFn,
    activate: ActivateFn,
    health: HealthFn,
    _library: Library,
}

impl Shim {
    /// Where a release keeps the shim: beside the running program.
    #[must_use]
    pub fn bundled_path() -> Option<PathBuf> {
        let program = std::env::current_exe().ok()?;
        Some(
            program
                .parent()?
                .join(libloading::library_filename("livepresenter_decklink")),
        )
    }

    /// Loads the shim into a child process, so a driver that crashes can't take this one down.
    pub fn load_isolated(path: &Path) -> Result<Self, LoadError> {
        let mac = mac_only().map_err(|why| LoadError::Unsafe {
            path: path.to_path_buf(),
            why,
        })?;
        let real = checked(path, mac)?;
        Ok(Self {
            calls: Calls::Host(host::Host::start(&real)?),
            path: real,
        })
    }

    /// Loads the shim into this process.
    pub fn load(path: &Path) -> Result<Self, LoadError> {
        let (library, real) = open_verified(path)?;
        let path = real.as_path();
        let abi_version: AbiVersionFn = symbol(&library, path, "lp_dl_abi_version")?;
        let found = call_abi_version(abi_version);
        if found != ABI_VERSION {
            return Err(LoadError::Abi {
                path: path.to_path_buf(),
                found,
            });
        }
        let here = Here {
            count: symbol(&library, path, "lp_dl_endpoint_count")?,
            get: symbol(&library, path, "lp_dl_endpoint_get")?,
            mode_count: symbol(&library, path, "lp_dl_mode_count")?,
            mode_get: symbol(&library, path, "lp_dl_mode_get")?,
            start: symbol(&library, path, "lp_dl_output_start")?,
            frame: symbol(&library, path, "lp_dl_output_frame")?,
            stop: symbol(&library, path, "lp_dl_output_stop")?,
            sound: symbol(&library, path, "lp_dl_output_sound")?,
            profile_count: symbol(&library, path, "lp_dl_profile_count")?,
            profile_get: symbol(&library, path, "lp_dl_profile_get")?,
            activate: symbol(&library, path, "lp_dl_profile_activate")?,
            health: symbol(&library, path, "lp_dl_output_health")?,
            _library: library,
        };
        Ok(Self {
            path: real,
            calls: Calls::Here(Box::new(here)),
        })
    }

    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// How many times the driver has crashed or hung since the engine started.
    #[must_use]
    pub const fn crashes(&self) -> u32 {
        match &self.calls {
            Calls::Here(_) => 0,
            Calls::Host(host) => host.crashes(),
        }
    }

    fn call(&mut self, op: Op, args: [u64; 5], frame: &[u8]) -> Result<(i32, Vec<u8>), Crash> {
        match &mut self.calls {
            Calls::Here(here) => Ok(here.call(op, args, frame)),
            Calls::Host(host) => host.call(op, args, frame),
        }
    }

    fn count(&mut self, op: Op, of: u64) -> Result<i32, EnumerateError> {
        Ok(self.call(op, [of, 0, 0, 0, 0], &[])?.0)
    }

    /// Item `index` of the last count, or its failure code.
    fn item<T>(
        &mut self,
        op: Op,
        index: u32,
        take: fn(&[u8]) -> Option<T>,
    ) -> Result<Result<T, i32>, EnumerateError> {
        let (code, raw) = self.call(op, [u64::from(index), 0, 0, 0, 0], &[])?;
        if code != OK {
            return Ok(Err(code));
        }
        Ok(take(&raw).ok_or(code))
    }

    fn output(&mut self, op: Op, args: [u64; 5], frame: &[u8]) -> Result<(), OutputError> {
        outcome(self.call(op, args, frame)?.0)
    }

    /// Lists the endpoints present now. Takes `&mut self` because the ABI forbids two calls at
    /// once.
    pub fn endpoints(&mut self) -> Result<Vec<Endpoint>, EnumerateError> {
        let total = self.count(Op::Count, 0)?;
        let total = match u32::try_from(total) {
            Ok(total) if total <= MAX_ENDPOINTS => total,
            Ok(_) => return Err(EnumerateError::TooMany(total)),
            Err(_) if total == ERR_NO_DRIVER => return Err(EnumerateError::NoDriver),
            Err(_) => return Err(EnumerateError::Failed(total)),
        };
        let endpoints = (0..total)
            .map(|index| {
                let raw = self
                    .item(Op::Get, index, host::take_endpoint)?
                    .map_err(EnumerateError::Failed)?;
                endpoint(&raw).map_err(|why| EnumerateError::Malformed { index, why })
            })
            .collect::<Result<Vec<_>, _>>()?;
        consistent(&endpoints)?;
        Ok(endpoints)
    }

    /// The display modes `endpoint` can send, each only on connections the endpoint has.
    pub fn modes(&mut self, endpoint: &Endpoint) -> Result<Vec<Mode>, EnumerateError> {
        let output = endpoint.persistent_id;
        let total = self.count(Op::ModeCount, output)?;
        let total = match u32::try_from(total) {
            Ok(total) if total <= MAX_MODES => total,
            Ok(_) => return Err(EnumerateError::TooManyModes(total)),
            Err(_) if total == ERR_NO_DRIVER => return Err(EnumerateError::NoDriver),
            Err(_) => return Err(EnumerateError::Failed(total)),
        };
        let mut codes = std::collections::HashSet::new();
        (0..total)
            .map(|index| {
                let raw = self
                    .item(Op::ModeGet, index, host::take_mode)?
                    .map_err(EnumerateError::Failed)?;
                let malformed = |why| EnumerateError::MalformedMode { output, index, why };
                let found = mode(&raw, endpoint).map_err(malformed)?;
                if !codes.insert(raw.display_mode) {
                    return Err(malformed("another mode has its code".into()));
                }
                Ok(found)
            })
            .collect()
    }

    /// Starts `endpoint` sending `mode` (a code from [`Shim::modes`]) on `connection` in `format`,
    /// keyed by each frame's alpha when `keying` is given.
    pub fn start(
        &mut self,
        endpoint: u64,
        connection: Connection,
        mode: &str,
        format: PixelFormat,
        keying: Option<Keying>,
    ) -> Result<(), OutputError> {
        if keying.is_some() && format != PixelFormat::Bgra8 {
            return Err(OutputError::Unsupported);
        }
        let bytes: [u8; 4] = mode
            .as_bytes()
            .try_into()
            .map_err(|_| OutputError::Unsupported)?;
        let code = u32::from_be_bytes(bytes);
        let args = [
            endpoint,
            u64::from(connection.bit()),
            u64::from(code),
            u64::from(format.bit()),
            u64::from(keying.map_or(0, Keying::bit)),
        ];
        self.output(Op::Start, args, &[])
    }

    /// Shows a frame of 8-bit BGRA on a started endpoint until the next one.
    pub fn frame(
        &mut self,
        endpoint: u64,
        bgra: &[u8],
        width: u32,
        height: u32,
        row_bytes: u32,
    ) -> Result<(), OutputError> {
        let Some(shown) =
            frame_bytes(width, height, row_bytes).and_then(|needed| bgra.get(..needed))
        else {
            return Err(OutputError::Short {
                bytes: bgra.len(),
                width,
                height,
                row_bytes,
            });
        };
        let args = [
            endpoint,
            u64::from(width),
            u64::from(height),
            u64::from(row_bytes),
            0,
        ];
        self.output(Op::Frame, args, shown)
    }

    /// Plays 48 kHz stereo sound, interleaved, embedded in a started endpoint's output after what
    /// it played before.
    pub fn sound(&mut self, endpoint: u64, stereo: &[f32]) -> Result<(), OutputError> {
        let bytes: Vec<u8> = stereo
            .as_chunks::<2>()
            .0
            .iter()
            .flatten()
            .flat_map(|sample| sample.to_le_bytes())
            .collect();
        self.output(
            Op::Sound,
            [endpoint, (bytes.len() / 8) as u64, 0, 0, 0],
            &bytes,
        )
    }

    pub fn stop(&mut self, endpoint: u64) -> Result<(), OutputError> {
        self.output(Op::Stop, [endpoint, 0, 0, 0, 0], &[])
    }

    /// The profiles card `group` offers, exactly one of them active; empty when it has no choice.
    /// Card `group`'s profiles, checked against the `outputs` the card has now.
    pub fn profiles(
        &mut self,
        group: u64,
        outputs: u32,
    ) -> Result<Vec<CardProfile>, EnumerateError> {
        let total = self.count(Op::ProfileCount, group)?;
        let total = match u32::try_from(total) {
            Ok(total) if total <= MAX_PROFILES => total,
            Ok(_) => return Err(EnumerateError::TooManyProfiles(total)),
            Err(_) if total == ERR_NO_DRIVER => return Err(EnumerateError::NoDriver),
            Err(_) => return Err(EnumerateError::Failed(total)),
        };
        let mut listed: Vec<CardProfile> = Vec::new();
        for index in 0..total {
            let raw = self
                .item(Op::ProfileGet, index, host::take_profile)?
                .map_err(EnumerateError::Failed)?;
            let malformed = |why: String| EnumerateError::MalformedProfile {
                card: group,
                index,
                why,
            };
            let profile = Profile::ALL
                .into_iter()
                .find(|profile| profile.code() == raw.profile_id)
                .ok_or_else(|| {
                    malformed(format!("profile {:#010x} isn't in the ABI", raw.profile_id))
                })?;
            if raw.active > 1 {
                return Err(malformed(format!("active {} isn't 0 or 1", raw.active)));
            }
            if listed.iter().any(|seen| seen.profile == profile) {
                return Err(malformed("another profile has its id".into()));
            }
            listed.push(CardProfile {
                profile,
                active: raw.active == 1,
            });
        }
        let active = listed.iter().filter(|listed| listed.active).count();
        if !listed.is_empty() && active != 1 {
            return Err(EnumerateError::MalformedProfile {
                card: group,
                index: 0,
                why: format!("{active} of its profiles are active, not one"),
            });
        }
        if let Some((index, active)) = listed
            .iter()
            .zip(0..)
            .find_map(|(listed, index)| listed.active.then_some((index, listed.profile)))
            && active.outputs() != outputs
        {
            return Err(EnumerateError::MalformedProfile {
                card: group,
                index,
                why: format!(
                    "it is active with {} outputs, but the card has {outputs}",
                    active.outputs()
                ),
            });
        }
        Ok(listed)
    }

    /// Makes `profile` card `group`'s active profile, once the card has changed.
    pub fn activate(&mut self, group: u64, profile: Profile) -> Result<(), OutputError> {
        self.output(
            Op::Activate,
            [group, u64::from(profile.code()), 0, 0, 0],
            &[],
        )
    }

    /// How running output `endpoint` is doing: its reference and its frame counts since it started.
    pub fn health(&mut self, endpoint: u64) -> Result<Health, OutputError> {
        let (code, raw) = self.call(Op::Health, [endpoint, 0, 0, 0, 0], &[])?;
        outcome(code)?;
        let malformed = |why: String| Err(OutputError::MalformedHealth(why));
        let Some(raw) = host::take_health(&raw) else {
            return malformed("its answer is the wrong size".into());
        };
        let mode = raw.reference_mode.to_be_bytes();
        let reference = match raw.reference {
            REFERENCE_UNSUPPORTED => Reference::Unsupported,
            REFERENCE_NONE => Reference::None,
            REFERENCE_UNLOCKED => Reference::Unlocked,
            REFERENCE_LOCKED if raw.reference_mode == 0 => Reference::Locked(None),
            REFERENCE_LOCKED if mode.iter().all(u8::is_ascii_alphanumeric) => {
                Reference::Locked(Some(String::from_utf8_lossy(&mode).into_owned()))
            }
            REFERENCE_LOCKED => {
                return malformed(format!(
                    "its reference mode {:#010x} isn't four letters",
                    raw.reference_mode
                ));
            }
            other => return malformed(format!("reference {other} isn't in the ABI")),
        };
        if raw.reference != REFERENCE_LOCKED && raw.reference_mode != 0 {
            return malformed("it names a reference mode without being locked".into());
        }
        let counted = |count: u64| (count != FRAMES_UNKNOWN).then_some(count);
        let (late, dropped) = (counted(raw.late), counted(raw.dropped));
        if [Some(raw.completed), late, dropped]
            .into_iter()
            .flatten()
            .any(|count| count > MOST_FRAMES)
        {
            return malformed("a frame count is past any a card could reach".into());
        }
        Ok(Health {
            reference,
            completed: raw.completed,
            late,
            dropped,
        })
    }
}

impl Here {
    /// Makes one ABI call with `args` as host requests carry them, answering its code and, when
    /// it succeeds, the raw struct it filled.
    fn call(&self, op: Op, args: [u64; 5], frame: &[u8]) -> (i32, Vec<u8>) {
        let [first, second, third, fourth, fifth] = args;
        let small = |arg: u64| u32::try_from(arg).unwrap_or(u32::MAX);
        let filled = |code: i32, raw: Vec<u8>| (code, if code == OK { raw } else { Vec::new() });
        match op {
            Op::Count => (call_count(self.count), Vec::new()),
            Op::Get => {
                let mut raw = RawEndpoint::zeroed();
                let code = call_get(self.get, small(first), &mut raw);
                filled(code, host::put_endpoint(&raw))
            }
            Op::ModeCount => (call_mode_count(self.mode_count, first), Vec::new()),
            Op::ModeGet => {
                let mut raw = RawMode::zeroed();
                let code = call_mode_get(self.mode_get, small(first), &mut raw);
                filled(code, host::put_mode(&raw))
            }
            Op::Start => {
                let code = call_start(
                    self.start,
                    first,
                    small(second),
                    small(third),
                    small(fourth),
                    small(fifth),
                );
                (code, Vec::new())
            }
            Op::Frame => {
                let (width, height, row_bytes) = (small(second), small(third), small(fourth));
                let code = match frame_bytes(width, height, row_bytes).and_then(|n| frame.get(..n))
                {
                    Some(shown) => call_frame(self.frame, first, shown, width, height, row_bytes),
                    None => ERR_UNSUPPORTED,
                };
                (code, Vec::new())
            }
            Op::Stop => (call_stop(self.stop, first), Vec::new()),
            Op::Sound => {
                let needed = usize::try_from(second).ok().and_then(|n| n.checked_mul(8));
                let code = match needed.and_then(|n| frame.get(..n)) {
                    Some(bytes) => {
                        let stereo: Vec<f32> = bytes
                            .as_chunks::<4>()
                            .0
                            .iter()
                            .map(|b| f32::from_le_bytes(*b))
                            .collect();
                        call_sound(self.sound, first, &stereo)
                    }
                    None => ERR_UNSUPPORTED,
                };
                (code, Vec::new())
            }
            Op::ProfileCount => (call_profile_count(self.profile_count, first), Vec::new()),
            Op::ProfileGet => {
                let mut raw = RawProfile::default();
                let code = call_profile_get(self.profile_get, small(first), &mut raw);
                filled(code, host::put_profile(&raw))
            }
            Op::Activate => (
                call_activate(self.activate, first, small(second)),
                Vec::new(),
            ),
            Op::Health => {
                let mut raw = RawHealth::default();
                let code = call_health(self.health, first, &mut raw);
                filled(code, host::put_health(&raw))
            }
        }
    }
}

/// The bytes a frame of `width` x `height` in rows `row_bytes` apart needs, when the rows hold it.
fn frame_bytes(width: u32, height: u32, row_bytes: u32) -> Option<usize> {
    if width.checked_mul(4).is_none_or(|row| row > row_bytes) {
        return None;
    }
    usize::try_from(row_bytes)
        .ok()?
        .checked_mul(usize::try_from(height).ok()?)
}

/// The shim's path once it is safe to load: nobody else can change it, and in a release it is
/// signed the way this engine is.
fn checked(path: &Path, _mac: MacOnly) -> Result<PathBuf, LoadError> {
    let real = trusted_path(path)?;
    if hardened_runtime() {
        signer::signed_like_this_process(&real).map_err(|why| LoadError::Unsafe {
            path: real.clone(),
            why,
        })?;
    }
    Ok(real)
}

/// Reads the shim, then loads a private copy of those bytes so a file swapped at the path after
/// this read can't run. A release also checks the copy is signed the way this engine is.
/// `LIVEPRESENTER_DECKLINK_SHIM_RACE_WINDOW` is only for `decklink.sh`: after the copy it writes
/// that path and waits, so the loop can swap the on-disk shim and prove the sealed load still
/// runs the copy.
fn open_verified(path: &Path) -> Result<(Library, PathBuf), LoadError> {
    let mac = mac_only().map_err(|why| LoadError::Unsafe {
        path: path.to_path_buf(),
        why,
    })?;
    let real = trusted_path(path)?;
    let bytes = std::fs::read(&real).map_err(|error| {
        if error.kind() == std::io::ErrorKind::NotFound {
            LoadError::Missing(real.clone())
        } else {
            LoadError::Unsafe {
                path: real.clone(),
                why: "it couldn't be read",
            }
        }
    })?;
    race_window();
    let sealed = sealed_dylib(&bytes).map_err(|why| LoadError::Host {
        path: real.clone(),
        why,
    })?;
    if hardened_runtime()
        && let Err(why) = signer::signed_like_this_process(&sealed.path)
    {
        sealed.forget();
        return Err(LoadError::Unsafe { path: real, why });
    }
    let loaded = open(&sealed.path, mac);
    sealed.forget();
    Ok((loaded?, real))
}

/// When set to a path, writes that path once the shim bytes are copied and waits so a verify
/// loop can swap the on-disk file before this process loads the sealed copy. A team-signed
/// engine, as a release is, ignores it.
fn race_window() {
    if signer::team_signed() {
        return;
    }
    let Ok(ready) = std::env::var("LIVEPRESENTER_DECKLINK_SHIM_RACE_WINDOW") else {
        return;
    };
    if ready.is_empty() {
        return;
    }
    let _ = std::fs::write(&ready, b"ready\n");
    std::thread::sleep(Duration::from_millis(500));
}

/// A private copy of the shim under a 0700 folder, removed once loaded (or if load fails).
#[derive(Debug)]
struct SealedShim {
    path: PathBuf,
    dir: PathBuf,
}

impl SealedShim {
    fn forget(self) {
        let _ = std::fs::remove_file(&self.path);
        let _ = std::fs::remove_dir(&self.dir);
    }
}

/// Never seals anything on Windows, where the shim isn't loaded.
#[cfg(windows)]
fn sealed_dylib(_bytes: &[u8]) -> Result<SealedShim, String> {
    Err("isn't loaded on Windows".to_owned())
}

/// Writes `bytes` into a new file in a new 0700 folder only this process creates.
#[cfg(unix)]
fn sealed_dylib(bytes: &[u8]) -> Result<SealedShim, String> {
    let mut dir = std::env::temp_dir();
    dir.push(format!(
        "lp-dl-shim-{}-{}",
        std::process::id(),
        std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |since| since.subsec_nanos())
    ));
    std::fs::create_dir(&dir).map_err(|e| format!("couldn't seal the shim: {e}"))?;
    std::fs::set_permissions(&dir, std::fs::Permissions::from_mode(0o700))
        .map_err(|e| format!("couldn't seal the shim: {e}"))?;
    let path = dir.join("shim.dylib");
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .mode(0o600)
        .open(&path)
        .map_err(|e| format!("couldn't seal the shim: {e}"))?;
    file.write_all(bytes)
        .and_then(|()| file.sync_all())
        .map_err(|e| format!("couldn't seal the shim: {e}"))?;
    Ok(SealedShim { path, dir })
}

impl From<Crash> for EnumerateError {
    fn from(crash: Crash) -> Self {
        Self::Crashed(crash)
    }
}

impl From<Crash> for OutputError {
    fn from(crash: Crash) -> Self {
        Self::Crashed(crash)
    }
}

/// The largest count a JSON client reads exactly, and over 4,000 years of frames at 60 a second.
const MOST_FRAMES: u64 = (1 << 53) - 1;
const FRAMES_UNKNOWN: u64 = u64::MAX;
const REFERENCE_UNSUPPORTED: u32 = 0;
const REFERENCE_NONE: u32 = 1;
const REFERENCE_UNLOCKED: u32 = 2;
const REFERENCE_LOCKED: u32 = 3;

const fn outcome(code: i32) -> Result<(), OutputError> {
    match code {
        OK => Ok(()),
        ERR_OUT_OF_RANGE => Err(OutputError::Gone),
        ERR_UNSUPPORTED => Err(OutputError::Unsupported),
        other => Err(OutputError::Failed(other)),
    }
}

mod mac_gate {
    /// Proof that this is a Mac, the only system where a library's signature is checked before it
    /// loads. Only [`mac_only`] makes one, and only on a Mac, so code that loads native code has to
    /// hold one and can't load anything off a Mac.
    #[derive(Debug, Clone, Copy)]
    pub(crate) struct MacOnly(());

    /// Whether native code may load here. Only a Mac checks a library's signature, so off a Mac
    /// nothing loads, whoever owns it.
    #[cfg(target_os = "macos")]
    #[expect(
        clippy::unnecessary_wraps,
        reason = "callers use ? on both, and off a Mac this returns Err"
    )]
    pub(crate) const fn mac_only() -> Result<MacOnly, &'static str> {
        Ok(MacOnly(()))
    }

    #[cfg(not(target_os = "macos"))]
    pub(crate) const fn mac_only() -> Result<MacOnly, &'static str> {
        Err("native libraries load only on a Mac, where their signatures are checked")
    }
}

pub(crate) use mac_gate::{MacOnly, mac_only};

/// Resolves the path and refuses the shim unless only this user, root or an administrator could
/// have changed the file or any folder above it. [`open_verified`] then copies those bytes and
/// loads the copy, so a symlink or a swapped file after this check can't run.
pub(crate) fn trusted_path(path: &Path) -> Result<PathBuf, LoadError> {
    let refuse = |why| {
        Err(LoadError::Unsafe {
            path: path.to_path_buf(),
            why,
        })
    };
    let real = match std::fs::canonicalize(path) {
        Ok(real) => real,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            return Err(LoadError::Missing(path.to_path_buf()));
        }
        Err(_) => return refuse("its path can't be resolved"),
    };
    let Ok(metadata) = std::fs::symlink_metadata(&real) else {
        return Err(LoadError::Missing(path.to_path_buf()));
    };
    if !metadata.is_file() {
        return refuse("it isn't a file");
    }
    if let Some(why) = writable_by_others(&real, &metadata, false) {
        return refuse(why);
    }
    for folder in real.ancestors().skip(1) {
        let Ok(metadata) = std::fs::symlink_metadata(folder) else {
            return refuse("a folder above it can't be read");
        };
        if let Some(why) = writable_by_others(folder, &metadata, true) {
            return refuse(why);
        }
    }
    Ok(real)
}

#[cfg(unix)]
const ROOT: u32 = 0;
#[cfg(target_os = "macos")]
const TRUSTED_GROUPS: [u32; 2] = [ROOT, 80];
#[cfg(all(unix, not(target_os = "macos")))]
const TRUSTED_GROUPS: [u32; 1] = [ROOT];

/// On Windows nothing is trusted until its access lists are checked.
#[cfg(windows)]
#[must_use]
pub fn writable_by_others(
    _path: &Path,
    _metadata: &std::fs::Metadata,
    _folder: bool,
) -> Option<&'static str> {
    Some("Windows access lists aren't checked, so nothing there is trusted")
}

/// Why someone other than this user, root or an administrator could change `path`, if they
/// could. A sticky folder only lets each owner rename their own entries, so others may write
/// into it.
#[cfg(unix)]
#[must_use]
pub fn writable_by_others(
    path: &Path,
    metadata: &std::fs::Metadata,
    folder: bool,
) -> Option<&'static str> {
    use std::os::unix::fs::MetadataExt;
    let mode = metadata.mode();
    let sticky = folder && mode & 0o1000 != 0;
    let owner = metadata.uid();
    if owner != ROOT && owner != effective_user() {
        return Some(if folder {
            "another user owns a folder above it"
        } else {
            "another user owns it"
        });
    }
    let group_trusted = TRUSTED_GROUPS.contains(&metadata.gid());
    let open = mode & 0o002 != 0 || (mode & 0o020 != 0 && !group_trusted);
    if open && !sticky {
        return Some(if folder {
            "a folder above it lets other users swap it"
        } else {
            "other users can change it"
        });
    }
    #[cfg(target_os = "macos")]
    let changes = exacl::Perm::WRITE
        | exacl::Perm::APPEND
        | exacl::Perm::DELETE
        | exacl::Perm::DELETE_CHILD
        | exacl::Perm::WRITESECURITY
        | exacl::Perm::CHOWN;
    #[cfg(not(target_os = "macos"))]
    let changes = exacl::Perm::WRITE;
    let Ok(entries) = exacl::getfacl(path, None) else {
        return Some("its access list can't be read");
    };
    if entries
        .iter()
        .any(|entry| extended(entry) && entry.allow && entry.perms.intersects(changes))
    {
        return Some(if folder {
            "an access list on a folder above it lets others change it"
        } else {
            "an access list lets others change it"
        });
    }
    None
}

/// Whether an access-list entry grants something beyond the mode bits already checked. macOS
/// lists only those; Linux also lists the mode bits themselves as unnamed owner, group, other and
/// mask entries.
#[cfg(target_os = "macos")]
const fn extended(_entry: &exacl::AclEntry) -> bool {
    true
}

#[cfg(all(unix, not(target_os = "macos")))]
fn extended(entry: &exacl::AclEntry) -> bool {
    matches!(
        entry.kind,
        exacl::AclEntryKind::User | exacl::AclEntryKind::Group
    ) && !entry.name.is_empty()
}

/// Refuses a list where two endpoints claim one id or one place on a card, or where a card's
/// endpoints disagree about its model or size: picking an output by id would be ambiguous.
fn consistent(endpoints: &[Endpoint]) -> Result<(), EnumerateError> {
    let mut ids = std::collections::HashSet::new();
    let mut places = std::collections::HashSet::new();
    let mut cards: std::collections::HashMap<u64, &Endpoint> = std::collections::HashMap::new();
    for (index, endpoint) in (0_u32..).zip(endpoints) {
        let malformed = |why: &str| EnumerateError::Malformed {
            index,
            why: why.to_owned(),
        };
        if !ids.insert(endpoint.persistent_id) {
            return Err(malformed("another endpoint has its persistent id"));
        }
        if !places.insert((endpoint.group_id, endpoint.sub_device_index)) {
            return Err(malformed("another endpoint has its place on the card"));
        }
        let first = *cards.entry(endpoint.group_id).or_insert(endpoint);
        if first.model != endpoint.model || first.sub_device_count != endpoint.sub_device_count {
            return Err(malformed(
                "its card's other endpoints disagree about the card",
            ));
        }
    }
    Ok(())
}

/// Whether this process runs under the hardened runtime. A release does, with library validation
/// off so Blackmagic's framework loads, so only the shim signed into its own bundle may load. A
/// failed query counts as hardened.
#[cfg(target_os = "macos")]
#[must_use]
#[allow(unsafe_code)]
pub fn hardened_runtime() -> bool {
    const CS_OPS_STATUS: libc::c_uint = 0;
    const CS_RUNTIME: u32 = 0x0001_0000;
    unsafe extern "C" {
        fn csops(
            pid: libc::pid_t,
            ops: libc::c_uint,
            useraddr: *mut libc::c_void,
            usersize: libc::size_t,
        ) -> libc::c_int;
    }
    let mut status: u32 = 0;
    // SAFETY: pid 0 is this process, and CS_OPS_STATUS writes one u32 to a buffer of that size.
    let result = unsafe {
        csops(
            0,
            CS_OPS_STATUS,
            std::ptr::from_mut(&mut status).cast(),
            size_of::<u32>(),
        )
    };
    result != 0 || status & CS_RUNTIME != 0
}

/// Off a Mac there is no hardened runtime to ask about, so this counts as hardened, as a failed
/// query does on a Mac.
#[cfg(not(target_os = "macos"))]
#[must_use]
pub const fn hardened_runtime() -> bool {
    true
}

#[cfg(unix)]
#[allow(unsafe_code)]
fn effective_user() -> u32 {
    // SAFETY: geteuid takes nothing, can't fail and touches no memory.
    unsafe { libc::geteuid() }
}

/// Closes every descriptor above stderr this process was started holding. macOS frameworks open
/// some without close-on-exec, so a child would otherwise hold its parent's files open.
#[cfg(unix)]
#[allow(unsafe_code)]
pub fn close_inherited() -> std::io::Result<()> {
    let held: Vec<libc::c_int> = std::fs::read_dir("/dev/fd").map_or_else(
        |_| Vec::new(),
        |entries| {
            entries
                .filter_map(|entry| entry.ok()?.file_name().to_str()?.parse().ok())
                .filter(|fd| *fd > 2)
                .collect()
        },
    );
    for fd in held {
        // SAFETY: called before this process makes any descriptor of its own, so each one is
        // inherited and nothing here owns it; closing one already closed only returns EBADF.
        unsafe { libc::close(fd) };
    }
    Ok(())
}

/// Ends this process at once when the process that started it is gone, checking every `every`,
/// so a child nobody waits on can't run on unwatched.
#[cfg(unix)]
pub fn end_with_parent(every: Duration) -> std::io::Result<()> {
    let parent = std::os::unix::process::parent_id();
    if parent == 1 {
        quit_now();
    }
    std::thread::Builder::new()
        .name("parent-watch".into())
        .spawn(move || {
            while std::os::unix::process::parent_id() == parent {
                std::thread::sleep(every);
            }
            quit_now();
        })
        .map(drop)
}

#[cfg(windows)]
pub fn close_inherited() -> std::io::Result<()> {
    Err(std::io::Error::from(std::io::ErrorKind::Unsupported))
}

#[cfg(windows)]
pub fn end_with_parent(_every: Duration) -> std::io::Result<()> {
    Err(std::io::Error::from(std::io::ErrorKind::Unsupported))
}

#[cfg(unix)]
#[allow(unsafe_code)]
fn quit_now() -> ! {
    // SAFETY: _exit ends the process at once, from any thread, without running anything else.
    unsafe { libc::_exit(1) }
}

#[allow(unsafe_code)]
fn open(path: &Path, _mac: MacOnly) -> Result<Library, LoadError> {
    // SAFETY: loading runs the library's initialisers. `open_verified` only passes a private
    // copy of bytes it already read from a path `trusted_path` accepted, and a release has
    // checked that copy is signed like this process.
    unsafe { Library::new(OsStr::new(path)) }.map_err(|source| LoadError::Open {
        path: path.to_path_buf(),
        source,
    })
}

#[allow(unsafe_code)]
fn symbol<T: Copy + 'static>(
    library: &Library,
    path: &Path,
    name: &'static str,
) -> Result<T, LoadError> {
    // SAFETY: T is the exact signature livepresenter_decklink.h declares for `name`, and the
    // pointer copied out is used only while the Shim that owns `library` is alive.
    let found = unsafe { library.get::<T>(name.as_bytes()) };
    found
        .map(|symbol| *symbol)
        .map_err(|source| LoadError::Symbol {
            path: path.to_path_buf(),
            symbol: name,
            source,
        })
}

#[allow(unsafe_code)]
fn call_abi_version(function: AbiVersionFn) -> u32 {
    // SAFETY: lp_dl_abi_version takes nothing and returns a plain integer.
    unsafe { function() }
}

#[allow(unsafe_code)]
fn call_count(function: CountFn) -> i32 {
    // SAFETY: lp_dl_endpoint_count takes nothing; Shim::endpoints holds &mut so no call overlaps.
    unsafe { function() }
}

#[allow(unsafe_code)]
fn call_get(function: GetFn, index: u32, out: &mut RawEndpoint) -> i32 {
    // SAFETY: `out` is a live, writable RawEndpoint laid out as lp_dl_endpoint, and the shim
    // writes only within it.
    unsafe { function(index, out) }
}

#[allow(unsafe_code)]
fn call_mode_count(function: ModeCountFn, endpoint: u64) -> i32 {
    // SAFETY: lp_dl_mode_count takes a plain integer; every caller holds &mut Shim.
    unsafe { function(endpoint) }
}

#[allow(unsafe_code)]
fn call_mode_get(function: ModeGetFn, index: u32, out: &mut RawMode) -> i32 {
    // SAFETY: `out` is a live, writable RawMode laid out as lp_dl_mode, and the shim writes only
    // within it.
    unsafe { function(index, out) }
}

#[allow(unsafe_code)]
fn call_start(
    function: StartFn,
    endpoint: u64,
    connection: u32,
    mode: u32,
    format: u32,
    keying: u32,
) -> i32 {
    // SAFETY: lp_dl_output_start takes plain integers; every caller holds &mut Shim.
    unsafe { function(endpoint, connection, mode, format, keying) }
}

#[allow(unsafe_code)]
fn call_frame(
    function: FrameFn,
    endpoint: u64,
    bgra: &[u8],
    width: u32,
    height: u32,
    row_bytes: u32,
) -> i32 {
    // SAFETY: Shim::frame checked that `bgra` holds height * row_bytes bytes, all the ABI lets the
    // shim read, and the shim copies them before returning, so the borrow outlives every read.
    unsafe { function(endpoint, bgra.as_ptr(), width, height, row_bytes) }
}

#[allow(unsafe_code)]
fn call_sound(function: SoundFn, endpoint: u64, stereo: &[f32]) -> i32 {
    let frames = u32::try_from(stereo.len() / 2).unwrap_or(u32::MAX);
    // SAFETY: `stereo` holds 2 * frames samples, all the ABI lets the shim read, and the shim
    // copies them before returning, so the borrow outlives every read.
    unsafe { function(endpoint, stereo.as_ptr(), frames) }
}

#[allow(unsafe_code)]
fn call_stop(function: StopFn, endpoint: u64) -> i32 {
    // SAFETY: lp_dl_output_stop takes a plain integer; every caller holds &mut Shim.
    unsafe { function(endpoint) }
}

#[allow(unsafe_code)]
fn call_profile_count(function: ProfileCountFn, group: u64) -> i32 {
    // SAFETY: lp_dl_profile_count takes a plain integer; every caller holds &mut Shim.
    unsafe { function(group) }
}

#[allow(unsafe_code)]
fn call_profile_get(function: ProfileGetFn, index: u32, out: &mut RawProfile) -> i32 {
    // SAFETY: `out` is a live, writable RawProfile laid out as lp_dl_profile, and the shim writes
    // only within it.
    unsafe { function(index, out) }
}

#[allow(unsafe_code)]
fn call_activate(function: ActivateFn, group: u64, profile: u32) -> i32 {
    // SAFETY: lp_dl_profile_activate takes plain integers; every caller holds &mut Shim.
    unsafe { function(group, profile) }
}

#[allow(unsafe_code)]
fn call_health(function: HealthFn, endpoint: u64, out: &mut RawHealth) -> i32 {
    // SAFETY: `out` is a live, writable RawHealth laid out as lp_dl_health, and the shim writes
    // only within it.
    unsafe { function(endpoint, out) }
}

fn mode(raw: &RawMode, endpoint: &Endpoint) -> Result<Mode, String> {
    let code = raw.display_mode.to_be_bytes();
    if !code.iter().all(u8::is_ascii_alphanumeric) {
        return Err(format!(
            "its code {:#010x} isn't four letters",
            raw.display_mode
        ));
    }
    if !(1..=MAX_WIDTH).contains(&raw.width) || !(1..=MAX_HEIGHT).contains(&raw.height) {
        return Err(format!(
            "{}x{} isn't a size any card sends",
            raw.width, raw.height
        ));
    }
    if raw.flags & !MODE_INTERLACED != 0 {
        return Err(format!("flags {:#x} aren't in the ABI", raw.flags));
    }
    let (duration, scale) = (raw.frame_duration, raw.time_scale);
    if duration <= 0 || scale < duration || scale > duration.saturating_mul(MAX_FRAMES_PER_SECOND) {
        return Err(format!(
            "{scale}/{duration} frames a second isn't between 1 and {MAX_FRAMES_PER_SECOND}"
        ));
    }
    let offered = endpoint
        .connections
        .iter()
        .fold(0, |bits, connection| bits | connection.bit());
    if raw.connections == 0 || raw.connections & !offered != 0 {
        return Err(format!(
            "connections {:#x} aren't all on its output",
            raw.connections
        ));
    }
    let known = PixelFormat::ALL
        .into_iter()
        .fold(0, |bits, format| bits | format.bit());
    if raw.pixel_formats == 0 || raw.pixel_formats & !known != 0 {
        return Err(format!(
            "pixel formats {:#x} aren't in the ABI",
            raw.pixel_formats
        ));
    }
    Ok(Mode {
        code: code.iter().map(|&b| char::from(b)).collect(),
        name: name(&raw.name).map_err(|why| format!("its name {why}"))?,
        width: raw.width,
        height: raw.height,
        interlaced: raw.flags & MODE_INTERLACED != 0,
        frame_duration: duration,
        time_scale: scale,
        connections: Connection::ALL
            .into_iter()
            .filter(|connection| raw.connections & connection.bit() != 0)
            .collect(),
        formats: PixelFormat::ALL
            .into_iter()
            .filter(|format| raw.pixel_formats & format.bit() != 0)
            .collect(),
    })
}

fn endpoint(raw: &RawEndpoint) -> Result<Endpoint, String> {
    let duplex = match raw.duplex {
        0 => Duplex::Inactive,
        1 => Duplex::Half,
        2 => Duplex::Full,
        3 => Duplex::Simplex,
        other => return Err(format!("duplex {other} isn't in the ABI")),
    };
    if raw.sub_device_count == 0 || raw.sub_device_index >= raw.sub_device_count {
        return Err(format!(
            "sub-device {} of {}",
            raw.sub_device_index, raw.sub_device_count
        ));
    }
    let known = Connection::ALL
        .into_iter()
        .fold(0, |bits, connection| bits | connection.bit());
    if raw.output_connections == 0 || raw.output_connections & !known != 0 {
        return Err(format!(
            "output connections {:#x} aren't in the ABI",
            raw.output_connections
        ));
    }
    let keyable = Keying::ALL
        .into_iter()
        .fold(0, |bits, keying| bits | keying.bit());
    if raw.keying & !keyable != 0 {
        return Err(format!("keying {:#x} isn't in the ABI", raw.keying));
    }
    Ok(Endpoint {
        model: name(&raw.model_name).map_err(|why| format!("its model name {why}"))?,
        display_name: name(&raw.display_name).map_err(|why| format!("its display name {why}"))?,
        persistent_id: raw.persistent_id,
        group_id: raw.group_id,
        sub_device_index: raw.sub_device_index,
        sub_device_count: raw.sub_device_count,
        connections: Connection::ALL
            .into_iter()
            .filter(|connection| raw.output_connections & connection.bit() != 0)
            .collect(),
        duplex,
        keying: Keying::ALL
            .into_iter()
            .filter(|keying| raw.keying & keying.bit() != 0)
            .collect(),
    })
}

/// Keeps letters, digits, spaces and ASCII punctuation. Anything else, such as a direction
/// override or a zero-width space, could make one card's name pose as another's.
fn name(bytes: &[u8; NAME_BYTES]) -> Result<String, &'static str> {
    let end = bytes.iter().position(|&b| b == 0).ok_or("has no end")?;
    let text =
        std::str::from_utf8(bytes.get(..end).ok_or("has no end")?).map_err(|_| "isn't UTF-8")?;
    let shown: String = text
        .chars()
        .filter(|&c| c.is_alphanumeric() || c == ' ' || c.is_ascii_punctuation())
        .collect();
    let shown = shown.trim();
    if shown.is_empty() {
        return Err("is empty");
    }
    Ok(shown.to_owned())
}
