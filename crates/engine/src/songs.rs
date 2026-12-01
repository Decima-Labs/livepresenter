//! The song library, kept in the home's songs file, and the playlists.

use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};

use anyhow::{Context, Result, bail};
use livepresenter_api::library::{PlaylistList, Slide, SongId, SongList};
use livepresenter_api::songs::{SONGS_MAX, Song};
use livepresenter_api::{SlideText, ThemeId};
use serde::{Deserialize, Serialize};

use crate::home::{parse_own_file, replace_own_file};
use crate::tokens::{STORE_MAX_BYTES, digest_bytes, read_if_present};

const LYRICS_THEME: &str = "lyrics";

#[derive(Debug)]
pub struct Songs {
    path: PathBuf,
    lyrics: ThemeId,
    store: Mutex<Store>,
    playlists: PlaylistList,
}

#[derive(Debug, Clone)]
struct Store {
    songs: BTreeMap<SongId, Song>,
    on_disk: Option<String>,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct SongsFile {
    songs: Vec<Song>,
}

#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error("a song called {0} is already in the library; update it, or delete it first")]
    Exists(String),
    #[error("no song is called {0}; see livepresenter song list")]
    Unknown(String),
    #[error(
        "the library already holds {SONGS_MAX} songs or {} MiB of them; delete one first",
        STORE_MAX_BYTES / 1024 / 1024
    )]
    Full,
    #[error(transparent)]
    Save(anyhow::Error),
}

impl Songs {
    /// # Errors
    /// The songs file can't be read, or isn't one this engine wrote.
    pub fn open(path: PathBuf) -> Result<Self> {
        let move_aside = || {
            format!(
                "{} isn't a valid songs file; move it aside to start with an empty song library",
                path.display()
            )
        };
        let on_disk = read_if_present(&path).with_context(move_aside)?;
        let songs = match &on_disk {
            Some(bytes) => load(bytes).with_context(move_aside)?,
            None => BTreeMap::new(),
        };
        Ok(Self {
            path,
            lyrics: ThemeId::try_from(LYRICS_THEME.to_owned())?,
            store: Mutex::new(Store {
                songs,
                on_disk: on_disk.as_deref().map(digest_bytes),
            }),
            playlists: PlaylistList::default(),
        })
    }

    pub fn list(&self) -> SongList {
        SongList {
            songs: self.lock().songs.values().map(Song::summary).collect(),
        }
    }

    pub fn find(&self, id: &SongId) -> Option<Song> {
        self.lock().songs.get(id).cloned()
    }

    pub fn add(&self, song: Song) -> Result<Song, StoreError> {
        let mut store = self.lock();
        if store.songs.contains_key(&song.id) {
            return Err(StoreError::Exists(song.id.to_string()));
        }
        if store.songs.len() >= SONGS_MAX {
            return Err(StoreError::Full);
        }
        let mut next = store.clone();
        next.songs.insert(song.id.clone(), song.clone());
        self.save(&mut next)?;
        *store = next;
        Ok(song)
    }

    pub fn update(&self, song: Song) -> Result<Song, StoreError> {
        let mut store = self.lock();
        if !store.songs.contains_key(&song.id) {
            return Err(StoreError::Unknown(song.id.to_string()));
        }
        let mut next = store.clone();
        next.songs.insert(song.id.clone(), song.clone());
        self.save(&mut next)?;
        *store = next;
        Ok(song)
    }

    pub fn delete(&self, id: &SongId) -> Result<Song, StoreError> {
        let mut store = self.lock();
        let mut next = store.clone();
        let Some(deleted) = next.songs.remove(id) else {
            return Err(StoreError::Unknown(id.to_string()));
        };
        self.save(&mut next)?;
        *store = next;
        Ok(deleted)
    }

    pub fn playlists(&self) -> PlaylistList {
        self.playlists.clone()
    }

    /// The song's slides in the order it is sung, or None when the library has no such song.
    pub fn slides(&self, id: &SongId) -> Option<Vec<Slide>> {
        let song = self.find(id)?;
        let theme = song.theme.clone().unwrap_or_else(|| self.lyrics.clone());
        Some(
            song.sung()
                .flat_map(livepresenter_api::songs::Section::slides)
                .filter_map(|words| SlideText::try_from(words.to_owned()).ok())
                .map(|text| Slide::Text {
                    text,
                    theme: theme.clone(),
                })
                .collect(),
        )
    }

    fn save(&self, store: &mut Store) -> Result<(), StoreError> {
        let bytes = serde_json::to_vec_pretty(&SongsFile {
            songs: store.songs.values().cloned().collect(),
        })
        .map_err(|error| StoreError::Save(error.into()))?;
        if bytes.len() as u64 > STORE_MAX_BYTES {
            return Err(StoreError::Full);
        }
        store.on_disk = Some(
            replace_own_file(&self.path, store.on_disk.as_deref(), &bytes)
                .map_err(StoreError::Save)?,
        );
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, Store> {
        self.store.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn load(bytes: &[u8]) -> Result<BTreeMap<SongId, Song>> {
    let file: SongsFile = parse_own_file(bytes)?;
    if file.songs.len() > SONGS_MAX {
        bail!(
            "it holds {} songs; an engine keeps at most {SONGS_MAX}",
            file.songs.len()
        );
    }
    let mut songs = BTreeMap::new();
    for song in file.songs {
        let id = song.id.clone();
        if songs.insert(id.clone(), song).is_some() {
            bail!("the id {id} appears twice");
        }
    }
    Ok(songs)
}
