//! Playlist bundles written as a zip whose parts are stored, not deflated: the media in them is
//! already compressed, and a stored part streams from its file with nothing held in memory.

use std::collections::{BTreeMap, BTreeSet};
use std::fs::File;
use std::io::Read;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, ensure};
use livepresenter_api::bundles::{
    BUNDLE_FORMAT, BUNDLE_MANIFEST, BUNDLE_MAX_BYTES, BundleManifest, media_part,
};
use livepresenter_api::library::{Cue, PlaylistId};

use crate::media::Media;
use crate::songs::Songs;
use crate::themes::Themes;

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
    #[error("the playlist names {0}, which the library doesn't hold; relink or remove it first")]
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
}

/// Gathers the playlist, the songs it names, the imported themes they're set in and the media
/// they show, refusing a playlist that names something the library lacks.
///
/// # Errors
/// The playlist isn't there or is incomplete, its media is too large, or a file can't be read.
pub fn gather(
    songs: &Songs,
    themes: &Themes,
    media: &Media,
    id: &PlaylistId,
) -> Result<Parts, GatherError> {
    let playlist = songs
        .playlist(id)
        .ok_or_else(|| GatherError::NotFound(id.clone()))?;
    let mut kept_songs = BTreeMap::new();
    let mut theme_ids = BTreeSet::new();
    let mut media_ids = BTreeSet::new();
    for cue in &playlist.items {
        match cue {
            Cue::Song { song } => {
                let found = songs
                    .find(song)
                    .ok_or_else(|| GatherError::Incomplete(format!("the song {song}")))?;
                theme_ids.extend(found.theme.clone());
                media_ids.extend(found.background.clone());
                kept_songs.insert(song.clone(), found);
            }
            Cue::Scripture { theme, .. } => theme_ids.extend(theme.clone()),
            Cue::Media { media } => {
                media_ids.insert(media.clone());
            }
            Cue::Input { .. } => {}
        }
    }
    let themes: Vec<_> = themes
        .imported()
        .into_iter()
        .filter(|theme| theme_ids.contains(&theme.id))
        .collect();
    let mut bundled = Vec::new();
    let mut files = Vec::new();
    for media_id in &media_ids {
        let (item, item_files) = media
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
        songs: kept_songs.into_values().collect(),
        themes,
        media: bundled,
    })
    .map_err(|error| GatherError::Failed(error.into()))?;
    let parts = Parts { manifest, files };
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
