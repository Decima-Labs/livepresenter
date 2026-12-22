//! One sync pass between this engine's library and the shared folder. Each engine writes only new
//! files it names itself, `items/<item>/<device>-<lamport>-<salt>.lpsync`, so a folder service
//! never has two writers for one file, and an item's record with the highest (lamport, device)
//! wins on every engine.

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
use livepresenter_api::sync::{SyncConflict, SyncKind as Kind, SyncMedia, SyncNewer, SyncPass};
use livepresenter_api::theme::THEME_ID_MAX_CHARS;
use rustix::fs::{AtFlags, Dir, Mode, OFlags};
use rustix::io::Errno;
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
/// The furthest a record may be above the ones known, far more edits than anyone makes: one just
/// under `LAMPORT_MAX` would leave no room for an edit above it, and the item would never sync again.
const LAMPORT_LEAP: u64 = 1 << 32;
/// Record files remembered as read, so a stuffed folder costs one read per file and the state
/// stays well under the size an engine's own file may be.
const READ_MAX: usize = 100_000;
const CONFLICTS_MAX: usize = 20;
/// Far more Macs than a church shares a library between, so the state stays small.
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
    /// The engine build that read the files in `read`: another may read what this one couldn't, so
    /// it starts them over.
    #[serde(default)]
    build: String,
    /// Keyed hashes of the record files already read, so none is read again. The hash of one that
    /// didn't open covers how stat found it, so it is read again once the rest of it arrives.
    #[serde(default)]
    read: BTreeSet<String>,
    /// The engines whose records opened with the key, this one included once it runs a pass;
    /// a rejoin drops the id it left.
    #[serde(default)]
    devices: BTreeSet<String>,
    /// The ids this engine had before it left and joined again, whose records aren't another Mac's.
    #[serde(default, skip_serializing_if = "BTreeSet::is_empty")]
    left: BTreeSet<String>,
    #[serde(skip)]
    on_disk: Option<String>,
    /// What the last pass found still arriving of the media the shared items use.
    #[serde(skip)]
    pub(super) arriving: Vec<SyncMedia>,
    /// Keyed hashes of the media manifests whose items the media library refused to keep, so
    /// their chunks aren't fetched and assembled again every pass.
    #[serde(default)]
    pub(super) refused_media: BTreeSet<String>,
    /// The manifests whose items this Mac couldn't take in for now, so a long video isn't put
    /// together again every pass.
    #[serde(skip)]
    pub(super) failed_media: super::carry::Failed,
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
    /// The newest record this engine is too old to read, as lamport and device. Until it takes one
    /// at least as new, it writes none of its own.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    held: Option<(u64, String)>,
    /// This engine shared the item before it saw any of the folder's. Until it meets one, a record
    /// up to this lamport from a Mac that was there first means the id was already taken.
    #[serde(default)]
    alone: u64,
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

/// A record this engine can keep, with the digest its value would leave the item with.
struct Opened {
    mark: String,
    record: Record,
    digest: Option<String>,
}

/// What a newer engine's record still tells an older one.
#[derive(Deserialize)]
struct Envelope {
    kind: Kind,
    id: String,
    device: String,
    lamport: u64,
    #[serde(default)]
    value: Option<Value>,
}

enum Read {
    Opened(Record, Option<String>),
    /// It opens with the key, but holds something only a newer engine knows how to keep.
    Newer(Envelope),
    /// It isn't a record of this item.
    Junk,
    /// The file couldn't be read this time.
    Unread,
}

/// The files of one item's folder that no pass had read before.
#[derive(Default)]
struct Inbox {
    opened: Vec<Opened>,
    refused: u32,
    /// The marks of every file there, new or not.
    listed: Vec<String>,
    /// Something there can't be read, so the folder may hold a newer record than those opened.
    unsure: bool,
    /// The pass had read all it may before the end of the folder.
    cut: bool,
}

/// How the pass's reading left the items' folders.
#[derive(Default)]
struct Pulled {
    /// Read to the end, with nothing left in doubt.
    read: BTreeSet<String>,
    /// A record there couldn't be taken, as when the item was edited here meanwhile. Writing before
    /// the next pass takes it would hide the edit it has to settle.
    waiting: BTreeSet<String>,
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
            held: None,
            alone: 0,
        }
    }

    /// No record of the item was ever taken, so it was made here without sight of the folder's.
    fn unseen(&self) -> bool {
        self.lamport == 0
    }

    fn held(&self) -> bool {
        self.held > Some((self.lamport, self.device.clone()))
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
        let mut memory = Self::load(path).unwrap_or_else(|error| {
            let aside = path.with_extension("json.damaged");
            match fs::rename(path, &aside) {
                Ok(()) => tracing::warn!(error = format!("{error:#}"), aside = %aside.display(), "moved a damaged sync state aside; the next pass rebuilds it"),
                Err(moved) => tracing::warn!(error = format!("{error:#}"), %moved, "couldn't move a damaged sync state aside"),
            }
            Self::default()
        });
        let build = this_build();
        if memory.build != build {
            memory.read_again();
            memory.refused_media.clear();
            memory.build = build;
        }
        memory
    }

    /// Has the next pass take the items of the missing kinds back from the folder: nobody deleted
    /// an item that went with its file. Saved at once, since the file may be back by the next start.
    pub(super) fn take_back(&mut self, missing: impl Fn(Kind) -> bool, path: &Path) {
        let before = self.items.len();
        self.items
            .retain(|_, known| known.digest.is_none() || !missing(known.kind));
        let items = before - self.items.len();
        if items == 0 {
            return;
        }
        self.read_again();
        tracing::warn!(
            items,
            "a library file was gone; the next sync pass takes its items back from the shared folder"
        );
        if let Err(error) = self.save(path) {
            tracing::warn!(error = format!("{error:#}"), "couldn't save the sync state");
        }
    }

    fn read_again(&mut self) {
        self.read.clear();
        for known in self.items.values_mut() {
            // What was already settled isn't news when it is read again.
            known.alone = known.alone.min(1);
        }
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

    /// The items whose newest record this engine is too old to read.
    pub(super) fn newer(&self) -> Vec<SyncNewer> {
        let held = self.items.values().filter(|known| known.held());
        held.map(|known| SyncNewer {
            kind: known.kind,
            id: known.id.clone(),
            title: known.title.clone(),
        })
        .collect()
    }

    fn saw(&mut self, device: &str) {
        if self.devices.len() < DEVICES_MAX
            && !self.devices.contains(device)
            && !self.left.contains(device)
        {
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

/// Tells this build of the engine from the one before an update.
fn this_build() -> String {
    let file = std::env::current_exe().and_then(fs::metadata).ok();
    let made = file.map(|file| (file.len(), file.modified().ok()));
    digest_bytes(format!("{made:?}").as_bytes())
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
        media.joined().map_err(Refusal::Store)?;
        *memory = Memory {
            library: joined.library.clone(),
            on_disk: memory.on_disk.take(),
            build: std::mem::take(&mut memory.build),
            ..Memory::default()
        };
    }
    if memory.device != joined.device {
        let gone = std::mem::take(&mut memory.device);
        memory.devices.remove(&gone);
        if !gone.is_empty() {
            // Nothing that happened here while it wasn't sharing, a restored backup included, is an
            // edit of what the other Macs have now, so it meets the folder as a new engine would.
            memory.items.clear();
            memory.read.clear();
            memory.left.insert(gone);
        }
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
        (songs, themes),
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
    let pushed = pulled.and_then(|pulled| {
        push(
            &keys,
            &joined.device,
            &items,
            memory,
            (local(&keys, songs, themes), &pulled),
            &mut done,
        )
    });
    let carried = pushed.and_then(|()| {
        super::carry::run(
            &keys,
            &library,
            path,
            (songs, themes, media),
            (
                (&mut memory.refused_media, &mut memory.failed_media),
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

/// The digest the value would leave the item with, None for a deletion; or why this engine
/// can't keep it.
fn digest_as(
    kind: Kind,
    id: &str,
    value: Option<&Value>,
    themes: &Themes,
) -> Result<Option<String>, String> {
    fn typed<T: Shelved>(id: &str, value: &Value) -> Result<String, String> {
        let item = T::deserialize(value).map_err(|error| error.to_string())?;
        if item.id().to_string() != id {
            return Err(format!("it names another {}", T::NOUN));
        }
        item.fault().map_or_else(|| Ok(digest_of(&item)), Err)
    }
    let Some(value) = value else {
        return Ok(None);
    };
    match kind {
        Kind::Song => typed::<Song>(id, value),
        Kind::Playlist => typed::<Playlist>(id, value),
        Kind::Theme => {
            let theme = Theme::deserialize(value).map_err(|error| error.to_string())?;
            themes.keeps(id, &theme).map(|()| digest_of(&theme))
        }
    }
    .map(Some)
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
    stores: (&Songs, &Themes),
    done: &mut SyncPass,
) -> Result<Pulled, Refusal> {
    let mut budget = RECORDS_PER_PASS;
    let mut listed = BTreeSet::new();
    let mut pulled = Pulled::default();
    for folder in names(items)? {
        if folder.len() != 32 || unhex::<16>(&folder).is_none() {
            continue;
        }
        let Ok(records) = open_dir(items, &folder) else {
            done.refused += 1;
            continue;
        };
        let mut read = |again, memory: &mut Memory| {
            let mut all = usize::MAX;
            let budget = if again { &mut all } else { &mut budget };
            open_new(keys, &records, &folder, memory, stores.1, budget, again)
        };
        let mut inbox = read(false, memory)?;
        let alone = memory.items.get(&folder).map_or(0, |known| known.alone);
        let first = |new: &Opened| new.record.lamport <= alone && new.record.device > memory.device;
        let late = inbox.opened.iter().any(first);
        if late {
            inbox = read(true, memory)?;
        }
        let item = local.get(&folder);
        let unsure = inbox.unsure
            && item.is_some()
            && memory.items.get(&folder).is_none_or(Known::unseen)
            && inbox.opened.is_empty();
        let settled = if late {
            take_late(memory, &folder, &mut inbox, item, stores, done)
        } else {
            take_all(memory, &folder, inbox.opened, item, stores, done)
        };
        listed.extend(inbox.listed);
        // An item kept from the folder counts on every pass, not only the one that read the file.
        let kept_back = unsure || memory.items.get(&folder).is_some_and(Known::held);
        done.refused += inbox.refused.max(u32::from(kept_back));
        if inbox.cut {
            return Ok(pulled);
        }
        if !settled {
            pulled.waiting.insert(folder);
        } else if !inbox.unsure {
            pulled.read.insert(folder);
        }
    }
    memory.read.retain(|mark| listed.contains(mark));
    Ok(pulled)
}

/// Lets the item another Mac shared first take the place of the one this engine shared under its
/// id before it arrived, and keeps this engine's as a copy, as if it had joined after.
fn take_late(
    memory: &mut Memory,
    folder: &str,
    inbox: &mut Inbox,
    item: Option<&Local>,
    stores: (&Songs, &Themes),
    done: &mut SyncPass,
) -> bool {
    let Some(before) = memory.items.get(folder).cloned() else {
        return false;
    };
    let (ours, theirs): (Vec<_>, Vec<_>) = std::mem::take(&mut inbox.opened)
        .into_iter()
        .partition(|one| one.record.device == memory.device);
    let mut known = before.clone();
    known.alone = 0;
    // Else a later record of theirs came first and took its place, so ours is only in the folder.
    let stands = before.device == memory.device;
    if stands {
        known = Known::new(before.kind, &before.id);
        known.held.clone_from(&before.held);
    }
    memory.items.insert(folder.to_owned(), known);
    let kept = stands || keep_ours(memory, folder, ours, &theirs, stores);
    done.refused += u32::from(!kept);
    if !kept || !take_all(memory, folder, theirs, item, stores, done) {
        memory.items.insert(folder.to_owned(), before);
        memory.read.retain(|mark| !inbox.listed.contains(mark));
        return false;
    }
    if let Some(known) = memory.items.get_mut(folder)
        && stands
        && (before.lamport, &before.device) > (known.lamport, &known.device)
    {
        // The other Macs take ours as the newer, so theirs goes out again above it.
        known.lamport = before.lamport;
        known.digest = None;
        known.alone = before.lamport + 1;
        known.device = before.device;
    }
    true
}

/// Copies the last of this engine's own records of an item, unless theirs hold the same.
fn keep_ours(
    memory: &mut Memory,
    folder: &str,
    mut ours: Vec<Opened>,
    theirs: &[Opened],
    stores: (&Songs, &Themes),
) -> bool {
    let (Some(Opened { record, digest, .. }), Some(top)) = (ours.pop(), theirs.last()) else {
        return true;
    };
    let (Some(value), Some(digest)) = (record.value, digest) else {
        return true;
    };
    let item = Local {
        kind: record.kind,
        id: record.id,
        value,
        digest,
    };
    let same = |one: &Opened| one.digest.as_ref() == Some(&item.digest);
    theirs.iter().any(same) || keep_copy(memory, folder, &item, top, stores)
}

/// Reads the files in the item's folder that no pass has read before, or `again` those too.
fn open_new(
    keys: &Keys,
    records: &OwnedFd,
    folder: &str,
    memory: &mut Memory,
    themes: &Themes,
    budget: &mut usize,
    again: bool,
) -> Result<Inbox, Refusal> {
    let mut inbox = Inbox::default();
    for name in names(records)? {
        if name.starts_with('.') || !name.ends_with(SUFFIX) {
            // iCloud Drive's stand-in for a record it hasn't downloaded to this Mac.
            inbox.unsure |= name.starts_with('.') && name.ends_with(".lpsync.icloud");
            continue;
        }
        let mark = keys.mark(folder, &name);
        if !again && memory.read.contains(&mark) {
            inbox.listed.push(mark);
            continue;
        }
        let as_found = as_found(records, &name).map(|stat| keys.mark(folder, &stat));
        if let Some(junk) = as_found.clone().filter(|junk| memory.read.contains(junk)) {
            inbox.listed.push(junk);
            inbox.unsure = true;
            continue;
        }
        let Some(left) = budget.checked_sub(1) else {
            inbox.cut = true;
            break;
        };
        *budget = left;
        match read_record(keys, records, folder, &name, themes) {
            Read::Opened(record, digest) => {
                memory.saw(&record.device);
                inbox.listed.push(mark.clone());
                inbox.opened.push(Opened {
                    mark,
                    record,
                    digest,
                });
            }
            Read::Newer(newer) => {
                tracing::warn!(
                    item = folder,
                    "a shared change needs a newer LivePresenter; this one keeps its own copy and writes nothing over the change"
                );
                inbox.refused += 1;
                let known = memory
                    .items
                    .entry(folder.to_owned())
                    .or_insert_with(|| Known::new(newer.kind, &newer.id));
                if known.title.is_none() {
                    known.title = title_of(newer.value.as_ref());
                }
                known.held = known.held.take().max(Some((newer.lamport, newer.device)));
                memory.remember(mark.clone());
                inbox.listed.push(mark);
            }
            junk @ (Read::Junk | Read::Unread) => {
                inbox.refused += 1;
                inbox.unsure = true;
                if let Some(found) = as_found.filter(|_| matches!(junk, Read::Junk)) {
                    memory.remember(found.clone());
                    inbox.listed.push(found);
                }
            }
        }
    }
    // Oldest first, so catching up applies each item once, and two at one place in the order that
    // `take` settles them in.
    inbox.opened.sort_by_cached_key(|one| {
        let device = one.record.device.clone();
        (one.record.lamport, device, one.digest.clone())
    });
    let mut reach = memory.items.get(folder).map_or(0, |known| known.lamport);
    let read = inbox.opened.len();
    inbox.opened.retain(|one| {
        let near = reach == 0 || one.record.lamport <= reach + LAMPORT_LEAP;
        if near {
            reach = reach.max(one.record.lamport);
        }
        near
    });
    let far = u32::try_from(read - inbox.opened.len()).unwrap_or(u32::MAX);
    if far > 0 {
        tracing::warn!(
            item = folder,
            far,
            "refused shared changes numbered far past the last"
        );
        inbox.refused += far;
        inbox.unsure = true;
    }
    Ok(inbox)
}

/// The file's name with what stat gives of it, which changes whenever its bytes do.
fn as_found(records: &OwnedFd, name: &str) -> Option<String> {
    let stat = rustix::fs::statat(records, name, AtFlags::SYMLINK_NOFOLLOW).ok()?;
    let (written, changed) = (stat.st_mtime, stat.st_ctime);
    let parts = (stat.st_mtime_nsec, stat.st_ctime_nsec);
    let found = (stat.st_ino, stat.st_size, written, changed, parts);
    Some(format!("{name}/{found:?}"))
}

/// Takes the records in turn; false when one couldn't be taken, or an item here couldn't be kept
/// beside them, so they wait.
fn take_all(
    memory: &mut Memory,
    folder: &str,
    mut opened: Vec<Opened>,
    item: Option<&Local>,
    stores: (&Songs, &Themes),
    done: &mut SyncPass,
) -> bool {
    let unseen = memory.items.get(folder).is_none_or(Known::unseen);
    if !make_way(memory, folder, &mut opened, item, stores) {
        done.refused += 1;
        return false;
    }
    let mut here = item.map(|item| item.digest.clone());
    let top = opened.last().map_or(0, |last| last.record.lamport);
    let mut took_all = true;
    for new in opened {
        // A conflict from before this engine had the item, or one a later record in this pass
        // already settled, is history, not news.
        let settled = unseen || new.record.lamport < top;
        let theirs = (new.record, new.digest);
        match take(memory, folder, theirs, here.as_deref(), settled, stores) {
            Taken::Applied => {
                done.applied += 1;
                here = memory
                    .items
                    .get(folder)
                    .and_then(|known| known.digest.clone());
                memory.remember(new.mark);
            }
            Taken::Refused => {
                done.refused += 1;
                took_all = false;
            }
            Taken::Seen => memory.remember(new.mark),
        }
    }
    took_all
}

/// Settles an item made or edited here without sight of the folder's: before joining, or while
/// the folder's was too new to read. The folder's takes its place, and this one stays beside it
/// under an id of its own unless the folder's history already holds it.
fn make_way(
    memory: &mut Memory,
    folder: &str,
    opened: &mut Vec<Opened>,
    item: Option<&Local>,
    stores: (&Songs, &Themes),
) -> bool {
    let here = item.map(|item| item.digest.as_str());
    let known = memory.items.get(folder);
    let unseen = known.is_none_or(Known::unseen);
    let Some(top) = opened.last() else {
        return true;
    };
    let at = Some((top.record.lamport, top.record.device.clone()));
    let freed = known.is_some_and(|known| known.held() && known.held <= at);
    if !(unseen || freed) || here == known.and_then(|known| known.digest.as_deref()) {
        return true;
    }
    if top.digest.is_none() {
        // Deleted by the other Macs but here again, as from a restored backup: it goes back out,
        // rather than being matched to its old records and deleted here too.
        let older = if unseen { opened.len() - 1 } else { 0 };
        for old in opened.drain(..older) {
            memory.remember(old.mark);
        }
        return true;
    }
    let same = |old: &Opened| here.is_some() && old.digest.as_deref() == here;
    if let Some(at) = opened.iter().rposition(same) {
        // Catches up from the record its copy came from.
        for old in opened.drain(..=at) {
            let known = memory
                .items
                .entry(folder.to_owned())
                .or_insert_with(|| Known::new(old.record.kind, &old.record.id));
            known.title = title_of(old.record.value.as_ref());
            known.lamport = old.record.lamport;
            known.device = old.record.device;
            known.digest = old.digest;
            known.dropping = None;
            memory.remember(old.mark);
        }
        return true;
    }
    if item.is_some_and(|item| !keep_copy(memory, folder, item, top, stores)) {
        return false;
    }
    let known = memory
        .items
        .entry(folder.to_owned())
        .or_insert_with(|| Known::new(top.record.kind, &top.record.id));
    known.digest = here.map(str::to_owned);
    known.dropping = None;
    true
}

/// Copies the item to an id made from what it holds, so copying it twice makes one copy, and lists
/// that the shared one took its place.
fn keep_copy(
    memory: &mut Memory,
    folder: &str,
    item: &Local,
    shared: &Opened,
    stores: (&Songs, &Themes),
) -> bool {
    let label = match item.kind {
        Kind::Song => "title",
        Kind::Playlist | Kind::Theme => "name",
    };
    let named = |id: &str, title: String| {
        let mut value = item.value.clone();
        if let Some(fields) = value.as_object_mut() {
            fields.insert("id".into(), id.into());
            fields.insert(label.into(), title.into());
        }
        let digest = digest_as(item.kind, id, Some(&value), stores.1)?;
        Ok::<_, String>((value, digest))
    };
    let title = title_of(Some(&item.value)).unwrap_or_default();
    let mut refused = String::new();
    // A longer id each time, past a copy made before and edited since.
    for length in [8, 16, 24] {
        let tail = item.digest.get(..length).unwrap_or_default();
        let room = THEME_ID_MAX_CHARS - 1 - length;
        let id = format!("{}-{tail}", item.id.get(..room).unwrap_or(&item.id));
        // A title already as long as it may be stays.
        let copy = named(&id, format!("{title} copy")).or_else(|_| named(&id, title.clone()));
        let put = copy.and_then(|(copy, digest)| {
            let put = |expected| apply(item.kind, &id, expected, Some(copy.clone()), stores);
            put(None).or_else(|error| put(digest.as_deref()).map_err(|_| error))
        });
        match put {
            Ok(_) => {
                let (known, theirs) = (Known::new(item.kind, &item.id), &shared.record);
                memory.note(SyncConflict {
                    title: title_of(theirs.value.as_ref()),
                    ..known.conflict(&theirs.device, memory.device.clone())
                });
                return true;
            }
            Err(error) => refused = error,
        }
    }
    tracing::warn!(item = folder, error = %refused, "couldn't keep a copy of an item here beside the shared one; trying again next pass");
    false
}

/// Whether this pass may write the item: never over a record it is too old to read, and one it
/// never saw in the folder only once it has read all the folder holds of it.
fn may_write(items: &OwnedFd, memory: &Memory, pulled: &Pulled, folder: &str) -> bool {
    match memory.items.get(folder) {
        _ if pulled.waiting.contains(folder) => false,
        Some(known) if known.held() => false,
        Some(known) if !known.unseen() => true,
        _ => {
            pulled.read.contains(folder)
                || rustix::fs::statat(items, folder, AtFlags::SYMLINK_NOFOLLOW)
                    .is_err_and(|error| error == Errno::NOENT)
        }
    }
}

/// The record, if it opens with the key and names an item whose folder this is. Its file name
/// isn't trusted: a folder service renames copies, and a copy is only ever a record already known.
fn read_record(keys: &Keys, records: &OwnedFd, folder: &str, name: &str, themes: &Themes) -> Read {
    let bytes = match read_file(records, name) {
        Ok(Some(bytes)) => bytes,
        Ok(None) => return Read::Junk,
        Err(_) => return Read::Unread,
    };
    let plain = keys.open(&bytes).unwrap_or_default();
    let Some(envelope) = serde_json::from_slice::<Envelope>(&plain)
        .ok()
        .filter(|from| {
            keys.folder(from.kind, &from.id) == folder
                && unhex::<8>(&from.device).is_some()
                && (1..LAMPORT_MAX).contains(&from.lamport)
        })
    else {
        return Read::Junk;
    };
    let Ok(record) = serde_json::from_slice::<Record>(&plain) else {
        return Read::Newer(envelope);
    };
    match digest_as(record.kind, &record.id, record.value.as_ref(), themes) {
        Ok(digest) => Read::Opened(record, digest),
        Err(_) => Read::Newer(envelope),
    }
}

/// What the file holds, or None when it is a link, a folder or too big to be a record.
fn read_file(records: &OwnedFd, name: &str) -> std::io::Result<Option<Vec<u8>>> {
    let flags = OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC;
    let file = match rustix::fs::openat(records, name, flags, Mode::empty()) {
        Ok(fd) => fs::File::from(fd),
        Err(Errno::LOOP) => return Ok(None),
        Err(error) => return Err(error.into()),
    };
    if !file.metadata()?.is_file() {
        return Ok(None);
    }
    let mut bytes = Vec::new();
    file.take(RECORD_MAX_BYTES + 1).read_to_end(&mut bytes)?;
    Ok((bytes.len() as u64 <= RECORD_MAX_BYTES).then_some(bytes))
}

enum Taken {
    Applied,
    Refused,
    Seen,
}

fn take(
    memory: &mut Memory,
    folder: &str,
    (record, theirs): (Record, Option<String>),
    here: Option<&str>,
    settled: bool,
    stores: (&Songs, &Themes),
) -> Taken {
    let known = memory
        .items
        .entry(folder.to_owned())
        .or_insert_with(|| Known::new(record.kind, &record.id));
    let same = theirs == known.digest;
    let at = (record.lamport, record.device.as_str());
    let have = (known.lamport, known.device.as_str());
    // Two engines started from one copied home share a device id, so their records can match in
    // both; the larger digest settles them alike on every engine.
    let twin = at == have && known.dropping.is_none() && !same;
    let tie = record.lamport == known.lamport && !same && (at != have || twin);
    let newer = at > have || twin && theirs > known.digest;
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
        } else if theirs.as_deref() == here {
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
    match apply(record.kind, &record.id, here, record.value, stores) {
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
    (songs, themes): (&Songs, &Themes),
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
    (local, pulled): (BTreeMap<String, Local>, &Pulled),
    done: &mut SyncPass,
) -> Result<(), Refusal> {
    let gone: Vec<(String, Kind, String)> = memory
        .items
        .iter()
        .filter(|(folder, known)| {
            known.digest.is_some()
                && !local.contains_key(*folder)
                && may_write(items, memory, pulled, folder)
        })
        .map(|(folder, known)| (folder.clone(), known.kind, known.id.clone()))
        .collect();
    let mut changes: Vec<(String, Change)> = Vec::new();
    for (folder, item) in local {
        let known = memory.items.get(&folder);
        if known.is_some_and(|known| known.digest.as_deref() == Some(item.digest.as_str()))
            || !may_write(items, memory, pulled, &folder)
        {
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
/// writes thousands, so one at a time takes the whole pass past the CLI's wait on a busy Mac.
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
    if record.lamport == 1 {
        known.alone = 1;
    } else if known.alone > 1 && record.lamport > known.alone {
        known.alone = 0;
    }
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
