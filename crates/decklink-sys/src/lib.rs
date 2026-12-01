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
        let real = trusted_path(path)?;
        let path = real.as_path();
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
        let endpoints = (0..total)
            .map(|index| {
                let mut raw = RawEndpoint::zeroed();
                let code = call_get(self.get, index, &mut raw);
                if code != OK {
                    return Err(EnumerateError::Failed(code));
                }
                endpoint(&raw).map_err(|why| EnumerateError::Malformed { index, why })
            })
            .collect::<Result<Vec<_>, _>>()?;
        consistent(&endpoints)?;
        Ok(endpoints)
    }
}

/// Resolves the path and refuses the shim unless only this user, root or an administrator could
/// have changed the file or any folder above it. The resolved path is what gets loaded, so a
/// symlink can't be repointed between this check and the load.
fn trusted_path(path: &Path) -> Result<PathBuf, LoadError> {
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

const ROOT: u32 = 0;
const ADMIN_GROUP: u32 = 80;

/// Why someone other than this user, root or an administrator could change `path`, if they
/// could. A sticky folder only lets each owner rename their own entries, so others may write
/// into it.
fn writable_by_others(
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
    let group_trusted = metadata.gid() == ROOT || metadata.gid() == ADMIN_GROUP;
    let open = mode & 0o002 != 0 || (mode & 0o020 != 0 && !group_trusted);
    if open && !sticky {
        return Some(if folder {
            "a folder above it lets other users swap it"
        } else {
            "other users can change it"
        });
    }
    let changes = exacl::Perm::WRITE
        | exacl::Perm::APPEND
        | exacl::Perm::DELETE
        | exacl::Perm::DELETE_CHILD
        | exacl::Perm::WRITESECURITY
        | exacl::Perm::CHOWN;
    let Ok(entries) = exacl::getfacl(path, None) else {
        return Some("its access list can't be read");
    };
    if entries
        .iter()
        .any(|entry| entry.allow && entry.perms.intersects(changes))
    {
        return Some(if folder {
            "an access list on a folder above it lets others change it"
        } else {
            "an access list lets others change it"
        });
    }
    None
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

#[allow(unsafe_code)]
fn effective_user() -> u32 {
    // SAFETY: geteuid takes nothing, can't fail and touches no memory.
    unsafe { libc::geteuid() }
}

#[allow(unsafe_code)]
fn open(path: &Path) -> Result<Library, LoadError> {
    // SAFETY: loading runs the library's initialisers. The path is the shim the release bundles
    // or one an operator named, and trusted_path refused it if other users could have changed it.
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
    let known = Connection::ALL
        .into_iter()
        .fold(0, |bits, connection| bits | connection.bit());
    if raw.output_connections == 0 || raw.output_connections & !known != 0 {
        return Err(format!(
            "output connections {:#x} aren't in the ABI",
            raw.output_connections
        ));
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
