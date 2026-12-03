//! Connecting this engine to Planning Center Services. The engine signs in with
//! a personal access token kept in the macOS Keychain; its secret is never written to a file or
//! a log, and never answered back.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::Label;
use crate::routes;

/// Whether this engine can reach a church's Planning Center account.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "state", rename_all = "snake_case", deny_unknown_fields)]
pub enum PlanningCenterStatus {
    Off,
    On {
        /// The church's name, as Planning Center gave it when the token was checked.
        organization: Label,
    },
}

/// A personal access token, made at api.planningcenteronline.com under Personal Access Tokens.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterConnect {
    /// The token's application id.
    pub app_id: String,
    /// The token's secret. It goes into the Keychain and is never shown again.
    pub secret: String,
}

impl std::fmt::Debug for PlanningCenterConnect {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PlanningCenterConnect")
            .field("app_id", &self.app_id)
            .finish_non_exhaustive()
    }
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let ok = |description: &str, schema: Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let body = |schema: Value| json!({ "required": true, "content": { "application/json": { "schema": schema } } });
    let status = generator.subschema_for::<PlanningCenterStatus>().to_value();
    let people_only = "Only a person's admin token may call this";
    paths.insert(
        routes::PLANNING_CENTER.into(),
        json!({
            "get": {
                "operationId": "planning_center_status",
                "summary": "Say whether this engine can reach a Planning Center account, and whose",
                "x-scope": "library:read",
                "x-cli": "planning-center status",
                "responses": ok("Whether it's connected", status.clone()),
            },
            "delete": {
                "operationId": "planning_center_disconnect",
                "summary": "Forget the Planning Center token, taking its secret out of the Keychain; playlists already pulled stay",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "planning-center disconnect",
                "responses": ok("Whether it's connected", status.clone()),
            },
        }),
    );
    paths.insert(
        routes::PLANNING_CENTER_CONNECT.into(),
        json!({ "post": {
            "operationId": "planning_center_connect",
            "summary": "Check a Planning Center personal access token and keep it, its secret in the macOS Keychain",
            "description": people_only,
            "x-scope": "admin",
            "x-people-only": true,
            "x-cli": "planning-center connect",
            "requestBody": body(generator.subschema_for::<PlanningCenterConnect>().to_value()),
            "responses": ok("Whether it's connected", status),
        }}),
    );
}
