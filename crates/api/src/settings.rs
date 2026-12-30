use std::borrow::Cow;
use std::num::NonZeroU8;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::routes;

/// The operator's choices, kept in the engine's home across restarts.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Settings {
    /// At most this many verses on a slide when a Bible passage is opened; without it, as many as
    /// fit.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub verses_per_slide: Option<NonZeroU8>,
    /// The translation Scripture opens in, the last one picked; without it, or once it is gone,
    /// `kjv`, then the library's first.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bible: Option<crate::library::BibleId>,
    /// The church's CCLI copyright licence number, shown on song slides whose theme carries the
    /// copyright line.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ccli_licence: Option<LicenceNumber>,
    /// The theme the stream screen's words and the Words Overlay are drawn in, such as a lower
    /// third while the room has its words full screen; without it the stream shows the room's
    /// words and the overlay the starter lower third.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream_theme: Option<crate::theme::ThemeId>,
    /// The theme every song is shown in unless the song or its playlist item has its own; without
    /// it the starter lyrics theme.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub song_theme: Option<crate::theme::ThemeId>,
    /// The church's logo, a picture from Media that F12 puts on every screen.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub logo: Option<crate::library::MediaId>,
    /// The theme lower thirds are set in: its font and text colour for the name, its translation
    /// style for the second line, and its background for the band. Without it the starter lower third.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lower_third_theme: Option<crate::theme::ThemeId>,
    /// The people kept for a quick lower third, in the operator's order, at most 100.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub people: Vec<crate::lower_thirds::Person>,
    /// The operator has been through the first-launch welcome or skipped it, so the app doesn't
    /// offer it on its own again.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub welcomed: bool,
    /// Where each output's picture sits on what shows it, and the back wall around it.
    #[serde(default, skip_serializing_if = "crate::screens::Outputs::is_plain")]
    pub outputs: crate::screens::Outputs,
    /// The church's own clear buttons, in the operator's order, at most 12: each takes the layers
    /// it names off at once, such as everything but the logo, or the words and the props.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub clear_groups: Vec<ClearGroup>,
}

pub const CLEAR_GROUPS_MAX: usize = 12;

/// A named clear button: one press runs `clear` with its layers.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ClearGroup {
    pub name: crate::library::Label,
    pub icon: ClearIcon,
    /// The layers it takes off, each once; at least one.
    pub layers: Vec<crate::command::ClearLayer>,
}

/// The picture on a clear group's button.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum ClearIcon {
    Eraser,
    Words,
    Picture,
    Star,
    Message,
    Music,
    Person,
    Moon,
}

/// Why a list of clear groups can't be kept, or None when it can.
#[must_use]
pub fn clear_groups_fault(groups: &[ClearGroup]) -> Option<String> {
    if groups.len() > CLEAR_GROUPS_MAX {
        return Some(format!("keep at most {CLEAR_GROUPS_MAX} clear groups"));
    }
    for (at, group) in groups.iter().enumerate() {
        let name = group.name.as_str();
        if group.layers.is_empty() {
            return Some(format!(
                "the clear group {name} takes nothing off; give it at least one layer"
            ));
        }
        if group
            .layers
            .iter()
            .enumerate()
            .any(|(i, layer)| group.layers.iter().skip(i + 1).any(|other| other == layer))
        {
            return Some(format!("the clear group {name} names a layer twice"));
        }
        if groups
            .iter()
            .take(at)
            .any(|before| before.name.as_str().to_lowercase() == name.to_lowercase())
        {
            return Some(format!(
                "two clear groups are called {name}; give each its own name"
            ));
        }
    }
    None
}

pub const LICENCE_NUMBER_MAX: u32 = 99_999_999;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u32", into = "u32")]
pub struct LicenceNumber(u32);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("a CCLI licence number is 1 to {LICENCE_NUMBER_MAX}")]
pub struct LicenceNumberError;

impl LicenceNumber {
    #[must_use]
    pub fn get(self) -> u32 {
        self.0
    }
}

impl TryFrom<u32> for LicenceNumber {
    type Error = LicenceNumberError;

    fn try_from(number: u32) -> Result<Self, Self::Error> {
        if (1..=LICENCE_NUMBER_MAX).contains(&number) {
            Ok(Self(number))
        } else {
            Err(LicenceNumberError)
        }
    }
}

impl From<LicenceNumber> for u32 {
    fn from(number: LicenceNumber) -> Self {
        number.0
    }
}

impl std::str::FromStr for LicenceNumber {
    type Err = LicenceNumberError;

    fn from_str(text: &str) -> Result<Self, Self::Err> {
        text.parse::<u32>()
            .map_err(|_| LicenceNumberError)
            .and_then(Self::try_from)
    }
}

impl JsonSchema for LicenceNumber {
    fn schema_name() -> Cow<'static, str> {
        "LicenceNumber".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": 1,
            "maximum": LICENCE_NUMBER_MAX,
            "description": "A church's CCLI copyright licence number",
        })
    }
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let schema = generator.subschema_for::<Settings>().to_value();
    paths.insert(
        routes::SETTINGS.into(),
        json!({
            "get": {
                "operationId": "settings_show",
                "summary": "Read the operator's settings, such as how many verses a Bible slide holds",
                "x-scope": "library:read",
                "x-cli": "settings show",
                "responses": {
                    "200": { "description": "The settings", "content": { "application/json": { "schema": schema } } },
                    "default": problems,
                },
            },
            "put": {
                "operationId": "settings_set",
                "summary": "Replace the operator's settings; they are kept across restarts",
                "x-scope": "library:write",
                "x-cli": "settings set",
                "requestBody": { "required": true, "content": { "application/json": { "schema": schema } } },
                "responses": {
                    "200": { "description": "The settings, as kept", "content": { "application/json": { "schema": schema } } },
                    "default": problems,
                },
            },
            "patch": {
                "operationId": "settings_change",
                "summary": "Change the operator's settings the body names and keep the rest; null clears one. A change inside an output keeps the rest of that output, and a list, a back wall or a mask is changed whole. An assistant changes outputs or stream_theme, which change the live screens, only with the scope for them and while a person lets AI run the screens",
                "x-scope": "library:write",
                "x-cli": "settings set",
                "requestBody": { "required": true, "content": { "application/json": { "schema": schema } } },
                "responses": {
                    "200": { "description": "Every setting, as kept", "content": { "application/json": { "schema": schema } } },
                    "default": problems,
                },
            },
        }),
    );
}
