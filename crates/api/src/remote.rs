//! The phone remote: a page on the church's network where a volunteer's phone, signed in with a
//! password, steps the live cue on and back and clears the screens.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::routes;

pub const DEFAULT_PORT: u16 = 1025;
pub const PASSWORD_MIN_CHARS: usize = 8;
pub const PASSWORD_MAX_CHARS: usize = 128;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "state", rename_all = "snake_case", deny_unknown_fields)]
pub enum RemoteStatus {
    /// No phone can reach this engine.
    Off,
    On {
        /// The port phones reach the page on.
        port: u16,
        /// The address to open on a phone on the same network, such as `http://booth-mac.local:1025`.
        address: String,
        /// Phones signed in now.
        signed_in: u32,
    },
}

/// Turns the phone remote on, or changes its password; either way every phone signed in before
/// must sign in again.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct RemoteOn {
    /// What a phone signs in with, 8 to 128 characters and no control characters. It is kept in
    /// the Keychain.
    pub password: String,
    /// 1025 when not given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub port: Option<u16>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let status = generator.subschema_for::<RemoteStatus>().to_value();
    let ok = json!({
        "200": { "description": "Whether phones can reach it", "content": { "application/json": { "schema": status } } },
        "default": problems,
    });
    let people_only = "Only a person's admin token may call this";
    paths.insert(
        routes::REMOTE.into(),
        json!({
            "get": {
                "operationId": "remote_status",
                "summary": "Say whether phones on this network can run the screens, and where they reach them",
                "x-scope": "admin",
                "x-cli": "remote status",
                "responses": ok.clone(),
            },
            "post": {
                "operationId": "remote_on",
                "summary": "Let phones on this network sign in with a password and step the live cue; every phone signed in before signs in again",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "remote on",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<RemoteOn>().to_value() } } },
                "responses": ok.clone(),
            },
            "delete": {
                "operationId": "remote_off",
                "summary": "Stop phones reaching the screens, sign every one out and forget the password",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "remote off",
                "responses": ok,
            },
        }),
    );
}
