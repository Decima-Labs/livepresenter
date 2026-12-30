//! The pictures and videos the shared songs and playlists use, carried through the folder beside
//! the records. Each file is cut into sealed chunks under `blobs/<keyed hash of its SHA-256>/`, so
//! a file two items share is stored once, and a pass that stops leaves what it wrote for the next to
//! go on from. An item's manifest, `media/<keyed hash of its id>.lpmedia`, is written only once all
//! its chunks are; an engine that finds one copies each chunk home as it arrives, and keeps the item
//! once it has every one. Once its file or settings change, its manifest is a second one beside the
//! first, `.lpchanged`: each engine takes from it whichever of the two was changed later than its
//! own, and writes it again when both of its own are at least as late.

use std::collections::{BTreeMap, BTreeSet};
use std::fs;
use std::io::{Read as _, Seek as _, SeekFrom, Write as _};
use std::os::fd::OwnedFd;
use std::os::unix::fs::OpenOptionsExt as _;
use std::path::Path;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use hmac::Mac;
use livepresenter_api::bundles::BundledMedia;
use livepresenter_api::library::MediaId;
use livepresenter_api::sync::SyncMedia;
use rustix::fs::{AtFlags, FileType, Mode, OFlags};
use rustix::io::Errno;
use serde::{Deserialize, Serialize};
use sha2::{Digest as _, Sha256};

use super::pass::{Keys, SEAL_OVERHEAD, open_dir, subfolder};
use super::{Refusal, hex, keyed, settle, write_new, write_over};
use crate::home::{create_private_dir, unsaved, write_private};
use crate::media::{self, Files, Media, Revised, disk_full};
use crate::record::disk_free;
use crate::songs::Songs;
use crate::themes::Themes;
use crate::uses::Uses;

const BLOBS: &str = "blobs";
const MANIFESTS: &str = "media";
const MANIFEST_SUFFIX: &str = ".lpmedia";
/// Apart from the first, which earlier versions read and would write back over a changed one.
const CHANGED_SUFFIX: &str = ".lpchanged";
const CHUNK_SUFFIX: &str = ".lpchunk";
/// Where chunks wait in the engine's home until their item is whole.
const STAGING: &str = "sync-media";
const CHUNK_BYTES: u64 = 4 * 1024 * 1024;
/// Room for the speaker notes of a long presentation.
const MANIFEST_MAX_BYTES: u64 = 16 * 1024 * 1024;
const FILE_MAX_BYTES: u64 = 64 * 1024 * 1024 * 1024;
/// Chunks one pass moves each way, so a pass stays short and the rest waits for the next.
const CHUNKS_PER_PASS: usize = 64;
/// Chunks one pass opens to check though stat finds them as they were when they last opened.
const SPOT_CHECKS_PER_PASS: usize = 1;
/// How long an item this Mac couldn't take in waits before it is tried again.
const RETRY_AFTER: Duration = Duration::from_mins(10);
const UNUSABLE: &str = "this LivePresenter can't use it; updating LivePresenter may help";
const UNCHECKED: &str = "this Mac couldn't check it; LivePresenter tries again within ten minutes";
const MEDIA_LABEL: &[u8] = b"livepresenter sync v1 media";
const BLOB_LABEL: &[u8] = b"livepresenter sync v1 blob";
const REFUSED_LABEL: &[u8] = b"livepresenter sync v1 refused media";

/// The items this Mac couldn't take in, by their manifests' marks: when, and why.
pub(super) type Failed = BTreeMap<String, (Instant, String)>;

/// A file put together from its chunks that isn't the one its manifest names.
#[derive(Debug, thiserror::Error)]
#[error("{0} doesn't match the hash it was sent with")]
struct Damaged(String);

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    media: BundledMedia,
    files: Vec<Carried>,
    #[serde(default, skip_serializing_if = "Revised::is_never")]
    revised: Revised,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Carried {
    name: String,
    bytes: u64,
    sha256: String,
}

/// The manifests whose items were refused for good, and those that failed for now.
type KeptOut<'a> = (&'a mut BTreeSet<String>, &'a mut Failed);

/// Writes the media this engine holds that the folder lacks or has older, then takes what it lacks
/// or has older from the folder, and returns what is still arriving.
pub(super) fn run(
    keys: &Keys,
    library: &OwnedFd,
    home_file: &Path,
    (songs, themes, media): (&Songs, &Themes, &Media),
    (mut kept_out, audited, seen): (KeptOut<'_>, &mut u64, &mut BTreeMap<String, Seen>),
) -> Result<Vec<SyncMedia>, Refusal> {
    let blobs = subfolder(library, BLOBS)?;
    let manifests = subfolder(library, MANIFESTS)?;
    let staging = home_file.with_file_name(STAGING);
    let mut budget = CHUNKS_PER_PASS;
    let used = used(songs, themes).media;
    let mut wrote = false;
    let mut check = Check {
        seen,
        visited: BTreeSet::new(),
        spot: Audit {
            from: *audited,
            seen: 0,
            left: SPOT_CHECKS_PER_PASS,
            next: 0,
        },
        opened: 0,
        spotted: 0,
    };
    let mut whole = true;
    for id in used.iter().filter(|id| media.holds(id)) {
        match push(
            keys,
            (&blobs, &manifests),
            media,
            id,
            (&mut budget, &mut check),
        ) {
            Ok(any) => wrote |= any,
            // One item the folder won't take leaves the rest to carry on; the next pass tries it again.
            Err(error) => {
                wrote = true;
                whole = false;
                tracing::warn!(media = %id, error = format!("{error:#}"), "couldn't write a shared picture or video to the folder; trying again next pass");
            }
        }
    }
    *audited = check.spot.resume();
    tracing::debug!(
        opened = check.opened,
        spot_checked = check.spotted,
        "checked the shared media's chunks in the folder"
    );
    // Forget chunks no longer looked at, once a pass has looked at every one it should.
    if whole && budget > 0 {
        let visited = std::mem::take(&mut check.visited);
        check.seen.retain(|place, _| visited.contains(place));
    }
    if wrote {
        settle(&blobs)
            .and_then(|()| settle(&manifests))
            .map_err(|error| Refusal::Folder(format!("{error:#}")))?;
    }
    let mut budget = CHUNKS_PER_PASS;
    let mut arriving = Vec::new();
    for id in used {
        match pull(
            keys,
            (&blobs, &manifests),
            media,
            &staging,
            (&id, &mut kept_out),
            &mut budget,
        ) {
            Ok(None) => {}
            Ok(Some(item)) => arriving.push(item),
            Err(error) => {
                tracing::warn!(media = %id, error = format!("{error:#}"), "couldn't take a shared picture or video; trying again next pass");
                if media.holds(&id) {
                    continue;
                }
                arriving.push(SyncMedia {
                    id: id.to_string(),
                    name: None,
                    bytes: None,
                    have: 0,
                    problem: disk_full(&error).then(|| unsaved(&error).to_owned()),
                });
            }
        }
    }
    Ok(arriving)
}

/// Everything the shared songs, playlists and imported themes show or play.
pub(crate) fn used(songs: &Songs, themes: &Themes) -> Uses {
    let (library, playlists) = songs.synced();
    let mut uses = Uses::default();
    library.all().iter().for_each(|song| uses.song(song));
    for playlist in playlists.all() {
        playlist.items.iter().for_each(|cue| uses.cue(cue));
    }
    themes.imported().iter().for_each(|theme| uses.theme(theme));
    uses
}

fn digest(file: &mut fs::File) -> std::io::Result<(u64, String)> {
    let mut hash = Sha256::new();
    let mut buffer = vec![0; 1 << 20];
    let mut bytes = 0;
    loop {
        let read = file.read(&mut buffer)?;
        let Some(read_bytes) = buffer.get(..read).filter(|got| !got.is_empty()) else {
            return Ok((bytes, hex(&hash.finalize())));
        };
        hash.update(read_bytes);
        bytes += read as u64;
    }
}

fn hidden(keys: &Keys, label: &[u8], text: &str) -> String {
    let mut mac = keyed(&keys.name);
    mac.update(label);
    mac.update(&[0]);
    mac.update(text.as_bytes());
    hex(mac.finalize().into_bytes().get(..16).unwrap_or_default())
}

fn exists(folder: &OwnedFd, name: &str) -> bool {
    rustix::fs::statat(folder, name, AtFlags::SYMLINK_NOFOLLOW).is_ok()
}

const fn chunks(bytes: u64) -> u64 {
    bytes.div_ceil(CHUNK_BYTES)
}

fn chunk_len(bytes: u64, index: u64) -> u64 {
    bytes.saturating_sub(index * CHUNK_BYTES).min(CHUNK_BYTES)
}

/// Written only if nothing is there; another engine writing the same name first is as good.
fn write_once(folder: &OwnedFd, name: &str, bytes: &[u8]) -> Result<()> {
    match write_new(folder, name, bytes) {
        Err(_) if exists(folder, name) => Ok(()),
        written => written,
    }
}

/// A chunk's state in the folder, as the engine holding its file finds it.
enum Found {
    Missing,
    Sound,
    /// The wrong size, not a plain file, or bytes that don't open where they are.
    Broken,
}

/// A chunk file as stat found it: its inode, size and modification time.
#[derive(Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
pub(super) struct Seen(u64, u64, i64, i64);

impl Seen {
    fn of(stat: &rustix::fs::Stat) -> Self {
        Self(
            stat.st_ino,
            u64::try_from(stat.st_size).unwrap_or_default(),
            stat.st_mtime,
            nanoseconds(stat.st_mtime_nsec),
        )
    }
}

/// A Mac stores a modification time's nanoseconds signed and Linux unsigned.
fn nanoseconds(nanos: impl TryInto<i64>) -> i64 {
    nanos.try_into().unwrap_or(i64::MAX)
}

/// One pass's check of the folder's chunks. A chunk is opened only when stat finds it changed
/// since it last opened, or wasn't seen to open, which catches one deleted, swapped, linked or
/// overwritten; and one unchanged chunk a pass is opened anyway, in turn, for an overwrite that
/// put its size and time back.
struct Check<'a> {
    seen: &'a mut BTreeMap<String, Seen>,
    visited: BTreeSet<String>,
    spot: Audit,
    opened: usize,
    spotted: usize,
}

/// Picks the unchanged chunks to open anyway, going on from where the last pass stopped.
struct Audit {
    from: u64,
    seen: u64,
    left: usize,
    next: u64,
}

impl Audit {
    fn take(&mut self) -> bool {
        let at = self.seen;
        self.seen += 1;
        let take = at >= self.from && self.left > 0;
        if take {
            self.left -= 1;
            self.next = at + 1;
        }
        take
    }

    /// Where the next pass starts: from the top once this one opened fewer than it could.
    const fn resume(&self) -> u64 {
        if self.left > 0 { 0 } else { self.next }
    }
}

/// The folder an item's chunks go in, with a link someone put at its name taken away first.
fn blob_folder(blobs: &OwnedFd, name: &str) -> Result<OwnedFd> {
    match subfolder(blobs, name) {
        Err(_)
            if rustix::fs::statat(blobs, name, AtFlags::SYMLINK_NOFOLLOW)
                .is_ok_and(|stat| FileType::from_raw_mode(stat.st_mode) == FileType::Symlink) =>
        {
            rustix::fs::unlinkat(blobs, name, AtFlags::empty())
                .with_context(|| format!("taking away the link at {name}"))?;
            subfolder(blobs, name).map_err(|refusal| anyhow::anyhow!("{refusal}"))
        }
        opened => opened.map_err(|refusal| anyhow::anyhow!("{refusal}")),
    }
}

fn found(
    keys: &Keys,
    blob: &OwnedFd,
    place: (&str, &str),
    want: u64,
    check: &mut Check<'_>,
) -> Found {
    let (folder, chunk) = place;
    let at = format!("{folder}/{chunk}");
    match rustix::fs::statat(blob, chunk, AtFlags::SYMLINK_NOFOLLOW) {
        Err(Errno::NOENT) => Found::Missing,
        Ok(stat)
            if FileType::from_raw_mode(stat.st_mode) == FileType::RegularFile
                && u64::try_from(stat.st_size).is_ok_and(|size| size == want + SEAL_OVERHEAD) =>
        {
            let now = Seen::of(&stat);
            check.visited.insert(at.clone());
            if check.seen.get(&at) == Some(&now) {
                if !check.spot.take() {
                    return Found::Sound;
                }
                check.spotted += 1;
            } else {
                check.opened += 1;
            }
            if read_sealed(keys, blob, chunk, &at, want + SEAL_OVERHEAD)
                .is_some_and(|plain| plain.len() as u64 == want)
            {
                check.seen.insert(at, now);
                Found::Sound
            } else {
                check.seen.remove(&at);
                Found::Broken
            }
        }
        _ => Found::Broken,
    }
}

/// When an item held here was last changed, as the folder is to have it, with the manifest `listed`
/// there if that needs no change. None while the folder's change is later, or its file is another
/// that only shares the id, which each Mac then keeps.
fn compared(
    media: &Media,
    id: &MediaId,
    (was, held): (Revised, &Files),
    listed: Option<Manifest>,
) -> Result<Option<(Revised, Option<Manifest>)>> {
    let mut now = Revised { own: false, ..was };
    let listed = match listed {
        Some(listed) if listed.revised != was => listed,
        sealed => return Ok(Some((now, sealed))),
    };
    let theirs = listed.revised;
    let behind = |ours: Revised| theirs.files > ours.files || theirs.settings > ours.settings;
    if !was.own && behind(was) {
        return Ok(None);
    }
    let same = held.len() == listed.files.len()
        && held.iter().zip(&listed.files).all(|((_, path), theirs)| {
            fs::metadata(path).is_ok_and(|held| held.len() == theirs.bytes)
                && fs::File::open(path)
                    .and_then(|mut file| digest(&mut file))
                    .is_ok_and(|(_, sha256)| sha256 == theirs.sha256)
        });
    if same {
        now.files = was.files.max(theirs.files);
    } else if was.files.is_none() && !was.own {
        now.files = Some(media::undated_file());
    } else if was.files <= theirs.files {
        tracing::debug!(media = %id, "the shared library has another file under this id");
        return Ok(None);
    }
    if behind(now) || now == theirs {
        media.settle(id, was, now)?;
        return Ok(None);
    }
    Ok(Some((now, None)))
}

/// Whether it wrote anything. Writes what the folder lacks of an item this engine holds, and
/// again what someone without the key broke there: a chunk missing, the wrong size, a link or
/// one that doesn't open, and a manifest that doesn't open. An item the folder has a later change to
/// waits until this engine has taken it.
fn push(
    keys: &Keys,
    (blobs, manifests): (&OwnedFd, &OwnedFd),
    media: &Media,
    id: &MediaId,
    (budget, check): (&mut usize, &mut Check<'_>),
) -> Result<bool> {
    let Some((bundled, was, files)) = media.bundled(id) else {
        return Ok(false);
    };
    let (first, changed) = manifest_names(keys, id);
    let read = |name| read_manifest(keys, manifests, name, id).map(|(read, _)| read);
    let listed = read(&changed).or_else(|| read(&first));
    let Some((revised, sealed)) = compared(media, id, (was, &files), listed)? else {
        return Ok(false);
    };
    let mut wrote = false;
    let mut carried = Vec::new();
    for (name, path) in files {
        let mut file = None;
        let known = sealed
            .as_ref()
            .and_then(|read| read.files.iter().find(|carried| carried.name == name));
        let (bytes, sha256) = if let Some(carried) = known {
            (carried.bytes, carried.sha256.clone())
        } else {
            let opened = file.insert(
                fs::File::open(&path).with_context(|| format!("opening {}", path.display()))?,
            );
            digest(opened).with_context(|| format!("reading {}", path.display()))?
        };
        let folder = hidden(keys, BLOB_LABEL, &sha256);
        let blob = blob_folder(blobs, &folder)?;
        for index in 0..chunks(bytes) {
            let chunk = format!("{index}{CHUNK_SUFFIX}");
            let want = chunk_len(bytes, index);
            let state = found(keys, &blob, (&folder, &chunk), want, check);
            if matches!(state, Found::Sound) {
                continue;
            }
            let Some(left) = budget.checked_sub(1) else {
                return Ok(true);
            };
            *budget = left;
            let file = if let Some(file) = file.as_mut() {
                file
            } else {
                let mut opened =
                    fs::File::open(&path).with_context(|| format!("opening {}", path.display()))?;
                let (_, held) =
                    digest(&mut opened).with_context(|| format!("reading {}", path.display()))?;
                if held != sha256 {
                    bail!(
                        "the folder's manifest names other bytes for {name} than this engine holds"
                    );
                }
                file.insert(opened)
            };
            let mut plain = Vec::new();
            file.seek(SeekFrom::Start(index * CHUNK_BYTES))
                .and_then(|_| file.take(CHUNK_BYTES).read_to_end(&mut plain))
                .with_context(|| format!("reading {}", path.display()))?;
            let sealed = keys.seal_at(&plain, &format!("{folder}/{chunk}"))?;
            // Another engine writing the same name first is as good, but isn't known to open.
            let mine = if matches!(state, Found::Missing) {
                match write_new(&blob, &chunk, &sealed) {
                    Ok(()) => true,
                    Err(_) if exists(&blob, &chunk) => false,
                    Err(error) => return Err(error),
                }
            } else {
                tracing::warn!(media = %id, chunk = %index, "a chunk in the shared folder was damaged; writing it again");
                write_over(&blob, &chunk, &sealed)?;
                true
            };
            if mine && let Ok(stat) = rustix::fs::statat(&blob, &chunk, AtFlags::SYMLINK_NOFOLLOW) {
                let at = format!("{folder}/{chunk}");
                check.visited.insert(at.clone());
                check.seen.insert(at, Seen::of(&stat));
            }
            wrote = true;
        }
        carried.push(Carried {
            name,
            bytes,
            sha256,
        });
    }
    if sealed.is_some() {
        return Ok(wrote);
    }
    media.settle(id, was, revised)?;
    let manifest = if revised.is_never() { &first } else { &changed };
    let plain = serde_json::to_vec(&Manifest {
        media: bundled,
        files: carried,
        revised,
    })?;
    let sealed = keys.seal_at(&plain, manifest)?;
    if exists(manifests, manifest) {
        tracing::info!(media = %id, "an item changed, or its manifest in the shared folder was damaged; writing it again");
        write_over(manifests, manifest, &sealed)?;
    } else {
        write_once(manifests, manifest, &sealed)?;
    }
    Ok(true)
}

/// None once the item is held here with the folder's latest file, else how far along that is.
fn pull(
    keys: &Keys,
    (blobs, manifests): (&OwnedFd, &OwnedFd),
    media: &Media,
    staging: &Path,
    (id, (refused, failed)): (&MediaId, &mut KeptOut<'_>),
    budget: &mut usize,
) -> Result<Option<SyncMedia>> {
    let held = media.bundled(id).map(|(_, revised, _)| revised);
    if held.is_some_and(|held| held.own) {
        return Ok(None);
    }
    let waiting = SyncMedia {
        id: id.to_string(),
        name: None,
        bytes: None,
        have: 0,
        problem: None,
    };
    let (first, changed) = manifest_names(keys, id);
    let Some((
        Manifest {
            media: bundled,
            files,
            revised,
        },
        mark,
    )) = read_manifest(keys, manifests, &changed, id)
        .or_else(|| read_manifest(keys, manifests, &first, id))
    else {
        return Ok(held.is_none().then_some(waiting));
    };
    if let Some(held) = held
        && (revised.files <= held.files || refused.contains(&mark))
    {
        let older = revised.files <= held.files;
        if older && revised.settings > held.settings && !media.in_use(id) {
            media.take_settings(bundled, revised)?;
        }
        return Ok(None);
    }
    if refused.contains(&mark) {
        return Ok(Some(SyncMedia {
            name: Some(bundled.name.as_str().to_owned()),
            bytes: Some(files.iter().map(|file| file.bytes).sum()),
            problem: Some(UNUSABLE.to_owned()),
            ..waiting
        }));
    }
    let staged = staging.join(hidden(keys, MEDIA_LABEL, &id.to_string()));
    create_private_dir(&staged)?;
    let bytes: u64 = files.iter().map(|file| file.bytes).sum();
    let kept: u64 = fs::read_dir(&staged)?
        .filter_map(|chunk| Some(chunk.ok()?.metadata().ok()?.len()))
        .sum();
    let have = kept.min(bytes);
    let waiting = SyncMedia {
        name: Some(bundled.name.as_str().to_owned()),
        bytes: Some(bytes),
        ..waiting
    };
    let stuck = |have: u64, problem: String| {
        Ok(Some(SyncMedia {
            have,
            problem: Some(problem),
            ..waiting.clone()
        }))
    };
    if let Some((at, why)) = failed.get(&mark)
        && at.elapsed() < RETRY_AFTER
    {
        return stuck(have, why.clone());
    }
    // Its chunks and the file made from them are both here for a moment.
    let need = bytes - have + bytes;
    if disk_free(&staged).is_some_and(|free| free < need) {
        let need = need.div_ceil(1_000_000);
        let why = format!("this Mac's disk is full; it needs {need} MB free to take this in");
        return stuck(have, why);
    }
    let have = fetch(keys, blobs, &staged, &files, budget)?;
    if have < bytes || held.is_some() && media.in_use(id) {
        return Ok(Some(SyncMedia { have, ..waiting }));
    }
    match take_in(media, bundled, revised, &staged, &files)? {
        Taken::In => {
            failed.remove(&mark);
            Ok(None)
        }
        Taken::Busy => Ok(Some(SyncMedia { have, ..waiting })),
        // An item the media library won't keep is never fetched again from the same manifest.
        Taken::Never => {
            refused.insert(mark);
            stuck(0, UNUSABLE.to_owned())
        }
        Taken::Later(why) => {
            failed.insert(mark, (Instant::now(), why.clone()));
            stuck(have, why)
        }
    }
}

/// Fetches the chunks not here yet, as many as `budget` allows, and gives how many bytes are here.
fn fetch(
    keys: &Keys,
    blobs: &OwnedFd,
    staged: &Path,
    files: &[Carried],
    budget: &mut usize,
) -> Result<u64> {
    let mut have = 0;
    for (at, file) in files.iter().enumerate() {
        let blob_name = hidden(keys, BLOB_LABEL, &file.sha256);
        let blob = open_dir(blobs, &blob_name).ok();
        for index in 0..chunks(file.bytes) {
            let want = chunk_len(file.bytes, index);
            let path = staged.join(format!("{at}-{index}"));
            if fs::metadata(&path).is_ok_and(|kept| kept.len() == want) {
                have += want;
                continue;
            }
            let Some(blob) = blob.as_ref().filter(|_| *budget > 0) else {
                continue;
            };
            let name = format!("{index}{CHUNK_SUFFIX}");
            let place = format!("{blob_name}/{name}");
            let Some(plain) = read_sealed(keys, blob, &name, &place, want + SEAL_OVERHEAD)
                .filter(|plain| plain.len() as u64 == want)
            else {
                continue;
            };
            *budget -= 1;
            write_private(&path, &plain)?;
            have += want;
        }
    }
    Ok(have)
}

enum Taken {
    In,
    /// The item here went live, or was changed, while its new file was checked.
    Busy,
    Never,
    Later(String),
}

/// Puts an item whose chunks are all here into the media library. A file that isn't the one its
/// manifest names is an error, and its chunks are fetched again.
fn take_in(
    media: &Media,
    bundled: BundledMedia,
    revised: Revised,
    staged: &Path,
    files: &[Carried],
) -> Result<Taken> {
    let id = bundled.id.clone();
    let held = media.bundled(&id).is_some();
    let mut broken = None;
    let adopted = media.adopt(bundled, revised, |dir| {
        assemble(staged, files, dir)
            .inspect_err(|error| broken = Some((error.is::<Damaged>(), unsaved(error))))
    });
    let error = match adopted {
        Ok(_) => {
            let _ = fs::remove_dir_all(staged);
            tracing::info!(media = %id, "a picture or video arrived from the shared library");
            return Ok(Taken::In);
        }
        Err(media::ImportError::Exists(_)) if held => return Ok(Taken::Busy),
        Err(error) => error,
    };
    let why = match (broken, &error) {
        (Some((true, _)), _) => {
            let _ = fs::remove_dir_all(staged);
            return Err(error.into());
        }
        (Some((false, why)), _) => why.to_owned(),
        (None, media::ImportError::Unreadable(_)) => {
            let _ = fs::remove_dir_all(staged);
            tracing::warn!(media = %id, error = format!("{error:#}"), "couldn't use a shared picture or video");
            return Ok(Taken::Never);
        }
        (None, media::ImportError::Unchecked(_)) => UNCHECKED.to_owned(),
        (None, media::ImportError::Save(error)) => unsaved(error).to_owned(),
        (None, _) => error.to_string(),
    };
    tracing::warn!(media = %id, error = format!("{error:#}"), "couldn't take a shared picture or video; trying again in ten minutes");
    Ok(Taken::Later(why))
}

/// Where an item's manifest is until it changes, and after.
fn manifest_names(keys: &Keys, id: &MediaId) -> (String, String) {
    let item = hidden(keys, MEDIA_LABEL, &id.to_string());
    (
        format!("{item}{MANIFEST_SUFFIX}"),
        format!("{item}{CHANGED_SUFFIX}"),
    )
}

/// What the manifest at `name` holds, if it's the item's, and what it's refused as.
fn read_manifest(
    keys: &Keys,
    manifests: &OwnedFd,
    name: &str,
    id: &MediaId,
) -> Option<(Manifest, String)> {
    let plain = read_sealed(keys, manifests, name, name, MANIFEST_MAX_BYTES)?;
    let read: Manifest = serde_json::from_slice(&plain).ok()?;
    let mark = hidden(keys, REFUSED_LABEL, &hex(&Sha256::digest(&plain)));
    fits(&read, id).then_some((read, mark))
}

/// The manifest lists the files an item of its kind has, under the id it was asked for, and is
/// dated so a later change can still pass it.
fn fits(manifest: &Manifest, id: &MediaId) -> bool {
    let extra = u64::from(matches!(
        manifest.media.kind,
        livepresenter_api::library::MediaKind::Video | livepresenter_api::library::MediaKind::Audio
    ));
    manifest.media.id == *id
        && manifest.revised.leaves_room()
        && manifest.files.len() as u64 == u64::from(manifest.media.pages) + extra
        && media::file_names(manifest.media.kind, manifest.media.pages)
            .iter()
            .zip(&manifest.files)
            .enumerate()
            .all(|(at, (name, file))| {
                let most = if at < manifest.media.pages as usize {
                    media::PAGE_FILE_MAX_BYTES
                } else {
                    FILE_MAX_BYTES
                };
                *name == file.name
                    && file.bytes <= most
                    && super::unhex::<32>(&file.sha256).is_some()
            })
}

/// What the file at `name` holds, if it opens as sealed for `place`, the path in the library it
/// was written to.
fn read_sealed(
    keys: &Keys,
    folder: &OwnedFd,
    name: &str,
    place: &str,
    most: u64,
) -> Option<Vec<u8>> {
    let fd = rustix::fs::openat(
        folder,
        name,
        OFlags::RDONLY | OFlags::NOFOLLOW | OFlags::NONBLOCK | OFlags::CLOEXEC,
        Mode::empty(),
    )
    .ok()?;
    let file = fs::File::from(fd);
    file.metadata().ok()?.is_file().then_some(())?;
    let mut bytes = Vec::new();
    file.take(most + 1).read_to_end(&mut bytes).ok()?;
    (bytes.len() as u64 <= most).then_some(())?;
    keys.open_at(&bytes, place)
}

/// Joins each file's chunks in the folder `adopt` gives, refusing any whose hash isn't the one
/// its manifest names.
fn assemble(staged: &Path, files: &[Carried], dir: &Path) -> Result<()> {
    for (at, file) in files.iter().enumerate() {
        let path = dir.join(&file.name);
        let mut out = fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path)
            .with_context(|| format!("writing {}", path.display()))?;
        let mut hash = Sha256::new();
        for index in 0..chunks(file.bytes) {
            let chunk = fs::read(staged.join(format!("{at}-{index}")))?;
            hash.update(&chunk);
            out.write_all(&chunk)?;
        }
        out.sync_all()?;
        if hex(&hash.finalize()) != file.sha256 {
            return Err(Damaged(file.name.clone()).into());
        }
    }
    Ok(())
}
