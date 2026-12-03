//! Props: a picture from Media, such as the church's logo, shown above the slides on each screen
//! whose look includes props, until taken down. A picture with clear parts lets the slide show
//! through them, so a logo in one corner sits over every slide that follows.

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

use crate::command::{Operation, Scope};
use crate::library::MediaId;

/// Puts a picture from Media above the slides, in place of any prop already up.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShowProp {
    /// A picture in Media; see `GET /v1/library/media`.
    pub media: MediaId,
}

/// Takes the prop down, leaving the slides under it.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ClearProp {}

/// The prop above the slides.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShownProp {
    pub media: MediaId,
}

pub const SHOW_PROP: Operation = Operation {
    id: "live_show_prop",
    path: "/v1/live/show-prop",
    scope: Scope::LiveControl,
    cli: "prop show",
    summary: "Put a picture from Media, such as a logo, above the slides on each screen whose look shows props",
};

pub const CLEAR_PROP: Operation = Operation {
    id: "live_clear_prop",
    path: "/v1/live/clear-prop",
    scope: Scope::LiveControl,
    cli: "prop clear",
    summary: "Take the prop down, leaving the slides under it",
};
