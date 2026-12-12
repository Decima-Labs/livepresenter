//! One sync pass between this engine's library and the shared folder. Each engine writes only new
//! files it names itself, `items/<item>/<device>-<lamport>-<salt>.lpsync`, so a folder service
//! never has two writers for one file, and an item's record with the highest (lamport, device)
//! wins on every engine.

use livepresenter_api::wording::THIS_COMPUTER;
use std::collections::{BTreeMap, BTreeSet, VecDeque};
use std::fs;
use std::io::Read as _;
use std::os::fd::OwnedFd;
use std::path::Path;

use anyhow::{Context, Result, anyhow};
use chacha20poly1305::aead::{Aead, Payload};
use chacha20poly1305::{KeyInit as _, XChaCha20Poly1305, XNonce};
use hmac::Mac;
use livepresenter_api::Theme;
use livepresenter_api::library::Playlist;
use livepresenter_api::songs::Song;
use livepresenter_api::sync::{SyncConflict, SyncKind as Kind, SyncMedia, SyncPass};
use rustix::fs::{Dir, Mode, OFlags};
use rustix::io::Errno;
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use super::{
    Joined, KEY_BYTES, Refusal, hex, holds_key, keyed, open_library, random, read_header, settle,
    unhex, write_new,
};
use crate::home::{parse_own_file, replace_own_file};
use crate::media::Media;
use crate::shelf::{Shelf, Shelved, digest_of};
use crate::songs::Songs;
use crate::themes::Themes;
use crate::tokens::{digest_bytes, read_if_present};

const ITEMS: &str = "items";
const SUFFIX: &str = ".lpsync";
const FORMAT: u8 = 1;
const NONCE_BYTES: usize = 24;
/// What sealing adds to the plain bytes: the format byte, the nonce and the tag.
pub(super) const SEAL_OVERHEAD: u64 = 1 + NONCE_BYTES as u64 + 16;
const RECORD_MAX_BYTES: u64 = 1024 * 1024;
/// Caps on what one pass reads, so a folder stuffed with files can't stall the engine.
const ENTRIES_MAX: usize = 20_000;
const RECORDS_PER_PASS: usize = 10_000;
/// Far below `u64::MAX`, so counting on from any record never overflows.
const LAMPORT_MAX: u64 = 1 << 48;
/// Record files remembered as read, so a stuffed folder costs one read per file and the state
/// stays well under the size an engine's own file may be.
const READ_MAX: usize = 100_000;
const CONFLICTS_MAX: usize = 20;
/// Far more computers than a church shares a library between, so the state stays small.
const DEVICES_MAX: usize = 1000;
const NAME_LABEL: &[u8] = b"livepresenter sync v1 name";
const DATA_LABEL: &[u8] = b"livepresenter sync v1 data";

/// What this engine knows of the folder, kept in `sync-state.json`.
#[derive(Default, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Memory {
    library: String,
    /// The device the conflicts were seen as; a rejoin is a new device, whose list starts empty.
    #[serde(default)]
    device: String,
    items: BTreeMap<String, Known>,
    #[serde(default)]
    pub(super) conflicts: VecDeque<SyncConflict>,
    /// Keyed hashes of the record files already read, whatever they held, so none is read again.
    #[serde(default)]
    read: BTreeSet<String>,
    /// The engines whose records opened with the key, this one included once it runs a pass;
    /// a rejoin drops the id it left.
    #[serde(default)]
    devices: BTreeSet<String>,
    #[serde(skip)]
    on_disk: Option<String>,
    /// What the last pass found still arriving of the media the shared items use.
    #[serde(skip)]
    pub(super) arriving: Vec<SyncMedia>,
    /// Keyed hashes of the media manifests whose items the media library refused to keep, so
    /// their chunks aren't fetched and assembled again every pass.
    #[serde(default)]
    pub(super) refused_media: BTreeSet<String>,
    /// How far through the shared media's chunks the passes have got opening each to check it.
    #[serde(default)]
    pub(super) media_audit: u64,
    /// The shared media's chunks as stat last found them once they opened, keyed by their place
    /// in the folder, so only a chunk that changed is opened again.
    #[serde(default)]
    pub(super) media_seen: BTreeMap<String, super::carry::Seen>,
}

#[derive(Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Known {
    kind: Kind,
    id: String,
    /// The winning record so far.
    lamport: u64,
    device: String,
    /// The item as this engine last synced it, or None when it had none.
    digest: Option<String>,
    #[serde(default)]
    title: Option<String>,
    /// The engine whose concurrent edit this engine's next record replaces.
    #[serde(default)]
    dropping: Option<String>,
    /// The losing record of the last tie noted, as lamport and device: copies of it under other
    /// names tell of the same conflict.
    #[serde(default)]
    tied: Option<(u64, String)>,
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
    /// The engine whose concurrent edit this record replaced, so every engine shows the conflict.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    dropped: Option<String>,
}

struct Local {
    kind: Kind,
    id: String,
    value: Value,
    digest: String,
}

pub(super) struct Keys {
    pub(super) name: [u8; 32],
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
            title: None,
            dropping: None,
            tied: None,
        }
    }

    fn conflict(&self, kept: &str, dropped: String) -> SyncConflict {
        SyncConflict {
            kind: self.kind,
            id: self.id.clone(),
            title: self.title.clone(),
            kept: kept.to_owned(),
            dropped,
            at: jiff::Timestamp::now().to_string(),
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

    /// The state, or a fresh one when the file is damaged: it only caches what the folder holds,
    /// and a pass from nothing takes each item back without writing over anything newer.
    pub(super) fn load_or_rebuild(path: &Path) -> Self {
        Self::load(path).unwrap_or_else(|error| {
            let aside = path.with_extension("json.damaged");
            match fs::rename(path, &aside) {
                Ok(()) => tracing::warn!(error = format!("{error:#}"), aside = %aside.display(), "moved a damaged sync state aside; the next pass rebuilds it"),
                Err(moved) => tracing::warn!(error = format!("{error:#}"), %moved, "couldn't move a damaged sync state aside"),
            }
            Self::default()
        })
    }

    pub(super) fn library(&self) -> &str {
        &self.library
    }

    fn note(&mut self, conflict: SyncConflict) {
        self.conflicts.push_front(conflict);
        self.conflicts.truncate(CONFLICTS_MAX);
    }

    /// How many engines share the library, as far as their records show.
    pub(super) fn macs(&self) -> Option<u32> {
        u32::try_from(self.devices.len()).ok().filter(|n| *n > 0)
    }

    fn saw(&mut self, device: &str) {
        if self.devices.len() < DEVICES_MAX && !self.devices.contains(device) {
            self.devices.insert(device.to_owned());
        }
    }

    fn remember(&mut self, mark: String) {
        if self.read.len() < READ_MAX {
            self.read.insert(mark);
        }
    }

    fn save(&mut self, path: &Path) -> Result<()> {
        let bytes = serde_json::to_vec(self)?;
        if self.on_disk.as_deref() == Some(digest_bytes(&bytes).as_str()) {
            return Ok(());
        }
        self.on_disk = Some(replace_own_file(path, self.on_disk.as_deref(), &bytes)?);
        Ok(())
    }
}

pub(super) fn run(
    joined: &Joined,
    memory: &mut Memory,
    path: &Path,
    (songs, themes, media): (&Songs, &Themes, &Media),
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
    if memory.device != joined.device {
        let gone = std::mem::take(&mut memory.device);
        memory.devices.remove(&gone);
        memory.device.clone_from(&joined.device);
        memory.conflicts.clear();
    }
    memory.saw(&joined.device);
    let mut done = SyncPass::default();
    let before = memory.clone();
    let pulled = pull(
        &keys,
        &items,
        memory,
        &local(&keys, songs, themes),
        songs,
        themes,
        &mut done,
    );
    let (shelf, playlists) = songs.synced();
    let kept = shelf.keep_synced().and_then(|()| playlists.keep_synced());
    let pulled = match kept {
        Ok(()) => pulled,
        Err(error) => {
            // Read again next pass: what this one took is still only in memory.
            *memory = before;
            Err(Refusal::Store(error.into()))
        }
    };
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
    let carried = pushed.and_then(|()| {
        super::carry::run(
            &keys,
            &library,
            path,
            (songs, media),
            (
                &mut memory.refused_media,
                &mut memory.media_audit,
                &mut memory.media_seen,
            ),
        )
    });
    if let Ok(arriving) = &carried {
        memory.arriving.clone_from(arriving);
    }
    memory.save(path).map_err(Refusal::Store)?;
    carried.map(|_| done)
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
            "{} isn't on {THIS_COMPUTER} now; check the service that syncs it",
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

pub(super) fn subfolder(parent: &OwnedFd, name: &str) -> Result<OwnedFd, Refusal> {
    match rustix::fs::mkdirat(parent, name, Mode::from_raw_mode(0o755)) {
        Ok(()) | Err(Errno::EXIST) => {}
        Err(error) => return Err(Refusal::Folder(format!("couldn't make {name}: {error}"))),
    }
    open_dir(parent, name)
        .map_err(|_| Refusal::Folder(format!("{name} in the library is a link or a file")))
}

pub(super) fn open_dir(parent: &OwnedFd, name: &str) -> rustix::io::Result<OwnedFd> {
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
        mac.update(kind_name(kind).as_bytes());
        mac.update(&[0]);
        mac.update(id.as_bytes());
        hex(mac.finalize().into_bytes().get(..16).unwrap_or_default())
    }

    /// A record file's mark in `Memory::read`.
    fn mark(&self, folder: &str, name: &str) -> String {
        let mut mac = keyed(&self.name);
        mac.update(b"read\0");
        mac.update(folder.as_bytes());
        mac.update(b"/");
        mac.update(name.as_bytes());
        hex(mac.finalize().into_bytes().get(..8).unwrap_or_default())
    }

    pub(super) fn seal(&self, plain: &[u8]) -> Result<Vec<u8>> {
        let nonce = random::<NONCE_BYTES>()?;
        let sealed = self
            .data
            .encrypt(&XNonce::from(nonce), plain)
            .map_err(|_| anyhow!("couldn't encrypt a record"))?;
        Ok([&[FORMAT][..], &nonce, &sealed].concat())
    }

    /// Sealed to the name it is written under, so it opens there alone: sealed bytes copied or
    /// swapped to another name in the folder don't open.
    pub(super) fn seal_at(&self, plain: &[u8], place: &str) -> Result<Vec<u8>> {
        let nonce = random::<NONCE_BYTES>()?;
        let msg = Payload {
            msg: plain,
            aad: place.as_bytes(),
        };
        let sealed = self
            .data
            .encrypt(&XNonce::from(nonce), msg)
            .map_err(|_| anyhow!("couldn't encrypt {place}"))?;
        Ok([&[FORMAT][..], &nonce, &sealed].concat())
    }

    pub(super) fn open_at(&self, bytes: &[u8], place: &str) -> Option<Vec<u8>> {
        let (&format, rest) = bytes.split_first()?;
        let (nonce, sealed) = rest.split_at_checked(NONCE_BYTES)?;
        let nonce: [u8; NONCE_BYTES] = nonce.try_into().ok()?;
        (format == FORMAT).then_some(())?;
        let msg = Payload {
            msg: sealed,
            aad: place.as_bytes(),
        };
        self.data.decrypt(&XNonce::from(nonce), msg).ok()
    }

    pub(super) fn open(&self, bytes: &[u8]) -> Option<Vec<u8>> {
        let (&format, rest) = bytes.split_first()?;
        let (nonce, sealed) = rest.split_at_checked(NONCE_BYTES)?;
        let nonce: [u8; NONCE_BYTES] = nonce.try_into().ok()?;
        (format == FORMAT).then_some(())?;
        self.data.decrypt(&XNonce::from(nonce), sealed).ok()
    }
}

fn kind_name(kind: Kind) -> &'static str {
    match kind {
        Kind::Song => "song",
        Kind::Playlist => "playlist",
        Kind::Theme => "theme",
    }
}

fn title_of(value: Option<&Value>) -> Option<String> {
    let value = value?;
    let title = value.get("title").or_else(|| value.get("name"))?;
    title.as_str().map(str::to_owned)
}

/// The digest the value would leave the item with, None for a deletion; nothing when the value
/// isn't an item of its kind.
fn digest_as(kind: Kind, value: Option<&Value>) -> serde_json::Result<Option<String>> {
    fn typed<T: Serialize + DeserializeOwned>(
        value: Option<&Value>,
    ) -> serde_json::Result<Option<String>> {
        match value {
            None => Ok(None),
            Some(value) => T::deserialize(value).map(|item| Some(digest_of(&item))),
        }
    }
    match kind {
        Kind::Song => typed::<Song>(value),
        Kind::Playlist => typed::<Playlist>(value),
        Kind::Theme => typed::<Theme>(value),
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
    let mut listed = BTreeSet::new();
    let mut whole = true;
    for folder in names(items)? {
        if folder.len() != 32 || unhex::<16>(&folder).is_none() {
            continue;
        }
        let Ok(records) = open_dir(items, &folder) else {
            done.refused += 1;
            continue;
        };
        let mut opened = Vec::new();
        for name in names(&records)? {
            if name.starts_with('.') || !name.ends_with(SUFFIX) {
                continue;
            }
            let mark = keys.mark(&folder, &name);
            if !memory.read.contains(&mark) {
                let Some(left) = budget.checked_sub(1) else {
                    whole = false;
                    break;
                };
                budget = left;
                if let Some(record) = read_record(keys, &records, &folder, &name) {
                    memory.saw(&record.device);
                    opened.push((mark.clone(), record));
                } else {
                    done.refused += 1;
                    memory.remember(mark.clone());
                }
            }
            listed.insert(mark);
        }
        // Oldest first, so an engine without state meets the record its copy came from before any
        // later one, and catching up applies each item once.
        opened.sort_by(|(_, a), (_, b)| (a.lamport, &a.device).cmp(&(b.lamport, &b.device)));
        let mut here = local.get(&folder).map(|item| item.digest.clone());
        let top = opened.last().map_or(0, |(_, record)| record.lamport);
        for (mark, record) in opened {
            // A conflict a later record in this pass already settled is history, not news.
            let settled = record.lamport < top;
            match take(
                memory,
                &folder,
                record,
                here.as_deref(),
                settled,
                songs,
                themes,
            ) {
                Taken::Applied => {
                    done.applied += 1;
                    here = memory
                        .items
                        .get(&folder)
                        .and_then(|known| known.digest.clone());
                    memory.remember(mark);
                }
                Taken::Refused => done.refused += 1,
                Taken::Seen => memory.remember(mark),
            }
        }
        if !whole {
            return Ok(());
        }
    }
    memory.read.retain(|mark| listed.contains(mark));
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
    record: Record,
    here: Option<&str>,
    settled: bool,
    songs: &Songs,
    themes: &Themes,
) -> Taken {
    let known = memory
        .items
        .entry(folder.to_owned())
        .or_insert_with(|| Known::new(record.kind, &record.id));
    let theirs = digest_as(record.kind, record.value.as_ref());
    let same = theirs
        .as_ref()
        .is_ok_and(|theirs| theirs.as_deref() == known.digest.as_deref());
    let at = (record.lamport, record.device.as_str());
    let have = (known.lamport, known.device.as_str());
    // Two engines started from one copied home share a device id, so their records can match in
    // both; the larger digest settles them alike on every engine.
    let twin = at == have && known.dropping.is_none() && !same;
    let tie = record.lamport == known.lamport && !same && (at != have || twin);
    let newer = at > have || twin && theirs.as_ref().ok().and_then(Clone::clone) > known.digest;
    if !newer {
        let loser = (record.lamport, record.device);
        if tie && !settled && known.tied.as_ref() != Some(&loser) {
            let conflict = known.conflict(&known.device, loser.1.clone());
            known.tied = Some(loser);
            memory.note(conflict);
        }
        return Taken::Seen;
    }
    if here != known.digest.as_deref() {
        known.lamport = record.lamport;
        let dropped = record
            .dropped
            .filter(|dropped| unhex::<8>(dropped).is_some() && !settled);
        if same {
            // It holds what this engine last synced, so the edit here loses nothing of theirs.
        } else if theirs.is_ok_and(|theirs| theirs.as_deref() == here) {
            known.digest = here.map(str::to_owned);
            known.title = title_of(record.value.as_ref());
            known.dropping = None;
        } else {
            // Changed here since the last pass: this engine's edit goes out next, above this one.
            known.dropping = Some(record.device.clone());
        }
        known.device = record.device;
        if let Some(dropped) = dropped {
            let conflict = SyncConflict {
                title: title_of(record.value.as_ref()),
                ..known.conflict(&known.device, dropped)
            };
            memory.note(conflict);
        }
        return Taken::Seen;
    }
    let title = title_of(record.value.as_ref());
    match apply(record.kind, &record.id, here, record.value, songs, themes) {
        Ok(digest) => {
            let dropped = if settled {
                None
            } else if tie && digest != known.digest {
                let device = std::mem::take(&mut known.device);
                known.tied = Some((record.lamport, device.clone()));
                Some(device)
            } else {
                record
                    .dropped
                    .filter(|dropped| unhex::<8>(dropped).is_some())
            };
            known.lamport = record.lamport;
            known.device = record.device;
            known.digest = digest;
            known.title = title;
            known.dropping = None;
            if let Some(dropped) = dropped {
                let conflict = known.conflict(&known.device, dropped);
                memory.note(conflict);
            }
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
    ) -> Result<Option<String>, String>
    where
        T::Id: TryFrom<String>,
    {
        let id = T::Id::try_from(id.to_owned()).map_err(|_| format!("{id} isn't an id"))?;
        let item = value
            .map(serde_json::from_value::<T>)
            .transpose()
            .map_err(|error| error.to_string())?;
        let digest = item.as_ref().map(digest_of);
        shelf
            .replace_synced(&id, expected, item)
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
    let gone: Vec<(String, Kind, String)> = memory
        .items
        .iter()
        .filter(|(folder, known)| known.digest.is_some() && !local.contains_key(*folder))
        .map(|(folder, known)| (folder.clone(), known.kind, known.id.clone()))
        .collect();
    let mut changes: Vec<(String, Change)> = Vec::new();
    for (folder, item) in local {
        let known = memory.items.get(&folder);
        if known.is_some_and(|known| known.digest.as_deref() == Some(item.digest.as_str())) {
            continue;
        }
        changes.push((
            folder,
            (item.kind, item.id, Some((item.value, item.digest))),
        ));
    }
    changes.extend(
        gone.into_iter()
            .map(|(folder, kind, id)| (folder, (kind, id, None))),
    );
    let planned: Vec<Planned> = changes
        .into_iter()
        .map(|(folder, change)| plan(device, memory, folder, change))
        .collect();
    let total = planned.len();
    let written = write_all(keys, device, items, &planned);
    let mut failed = 0_usize;
    let mut first = None;
    for (planned, written) in planned.into_iter().zip(written) {
        match written {
            Ok(name) => {
                record_written(keys, device, memory, planned, &name);
                done.pushed += 1;
            }
            Err(error) => {
                failed += 1;
                first.get_or_insert(error);
            }
        }
    }
    if done.pushed > 0 {
        settle(items).map_err(|error| Refusal::Folder(format!("{error:#}")))?;
    }
    // A pass that wrote only some records fails, naming how many it couldn't write, so it never
    // reads as a clean one; those written are remembered, and the next pass tries the rest.
    match first {
        None => Ok(()),
        Some(error) => Err(Refusal::Folder(format!(
            "couldn't write {failed} of {total} records to the folder, so the next pass tries them again: {error}"
        ))),
    }
}

type Change = (Kind, String, Option<(Value, String)>);

/// A record to write, with what the item's memory takes once it is written.
struct Planned {
    folder: String,
    record: Record,
    digest: Option<String>,
    title: Option<String>,
}

fn plan(device: &str, memory: &Memory, folder: String, (kind, id, value): Change) -> Planned {
    let known = memory.items.get(&folder);
    let lamport = known.map_or(0, |known| known.lamport) + 1;
    let dropped = known.and_then(|known| known.dropping.clone());
    let (value, digest) = value.unzip();
    let title = title_of(value.as_ref());
    let record = Record {
        kind,
        id,
        device: device.to_owned(),
        lamport,
        value,
        dropped,
    };
    Planned {
        folder,
        record,
        digest,
        title,
    }
}

/// The most records written at once. Each write waits on the disk, and a big library's first pass
/// writes thousands, so one at a time takes the whole pass past the CLI's wait on a busy computer.
const WRITERS: usize = 8;

/// Writes each planned record, several at once, and gives each one's file name or why it failed,
/// in the order planned.
fn write_all(
    keys: &Keys,
    device: &str,
    items: &OwnedFd,
    planned: &[Planned],
) -> Vec<Result<String, Refusal>> {
    let next = std::sync::atomic::AtomicUsize::new(0);
    let mut written: Vec<(usize, Result<String, Refusal>)> = std::thread::scope(|scope| {
        let workers: Vec<_> = (0..WRITERS.min(planned.len()))
            .map(|_| {
                scope.spawn(|| {
                    let mut mine = Vec::new();
                    loop {
                        let at = next.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
                        let Some(one) = planned.get(at) else {
                            return mine;
                        };
                        mine.push((at, write_record(keys, device, items, one)));
                    }
                })
            })
            .collect();
        workers
            .into_iter()
            .flat_map(|worker| {
                worker.join().unwrap_or_else(|_| {
                    vec![(
                        usize::MAX,
                        Err(Refusal::Folder("a sync writer stopped".into())),
                    )]
                })
            })
            .collect()
    });
    written.sort_by_key(|(at, _)| *at);
    let mut by_place: Vec<Result<String, Refusal>> = Vec::with_capacity(planned.len());
    let mut written = written.into_iter().peekable();
    for at in 0..planned.len() {
        match written.next_if(|(place, _)| *place == at) {
            Some((_, result)) => by_place.push(result),
            None => by_place.push(Err(Refusal::Folder("a sync writer stopped".into()))),
        }
    }
    by_place
}

fn write_record(
    keys: &Keys,
    device: &str,
    items: &OwnedFd,
    planned: &Planned,
) -> Result<String, Refusal> {
    // A random tail, so no file planted at a name this engine would pick can block its record.
    serde_json::to_vec(&planned.record)
        .context("writing a record")
        .and_then(|plain| keys.seal(&plain))
        .and_then(|sealed| {
            let lamport = planned.record.lamport;
            let name = format!("{device}-{lamport}-{}{SUFFIX}", hex(&random::<4>()?));
            let records =
                subfolder(items, &planned.folder).map_err(|refusal| anyhow!("{refusal}"))?;
            write_new(&records, &name, &sealed)?;
            Ok(name)
        })
        .map_err(|error| Refusal::Folder(format!("{error:#}")))
}

fn record_written(keys: &Keys, device: &str, memory: &mut Memory, planned: Planned, name: &str) {
    let Planned {
        folder,
        record,
        digest,
        title,
    } = planned;
    let mark = keys.mark(&folder, name);
    let known = memory
        .items
        .entry(folder)
        .or_insert_with(|| Known::new(record.kind, &record.id));
    known.lamport = record.lamport;
    device.clone_into(&mut known.device);
    known.digest = digest;
    known.title = title;
    if let Some(dropped) = known.dropping.take() {
        let conflict = known.conflict(device, dropped);
        memory.note(conflict);
    }
    memory.remember(mark);
}
