//! Videos, images and presentations. Empty until the media lane lands its store; the routes, the
//! cue path and the operator app already work against it.

use livepresenter_api::library::{MediaId, MediaList, Slide};

#[derive(Debug, Default)]
pub struct Media {
    media: MediaList,
}

impl Media {
    pub fn list(&self) -> MediaList {
        self.media.clone()
    }

    /// The item's slides, or None when the library has no such item.
    pub fn slides(&self, id: &MediaId) -> Option<Vec<Slide>> {
        self.media
            .media
            .iter()
            .any(|item| &item.id == id)
            .then(Vec::new)
    }
}
