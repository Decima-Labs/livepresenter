//! Lower thirds: a name over a second line, such as "Pastor Dan Smith" over "Lead Pastor", a
//! sermon point or a scripture reference, set in a band low on the stream while the room's screen
//! stays clean, unless the operator puts it on both. It goes when cleared or after the seconds asked.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};

use crate::command::{Operation, Scope};
use crate::library::Label;

/// The most people kept on the quick list.
pub const PEOPLE_MAX: usize = 100;
/// The longest a lower third may wait before it hides itself: five minutes.
pub const HIDE_AFTER_MAX_S: u16 = 300;

/// Someone kept on the quick list, such as a pastor and their role.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Person {
    pub name: Label,
    /// The line under the name, such as "Lead Pastor".
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub second: Option<Label>,
}

/// Which screens a lower third goes on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum LowerThirdOn {
    /// The stream screen and the Words Overlay; the room's screen stays clean.
    #[default]
    Stream,
    /// The stream and the room's screen.
    StreamAndAudience,
}

impl LowerThirdOn {
    #[must_use]
    pub fn is_stream(&self) -> bool {
        *self == Self::Stream
    }
}

/// Seconds a lower third stays up before it hides itself, 1 to 300.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct HideAfter(u16);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("a lower third hides itself after 1 to {HIDE_AFTER_MAX_S} seconds")]
pub struct HideAfterError;

impl HideAfter {
    #[must_use]
    pub fn seconds(self) -> u16 {
        self.0
    }
}

impl TryFrom<u16> for HideAfter {
    type Error = HideAfterError;

    fn try_from(seconds: u16) -> Result<Self, HideAfterError> {
        if (1..=HIDE_AFTER_MAX_S).contains(&seconds) {
            Ok(Self(seconds))
        } else {
            Err(HideAfterError)
        }
    }
}

impl From<HideAfter> for u16 {
    fn from(after: HideAfter) -> Self {
        after.0
    }
}

impl JsonSchema for HideAfter {
    fn schema_name() -> Cow<'static, str> {
        "HideAfter".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": 1,
            "maximum": HIDE_AFTER_MAX_S,
            "description": "Seconds the lower third stays up before it hides itself",
        })
    }
}

/// Puts a lower third up, in place of any already up; the state carries the one up the same way.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShowLowerThird {
    pub name: Label,
    /// The line under the name, such as a role, a sermon point's detail or a reference.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub second: Option<Label>,
    #[serde(default, skip_serializing_if = "LowerThirdOn::is_stream")]
    pub on: LowerThirdOn,
    /// Left out, it stays up until cleared.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hide_after_s: Option<HideAfter>,
}

/// Takes the lower third down.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ClearLowerThird {}

pub const SHOW_LOWER_THIRD: Operation = Operation {
    id: "live_show_lower_third",
    path: "/v1/live/show-lower-third",
    scope: Scope::LiveControl,
    cli: "lower-third show",
    summary: "Put a name over a second line low on the stream, or on the stream and the audience screen, for a while or until cleared",
};

pub const CLEAR_LOWER_THIRD: Operation = Operation {
    id: "live_clear_lower_third",
    path: "/v1/live/clear-lower-third",
    scope: Scope::LiveControl,
    cli: "lower-third clear",
    summary: "Take the lower third down",
};
