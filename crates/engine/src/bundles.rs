//! Playlist bundles written as a zip whose parts are stored, not deflated: the media in them is
//! already compressed, and a stored part streams from its file with nothing held in memory.

use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::io::{Read, Write};
use std::os::unix::fs::{FileExt, OpenOptionsExt};
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, ensure};
use livepresenter_api::bundles::{
    BUNDLE_FORMAT, BUNDLE_MANIFEST, BUNDLE_MAX_BYTES, BundleImported, BundleItems, BundleManifest,
    media_part,
};
use livepresenter_api::library::{
    Cue, MEDIA_PAGES_MAX, MediaId, MediaKind, Playlist, PlaylistId, SongId,
};
use livepresenter_api::theme::ThemeId;

use crate::home::{file_format, from_newer};
use crate::layouts::Layouts;
use crate::media::{Media, PAGE_FILE_MAX_BYTES, Revised};
use crate::songs::Songs;
use crate::themes::Themes;
use crate::uses::Uses;

const CHUNK_BYTES: usize = 1 << 20;
const LOCAL_HEADER_BYTES: u64 = 30;
const CENTRAL_HEADER_BYTES: u64 = 46;
const END_BYTES: u64 = 22;
const ENTRIES_MAX: usize = u16::MAX as usize;
/// 1980-01-01, the earliest date a zip records; a bundle's parts carry no times of their own.
const DOS_DATE: u16 = 0x21;

#[derive(Debug, thiserror::Error)]
pub enum GatherError {
    #[error("no playlist is called {0}; see livepresenter playlist list")]
    NotFound(PlaylistId),
    #[error("the playlist uses {0}, which the library doesn't hold; relink or remove it first")]
    Incomplete(String),
    #[error("the playlist's media comes to {0} bytes, more than a bundle holds")]
    TooLarge(u64),
    #[error(transparent)]
    Failed(anyhow::Error),
}

/// A bundle's parts, gathered and sized before a byte of it is sent.
#[derive(Debug)]
pub struct Parts {
    manifest: Vec<u8>,
    files: Vec<(String, PathBuf, u64)>,
    pub uses: Uses,
}

/// Gathers the playlist, the songs and layouts it names, the imported themes they're set in and
/// the media they all show or play, refusing a playlist that names something the library lacks.
///
/// # Errors
/// The playlist isn't there or is incomplete, its media is too large, or a file can't be read.
pub fn gather(
    songs: &Songs,
    themes: &Themes,
    layouts: &Layouts,
    media: &Media,
    id: &PlaylistId,
) -> Result<Parts, GatherError> {
    let playlist = songs
        .playlist(id)
        .ok_or_else(|| GatherError::NotFound(id.clone()))?;
    let mut uses = Uses::default();
    for cue in &playlist.items {
        uses.cue(cue);
    }
    let mut kept_songs = Vec::new();
    for song in std::mem::take(&mut uses.songs) {
        let found = songs
            .find(&song)
            .ok_or_else(|| GatherError::Incomplete(format!("the song {song}")))?;
        uses.song(&found);
        kept_songs.push(found);
    }
    let mut kept_layouts = Vec::new();
    for layout in std::mem::take(&mut uses.layouts) {
        let found = layouts
            .find(&layout)
            .ok_or_else(|| GatherError::Incomplete(format!("the layout {layout}")))?;
        uses.items(&found.items);
        kept_layouts.push(found);
    }
    let themes: Vec<_> = themes
        .imported()
        .into_iter()
        .filter(|theme| uses.themes.contains(&theme.id))
        .collect();
    for theme in &themes {
        uses.theme(theme);
    }
    let mut bundled = Vec::new();
    let mut files = Vec::new();
    for media_id in &uses.media {
        let (item, _, item_files) = media
            .bundled(media_id)
            .ok_or_else(|| GatherError::Incomplete(format!("the media item {media_id}")))?;
        for (name, path) in item_files {
            let size = std::fs::metadata(&path)
                .with_context(|| format!("reading {}", path.display()))
                .map_err(GatherError::Failed)?
                .len();
            files.push((media_part(media_id, &name), path, size));
        }
        bundled.push(item);
    }
    let manifest = serde_json::to_vec_pretty(&BundleManifest {
        format: BUNDLE_FORMAT,
        playlist,
        songs: kept_songs,
        themes,
        layouts: kept_layouts,
        media: bundled,
    })
    .map_err(|error| GatherError::Failed(error.into()))?;
    let parts = Parts {
        manifest,
        files,
        uses,
    };
    let size = parts.size();
    if size > BUNDLE_MAX_BYTES || parts.files.len() >= ENTRIES_MAX {
        return Err(GatherError::TooLarge(size));
    }
    Ok(parts)
}

impl Parts {
    /// The whole zip's size in bytes.
    pub fn size(&self) -> u64 {
        let names = std::iter::once((BUNDLE_MANIFEST, self.manifest.len() as u64)).chain(
            self.files
                .iter()
                .map(|(name, _, size)| (name.as_str(), *size)),
        );
        names.fold(END_BYTES, |total, (name, size)| {
            total + LOCAL_HEADER_BYTES + CENTRAL_HEADER_BYTES + 2 * name.len() as u64 + size
        })
    }

    /// Writes the zip through `send` a chunk at a time, refusing a media file that changed since
    /// it was gathered.
    ///
    /// # Errors
    /// A file couldn't be read or changed, or `send` failed.
    pub fn write(&self, mut emit: impl FnMut(Vec<u8>) -> Result<()>) -> Result<()> {
        let mut central = Vec::new();
        let mut offset: u64 = 0;
        let mut entries: u16 = 0;
        let mut add = |name: &str, size: u64, crc: u32, central: &mut Vec<u8>, offset: u64| {
            entries += 1;
            central.extend(header(0x0201_4b50, name, size, crc, Some(offset)));
        };
        let crc = crc32fast::hash(&self.manifest);
        let size = self.manifest.len() as u64;
        let mut head = header(0x0403_4b50, BUNDLE_MANIFEST, size, crc, None);
        head.extend_from_slice(&self.manifest);
        add(BUNDLE_MANIFEST, size, crc, &mut central, offset);
        offset += head.len() as u64;
        emit(head)?;
        for (name, path, size) in &self.files {
            let crc = file_crc(path, *size)?;
            emit(header(0x0403_4b50, name, *size, crc, None))?;
            add(name, *size, crc, &mut central, offset);
            offset += LOCAL_HEADER_BYTES + name.len() as u64;
            let sent = each_chunk(path, *size, &mut emit)?;
            ensure!(
                sent == crc,
                "{} changed while it was bundled",
                path.display()
            );
            offset += size;
        }
        let central_size = central.len() as u64;
        let mut end = central;
        end.extend(0x0605_4b50_u32.to_le_bytes());
        end.extend([0; 4]);
        end.extend(entries.to_le_bytes());
        end.extend(entries.to_le_bytes());
        end.extend(u32::try_from(central_size)?.to_le_bytes());
        end.extend(u32::try_from(offset)?.to_le_bytes());
        end.extend([0; 2]);
        emit(end)
    }
}

/// A stored part's local header, or its central directory header when it has an `offset`.
fn header(signature: u32, name: &str, size: u64, crc: u32, offset: Option<u64>) -> Vec<u8> {
    let size = u32::try_from(size).unwrap_or(u32::MAX);
    let name_len = u16::try_from(name.len()).unwrap_or(u16::MAX);
    let mut out = Vec::new();
    out.extend(signature.to_le_bytes());
    if offset.is_some() {
        out.extend(0x0314_u16.to_le_bytes());
    }
    out.extend(20_u16.to_le_bytes());
    out.extend([0; 2]);
    out.extend([0; 2]);
    out.extend([0; 2]);
    out.extend(DOS_DATE.to_le_bytes());
    out.extend(crc.to_le_bytes());
    out.extend(size.to_le_bytes());
    out.extend(size.to_le_bytes());
    out.extend(name_len.to_le_bytes());
    out.extend([0; 2]);
    if let Some(offset) = offset {
        out.extend([0; 2]);
        out.extend([0; 2]);
        out.extend([0; 2]);
        out.extend((0o100_600_u32 << 16).to_le_bytes());
        out.extend(u32::try_from(offset).unwrap_or(u32::MAX).to_le_bytes());
    }
    out.extend_from_slice(name.as_bytes());
    out
}

fn file_crc(path: &Path, size: u64) -> Result<u32> {
    each_chunk(path, size, |_| Ok(()))
}

/// Hands the file to `emit` a chunk at a time, answering with its crc, and refuses a file that
/// isn't `size` bytes long.
fn each_chunk(path: &Path, size: u64, mut emit: impl FnMut(Vec<u8>) -> Result<()>) -> Result<u32> {
    let mut file = File::open(path).with_context(|| format!("reading {}", path.display()))?;
    let mut hasher = crc32fast::Hasher::new();
    let mut read_all: u64 = 0;
    loop {
        let mut chunk = vec![0; CHUNK_BYTES];
        let read = file.read(&mut chunk)?;
        if read == 0 {
            break;
        }
        chunk.truncate(read);
        read_all += read as u64;
        ensure!(
            read_all <= size,
            "{} grew while it was bundled",
            path.display()
        );
        hasher.update(&chunk);
        emit(chunk)?;
    }
    ensure!(
        read_all == size,
        "{} changed while it was bundled",
        path.display()
    );
    Ok(hasher.finalize())
}

/// The most a manifest may take, far beyond what a playlist's songs come to.
const MANIFEST_MAX_BYTES: u64 = 64 * 1024 * 1024;
const CENTRAL_MAX_BYTES: u64 = 64 * 1024 * 1024;
const COMMENT_MAX_BYTES: u64 = 0xffff;

#[derive(Debug, thiserror::Error)]
pub enum ImportError {
    #[error("that isn't a bundle this LivePresenter can import: {0}")]
    Invalid(String),
    #[error("a playlist called {0} is already in the library; delete or rename it first")]
    PlaylistExists(PlaylistId),
    #[error(transparent)]
    Media(crate::media::ImportError),
    #[error("the token may not run a macro it names")]
    Refused(Box<axum::response::Response>),
    #[error(transparent)]
    Failed(anyhow::Error),
}

fn invalid(why: impl std::fmt::Display) -> ImportError {
    ImportError::Invalid(why.to_string())
}

/// A stored part: where its bytes start in the file, how many, and their CRC.
#[derive(Debug, Clone, Copy)]
struct Part {
    at: u64,
    size: u64,
    crc: u32,
}

type PartMap = BTreeMap<String, Part>;

fn le16(bytes: &[u8], at: usize) -> Result<u16, ImportError> {
    bytes
        .get(at..at + 2)
        .and_then(|b| b.try_into().ok())
        .map(u16::from_le_bytes)
        .ok_or_else(|| invalid("a zip header is cut short"))
}

fn le32(bytes: &[u8], at: usize) -> Result<u32, ImportError> {
    bytes
        .get(at..at + 4)
        .and_then(|b| b.try_into().ok())
        .map(u32::from_le_bytes)
        .ok_or_else(|| invalid("a zip header is cut short"))
}

fn read_at(file: &File, at: u64, len: u64) -> Result<Vec<u8>, ImportError> {
    let mut bytes = vec![0; usize::try_from(len).map_err(|_| invalid("a part is too large"))?];
    file.read_exact_at(&mut bytes, at)
        .map_err(|_| invalid("the file is cut short"))?;
    Ok(bytes)
}

/// Finds the end record, answering where the central directory starts, its size and its entries.
fn end_record(file: &File) -> Result<(u64, u64, u16), ImportError> {
    let len = file
        .metadata()
        .map_err(|error| ImportError::Failed(error.into()))?
        .len();
    if len > BUNDLE_MAX_BYTES {
        return Err(invalid("it's larger than a bundle can be"));
    }
    let tail_len = len.min(END_BYTES + COMMENT_MAX_BYTES);
    let tail_at = len - tail_len;
    let tail = read_at(file, tail_at, tail_len)?;
    let end = (0..tail.len().saturating_sub(21))
        .rev()
        .find(|&at| {
            le32(&tail, at).is_ok_and(|sig| sig == 0x0605_4b50)
                && le16(&tail, at + 20)
                    .is_ok_and(|comment| at + 22 + usize::from(comment) == tail.len())
        })
        .ok_or_else(|| invalid("it isn't a zip"))?;
    let entries = le16(&tail, end + 10)?;
    let central_size = u64::from(le32(&tail, end + 12)?);
    let central_at = u64::from(le32(&tail, end + 16)?);
    if le16(&tail, end + 4)? != 0 || le16(&tail, end + 8)? != entries {
        return Err(invalid("it's a zip split across files"));
    }
    if central_size > CENTRAL_MAX_BYTES || central_at + central_size > tail_at + end as u64 {
        return Err(invalid("its directory is out of place"));
    }
    Ok((central_at, central_size, entries))
}

/// Lists a zip's parts, refusing anything but a plain zip of stored parts that don't overlap.
fn parts(file: &File) -> Result<PartMap, ImportError> {
    let (central_at, central_size, entries) = end_record(file)?;
    let central = read_at(file, central_at, central_size)?;
    let mut found = BTreeMap::new();
    let mut at = 0_usize;
    for _ in 0..entries {
        if le32(&central, at)? != 0x0201_4b50 {
            return Err(invalid("its directory is broken"));
        }
        let flags = le16(&central, at + 8)?;
        let method = le16(&central, at + 10)?;
        let crc = le32(&central, at + 16)?;
        let packed = le32(&central, at + 20)?;
        let size = le32(&central, at + 24)?;
        let name_len = usize::from(le16(&central, at + 28)?);
        let skip = usize::from(le16(&central, at + 30)?) + usize::from(le16(&central, at + 32)?);
        let local_at = u64::from(le32(&central, at + 42)?);
        let name = central
            .get(at + 46..at + 46 + name_len)
            .and_then(|name| std::str::from_utf8(name).ok())
            .ok_or_else(|| invalid("a part's name isn't readable"))?
            .to_owned();
        if !crate::zip::safe_name(&name) {
            return Err(invalid("a part's name points outside the bundle"));
        }
        at += 46 + name_len + skip;
        if flags & !0x0800 != 0 || method != 0 || packed != size {
            return Err(invalid(format!("{name} is compressed or encrypted")));
        }
        let local = read_at(file, local_at, LOCAL_HEADER_BYTES)?;
        let local_name_len = u64::from(le16(&local, 26)?);
        let data_at = local_at + LOCAL_HEADER_BYTES + local_name_len + u64::from(le16(&local, 28)?);
        if le32(&local, 0)? != 0x0403_4b50
            || read_at(file, local_at + LOCAL_HEADER_BYTES, local_name_len)? != name.as_bytes()
            || data_at + u64::from(size) > central_at
        {
            return Err(invalid(format!(
                "{name}'s header doesn't match the directory"
            )));
        }
        let part = Part {
            at: data_at,
            size: u64::from(size),
            crc,
        };
        if found.insert(name.clone(), part).is_some() {
            return Err(invalid(format!("{name} is in it twice")));
        }
    }
    let mut spans: Vec<_> = found.values().map(|part| (part.at, part.size)).collect();
    spans.sort_unstable();
    if spans
        .windows(2)
        .any(|pair| matches!(pair, [(at, size), (next, _)] if at + size > *next))
    {
        return Err(invalid("its parts overlap"));
    }
    Ok(found)
}

/// Hands a part to `emit` a chunk at a time, refusing it when its CRC doesn't match.
fn each_part_chunk(
    file: &File,
    name: &str,
    part: Part,
    mut emit: impl FnMut(&[u8]) -> Result<()>,
) -> Result<()> {
    let mut hasher = crc32fast::Hasher::new();
    let mut done = 0;
    let mut buffer = vec![0; CHUNK_BYTES];
    while done < part.size {
        let len = usize::try_from((part.size - done).min(CHUNK_BYTES as u64))?;
        let chunk = buffer.get_mut(..len).context("a chunk out of range")?;
        file.read_exact_at(chunk, part.at + done)?;
        hasher.update(chunk);
        emit(chunk)?;
        done += len as u64;
    }
    ensure!(
        hasher.finalize() == part.crc,
        "{name} is damaged: its CRC doesn't match"
    );
    Ok(())
}

fn read_manifest(file: &File, parts: &PartMap) -> Result<BundleManifest, ImportError> {
    let part = *parts
        .get(BUNDLE_MANIFEST)
        .ok_or_else(|| invalid("it has no bundle.json"))?;
    if part.size > MANIFEST_MAX_BYTES {
        return Err(invalid("its bundle.json is too large"));
    }
    let mut bytes = Vec::new();
    each_part_chunk(file, BUNDLE_MANIFEST, part, |chunk| {
        bytes.extend_from_slice(chunk);
        Ok(())
    })
    .map_err(|error| invalid(format!("{error:#}")))?;
    let format = file_format(&bytes);
    if let Some(format) = format
        && format != BUNDLE_FORMAT
    {
        return Err(invalid(format!(
            "it's format {format}, and this LivePresenter reads format {BUNDLE_FORMAT}; update it"
        )));
    }
    serde_json::from_slice(&bytes).map_err(|error| {
        invalid(if format.is_some() && from_newer(&error) {
            "a newer LivePresenter made it, with something this one doesn't know; update this one"
                .to_owned()
        } else {
            format!("its bundle.json: {error}")
        })
    })
}

/// Imports the bundle at `path`: checks all of it first, then adds what the library lacks, and
/// takes back what it added when anything fails partway. What the library already holds is kept.
/// Answers with what the playlist and its new songs use too, for the caller to fill in `lacks`.
///
/// # Errors
/// The bundle doesn't check out, the playlist's id is taken, `may_add` refuses the playlist, what
/// it and its new songs use, or what the library lacks of the rest, or the library couldn't keep it.
pub fn import(
    path: &Path,
    songs: &Songs,
    themes: &Themes,
    layouts: &Layouts,
    media: &Media,
    may_add: impl Fn(
        &Playlist,
        &Uses,
        Uses,
        &[livepresenter_api::songs::Song],
    ) -> Result<(), Box<axum::response::Response>>,
) -> Result<(BundleImported, Uses), ImportError> {
    let file = File::open(path).map_err(|error| ImportError::Failed(error.into()))?;
    let parts = parts(&file)?;
    let manifest = read_manifest(&file, &parts)?;
    let library = (songs, themes, layouts, media);
    let plan = check(&manifest, &parts, library)?;
    let mut uses = Uses::default();
    manifest.playlist.items.iter().for_each(|cue| uses.cue(cue));
    let new_songs = plan.songs.iter().filter_map(|at| manifest.songs.get(*at));
    new_songs.for_each(|song| uses.song(song));
    may_add(
        &manifest.playlist,
        &uses,
        plan.lacked(&manifest),
        &manifest.songs,
    )
    .map_err(ImportError::Refused)?;
    let mut added = BundleItems::default();
    match add(&manifest, &plan, &file, &parts, library, &mut added) {
        Ok(playlist) => {
            let kept = BundleItems {
                songs: kept(&manifest.songs, |s| &s.id, &added.songs),
                themes: kept(&manifest.themes, |t| &t.id, &added.themes),
                media: kept(&manifest.media, |m| &m.id, &added.media),
                layouts: kept(&manifest.layouts, |l| &l.id, &added.layouts),
            };
            let lacks = Vec::new();
            let imported = BundleImported {
                playlist,
                added,
                kept,
                lacks,
            };
            Ok((imported, uses))
        }
        Err(error) => {
            for id in &added.songs {
                let _ = songs.delete(id);
            }
            for id in &added.themes {
                let _ = themes.delete(id);
            }
            for id in &added.layouts {
                let _ = layouts.delete(id);
            }
            for id in &added.media {
                let _ = media.delete(id, false);
            }
            Err(error)
        }
    }
}

type Library<'a> = (&'a Songs, &'a Themes, &'a Layouts, &'a Media);

/// Which of the bundle's items the library lacks, by their place in it.
struct Plan {
    songs: Vec<usize>,
    themes: Vec<usize>,
    layouts: Vec<usize>,
    media: Vec<usize>,
}

impl Plan {
    fn lacked(&self, manifest: &BundleManifest) -> Uses {
        let songs = self.songs.iter().filter_map(|at| manifest.songs.get(*at));
        let themes = self.themes.iter().filter_map(|at| manifest.themes.get(*at));
        let layouts = self.layouts.iter();
        let layouts = layouts.filter_map(|at| manifest.layouts.get(*at));
        let media = self.media.iter().filter_map(|at| manifest.media.get(*at));
        Uses {
            songs: songs.map(|song| song.id.clone()).collect(),
            themes: themes.map(|theme| theme.id.clone()).collect(),
            layouts: layouts.map(|layout| layout.id.clone()).collect(),
            media: media.map(|item| item.id.clone()).collect(),
            ..Uses::default()
        }
    }
}

/// The ids in `all` that weren't `added`, which the library already held.
fn kept<T, I: Clone + PartialEq>(all: &[T], id: impl Fn(&T) -> &I, added: &[I]) -> Vec<I> {
    all.iter()
        .map(id)
        .filter(|item| !added.contains(item))
        .cloned()
        .collect()
}

fn unique(ids: impl Iterator<Item = String>, what: &str) -> Result<BTreeSet<String>, ImportError> {
    let mut set = BTreeSet::new();
    for id in ids {
        if !set.insert(id) {
            return Err(invalid(format!("it lists a {what} twice")));
        }
    }
    Ok(set)
}

/// The parts a manifest's media come in, and bundle.json.
fn wanted_parts(manifest: &BundleManifest) -> BTreeSet<String> {
    let mut wanted = BTreeSet::from([BUNDLE_MANIFEST.to_owned()]);
    for item in &manifest.media {
        let pages = match item.kind {
            MediaKind::Presentation => item.pages.min(MEDIA_PAGES_MAX),
            MediaKind::Audio => 0,
            MediaKind::Image | MediaKind::Video => 1,
        };
        wanted.extend((0..pages).map(|page| media_part(&item.id, &format!("page-{page}.png"))));
        if matches!(item.kind, MediaKind::Video | MediaKind::Audio) {
            wanted.insert(media_part(&item.id, "source"));
        }
    }
    wanted
}

/// What a playlist item names that neither the bundle nor this library holds.
fn missing(
    cue: &Cue,
    has_song: &dyn Fn(&SongId) -> bool,
    has_theme: &dyn Fn(&ThemeId) -> bool,
    has_media: &dyn Fn(&MediaId) -> bool,
) -> Option<String> {
    match cue {
        Cue::Song {
            song,
            theme,
            background,
            ..
        } => (!has_song(song))
            .then(|| format!("the song {song}"))
            .or_else(|| {
                theme
                    .as_ref()
                    .filter(|id| !has_theme(id))
                    .map(|id| format!("the theme {}", id.as_str()))
            })
            .or_else(|| {
                background
                    .as_ref()
                    .filter(|id| !has_media(id))
                    .map(|id| format!("the media item {id}"))
            }),
        Cue::Scripture {
            theme, background, ..
        } => theme
            .as_ref()
            .filter(|id| !has_theme(id))
            .map(|id| format!("the theme {}", id.as_str()))
            .or_else(|| {
                background
                    .as_ref()
                    .filter(|id| !has_media(id))
                    .map(|id| format!("the media item {id}"))
            }),
        Cue::Media { media: id, .. }
        | Cue::Timer {
            background: Some(id),
            ..
        } => (!has_media(id)).then(|| format!("the media item {id}")),
        Cue::Input { .. }
        | Cue::Placeholder { .. }
        | Cue::Header { .. }
        | Cue::Layout { .. }
        | Cue::Timer {
            background: None, ..
        } => None,
    }
}

fn check(
    manifest: &BundleManifest,
    parts: &PartMap,
    (songs, themes, layouts, media): Library<'_>,
) -> Result<Plan, ImportError> {
    let playlist = &manifest.playlist;
    if songs.playlist(&playlist.id).is_some() {
        return Err(ImportError::PlaylistExists(playlist.id.clone()));
    }
    let song_ids = unique(manifest.songs.iter().map(|s| s.id.to_string()), "song")?;
    let theme_ids = unique(
        manifest.themes.iter().map(|t| t.id.as_str().to_owned()),
        "theme",
    )?;
    let media_ids = unique(
        manifest.media.iter().map(|m| m.id.to_string()),
        "media item",
    )?;
    unique(manifest.layouts.iter().map(|l| l.id.to_string()), "layout")?;
    let has_theme = |id: &ThemeId| theme_ids.contains(id.as_str()) || themes.find(id).is_some();
    let has_media = |id: &MediaId| media_ids.contains(&id.to_string()) || media.holds(id);
    let has_song = |id: &SongId| song_ids.contains(&id.to_string()) || songs.find(id).is_some();
    for cue in &playlist.items {
        let missing = missing(cue, &has_song, &has_theme, &has_media);
        if let Some(missing) = missing {
            return Err(invalid(format!(
                "the playlist names {missing}, which it doesn't carry"
            )));
        }
    }
    for song in &manifest.songs {
        let theme = song.theme.as_ref().filter(|id| !has_theme(id));
        let background = song.background.as_ref().filter(|id| !has_media(id));
        if let Some(missing) = theme
            .map(|id| format!("the theme {}", id.as_str()))
            .or(background.map(|id| format!("the media item {id}")))
        {
            return Err(invalid(format!(
                "the song {} needs {missing}, which it doesn't carry",
                song.id
            )));
        }
    }
    let wanted = wanted_parts(manifest);
    if let Some(name) = parts.keys().find(|name| !wanted.contains(*name)) {
        return Err(invalid(format!(
            "it holds {name}, which bundle.json doesn't list"
        )));
    }
    if let Some(name) = wanted.iter().find(|name| !parts.contains_key(*name)) {
        return Err(invalid(format!("{name} is missing")));
    }
    if let Some(name) = parts.iter().find_map(|(name, part)| {
        let page = Path::new(name)
            .extension()
            .is_some_and(|e| e.eq_ignore_ascii_case("png"));
        (page && part.size > PAGE_FILE_MAX_BYTES).then_some(name)
    }) {
        return Err(invalid(format!(
            "{name} is larger than a page can be, {} MiB",
            PAGE_FILE_MAX_BYTES >> 20
        )));
    }
    let plan = Plan {
        songs: lacking(&manifest.songs, |s| songs.find(&s.id).is_none()),
        themes: lacking(&manifest.themes, |t| themes.find(&t.id).is_none()),
        layouts: lacking(&manifest.layouts, |l| layouts.find(&l.id).is_none()),
        media: lacking(&manifest.media, |m| !media.holds(&m.id)),
    };
    if plan.media.len() > media.room() {
        return Err(ImportError::Media(crate::media::ImportError::Full));
    }
    Ok(plan)
}

fn lacking<T>(all: &[T], lacks: impl Fn(&T) -> bool) -> Vec<usize> {
    all.iter()
        .enumerate()
        .filter(|(_, item)| lacks(item))
        .map(|(at, _)| at)
        .collect()
}

/// Copies one media item's parts into the folder it's adopted from.
fn fill_media(file: &File, parts: &PartMap, id: &MediaId, dir: &Path) -> Result<()> {
    let prefix = format!("media/{id}/");
    for (name, part) in parts.range(prefix.clone()..) {
        let Some(file_name) = name.strip_prefix(&prefix) else {
            break;
        };
        let mut out = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(dir.join(file_name))?;
        each_part_chunk(file, name, *part, |chunk| Ok(out.write_all(chunk)?))?;
        out.sync_all()?;
    }
    Ok(())
}

fn add(
    manifest: &BundleManifest,
    plan: &Plan,
    file: &File,
    parts: &PartMap,
    (songs, themes, layouts, media): Library<'_>,
    added: &mut BundleItems,
) -> Result<Playlist, ImportError> {
    let failed = |what: String, error: &dyn std::fmt::Display| {
        ImportError::Failed(anyhow::anyhow!("{what}: {error}"))
    };
    for item in plan.media.iter().filter_map(|&at| manifest.media.get(at)) {
        let mut damaged = None;
        let adopted = media.adopt(item.clone(), Revised::OWN, |dir| {
            fill_media(file, parts, &item.id, dir).inspect_err(|error| {
                damaged = Some(format!("{error:#}"));
            })
        });
        match (adopted, damaged) {
            (Ok(_), _) => {}
            (Err(_), Some(why)) => return Err(invalid(why)),
            (Err(error), None) => return Err(ImportError::Media(error)),
        }
        added.media.push(item.id.clone());
    }
    for theme in plan.themes.iter().filter_map(|&at| manifest.themes.get(at)) {
        themes
            .import(theme.clone())
            .map_err(|error| invalid(format!("the theme {}: {error}", theme.id.as_str())))?;
        added.themes.push(theme.id.clone());
    }
    let lacked = plan.layouts.iter();
    for layout in lacked.filter_map(|&at| manifest.layouts.get(at)) {
        layouts
            .add(layout.clone())
            .map_err(|error| failed(format!("the layout {}", layout.id), &error))?;
        added.layouts.push(layout.id.clone());
    }
    for song in plan.songs.iter().filter_map(|&at| manifest.songs.get(at)) {
        songs
            .add(song.clone())
            .map_err(|error| failed(format!("the song {}", song.id), &error))?;
        added.songs.push(song.id.clone());
    }
    songs
        .playlist_create(manifest.playlist.clone())
        .map_err(|error| failed(format!("the playlist {}", manifest.playlist.id), &error))
}
