//! Brings a `ProPresenter` library folder over in one go: every song file, then the playlists,
//! whose songs point at the songs just brought. What each file left out is said beside it.

use std::collections::{HashMap, HashSet};
use std::io::Read;
use std::path::{Path, PathBuf};

use serde::Serialize;

use super::playlists::{ProItem, playlists};
use super::{PRO_FILE_MAX_BYTES, ProImport, read_with};
use crate::client::{Client, ClientError};
use crate::library::{Cue, Label, Playlist, PlaylistId, SongId};

/// A church's library is hundreds of songs; this bounds a folder that is something else.
const FILES_MAX: usize = 5000;
const ENTRIES_MAX: usize = 50_000;
const DEPTH_MAX: usize = 8;

/// What happened to one file, or to one playlist in a playlist file.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct Brought {
    /// The file's path inside the folder, then the playlist's name for a playlist.
    pub file: String,
    pub ok: bool,
    pub said: String,
}

#[derive(Debug, thiserror::Error)]
pub enum BringError {
    #[error("there is no folder at {0}")]
    NoFolder(String),
    #[error("it holds more than {FILES_MAX} ProPresenter files or {ENTRIES_MAX} entries in all")]
    TooMany,
    #[error("couldn't read the folder: {0}")]
    Read(std::io::Error),
    #[error(transparent)]
    Client(#[from] ClientError),
}

/// Where `ProPresenter` 7 keeps its library on this Mac.
#[must_use]
pub fn default_folder() -> Option<PathBuf> {
    dirs::document_dir().map(|documents| documents.join("ProPresenter"))
}

/// The folders `ProPresenter` 7 and 6 keep their libraries in on this Mac, those that are there.
#[must_use]
pub fn usual_folders() -> Vec<PathBuf> {
    let Some(documents) = dirs::document_dir() else {
        return Vec::new();
    };
    ["ProPresenter", "ProPresenter6"]
        .into_iter()
        .map(|name| documents.join(name))
        .filter(|folder| folder.is_dir())
        .collect()
}

/// Imports every `.pro` song under `folder` that isn't already stored, then each playlist in
/// its `Playlists` documents that isn't, and says what happened to each.
///
/// # Errors
/// The folder can't be read or holds too much, or the engine can't list what it has.
pub fn bring(client: &Client, folder: &Path) -> Result<Vec<Brought>, BringError> {
    let shown = folder.display().to_string();
    if !std::fs::symlink_metadata(folder).is_ok_and(|meta| meta.is_dir()) {
        return Err(BringError::NoFolder(shown));
    }
    let mut found = Found::default();
    let mut entries = 0;
    walk(folder, 0, &mut entries, &mut found)?;
    found.songs.sort();
    found.playlists.sort();

    let mut stored: HashSet<SongId> = client
        .songs()?
        .songs
        .into_iter()
        .map(|song| song.id)
        .collect();
    let mut by_file: HashMap<String, FromFile> = HashMap::new();
    let mut said = Vec::new();
    for path in &found.songs {
        let file = relative(folder, path);
        let row = match song(client, path, &mut stored) {
            Ok((from_file, text)) => {
                if let Some(stem) = path.file_stem().and_then(|stem| stem.to_str()) {
                    by_file.insert(stem.to_lowercase(), from_file);
                }
                Brought {
                    file,
                    ok: true,
                    said: text,
                }
            }
            Err(text) => Brought {
                file,
                ok: false,
                said: text,
            },
        };
        said.push(row);
    }

    let mut taken: HashSet<PlaylistId> = client
        .playlists()?
        .playlists
        .into_iter()
        .map(|playlist| playlist.id)
        .collect();
    for path in &found.playlists {
        let file = relative(folder, path);
        let lists = match file_bytes(path)
            .and_then(|bytes| playlists(&bytes).map_err(|error| error.to_string()))
        {
            Ok(lists) => lists,
            Err(text) => {
                said.push(Brought {
                    file,
                    ok: false,
                    said: text,
                });
                continue;
            }
        };
        if lists.is_empty() {
            said.push(Brought {
                file,
                ok: true,
                said: "it holds no playlists".to_owned(),
            });
            continue;
        }
        for list in lists {
            let file = format!("{file} › {}", list.name.trim());
            let (ok, text) = playlist(client, list, &by_file, &mut taken);
            said.push(Brought {
                file,
                ok,
                said: text,
            });
        }
    }
    Ok(said)
}

#[derive(Default)]
struct Found {
    songs: Vec<PathBuf>,
    playlists: Vec<PathBuf>,
}

/// Collects song files anywhere under the folder and playlist documents in any `Playlists`
/// folder, never following a link or entering a hidden folder.
fn walk(
    dir: &Path,
    depth: usize,
    entries: &mut usize,
    found: &mut Found,
) -> Result<(), BringError> {
    if depth > DEPTH_MAX {
        return Ok(());
    }
    let in_playlists = dir.file_name().is_some_and(|name| name == "Playlists");
    for entry in std::fs::read_dir(dir).map_err(BringError::Read)? {
        let entry = entry.map_err(BringError::Read)?;
        *entries += 1;
        if *entries > ENTRIES_MAX || found.songs.len() + found.playlists.len() > FILES_MAX {
            return Err(BringError::TooMany);
        }
        let path = entry.path();
        let Some(name) = path.file_name().and_then(|name| name.to_str()) else {
            continue;
        };
        if name.starts_with('.') {
            continue;
        }
        let kind = entry.file_type().map_err(BringError::Read)?;
        if kind.is_dir() {
            walk(&path, depth + 1, entries, found)?;
        } else if kind.is_file() {
            let extension = path
                .extension()
                .and_then(|extension| extension.to_str())
                .map(str::to_lowercase);
            match extension.as_deref() {
                Some("pro" | "pro6") => found.songs.push(path),
                None if in_playlists => found.playlists.push(path),
                _ => {}
            }
        }
    }
    Ok(())
}

fn relative(folder: &Path, path: &Path) -> String {
    path.strip_prefix(folder)
        .unwrap_or(path)
        .display()
        .to_string()
}

/// What a file left in iCloud Drive and not downloaded yet is said to be, with how to fix it.
pub const IN_ICLOUD: &str = "it's in iCloud, not downloaded yet. In Finder, right-click the \
                             ProPresenter folder and choose Download Now, then import again";

/// Why a file with these BSD flags can't be read, if they say: iCloud Drive leaves a file it
/// hasn't downloaded dataless, its name and size here and its bytes in the cloud.
#[must_use]
pub fn why_unreadable(flags: u32) -> Option<&'static str> {
    const SF_DATALESS: u32 = 0x4000_0000;
    (flags & SF_DATALESS != 0).then_some(IN_ICLOUD)
}

#[cfg(target_os = "macos")]
fn bsd_flags(meta: &std::fs::Metadata) -> u32 {
    std::os::macos::fs::MetadataExt::st_flags(meta)
}

#[cfg(not(target_os = "macos"))]
fn bsd_flags(_: &std::fs::Metadata) -> u32 {
    0
}

/// A regular file's bytes, opened without following a link or blocking on a FIFO, and refused
/// past the size a `ProPresenter` file can be. A file iCloud hasn't downloaded is refused
/// saying so, before a read that would fail or wait on the network.
fn file_bytes(path: &Path) -> Result<Vec<u8>, String> {
    use rustix::fs::{Mode, OFlags, open};
    let in_cloud = || {
        std::fs::symlink_metadata(path)
            .ok()
            .and_then(|meta| why_unreadable(bsd_flags(&meta)))
    };
    let fd = open(
        path,
        OFlags::RDONLY | OFlags::NONBLOCK | OFlags::NOFOLLOW | OFlags::CLOEXEC,
        Mode::empty(),
    )
    .map_err(|_| in_cloud().unwrap_or("it couldn't be opened").to_owned())?;
    let file = std::fs::File::from(fd);
    let meta = file
        .metadata()
        .ok()
        .filter(std::fs::Metadata::is_file)
        .ok_or_else(|| "it isn't a file".to_owned())?;
    if let Some(why) = why_unreadable(bsd_flags(&meta)) {
        return Err(why.to_owned());
    }
    let mut bytes = Vec::new();
    file.take(PRO_FILE_MAX_BYTES as u64 + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| in_cloud().unwrap_or("it couldn't be read").to_owned())?;
    if bytes.len() > PRO_FILE_MAX_BYTES {
        return Err(super::ProError::TooBig.to_string());
    }
    Ok(bytes)
}

/// Imports one song file unless a song with its id is stored, giving the id it is kept under.
fn song(
    client: &Client,
    path: &Path,
    stored: &mut HashSet<SongId>,
) -> Result<(FromFile, String), String> {
    let bytes = file_bytes(path)?;
    let about = ProImport {
        id: None,
        title: path
            .file_stem()
            .and_then(|stem| stem.to_str())
            .map(str::to_owned),
    };
    let read = read_with(&bytes, &about).map_err(|error| error.to_string())?;
    let title = read.song.title.as_str().to_owned();
    let from_file = FromFile {
        song: read.song.id.clone(),
        arrangements: read.arrangements,
    };
    if stored.contains(&from_file.song) {
        return Ok((
            from_file,
            format!("{title} is already in Songs, so it was left as it is"),
        ));
    }
    let song = client
        .song_import_pro(&about, &bytes)
        .map_err(|error| error.to_string())?;
    stored.insert(song.id.clone());
    let added = format!("Added {} to Songs", song.title.as_str());
    let text = if read.left_out.is_empty() {
        format!("{added}.")
    } else {
        format!("{added}. Left out {}.", read.left_out.join("; "))
    };
    Ok((
        FromFile {
            song: song.id,
            ..from_file
        },
        text,
    ))
}

/// The song brought from a `.pro` file, and the file's id for each arrangement it keeps by name.
struct FromFile {
    song: SongId,
    arrangements: Vec<(String, Label)>,
}

/// Stores one playlist under an id made from its name, each presentation pointing at the song
/// brought from its file, or a placeholder holding its place when there is none.
fn playlist(
    client: &Client,
    list: super::playlists::ProPlaylist,
    by_file: &HashMap<String, FromFile>,
    taken: &mut HashSet<PlaylistId>,
) -> (bool, String) {
    let Ok(name) = Label::try_from(list.name.trim().to_owned()) else {
        return (false, "its name can't be a playlist's name".to_owned());
    };
    let slug = crate::songselect::slug(name.as_str(), crate::library::LIBRARY_ID_MAX_CHARS);
    let Ok(id) = PlaylistId::try_from(if slug.is_empty() {
        "playlist".to_owned()
    } else {
        slug
    }) else {
        return (false, "its name makes no playlist id".to_owned());
    };
    if taken.contains(&id) {
        return (
            true,
            format!(
                "{} is already in Playlists, so it was left as it is",
                name.as_str()
            ),
        );
    }
    let (mut headers, mut others, mut missing) = (0, 0, 0);
    let mut items = Vec::new();
    for item in list.items {
        match item {
            ProItem::Presentation {
                name,
                file,
                arrangement,
            } => match by_file.get(&file.to_lowercase()) {
                Some(from_file) => items.push(Cue::Song {
                    song: from_file.song.clone(),
                    theme: None,
                    background: None,
                    arrangement: arrangement.and_then(|chosen| {
                        from_file
                            .arrangements
                            .iter()
                            .find(|(id, _)| id == &chosen)
                            .map(|(_, name)| name.clone())
                    }),
                    transition: None,
                    advance_s: None,
                    track: None,
                }),
                None => match placeholder(&name, &file) {
                    Some(title) => {
                        missing += 1;
                        items.push(Cue::Placeholder { title });
                    }
                    None => others += 1,
                },
            },
            ProItem::Placeholder { name } => match placeholder(&name, "") {
                Some(title) => items.push(Cue::Placeholder { title }),
                None => others += 1,
            },
            ProItem::Header { .. } => headers += 1,
            ProItem::Other { .. } => others += 1,
        }
    }
    let count = items.len();
    let stored = Playlist {
        id: id.clone(),
        name,
        items,
        folder: list
            .folder
            .and_then(|folder| Label::try_from(folder.trim().to_owned()).ok()),
    };
    match client.playlist_create(&stored) {
        Ok(playlist) => {
            taken.insert(id);
            let mut left = Vec::new();
            if headers > 0 {
                left.push(super::counted(headers, "header", "", &[]));
            }
            if others > 0 {
                left.push(super::counted(others, "media or other cue", "", &[]));
            }
            if missing > 0 {
                left.push(super::counted(
                    missing,
                    "song",
                    " not brought over, so a placeholder keeps its place",
                    &[],
                ));
            }
            let items = super::counted(count, "item", "", &[]);
            let added = format!("Added playlist {} with {items}", playlist.name.as_str());
            (
                true,
                if left.is_empty() {
                    format!("{added}.")
                } else {
                    format!("{added}. Left out {}.", left.join("; "))
                },
            )
        }
        Err(error) => (false, error.to_string()),
    }
}

fn placeholder(name: &str, file: &str) -> Option<Label> {
    [name.trim(), file.trim()]
        .into_iter()
        .find_map(|title| Label::try_from(title.to_owned()).ok())
}
