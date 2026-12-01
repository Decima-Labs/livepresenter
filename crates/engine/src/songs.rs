//! The song library and playlists. Empty until the songs lane lands its store; the routes, the
//! cue path and the operator app already work against it.

use livepresenter_api::library::{PlaylistList, Slide, SongId, SongList};

#[derive(Debug, Default)]
pub struct Songs {
    songs: SongList,
    playlists: PlaylistList,
}

impl Songs {
    pub fn list(&self) -> SongList {
        self.songs.clone()
    }

    pub fn playlists(&self) -> PlaylistList {
        self.playlists.clone()
    }

    /// The song's slides, or None when the library has no such song.
    pub fn slides(&self, id: &SongId) -> Option<Vec<Slide>> {
        self.songs
            .songs
            .iter()
            .any(|song| &song.id == id)
            .then(Vec::new)
    }
}
