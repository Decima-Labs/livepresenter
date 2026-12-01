use schemars::{JsonSchema, Schema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use strum::{EnumDiscriminants, EnumIter, IntoEnumIterator};

use crate::SlideText;
use crate::library::Cue;
use crate::theme::ThemeId;

#[derive(
    Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, JsonSchema,
)]
pub enum Scope {
    #[serde(rename = "library:read")]
    LibraryRead,
    #[serde(rename = "library:write")]
    LibraryWrite,
    #[serde(rename = "live:view")]
    LiveView,
    #[serde(rename = "live:cue")]
    LiveCue,
    #[serde(rename = "live:control")]
    LiveControl,
    #[serde(rename = "outputs:admin")]
    OutputsAdmin,
    #[serde(rename = "admin")]
    Admin,
}

impl Scope {
    #[must_use]
    pub fn agents_need_arm(self) -> bool {
        match self {
            Self::LiveControl => true,
            Self::LibraryRead
            | Self::LibraryWrite
            | Self::LiveView
            | Self::LiveCue
            | Self::OutputsAdmin
            | Self::Admin => false,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema, EnumDiscriminants)]
#[strum_discriminants(name(Area), derive(EnumIter))]
#[serde(tag = "area", rename_all = "snake_case")]
pub enum Command {
    Live(LiveCmd),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema, EnumDiscriminants)]
#[strum_discriminants(name(LiveKind), derive(EnumIter))]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum LiveCmd {
    ShowText(ShowText),
    ShowCue(ShowCue),
    Clear(Clear),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShowText {
    pub text: SlideText,
    /// The theme to show the words in; the plain theme when left out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub theme: Option<ThemeId>,
}

/// Puts one slide of a song, passage or media item on the screens.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShowCue {
    pub cue: Cue,
    /// Which of the cue's slides, counting from 0; see `POST /v1/library/slides`.
    #[serde(default)]
    pub slide: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Clear {}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Live(LiveKind),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Operation {
    pub id: &'static str,
    pub path: &'static str,
    pub scope: Scope,
    pub cli: &'static str,
    pub summary: &'static str,
}

impl Command {
    #[must_use]
    pub fn kind(&self) -> Kind {
        match self {
            Self::Live(command) => Kind::Live(command.into()),
        }
    }

    #[must_use]
    pub fn required_scope(&self) -> Scope {
        self.kind().operation().scope
    }
}

impl Kind {
    #[must_use]
    pub fn all() -> Vec<Self> {
        Area::iter()
            .flat_map(|area| match area {
                Area::Live => LiveKind::iter().map(Self::Live).collect::<Vec<_>>(),
            })
            .collect()
    }

    #[must_use]
    pub fn operation(self) -> Operation {
        match self {
            Self::Live(LiveKind::ShowText) => Operation {
                id: "live_show_text",
                path: "/v1/live/show-text",
                scope: Scope::LiveControl,
                cli: "live show",
                summary: "Put words on every audience screen",
            },
            Self::Live(LiveKind::ShowCue) => Operation {
                id: "live_show_cue",
                path: "/v1/live/show-cue",
                scope: Scope::LiveControl,
                cli: "live cue",
                summary: "Put one slide of a song, Bible passage or media item on every audience screen",
            },
            Self::Live(LiveKind::Clear) => Operation {
                id: "live_clear",
                path: "/v1/live/clear",
                scope: Scope::LiveControl,
                cli: "live clear",
                summary: "Clear the audience screens",
            },
        }
    }

    /// Parses a request body; from text, not a `serde_json::Value`, so a repeated key is refused
    /// rather than the last one silently winning.
    pub fn parse(self, body: &str) -> Result<Command, serde_json::Error> {
        Ok(match self {
            Self::Live(kind) => Command::Live(match kind {
                LiveKind::ShowText => LiveCmd::ShowText(serde_json::from_str(body)?),
                LiveKind::ShowCue => LiveCmd::ShowCue(serde_json::from_str(body)?),
                LiveKind::Clear => LiveCmd::Clear(serde_json::from_str(body)?),
            }),
        })
    }

    #[must_use]
    pub fn request_schema(self, generator: &mut SchemaGenerator) -> Schema {
        match self {
            Self::Live(LiveKind::ShowText) => generator.subschema_for::<ShowText>(),
            Self::Live(LiveKind::ShowCue) => generator.subschema_for::<ShowCue>(),
            Self::Live(LiveKind::Clear) => generator.subschema_for::<Clear>(),
        }
    }
}
