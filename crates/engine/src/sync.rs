//! The engine's side of a shared library: the key it joined with, kept in the home beside the
//! tokens, and the library's header in the synced folder, which lets a code be checked without
//! the folder ever holding the key.

use std::fmt::Write as _;
use std::fs;
use std::io::{ErrorKind, Write as _};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError};

use anyhow::{Context, Result, bail};
use hmac::{Hmac, KeyInit, Mac};
use livepresenter_api::sync::{LIBRARY_FOLDER, SyncCreated, SyncStatus};
use serde::{Deserialize, Serialize};
use sha2::Sha256;

use crate::home::{parse_own_file, replace_own_file};
use crate::tokens::{digest_bytes, read_if_present, read_own_file};

const HEADER_FILE: &str = "library.json";
const HEADER_MAX_BYTES: u64 = 4096;
const FORMAT: u32 = 1;
const KEY_BYTES: usize = 32;
const CODE_ALPHABET: &[u8; 32] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZ234567";
const CODE_CHARS: usize = 52;
/// Labels each use of the key, so a value made for one purpose is never valid for another.
const CHECK_LABEL: &[u8] = b"livepresenter sync v1 check";

pub struct Sharing {
    path: PathBuf,
    state: Mutex<State>,
}

impl std::fmt::Debug for Sharing {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Sharing")
            .field("path", &self.path)
            .field("status", &self.status())
            .finish_non_exhaustive()
    }
}

struct State {
    joined: Option<Joined>,
    on_disk: Option<String>,
}

/// What `sync.json` holds.
#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Joined {
    library: String,
    device: String,
    folder: PathBuf,
    key: String,
}

/// What the library's folder holds in `library.json`: never the key, only a check of it.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Header {
    format: u32,
    library: String,
    check: String,
}

#[derive(Debug, thiserror::Error)]
pub enum Refusal {
    #[error("this engine already shares library {0}; leave it first")]
    On(String),
    #[error("this engine doesn't share a library; see livepresenter sync create")]
    Off,
    #[error("{0}")]
    Folder(String),
    #[error("{0}")]
    WrongCode(&'static str),
    #[error(transparent)]
    Store(anyhow::Error),
}

impl Sharing {
    /// # Errors
    /// `sync.json` can't be read, or isn't one this engine wrote.
    pub fn open(path: PathBuf) -> Result<Self> {
        let move_aside = || {
            format!(
                "{} isn't a valid sync file; move it aside to stop sharing the library",
                path.display()
            )
        };
        let on_disk = read_if_present(&path).with_context(move_aside)?;
        let joined = match &on_disk {
            Some(bytes) => Some(
                parse_own_file::<Joined>(bytes)
                    .and_then(Joined::checked)
                    .with_context(move_aside)?,
            ),
            None => None,
        };
        Ok(Self {
            path,
            state: Mutex::new(State {
                joined,
                on_disk: on_disk.as_deref().map(digest_bytes),
            }),
        })
    }

    pub fn status(&self) -> SyncStatus {
        self.lock()
            .joined
            .as_ref()
            .map_or(SyncStatus::Off, Joined::status)
    }

    /// Makes a new library in a folder inside `folder`, and returns its code.
    pub fn create(&self, folder: &str) -> Result<SyncCreated, Refusal> {
        let mut state = self.lock();
        if let Some(joined) = &state.joined {
            return Err(Refusal::On(joined.library.clone()));
        }
        let folder = existing_folder(folder)?;
        let library_dir = folder.join(LIBRARY_FOLDER);
        match fs::create_dir(&library_dir) {
            Ok(()) => {}
            Err(error) if error.kind() == ErrorKind::AlreadyExists => {
                return Err(Refusal::Folder(format!(
                    "{} already holds a {LIBRARY_FOLDER} folder; join it with its code, or pick another folder",
                    folder.display()
                )));
            }
            Err(error) => {
                return Err(Refusal::Folder(format!(
                    "couldn't make the library's folder in {}: {}",
                    folder.display(),
                    error.kind()
                )));
            }
        }
        let key = random::<KEY_BYTES>().map_err(Refusal::Store)?;
        let joined = Joined {
            library: hex(&random::<16>().map_err(Refusal::Store)?),
            device: hex(&random::<8>().map_err(Refusal::Store)?),
            folder,
            key: hex(&key),
        };
        let header = Header {
            format: FORMAT,
            library: joined.library.clone(),
            check: hex(&check(&key, &joined.library)),
        };
        if let Err(error) = write_header(&library_dir, &header) {
            let _ = fs::remove_dir_all(&library_dir);
            return Err(Refusal::Folder(format!("{error:#}")));
        }
        if let Err(refusal) = self.save(&mut state, Some(joined.clone())) {
            let _ = fs::remove_dir_all(&library_dir);
            return Err(refusal);
        }
        Ok(SyncCreated {
            status: joined.status(),
            code: code(&key),
        })
    }

    /// Joins the library in `folder` if `code` is its key.
    pub fn join(&self, folder: &str, typed: &str) -> Result<SyncStatus, Refusal> {
        let mut state = self.lock();
        if let Some(joined) = &state.joined {
            return Err(Refusal::On(joined.library.clone()));
        }
        let key = key_from_code(typed)?;
        let folder = existing_folder(folder)?;
        let header = read_header(&folder.join(LIBRARY_FOLDER))?;
        let mut mac = keyed(&key);
        mac.update(CHECK_LABEL);
        mac.update(header.library.as_bytes());
        let expected = unhex::<32>(&header.check).ok_or_else(|| {
            Refusal::Folder(format!("{HEADER_FILE} isn't one LivePresenter wrote"))
        })?;
        mac.verify_slice(&expected).map_err(|_| {
            Refusal::WrongCode(
                "that code isn't this library's; check it against the one create showed",
            )
        })?;
        let joined = Joined {
            library: header.library,
            device: hex(&random::<8>().map_err(Refusal::Store)?),
            folder,
            key: hex(&key),
        };
        self.save(&mut state, Some(joined.clone()))?;
        Ok(joined.status())
    }

    /// Forgets the key; the library on this engine and in the folder stay as they are.
    pub fn leave(&self) -> Result<SyncStatus, Refusal> {
        let mut state = self.lock();
        if state.joined.is_none() {
            return Err(Refusal::Off);
        }
        self.save(&mut state, None)?;
        Ok(SyncStatus::Off)
    }

    fn save(
        &self,
        state: &mut MutexGuard<'_, State>,
        joined: Option<Joined>,
    ) -> Result<(), Refusal> {
        if let Some(joined) = &joined {
            let bytes =
                serde_json::to_vec_pretty(joined).map_err(|error| Refusal::Store(error.into()))?;
            state.on_disk = Some(
                replace_own_file(&self.path, state.on_disk.as_deref(), &bytes)
                    .map_err(Refusal::Store)?,
            );
        } else {
            let on_file = read_if_present(&self.path).map_err(Refusal::Store)?;
            if on_file.as_deref().map(digest_bytes) != state.on_disk {
                return Err(Refusal::Store(anyhow::anyhow!(
                    "{} changed since the engine read it; restart the engine to load it",
                    self.path.display()
                )));
            }
            if let Err(error) = fs::remove_file(&self.path)
                && error.kind() != ErrorKind::NotFound
            {
                return Err(Refusal::Store(
                    anyhow::Error::from(error).context(format!("removing {}", self.path.display())),
                ));
            }
            state.on_disk = None;
        }
        state.joined = joined;
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

impl Joined {
    fn status(&self) -> SyncStatus {
        SyncStatus::On {
            library: self.library.clone(),
            device: self.device.clone(),
            folder: self.folder.display().to_string(),
        }
    }

    fn checked(self) -> Result<Self> {
        if unhex::<16>(&self.library).is_none()
            || unhex::<8>(&self.device).is_none()
            || unhex::<KEY_BYTES>(&self.key).is_none()
            || !self.folder.is_absolute()
        {
            bail!("it isn't one LivePresenter wrote");
        }
        Ok(self)
    }
}

/// The folder as an absolute path with no links left in it, so the library stays where it was
/// made even if a link along the way is later pointed elsewhere.
fn existing_folder(folder: &str) -> Result<PathBuf, Refusal> {
    let given = Path::new(folder);
    if !given.is_absolute() {
        return Err(Refusal::Folder(
            "the folder must be an absolute path".into(),
        ));
    }
    let resolved = fs::canonicalize(given)
        .ok()
        .filter(|path| path.is_dir())
        .ok_or_else(|| Refusal::Folder("that folder doesn't exist on this Mac".into()))?;
    Ok(resolved)
}

/// Written whole to a hidden name and then renamed, so a folder service never uploads half of it;
/// the dot keeps the services from syncing the unfinished file.
fn write_header(library_dir: &Path, header: &Header) -> Result<()> {
    let path = library_dir.join(HEADER_FILE);
    let unfinished = library_dir.join(format!(".{HEADER_FILE}.{}.partial", hex(&random::<8>()?)));
    let bytes = serde_json::to_vec_pretty(header)?;
    let written = fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(&unfinished)
        .and_then(|mut file| file.write_all(&bytes).and_then(|()| file.sync_all()))
        .and_then(|()| fs::rename(&unfinished, &path));
    if let Err(error) = written {
        let _ = fs::remove_file(&unfinished);
        return Err(anyhow::Error::from(error).context(format!("writing {}", path.display())));
    }
    Ok(())
}

fn read_header(library_dir: &Path) -> Result<Header, Refusal> {
    let not_here = || {
        Refusal::Folder(format!(
            "there's no {LIBRARY_FOLDER} folder in that folder; give the folder create was given, as this Mac sees it"
        ))
    };
    let is_folder = fs::symlink_metadata(library_dir)
        .map_err(|_| not_here())?
        .file_type()
        .is_dir();
    if !is_folder {
        return Err(Refusal::Folder(format!(
            "{LIBRARY_FOLDER} there is a link or a file, not the folder LivePresenter made"
        )));
    }
    let foreign = |_| Refusal::Folder(format!("{HEADER_FILE} there isn't one LivePresenter wrote"));
    let bytes = read_own_file(&library_dir.join(HEADER_FILE), HEADER_MAX_BYTES)
        .map_err(|error| foreign(error.to_string()))?
        .ok_or_else(|| {
            if library_dir.join(format!(".{HEADER_FILE}.icloud")).exists() {
                Refusal::Folder(format!(
                    "iCloud Drive hasn't downloaded {HEADER_FILE} to this Mac yet; wait for it, then join again"
                ))
            } else {
                not_here()
            }
        })?;
    let header: Header = parse_own_file(&bytes).map_err(|error| foreign(error.to_string()))?;
    if header.format != FORMAT {
        return Err(Refusal::Folder(format!(
            "that library was made by a newer LivePresenter (format {}); update this one first",
            header.format
        )));
    }
    if unhex::<16>(&header.library).is_none() {
        return Err(foreign(String::new()));
    }
    Ok(header)
}

fn keyed(key: &[u8; KEY_BYTES]) -> Hmac<Sha256> {
    <Hmac<Sha256> as KeyInit>::new_from_slice(key)
        .unwrap_or_else(|_| unreachable!("HMAC takes any key length"))
}

fn check(key: &[u8; KEY_BYTES], library: &str) -> [u8; 32] {
    let mut mac = keyed(key);
    mac.update(CHECK_LABEL);
    mac.update(library.as_bytes());
    mac.finalize().into_bytes().into()
}

/// The key as people type it: base32 in groups of four, such as ABCD-EFGH-….
fn code(key: &[u8; KEY_BYTES]) -> String {
    let bits: Vec<bool> = key
        .iter()
        .flat_map(|byte| (0..8).rev().map(move |at| byte >> at & 1 == 1))
        .collect();
    let letters: Vec<char> = bits
        .chunks(5)
        .map(|chunk| {
            let value = chunk
                .iter()
                .chain(std::iter::repeat(&false))
                .take(5)
                .fold(0_usize, |value, &bit| value << 1 | usize::from(bit));
            CODE_ALPHABET
                .get(value)
                .map_or('?', |&letter| char::from(letter))
        })
        .collect();
    letters
        .chunks(4)
        .map(|group| group.iter().collect::<String>())
        .collect::<Vec<_>>()
        .join("-")
}

fn key_from_code(typed: &str) -> Result<[u8; KEY_BYTES], Refusal> {
    let malformed = || {
        Refusal::WrongCode("a code is 52 letters and digits in groups of four, as create showed it")
    };
    let mut bits = Vec::with_capacity(CODE_CHARS * 5);
    for letter in typed.bytes().filter(|byte| !matches!(byte, b'-' | b' ')) {
        let letter = letter.to_ascii_uppercase();
        let value = CODE_ALPHABET
            .iter()
            .position(|&known| known == letter)
            .ok_or_else(malformed)?;
        bits.extend((0..5).rev().map(|at| value >> at & 1 == 1));
    }
    if bits.len() != CODE_CHARS * 5 || bits.iter().skip(KEY_BYTES * 8).any(|&bit| bit) {
        return Err(malformed());
    }
    let bytes: Vec<u8> = bits
        .chunks(8)
        .take(KEY_BYTES)
        .map(|byte| {
            byte.iter()
                .fold(0_u8, |value, &bit| value << 1 | u8::from(bit))
        })
        .collect();
    bytes.try_into().map_err(|_| malformed())
}

fn random<const N: usize>() -> Result<[u8; N]> {
    let mut bytes = [0_u8; N];
    getrandom::fill(&mut bytes)
        .map_err(|error| anyhow::anyhow!("no system randomness: {error}"))?;
    Ok(bytes)
}

fn hex(bytes: &[u8]) -> String {
    bytes
        .iter()
        .fold(String::with_capacity(bytes.len() * 2), |mut out, b| {
            let _ = write!(out, "{b:02x}");
            out
        })
}

fn unhex<const N: usize>(text: &str) -> Option<[u8; N]> {
    if text.len() != N * 2 || !text.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f')) {
        return None;
    }
    let mut bytes = [0_u8; N];
    for (at, byte) in bytes.iter_mut().enumerate() {
        *byte = u8::from_str_radix(text.get(at * 2..at * 2 + 2)?, 16).ok()?;
    }
    Some(bytes)
}
