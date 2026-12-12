//! A backup computer: it follows the main computer's live screens over the church's network, showing what
//! the main shows on its own outputs, until a person takes over on it. It never takes over on its
//! own, even when the main stops answering.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::routes;

/// Longer than this since the main last answered, and the backup says it has gone quiet.
pub const QUIET_AFTER_MS: u64 = 3000;

/// The main computer to follow, and its key.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct FollowSet {
    /// The main's address from its `network status`, such as `http://booth-computer.local:1026`.
    pub address: String,
    /// A key made on the main that only watches: `livepresenter tokens new --kind device --scope
    /// live:view "Backup computer"`, or Setup › Remote there. A key that can do more is refused.
    pub key: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "state", rename_all = "snake_case", deny_unknown_fields)]
pub enum FollowStatus {
    /// This computer runs its own screens.
    Off,
    /// This computer shows what the main shows, and its own live controls are locked.
    Following {
        /// The main's name, from its address.
        main: String,
        address: String,
        /// How long ago the main last answered; absent until it first does.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        heard_ago_ms: Option<u64>,
        /// The main hasn't answered for over 3 seconds. The backup offers to take over, and
        /// never does on its own.
        quiet: bool,
        /// What the backup can't show yet, such as a video its library doesn't hold.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        waiting: Option<String>,
        /// Why the main's last answer didn't come or couldn't be read.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        problem: Option<String>,
    },
    /// A person took over: this computer runs its own screens from where the main left them.
    TookOver { main: String, address: String },
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let status = generator.subschema_for::<FollowStatus>().to_value();
    let ok = json!({
        "200": { "description": "Whether this computer follows a main computer, and how that is going", "content": { "application/json": { "schema": status } } },
        "default": problems,
    });
    let people_only = "Only a person's token on this computer may call this";
    paths.insert(
        routes::FOLLOW.into(),
        json!({
            "get": {
                "operationId": "follow_status",
                "summary": "Say whether this computer follows a main computer's live screens as its backup, when the main last answered, and anything the backup can't show",
                "x-scope": "live:view",
                "x-cli": "follow status",
                "responses": ok.clone(),
            },
            "put": {
                "operationId": "follow_set",
                "summary": "Follow a main computer's live screens as its backup: this computer's outputs show what the main's show and its own live controls lock until a person takes over. The main is asked first, and a key that can do more than watch is refused",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "follow set",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<FollowSet>().to_value() } } },
                "responses": ok.clone(),
            },
            "delete": {
                "operationId": "follow_stop",
                "summary": "Stop being a backup: forget the main and its key, leaving the screens as they are",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "follow stop",
                "responses": ok.clone(),
            },
        }),
    );
    paths.insert(
        routes::FOLLOW_TAKE_OVER.into(),
        json!({
            "post": {
                "operationId": "follow_take_over",
                "summary": "Take over from the main: this computer runs its own screens from the slide the main last showed",
                "description": people_only,
                "x-scope": "live:control",
                "x-people-only": true,
                "x-cli": "follow take-over",
                "responses": ok.clone(),
            },
        }),
    );
    paths.insert(
        routes::FOLLOW_RESUME.into(),
        json!({
            "post": {
                "operationId": "follow_resume",
                "summary": "Follow the main again after taking over",
                "description": people_only,
                "x-scope": "live:control",
                "x-people-only": true,
                "x-cli": "follow resume",
                "responses": ok,
            },
        }),
    );
}
