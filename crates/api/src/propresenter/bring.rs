//! Brings a `ProPresenter` library over in one go: every song, then the playlists, whose songs
//! point at the songs just brought. What each song left out is said beside it. The library is
//! either the workspace `ProPresenter` keeps in Application Support or a folder of files.

use crate::wording::THIS_COMPUTER;
use std::collections::{HashMap, HashSet};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use serde::Serialize;

use super::playlists::{ProItem, ProPlaylist, is_media, playlists};
use super::workspace::{self, DeckCue, Workspace};
use super::{PRO_FILE_MAX_BYTES, ProError, ProImport, read_with};
use crate::client::{Client, ClientError};
use crate::library::{Cue, Label, MediaId, Playlist, PlaylistId, SongId};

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
    /// What it came over without, each named, so a report can set the songs that changed apart.
    pub left_out: Vec<String>,
    /// Where a report opens what came over, to put back what it left out.
    pub opens: Option<Opens>,
    /// It was in the library already, so the bring left it as it is.
    pub already: bool,
}

/// What a row of the report opens: the song in the editor, the playlist on its shelf, or Media,
/// where a presentation with no words sent its pictures and videos.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
#[serde(tag = "kind", rename_all = "lowercase")]
pub enum Opens {
    Song { song: SongId },
    Playlist { playlist: PlaylistId },
    Media,
}

/// How far a bring has got through the library's songs, for another thread to show, and that
/// thread's request to stop after the song under way.
#[derive(Debug, Default)]
pub struct Progress {
    done: AtomicUsize,
    total: AtomicUsize,
    playlists: AtomicBool,
    whole: AtomicBool,
    stop: AtomicBool,
}

/// The songs a bring has finished, of all it found, whether playlists come after them, and
/// whether it went through all of it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct Songs {
    pub done: usize,
    pub total: usize,
    /// The library holds playlists, which come over once every song has.
    pub playlists: bool,
    /// The bring went through every song and playlist: false while it runs, and once it stops
    /// short, leaving the rest for another bring.
    pub whole: bool,
}

impl Progress {
    #[must_use]
    pub fn songs(&self) -> Songs {
        Songs {
            done: self.done.load(Ordering::Relaxed),
            total: self.total.load(Ordering::Relaxed),
            playlists: self.playlists.load(Ordering::Relaxed),
            whole: self.whole.load(Ordering::Relaxed),
        }
    }

    /// Asks the bring to stop once the song under way has landed, and to bring no playlists.
    pub fn stop(&self) {
        self.stop.store(true, Ordering::Relaxed);
    }

    fn stopped(&self) -> bool {
        self.stop.load(Ordering::Relaxed)
    }

    /// The bring reached the end of the library.
    fn finished(&self, said: Vec<Brought>) -> Vec<Brought> {
        self.whole.store(true, Ordering::Relaxed);
        said
    }
}

#[derive(Debug, thiserror::Error)]
pub enum BringError {
    #[error("there is no folder at {0}")]
    NoFolder(String),
    #[error("it holds more than {FILES_MAX} ProPresenter files or {ENTRIES_MAX} entries in all")]
    TooMany,
    #[error("couldn't read the folder: {0}")]
    Read(std::io::Error),
    #[error("couldn't read ProPresenter's library: {0}")]
    Workspace(String),
    #[error(transparent)]
    Client(#[from] ClientError),
}

/// Where `ProPresenter` 7 keeps its library on this computer: its workspace when there is one, as
/// in every version since it stopped saving files.
#[must_use]
pub fn default_folder() -> Option<PathBuf> {
    library().or_else(|| dirs::document_dir().map(|documents| documents.join("ProPresenter")))
}

fn library() -> Option<PathBuf> {
    let folder = dirs::data_dir()?.join("RenewedVision").join("ProPresenter");
    workspace::find(&folder).map(|_| folder)
}

/// The folders `ProPresenter` 7 and 6 keep their libraries in on this computer, those that are there.
/// A workspace is the library, any files in Documents left from before it.
#[must_use]
pub fn usual_folders() -> Vec<PathBuf> {
    if let Some(folder) = library() {
        return vec![folder];
    }
    let Some(documents) = dirs::document_dir() else {
        return Vec::new();
    };
    ["ProPresenter", "ProPresenter6"]
        .into_iter()
        .map(|name| documents.join(name))
        .filter(|folder| folder.is_dir())
        .collect()
}

/// Imports every song in the library at `folder` that isn't already stored, then each playlist
/// that isn't, and says what happened to each: from its workspace if it holds one, or else from
/// each `.pro` file under it and each document in its `Playlists` folders. `progress` counts the
/// songs as they land, and once stopped the bring keeps what landed and stops there.
///
/// # Errors
/// The library can't be read or holds too much, or the engine can't list what it has.
pub fn bring(
    client: &Client,
    folder: &Path,
    progress: &Progress,
) -> Result<Vec<Brought>, BringError> {
    if !std::fs::symlink_metadata(folder).is_ok_and(|meta| meta.is_dir()) {
        return Err(BringError::NoFolder(folder.display().to_string()));
    }
    if let Some(database) = workspace::find(folder) {
        return from_workspace(client, &database, progress);
    }
    let mut found = Found::default();
    let mut entries = 0;
    walk(folder, 0, &mut entries, &mut found)?;
    found.songs.sort();
    found.playlists.sort();

    let mut run = Run::new(client, std::mem::take(&mut found.media), progress)?;
    progress.total.store(found.songs.len(), Ordering::Relaxed);
    progress
        .playlists
        .store(!found.playlists.is_empty(), Ordering::Relaxed);
    for path in &found.songs {
        if progress.stopped() {
            return Ok(run.said);
        }
        let name = path.file_stem().and_then(|stem| stem.to_str());
        run.song(relative(folder, path), name, file_bytes(path), || {
            Ok(Vec::new())
        });
    }
    for path in &found.playlists {
        if progress.stopped() {
            return Ok(run.said);
        }
        let lists =
            file_bytes(path).and_then(|bytes| playlists(&bytes).map_err(|error| error.to_string()));
        run.playlists(relative(folder, path), lists);
    }
    Ok(progress.finished(run.said))
}

/// Each presentation the workspace lists by its library and name, then its playlists.
fn from_workspace(
    client: &Client,
    database: &Path,
    progress: &Progress,
) -> Result<Vec<Brought>, BringError> {
    let workspace = Workspace::open(database).map_err(BringError::Workspace)?;
    let presentations = workspace
        .presentations(FILES_MAX + 1)
        .map_err(BringError::Workspace)?;
    if presentations.len() > FILES_MAX {
        return Err(BringError::TooMany);
    }
    let mut run = Run::new(client, HashMap::new(), progress)?;
    let lists = workspace.playlists();
    progress.total.store(presentations.len(), Ordering::Relaxed);
    progress.playlists.store(
        lists.as_ref().is_ok_and(|lists| !lists.is_empty()),
        Ordering::Relaxed,
    );
    for presentation in &presentations {
        if progress.stopped() {
            return Ok(run.said);
        }
        run.song(
            presentation.path.clone(),
            Some(presentation.name()),
            workspace.pro(presentation),
            || workspace.deck(presentation),
        );
    }
    run.playlists("Playlists".to_owned(), lists);
    Ok(progress.finished(run.said))
}

/// One bring under way: what the library holds, what this run brought, and each row said.
struct Run<'a> {
    client: &'a Client,
    stored: HashSet<SongId>,
    /// What each presentation brought, by the lowercased name of the file it came from.
    by_file: HashMap<String, Named>,
    media: MediaFiles,
    taken: HashSet<PlaylistId>,
    said: Vec<Brought>,
    progress: &'a Progress,
}

impl<'a> Run<'a> {
    fn new(
        client: &'a Client,
        media: HashMap<String, PathBuf>,
        progress: &'a Progress,
    ) -> Result<Self, ClientError> {
        Ok(Self {
            client,
            progress,
            stored: client
                .songs()?
                .songs
                .into_iter()
                .map(|song| song.id)
                .collect(),
            by_file: HashMap::new(),
            media: MediaFiles {
                by_name: media,
                stored: client
                    .media()?
                    .media
                    .into_iter()
                    .map(|media| media.id)
                    .collect(),
                brought: HashMap::new(),
            },
            taken: client
                .playlists()?
                .playlists
                .into_iter()
                .map(|playlist| playlist.id)
                .collect(),
            said: Vec::new(),
        })
    }

    /// One song's `.pro` bytes, or why there are none, from the file `file` named `name`. One
    /// with no words is the pictures and videos `deck` gives, when it gives any.
    fn song(
        &mut self,
        file: String,
        name: Option<&str>,
        bytes: Result<Vec<u8>, String>,
        deck: impl FnOnce() -> Result<Vec<DeckCue>, String>,
    ) {
        let read = bytes.and_then(|bytes| song(self.client, &bytes, name, &mut self.stored));
        let (landed, named) = match read {
            Ok(Opened::Song(from_file, landed)) => (
                Ok(Came {
                    opens: Some(Opens::Song {
                        song: from_file.song.clone(),
                    }),
                    ..landed
                }),
                Some(Named::Song(from_file)),
            ),
            Ok(Opened::NoWords(said)) => match deck() {
                Ok(cues) if !cues.is_empty() => (self.deck(&cues), Some(Named::Deck(cues))),
                _ => (Err(said), None),
            },
            Err(said) => (Err(said), None),
        };
        if let (Some(name), Some(named)) = (name, named) {
            self.by_file.insert(name.to_lowercase(), named);
        }
        self.said.push(Brought::from(file, landed));
        self.progress.done.fetch_add(1, Ordering::Relaxed);
    }

    /// Sends each picture and video of a presentation with no words to Media, for the playlists
    /// that play it.
    fn deck(&mut self, cues: &[DeckCue]) -> Landed {
        let mut tally = Tally::default();
        for cue in cues {
            media_cue(
                self.client,
                &mut self.media,
                &mut tally,
                &cue.name,
                &cue.file,
            );
        }
        if tally.brought == 0 {
            return Err(
                "it holds no words, and none of the pictures and videos it plays could be \
                 brought to Media"
                    .to_owned(),
            );
        }
        let added = format!(
            "Added {} to Media for the playlists that play it",
            super::counted(tally.brought, "media file", "", &[])
        );
        Ok(Came {
            opens: Some(Opens::Media),
            ..Came::with(&added, tally.left())
        })
    }

    /// The playlists one document or workspace holds, or why they couldn't be read.
    fn playlists(&mut self, file: String, lists: Result<Vec<ProPlaylist>, String>) {
        let lists = match lists {
            Ok(lists) if !lists.is_empty() => lists,
            Ok(_) => {
                let came = Came {
                    said: "it holds no playlists".to_owned(),
                    ..Came::with("", Vec::new())
                };
                self.said.push(Brought::from(file, Ok(came)));
                return;
            }
            Err(said) => {
                self.said.push(Brought::from(file, Err(said)));
                return;
            }
        };
        for list in lists {
            let file = format!("{file} › {}", list.name.trim());
            let landed = playlist(
                self.client,
                list,
                &self.by_file,
                &mut self.media,
                &mut self.taken,
            );
            self.said.push(Brought::from(file, landed));
        }
    }
}

#[derive(Default)]
struct Found {
    songs: Vec<PathBuf>,
    playlists: Vec<PathBuf>,
    /// Each media file under the folder by its lowercased name, the first found of a name.
    media: HashMap<String, PathBuf>,
}

/// Where a playlist's media cues find their files, and what this run has already brought.
struct MediaFiles {
    by_name: HashMap<String, PathBuf>,
    stored: HashSet<MediaId>,
    brought: HashMap<PathBuf, MediaId>,
}

impl MediaFiles {
    /// The file a cue plays: at the path `ProPresenter` saved when it's still there, or else the
    /// file of the same name under the folder being brought, as when the library moved computers.
    fn find(&self, saved: &Path) -> Option<PathBuf> {
        let here = |path: &Path| {
            std::fs::symlink_metadata(path)
                .is_ok_and(|meta| meta.is_file() && why_unreadable(bsd_flags(&meta)).is_none())
        };
        if here(saved) {
            return Some(saved.to_path_buf());
        }
        let name = saved.file_name()?.to_str()?.to_lowercase();
        self.by_name.get(&name).filter(|path| here(path)).cloned()
    }

    /// The library's id for the cue's file, sending it to Media the first time it's needed. A
    /// file whose name's id is in Media already, as on a second run, is taken to be that one.
    fn bring(&mut self, client: &Client, saved: &Path) -> Result<MediaId, Missing> {
        let path = self.find(saved).ok_or(Missing::NotFound)?;
        if let Some(id) = self.brought.get(&path) {
            return Ok(id.clone());
        }
        let stem = path
            .file_stem()
            .and_then(|stem| stem.to_str())
            .ok_or(Missing::Refused)?;
        let name = Label::try_from(stem.trim().to_owned()).map_err(|_| Missing::Refused)?;
        let slug = crate::songselect::slug(stem, crate::library::LIBRARY_ID_MAX_CHARS);
        let id = MediaId::try_from(if slug.is_empty() {
            "media".to_owned()
        } else {
            slug
        })
        .map_err(|_| Missing::Refused)?;
        if !self.stored.contains(&id) {
            let file = std::fs::File::open(&path).map_err(|_| Missing::Refused)?;
            client
                .media_import(&id, &name, file)
                .map_err(|_| Missing::Refused)?;
            self.stored.insert(id.clone());
        }
        self.brought.insert(path, id.clone());
        Ok(id)
    }
}

enum Missing {
    NotFound,
    Refused,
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
                _ if is_media(&path) => {
                    found.media.entry(name.to_lowercase()).or_insert(path);
                }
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
#[cfg(not(target_os = "macos"))]
pub const IN_ICLOUD: &str = "it's in iCloud, not downloaded yet. In your files, right-click the \
                             ProPresenter folder and choose Download Now, then import again";
#[cfg(target_os = "macos")]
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
        return Err(ProError::TooBig.to_string());
    }
    Ok(bytes)
}

/// Imports one song's `.pro` bytes unless a song with its id is stored, giving the id it is kept
/// under. A song with no title of its own takes `name`.
fn song(
    client: &Client,
    bytes: &[u8],
    name: Option<&str>,
    stored: &mut HashSet<SongId>,
) -> Result<Opened, String> {
    let about = ProImport {
        id: None,
        title: name.map(str::to_owned),
    };
    let read = match read_with(bytes, &about) {
        Ok(read) => read,
        Err(error @ ProError::NoWords) => return Ok(Opened::NoWords(error.to_string())),
        Err(error) => return Err(error.to_string()),
    };
    let title = read.song.title.as_str().to_owned();
    let from_file = FromFile {
        song: read.song.id.clone(),
        arrangements: read.arrangements,
    };
    if stored.contains(&from_file.song) {
        return Ok(Opened::Song(
            from_file,
            Came::already(format!(
                "{title} is already in Songs, so it was left as it is"
            )),
        ));
    }
    let song = client
        .song_import_pro(&about, bytes)
        .map_err(|error| error.to_string())?;
    stored.insert(song.id.clone());
    let added = format!("Added {} to Songs", song.title.as_str());
    Ok(Opened::Song(
        FromFile {
            song: song.id,
            ..from_file
        },
        Came::with(&added, read.left_out),
    ))
}

/// What a row says of a song, deck or playlist that came over, and what it came without.
struct Came {
    said: String,
    left_out: Vec<String>,
    opens: Option<Opens>,
    already: bool,
}

impl Came {
    /// "Added … to Songs.", or with what was left out named after it.
    fn with(added: &str, left_out: Vec<String>) -> Self {
        let said = if left_out.is_empty() {
            format!("{added}.")
        } else {
            format!("{added}. Left out {}.", left_out.join("; "))
        };
        Self {
            said,
            left_out,
            opens: None,
            already: false,
        }
    }

    /// One the library held already, which the bring left as it is.
    fn already(said: String) -> Self {
        Self {
            said,
            left_out: Vec::new(),
            opens: None,
            already: true,
        }
    }
}

/// A song, deck or playlist that came over, or why it didn't.
type Landed = Result<Came, String>;

impl Brought {
    fn from(file: String, landed: Landed) -> Self {
        match landed {
            Ok(Came {
                said,
                left_out,
                opens,
                already,
            }) => Self {
                file,
                ok: true,
                said,
                left_out,
                opens,
                already,
            },
            Err(said) => Self {
                file,
                ok: false,
                said,
                left_out: Vec::new(),
                opens: None,
                already: false,
            },
        }
    }
}

/// A `.pro` file read: the song it brought and what its row says, or, holding no words, why it
/// is no song.
enum Opened {
    Song(FromFile, Came),
    NoWords(String),
}

/// The song brought from a `.pro` file, and the file's id for each arrangement it keeps by name.
struct FromFile {
    song: SongId,
    arrangements: Vec<(String, Label)>,
}

/// What a playlist item naming a presentation plays: the song brought from it, or the pictures
/// and videos of one with no words.
enum Named {
    Song(FromFile),
    Deck(Vec<DeckCue>),
}

/// Stores one playlist under an id made from its name, each presentation pointing at the song
/// brought from its file, or a placeholder holding its place when there is none.
fn playlist(
    client: &Client,
    list: ProPlaylist,
    by_file: &HashMap<String, Named>,
    media: &mut MediaFiles,
    taken: &mut HashSet<PlaylistId>,
) -> Landed {
    let Ok(name) = Label::try_from(list.name.trim().to_owned()) else {
        return Err("its name can't be a playlist's name".to_owned());
    };
    let slug = crate::songselect::slug(name.as_str(), crate::library::LIBRARY_ID_MAX_CHARS);
    let Ok(id) = PlaylistId::try_from(if slug.is_empty() {
        "playlist".to_owned()
    } else {
        slug
    }) else {
        return Err("its name makes no playlist id".to_owned());
    };
    if taken.contains(&id) {
        return Ok(Came::already(format!(
            "{} is already in Playlists, so it was left as it is",
            name.as_str()
        )));
    }
    let mut tally = Tally::default();
    let mut items = Vec::new();
    for item in list.items {
        match item {
            ProItem::Presentation {
                name,
                file,
                arrangement,
            } => {
                match by_file.get(&file.to_lowercase()) {
                    Some(Named::Deck(cues)) => items.extend(cues.iter().filter_map(|cue| {
                        media_cue(client, media, &mut tally, &cue.name, &cue.file)
                    })),
                    Some(Named::Song(from_file)) => items.push(Cue::song(
                        from_file.song.clone(),
                        arrangement.and_then(|chosen| {
                            from_file
                                .arrangements
                                .iter()
                                .find(|(id, _)| id == &chosen)
                                .map(|(_, name)| name.clone())
                        }),
                    )),
                    None => match placeholder(&name, &file) {
                        Some(title) => {
                            tally.missing += 1;
                            items.push(Cue::Placeholder { title });
                        }
                        None => tally.others += 1,
                    },
                }
            }
            ProItem::Placeholder { name } => match placeholder(&name, "") {
                Some(title) => items.push(Cue::Placeholder { title }),
                None => tally.others += 1,
            },
            ProItem::Media { name, file } => {
                items.extend(media_cue(client, media, &mut tally, &name, &file));
            }
            ProItem::Header { name, color } => items.extend(header(&name, color, &mut tally)),
            ProItem::Other { .. } => tally.others += 1,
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
            taken.insert(id.clone());
            let items = super::counted(count, "item", "", &[]);
            let media = if tally.brought > 0 {
                format!(
                    ", {} in Media",
                    super::counted(tally.brought, "media cue", "", &[])
                )
            } else {
                String::new()
            };
            let added = format!(
                "Added playlist {} with {items}{media}",
                playlist.name.as_str()
            );
            Ok(Came {
                opens: Some(Opens::Playlist { playlist: id }),
                ..Came::with(&added, tally.left())
            })
        }
        Err(error) => Err(error.to_string()),
    }
}

/// A media cue as a media item when its file is found and Media takes it, or else a placeholder
/// named after the cue, counted either way; with no name for one, counted as left out.
fn media_cue(
    client: &Client,
    media: &mut MediaFiles,
    tally: &mut Tally,
    name: &str,
    file: &Path,
) -> Option<Cue> {
    match media.bring(client, file) {
        Ok(id) => {
            tally.brought += 1;
            Some(Cue::Media {
                media: id,
                transition: None,
                r#macro: None,
                advance_s: None,
                play: false,
                then_next: false,
            })
        }
        Err(why) => {
            *match why {
                Missing::NotFound => &mut tally.not_found,
                Missing::Refused => &mut tally.refused,
            } += 1;
            let stem = file
                .file_stem()
                .and_then(|stem| stem.to_str())
                .unwrap_or("");
            let cue = placeholder(name, stem).map(|title| Cue::Placeholder { title });
            if cue.is_none() {
                tally.others += 1;
            }
            cue
        }
    }
}

/// A header under its name and colour, or counted when its name can't be a title.
fn header(name: &str, color: Option<crate::theme::Rgb>, tally: &mut Tally) -> Option<Cue> {
    let title = Label::try_from(name.trim().to_owned()).ok();
    if title.is_none() {
        tally.headers += 1;
    }
    title.map(|title| Cue::Header { title, color })
}

/// What a playlist's items came over as, where that isn't a song or placeholder kept as it was.
#[derive(Default)]
struct Tally {
    headers: usize,
    others: usize,
    missing: usize,
    brought: usize,
    not_found: usize,
    refused: usize,
}

impl Tally {
    /// What the playlist left out, each as a phrase, in the order a row says them.
    fn left(&self) -> Vec<String> {
        const KEPT: &str = ", so a placeholder keeps its place";
        [
            (self.headers, "header", " with no name".to_owned()),
            (self.others, "media or other cue", String::new()),
            (self.missing, "song", format!(" not brought over{KEPT}")),
            (
                self.not_found,
                "media file",
                format!(" not found on {THIS_COMPUTER}{KEPT}"),
            ),
            (
                self.refused,
                "media file",
                format!(" Media couldn't take{KEPT}"),
            ),
        ]
        .into_iter()
        .filter(|(count, _, _)| *count > 0)
        .map(|(count, noun, rest)| super::counted(count, noun, &rest, &[]))
        .collect()
    }
}

fn placeholder(name: &str, file: &str) -> Option<Label> {
    [name.trim(), file.trim()]
        .into_iter()
        .find_map(|title| Label::try_from(title.to_owned()).ok())
}
