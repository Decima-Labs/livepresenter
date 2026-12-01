#![deny(unsafe_code)]
//! Safe Rust over the DeckLink shim, the narrow C ABI in `shim/livepresenter_decklink.h`. The
//! shim is loaded at run time, so the engine starts on a machine without Desktop Video. Every
//! `unsafe` block carries a `SAFETY:` line and its own `#[allow(unsafe_code)]`.

use std::ffi::OsStr;
use std::path::{Path, PathBuf};

use libloading::Library;

pub const ABI_VERSION: u32 = 1;
pub const MAX_ENDPOINTS: u32 = 256;
const NAME_BYTES: usize = 128;
const OK: i32 = 0;
const ERR_NO_DRIVER: i32 = -1;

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
        }
    }
}

type AbiVersionFn = unsafe extern "C" fn() -> u32;
type CountFn = unsafe extern "C" fn() -> i32;
type GetFn = unsafe extern "C" fn(u32, *mut RawEndpoint) -> i32;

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

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Duplex {
    Inactive,
    Half,
    Full,
    Simplex,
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
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum EnumerateError {
    #[error("Blackmagic Desktop Video isn't installed; install it to use DeckLink cards")]
    NoDriver,
    #[error("the DeckLink shim claimed {0} devices, more than any machine holds")]
    TooMany(i32),
    #[error("the DeckLink shim failed with code {0}")]
    Failed(i32),
    #[error("the DeckLink shim's endpoint {index} is malformed: {why}")]
    Malformed { index: u32, why: String },
}

#[derive(Debug)]
pub struct Shim {
    count: CountFn,
    get: GetFn,
    path: PathBuf,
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

    pub fn load(path: &Path) -> Result<Self, LoadError> {
        check_file(path)?;
        let library = open(path)?;
        let abi_version: AbiVersionFn = symbol(&library, path, "lp_dl_abi_version")?;
        let found = call_abi_version(abi_version);
        if found != ABI_VERSION {
            return Err(LoadError::Abi {
                path: path.to_path_buf(),
                found,
            });
        }
        Ok(Self {
            count: symbol(&library, path, "lp_dl_endpoint_count")?,
            get: symbol(&library, path, "lp_dl_endpoint_get")?,
            path: path.to_path_buf(),
            _library: library,
        })
    }

    #[must_use]
    pub fn path(&self) -> &Path {
        &self.path
    }

    /// Lists the endpoints present now. Takes `&mut self` because the ABI forbids two calls at
    /// once.
    pub fn endpoints(&mut self) -> Result<Vec<Endpoint>, EnumerateError> {
        let total = call_count(self.count);
        let total = match u32::try_from(total) {
            Ok(total) if total <= MAX_ENDPOINTS => total,
            Ok(_) => return Err(EnumerateError::TooMany(total)),
            Err(_) if total == ERR_NO_DRIVER => return Err(EnumerateError::NoDriver),
            Err(_) => return Err(EnumerateError::Failed(total)),
        };
        (0..total)
            .map(|index| {
                let mut raw = RawEndpoint::zeroed();
                let code = call_get(self.get, index, &mut raw);
                if code != OK {
                    return Err(EnumerateError::Failed(code));
                }
                endpoint(&raw).map_err(|why| EnumerateError::Malformed { index, why })
            })
            .collect()
    }
}

fn check_file(path: &Path) -> Result<(), LoadError> {
    let refuse = |why| {
        Err(LoadError::Unsafe {
            path: path.to_path_buf(),
            why,
        })
    };
    let Ok(metadata) = std::fs::metadata(path) else {
        return Err(LoadError::Missing(path.to_path_buf()));
    };
    if !metadata.is_file() {
        return refuse("it isn't a file");
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if metadata.permissions().mode() & 0o022 != 0 {
            return refuse("other users can change it");
        }
        let folder = path.parent().filter(|parent| parent != &Path::new(""));
        let folder_mode = folder
            .map_or_else(|| std::fs::metadata("."), std::fs::metadata)
            .map(|meta| meta.permissions().mode());
        if folder_mode.is_ok_and(|mode| mode & 0o002 != 0 && mode & 0o1000 == 0) {
            return refuse("its folder lets anyone swap it");
        }
    }
    Ok(())
}

#[allow(unsafe_code)]
fn open(path: &Path) -> Result<Library, LoadError> {
    // SAFETY: loading runs the library's initialisers. The path is the shim the release bundles
    // or one an operator named, and check_file refused it if other users could have changed it.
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
    Ok(Endpoint {
        model: name(&raw.model_name).ok_or("its model name has no end")?,
        display_name: name(&raw.display_name).ok_or("its display name has no end")?,
        persistent_id: raw.persistent_id,
        group_id: raw.group_id,
        sub_device_index: raw.sub_device_index,
        sub_device_count: raw.sub_device_count,
        connections: Connection::ALL
            .into_iter()
            .filter(|connection| raw.output_connections & connection.bit() != 0)
            .collect(),
        duplex,
    })
}

fn name(bytes: &[u8; NAME_BYTES]) -> Option<String> {
    let end = bytes.iter().position(|&b| b == 0)?;
    let text = String::from_utf8_lossy(bytes.get(..end)?);
    Some(text.chars().filter(|c| !c.is_control()).collect())
}
