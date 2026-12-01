//! The song library, kept in the home's songs file, and the playlists.

use std::path::Path;

use anyhow::Result;
use livepresenter_api::library::{PlaylistList, Slide, SongId, SongList};
use livepresenter_api::songs::{SONGS_MAX, Song};
use livepresenter_api::{SlideText, ThemeId, home};

use crate::shelf::{Shelf, Shelved, StoreError};

const LYRICS_THEME: &str = "lyrics";

#[derive(Debug)]
pub struct Songs {
    lyrics: ThemeId,
    library: Shelf<Song>,
    playlists: PlaylistList,
}

impl Shelved for Song {
    type Id = SongId;
    const NOUN: &'static str = "song";
    const KEY: &'static str = "songs";
    const MAX: usize = SONGS_MAX;

    fn id(&self) -> &SongId {
        &self.id
    }
}

impl Songs {
    /// # Errors
    /// The songs or playlists file can't be read, or isn't one this engine wrote.
    pub fn open(home: &Path) -> Result<Self> {
        Ok(Self {
            lyrics: ThemeId::try_from(LYRICS_THEME.to_owned())?,
            library: Shelf::open(home.join(home::SONGS_FILE))?,
            playlists: PlaylistList::default(),
        })
    }

    pub fn list(&self) -> SongList {
        SongList {
            songs: self.library.all().iter().map(Song::summary).collect(),
        }
    }

    pub fn find(&self, id: &SongId) -> Option<Song> {
        self.library.find(id)
    }

    pub fn add(&self, song: Song) -> Result<Song, StoreError> {
        self.library.add(song)
    }

    pub fn update(&self, song: Song) -> Result<Song, StoreError> {
        self.library.update(song)
    }

    pub fn delete(&self, id: &SongId) -> Result<Song, StoreError> {
        self.library.delete(id)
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

    pub fn playlists(&self) -> PlaylistList {
        self.playlists.clone()
    }
}
