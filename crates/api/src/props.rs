//! Props: a picture from Media, such as the church's logo, shown above the slides on each screen
//! whose look includes props, until taken down. A picture with clear parts lets the slide show
//! through them, so a logo in one corner sits over every slide that follows. Several can be up at
//! once, each in its own place and with its own transition.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};

use crate::command::{Operation, Scope};
use crate::library::MediaId;
use crate::screens::Transition;

/// How many props can be up at once; a show beyond this is refused.
pub const PROPS_MAX: usize = 8;

/// Puts a picture from Media above the slides, on top of the props already up; showing one that
/// is already up moves it, or changes its transition, where it is.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShowProp {
    /// A picture in Media; see `GET /v1/library/media`.
    pub media: MediaId,
    /// A corner to set the picture in, such as a logo bug; without it the picture fills the screen.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub place: Option<PropPlace>,
    /// How this prop comes up and goes down; without it, each screen's own transition. A cut
    /// pops it and a wipe uncovers it from the left; any other kind dissolves.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub transition: Option<Transition>,
}

/// Where a prop smaller than the screen sits: in a corner, inset from its edges.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PropPlace {
    pub corner: Corner,
    #[serde(default)]
    pub width: PropWidth,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Corner {
    TopLeft,
    TopRight,
    BottomLeft,
    BottomRight,
}

/// The narrowest corner prop, as a percentage of the screen's width, that still reads as a logo.
pub const PROP_WIDTH_MIN: u8 = 5;
/// The widest, so a corner prop never covers the middle of the screen.
pub const PROP_WIDTH_MAX: u8 = 50;
/// A logo bug this wide sits clear of lyrics yet reads from the back of the room.
const PROP_WIDTH_DEFAULT: u8 = 12;

/// How wide a corner prop is, as a percentage of the screen's width, 5 to 50; its height keeps
/// the picture's shape.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u8", into = "u8")]
pub struct PropWidth(u8);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("a corner prop is 5 to 50 percent of the screen's width")]
pub struct PropWidthError;

impl PropWidth {
    #[must_use]
    pub fn get(self) -> u8 {
        self.0
    }
}

impl Default for PropWidth {
    fn default() -> Self {
        Self(PROP_WIDTH_DEFAULT)
    }
}

impl TryFrom<u8> for PropWidth {
    type Error = PropWidthError;

    fn try_from(percent: u8) -> Result<Self, PropWidthError> {
        if (PROP_WIDTH_MIN..=PROP_WIDTH_MAX).contains(&percent) {
            Ok(Self(percent))
        } else {
            Err(PropWidthError)
        }
    }
}

impl From<PropWidth> for u8 {
    fn from(width: PropWidth) -> Self {
        width.0
    }
}

impl JsonSchema for PropWidth {
    fn schema_name() -> Cow<'static, str> {
        "PropWidth".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": PROP_WIDTH_MIN,
            "maximum": PROP_WIDTH_MAX,
            "default": PROP_WIDTH_DEFAULT,
        })
    }
}

/// Takes one prop down in its own transition, or every prop when no media is given, leaving the
/// slides under them.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ClearProp {
    /// The prop to take down; it must be up.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub media: Option<MediaId>,
}

/// A prop above the slides.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShownProp {
    pub media: MediaId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub place: Option<PropPlace>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub transition: Option<Transition>,
}

pub const SHOW_PROP: Operation = Operation {
    id: "live_show_prop",
    path: "/v1/live/show-prop",
    scope: Scope::LiveControl,
    cli: "prop show",
    summary: "Put a picture from Media, such as a logo, above the slides and any props up, on each screen whose look shows props",
};

pub const CLEAR_PROP: Operation = Operation {
    id: "live_clear_prop",
    path: "/v1/live/clear-prop",
    scope: Scope::LiveControl,
    cli: "prop clear",
    summary: "Take one prop down, or all of them, leaving the slides under them",
};
