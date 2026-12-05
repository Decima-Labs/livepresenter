//! The church's own looks, kept in their own file in the home.

use livepresenter_api::library::LookId;
use livepresenter_api::screen_looks::{SCREEN_LOOKS_MAX, ScreenLook};

use crate::shelf::{Shelf, Shelved};

pub type ScreenLooks = Shelf<ScreenLook>;

impl Shelved for ScreenLook {
    type Id = LookId;
    const NOUN: &'static str = "look";
    const KEY: &'static str = "looks";
    const MAX: usize = SCREEN_LOOKS_MAX;

    fn id(&self) -> LookId {
        self.id.clone()
    }
}
