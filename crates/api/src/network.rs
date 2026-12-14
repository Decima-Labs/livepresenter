//! The API on the church's network, for Companion or a second computer: off until a person turns it
//! on, and every route on it needs a token made with `tokens new`. The same port takes OSC over
//! UDP from a lighting desk: the address is a command's route, such as `/v1/live/next`, the first
//! argument the desk's token and an optional second argument the command's JSON body.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::routes;

pub const DEFAULT_PORT: u16 = 1026;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "state", rename_all = "snake_case", deny_unknown_fields)]
pub enum NetworkStatus {
    /// Only apps on this computer can reach the API.
    Off,
    On {
        /// The port other computers reach the API on.
        port: u16,
        /// The address to give Companion or a second computer, such as `http://booth-computer.local:1026`.
        address: String,
    },
}

/// Opens the API to this computer's network, and to OSC on the same port. The token on this computer
/// (`api-token`) is never accepted there; give each computer a token of its own.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct NetworkOn {
    /// 1026 when not given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub port: Option<u16>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let status = generator.subschema_for::<NetworkStatus>().to_value();
    let ok = json!({
        "200": { "description": "Whether other computers can reach the API", "content": { "application/json": { "schema": status } } },
        "default": problems,
    });
    let people_only = "Only a person's admin token on this computer may call this";
    paths.insert(
        routes::NETWORK.into(),
        json!({
            "get": {
                "operationId": "network_status",
                "summary": "Say whether other computers on this network can reach the API, and where",
                "x-scope": "admin",
                "x-cli": "network status",
                "responses": ok.clone(),
            },
            "post": {
                "operationId": "network_on",
                "summary": "Let other computers on this network reach the API, each with a token of its own",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "network on",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<NetworkOn>().to_value() } } },
                "responses": ok.clone(),
            },
            "delete": {
                "operationId": "network_off",
                "summary": "Close the API to other computers, so only apps on this computer reach it",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "network off",
                "responses": ok,
            },
        }),
    );
}
