//! Videos, images and presentations, kept in the home: the media file lists them and the media
//! folder holds each one's files under its id. FFmpeg reads every imported file in its own
//! process, and the engine keeps only what it wrote from that: a page PNG per still, and a
//! video's own bytes beside its first frame.

use std::collections::BTreeMap;
use std::fs;
use std::io::ErrorKind;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};
use std::time::{Duration, SystemTime};

use anyhow::{Context, Result, bail};
use livepresenter_api::SetLoop;
use livepresenter_api::bundles::BundledMedia;
use livepresenter_api::home::{MEDIA_DIR, MEDIA_FILE};
use livepresenter_api::library::{
    Label, MEDIA_ITEMS_MAX, MEDIA_PAGES_MAX, MEDIA_PLAYS_MIN_MS, MEDIA_THUMBNAIL_HEIGHT,
    MEDIA_THUMBNAIL_WIDTH, MediaId, MediaKind, MediaList, MediaSettings, MediaSummary, Rotation,
    Scaling, Slide, Volume,
};
use livepresenter_api::screens::NoteText;
use livepresenter_api::theme::{CANVAS_HEIGHT, CANVAS_WIDTH};
use livepresenter_api::{SLIDE_TEXT_MAX_CHARS, SlideText};
use rustix::fs::{CWD, RenameFlags, renameat_with};
use serde::{Deserialize, Serialize};

use crate::audio::Levels;
use crate::ffmpeg::{Conversion, IMAGE_CODECS, Probe, Tools, VIDEO_CODECS};
use crate::home::{parse_own_file, replace_own_file};
use crate::render::Picture;
use crate::tokens::{digest_bytes, read_if_present, read_own_file};
use crate::video::{Decoder, Soundtrack, Stream};

/// A page is never stored larger than the canvas's largest output, 4K UHD.
pub const PAGE_MAX_WIDTH: u32 = 3840;
pub const PAGE_MAX_HEIGHT: u32 = 2160;
/// A page's PNG is never larger than its pixels stored with no compression at all.
pub(crate) const PAGE_FILE_MAX_BYTES: u64 = 40 * 1024 * 1024;
const SOURCE: &str = "source";
/// What ffprobe found in a video's original, kept beside it so putting the video live doesn't
/// wait on ffprobe.
const PROBE_FILE: &str = "probe.json";
const PROBE_MAX_BYTES: u64 = 4096;
/// A video's first frame as playing it shows it, kept beside its original where page 0 may not be:
/// an older version drew page 0 in other colours or another shape, and a bundle or the shared
/// library may bring one of those.
const FIRST_FRAME_FILE: &str = "first-frame.png";
const POSTER_AT: Duration = Duration::from_secs(1);
const STAGING_PREFIX: &str = ".import-";

#[derive(Debug)]
pub struct Media {
    index: PathBuf,
    dir: PathBuf,
    store: Mutex<Store>,
    tools: OnceLock<Result<Tools, String>>,
    /// Set as the engine stops, so a presentation being drawn gives up rather than holding it.
    stopping: AtomicBool,
    /// Each item's volume as every mixer reads it.
    levels: Arc<Levels>,
    in_use: OnceLock<InUse>,
    /// The last picture put behind words, so each slide of a song doesn't read it again.
    behind: Mutex<Option<(Behind, Picture)>>,
}

/// What a picture behind words was read from: the item, its file's number and when that was
/// written, and how it's trimmed and turned.
type Behind = (MediaId, u64, SystemTime, Option<u64>, Rotation, bool);

/// Each of an item's files' names and where it is.
pub type Files = Vec<(String, PathBuf)>;

/// Whether a screen shows an item or it's playing now.
struct InUse(Box<dyn Fn(&MediaId) -> bool + Send + Sync>);

impl std::fmt::Debug for InUse {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("InUse")
    }
}

/// The last change to each half of an item, absent while it's as it was imported; of two Macs'
/// changes the greater stands. They're apart so a volume set on a Mac still showing the old picture
/// doesn't bring that picture back.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Revised {
    pub files: Option<u64>,
    pub settings: Option<u64>,
    /// Imported here, or held when this Mac joined the shared library, and not yet compared with
    /// what the library has under its id.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub own: bool,
}

impl Revised {
    pub const OWN: Self = Self {
        files: None,
        settings: None,
        own: true,
    };

    pub fn is_never(&self) -> bool {
        *self == Self::default()
    }

    /// Whether a later change can still be dated past this one.
    pub fn leaves_room(&self) -> bool {
        let dated = [self.files, self.settings].into_iter().flatten();
        dated
            .map(|at| at >> REVISION_SALT_BITS)
            .all(|at| at <= LATEST_MS)
    }
}

/// The latest time a change is taken to be made at, in the year 2248.
const LATEST_MS: u64 = 1 << 43;
/// Low bits of a revision that are random, so two made at once still have an order.
const REVISION_SALT_BITS: u32 = 20;
/// The revision of settings from before changes were dated.
const UNDATED: u64 = 1;

/// A revision made now, in milliseconds since 1970 above its salt, and always past the one it
/// replaces, even on a Mac whose clock is behind.
fn revision_after(last: Option<u64>) -> u64 {
    let now = SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |now| u64::try_from(now.as_millis()).unwrap_or(u64::MAX));
    let at = now.max(last.map_or(0, |last| (last >> REVISION_SALT_BITS) + 1));
    (at << REVISION_SALT_BITS) | undated_file()
}

/// The revision of a file replaced before changes were dated.
pub fn undated_file() -> u64 {
    getrandom::u64().unwrap_or_default() >> (u64::BITS - REVISION_SALT_BITS)
}

#[derive(Debug, Clone)]
struct Store {
    items: BTreeMap<MediaId, Item>,
    /// Items whose folder was missing at start. The library leaves them out, but the media file
    /// goes on naming them, so they are back at the first start that finds the folder again.
    away: BTreeMap<MediaId, Item>,
    /// Shared items deleted here, so a file imported under one's id takes its place on every Mac.
    deleted: BTreeMap<MediaId, Revised>,
    /// What each item deleted while something still named it was, so a file of another kind with
    /// its name isn't taken for it.
    was: BTreeMap<MediaId, MediaKind>,
    on_disk: Option<String>,
}

impl Store {
    /// How many items the media file names.
    fn named(&self) -> usize {
        self.items.len() + self.away.len()
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Item {
    id: MediaId,
    name: Label,
    kind: MediaKind,
    pages: u32,
    width: u32,
    height: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    duration_ms: Option<u64>,
    #[serde(default, skip_serializing_if = "Volume::is_full")]
    volume: Volume,
    /// Whether this video loops when it ends, kept from its settings or the last `live loop` while
    /// it was live.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    looping: Option<SetLoop>,
    /// The speaker notes that came with a presentation's pages, by page.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    notes: BTreeMap<u32, NoteText>,
    /// The file names of a folder of pictures' pages, by page.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    titles: BTreeMap<u32, Label>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    shelf_folder: Option<Label>,
    #[serde(default, skip_serializing_if = "Scaling::is_fit")]
    scaling: Scaling,
    #[serde(default, skip_serializing_if = "Rotation::is_none")]
    rotation: Rotation,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    flip: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    start_ms: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    end_ms: Option<u64>,
    #[serde(default, skip_serializing_if = "Revised::is_never")]
    revised: Revised,
}

impl Item {
    fn set(&mut self) {
        self.revised.settings = Some(revision_after(self.revised.settings));
    }

    /// Settings and notes from before changes were dated count as older than any that are.
    fn revised(&self) -> Revised {
        let undated = !self.scaling.is_fit()
            || !self.rotation.is_none()
            || self.flip
            || self.start_ms.is_some()
            || self.end_ms.is_some()
            || !(self.notes.is_empty() && self.titles.is_empty());
        Revised {
            settings: self.revised.settings.or(undated.then_some(UNDATED)),
            ..self.revised
        }
    }

    fn drop_bad_trim(&mut self) {
        if !span_fits(self.duration_ms, self.start_ms, self.end_ms) {
            (self.start_ms, self.end_ms) = (None, None);
        }
    }
}

/// A probe of an original, which holds only while the original's inode, size and time are as
/// they were when it was probed.
#[derive(Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Probed {
    stamp: Stamp,
    probe: Probe,
}

#[derive(Debug, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Stamp {
    inode: u64,
    bytes: u64,
    modified_s: i64,
    modified_ns: i64,
}

impl Stamp {
    fn of(file: &Path) -> Result<Self> {
        use std::os::unix::fs::MetadataExt;
        let meta =
            fs::symlink_metadata(file).with_context(|| format!("reading {}", file.display()))?;
        Ok(Self {
            inode: meta.ino(),
            bytes: meta.len(),
            modified_s: meta.mtime(),
            modified_ns: meta.mtime_nsec(),
        })
    }
}

#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct IndexFile {
    media: Vec<Item>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    deleted: BTreeMap<MediaId, Revised>,
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    was: BTreeMap<MediaId, MediaKind>,
}

#[derive(Debug, thiserror::Error)]
pub enum ImportError {
    #[error("an item called {0} is already in the media library; delete it first to replace it")]
    Exists(String),
    #[error("the media library already holds {MEDIA_ITEMS_MAX} items; delete one first")]
    Full,
    #[error("{0}")]
    Unreadable(String),
    /// FFmpeg couldn't read it here, which says as much of this Mac as of the file.
    #[error("{0}")]
    Unchecked(String),
    #[error("{0}")]
    NoTools(String),
    #[error(transparent)]
    Save(anyhow::Error),
}

#[derive(Debug, thiserror::Error)]
pub enum VolumeError {
    #[error("nothing in the media library is called {0}; see livepresenter media list")]
    Unknown(String),
    #[error(
        "{0} is a picture or presentation, which makes no sound; only a video or sound item has a volume"
    )]
    Silent(String),
    #[error(transparent)]
    Save(anyhow::Error),
}

#[derive(Debug, thiserror::Error)]
pub enum SettingsError {
    #[error("nothing in the media library is called {0}; see livepresenter media list")]
    Unknown(String),
    #[error("{0} isn't a picture or video, so it has no settings")]
    Unshown(String),
    #[error("{0} is a picture; only a video has a start, an end or a loop")]
    Still(String),
    #[error(
        "a video's start comes before its end, at least {MEDIA_PLAYS_MIN_MS} ms apart and inside its length of {0} ms"
    )]
    Span(u64),
    #[error(transparent)]
    Unread(serde_json::Error),
    #[error(transparent)]
    Save(anyhow::Error),
}

#[derive(Debug, thiserror::Error)]
pub enum SwapError {
    #[error("nothing in the media library is called {0}; see livepresenter media list")]
    Unknown(String),
    #[error("an item can't swap its file with itself")]
    Same,
    #[error("{0} is {1} and {2} is {3}; only a file of the same kind can take an item's place")]
    Kind(String, &'static str, String, &'static str),
    #[error(transparent)]
    Save(anyhow::Error),
}

#[derive(Debug, thiserror::Error)]
pub enum DeleteError {
    #[error("nothing in the media library is called {0}; see livepresenter media list")]
    Unknown(String),
    #[error(transparent)]
    Save(anyhow::Error),
}

/// An import's folder while it's being received and checked, removed unless it's kept.
#[derive(Debug)]
pub struct Staging {
    dir: PathBuf,
    pub file: fs::File,
}

impl Staging {
    /// Where the received file is.
    pub fn path(&self) -> PathBuf {
        self.dir.join(SOURCE)
    }
}

impl Drop for Staging {
    fn drop(&mut self) {
        remove_dir(&self.dir);
    }
}

impl Media {
    /// # Errors
    /// The media file can't be read or isn't one this engine wrote.
    pub fn open(home: &Path) -> Result<Self> {
        let index = home.join(MEDIA_FILE);
        let dir = home.join(MEDIA_DIR);
        let move_aside = || {
            format!(
                "{} isn't a valid media file; move it and the {} folder aside to start with an empty media library",
                index.display(),
                dir.display()
            )
        };
        create_private_dir(&dir)?;
        let on_disk = read_if_present(&index).with_context(move_aside)?;
        let (mut items, file) = match &on_disk {
            Some(bytes) => load(bytes).with_context(move_aside)?,
            None => Default::default(),
        };
        let away: BTreeMap<_, _> = items
            .extract_if(.., |id, _| !dir.join(id.to_string()).is_dir())
            .collect();
        for id in away.keys() {
            tracing::warn!(%id, "a media item's folder is missing, so the library leaves it out until it is back");
        }
        for entry in fs::read_dir(&dir).with_context(|| format!("reading {}", dir.display()))? {
            let entry = entry.with_context(|| format!("reading {}", dir.display()))?;
            if entry
                .file_name()
                .to_string_lossy()
                .starts_with(STAGING_PREFIX)
            {
                remove_dir(&entry.path());
            }
        }
        let levels = Arc::new(Levels::default());
        for item in items.values() {
            levels.set(&item.id, item.volume);
        }
        Ok(Self {
            levels,
            index,
            dir,
            store: Mutex::new(Store {
                items,
                away,
                deleted: file.deleted,
                was: file.was,
                on_disk: on_disk.as_deref().map(digest_bytes),
            }),
            tools: OnceLock::new(),
            stopping: AtomicBool::new(false),
            in_use: OnceLock::new(),
            behind: Mutex::new(None),
        })
    }

    /// Has a change from another Mac wait while `used` says the item is on a screen or playing.
    pub fn wait_while(&self, used: impl Fn(&MediaId) -> bool + Send + Sync + 'static) {
        let _ = self.in_use.set(InUse(Box::new(used)));
    }

    pub fn in_use(&self, id: &MediaId) -> bool {
        self.in_use.get().is_some_and(|used| (used.0)(id))
    }

    /// Makes any import still drawing give up, for an engine that is stopping.
    pub fn stop_imports(&self) {
        self.stopping.store(true, Ordering::Relaxed);
    }

    pub fn levels(&self) -> Arc<Levels> {
        Arc::clone(&self.levels)
    }

    /// Keeps how loud a video or sound item plays, and has anything playing it take it at once.
    pub fn set_volume(&self, id: &MediaId, volume: Volume) -> Result<MediaSummary, VolumeError> {
        let mut store = self.lock();
        let mut next = store.clone();
        let item = next
            .items
            .get_mut(id)
            .ok_or_else(|| VolumeError::Unknown(id.to_string()))?;
        if !matches!(item.kind, MediaKind::Video | MediaKind::Audio) {
            return Err(VolumeError::Silent(id.to_string()));
        }
        item.volume = volume;
        item.set();
        let kept = summary(item);
        self.save(&mut next).map_err(VolumeError::Save)?;
        *store = next;
        self.levels.set(id, volume);
        Ok(kept)
    }

    /// Sets how a picture or video fills the screen and the part of a video that plays, to what
    /// `change` makes of the settings kept now.
    pub fn set_settings(
        &self,
        id: &MediaId,
        change: impl FnOnce(&MediaSettings) -> Result<MediaSettings, serde_json::Error>,
    ) -> Result<(MediaSummary, MediaSettings), SettingsError> {
        let mut store = self.lock();
        let mut next = store.clone();
        let item = next
            .items
            .get_mut(id)
            .ok_or_else(|| SettingsError::Unknown(id.to_string()))?;
        if !matches!(item.kind, MediaKind::Video | MediaKind::Image) {
            return Err(SettingsError::Unshown(id.to_string()));
        }
        let settings = change(&MediaSettings {
            scaling: item.scaling,
            rotation: item.rotation,
            flip: item.flip,
            start_ms: item.start_ms,
            end_ms: item.end_ms,
            loops: item.looping.as_ref().is_some_and(|set| set.on),
            soft: item.looping.as_ref().is_some_and(|set| set.soft),
        })
        .map_err(SettingsError::Unread)?;
        let trimmed = settings.start_ms.is_some() || settings.end_ms.is_some();
        if (trimmed || settings.loops) && item.kind != MediaKind::Video {
            return Err(SettingsError::Still(id.to_string()));
        }
        let length = item.duration_ms.unwrap_or(u64::MAX);
        if !span_fits(item.duration_ms, settings.start_ms, settings.end_ms) {
            return Err(SettingsError::Span(length));
        }
        item.scaling = settings.scaling;
        item.rotation = settings.rotation;
        item.flip = settings.flip;
        item.start_ms = settings.start_ms.filter(|&start| start > 0);
        item.end_ms = settings.end_ms.filter(|&end| end < length);
        item.set();
        if item.kind == MediaKind::Video {
            item.looping = Some(SetLoop {
                on: settings.loops,
                soft: settings.soft && settings.loops,
            });
        }
        let kept = summary(item);
        self.save(&mut next).map_err(SettingsError::Save)?;
        *store = next;
        Ok((kept, settings))
    }

    /// Where a video starts playing; zero for anything else.
    pub fn start(&self, id: &MediaId) -> u64 {
        self.lock()
            .items
            .get(id)
            .and_then(|item| item.start_ms)
            .unwrap_or(0)
    }

    /// How a picture or video fills the screen; anything else fits.
    pub fn scaling(&self, id: &MediaId) -> Scaling {
        self.lock()
            .items
            .get(id)
            .map_or(Scaling::Fit, |item| item.scaling)
    }

    /// Files the item in a folder on its shelf, or takes it out of one, or None when the
    /// library has no such item.
    pub fn set_shelf_folder(
        &self,
        id: &MediaId,
        folder: Option<Label>,
    ) -> Result<Option<MediaSummary>> {
        let mut store = self.lock();
        let mut next = store.clone();
        let Some(item) = next.items.get_mut(id) else {
            return Ok(None);
        };
        item.shelf_folder = folder;
        let kept = summary(item);
        self.save(&mut next)?;
        *store = next;
        Ok(Some(kept))
    }

    /// Gives an item a new name, or None when the library holds nothing with its id.
    pub fn rename(&self, id: &MediaId, name: Label) -> Result<Option<MediaSummary>> {
        let mut store = self.lock();
        let mut next = store.clone();
        let Some(item) = next.items.get_mut(id) else {
            return Ok(None);
        };
        item.name = name;
        item.set();
        let kept = summary(item);
        self.save(&mut next)?;
        *store = next;
        Ok(Some(kept))
    }

    /// Whether a video loops when it ends, when it has been set while the video was live.
    pub fn looping(&self, id: &MediaId) -> Option<SetLoop> {
        self.lock().items.get(id)?.looping.clone()
    }

    /// Keeps whether a video loops when it ends, for each time it goes live after.
    pub fn set_looping(&self, id: &MediaId, looping: &SetLoop) -> Result<()> {
        let mut store = self.lock();
        let mut next = store.clone();
        let Some(item) = next.items.get_mut(id) else {
            return Ok(());
        };
        if item.looping.as_ref() == Some(looping) {
            return Ok(());
        }
        item.looping = Some(looping.clone());
        item.set();
        self.save(&mut next)?;
        *store = next;
        Ok(())
    }

    pub fn list(&self) -> MediaList {
        MediaList {
            media: self.lock().items.values().map(summary).collect(),
        }
    }

    /// The item's slides, or None when the library has no such item.
    pub fn slides(&self, id: &MediaId) -> Option<Vec<Slide>> {
        let store = self.lock();
        let item = store.items.get(id)?;
        Some(match item.kind {
            MediaKind::Video => vec![Slide::Video { media: id.clone() }],
            MediaKind::Audio => Vec::new(),
            MediaKind::Image | MediaKind::Presentation => (0..item.pages)
                .map(|page| Slide::Page {
                    media: id.clone(),
                    page,
                    notes: item.notes.get(&page).cloned(),
                    title: item.titles.get(&page).cloned(),
                })
                .collect(),
        })
    }

    /// The item as a bundle lists it, when it was last changed, and each of its files' names and
    /// where it is, or None when the library has no such item.
    pub fn bundled(&self, id: &MediaId) -> Option<(BundledMedia, Revised, Files)> {
        let item = self.lock().items.get(id)?.clone();
        let folder = self.folder(id);
        let revised = item.revised();
        let files = file_names(item.kind, item.pages)
            .into_iter()
            .map(|name| {
                let path = folder.join(&name);
                (name, path)
            })
            .collect();
        Some((
            BundledMedia {
                id: item.id,
                name: item.name,
                kind: item.kind,
                pages: item.pages,
                width: item.width,
                height: item.height,
                duration_ms: item.duration_ms,
                volume: item.volume,
                looping: item.looping,
                notes: item.notes,
                titles: item.titles,
                scaling: item.scaling,
                rotation: item.rotation,
                flip: item.flip,
                start_ms: item.start_ms,
                end_ms: item.end_ms,
            },
            revised,
            files,
        ))
    }

    /// Reads and decodes one page the engine wrote, refusing one whose size or format isn't
    /// what the media file says, so a changed file can't make the engine allocate more. A video
    /// with a start shows that frame instead of its first.
    pub fn page(&self, id: &MediaId, page: u32) -> Result<Picture> {
        let facts = {
            let store = self.lock();
            let item = store
                .items
                .get(id)
                .with_context(|| format!("{id} isn't in the media library"))?;
            if page >= item.pages {
                bail!("{id} has {} pages", item.pages);
            }
            (
                item.kind,
                (item.width, item.height),
                item.start_ms,
                item.rotation,
                item.flip,
            )
        };
        let (kind, size, start, rotation, flip) = facts;
        let drawn = match (kind, start) {
            (MediaKind::Video, Some(start)) => {
                let (tools, source, probe) = self.original(id)?;
                Some(draw(&tools, &source, &probe, Duration::from_millis(start))?)
            }
            (MediaKind::Video, None) => self.first_frame(id, size).unwrap_or_else(|error| {
                tracing::warn!(error = format!("{error:#}"), %id, "couldn't draw a video's first frame, so its stored one shows");
                None
            }),
            _ => None,
        };
        let picture = match drawn {
            Some(picture) => picture,
            None => read_page(&self.folder(id).join(page_file(page)), size)?,
        };
        Ok(oriented(picture, rotation, flip))
    }

    /// A video's first frame when its page 0, of `size`, may not be as playing shows it: the one
    /// kept, or else drawn now and kept. None when page 0 is right.
    fn first_frame(&self, id: &MediaId, size: (u32, u32)) -> Result<Option<Picture>> {
        let (tools, source, probe) = self.original(id)?;
        let shown = page_size(&probe);
        if shown == size && probe.conversion == Conversion::default() {
            return Ok(None);
        }
        let kept = source.with_file_name(FIRST_FRAME_FILE);
        if let Ok(picture) = read_page(&kept, shown) {
            return Ok(Some(picture));
        }
        let picture = draw(&tools, &source, &probe, Duration::ZERO)?;
        if let Err(error) = write_page(&kept, &picture) {
            tracing::warn!(error = format!("{error:#}"), %id, "couldn't keep a video's first frame");
        }
        Ok(Some(picture))
    }

    /// A video's original and what ffprobe finds in it, refusing anything but a plain file.
    fn original(&self, id: &MediaId) -> Result<(Tools, PathBuf, Probe)> {
        let tools = self.tools()?;
        let source = self.folder(id).join(SOURCE);
        if !fs::symlink_metadata(&source).is_ok_and(|meta| meta.file_type().is_file()) {
            bail!("{id}'s original isn't the file LivePresenter kept");
        }
        let probe = probed(&tools, &source)?;
        Ok((tools, source, probe))
    }

    /// The item's first page to go behind words, read only when it isn't the last one read.
    pub fn behind(&self, id: &MediaId) -> Result<Picture> {
        let (start, rotation, flip) = {
            let store = self.lock();
            let item = store
                .items
                .get(id)
                .with_context(|| format!("{id} isn't in the media library"))?;
            (item.start_ms, item.rotation, item.flip)
        };
        let file = start.map_or_else(|| page_file(0), |_| SOURCE.to_owned());
        let file = self.folder(id).join(file);
        let facts = fs::symlink_metadata(&file)
            .with_context(|| format!("{} is missing", file.display()))?;
        let read = (
            id.clone(),
            facts.ino(),
            facts.modified()?,
            start,
            rotation,
            flip,
        );
        let mut behind = self.behind.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some((held, picture)) = behind.as_ref()
            && *held == read
        {
            return Ok(picture.clone());
        }
        let picture = self.page(id, 0)?;
        *behind = Some((read, picture.clone()));
        Ok(picture)
    }

    /// The item's first page, or a video's poster, shrunk to fit inside the thumbnail box, each
    /// pixel of a page the average of the ones it covers so fine lines and words don't break up.
    pub fn thumbnail(&self, id: &MediaId) -> Result<Picture> {
        if self.lock().items.get(id).map(|item| item.kind) == Some(MediaKind::Video) {
            return self.poster(id, MEDIA_THUMBNAIL_WIDTH, MEDIA_THUMBNAIL_HEIGHT);
        }
        let page = self.page(id, 0)?;
        let (width, height) = fit(
            page.width,
            page.height,
            MEDIA_THUMBNAIL_WIDTH,
            MEDIA_THUMBNAIL_HEIGHT,
        );
        Ok(shrink(&page, width, height))
    }

    /// The item's first page, or a video's poster as large as the canvas holds it, for a back wall.
    pub fn is_video(&self, id: &MediaId) -> bool {
        self.lock()
            .items
            .get(id)
            .is_some_and(|item| item.kind == MediaKind::Video)
    }

    pub fn backdrop(&self, id: &MediaId) -> Result<Picture> {
        let kind = self.lock().items.get(id).map(|item| item.kind);
        match kind {
            Some(MediaKind::Video) => self.poster(id, CANVAS_WIDTH, CANVAS_HEIGHT),
            Some(MediaKind::Audio) => bail!("{id} is sound"),
            _ => self.page(id, 0),
        }
    }

    /// A video's picture a second in, past the black many clips open on, or halfway through a
    /// shorter one, fitted inside a box `wide` by `high`.
    fn poster(&self, id: &MediaId, wide: u32, high: u32) -> Result<Picture> {
        let (tools, source, probe) = self.original(id)?;
        let (rotation, flip) = self.orientation(id);
        let at = probe
            .seconds
            .filter(|seconds| seconds.is_finite() && *seconds > 0.0)
            .map_or(POSTER_AT, |seconds| {
                POSTER_AT.min(Duration::from_secs_f64(seconds / 2.0))
            });
        let (width, height) = unturned(
            rotation,
            fit_turned(rotation, probe.width, probe.height, wide, high),
        );
        let rgba = tools.still(&source, at, (width, height), probe.conversion)?;
        let picture = Picture {
            width,
            height,
            rgba,
        };
        Ok(oriented(picture, rotation, flip))
    }

    /// How an item is turned and whether it's mirrored; neither for one the library hasn't got.
    pub fn orientation(&self, id: &MediaId) -> (Rotation, bool) {
        self.lock()
            .items
            .get(id)
            .map_or((Rotation::None, false), |item| (item.rotation, item.flip))
    }

    /// A sound item's original and how long it runs, refusing anything that isn't sound.
    pub fn sound(&self, id: &MediaId) -> Result<(PathBuf, Option<Duration>), ImportError> {
        let item = self
            .lock()
            .items
            .get(id)
            .map(|item| (item.kind, item.duration_ms));
        let Some((MediaKind::Audio, length)) = item else {
            return Err(ImportError::Unreadable(format!(
                "{id} isn't a sound item in the media library"
            )));
        };
        let source = self.folder(id).join(SOURCE);
        if !fs::symlink_metadata(&source).is_ok_and(|meta| meta.file_type().is_file()) {
            return Err(ImportError::Unreadable(format!(
                "{id}'s original isn't the file LivePresenter kept; import it again"
            )));
        }
        Ok((source, length.map(Duration::from_millis)))
    }

    /// Starts decoding a video item for the screens at no more than the canvas's size, `from` a
    /// point in it, refusing one whose original no longer reads as a video LivePresenter plays.
    pub fn playback(&self, id: &MediaId, from: Duration) -> Result<Stream, ImportError> {
        let item = self.lock().items.get(id).map(|item| {
            (
                item.kind,
                item.start_ms,
                item.end_ms,
                item.rotation,
                item.flip,
            )
        });
        let Some((MediaKind::Video, start, end, rotation, flip)) = item else {
            return Err(ImportError::Unreadable(format!(
                "{id} isn't a video in the media library"
            )));
        };
        let start = Duration::from_millis(start.unwrap_or(0));
        let until = end.map(Duration::from_millis);
        let from = until.map_or(from, |until| from.min(until)).max(start);
        let tools = self.tools()?;
        let source = self.folder(id).join(SOURCE);
        if !fs::symlink_metadata(&source).is_ok_and(|meta| meta.file_type().is_file()) {
            return Err(ImportError::Unreadable(format!(
                "{id}'s original isn't the file LivePresenter kept; import it again"
            )));
        }
        let probe = probed(&tools, &source)
            .map_err(|error| ImportError::Unreadable(format!("{error:#}")))?;
        if probe.format.ends_with("_pipe") || !VIDEO_CODECS.contains(&probe.codec.as_str()) {
            return Err(ImportError::Unreadable(format!(
                "{id}'s original isn't a video LivePresenter plays; import it again"
            )));
        }
        let (width, height) = fit_turned(
            rotation,
            probe.width,
            probe.height,
            CANVAS_WIDTH,
            CANVAS_HEIGHT,
        );
        // The average says nothing about how close an uneven file's frames come.
        let most = match probe.frame_rate {
            Some((n, d)) if u64::from(n) <= 60 * u64::from(d) => (60, 1),
            _ => (30, 1),
        };
        // Whole hundredths of a second, as the sound is mixed, so both come round at the same moment.
        let end = until
            .into_iter()
            .chain(
                probe
                    .seconds
                    .and_then(|s| Duration::try_from_secs_f64(s).ok()),
            )
            .min()
            .and_then(|end| end.checked_sub(start))
            .and_then(|plays| u64::try_from(plays.as_millis().div_ceil(10)).ok())
            .filter(|&plays| plays > 0)
            .map(|plays| start + Duration::from_millis(plays * 10));
        let child = tools
            .stream(
                &source,
                ((width, height), probe.conversion),
                (rotation, flip),
                most,
                from,
                until,
            )
            .map_err(ImportError::Save)?;
        Ok(Stream {
            child: Decoder(child),
            width,
            height,
            from,
            start,
            end,
            sound: probe.sound.then(|| Soundtrack {
                start,
                end,
                tools,
                media: id.clone(),
                source,
                outlet: None,
                levels: self.levels(),
                looping: None,
                bus: None,
            }),
            first: None,
        })
    }

    /// Refuses an import that can't be kept, before its file is sent.
    pub fn check_new(&self, id: &MediaId) -> Result<(), ImportError> {
        let store = self.lock();
        if store.items.contains_key(id) {
            return Err(ImportError::Exists(id.to_string()));
        }
        if store.named() >= MEDIA_ITEMS_MAX {
            return Err(ImportError::Full);
        }
        Ok(())
    }

    /// A private folder to receive an import's file in.
    pub fn stage(&self) -> Result<Staging, ImportError> {
        let mut random = [0_u8; 16];
        getrandom::fill(&mut random)
            .map_err(|error| ImportError::Save(anyhow::anyhow!("no system randomness: {error}")))?;
        let dir = self.dir.join(format!(
            "{STAGING_PREFIX}{}",
            random
                .iter()
                .fold(String::new(), |hex, b| hex + &format!("{b:02x}"))
        ));
        create_private_dir(&dir).map_err(ImportError::Save)?;
        let mut options = fs::OpenOptions::new();
        options.write(true).create_new(true);
        #[cfg(unix)]
        std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
        let file = options.open(dir.join(SOURCE));
        let staging = |file| Staging {
            dir: dir.clone(),
            file,
        };
        match file {
            Ok(file) => Ok(staging(file)),
            Err(error) => {
                remove_dir(&dir);
                Err(ImportError::Save(
                    anyhow::Error::from(error).context("creating an import's file"),
                ))
            }
        }
    }

    /// Reads the staged file, a .pptx presentation or else a video or image FFmpeg reads,
    /// keeps it as `id`, and saves the library. Blocks for as long as reading it takes; a
    /// presentation gives up drawing once `abandoned` is set.
    pub fn import(
        &self,
        staging: &Staging,
        id: &MediaId,
        name: Label,
        abandoned: &AtomicBool,
    ) -> Result<MediaSummary, ImportError> {
        let source = staging.dir.join(SOURCE);
        let unreadable = |error: anyhow::Error| ImportError::Unreadable(format!("{error:#}"));
        if crate::zip::is_zip(&source) || crate::pdf::is_pdf(&source) {
            return self.import_presentation(staging, id, name, abandoned);
        }
        if let Some(kept) = self.import_photo(staging, id, &name, abandoned) {
            return kept;
        }
        let tools = self.tools()?;
        if let Some(sound) = tools.sound_only(&source).map_err(unreadable)? {
            return self.keep(
                staging,
                Item {
                    id: id.clone(),
                    volume: Volume::FULL,
                    looping: None,
                    notes: BTreeMap::new(),
                    titles: BTreeMap::new(),
                    shelf_folder: None,
                    revised: Revised::OWN,
                    scaling: Scaling::Fit,
                    rotation: Rotation::None,
                    flip: false,
                    start_ms: None,
                    end_ms: None,
                    name,
                    kind: MediaKind::Audio,
                    pages: 0,
                    width: 0,
                    height: 0,
                    duration_ms: sound
                        .length
                        .map(|d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX)),
                },
            );
        }
        let probe = tools.probe(&source).map_err(unreadable)?;
        let kind = if probe.format.ends_with("_pipe") {
            if !IMAGE_CODECS.contains(&probe.codec.as_str()) {
                return Err(ImportError::Unreadable(format!(
                    "{} images aren't supported",
                    probe.codec
                )));
            }
            MediaKind::Image
        } else {
            if !VIDEO_CODECS.contains(&probe.codec.as_str()) {
                return Err(ImportError::Unreadable(format!(
                    "{} video isn't supported",
                    probe.codec
                )));
            }
            MediaKind::Video
        };
        let picture = draw(&tools, &source, &probe, Duration::ZERO).map_err(unreadable)?;
        let page = staging.dir.join(page_file(0));
        write_page(&page, &picture).map_err(ImportError::Save)?;
        if kind == MediaKind::Image {
            fs::remove_file(&source)
                .context("removing an image's original")
                .map_err(ImportError::Save)?;
        } else {
            keep_probe(&source, &probe);
            // A volume without hard links only has the frame drawn again when it's first shown.
            if probe.conversion != Conversion::default() {
                let _ = fs::hard_link(&page, staging.dir.join(FIRST_FRAME_FILE));
            }
        }
        self.keep(
            staging,
            Item {
                id: id.clone(),
                volume: Volume::FULL,
                looping: None,
                notes: BTreeMap::new(),
                titles: BTreeMap::new(),
                shelf_folder: None,
                revised: Revised::OWN,
                scaling: Scaling::Fit,
                rotation: Rotation::None,
                flip: false,
                start_ms: None,
                end_ms: None,
                name,
                kind,
                pages: 1,
                width: picture.width,
                height: picture.height,
                duration_ms: (kind == MediaKind::Video)
                    .then(|| {
                        probe
                            .seconds
                            .and_then(|s| Duration::try_from_secs_f64(s).ok())
                    })
                    .flatten()
                    .map(|d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX)),
            },
        )
    }

    /// Keeps the staged file as a picture if it is a JPEG or HEIF photo, decoded without FFmpeg;
    /// None when it isn't one, to be read as any other file is.
    fn import_photo(
        &self,
        staging: &Staging,
        id: &MediaId,
        name: &Label,
        abandoned: &AtomicBool,
    ) -> Option<Result<MediaSummary, ImportError>> {
        let source = staging.dir.join(SOURCE);
        if !crate::photo::is_photo(&source) {
            return None;
        }
        let stop = || abandoned.load(Ordering::Relaxed) || self.stopping.load(Ordering::Relaxed);
        let (rgba, width, height) = match crate::photo::picture(&source, &stop) {
            Ok(picture) => picture?,
            Err(error) => return Some(Err(ImportError::Unreadable(format!("{error:#}")))),
        };
        let saved = crate::render::encode_png(&rgba, width, height)
            .and_then(|png| crate::home::write_private(&staging.dir.join(page_file(0)), &png))
            .and_then(|()| fs::remove_file(&source).context("removing an image's original"));
        if let Err(error) = saved {
            return Some(Err(ImportError::Save(error)));
        }
        Some(self.keep(
            staging,
            Item {
                id: id.clone(),
                volume: Volume::FULL,
                looping: None,
                notes: BTreeMap::new(),
                titles: BTreeMap::new(),
                shelf_folder: None,
                revised: Revised::OWN,
                scaling: Scaling::Fit,
                rotation: Rotation::None,
                flip: false,
                start_ms: None,
                end_ms: None,
                name: name.clone(),
                kind: MediaKind::Image,
                pages: 1,
                width,
                height,
                duration_ms: None,
            },
        ))
    }

    /// Draws each slide of the staged .pptx file, each picture of a zip of pictures, or each
    /// page of a PDF, as a page and keeps them as `id`; the file itself isn't kept.
    fn import_presentation(
        &self,
        staging: &Staging,
        id: &MediaId,
        name: Label,
        abandoned: &AtomicBool,
    ) -> Result<MediaSummary, ImportError> {
        let source = staging.dir.join(SOURCE);
        let mut unsaved = None;
        if crate::zip::Zip::open(&source).is_ok_and(|zip| is_keynote(&zip)) {
            return Err(ImportError::Unreadable(KEYNOTE_REFUSAL.to_owned()));
        }
        let deck = if crate::pdf::is_pdf(&source) {
            Deck::Pdf
        } else if crate::zip::Zip::open(&source)
            .is_ok_and(|zip| crate::pictures::is_picture_set(&zip))
        {
            Deck::Pictures
        } else {
            Deck::Slides
        };
        let tools = match deck {
            Deck::Pictures => Some(self.tools()?),
            Deck::Slides => self.tools().ok(),
            Deck::Pdf => None,
        };
        let picture = staging.dir.join(".picture");
        let stop = || abandoned.load(Ordering::Relaxed) || self.stopping.load(Ordering::Relaxed);
        let mut notes = BTreeMap::new();
        let mut titles = BTreeMap::new();
        let mut lossy_slides = Vec::new();
        let mut save = |number, rgba: &[u8], width, height, words: Option<String>| {
            if let Some(kept) = words.as_deref().and_then(kept_notes) {
                notes.insert(number, kept);
            }
            crate::render::encode_png(rgba, width, height)
                .and_then(|png| {
                    crate::home::write_private(&staging.dir.join(page_file(number)), &png)
                })
                .map_err(|error| {
                    unsaved = Some(error);
                    anyhow::anyhow!("a page couldn't be saved")
                })
        };
        let drawn = match (&tools, deck) {
            (_, Deck::Pdf) => crate::pdf::render(&source, &stop, save),
            (Some(tools), Deck::Pictures) => {
                crate::pictures::render(&source, tools, &picture, &stop, |n, rgba, w, h, title| {
                    if let Some(title) = title {
                        titles.insert(n, title);
                    }
                    save(n, rgba, w, h, None)
                })
            }
            _ => crate::pptx::render(&source, tools.as_ref(), &picture, &stop, save).map(
                |(drawn, lossy)| {
                    lossy_slides = lossy;
                    drawn
                },
            ),
        };
        let _ = fs::remove_file(&picture);
        if let Some(error) = unsaved {
            return Err(ImportError::Save(error));
        }
        let (pages, width, height) = drawn.map_err(|error| {
            let what = match deck {
                Deck::Pictures => "those pictures",
                Deck::Pdf => "that PDF",
                Deck::Slides => "that presentation",
            };
            ImportError::Unreadable(format!("{what} can't be imported: {error:#}"))
        })?;
        fs::remove_file(&source)
            .context("removing a presentation's original")
            .map_err(ImportError::Save)?;
        self.keep(
            staging,
            Item {
                id: id.clone(),
                volume: Volume::FULL,
                looping: None,
                name,
                kind: MediaKind::Presentation,
                pages,
                width,
                height,
                duration_ms: None,
                notes,
                titles,
                shelf_folder: None,
                revised: Revised::OWN,
                scaling: Scaling::Fit,
                rotation: Rotation::None,
                flip: false,
                start_ms: None,
                end_ms: None,
            },
        )
        .map(|kept| MediaSummary {
            lossy_slides,
            ..kept
        })
    }

    /// Keeps an item from a bundle as it came, once each page decodes at the item's size and a
    /// video's source is one FFmpeg plays; `fill` writes the item's files into the folder given. One
    /// whose files were `revised` takes the place of older files held here, as `swap` would.
    ///
    /// # Errors
    /// The item is taken or doesn't check out, or its files couldn't be written or kept.
    pub fn adopt(
        &self,
        bundled: BundledMedia,
        revised: Revised,
        fill: impl FnOnce(&Path) -> Result<()>,
    ) -> Result<MediaSummary, ImportError> {
        let unreadable =
            |why: String| ImportError::Unreadable(format!("the media item {}: {why}", bundled.id));
        let unchecked =
            |why: String| ImportError::Unchecked(format!("the media item {}: {why}", bundled.id));
        if revised.files.is_none() || !self.holds(&bundled.id) {
            self.check_new(&bundled.id)?;
        }
        let sound = bundled.kind == MediaKind::Audio;
        let fits = match bundled.kind {
            MediaKind::Audio => (bundled.pages, bundled.width, bundled.height) == (0, 0, 0),
            MediaKind::Image | MediaKind::Video => bundled.pages == 1,
            MediaKind::Presentation => (1..=MEDIA_PAGES_MAX).contains(&bundled.pages),
        };
        if let Some(why) = misfit(&bundled) {
            return Err(unreadable(why.into()));
        }
        if !fits
            || !sound
                && (!(1..=PAGE_MAX_WIDTH).contains(&bundled.width)
                    || !(1..=PAGE_MAX_HEIGHT).contains(&bundled.height))
        {
            return Err(unreadable(format!(
                "{} pages of {} by {} isn't something the engine keeps",
                bundled.pages, bundled.width, bundled.height
            )));
        }
        let staging = self.stage()?;
        let source = staging.dir.join(SOURCE);
        fs::remove_file(&source)
            .context("clearing an import's folder")
            .map_err(ImportError::Save)?;
        fill(&staging.dir).map_err(|error| unreadable(format!("{error:#}")))?;
        for page in 0..bundled.pages {
            let path = staging.dir.join(page_file(page));
            let bytes = read_own_file(&path, PAGE_FILE_MAX_BYTES)
                .map_err(|error| unreadable(format!("{error:#}")))?
                .ok_or_else(|| unreadable(format!("page {page} is missing")))?;
            decode_page(&bytes, bundled.width, bundled.height)
                .map_err(|error| unreadable(format!("page {page}: {error:#}")))?;
        }
        let mut duration_ms = None;
        if sound {
            let played = self
                .tools()?
                .sound_only(&source)
                .map_err(|error| unchecked(format!("{error:#}")))?
                .ok_or_else(|| unchecked("its sound isn't something FFmpeg plays".into()))?;
            duration_ms = played
                .length
                .map(|d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX));
        }
        if bundled.kind == MediaKind::Video {
            let probe = self
                .tools()?
                .probe(&source)
                .map_err(|error| unchecked(format!("{error:#}")))?;
            if probe.format.ends_with("_pipe") || !VIDEO_CODECS.contains(&probe.codec.as_str()) {
                return Err(unreadable(format!("{} video isn't supported", probe.codec)));
            }
            duration_ms = probe
                .seconds
                .and_then(|s| Duration::try_from_secs_f64(s).ok())
                .map(|d| u64::try_from(d.as_millis()).unwrap_or(u64::MAX));
        }
        if !span_fits(duration_ms, bundled.start_ms, bundled.end_ms) {
            return Err(unreadable("its start and end don't fit its length".into()));
        }
        self.keep(
            &staging,
            Item {
                id: bundled.id,
                volume: bundled.volume,
                looping: bundled.looping,
                notes: bundled.notes,
                titles: bundled.titles,
                shelf_folder: None,
                revised,
                scaling: bundled.scaling,
                rotation: bundled.rotation,
                flip: bundled.flip,
                start_ms: bundled.start_ms,
                end_ms: bundled.end_ms,
                name: bundled.name,
                kind: bundled.kind,
                pages: bundled.pages,
                width: bundled.width,
                height: bundled.height,
                duration_ms,
            },
        )
    }

    /// Takes the name, volume and settings another Mac gave an item held here, and its notes where
    /// this Mac's copy came without them.
    ///
    /// # Errors
    /// They aren't ones an item of its kind has, or couldn't be saved.
    pub fn take_settings(&self, from: BundledMedia, revised: Revised) -> Result<()> {
        if let Some(why) = misfit(&from) {
            bail!("the media item {}: {why}", from.id);
        }
        let mut store = self.lock();
        let mut next = store.clone();
        let item = next.items.get_mut(&from.id).context("it was deleted")?;
        let held = item.revised();
        if item.kind != from.kind || held.own || held.settings >= revised.settings {
            return Ok(());
        }
        if item.notes.is_empty() && item.revised.files == revised.files {
            item.notes = from.notes;
            item.titles = from.titles;
        }
        // The other Mac's from before changes were dated were never meant for this one.
        if revised.settings > Some(UNDATED) {
            item.name = from.name;
            item.volume = from.volume;
            item.looping = from.looping;
        }
        item.scaling = from.scaling;
        item.rotation = from.rotation;
        item.flip = from.flip;
        item.start_ms = from.start_ms;
        item.end_ms = from.end_ms;
        item.revised.settings = revised.settings;
        item.drop_bad_trim();
        let volume = item.volume;
        self.save(&mut next)?;
        *store = next;
        self.levels.set(&from.id, volume);
        Ok(())
    }

    /// Dates an item as the shared library will have it, unless it changed since it was `was`.
    pub fn settle(&self, id: &MediaId, was: Revised, now: Revised) -> Result<()> {
        let mut store = self.lock();
        let mut next = store.clone();
        let item = next.items.get_mut(id).filter(|it| it.revised() == was);
        item.context("it changed while it was read")?.revised = now;
        self.save(&mut next)?;
        *store = next;
        Ok(())
    }

    /// Has the next pass compare everything held here with the library this Mac just joined.
    pub fn joined(&self) -> Result<()> {
        let mut store = self.lock();
        let mut next = store.clone();
        next.deleted.clear();
        for item in next.items.values_mut().chain(next.away.values_mut()) {
            item.revised = Revised::OWN;
        }
        self.save(&mut next)?;
        *store = next;
        Ok(())
    }

    /// How many more items the library takes.
    pub fn room(&self) -> usize {
        MEDIA_ITEMS_MAX.saturating_sub(self.lock().named())
    }

    /// Whether the library holds the item.
    pub fn holds(&self, id: &MediaId) -> bool {
        self.lock().items.contains_key(id)
    }

    /// What an item the library no longer holds was, when it knows.
    pub fn was(&self, id: &MediaId) -> Option<MediaKind> {
        let store = self.lock();
        let away = store.away.get(id).map(|item| item.kind);
        away.or_else(|| store.was.get(id).copied())
    }

    fn keep(&self, staging: &Staging, mut item: Item) -> Result<MediaSummary, ImportError> {
        // Asked again now the file has been checked, which takes a while, and before the lock,
        // which the screens may need to answer.
        let busy = self.in_use(&item.id);
        let mut store = self.lock();
        let held = store.items.get(&item.id).cloned();
        let replaces = held.is_some();
        if let Some(held) = held {
            if busy || held.revised.own || item.revised.files <= held.revised.files {
                return Err(ImportError::Exists(item.id.to_string()));
            }
            let settings = held.revised().settings;
            if item.kind != held.kind || item.revised.settings > settings.max(Some(UNDATED)) {
                item.shelf_folder = held.shelf_folder;
            } else {
                item.revised.settings = settings;
                item = Item {
                    pages: item.pages,
                    width: item.width,
                    height: item.height,
                    duration_ms: item.duration_ms,
                    notes: item.notes,
                    titles: item.titles,
                    revised: item.revised,
                    ..held
                };
            }
            item.drop_bad_trim();
        } else if store.named() >= MEDIA_ITEMS_MAX {
            return Err(ImportError::Full);
        }
        let folder = self.folder(&item.id);
        let flags = if replaces {
            RenameFlags::EXCHANGE
        } else {
            // A folder the media file doesn't name is one a failed delete left behind.
            if !store.away.contains_key(&item.id) {
                remove_dir(&folder);
            }
            RenameFlags::NOREPLACE
        };
        let place = || {
            renameat_with(CWD, &staging.dir, CWD, &folder, flags)
                .with_context(|| format!("moving an import into {}", folder.display()))
        };
        place().map_err(ImportError::Save)?;
        let mut next = store.clone();
        if let Some(last) = next.deleted.remove(&item.id)
            && item.revised.own
        {
            item.revised.files = Some(revision_after(last.files));
            item.revised.settings = Some(revision_after(last.settings));
        }
        let kept = summary(&item);
        let item_volume = item.volume;
        next.away.remove(&item.id);
        next.was.remove(&item.id);
        next.items.insert(item.id.clone(), item);
        if let Err(error) = self.save(&mut next) {
            if !replaces {
                remove_dir(&folder);
            } else if let Err(back) = place() {
                tracing::error!(error = format!("{back:#}"), media = %kept.id, "a new file that couldn't be saved couldn't be undone");
            }
            return Err(ImportError::Save(error));
        }
        self.levels.set(&kept.id, item_volume);
        *store = next;
        Ok(kept)
    }

    /// Puts `with`'s file in `id`'s place and `id`'s in `with`'s, each keeping its own name, folder,
    /// volume, loop and turn. The two folders trade places in one rename, so neither file is ever
    /// missing, and a library that can't be saved trades them back.
    pub fn swap(&self, id: &MediaId, with: &MediaId) -> Result<MediaSummary, SwapError> {
        if id == with {
            return Err(SwapError::Same);
        }
        let mut store = self.lock();
        let mut next = store.clone();
        let (Some(mut here), Some(mut there)) = (next.items.remove(id), next.items.remove(with))
        else {
            let missing = if store.items.contains_key(id) {
                with
            } else {
                id
            };
            return Err(SwapError::Unknown(missing.to_string()));
        };
        if here.kind != there.kind {
            return Err(SwapError::Kind(
                id.to_string(),
                kind_name(here.kind),
                with.to_string(),
                kind_name(there.kind),
            ));
        }
        std::mem::swap(&mut here.pages, &mut there.pages);
        std::mem::swap(&mut here.width, &mut there.width);
        std::mem::swap(&mut here.height, &mut there.height);
        std::mem::swap(&mut here.duration_ms, &mut there.duration_ms);
        std::mem::swap(&mut here.notes, &mut there.notes);
        std::mem::swap(&mut here.titles, &mut there.titles);
        std::mem::swap(&mut here.start_ms, &mut there.start_ms);
        std::mem::swap(&mut here.end_ms, &mut there.end_ms);
        std::mem::swap(&mut here.rotation, &mut there.rotation);
        std::mem::swap(&mut here.flip, &mut there.flip);
        for item in [&mut here, &mut there] {
            // One not yet compared can only be new to the library, not a later file of its own.
            if !item.revised.own {
                item.revised.files = Some(revision_after(item.revised.files));
            }
            item.set();
        }
        let kept = summary(&here);
        next.items.insert(id.clone(), here);
        next.items.insert(with.clone(), there);
        let trade = || {
            renameat_with(
                CWD,
                self.folder(id),
                CWD,
                self.folder(with),
                RenameFlags::EXCHANGE,
            )
            .with_context(|| format!("swapping the folders of {id} and {with}"))
        };
        trade().map_err(SwapError::Save)?;
        if let Err(error) = self.save(&mut next) {
            if let Err(back) = trade() {
                tracing::error!(error = format!("{back:#}"), %id, %with, "a swap that couldn't be saved couldn't be undone");
            }
            return Err(SwapError::Save(error));
        }
        *store = next;
        Ok(kept)
    }

    /// Deletes an item; `named` says something still names it, so what it was is remembered.
    pub fn delete(&self, id: &MediaId, named: bool) -> Result<MediaSummary, DeleteError> {
        let mut store = self.lock();
        let mut next = store.clone();
        let Some(deleted) = next.items.remove(id) else {
            return Err(DeleteError::Unknown(id.to_string()));
        };
        if !deleted.revised.own || deleted.revised.files.is_some() {
            next.deleted.insert(id.clone(), deleted.revised);
        }
        if named {
            next.was.insert(id.clone(), deleted.kind);
        }
        let saved = match self.save(&mut next) {
            Err(error) if disk_full(&error) => {
                empty_dir(&self.folder(id));
                self.save(&mut next)
            }
            saved => saved,
        };
        saved.map_err(DeleteError::Save)?;
        *store = next;
        remove_dir(&self.folder(id));
        Ok(summary(&deleted))
    }

    pub fn tools(&self) -> Result<Tools, ImportError> {
        self.tools
            .get_or_init(|| {
                let found = Tools::find();
                match &found {
                    Ok(_) => tracing::info!("media import is on, with an LGPL FFmpeg"),
                    Err(why) => tracing::warn!(why, "media import is off"),
                }
                found
            })
            .clone()
            .map_err(ImportError::NoTools)
    }

    fn folder(&self, id: &MediaId) -> PathBuf {
        self.dir.join(id.to_string())
    }

    fn save(&self, store: &mut Store) -> Result<()> {
        let bytes = serde_json::to_vec_pretty(&IndexFile {
            media: store
                .items
                .values()
                .chain(store.away.values())
                .cloned()
                .collect(),
            deleted: store.deleted.clone(),
            was: store.was.clone(),
        })?;
        store.on_disk = Some(replace_own_file(
            &self.index,
            store.on_disk.as_deref(),
            &bytes,
        )?);
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, Store> {
        self.store.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// Why an item from another Mac can't have the settings it came with.
fn misfit(item: &BundledMedia) -> Option<&'static str> {
    let video = item.kind == MediaKind::Video;
    let shown = video || item.kind == MediaKind::Image;
    let turned = !item.scaling.is_fit() || !item.rotation.is_none() || item.flip;
    if !item.volume.is_full() && !video && item.kind != MediaKind::Audio {
        Some("a picture or presentation makes no sound, so it has no volume")
    } else if turned && !shown {
        Some("only a picture or video fills, turns or mirrors")
    } else if (item.start_ms.is_some() || item.end_ms.is_some()) && !video {
        Some("only a video has a start or an end")
    } else {
        None
    }
}

/// Whether a video this long can play from `start` to `end`.
fn span_fits(length: Option<u64>, start: Option<u64>, end: Option<u64>) -> bool {
    let length = length.unwrap_or(u64::MAX);
    let (from, to) = (start.unwrap_or(0), end.unwrap_or(length));
    start.is_none() && end.is_none()
        || to <= length && to >= from.saturating_add(MEDIA_PLAYS_MIN_MS)
}

/// A kind of item as a sentence names it: "a picture", "a video".
fn kind_name(kind: MediaKind) -> &'static str {
    match kind {
        MediaKind::Image => "a picture",
        MediaKind::Video => "a video",
        MediaKind::Presentation => "a presentation",
        MediaKind::Audio => "a sound",
    }
}

fn load(bytes: &[u8]) -> Result<(BTreeMap<MediaId, Item>, IndexFile)> {
    let mut file: IndexFile = parse_own_file(bytes)?;
    if file.media.len() > MEDIA_ITEMS_MAX {
        bail!(
            "it holds {} items; an engine keeps at most {MEDIA_ITEMS_MAX}",
            file.media.len()
        );
    }
    let mut items = BTreeMap::new();
    for item in std::mem::take(&mut file.media) {
        let id = item.id.clone();
        let pages_fit = match item.kind {
            MediaKind::Audio => item.pages == 0,
            MediaKind::Presentation => (1..=MEDIA_PAGES_MAX).contains(&item.pages),
            MediaKind::Video | MediaKind::Image => item.pages == 1,
        };
        if !pages_fit {
            bail!("{id} has the wrong number of pages");
        }
        if item.kind == MediaKind::Audio && (item.width, item.height) != (0, 0) {
            bail!("{id} is sound, with no pages");
        }
        if item.kind != MediaKind::Audio
            && (!(1..=PAGE_MAX_WIDTH).contains(&item.width)
                || !(1..=PAGE_MAX_HEIGHT).contains(&item.height))
        {
            bail!("{id}'s pages aren't 1 to {PAGE_MAX_WIDTH} by 1 to {PAGE_MAX_HEIGHT} pixels");
        }
        if items.insert(id.clone(), item).is_some() {
            bail!("the id {id} appears twice");
        }
    }
    Ok((items, file))
}

/// The probe kept beside `source`, or a new one, kept for next time, when that is missing, damaged
/// or of another file.
fn probed(tools: &Tools, source: &Path) -> Result<Probe> {
    let stamp = Stamp::of(source)?;
    let kept = source.with_file_name(PROBE_FILE);
    if let Ok(Some(bytes)) = read_own_file(&kept, PROBE_MAX_BYTES)
        && let Ok(probed) = serde_json::from_slice::<Probed>(&bytes)
        && probed.stamp == stamp
        && probed.probe.width > 0
        && probed.probe.height > 0
    {
        return Ok(probed.probe);
    }
    let probe = tools.probe(source)?;
    // One drawn by a probe that no longer holds may be of another file, or drawn another way.
    let _ = fs::remove_file(source.with_file_name(FIRST_FRAME_FILE));
    keep_probe(source, &probe);
    Ok(probe)
}

/// Keeps `probe` beside `source`; a probe that can't be kept is only made again next time.
fn keep_probe(source: &Path, probe: &Probe) {
    let kept = Stamp::of(source).and_then(|stamp| {
        let bytes = serde_json::to_vec(&Probed {
            stamp,
            probe: probe.clone(),
        })?;
        crate::home::write_private(&source.with_file_name(PROBE_FILE), &bytes)
    });
    if let Err(error) = kept {
        tracing::warn!(
            error = format!("{error:#}"),
            "couldn't keep a video's probe"
        );
    }
}

fn summary(item: &Item) -> MediaSummary {
    let shown = matches!(item.kind, MediaKind::Video | MediaKind::Image);
    MediaSummary {
        id: item.id.clone(),
        name: item.name.clone(),
        kind: item.kind,
        duration_ms: item.duration_ms,
        volume: matches!(item.kind, MediaKind::Video | MediaKind::Audio).then_some(item.volume),
        folder: item.shelf_folder.clone(),
        scaling: shown.then_some(item.scaling),
        rotation: shown.then_some(item.rotation),
        flip: shown.then_some(item.flip),
        start_ms: item.start_ms,
        end_ms: item.end_ms,
        loops: (item.kind == MediaKind::Video)
            .then(|| item.looping.as_ref().is_some_and(|set| set.on)),
        soft_loop: (item.kind == MediaKind::Video)
            .then(|| item.looping.as_ref().is_some_and(|set| set.soft)),
        lossy_slides: Vec::new(),
    }
}

/// The size a video or picture is drawn at to be stored.
fn page_size(probe: &Probe) -> (u32, u32) {
    fit(probe.width, probe.height, PAGE_MAX_WIDTH, PAGE_MAX_HEIGHT)
}

/// The picture `at` a point in `source`, as playing it shows it.
fn draw(tools: &Tools, source: &Path, probe: &Probe, at: Duration) -> Result<Picture> {
    let (width, height) = page_size(probe);
    Ok(Picture {
        width,
        height,
        rgba: tools.still(source, at, (width, height), probe.conversion)?,
    })
}

fn write_page(path: &Path, picture: &Picture) -> Result<()> {
    let png = crate::render::encode_png(&picture.rgba, picture.width, picture.height)?;
    crate::home::write_private(path, &png)
}

fn read_page(path: &Path, (width, height): (u32, u32)) -> Result<Picture> {
    let bytes = read_own_file(path, PAGE_FILE_MAX_BYTES)?
        .with_context(|| format!("{} is missing", path.display()))?;
    decode_page(&bytes, width, height)
        .with_context(|| format!("{} isn't a page the engine wrote", path.display()))
}

fn decode_page(bytes: &[u8], width: u32, height: u32) -> Result<Picture> {
    let size = usize::try_from(u64::from(width) * u64::from(height) * 4)?;
    let limits = png::Limits {
        bytes: size + 1024 * 1024,
    };
    let mut decoder = png::Decoder::new_with_limits(std::io::Cursor::new(bytes), limits);
    decoder.set_transformations(png::Transformations::IDENTITY);
    let mut reader = decoder.read_info()?;
    let info = reader.info();
    if (info.width, info.height) != (width, height)
        || info.color_type != png::ColorType::Rgba
        || info.bit_depth != png::BitDepth::Eight
        || info.interlaced
        || info.animation_control.is_some()
    {
        bail!("it isn't a {width} by {height} RGBA picture");
    }
    let mut rgba = vec![0; size];
    reader.next_frame(&mut rgba)?;
    Ok(Picture {
        width,
        height,
        rgba,
    })
}

fn shrink(page: &Picture, width: u32, height: u32) -> Picture {
    let (from_width, from_height) = (page.width as usize, page.height as usize);
    let (to_width, to_height) = (width as usize, height as usize);
    let span = |at: usize, to: usize, from: usize| {
        let start = at * from / to;
        (start, ((at + 1) * from / to).max(start + 1))
    };
    let stride = from_width * 4;
    let mut rgba = Vec::with_capacity(to_width * to_height * 4);
    for y in 0..to_height {
        let (top, bottom) = span(y, to_height, from_height);
        for x in 0..to_width {
            let (left, right) = span(x, to_width, from_width);
            let mut sum = [0u64; 4];
            let mut count = 0u64;
            for row in top..bottom {
                let line = page
                    .rgba
                    .get(row * stride + left * 4..row * stride + right * 4)
                    .unwrap_or_default();
                for pixel in line.as_chunks::<4>().0 {
                    for (total, &value) in sum.iter_mut().zip(pixel) {
                        *total += u64::from(value);
                    }
                    count += 1;
                }
            }
            rgba.extend(sum.map(|total| u8::try_from(total / count.max(1)).unwrap_or(u8::MAX)));
        }
    }
    Picture {
        width,
        height,
        rgba,
    }
}

/// The names of an item's files in its folder, in the order a bundle or the shared folder lists them.
pub fn file_names(kind: MediaKind, pages: u32) -> Vec<String> {
    let source = matches!(kind, MediaKind::Video | MediaKind::Audio).then(|| SOURCE.to_owned());
    (0..pages).map(page_file).chain(source).collect()
}

fn page_file(page: u32) -> String {
    format!("page-{page}.png")
}

/// The largest size within `most_width` x `most_height` with the picture's shape, never larger
/// than the picture.
pub(crate) fn fit(width: u32, height: u32, most_width: u32, most_height: u32) -> (u32, u32) {
    let (w, h) = (u64::from(width), u64::from(height));
    let (most_w, most_h) = (u64::from(most_width), u64::from(most_height));
    if w <= most_w && h <= most_h {
        return (width, height);
    }
    let (w, h) = if w * most_h >= h * most_w {
        (most_w, (h * most_w / w).max(1))
    } else {
        ((w * most_h / h).max(1), most_h)
    };
    (
        u32::try_from(w).unwrap_or(most_width),
        u32::try_from(h).unwrap_or(most_height),
    )
}

/// `fit` for a picture turned by `rotation`: the size it fills once turned.
fn fit_turned(
    rotation: Rotation,
    width: u32,
    height: u32,
    most_width: u32,
    most_height: u32,
) -> (u32, u32) {
    let (width, height) = unturned(rotation, (width, height));
    fit(width, height, most_width, most_height)
}

/// The size a picture of `size` had before `rotation` turned it, or has once turned.
fn unturned(rotation: Rotation, (width, height): (u32, u32)) -> (u32, u32) {
    if rotation.sideways() {
        (height, width)
    } else {
        (width, height)
    }
}

/// `picture` mirrored left to right when `flip`, then turned clockwise by `rotation`.
pub(crate) fn oriented(picture: Picture, rotation: Rotation, flip: bool) -> Picture {
    if rotation.is_none() && !flip {
        return picture;
    }
    let (w, h) = (picture.width as usize, picture.height as usize);
    let (width, height) = unturned(rotation, (picture.width, picture.height));
    let (pixels, _) = picture.rgba.as_chunks::<4>();
    let mut rgba = Vec::with_capacity(picture.rgba.len());
    for y in 0..height as usize {
        for x in 0..width as usize {
            let (from_x, from_y) = match rotation {
                Rotation::None => (x, y),
                Rotation::Right => (y, h - 1 - x),
                Rotation::Half => (w - 1 - x, h - 1 - y),
                Rotation::Left => (w - 1 - y, x),
            };
            let from_x = if flip { w - 1 - from_x } else { from_x };
            if let Some(pixel) = pixels.get(from_y * w + from_x) {
                rgba.extend_from_slice(pixel);
            }
        }
    }
    Picture {
        width,
        height,
        rgba,
    }
}

fn create_private_dir(dir: &Path) -> Result<()> {
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    match builder.create(dir) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == ErrorKind::AlreadyExists && dir.is_dir() => Ok(()),
        Err(error) => Err(error).with_context(|| format!("creating {}", dir.display())),
    }
}

/// Whether `error` came from a disk with no room left.
pub(crate) fn disk_full(error: &anyhow::Error) -> bool {
    error.chain().any(|cause| {
        cause
            .downcast_ref::<std::io::Error>()
            .is_some_and(|io| io.kind() == ErrorKind::StorageFull)
            || cause.downcast_ref::<rustix::io::Errno>() == Some(&rustix::io::Errno::NOSPC)
    })
}

/// Removes what a folder holds but keeps the folder, so a disk too full to save the media file
/// gets room back while the item it still lists keeps a folder, as loading requires.
fn empty_dir(dir: &Path) {
    let Ok(entries) = fs::read_dir(dir) else {
        return;
    };
    for entry in entries.flatten() {
        let path = entry.path();
        let removed = if entry.file_type().is_ok_and(|kind| kind.is_dir()) {
            fs::remove_dir_all(&path)
        } else {
            fs::remove_file(&path)
        };
        if let Err(error) = removed {
            tracing::warn!(file = %path.display(), %error, "couldn't free a media file");
        }
    }
}

fn remove_dir(dir: &Path) {
    match fs::remove_dir_all(dir) {
        Err(error) if error.kind() != ErrorKind::NotFound => {
            tracing::warn!(dir = %dir.display(), %error, "couldn't remove a media folder");
        }
        _ => {}
    }
}

/// What a presentation's pages are drawn from.
#[derive(Debug, Clone, Copy)]
enum Deck {
    Slides,
    Pictures,
    Pdf,
}

/// A page's notes as slide words: control and invisible characters dropped, cut to what a slide
/// holds; none when nothing shows.
fn kept_notes(words: &str) -> Option<NoteText> {
    let words: String = words
        .chars()
        .map(|c| if c.is_control() && c != '\n' { ' ' } else { c })
        .filter(|c| SlideText::try_from(c.to_string()).is_ok())
        .take(SLIDE_TEXT_MAX_CHARS)
        .collect();
    NoteText::try_from(words.trim().to_owned()).ok()
}

/// What a Keynote file gets: its format is Apple's own and undocumented, and Keynote's export to
/// `PowerPoint` keeps the presenter notes a PDF loses.
pub const KEYNOTE_REFUSAL: &str = "LivePresenter can't open Keynote files directly. In Keynote, \
choose File > Export To > PowerPoint and import that file. Your presenter notes come along. (PDF \
works too, without notes.)";

/// Whether the zip is a Keynote file, whose slides live in Apple's own archive files.
fn is_keynote(zip: &crate::zip::Zip) -> bool {
    zip.contains("Index/Document.iwa") || zip.contains("Index.zip")
}
