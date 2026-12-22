use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::BackupId;
use crate::routes;

/// How many backups the engine keeps; taking one more deletes the oldest.
pub const BACKUPS_KEPT: usize = 20;

/// Why a backup was taken.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum BackupReason {
    /// The engine started.
    Start,
    /// A day passed since the last one while the engine ran.
    Daily,
    /// Someone asked for one.
    Asked,
    /// Taken just before a restore, so the restore can be undone.
    BeforeRestore,
}

/// A copy of the library and settings, without media, imported Bibles, tokens or the sync key.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Backup {
    pub id: BackupId,
    /// When it was taken, as an RFC 3339 time in UTC.
    pub taken: String,
    pub reason: BackupReason,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BackupList {
    /// Newest first.
    pub backups: Vec<Backup>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BackupRestore {
    pub backup: BackupId,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BackupRestored {
    pub restored: BackupId,
    /// The library as it was just before; restore this one to undo.
    pub undo: BackupId,
    /// What an older LivePresenter didn't put in this backup, such as "stage layouts", left as it
    /// was; left out when everything was restored.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub left: Vec<String>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let ok = |description: &str, schema: Value| json!({ "description": description, "content": { "application/json": { "schema": schema } } });
    let list = ok(
        "The backups, newest first",
        generator.subschema_for::<BackupList>().to_value(),
    );
    let taken = ok(
        "The backup taken, or the newest when nothing changed since",
        generator.subschema_for::<Backup>().to_value(),
    );
    let restored = ok(
        "The backup restored and the one that undoes it",
        generator.subschema_for::<BackupRestored>().to_value(),
    );
    let restore = generator.subschema_for::<BackupRestore>().to_value();
    paths.insert(
        routes::BACKUPS.into(),
        json!({
            "get": {
                "operationId": "backup_list",
                "summary": "List the backups of the library and settings, newest first",
                "x-scope": "library:read",
                "x-cli": "backup list",
                "responses": { "200": list, "default": problems },
            },
            "post": {
                "operationId": "backup_take",
                "summary": "Back up the library and settings now, unless nothing changed since the newest backup",
                "x-scope": "library:write",
                "x-cli": "backup take",
                "responses": { "200": taken, "default": problems },
            },
        }),
    );
    paths.insert(
        routes::BACKUP_RESTORE.into(),
        json!({
            "post": {
                "operationId": "backup_restore",
                "summary": "Put the library and settings back as a backup holds them, after backing up the library as it is",
                "x-scope": "library:write",
                "x-cli": "backup restore",
                "requestBody": { "required": true, "content": { "application/json": { "schema": restore } } },
                "responses": { "200": restored, "default": problems },
            },
        }),
    );
}
