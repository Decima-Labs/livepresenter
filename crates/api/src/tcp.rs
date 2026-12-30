use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::routes;

pub const DEFAULT_PORT: u16 = 1027;
pub const LINE_MAX_BYTES: usize = 64 * 1024;
pub const CONNECTIONS_MAX: usize = 8;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "state", rename_all = "snake_case", deny_unknown_fields)]
pub enum TcpStatus {
    Off,
    On { port: u16, address: String },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TcpOn {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub port: Option<u16>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let status = generator.subschema_for::<TcpStatus>().to_value();
    let ok = json!({
        "200": { "description": "Whether the line-delimited JSON TCP API is open", "content": { "application/json": { "schema": status } } },
        "default": problems,
    });
    let people_only = "Only a person's admin token on this Mac may call this";
    paths.insert(
        routes::TCP.into(),
        json!({
            "get": {
                "operationId": "tcp_status",
                "summary": "Say whether the line-delimited JSON TCP control API is open",
                "x-scope": "admin",
                "x-cli": "tcp status",
                "responses": ok.clone(),
            },
            "post": {
                "operationId": "tcp_on",
                "summary": "Open the line-delimited JSON TCP control API; it is off until a person turns it on",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "tcp on",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<TcpOn>().to_value() } } },
                "responses": ok.clone(),
            },
            "delete": {
                "operationId": "tcp_off",
                "summary": "Close the line-delimited JSON TCP control API",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "tcp off",
                "responses": ok,
            },
        }),
    );
}
