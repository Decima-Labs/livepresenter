//! The engine's side of a shared library: the key it joined with, kept in the home beside the
//! tokens, and the library's header in the synced folder, which lets a code be checked without
//! the folder ever holding the key.

use std::fmt::Write as _;
use std::fs;
use std::io::{ErrorKind, Read as _, Write as _};
use std::os::fd::OwnedFd;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError};

mod carry;
mod pass;

use anyhow::{Context, Result, bail};
use hmac::{Hmac, KeyInit, Mac};
use livepresenter_api::home;
use livepresenter_api::sync::{
    LIBRARY_FOLDER, SyncCode, SyncConflict, SyncCreated, SyncKind, SyncLastPass, SyncMedia,
    SyncNewer, SyncPass, SyncStatus,
};
use rustix::fs::{AtFlags, Mode, OFlags, RenameFlags};
use rustix::io::Errno;
use serde::{Deserialize, Serialize};
use sha2::Sha256;

pub(crate) use carry::used;

use crate::home::{file_format, from_newer, parse_own_file, replace_own_file};
use crate::media::Media;
use crate::songs::Songs;
use crate::themes::Themes;
use crate::tokens::{digest_bytes, read_if_present};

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
    /// Held for a whole pass, so two never interleave.
    memory: Mutex<pass::Memory>,
    memory_path: PathBuf,
    /// What status shows of the passes, kept apart so status never waits for one.
    report: Mutex<Report>,
}

#[derive(Default)]
struct Report {
    library: String,
    last: Option<SyncLastPass>,
    conflicts: Vec<SyncConflict>,
    macs: Option<u32>,
    arriving: Vec<SyncMedia>,
    newer: Vec<SyncNewer>,
}

/// Never prints the key.
impl std::fmt::Debug for Sharing {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Sharing({})", self.path.display())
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
    pub fn open(dir: &Path) -> Result<Self> {
        let path = dir.join(home::SYNC_FILE);
        let memory_path = dir.join(home::SYNC_STATE_FILE);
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
        let mut memory = pass::Memory::load_or_rebuild(&memory_path);
        let missing = |kind| {
            let file = match kind {
                SyncKind::Song => home::SONGS_FILE,
                SyncKind::Playlist => home::PLAYLISTS_FILE,
                SyncKind::Theme => home::THEMES_FILE,
            };
            !dir.join(file).exists()
        };
        memory.take_back(missing, &memory_path);
        let report = Report {
            library: memory.library().to_owned(),
            last: None,
            conflicts: memory.conflicts.iter().cloned().collect(),
            macs: memory.macs(),
            arriving: Vec::new(),
            newer: memory.newer(),
        };
        Ok(Self {
            path,
            state: Mutex::new(State {
                joined,
                on_disk: on_disk.as_deref().map(digest_bytes),
            }),
            report: Mutex::new(report),
            memory: Mutex::new(memory),
            memory_path,
        })
    }

    /// Takes the other engines' changes from the folder, then writes this engine's.
    pub fn pass(&self, songs: &Songs, themes: &Themes, media: &Media) -> Result<SyncPass, Refusal> {
        let mut memory = self.memory.lock().unwrap_or_else(PoisonError::into_inner);
        let joined = self.lock().joined.clone().ok_or(Refusal::Off)?;
        let result = pass::run(
            &joined,
            &mut memory,
            &self.memory_path,
            (songs, themes, media),
        );
        let (done, problem) = match &result {
            Ok(done) => (Some(done.clone()), None),
            Err(refusal) => (None, Some(format!("{refusal:#}"))),
        };
        let (conflicts, macs, arriving, newer) = if memory.library() == joined.library {
            (
                memory.conflicts.iter().cloned().collect(),
                memory.macs(),
                memory.arriving.clone(),
                memory.newer(),
            )
        } else {
            (Vec::new(), None, Vec::new(), Vec::new())
        };
        *self.report.lock().unwrap_or_else(PoisonError::into_inner) = Report {
            library: joined.library,
            last: Some(SyncLastPass {
                at: jiff::Timestamp::now().to_string(),
                done,
                problem,
            }),
            conflicts,
            macs,
            arriving,
            newer,
        };
        result
    }

    pub fn status(&self) -> SyncStatus {
        let state = self.lock();
        let Some(joined) = &state.joined else {
            return SyncStatus::Off;
        };
        let report = self.report.lock().unwrap_or_else(PoisonError::into_inner);
        let ours = report.library == joined.library;
        SyncStatus::On {
            library: joined.library.clone(),
            device: joined.device.clone(),
            folder: joined.folder.display().to_string(),
            last_pass: report.last.clone().filter(|_| ours).map(Box::new),
            conflicts: if ours {
                report.conflicts.clone()
            } else {
                Vec::new()
            },
            macs: report.macs.filter(|_| ours),
            media: if ours {
                report.arriving.clone()
            } else {
                Vec::new()
            },
            left_out: Vec::new(),
            newer: report.newer.iter().filter(|_| ours).cloned().collect(),
        }
    }

    /// The picture or video, if the last pass found it still arriving from the shared folder.
    pub fn arriving(&self, id: &str) -> Option<SyncMedia> {
        let report = self.report.lock().unwrap_or_else(PoisonError::into_inner);
        report.arriving.iter().find(|item| item.id == id).cloned()
    }

    /// Makes a new library in a folder inside `folder`, and returns its code.
    pub fn create(&self, folder: &str) -> Result<SyncCreated, Refusal> {
        let mut state = self.lock();
        if let Some(joined) = &state.joined {
            return Err(Refusal::On(joined.library.clone()));
        }
        let (folder, parent) = open_folder(folder, self.path.parent())?;
        match rustix::fs::mkdirat(&parent, LIBRARY_FOLDER, Mode::from_raw_mode(0o755)) {
            Ok(()) => {}
            Err(Errno::EXIST) => {
                return Err(Refusal::Folder(format!(
                    "{} already holds a {LIBRARY_FOLDER} folder; join it with its code, or pick another folder",
                    folder.display()
                )));
            }
            Err(error) => {
                return Err(Refusal::Folder(format!(
                    "couldn't make the library's folder in {}: {error}",
                    folder.display()
                )));
            }
        }
        let key = random::<KEY_BYTES>().map_err(Refusal::Store)?;
        let joined = Joined {
            library: hex(&random::<16>().map_err(Refusal::Store)?),
            device: device_id().map_err(Refusal::Store)?,
            folder,
            key: hex(&key),
        };
        let header = Header {
            format: FORMAT,
            library: joined.library.clone(),
            check: hex(&check(&key, &joined.library)),
        };
        let library = match open_library(&parent) {
            Ok(library) => library,
            Err(refusal) => {
                undo_create(&parent, None);
                return Err(refusal);
            }
        };
        let written = serde_json::to_vec_pretty(&header)
            .map_err(anyhow::Error::from)
            .and_then(|bytes| write_new(&library, HEADER_FILE, &bytes))
            .and_then(|()| settle(&library));
        if let Err(error) = written {
            undo_create(&parent, None);
            return Err(Refusal::Folder(format!("{error:#}")));
        }
        if let Err(refusal) = self.save(&mut state, Some(joined.clone())) {
            undo_create(&parent, Some(&library));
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
        let (folder, parent) = open_folder(folder, self.path.parent())?;
        let header = read_header(&open_library(&parent)?)?;
        if !holds_key(&key, &header) {
            return Err(Refusal::WrongCode(
                "that code isn't this library's; check it against the one create showed",
            ));
        }
        let joined = Joined {
            library: header.library,
            device: device_id().map_err(Refusal::Store)?,
            folder,
            key: hex(&key),
        };
        self.save(&mut state, Some(joined.clone()))?;
        Ok(joined.status())
    }

    /// The code create showed, again: a create whose answer was lost still turned sync on.
    pub fn code(&self) -> Result<SyncCode, Refusal> {
        let state = self.lock();
        let joined = state.joined.as_ref().ok_or(Refusal::Off)?;
        let key = unhex::<KEY_BYTES>(&joined.key).ok_or_else(|| {
            Refusal::Store(anyhow::anyhow!(
                "the key in {} isn't one this engine wrote",
                self.path.display()
            ))
        })?;
        Ok(SyncCode { code: code(&key) })
    }

    /// Forgets the key; the library on this engine and in the folder stay as they are.
    pub fn leave(&self) -> Result<SyncStatus, Refusal> {
        let mut state = self.lock();
        if state.joined.is_none() {
            return Err(Refusal::Off);
        }
        self.save(&mut state, None)?;
        *self.report.lock().unwrap_or_else(PoisonError::into_inner) = Report::default();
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
            last_pass: None,
            conflicts: Vec::new(),
            macs: None,
            media: Vec::new(),
            left_out: Vec::new(),
            newer: Vec::new(),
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

/// The folder with no links left in its path, so the library stays where it was made even if a
/// link along the way is later pointed elsewhere, and a handle to it.
/// The engine's own home is refused, since no other Mac syncs it.
fn open_folder(folder: &str, home: Option<&Path>) -> Result<(PathBuf, OwnedFd), Refusal> {
    let missing = || Refusal::Folder("that folder doesn't exist on this Mac".into());
    if !Path::new(folder).is_absolute() {
        return Err(Refusal::Folder(
            "the folder must be an absolute path".into(),
        ));
    }
    let flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC;
    let handle = rustix::fs::open(folder, flags, Mode::empty()).map_err(|error| match error {
        Errno::NOENT => missing(),
        Errno::ACCESS | Errno::PERM => Refusal::Folder(
            "LivePresenter isn't allowed to read that folder; allow it in System Settings › Privacy & Security".into(),
        ),
        Errno::NOTDIR => Refusal::Folder("that's a file, not a folder".into()),
        Errno::NAMETOOLONG => Refusal::Folder("that folder's path is too long".into()),
        error => Refusal::Folder(format!("couldn't open that folder: {error}")),
    })?;
    let resolved = path_of(&handle).ok_or_else(|| {
        if cfg!(target_os = "macos") {
            missing()
        } else {
            Refusal::Folder("couldn't find where that folder really is on this computer".into())
        }
    })?;
    if let Some(home) = home.and_then(|home| fs::canonicalize(home).ok())
        && resolved.starts_with(&home)
    {
        return Err(Refusal::Folder(
            "that's inside LivePresenter's own folder, which no other Mac syncs; pick a folder in iCloud Drive, Dropbox or a shared drive".into(),
        ));
    }
    Ok((resolved, handle))
}

#[cfg(target_os = "macos")]
fn path_of(handle: &OwnedFd) -> Option<PathBuf> {
    let path = rustix::fs::getpath(handle).ok()?;
    path.into_string().ok().map(PathBuf::from)
}

#[cfg(target_os = "linux")]
fn path_of(handle: &OwnedFd) -> Option<PathBuf> {
    use std::os::fd::AsRawFd;
    let path = fs::read_link(format!("/proc/self/fd/{}", handle.as_raw_fd())).ok()?;
    let text = path.to_str()?;
    if text.ends_with(" (deleted)") {
        return None;
    }
    Some(path)
}

/// Everything in the library's folder is reached through this handle, never by path, so a link or
/// another folder swapped in for it after the check is never followed.
fn open_library(parent: &OwnedFd) -> Result<OwnedFd, Refusal> {
    rustix::fs::openat(
        parent,
        LIBRARY_FOLDER,
        OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    )
    .map_err(|error| match error {
        Errno::NOENT => Refusal::Folder(format!(
            "there's no {LIBRARY_FOLDER} folder in that folder; give the folder create was given, as this Mac sees it"
        )),
        Errno::LOOP | Errno::NOTDIR => Refusal::Folder(format!(
            "{LIBRARY_FOLDER} there is a link or a file, not the folder LivePresenter made"
        )),
        error => Refusal::Folder(format!("couldn't open {LIBRARY_FOLDER}: {error}")),
    })
}

/// Takes back only what create wrote. The folder goes only if it is then empty, so a folder
/// swapped in for it, or one a folder service filled meanwhile, is never deleted.
fn undo_create(parent: &OwnedFd, library: Option<&OwnedFd>) {
    if let Some(library) = library {
        let _ = rustix::fs::unlinkat(library, HEADER_FILE, AtFlags::empty());
    }
    let _ = rustix::fs::unlinkat(parent, LIBRARY_FOLDER, AtFlags::REMOVEDIR);
}

/// Written whole to a hidden name and then moved to `name` only if nothing is there, so a folder
/// service never uploads half a file and nothing already in the folder is replaced; the dot keeps
/// the services from syncing the unfinished file. It reaches the disk but may wait in the drive's
/// cache until `settle`, so a pass writing thousands of records flushes the drive once, not each.
/// Written whole to a hidden name, then moved over whatever `name` holds: for a file at a name
/// only the key makes that someone without it broke.
fn write_over(folder: &OwnedFd, name: &str, bytes: &[u8]) -> Result<()> {
    let unfinished = format!(".{name}.{}.partial", hex(&random::<8>()?));
    let written = rustix::fs::openat(
        folder,
        unfinished.as_str(),
        OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::from_raw_mode(0o644),
    )
    .map_err(std::io::Error::from)
    .and_then(|fd| {
        let mut file = fs::File::from(fd);
        file.write_all(bytes)
            .and_then(|()| rustix::fs::fsync(&file).map_err(std::io::Error::from))
    })
    .and_then(|()| {
        rustix::fs::renameat(folder, unfinished.as_str(), folder, name)
            .map_err(std::io::Error::from)
    });
    let _ = rustix::fs::unlinkat(folder, unfinished.as_str(), AtFlags::empty());
    written.with_context(|| format!("replacing {name}"))
}

fn write_new(folder: &OwnedFd, name: &str, bytes: &[u8]) -> Result<()> {
    let unfinished = format!(".{name}.{}.partial", hex(&random::<8>()?));
    let written = rustix::fs::openat(
        folder,
        unfinished.as_str(),
        OFlags::WRONLY | OFlags::CREATE | OFlags::EXCL | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::from_raw_mode(0o644),
    )
    .map_err(std::io::Error::from)
    .and_then(|fd| {
        let mut file = fs::File::from(fd);
        file.write_all(bytes)
            .and_then(|()| rustix::fs::fsync(&file).map_err(std::io::Error::from))
    })
    .and_then(|()| {
        let moved = rustix::fs::renameat_with(
            folder,
            unfinished.as_str(),
            folder,
            name,
            RenameFlags::NOREPLACE,
        );
        match moved {
            // Some network volumes can't rename without replacing; a link still refuses to.
            Err(Errno::NOTSUP | Errno::INVAL) => {
                rustix::fs::linkat(folder, unfinished.as_str(), folder, name, AtFlags::empty())
            }
            moved => moved,
        }
        .map_err(std::io::Error::from)
    });
    let _ = rustix::fs::unlinkat(folder, unfinished.as_str(), AtFlags::empty());
    written.with_context(|| format!("writing {name}"))
}

/// Flushes the drive's cache, so every record `write_new` wrote survives a power cut.
fn settle(folder: &OwnedFd) -> Result<()> {
    #[cfg(target_vendor = "apple")]
    let flushed = rustix::fs::fcntl_fullfsync(folder);
    #[cfg(not(target_vendor = "apple"))]
    let flushed = rustix::fs::fsync(folder);
    flushed.context("flushing the library folder to disk")
}

fn read_header(library: &OwnedFd) -> Result<Header, Refusal> {
    let foreign = || Refusal::Folder(format!("{HEADER_FILE} there isn't one LivePresenter wrote"));
    let fd = match rustix::fs::openat(
        library,
        HEADER_FILE,
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
        Mode::empty(),
    ) {
        Ok(fd) => fd,
        Err(Errno::NOENT) => {
            let placeholder = format!(".{HEADER_FILE}.icloud");
            return Err(
                if rustix::fs::statat(library, placeholder.as_str(), AtFlags::SYMLINK_NOFOLLOW)
                    .is_ok()
                {
                    Refusal::Folder(format!(
                        "iCloud Drive hasn't downloaded {HEADER_FILE} to this Mac yet; wait for it, then join again"
                    ))
                } else {
                    Refusal::Folder(format!(
                        "there's no {HEADER_FILE} in {LIBRARY_FOLDER}; it may not have synced to this Mac yet"
                    ))
                },
            );
        }
        Err(_) => return Err(foreign()),
    };
    let file = fs::File::from(fd);
    if !file.metadata().is_ok_and(|metadata| metadata.is_file()) {
        return Err(foreign());
    }
    let mut bytes = Vec::new();
    file.take(HEADER_MAX_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| foreign())?;
    if bytes.len() as u64 > HEADER_MAX_BYTES {
        return Err(foreign());
    }
    let format = file_format(&bytes);
    if let Some(format) = format
        && format > FORMAT
    {
        return Err(Refusal::Folder(format!(
            "that library was made by a newer LivePresenter (format {format}); update this one first"
        )));
    }
    let header: Header = serde_json::from_slice(&bytes).map_err(|error| {
        if format.is_some() && from_newer(&error) {
            Refusal::Folder(
                "that library was made by a newer LivePresenter; update this one first".to_owned(),
            )
        } else {
            foreign()
        }
    })?;
    if header.format != FORMAT {
        return Err(foreign());
    }
    if unhex::<16>(&header.library).is_none() {
        return Err(foreign());
    }
    Ok(header)
}

fn holds_key(key: &[u8; KEY_BYTES], header: &Header) -> bool {
    let mut mac = keyed(key);
    mac.update(CHECK_LABEL);
    mac.update(header.library.as_bytes());
    unhex::<32>(&header.check).is_some_and(|expected| mac.verify_slice(&expected).is_ok())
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

/// Lower the later it is made, since the higher id wins a tie: a Mac that joins with its own item
/// under a shared item's id loses to the one that shared it first. Nearly every id that older
/// versions picked at random is higher still.
fn device_id() -> Result<String> {
    let now = u32::try_from(jiff::Timestamp::now().as_second())?;
    let left = u32::MAX - now;
    Ok(format!("00{left:08x}{}", hex(&random::<3>()?)))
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
    let bytes = (0..N)
        .map(|at| u8::from_str_radix(text.get(at * 2..at * 2 + 2)?, 16).ok())
        .collect::<Option<Vec<u8>>>()?;
    bytes.try_into().ok()
}
