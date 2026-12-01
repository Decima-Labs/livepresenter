//! The Bible translations. Empty until the Bibles lane lands its store; the routes, the cue path
//! and the operator app already work against it.

use livepresenter_api::library::{BibleId, BibleList, Passage, Slide};

#[derive(Debug, Default)]
pub struct Bibles {
    bibles: BibleList,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Missing {
    Bible,
    Passage,
}

impl Bibles {
    pub fn list(&self) -> BibleList {
        self.bibles.clone()
    }

    pub fn slides(&self, id: &BibleId, _passage: &Passage) -> Result<Vec<Slide>, Missing> {
        if self.bibles.bibles.iter().any(|bible| &bible.id == id) {
            Err(Missing::Passage)
        } else {
            Err(Missing::Bible)
        }
    }
}
