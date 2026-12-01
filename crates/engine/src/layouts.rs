//! The stored layouts, kept in their own file in the home.

use livepresenter_api::layouts::{LAYOUTS_MAX, Layout};
use livepresenter_api::library::LayoutId;

use crate::shelf::{Shelf, Shelved};

pub type Layouts = Shelf<Layout>;

impl Shelved for Layout {
    type Id = LayoutId;
    const NOUN: &'static str = "layout";
    const KEY: &'static str = "layouts";
    const MAX: usize = LAYOUTS_MAX;

    fn id(&self) -> LayoutId {
        self.id.clone()
    }
}
