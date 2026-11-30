#![forbid(unsafe_code)]
//! The one schema every client and the engine share. The Rust types here are the source of
//! truth; `schema/api.schema.json` is generated from them and checked for drift.

#[cfg(feature = "client")]
pub mod client;

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema, schema_for};
use serde::{Deserialize, Serialize};

pub const PRODUCT_NAME: &str = "LivePresenter";
pub const API_VERSION: u32 = 1;

pub mod routes {
    pub const HEALTH: &str = "/v1/health";
    pub const STATE: &str = "/v1/state";
    pub const COMMANDS: &str = "/v1/commands";
    pub const AUDIENCE_FRAME: &str = "/v1/screens/audience/frame.png";
}

pub mod home {
    use std::path::PathBuf;

    pub const ENGINE_FILE: &str = "engine.json";
    pub const TOKEN_FILE: &str = "api-token";
    pub const LOCK_FILE: &str = "engine.lock";

    #[must_use]
    pub fn default_dir() -> Option<PathBuf> {
        dirs::data_dir().map(|dir| dir.join(super::PRODUCT_NAME))
    }
}

pub const SLIDE_TEXT_MAX_CHARS: usize = 2000;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct SlideText(String);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum SlideTextError {
    #[error("slide text is longer than {SLIDE_TEXT_MAX_CHARS} characters")]
    TooLong,
    #[error("slide text holds a control character other than a newline or tab")]
    ControlCharacter,
    #[error("slide text holds an invisible character that reorders or hides words: U+{0:04X}")]
    InvisibleFormatting(u32),
}

impl SlideText {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl TryFrom<String> for SlideText {
    type Error = SlideTextError;

    fn try_from(text: String) -> Result<Self, Self::Error> {
        if text.chars().count() > SLIDE_TEXT_MAX_CHARS {
            return Err(SlideTextError::TooLong);
        }
        if text
            .chars()
            .any(|c| c.is_control() && c != '\n' && c != '\t')
        {
            return Err(SlideTextError::ControlCharacter);
        }
        if let Some(c) = text.chars().find(|&c| hides_or_reorders(c)) {
            return Err(SlideTextError::InvisibleFormatting(u32::from(c)));
        }
        Ok(Self(text))
    }
}

fn hides_or_reorders(c: char) -> bool {
    matches!(
        c,
        '\u{200B}' | '\u{2028}'..='\u{202E}' | '\u{2060}' | '\u{2066}'..='\u{2069}' | '\u{FEFF}'
    )
}

impl From<SlideText> for String {
    fn from(text: SlideText) -> Self {
        text.0
    }
}

impl JsonSchema for SlideText {
    fn schema_name() -> Cow<'static, str> {
        "SlideText".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "maxLength": SLIDE_TEXT_MAX_CHARS,
            "description": "Slide words. Newlines and tabs are the only control characters allowed, and bidi overrides, isolates, line separators and zero-width spaces are refused."
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum Command {
    ShowText { text: SlideText },
    Clear {},
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum Live {
    #[default]
    Nothing,
    Text {
        text: SlideText,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct State {
    pub live: Live,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Health {
    pub product: String,
    pub api_version: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct EngineFile {
    pub port: u16,
    pub pid: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ErrorBody {
    pub error: String,
}

#[must_use]
pub fn schema_document() -> serde_json::Value {
    serde_json::json!({
        "title": format!("{PRODUCT_NAME} API"),
        "api_version": API_VERSION,
        "routes": {
            "health": { "method": "GET", "path": routes::HEALTH, "response": "Health" },
            "state": { "method": "GET", "path": routes::STATE, "response": "State" },
            "commands": { "method": "POST", "path": routes::COMMANDS, "request": "Command", "response": "State" },
            "audience_frame": { "method": "GET", "path": routes::AUDIENCE_FRAME, "response": "image/png" },
        },
        "types": {
            "Command": schema_for!(Command),
            "State": schema_for!(State),
            "Health": schema_for!(Health),
            "EngineFile": schema_for!(EngineFile),
            "ErrorBody": schema_for!(ErrorBody),
        },
    })
}
