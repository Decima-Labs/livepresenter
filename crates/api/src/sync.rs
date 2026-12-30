//! Sharing one library between engines through a folder they all sync, such as iCloud Drive,
//! Dropbox or a NAS share. Everything written there is encrypted under the library's key, which
//! travels only as the code a person types on each engine.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::bundles::LeftOut;
use crate::routes;

/// The folder made inside the chosen one to hold the library.
pub const LIBRARY_FOLDER: &str = "LivePresenter Library";

/// A folder a sync service already keeps the same on every Mac signed in to it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize)]
pub struct SyncPlace {
    pub service: &'static str,
    pub folder: String,
}

/// iCloud Drive, Dropbox and Google Drive's folders on this Mac, each where the service puts it
/// and only if it's there.
#[must_use]
pub fn sync_places() -> Vec<SyncPlace> {
    let Some(home) = dirs::home_dir() else {
        return Vec::new();
    };
    let storage = home.join("Library/CloudStorage");
    let google = std::fs::read_dir(&storage)
        .into_iter()
        .flatten()
        .flatten()
        .filter(|entry| {
            entry
                .file_name()
                .to_string_lossy()
                .starts_with("GoogleDrive-")
        })
        .map(|entry| entry.path().join("My Drive"))
        .min();
    let candidates = [
        (
            "iCloud Drive",
            Some(home.join("Library/Mobile Documents/com~apple~CloudDocs")),
        ),
        ("Dropbox", Some(storage.join("Dropbox"))),
        ("Dropbox", Some(home.join("Dropbox"))),
        ("Google Drive", google),
    ];
    let mut places: Vec<SyncPlace> = Vec::new();
    for (service, folder) in candidates {
        // The engine keeps the folder's real path, so the pane can tell which service it is.
        let Some(folder) = folder.and_then(|folder| std::fs::canonicalize(folder).ok()) else {
            continue;
        };
        if !folder.is_dir() {
            continue;
        }
        let Some(folder) = folder.to_str() else {
            continue;
        };
        if !places.iter().any(|seen| seen.service == service) {
            places.extend([SyncPlace {
                service,
                folder: folder.to_owned(),
            }]);
        }
    }
    places
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "state", rename_all = "snake_case", deny_unknown_fields)]
pub enum SyncStatus {
    /// This engine keeps its library to itself.
    Off,
    On {
        /// The shared library's id, the same on every engine that syncs it.
        library: String,
        /// This engine's id among them.
        device: String,
        /// The folder holding the library.
        folder: String,
        /// The last pass since the engine started, or None before its first.
        last_pass: Option<Box<SyncLastPass>>,
        /// Items two engines changed at once, newest first, the last 20. Each kept one edit
        /// and dropped the other, on every engine alike.
        conflicts: Vec<SyncConflict>,
        /// How many engines have synced the library, this one included, as far as the records
        /// read show: one that joined but never ran a pass isn't counted. None before a pass.
        macs: Option<u32>,
        /// The pictures and videos the shared songs and playlists use that haven't all reached
        /// this Mac yet, with how much of each has; empty once every one is here. Each goes live
        /// once it has arrived, and the rest of the playlist goes live meanwhile.
        #[serde(default)]
        media: Vec<SyncMedia>,
        /// The timers, layouts, macros and imported Bibles the shared songs and playlists use,
        /// which don't sync; absent when they use none.
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        left_out: Vec<LeftOut>,
        /// Items changed on a newer LivePresenter in a way this one can't read. This Mac keeps its
        /// own copy of each, and shares no change to it, until it is updated; left out when there
        /// are none.
        #[serde(default, skip_serializing_if = "Vec::is_empty")]
        newer: Vec<SyncNewer>,
    },
}

/// An item waiting for this Mac to be updated.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SyncNewer {
    pub kind: SyncKind,
    pub id: String,
    /// Its title or name when this Mac last synced it, or the new one when it never had it.
    pub title: Option<String>,
}

/// A picture or video still arriving from the shared folder.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SyncMedia {
    pub id: String,
    /// Its name, or None until the engine that has it writes what it is to the folder.
    pub name: Option<String>,
    /// Its size, or None until then.
    pub bytes: Option<u64>,
    /// How much of it is on this Mac, kept across restarts.
    pub have: u64,
    /// Why this Mac can't take it in now, such as a full disk; left out while it is only arriving.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub problem: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SyncLastPass {
    /// When it finished, as an RFC 3339 time.
    pub at: String,
    /// What it did, or None when it stopped first.
    pub done: Option<SyncPass>,
    /// Why it stopped; the next pass tries again.
    pub problem: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum SyncKind {
    Song,
    Playlist,
    Theme,
}

/// One item two engines changed before either saw the other's edit.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SyncConflict {
    pub kind: SyncKind,
    pub id: String,
    /// The song's title, or the playlist's or theme's name, as it ended up; None once deleted.
    pub title: Option<String>,
    /// The engine whose edit every engine now holds.
    pub kept: String,
    /// The engine whose edit was dropped; it is gone unless someone makes it again.
    pub dropped: String,
    /// When this engine saw it, as an RFC 3339 time.
    pub at: String,
}

/// Starts a new shared library in a folder this Mac syncs.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SyncCreate {
    /// An absolute path to a folder that exists; the library goes in a new folder inside it.
    pub folder: String,
}

/// Joins a shared library another engine started.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SyncJoin {
    /// The folder given to create, as this Mac sees it.
    pub folder: String,
    /// The code create showed.
    pub code: String,
}

/// The new library, and its code.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SyncCreated {
    pub status: SyncStatus,
    /// Type it on each other engine to join; anyone with it and the folder can read and change
    /// the whole library. `sync_code` gives it again to a person's admin token.
    pub code: String,
}

/// The code to join the library with, shown again for whoever lost it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SyncCode {
    pub code: String,
}

/// What one sync pass did. Songs, playlists and imported themes sync, with the pictures and videos
/// they use; timers, layouts, macros, the usage log, tokens, Bibles and other media stay on each Mac.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SyncPass {
    /// Changes made here, written to the folder.
    pub pushed: u32,
    /// Changes from other engines, taken into this library.
    pub applied: u32,
    /// Files in the folder that couldn't be read, didn't open with the key, weren't where they
    /// were written, or need a newer LivePresenter; none of them changed anything. Each is read
    /// again once it changes, and an item that needs a newer LivePresenter counts on every pass.
    pub refused: u32,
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
    let status = generator.subschema_for::<SyncStatus>().to_value();
    let people_only = "Only a person's admin token may call this";
    paths.insert(
        routes::SYNC.into(),
        json!({
            "get": {
                "operationId": "sync_status",
                "summary": "Say whether this engine shares its library through a synced folder, and which",
                "x-scope": "library:read",
                "x-cli": "sync status",
                "responses": ok("Whether it syncs", status.clone()),
            },
            "delete": {
                "operationId": "sync_leave",
                "summary": "Stop sharing the library: this engine forgets the code and keeps its songs, playlists and themes",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "sync leave",
                "responses": ok("Whether it syncs", status.clone()),
            },
        }),
    );
    paths.insert(
        routes::SYNC_CREATE.into(),
        json!({ "post": {
            "operationId": "sync_create",
            "summary": "Start a shared library in a folder this Mac syncs, and show the code other engines join it with",
            "description": people_only,
            "x-scope": "admin",
            "x-people-only": true,
            "x-cli": "sync create",
            "requestBody": body(generator.subschema_for::<SyncCreate>().to_value()),
            "responses": ok("The library and its code", generator.subschema_for::<SyncCreated>().to_value()),
        }}),
    );
    paths.insert(
        routes::SYNC_JOIN.into(),
        json!({ "post": {
            "operationId": "sync_join",
            "summary": "Join a shared library with the code it was started with; a wrong code changes nothing",
            "description": people_only,
            "x-scope": "admin",
            "x-people-only": true,
            "x-cli": "sync join",
            "requestBody": body(generator.subschema_for::<SyncJoin>().to_value()),
            "responses": ok("Whether it syncs", status),
        }}),
    );
    paths.insert(
        routes::SYNC_CODE.into(),
        json!({ "get": {
            "operationId": "sync_code",
            "summary": "Show the code other engines join this shared library with, for whoever lost it",
            "description": people_only,
            "x-scope": "admin",
            "x-people-only": true,
            "x-cli": "sync code",
            "responses": ok("The library's code", generator.subschema_for::<SyncCode>().to_value()),
        }}),
    );
    paths.insert(
        routes::SYNC_NOW.into(),
        json!({ "post": {
            "operationId": "sync_now",
            "summary": "Sync the library with the folder now, rather than at the next pass; engines pass every 30 seconds",
            "x-scope": "library:write",
            "x-cli": "sync now",
            "responses": ok("What the pass did", generator.subschema_for::<SyncPass>().to_value()),
        }}),
    );
}
