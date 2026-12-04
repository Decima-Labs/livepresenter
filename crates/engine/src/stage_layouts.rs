//! The stored stage layouts, kept in their own file in the home.

use livepresenter_api::library::StageLayoutId;
use livepresenter_api::stage_layouts::{STAGE_LAYOUTS_MAX, StageLayout};

use crate::shelf::{Shelf, Shelved};

pub type StageLayouts = Shelf<StageLayout>;

impl Shelved for StageLayout {
    type Id = StageLayoutId;
    const NOUN: &'static str = "stage layout";
    const KEY: &'static str = "layouts";
    const MAX: usize = STAGE_LAYOUTS_MAX;

    fn id(&self) -> StageLayoutId {
        self.id.clone()
    }
}
