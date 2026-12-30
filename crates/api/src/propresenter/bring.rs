//! Brings a `ProPresenter` library over in one go: every song, then the playlists, whose songs
//! point at the songs just brought. What each song left out is said beside it. The library is
//! either the workspace `ProPresenter` keeps in Application Support or a folder of files.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::io::{Read, Seek};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};

use serde::Serialize;
use sha2::{Digest, Sha256};

use super::design::Onto;
use super::playlists::{ProItem, ProPlaylist, is_media, playlists};
use super::workspace::{self, Workspace};
use super::{
    PRO_FILE_MAX_BYTES, Presentation, ProError, ProImport, ProRead, design, media_in, read_finding,
};
use crate::client::{Client, ClientError};
use crate::library::{
    AdvanceSeconds, Cue, LIBRARY_ID_MAX_CHARS, Label, MediaId, Playlist, PlaylistId, SongId,
};
use crate::playlists::PLAYLIST_ITEMS_MAX;
use crate::songs::Song;
use crate::songselect::{hashed, slug};

/// A church's library is hundreds of songs; this bounds a folder that is something else.
const FILES_MAX: usize = 5000;
const ENTRIES_MAX: usize = 50_000;
const DEPTH_MAX: usize = 8;

/// One cue of a presentation with no words, or of a playlist: its name, the file it puts up and
/// how long before it moves on by itself, and where to.
type DeckCue = (String, PathBuf, Option<(AdvanceSeconds, Onto)>);

/// Whether a file is a sound, which plays without going on the screens.
fn is_sound(path: &Path) -> bool {
    let extension = path.extension().and_then(|extension| extension.to_str());
    extension.is_some_and(|extension| {
        ["mp3", "m4a", "wav", "aiff"].contains(&extension.to_lowercase().as_str())
    })
}

/// The picture or video each cue of a presentation with no words puts up, in the order it plays
/// them, as a walk-in loop or a sermon's slides do. A cue that puts up none, or is switched off,
/// is passed over.
fn deck(bytes: &[u8]) -> Result<Vec<DeckCue>, ProError> {
    let file = Presentation::read(bytes)?;
    let on = file.switched_on();
    let shown = file.played(&file.groups).into_iter().filter(|cue| on(cue));
    let cues = shown.filter_map(|cue| {
        let look = file.looks.get(cue)?;
        let mut media = look.media.iter().filter(|media| is_media(&media.path));
        let sound = media.clone().next();
        let media = media.find(|media| !is_sound(&media.path)).or(sound)?;
        let after = look.follows.unwrap_or(file.every);
        let after = (after > 0.0).then(|| design::whole(after, 3600).max(1));
        Some((
            look.label.clone().map_or_default(String::from),
            media.path.clone(),
            after.and_then(|time| Some((AdvanceSeconds::try_from(time).ok()?, look.onto))),
        ))
    });
    Ok(cues.collect())
}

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

/// How far a bring has got through the library's songs, then its playlists, for another thread to
/// show, and that thread's request to stop.
#[derive(Debug, Default)]
pub struct Progress {
    done: AtomicUsize,
    total: AtomicUsize,
    playlists_done: AtomicUsize,
    playlists: AtomicUsize,
    stop: AtomicBool,
}

/// The songs and playlists a bring has finished, of all it found.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize)]
pub struct Songs {
    pub done: usize,
    pub total: usize,
    pub playlists_done: usize,
    /// The playlists the library holds, which come over once every song has.
    pub playlists: usize,
    /// The bring went through every song and playlist: false once it stops short, leaving the
    /// rest for another bring.
    pub whole: bool,
}

impl Progress {
    #[must_use]
    pub fn songs(&self) -> Songs {
        let read = |count: &AtomicUsize| count.load(Ordering::Relaxed);
        let (done, total) = (read(&self.done), read(&self.total));
        let (playlists_done, playlists) = (read(&self.playlists_done), read(&self.playlists));
        Songs {
            done,
            total,
            playlists_done,
            playlists,
            whole: (done, playlists_done) == (total, playlists),
        }
    }

    /// Asks the bring to stop once the song, playlist or media file under way has landed. A song
    /// or playlist still waiting for its media is left whole for another bring.
    pub fn stop(&self) {
        self.stop.store(true, Ordering::Relaxed);
    }

    fn stopped(&self) -> bool {
        self.stop.load(Ordering::Relaxed)
    }

    /// Counts the playlists to come, one in each file that can't be read.
    fn expect<'a>(&self, lists: impl Iterator<Item = &'a Result<Vec<ProPlaylist>, String>>) {
        let count = lists.map(|lists| lists.as_ref().map_or(1, Vec::len)).sum();
        self.playlists.store(count, Ordering::Relaxed);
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

/// Where `ProPresenter` 7 keeps its library on this Mac: its workspace when there is one, as
/// in every version since it stopped saving files.
#[must_use]
pub fn default_folder() -> Option<PathBuf> {
    library().or_else(|| dirs::document_dir().map(|documents| documents.join("ProPresenter")))
}

fn library() -> Option<PathBuf> {
    let folder = dirs::data_dir()?.join("RenewedVision").join("ProPresenter");
    workspace::find(&folder).map(|_| folder)
}

/// The folders `ProPresenter` 7 and 6 keep their libraries in on this Mac, those that are there.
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
/// each `.pro` file under it and each document in its `Playlists` folders. `progress` counts them
/// as they land, and once stopped the bring keeps what landed and stops there.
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
    let name = |path: &Path| Some(path.file_stem()?.to_str()?.to_owned());
    let names = found.songs.iter().filter_map(|path| name(path));
    run.names = names.map(|name| own_id("song", &name)).collect();
    progress.total.store(found.songs.len(), Ordering::Relaxed);
    let read = |path: &Path| playlists(&file_bytes(path)?).map_err(|error| error.to_string());
    let lists = found.playlists.iter();
    let lists = lists.map(|path| (relative(folder, path), read(path)));
    let lists: Vec<_> = lists.collect();
    progress.expect(lists.iter().map(|(_, lists)| lists));
    let songs = found.songs.iter();
    run.settle(songs.map(|path| (relative(folder, path), name(path), file_bytes(path))))?;
    for path in &found.songs {
        if progress.stopped() {
            return Ok(run.said);
        }
        let file = relative(folder, path);
        run.song(file, name(path), file_bytes(path));
    }
    run.shared = shared(lists.iter().filter_map(|(_, lists)| lists.as_ref().ok()));
    for (file, lists) in lists {
        run.playlists(file, lists);
    }
    run.themes_and_stage(folder, &found);
    Ok(run.said)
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
    run.media.show.clone_from(&workspace.folder);
    let names = presentations.iter().map(|song| own_id("song", song.name()));
    run.names = names.collect();
    let lists = workspace.playlists();
    run.shared = shared(lists.iter());
    progress.total.store(presentations.len(), Ordering::Relaxed);
    progress.expect(std::iter::once(&lists));
    let name = |presentation: &workspace::Presentation| Some(presentation.name().to_owned());
    let songs = presentations.iter();
    run.settle(songs.map(|song| (song.path.clone(), name(song), workspace.pro(song))))?;
    for presentation in &presentations {
        if progress.stopped() {
            return Ok(run.said);
        }
        run.song(
            presentation.path.clone(),
            name(presentation),
            workspace.pro(presentation),
        );
    }
    run.playlists("Playlists".to_owned(), lists);
    run.workspace_themes_and_stage(&workspace);
    Ok(run.said)
}

/// The id `name` spells, or one made from its hash when it has no Latin letter or digit.
fn own_id(kind: &str, name: &str) -> String {
    Some(slug(name, LIBRARY_ID_MAX_CHARS))
        .filter(|id| !id.is_empty())
        .unwrap_or_else(|| hashed(kind, name))
}

/// The ids and names something may be kept under: those of `names`, then the last one numbered.
fn spelled<T: TryFrom<String>>(kind: &str, names: [String; 2]) -> impl Iterator<Item = (T, Label)> {
    let [_, last] = names.clone();
    let room = LIBRARY_ID_MAX_CHARS - 5;
    let id: String = own_id(kind, &last).chars().take(room).collect();
    let numbered = (2..FILES_MAX).map(move |n| (format!("{id}-{n}"), format!("{last} ({n})")));
    names
        .map(|name| (own_id(kind, &name), name))
        .into_iter()
        .chain(numbered)
        .filter_map(|(id, name)| Some((T::try_from(id).ok()?, Label::try_from(name).ok()?)))
}

/// The ids and titles a song may be kept under: its own, its file's, then its library's.
fn titles(song: &Song, file: &str, library: &str) -> impl Iterator<Item = (SongId, Label)> {
    let within = format!("{} ({library})", song.title.as_str());
    std::iter::once((song.id.clone(), song.title.clone()))
        .chain(spelled("song", [file.to_owned(), within]))
}

/// How alike two songs are: the thousandths of their words that both have, whatever their case
/// and lines, or more when nothing but id and title differs.
fn alike(one: &Song, other: &Song) -> usize {
    let words = |song: &Song| -> HashSet<String> {
        let texts = song.sections.iter().map(|part| part.text.as_str());
        let words = texts.flat_map(|text| text.split(|c: char| !c.is_alphanumeric()));
        words.map(str::to_lowercase).collect()
    };
    let mut named = other.clone();
    (named.id, named.title) = (one.id.clone(), one.title.clone());
    if named == *one {
        return 1001;
    }
    let (ours, theirs) = (words(one), words(other));
    ours.intersection(&theirs).count() * 1000 / ours.union(&theirs).count().max(1)
}

/// The library folder a presentation is filed in.
pub(super) fn library_of(file: &str) -> &str {
    file.rsplit('/').nth(1).unwrap_or_default()
}

/// The ids that the names of more than one playlist spell.
fn shared<'a>(lists: impl Iterator<Item = &'a Vec<ProPlaylist>>) -> HashSet<String> {
    let mut seen = HashSet::new();
    lists
        .flatten()
        .map(|list| own_id("playlist", list.name.trim()))
        .filter(|id| !seen.insert(id.clone()))
        .collect()
}

type Files = BTreeMap<(String, String), Option<Named>>;

/// One bring under way: what the library holds, what this run brought, and each row said.
struct Run<'a> {
    client: &'a Client,
    stored: HashSet<SongId>,
    given: HashSet<SongId>,
    /// The song held already that each file brought before, by the file.
    held: HashMap<String, (SongId, Label)>,
    /// The ids the names of this library's song files spell.
    names: HashSet<String>,
    /// The songs brought, by file name and all they hold: one filed in two libraries is one song.
    same: HashMap<(String, String), (SongId, Label)>,
    /// What each presentation brought, if anything, by the lowercased library and name of the
    /// file it came from.
    by_file: Files,
    media: MediaFiles<'a>,
    /// The playlists the library held before the run and the folder each is in.
    taken: HashMap<PlaylistId, Option<Label>>,
    given_lists: HashSet<PlaylistId>,
    /// The ids that the names of more than one of this library's playlists spell.
    shared: HashSet<String>,
    said: Vec<Brought>,
    progress: &'a Progress,
}

impl<'a> Run<'a> {
    fn new(
        client: &'a Client,
        media: HashMap<String, Vec<PathBuf>>,
        progress: &'a Progress,
    ) -> Result<Self, ClientError> {
        let held = client.media()?.media;
        Ok(Self {
            client,
            progress,
            stored: client
                .songs()?
                .songs
                .into_iter()
                .map(|song| song.id)
                .collect(),
            given: HashSet::new(),
            held: HashMap::new(),
            names: HashSet::new(),
            same: HashMap::new(),
            by_file: BTreeMap::new(),
            media: MediaFiles {
                by_name: media,
                show: PathBuf::new(),
                stored: held.iter().map(|media| media.id.clone()).collect(),
                names: held.into_iter().map(|media| media.name.into()).collect(),
                brought: HashMap::new(),
                saved: HashMap::new(),
                refused: HashSet::new(),
                progress,
                cut: false,
            },
            taken: client
                .playlists()?
                .playlists
                .into_iter()
                .map(|playlist| (playlist.id, playlist.folder))
                .collect(),
            given_lists: HashSet::new(),
            shared: HashSet::new(),
            said: Vec::new(),
        })
    }

    /// Reads a song's `.pro` bytes, one with no title of its own taking `name`, the file's, with
    /// the pictures and videos that are on this Mac.
    fn read(&mut self, bytes: &[u8], name: Option<&str>) -> Result<ProRead, ProError> {
        let title = name.map(str::to_owned);
        let about = ProImport { id: None, title };
        read_finding(bytes, &about, &mut |saved| self.media.known(saved))
    }

    /// Settles which file brought each song held already, before a new song can take its id: of
    /// those spelling that id, the most like it, if they share a quarter of their words. When two
    /// are as like it as each other both come over beside it, so that neither's words are lost.
    fn settle(
        &mut self,
        files: impl Iterator<Item = (String, Option<String>, Result<Vec<u8>, String>)>,
    ) -> Result<(), ClientError> {
        let mut found = Vec::new();
        for (file, name, bytes) in files {
            if self.stored.is_empty() || self.progress.stopped() {
                return Ok(());
            }
            let Some(Ok(read)) = bytes.ok().map(|bytes| self.read(&bytes, name.as_deref())) else {
                continue;
            };
            let name = name.unwrap_or_default();
            let ids = titles(&read.song, &name, library_of(&file)).enumerate();
            let ids = ids.take_while(|(at, (id, _))| *at < 3 || self.stored.contains(id));
            for (_, (id, title)) in ids.filter(|(_, (id, _))| self.stored.contains(id)) {
                let alike = alike(&self.client.song(&id)?, &read.song);
                if alike >= 250 {
                    found.push((alike, file.clone(), id, title, read.song.sections.clone()));
                }
            }
        }
        found.sort_by_key(|(alike, ..)| std::cmp::Reverse(*alike));
        for (alike, file, id, title, sections) in found.iter().chain(&found) {
            let tied = found.iter().any(|(other, rival, theirs, _, words)| {
                let differs = words != sections && !self.held.contains_key(rival);
                differs && (other, theirs) == (alike, id)
            });
            if !tied && !self.held.contains_key(file) && self.given.insert(id.clone()) {
                self.held.insert(file.clone(), (id.clone(), title.clone()));
            }
        }
        Ok(())
    }

    /// One song's `.pro` bytes, or why there are none, from the file `file` named `name`. One
    /// with no words is the pictures and videos it plays, when it plays any.
    fn song(&mut self, file: String, name: Option<String>, bytes: Result<Vec<u8>, String>) {
        let read = bytes
            .as_ref()
            .map_err(Clone::clone)
            .and_then(|bytes| song(self, bytes, name.as_deref(), &file));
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
            Ok(Opened::NoWords(said)) => match deck(&bytes.unwrap_or_default()) {
                Ok(cues) if !cues.is_empty() => (self.deck(&cues), Some(Named::Deck(cues))),
                _ => (Err(said), None),
            },
            Err(said) => (Err(said), None),
        };
        if self.media.cut {
            return;
        }
        if let Some(name) = name {
            let at = (library_of(&file).to_lowercase(), name.to_lowercase());
            self.by_file.insert(at, named);
        }
        self.said.push(Brought::from(file, landed));
        self.progress.done.fetch_add(1, Ordering::Relaxed);
    }

    /// Sends each picture and video of a presentation with no words to Media, for the playlists
    /// that play it.
    fn deck(&mut self, cues: &[DeckCue]) -> Landed {
        let mut tally = Tally::default();
        for cue in cues {
            media_cue(self.client, &mut self.media, &mut tally, cue);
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

    /// The playlists one document or workspace holds, or why they couldn't be read, as far as the
    /// bring gets before it's stopped.
    fn playlists(&mut self, file: String, lists: Result<Vec<ProPlaylist>, String>) {
        if self.progress.stopped() {
            return;
        }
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
                self.progress.playlists_done.fetch_add(1, Ordering::Relaxed);
                return;
            }
        };
        for list in lists {
            if self.progress.stopped() {
                return;
            }
            let file = format!("{file} › {}", list.name.trim());
            let landed = playlist(self, list);
            if self.media.cut {
                return;
            }
            self.said.push(Brought::from(file, landed));
            self.progress.playlists_done.fetch_add(1, Ordering::Relaxed);
        }
    }

    fn themes_and_stage(&mut self, folder: &Path, found: &Found) {
        for path in &found.themes {
            let file = relative(folder, path);
            let name = path
                .parent()
                .and_then(Path::file_name)
                .and_then(|name| name.to_str())
                .unwrap_or("Theme");
            let landed = theme_bytes(self, name, file_bytes(path));
            self.said.push(Brought::from(file, landed));
        }
        for path in &found.stages {
            let file = relative(folder, path);
            self.stage_bytes(file, file_bytes(path));
        }
        leftover(self, "macro", &found.macros, folder);
        leftover(self, "screen setup", &found.screens, folder);
    }

    fn workspace_themes_and_stage(&mut self, workspace: &Workspace) {
        match workspace.themes() {
            Ok(themes) => {
                for (name, bytes) in themes {
                    let landed = theme_bytes(self, &name, bytes);
                    self.said
                        .push(Brought::from(format!("Themes/{name}"), landed));
                }
            }
            Err(said) => self
                .said
                .push(Brought::from("Themes".to_owned(), Err(said))),
        }
        match workspace.stages() {
            Ok(stages) => {
                for (name, bytes) in stages {
                    self.stage_bytes(format!("Stage/{name}"), bytes);
                }
            }
            Err(said) => self.said.push(Brought::from("Stage".to_owned(), Err(said))),
        }
        match workspace.leftovers() {
            Ok(lines) => {
                for (file, said) in lines {
                    self.said
                        .push(Brought::from(file, Ok(Came::with(&said, Vec::new()))));
                }
            }
            Err(said) => self
                .said
                .push(Brought::from("Library".to_owned(), Err(said))),
        }
    }

    fn stage_bytes(&mut self, file: String, bytes: Result<Vec<u8>, String>) {
        let landed = bytes.and_then(|bytes| {
            let layouts = super::read_stage_document(&bytes).map_err(|error| error.to_string())?;
            let mut said = Vec::new();
            for read in &layouts {
                said.push(store_stage(self, read)?);
            }
            Ok(Came::with(&said.join(". "), Vec::new()))
        });
        self.said.push(Brought::from(file, landed));
    }
}

fn leftover(run: &mut Run<'_>, noun: &str, paths: &[PathBuf], folder: &Path) {
    if paths.is_empty() {
        return;
    }
    let names: Vec<String> = paths.iter().map(|path| relative(folder, path)).collect();
    let shown: Vec<&str> = names.iter().map(String::as_str).collect();
    run.said.push(Brought::from(
        noun.to_owned(),
        Ok(Came::with(
            &format!(
                "Left out {}",
                super::counted(
                    names.len(),
                    noun,
                    " LivePresenter cannot bring over yet",
                    &shown
                )
            ),
            vec![super::counted(
                names.len(),
                noun,
                " LivePresenter cannot bring over yet",
                &shown,
            )],
        )),
    ));
}

fn theme_bytes(run: &mut Run<'_>, name: &str, bytes: Result<Vec<u8>, String>) -> Landed {
    let bytes = bytes?;
    if bytes.starts_with(b"PK") {
        return Err("it is a zipped theme bundle this version doesn't unpack".to_owned());
    }
    let read = super::read_theme(&bytes, name).map_err(|error| error.to_string())?;
    let held = run.client.themes().map_err(|error| error.to_string())?;
    if held.themes.iter().any(|theme| theme.id == read.theme.id) {
        return Ok(Came::already(format!(
            "{} is already in Themes, so it was left as it is",
            read.theme.name.as_str()
        )));
    }
    let theme = run
        .client
        .theme_import(&read.theme)
        .map_err(|error| error.to_string())?;
    Ok(Came::with(
        &format!("Added {} to Themes", theme.name.as_str()),
        read.left_out,
    ))
}

fn store_stage(run: &mut Run<'_>, read: &super::StageRead) -> Result<String, String> {
    let held = run
        .client
        .stage_layouts()
        .map_err(|error| error.to_string())?;
    if held
        .layouts
        .iter()
        .any(|layout| layout.id == read.layout.id)
    {
        return Ok(format!(
            "{} is already in stage layouts, so it was left as it is",
            read.layout.name.as_str()
        ));
    }
    let layout = run
        .client
        .stage_layout_add(&read.layout)
        .map_err(|error| error.to_string())?;
    let added = format!("Added {} to stage layouts", layout.name.as_str());
    Ok(if read.left_out.is_empty() {
        added
    } else {
        format!("{added}. Left out {}", read.left_out.join("; "))
    })
}

#[derive(Default)]
struct Found {
    songs: Vec<PathBuf>,
    playlists: Vec<PathBuf>,
    themes: Vec<PathBuf>,
    stages: Vec<PathBuf>,
    macros: Vec<PathBuf>,
    screens: Vec<PathBuf>,
    /// The media files under the folder by their lowercased name.
    media: HashMap<String, Vec<PathBuf>>,
}

/// Where slides and media cues find their files, and what this run has already brought.
struct MediaFiles<'a> {
    by_name: HashMap<String, Vec<PathBuf>>,
    /// The workspace's folder, where a path with no root starts.
    show: PathBuf,
    stored: HashSet<MediaId>,
    /// The names of the items in Media.
    names: HashSet<String>,
    brought: HashMap<PathBuf, MediaId>,
    /// Where each picture and video of the slides is saved.
    saved: HashMap<MediaId, PathBuf>,
    /// What a slide shows that Media couldn't take.
    refused: HashSet<MediaId>,
    progress: &'a Progress,
    /// The bring was stopped before a file went to Media, so what shows it isn't stored without it.
    cut: bool,
}

impl MediaFiles<'_> {
    /// The file a cue plays: at the path `ProPresenter` saved when it's still there, or else the
    /// file of the same name under the folder being brought, as when the library moved Macs: of
    /// several, the one whose folders are most like those of the path saved.
    fn find(&self, saved: &Path) -> Option<PathBuf> {
        let here = |path: &Path| {
            std::fs::symlink_metadata(path)
                .is_ok_and(|meta| meta.is_file() && why_unreadable(bsd_flags(&meta)).is_none())
        };
        let shown = self.show.join(saved);
        if shown.is_absolute() && here(&shown) {
            return Some(shown);
        }
        let name = saved.file_name()?.to_str()?.to_lowercase();
        let alike = |path: &&PathBuf| {
            let pairs = path.components().rev().zip(saved.components().rev());
            pairs.take_while(|(one, other)| one == other).count()
        };
        let files = self.by_name.get(&name)?.iter();
        files.filter(|path| here(path)).max_by_key(alike).cloned()
    }

    /// The library's id for the cue's file, sending it to Media the first time a `client` is given.
    /// The id is made from what the file holds, so another file of the same name is never taken for it.
    fn bring(&mut self, client: Option<&Client>, saved: &Path) -> Result<MediaId, Missing> {
        let path = self.find(saved).ok_or(Missing::NotFound)?;
        let brought = self.brought.get(&path);
        if let Some(id) = brought.filter(|id| client.is_none() || self.stored.contains(*id)) {
            return Ok(id.clone());
        }
        if client.is_some() && self.progress.stopped() {
            self.cut = true;
            return Err(Missing::Refused);
        }
        let stem = path.file_stem().and_then(|stem| stem.to_str());
        let stem = stem.ok_or(Missing::Refused)?.trim();
        let mut file = std::fs::File::open(&path).map_err(|_| Missing::Refused)?;
        let holds = holds(&mut file).map_err(|_| Missing::Refused)?;
        let id = slug(stem, LIBRARY_ID_MAX_CHARS - holds.len() - 1);
        let id = if id.is_empty() { "media" } else { &id };
        let id = MediaId::try_from(format!("{id}-{holds}")).map_err(|_| Missing::Refused)?;
        if let Some(client) = client
            && !self.stored.contains(&id)
        {
            let folder = path.parent().and_then(Path::file_name).unwrap_or_default();
            let within = format!("{stem} ({})", folder.to_string_lossy());
            let (_, name) = spelled::<MediaId>("media", [stem.to_owned(), within])
                .find(|(_, name)| !self.names.contains(name.as_str()))
                .ok_or(Missing::Refused)?;
            client
                .media_import(&id, &name, file)
                .map_err(|_| Missing::Refused)?;
            self.stored.insert(id.clone());
            self.names.insert(name.into());
        }
        self.brought.insert(path, id.clone());
        Ok(id)
    }

    /// The id a slide's picture or video has or will have in Media, unless Media couldn't take it.
    fn known(&mut self, saved: &Path) -> Option<MediaId> {
        let id = self.bring(None, saved).ok()?;
        self.saved.insert(id.clone(), saved.to_path_buf());
        (!self.refused.contains(&id)).then_some(id)
    }

    /// Whether Media couldn't take a slide's picture or video, sending it there.
    fn refuses(&mut self, client: &Client, id: &MediaId) -> bool {
        let saved = self.saved.get(id).cloned().unwrap_or_default();
        self.bring(Some(client), &saved).is_err()
    }
}

/// The start of a hash of all a file holds, leaving it to be read from its start again.
fn holds(file: &mut std::fs::File) -> std::io::Result<String> {
    let mut hash = Sha256::new();
    let mut chunk = vec![0; 1 << 20];
    loop {
        match file.read(&mut chunk)? {
            0 => break,
            read => hash.update(chunk.get(..read).unwrap_or_default()),
        }
    }
    file.rewind()?;
    let hash = hash.finalize();
    let start = hash.first_chunk().copied().unwrap_or_default();
    Ok(format!("{:016x}", u64::from_be_bytes(start)))
}

enum Missing {
    NotFound,
    Refused,
}

/// Why a song or playlist still waiting for its media when the bring stopped has no row.
const CUT: &str = "the bring stopped before all it shows was in Media";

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
                Some("protheme") => found.themes.push(path),
                None if in_playlists => found.playlists.push(path),
                None if name == "Theme" => found.themes.push(path),
                None if name == "Stage" => found.stages.push(path),
                None if name == "Macros"
                    || path.components().any(|part| part.as_os_str() == "Macros") =>
                {
                    found.macros.push(path);
                }
                None if name == "Workspace" || name == "Screens" => found.screens.push(path),
                _ if is_media(&path) => {
                    let same_name = found.media.entry(name.to_lowercase()).or_default();
                    same_name.push(path);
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

/// Imports one song's `.pro` bytes unless the library holds it, giving the id it is kept under. A
/// song whose title is another file's name or another song's takes the name of its own `file`. The
/// pictures and videos it shows go to Media first, and it comes over without any Media can't take.
fn song(run: &mut Run<'_>, bytes: &[u8], name: Option<&str>, file: &str) -> Result<Opened, String> {
    let mut read = match run.read(bytes, name) {
        Ok(read) => read,
        Err(error @ ProError::NoWords) => return Ok(Opened::NoWords(error.to_string())),
        Err(error) => return Err(error.to_string()),
    };
    let titled = name;
    let name = name.unwrap_or_default();
    let whole = serde_json::to_string(&read.song).map_err(|error| error.to_string())?;
    let same = (name.to_lowercase(), whole);
    let own = own_id("song", name);
    let held = run.same.get(&same).or_else(|| run.held.get(file)).cloned();
    let already = held.is_some();
    let free = |id: &SongId| {
        let spelled = String::from(id.clone());
        !run.stored.contains(id) && (spelled == own || !run.names.contains(&spelled))
    };
    let mut ids = titles(&read.song, name, library_of(file));
    let new = || ids.find(|(id, _)| free(id) && run.given.insert(id.clone()));
    let kept = held.or_else(new).ok_or("too many songs have its title")?;
    drop(ids);
    (read.song.id, read.song.title) = kept.clone();
    run.same.insert(same, kept.clone());
    let title = read.song.title.as_str().to_owned();
    let from_file = FromFile {
        song: read.song.id.clone(),
        arrangements: read.arrangements,
    };
    if already {
        return Ok(Opened::Song(
            from_file,
            Came::already(format!(
                "{title} is already in Songs, so it was left as it is"
            )),
        ));
    }
    let mut shown: HashSet<MediaId> = media_in(&read.song).into_iter().cloned().collect();
    shown.retain(|id| run.media.refuses(run.client, id));
    if run.media.cut {
        return Err(CUT.to_owned());
    }
    if !shown.is_empty() {
        run.media.refused.extend(shown);
        read = run.read(bytes, titled).map_err(|error| error.to_string())?;
        (read.song.id, read.song.title) = kept;
    }
    let song = run.client.song_add(&read.song);
    let song = song.map_err(|error| error.to_string())?;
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

/// What was brought from the presentation `file` in `library`, or in any library when that one
/// has none.
fn filed<'a>(files: &'a Files, library: &str, file: &str) -> Option<&'a Named> {
    let at = (library.to_lowercase(), file.to_lowercase());
    let mut brought = files.iter().filter(|(_, named)| named.is_some());
    let same_name = || Some(brought.find(|((_, name), _)| *name == at.1)?.1);
    files.get(&at).or_else(same_name)?.as_ref()
}

/// Stores one playlist under an id made from its name, and its folder's when this library has
/// another of that name, each presentation pointing at the song brought from its file, or a
/// placeholder holding its place when there is none. One with a name of its own is found again
/// whatever folder it was filed in since.
fn playlist(run: &mut Run<'_>, list: ProPlaylist) -> Landed {
    let client = run.client;
    let media = &mut run.media;
    let Ok(name) = Label::try_from(list.name.trim().to_owned()) else {
        return Err("its name can't be a playlist's name".to_owned());
    };
    let folder = list
        .folder
        .and_then(|folder| Label::try_from(folder.trim().to_owned()).ok());
    let within = folder.as_ref().map_or("Playlist", Label::as_str);
    let plain = name.as_str();
    let names = [plain.to_owned(), format!("{within} {plain}")];
    let alone = !run.shared.contains(&own_id("playlist", plain));
    let taken = &run.taken;
    let free = |id: &PlaylistId| taken.get(id).is_none_or(|at| alone || *at == folder);
    let (id, _) = spelled("playlist", names)
        .find(|(id, _)| free(id) && run.given_lists.insert(id.clone()))
        .ok_or("its name makes no playlist id")?;
    if run.taken.contains_key(&id) {
        return Ok(Came::already(format!(
            "{} is already in Playlists, so it was left as it is",
            name.as_str()
        )));
    }
    let mut tally = Tally::default();
    let mut items = Vec::new();
    let played = |item: &&ProItem| !matches!(item, ProItem::Header { .. });
    let alone = list.items.iter().filter(played).count() == 1;
    for item in list.items {
        match item {
            ProItem::Presentation {
                name,
                library,
                file,
                arrangement,
            } => {
                let brought = filed(&run.by_file, &library, &file);
                match brought {
                    Some(Named::Deck(cues)) => {
                        deck_items(client, media, &mut tally, &mut items, cues, alone);
                    }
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
                items.extend(media_cue(client, media, &mut tally, &(name, file, None)));
            }
            ProItem::Header { name, color } => items.extend(header(&name, color, &mut tally)),
            ProItem::Other { .. } => tally.others += 1,
        }
    }
    if media.cut {
        return Err(CUT.to_owned());
    }
    tally.past += items.split_off(items.len().min(PLAYLIST_ITEMS_MAX)).len();
    let count = items.len();
    let stored = Playlist {
        id: id.clone(),
        name,
        items,
        folder,
    };
    match client.playlist_create(&stored) {
        Ok(playlist) => {
            let items = super::counted(count, "item", "", &[]);
            let media = match tally.brought {
                0 => String::new(),
                cues => format!(", {} in Media", super::counted(cues, "media cue", "", &[])),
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

/// Adds a presentation's pictures and videos to a playlist's `items`, as many as there is room
/// for, none leaving the presentation by itself. A timed item goes on to the playlist's next, or
/// from its last round to its first, so one that would put up the song after a walk-in loop
/// stays up instead. A loop `alone` in its playlist goes round.
fn deck_items(
    client: &Client,
    media: &mut MediaFiles<'_>,
    tally: &mut Tally,
    items: &mut Vec<Cue>,
    cues: &[DeckCue],
    alone: bool,
) {
    let mut deck = Vec::new();
    for cue in cues {
        if let Some(item) = media_cue(client, media, tally, cue) {
            deck.push((item, cue));
        }
    }
    let room = PLAYLIST_ITEMS_MAX.saturating_sub(items.len());
    tally.past += deck.split_off(deck.len().min(room)).len();
    let last = deck
        .iter()
        .rposition(|(item, (_, file, _))| matches!(item, Cue::Media { .. }) && !is_sound(file));
    for (at, (mut item, (_, _, timed))) in deck.into_iter().enumerate() {
        let last = last == Some(at);
        let (stays, left) = match timed {
            Some((_, Onto::First)) => (!(alone && last), &mut tally.loops),
            Some((_, Onto::Another)) => (true, &mut tally.leaps),
            Some((_, Onto::Next)) | None => (last, &mut tally.leaps),
        };
        if let Cue::Media { advance_s, .. } = &mut item
            && stays
            && advance_s.take().is_some()
        {
            *left += 1;
        }
        items.push(item);
    }
}

/// A media cue as a media item when its file is found and Media takes it, or else a placeholder
/// named after the cue, counted either way; with no name for one, counted as left out.
fn media_cue(
    client: &Client,
    media: &mut MediaFiles<'_>,
    tally: &mut Tally,
    (name, file, timed): &DeckCue,
) -> Option<Cue> {
    match media.bring(Some(client), file) {
        Ok(id) => {
            tally.brought += 1;
            Some(Cue::Media {
                media: id,
                transition: None,
                r#macro: None,
                advance_s: timed.map(|(time, _)| time),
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
    /// Timed pictures that would go back to their presentation's first, which stay up instead.
    loops: usize,
    /// Timed pictures that would go anywhere else but their presentation's next, which stay up.
    leaps: usize,
    past: usize,
}

impl Tally {
    /// What the playlist left out, each as a phrase, in the order a row says them.
    fn left(&self) -> Vec<String> {
        const KEPT: &str = ", so a placeholder keeps its place";
        const STAYS: &str = "so the picture before it stays up until someone moves on";
        [
            (self.headers, "header", " with no name".to_owned()),
            (self.others, "media or other cue", String::new()),
            (self.missing, "song", format!(" not brought over{KEPT}")),
            (
                self.not_found,
                "media file",
                format!(" not found on this Mac{KEPT}"),
            ),
            (
                self.refused,
                "media file",
                format!(" Media couldn't take{KEPT}"),
            ),
            (
                self.loops,
                "loop",
                format!(" back to a presentation's first picture, {STAYS}"),
            ),
            (
                self.leaps,
                "timed move",
                format!(" past a presentation's last picture or out of its order, {STAYS}"),
            ),
            (
                self.past,
                "item",
                format!(" past the {PLAYLIST_ITEMS_MAX} a playlist holds"),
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
