//! Reads a `ProPresenter` 7 playlist document, the protobuf file `Playlists/Presentation` in its
//! library folder, for each playlist's name, its folder and its items. Item colours, hot keys,
//! timing and everything else is left behind.

use super::{Field, ProError, each, id, path, text};
use crate::playlists::PLAYLISTS_MAX;

/// Playlist groups nest; this is deeper than anyone files a playlist.
const DEPTH_MAX: usize = 16;
const URL_MAX_BYTES: usize = 4096;

/// One playlist as the file holds it.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProPlaylist {
    pub name: String,
    /// The innermost playlist group it sits in, if any.
    pub folder: Option<String>,
    pub items: Vec<ProItem>,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProItem {
    /// A presentation, named by its `.pro` file's name without the extension and the library
    /// folder it's in, and the file's id for the arrangement it is sung in, if it picks one.
    Presentation {
        name: String,
        library: String,
        file: String,
        arrangement: Option<String>,
    },
    /// A header, with its colour when it has one that shows.
    Header {
        name: String,
        color: Option<crate::theme::Rgb>,
    },
    Placeholder {
        name: String,
    },
    /// A media cue, and the path of the file it plays as `ProPresenter` saved it.
    Media {
        name: String,
        file: std::path::PathBuf,
    },
    /// A cue with no file or anything else that isn't a presentation.
    Other {
        name: String,
    },
}

impl ProItem {
    /// What a Planning Center item or a placeholder named `outer` is linked to, under that name,
    /// or a placeholder when that is nothing that plays.
    pub(super) fn linked(mut self, outer: String) -> Self {
        match &mut self {
            Self::Presentation { name, .. }
            | Self::Header { name, .. }
            | Self::Media { name, .. } => *name = outer,
            Self::Placeholder { .. } | Self::Other { .. } => {
                return Self::Placeholder { name: outer };
            }
        }
        self
    }
}

/// Reads every playlist in a playlist document, in the file's order.
///
/// # Errors
/// The file isn't one, is too big, nests too deeply or holds too many playlists.
pub fn playlists(bytes: &[u8]) -> Result<Vec<ProPlaylist>, ProError> {
    if bytes.len() > super::PRO_FILE_MAX_BYTES {
        return Err(ProError::TooBig);
    }
    if bytes.trim_ascii_start().starts_with(b"<") {
        return Err(ProError::Pro6);
    }
    let mut found = Vec::new();
    let mut root = false;
    each(bytes, |field, value| {
        match (field, value) {
            (3, Field::Bytes(node)) => {
                root = true;
                walk(node, None, 0, &mut found)?;
            }
            (3, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    if root {
        Ok(found)
    } else {
        Err(ProError::Malformed)
    }
}

/// A playlist node: a group of playlists, whose name files the ones inside it, or a playlist
/// holding items.
/// `Playlist.Type`'s value for the node every other playlist hangs from.
const ROOT: u64 = 4;

fn walk(
    bytes: &[u8],
    folder: Option<&str>,
    depth: usize,
    found: &mut Vec<ProPlaylist>,
) -> Result<(), ProError> {
    if depth > DEPTH_MAX {
        return Err(ProError::Nested);
    }
    let mut name = String::new();
    let mut children = Vec::new();
    let mut items = None;
    let mut root = depth == 0;
    each(bytes, |field, value| {
        match (field, value) {
            (2, Field::Bytes(value)) => name = text(value)?,
            (3, Field::Varint(kind)) => root |= kind == ROOT,
            (12, Field::Bytes(array)) => each(array, |field, value| {
                match (field, value) {
                    (1, Field::Bytes(child)) => children.push(child),
                    (1, _) => return Err(ProError::Malformed),
                    _ => {}
                }
                Ok(())
            })?,
            (13, Field::Bytes(list)) => items = Some(items_of(list)?),
            (2 | 3 | 12 | 13, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    if let Some(items) = items {
        if found.len() >= PLAYLISTS_MAX {
            return Err(ProError::Playlists);
        }
        found.push(ProPlaylist {
            name,
            folder: folder.map(str::to_owned),
            items,
        });
        return Ok(());
    }
    // ProPresenter names its root node, but that name is no folder anyone made.
    let inner = if root || name.trim().is_empty() {
        folder
    } else {
        Some(name.as_str())
    };
    for child in children {
        walk(child, inner, depth + 1, found)?;
    }
    Ok(())
}

fn items_of(bytes: &[u8]) -> Result<Vec<ProItem>, ProError> {
    let mut items = Vec::new();
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(item)) => items.push(item_of(item, 0)?),
            (1, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    Ok(items)
}

fn item_of(bytes: &[u8], depth: usize) -> Result<ProItem, ProError> {
    let mut name = String::new();
    let mut kind = None;
    each(bytes, |field, value| {
        match (field, value) {
            (2, Field::Bytes(value)) => name = text(value)?,
            (3, Field::Bytes(header)) => kind = Some(Kind::Header(header_color(header))),
            (4, Field::Bytes(presentation)) => {
                kind = Some(Kind::Presentation(
                    file_of(presentation)?,
                    arrangement_of(presentation)?,
                ));
            }
            // PlanningCenter.linked_data and Placeholder.linked_data, each an item of its own.
            (6 | 8, Field::Bytes(link)) => {
                let inside = path(link, &[if field == 6 { 2 } else { 1 }])?;
                let inside = inside.first().filter(|_| depth < DEPTH_MAX);
                let inside = inside.map(|item| item_of(item, depth + 1)).transpose()?;
                kind = Some(Kind::Linked(inside.unwrap_or(ProItem::Other {
                    name: String::new(),
                })));
            }
            (5, Field::Bytes(cue)) => {
                kind = Some(media_file(cue, 0).map_or(Kind::Other, Kind::Media));
            }
            (2..=6 | 8, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    Ok(match kind {
        Some(Kind::Presentation((library, file), arrangement)) => ProItem::Presentation {
            name,
            library,
            file,
            arrangement,
        },
        Some(Kind::Header(color)) => ProItem::Header { name, color },
        Some(Kind::Linked(item)) => item.linked(name),
        Some(Kind::Media(file)) => ProItem::Media { name, file },
        Some(Kind::Other) | None => ProItem::Other { name },
    })
}

enum Kind {
    Presentation((String, String), Option<String>),
    Header(Option<crate::theme::Rgb>),
    Linked(ProItem),
    Media(std::path::PathBuf),
    Other,
}

/// A `Header`'s colour, its field 1; one that can't be read is no colour.
fn header_color(bytes: &[u8]) -> Option<crate::theme::Rgb> {
    let mut color = None;
    let _ = each(bytes, |field, value| {
        if let (1, Field::Bytes(value)) = (field, value) {
            color = super::design::rgb(value).ok().flatten();
        }
        Ok(())
    });
    color
}

/// What a cue nests its media under changes between `ProPresenter` versions, so this looks
/// through the cue for the first `file://` URL naming a picture, video, sound or document.
const CUE_DEPTH_MAX: usize = 12;

/// The extensions a media cue's file may have that the library can take.
pub const MEDIA_EXTENSIONS: [&str; 17] = [
    "png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff", "mp4", "mov", "m4v", "pdf", "pptx",
    "mp3", "m4a", "wav", "aiff",
];

/// Whether a file's name ends in one of [`MEDIA_EXTENSIONS`], in any case.
#[must_use]
pub fn is_media(path: &std::path::Path) -> bool {
    path.extension()
        .and_then(|extension| extension.to_str())
        .is_some_and(|extension| MEDIA_EXTENSIONS.contains(&extension.to_lowercase().as_str()))
}

fn media_file(bytes: &[u8], depth: usize) -> Option<std::path::PathBuf> {
    let mut found = None;
    let _ = each(bytes, |_, value| {
        if let (None, Field::Bytes(inner)) = (&found, value) {
            found = url_path(inner).filter(|path| is_media(path)).or_else(|| {
                (depth < CUE_DEPTH_MAX)
                    .then(|| media_file(inner, depth + 1))
                    .flatten()
            });
        }
        Ok(())
    });
    found
}

fn arrangement_of(bytes: &[u8]) -> Result<Option<String>, ProError> {
    let mut chosen = None;
    each(bytes, |field, value| {
        match (field, value) {
            (2, Field::Bytes(uuid)) => chosen = Some(id(uuid)?).filter(|id| !id.is_empty()),
            (2, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    Ok(chosen)
}

/// The presentation's folder and its file name without `.pro`, from its URL's absolute string, or
/// failing that its local path or relative path.
fn file_of(bytes: &[u8]) -> Result<(String, String), ProError> {
    let mut paths: Vec<Vec<u8>> = Vec::new();
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(url)) => each(url, |field, value| {
                match (field, value) {
                    (1 | 2, Field::Bytes(path)) => paths.push(decoded(path)?),
                    (4, Field::Bytes(local)) => each(local, |field, value| {
                        match (field, value) {
                            (2, Field::Bytes(path)) => paths.push(decoded(path)?),
                            (2, _) => return Err(ProError::Malformed),
                            _ => {}
                        }
                        Ok(())
                    })?,
                    (1 | 2 | 4, _) => return Err(ProError::Malformed),
                    _ => {}
                }
                Ok(())
            })?,
            (1, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    let Some(path) = paths.into_iter().find(|path| !path.is_empty()) else {
        return Ok(Default::default());
    };
    let mut parts = path.rsplit(|&byte| byte == b'/');
    let last = parts.next().unwrap_or_default();
    let library = String::from_utf8_lossy(parts.next().unwrap_or_default());
    let name = String::from_utf8_lossy(last);
    let lower = name.to_lowercase();
    let file = match lower.strip_suffix(".pro") {
        Some(stem) if lower.len() == name.len() => {
            name.chars().take(stem.chars().count()).collect()
        }
        _ => name.into_owned(),
    };
    Ok((library.into_owned(), file))
}

/// The path a `file://` URL gives, when it is one on this Mac.
pub(super) fn url_path(url: &[u8]) -> Option<std::path::PathBuf> {
    let rest = url.strip_prefix(b"file://")?;
    let path = rest.strip_prefix(b"localhost").unwrap_or(rest);
    let path = path.starts_with(b"/").then(|| decoded(path).ok())??;
    Some(String::from_utf8_lossy(&path).into_owned().into())
}

/// A URL's path with its percent escapes undone.
fn decoded(bytes: &[u8]) -> Result<Vec<u8>, ProError> {
    if bytes.len() > URL_MAX_BYTES {
        return Err(ProError::Malformed);
    }
    let mut out = Vec::with_capacity(bytes.len());
    let mut rest = bytes;
    while let Some((&first, tail)) = rest.split_first() {
        let escaped = (first == b'%')
            .then(|| tail.get(..2))
            .flatten()
            .and_then(|hex| std::str::from_utf8(hex).ok())
            .filter(|hex| hex.bytes().all(|byte| byte.is_ascii_hexdigit()))
            .and_then(|hex| u8::from_str_radix(hex, 16).ok());
        if let Some(byte) = escaped {
            out.push(byte);
            rest = tail.get(2..).unwrap_or_default();
        } else {
            out.push(first);
            rest = tail;
        }
    }
    Ok(out)
}
