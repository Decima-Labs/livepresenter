//! Cameras and capture cards on this Mac, which a cue shows live on the media layer.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::routes;

/// `ndi:` and the longest name NDI allows, 253 bytes.
pub const INPUT_MAX: usize = 257;

/// macOS's id for a camera or capture card, which stays the same while it's plugged into the
/// same port, or `ndi:` and the name of an NDI source on the network.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct InputId(String);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("an input id is 1 to 257 bytes with no control characters")]
pub struct InputIdError;

impl TryFrom<String> for InputId {
    type Error = InputIdError;

    fn try_from(id: String) -> Result<Self, InputIdError> {
        if id.is_empty() || id.len() > INPUT_MAX || id.chars().any(char::is_control) {
            return Err(InputIdError);
        }
        Ok(Self(id))
    }
}

impl From<InputId> for String {
    fn from(id: InputId) -> Self {
        id.0
    }
}

impl InputId {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl std::fmt::Display for InputId {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl JsonSchema for InputId {
    fn schema_name() -> Cow<'static, str> {
        "InputId".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({ "type": "string", "minLength": 1, "maxLength": INPUT_MAX })
    }
}

/// A camera or capture card connected to this Mac.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct VideoInput {
    pub input: InputId,
    pub name: String,
}

/// The cameras and capture cards connected to this Mac.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct VideoInputs {
    pub inputs: Vec<VideoInput>,
}

/// Whether macOS lets LivePresenter use a device.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Access {
    Allowed,
    /// Nobody has been asked yet; macOS asks once.
    Undecided,
    /// Turned off in System Settings › Privacy & Security.
    Blocked,
}

/// Whether macOS lets LivePresenter use the cameras and capture cards.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct CameraAccess {
    pub access: Access,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let inputs = generator.subschema_for::<VideoInputs>().to_value();
    paths.insert(
        routes::INPUTS.into(),
        json!({ "get": {
            "operationId": "inputs_list",
            "summary": "List the cameras and capture cards connected to this Mac, to show live with an input cue",
            "x-scope": "live:view",
            "x-cli": "input list",
            "responses": {
                "200": { "description": "The inputs", "content": { "application/json": { "schema": inputs } } },
                "default": problems,
            },
        }}),
    );
    let access = generator.subschema_for::<CameraAccess>().to_value();
    let ok = json!({
        "200": { "description": "What macOS says now", "content": { "application/json": { "schema": access } } },
        "default": problems,
    });
    paths.insert(
        routes::INPUT_ACCESS.into(),
        json!({
            "get": {
                "operationId": "input_access",
                "summary": "Whether macOS lets LivePresenter use the cameras and capture cards",
                "x-scope": "live:view",
                "x-cli": "input access",
                "responses": ok.clone(),
            },
            "post": {
                "operationId": "input_ask",
                "summary": "Have macOS ask whoever is at the Mac to allow the cameras and capture cards, if nobody has been asked yet",
                "x-scope": "outputs:admin",
                "x-cli": "input ask",
                "responses": ok,
            },
        }),
    );
}
