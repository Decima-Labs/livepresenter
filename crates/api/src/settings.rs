use std::num::NonZeroU8;

use schemars::{JsonSchema, SchemaGenerator};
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
        }),
    );
}
