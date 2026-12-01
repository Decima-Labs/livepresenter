//! The stored macros, kept in their own file in the home.

use livepresenter_api::library::MacroId;
use livepresenter_api::macros::{MACROS_MAX, Macro};

use crate::shelf::{Shelf, Shelved};

pub type Macros = Shelf<Macro>;

impl Shelved for Macro {
    type Id = MacroId;
    const NOUN: &'static str = "macro";
    const KEY: &'static str = "macros";
    const MAX: usize = MACROS_MAX;

    fn id(&self) -> MacroId {
        self.id.clone()
    }
}
