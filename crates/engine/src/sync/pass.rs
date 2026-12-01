//! One sync pass between this engine's library and the shared folder. Each engine writes only new
//! files it names itself, `items/<item>/<device>-<lamport>.lpsync`, so a folder service never has
//! two writers for one file, and an item's record with the highest (lamport, device) wins on
//! every engine.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::Read as _;
use std::os::fd::OwnedFd;
use std::path::Path;

use anyhow::{Context, Result, anyhow};
use chacha20poly1305::aead::Aead;
use chacha20poly1305::{KeyInit as _, XChaCha20Poly1305, XNonce};
use hmac::Mac;
use livepresenter_api::Theme;
use livepresenter_api::sync::SyncPass;
use rustix::fs::{Dir, Mode, OFlags};
use rustix::io::Errno;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::{
    Joined, KEY_BYTES, Refusal, hex, holds_key, keyed, open_library, random, read_header, unhex,
    write_new,
};
use crate::home::{parse_own_file, replace_own_file};
use crate::shelf::{Shelf, Shelved, digest_of};
use crate::songs::Songs;
use crate::themes::Themes;
use crate::tokens::{digest_bytes, read_if_present};

const ITEMS: &str = "items";
const SUFFIX: &str = ".lpsync";
const FORMAT: u8 = 1;
const NONCE_BYTES: usize = 24;
const RECORD_MAX_BYTES: u64 = 1024 * 1024;
/// Caps on what one pass reads, so a folder stuffed with files can't stall the engine.
const ENTRIES_MAX: usize = 20_000;
const RECORDS_PER_PASS: usize = 10_000;
/// Far below `u64::MAX`, so no record can take the last lamport and freeze an item.
const LAMPORT_MAX: u64 = 1 << 48;
const NAME_LABEL: &[u8] = b"livepresenter sync v1 name";
const DATA_LABEL: &[u8] = b"livepresenter sync v1 data";

/// What this engine knows of the folder, kept in `sync-state.json`.
#[derive(Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Memory {
    library: String,
    items: BTreeMap<String, Known>,
    #[serde(skip)]
    on_disk: Option<String>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Known {
    kind: Kind,
    id: String,
    /// The winning record so far.
    lamport: u64,
    device: String,
    /// The item as this engine last synced it, or None when it had none.
    digest: Option<String>,
    seen: BTreeSet<String>,
}

#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum Kind {
    Song,
    Playlist,
    Theme,
}

/// A record's plaintext.
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Record {
    kind: Kind,
    id: String,
    device: String,
    lamport: u64,
    value: Option<Value>,
}

struct Local {
    kind: Kind,
    id: String,
    value: Value,
    digest: String,
}

struct Keys {
    name: [u8; 32],
    data: XChaCha20Poly1305,
}

impl Known {
    fn new(kind: Kind, id: &str) -> Self {
        Self {
            kind,
            id: id.to_owned(),
            lamport: 0,
            device: String::new(),
            digest: None,
            seen: BTreeSet::new(),
        }
    }
}

impl Memory {
    pub(super) fn load(path: &Path) -> Result<Self> {
        let Some(bytes) = read_if_present(path)? else {
            return Ok(Self::default());
        };
        let mut memory: Self = parse_own_file(&bytes)?;
        memory.on_disk = Some(digest_bytes(&bytes));
        Ok(memory)
    }

    fn save(&mut self, path: &Path) -> Result<()> {
        let bytes = serde_json::to_vec(self)?;
        self.on_disk = Some(replace_own_file(path, self.on_disk.as_deref(), &bytes)?);
        Ok(())
    }
}

pub(super) fn run(
    joined: &Joined,
    memory: &mut Memory,
    path: &Path,
    songs: &Songs,
    themes: &Themes,
) -> Result<SyncPass, Refusal> {
    let key = unhex::<KEY_BYTES>(&joined.key)
        .ok_or_else(|| Refusal::Store(anyhow!("the key file is damaged")))?;
    let library = open_joined(joined, &key)?;
    let items = subfolder(&library, ITEMS)?;
    let keys = Keys::new(&key);
    if memory.library != joined.library {
        *memory = Memory {
            library: joined.library.clone(),
            on_disk: memory.on_disk.take(),
            ..Memory::default()
        };
    }
    let mut done = SyncPass::default();
    let pulled = pull(
        &keys,
        &items,
        memory,
        &local(&keys, songs, themes),
        songs,
        themes,
        &mut done,
    );
    let pushed = pulled.and_then(|()| {
        push(
            &keys,
            &joined.device,
            &items,
            memory,
            local(&keys, songs, themes),
            &mut done,
        )
    });
    memory.save(path).map_err(Refusal::Store)?;
    pushed.map(|()| done)
}

/// The folder still holds the library this engine joined, under the same key.
fn open_joined(joined: &Joined, key: &[u8; KEY_BYTES]) -> Result<OwnedFd, Refusal> {
    let parent = rustix::fs::open(
        &joined.folder,
        OFlags::RDONLY | OFlags::DIRECTORY | OFlags::CLOEXEC,
        Mode::empty(),
    )
    .map_err(|_| {
        Refusal::Folder(format!(
            "{} isn't on this Mac now; check the service that syncs it",
            joined.folder.display()
        ))
    })?;
    let library = open_library(&parent)?;
    let header = read_header(&library)?;
    if header.library != joined.library || !holds_key(key, &header) {
        return Err(Refusal::Folder(
            "the folder holds another library now; leave, then join it with its code".into(),
        ));
    }
    Ok(library)
}

fn subfolder(parent: &OwnedFd, name: &str) -> Result<OwnedFd, Refusal> {
    match rustix::fs::mkdirat(parent, name, Mode::from_raw_mode(0o755)) {
        Ok(()) | Err(Errno::EXIST) => {}
        Err(error) => return Err(Refusal::Folder(format!("couldn't make {name}: {error}"))),
    }
    open_dir(parent, name)
        .map_err(|_| Refusal::Folder(format!("{name} in the library is a link or a file")))
}

fn open_dir(parent: &OwnedFd, name: &str) -> rustix::io::Result<OwnedFd> {
    let flags = OFlags::RDONLY | OFlags::DIRECTORY | OFlags::NOFOLLOW | OFlags::CLOEXEC;
    rustix::fs::openat(parent, name, flags, Mode::empty())
}

fn names(folder: &OwnedFd) -> Result<Vec<String>, Refusal> {
    let unreadable = |error: Errno| Refusal::Folder(format!("couldn't list the library: {error}"));
    let mut names = Vec::new();
    for entry in Dir::read_from(folder).map_err(unreadable)? {
        let entry = entry.map_err(unreadable)?;
        if names.len() >= ENTRIES_MAX {
            break;
        }
        if let Ok(name) = entry.file_name().to_str()
            && name != "."
            && name != ".."
        {
            names.push(name.to_owned());
        }
    }
    names.sort();
    Ok(names)
}

impl Keys {
    fn new(key: &[u8; KEY_BYTES]) -> Self {
        let derive = |label: &[u8]| -> [u8; 32] {
            let mut mac = keyed(key);
            mac.update(label);
            mac.finalize().into_bytes().into()
        };
        Self {
            name: derive(NAME_LABEL),
            data: XChaCha20Poly1305::new(&derive(DATA_LABEL).into()),
        }
    }

    /// The item's folder: a keyed hash, so the folder service sees neither kinds nor ids.
    fn folder(&self, kind: Kind, id: &str) -> String {
        let mut mac = keyed(&self.name);
        mac.update(kind.name().as_bytes());
        mac.update(&[0]);
        mac.update(id.as_bytes());
        hex(mac.finalize().into_bytes().get(..16).unwrap_or_default())
    }

    fn seal(&self, plain: &[u8]) -> Result<Vec<u8>> {
        let nonce = random::<NONCE_BYTES>()?;
        let sealed = self
            .data
            .encrypt(&XNonce::from(nonce), plain)
            .map_err(|_| anyhow!("couldn't encrypt a record"))?;
        Ok([&[FORMAT][..], &nonce, &sealed].concat())
    }

    fn open(&self, bytes: &[u8]) -> Option<Vec<u8>> {
        let (&format, rest) = bytes.split_first()?;
        let (nonce, sealed) = rest.split_at_checked(NONCE_BYTES)?;
        let nonce: [u8; NONCE_BYTES] = nonce.try_into().ok()?;
        (format == FORMAT).then_some(())?;
        self.data.decrypt(&XNonce::from(nonce), sealed).ok()
    }
}

impl Kind {
    fn name(self) -> &'static str {
        match self {
            Self::Song => "song",
            Self::Playlist => "playlist",
            Self::Theme => "theme",
        }
    }
}

/// What this engine holds now, by item folder.
fn local(keys: &Keys, songs: &Songs, themes: &Themes) -> BTreeMap<String, Local> {
    fn entry<T: Serialize>(keys: &Keys, kind: Kind, id: String, item: &T) -> (String, Local) {
        let local = Local {
            kind,
            value: serde_json::to_value(item).unwrap_or_default(),
            digest: digest_of(item),
            id,
        };
        (keys.folder(kind, &local.id), local)
    }
    let (library, playlists) = songs.synced();
    let songs = library.all().into_iter();
    let playlists = playlists.all().into_iter();
    songs
        .map(|song| entry(keys, Kind::Song, song.id().to_string(), &song))
        .chain(playlists.map(|list| entry(keys, Kind::Playlist, list.id().to_string(), &list)))
        .chain(
            themes
                .imported()
                .into_iter()
                .map(|theme| entry(keys, Kind::Theme, theme.id.as_str().to_owned(), &theme)),
        )
        .collect()
}

fn pull(
    keys: &Keys,
    items: &OwnedFd,
    memory: &mut Memory,
    local: &BTreeMap<String, Local>,
    songs: &Songs,
    themes: &Themes,
    done: &mut SyncPass,
) -> Result<(), Refusal> {
    let mut budget = RECORDS_PER_PASS;
    for folder in names(items)? {
        if folder.len() != 32 || unhex::<16>(&folder).is_none() {
            continue;
        }
        let Ok(records) = open_dir(items, &folder) else {
            done.refused += 1;
            continue;
        };
        let seen = memory.items.get(&folder).map(|known| &known.seen);
        let mut here = local.get(&folder).map(|item| item.digest.clone());
        let fresh: Vec<String> = names(&records)?
            .into_iter()
            .filter(|name| !name.starts_with('.') && name.ends_with(SUFFIX))
            .filter(|name| seen.is_none_or(|seen| !seen.contains(name)))
            .collect();
        for name in fresh {
            let Some(left) = budget.checked_sub(1) else {
                return Ok(());
            };
            budget = left;
            let Some(record) = read_record(keys, &records, &folder, &name) else {
                done.refused += 1;
                continue;
            };
            match take(
                memory,
                &folder,
                name,
                record,
                here.as_deref(),
                songs,
                themes,
            ) {
                Taken::Applied => {
                    done.applied += 1;
                    here = memory
                        .items
                        .get(&folder)
                        .and_then(|known| known.digest.clone());
                }
                Taken::Refused => done.refused += 1,
                Taken::Seen => {}
            }
        }
    }
    Ok(())
}

/// The record, if it opens with the key and names an item whose folder this is. Its file name
/// isn't trusted: a folder service renames copies, and a copy is only ever a record already known.
fn read_record(keys: &Keys, records: &OwnedFd, folder: &str, name: &str) -> Option<Record> {
    let fd = rustix::fs::openat(
        records,
        name,
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
        Mode::empty(),
    )
    .ok()?;
    let file = fs::File::from(fd);
    file.metadata().ok()?.is_file().then_some(())?;
    let mut bytes = Vec::new();
    file.take(RECORD_MAX_BYTES + 1)
        .read_to_end(&mut bytes)
        .ok()?;
    (bytes.len() as u64 <= RECORD_MAX_BYTES).then_some(())?;
    let record: Record = serde_json::from_slice(&keys.open(&bytes)?).ok()?;
    (keys.folder(record.kind, &record.id) == folder
        && unhex::<8>(&record.device).is_some()
        && (1..LAMPORT_MAX).contains(&record.lamport))
    .then_some(record)
}

enum Taken {
    Applied,
    Refused,
    Seen,
}

fn take(
    memory: &mut Memory,
    folder: &str,
    name: String,
    record: Record,
    here: Option<&str>,
    songs: &Songs,
    themes: &Themes,
) -> Taken {
    let known = memory
        .items
        .entry(folder.to_owned())
        .or_insert_with(|| Known::new(record.kind, &record.id));
    if (record.lamport, &record.device) <= (known.lamport, &known.device) {
        known.seen.insert(name);
        return Taken::Seen;
    }
    // Changed here since the last pass: this engine's edit goes out next, above this record.
    if here != known.digest.as_deref() {
        known.lamport = record.lamport;
        known.device = record.device;
        known.seen.insert(name);
        return Taken::Seen;
    }
    match apply(record.kind, &record.id, here, record.value, songs, themes) {
        Ok(digest) => {
            known.lamport = record.lamport;
            known.device = record.device;
            known.digest = digest;
            known.seen.insert(name);
            Taken::Applied
        }
        Err(error) => {
            tracing::warn!(item = folder, %error, "refused a synced change; trying it again next pass");
            Taken::Refused
        }
    }
}

/// Parses the value through the same types and rules as the API, so a record can only make
/// what a person could have typed.
fn apply(
    kind: Kind,
    id: &str,
    expected: Option<&str>,
    value: Option<Value>,
    songs: &Songs,
    themes: &Themes,
) -> Result<Option<String>, String> {
    fn onto<T: Shelved>(
        shelf: &Shelf<T>,
        id: &str,
        expected: Option<&str>,
        value: Option<Value>,
    ) -> Result<Option<String>, String> {
        let item = value
            .map(serde_json::from_value::<T>)
            .transpose()
            .map_err(|error| error.to_string())?;
        let digest = item.as_ref().map(digest_of);
        shelf
            .replace_synced(id, expected, item)
            .map_err(|error| error.to_string())?;
        Ok(digest)
    }
    let (library, playlists) = songs.synced();
    match kind {
        Kind::Song => onto(library, id, expected, value),
        Kind::Playlist => onto(playlists, id, expected, value),
        Kind::Theme => {
            let theme = value
                .map(serde_json::from_value::<Theme>)
                .transpose()
                .map_err(|error| error.to_string())?;
            let digest = theme.as_ref().map(digest_of);
            themes.replace_synced(id, expected, theme)?;
            Ok(digest)
        }
    }
}

fn push(
    keys: &Keys,
    device: &str,
    items: &OwnedFd,
    memory: &mut Memory,
    local: BTreeMap<String, Local>,
    done: &mut SyncPass,
) -> Result<(), Refusal> {
    let gone: Vec<String> = memory
        .items
        .iter()
        .filter(|(folder, known)| known.digest.is_some() && !local.contains_key(*folder))
        .map(|(folder, _)| folder.clone())
        .collect();
    for (folder, item) in local {
        let known = memory.items.get(&folder);
        if known.is_some_and(|known| known.digest.as_deref() == Some(item.digest.as_str())) {
            continue;
        }
        let change = (item.kind, item.id, Some((item.value, item.digest)));
        write_record(keys, device, items, memory, &folder, change)?;
        done.pushed += 1;
    }
    for folder in gone {
        let Some(known) = memory.items.get(&folder) else {
            continue;
        };
        let (kind, id) = (known.kind, known.id.clone());
        write_record(keys, device, items, memory, &folder, (kind, id, None))?;
        done.pushed += 1;
    }
    Ok(())
}

fn write_record(
    keys: &Keys,
    device: &str,
    items: &OwnedFd,
    memory: &mut Memory,
    folder: &str,
    (kind, id, value): (Kind, String, Option<(Value, String)>),
) -> Result<(), Refusal> {
    let known = memory
        .items
        .entry(folder.to_owned())
        .or_insert_with(|| Known::new(kind, &id));
    let lamport = known.lamport + 1;
    let (value, digest) = value.unzip();
    let record = Record {
        kind,
        id,
        device: device.to_owned(),
        lamport,
        value,
    };
    let name = format!("{device}-{lamport}{SUFFIX}");
    let written = serde_json::to_vec(&record)
        .context("writing a record")
        .and_then(|plain| keys.seal(&plain))
        .and_then(|sealed| {
            let records = subfolder(items, folder).map_err(|refusal| anyhow!("{refusal}"))?;
            write_new(&records, &name, &sealed)
        });
    written.map_err(|error| Refusal::Folder(format!("{error:#}")))?;
    known.lamport = lamport;
    device.clone_into(&mut known.device);
    known.digest = digest;
    known.seen.insert(name);
    Ok(())
}
