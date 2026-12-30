//! Changes to a playlist's running order.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{Cue, Label, Playlist, PlaylistId};
use crate::routes;
use crate::theme::ThemeId;

pub const PLAYLISTS_MAX: usize = 500;
pub const PLAYLIST_ITEMS_MAX: usize = 300;

/// A cue to put in a playlist.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlaylistAdd {
    pub cue: Cue,
    /// Where it goes, counting from 0; the end when left out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub at: Option<u32>,
}

/// Puts a cue in place of the one at a place in a playlist.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlaylistReplace {
    pub cue: Cue,
    /// The cue expected there; the change is refused when that place holds another.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub was: Option<Cue>,
}

/// What a removal can ask for beside its place.
#[derive(Debug, Clone, PartialEq, Eq, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PlaylistRemove {
    pub was: Option<String>,
}

/// Moves the item at `from` to `to`, counting from 0; the items between shift to make room.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlaylistMove {
    pub from: u32,
    pub to: u32,
    /// The cue expected at `from`; the move is refused when that place holds another.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub was: Option<Cue>,
}

/// Gives a playlist a new name; its id, and so every link to it, stays as it was.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlaylistName {
    pub name: Label,
}

/// Puts a playlist in a folder, or takes it out of the one it's in when `folder` is left out.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlaylistFolder {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder: Option<Label>,
}

/// Sets every song and passage in a playlist in one theme, or gives each back its own when
/// `theme` is left out; media and other items are left as they are.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlaylistTheme {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub theme: Option<ThemeId>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let playlist = generator.subschema_for::<Playlist>().to_value();
    let responses = |description: &str| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": playlist } } },
            "default": problems,
        })
    };
    let body = |schema: Value| json!({ "required": true, "content": { "application/json": { "schema": schema } } });
    let id = json!({
        "name": "id", "in": "path", "required": true,
        "schema": generator.subschema_for::<PlaylistId>().to_value(),
    });
    let at = json!({
        "name": "at", "in": "path", "required": true,
        "schema": { "type": "integer", "minimum": 0 },
        "description": "The item's place, counting from 0",
    });
    let operation = |name: &str, summary: &str, write: bool, leaf: &str, parameters: Value| {
        json!({
            "operationId": name,
            "summary": summary,
            "x-scope": if write { "library:write" } else { "library:read" },
            "x-cli": format!("playlist {leaf}"),
            "parameters": parameters,
            "responses": responses(if write { "The playlist as stored" } else { "The playlist" }),
        })
    };
    let with_body = |mut operation: Value, schema: Value| {
        if let Value::Object(fields) = &mut operation {
            fields.insert("requestBody".into(), body(schema));
        }
        operation
    };
    if let Some(Value::Object(list)) = paths.get_mut(routes::PLAYLISTS) {
        let mut create = with_body(
            operation(
                "playlist_create",
                "Create a playlist; one with the id of a playlist already there is refused",
                true,
                "create",
                json!([]),
            ),
            playlist.clone(),
        );
        if let Value::Object(fields) = &mut create {
            fields.remove("parameters");
        }
        list.insert("post".into(), create);
    }
    paths.insert(
        routes::PLAYLIST.into(),
        json!({
            "get": operation("playlist", "Read one playlist: its name and running order", false, "show", json!([id])),
            "delete": operation(
                "playlist_delete",
                "Delete a playlist; the songs and media it names stay in the library",
                true,
                "delete",
                json!([id]),
            ),
        }),
    );
    paths.insert(
        routes::PLAYLIST_ITEMS.into(),
        json!({ "post": with_body(
            operation("playlist_add", "Put a cue in a playlist, at a place or at the end", true, "add", json!([id])),
            generator.subschema_for::<PlaylistAdd>().to_value(),
        ) }),
    );
    paths.insert(
        routes::PLAYLIST_ITEM.into(),
        json!({
            "delete": operation(
                "playlist_remove",
                "Take the cue at a place out of a playlist",
                true,
                "remove",
                json!([id, at, {
                    "name": "was", "in": "query", "required": false,
                    "description": "The cue expected there, as JSON; the removal is refused when that place holds another",
                    "schema": { "type": "string" },
                }]),
            ),
            "put": with_body(
                operation(
                    "playlist_replace",
                    "Put a cue in place of the one at a place in a playlist",
                    true,
                    "replace",
                    json!([id, at]),
                ),
                generator.subschema_for::<PlaylistReplace>().to_value(),
            ),
        }),
    );
    let post = |name: &str, summary: &str, leaf: &str, schema: Value| json!({ "post": with_body(operation(name, summary, true, leaf, json!([id])), schema) });
    add_changes(paths, generator, &post);
}

/// The posts that change one playlist in place, each taking its own body.
fn add_changes(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    post: &dyn Fn(&str, &str, &str, Value) -> Value,
) {
    paths.insert(
        routes::PLAYLIST_MOVE.into(),
        post(
            "playlist_move",
            "Move a cue to another place in a playlist",
            "move",
            generator.subschema_for::<PlaylistMove>().to_value(),
        ),
    );
    paths.insert(
        routes::PLAYLIST_FOLDER.into(),
        post(
            "playlist_folder",
            "Put a playlist in a folder on the Playlists shelf, or take it out of one",
            "folder",
            generator.subschema_for::<PlaylistFolder>().to_value(),
        ),
    );
    paths.insert(
        routes::PLAYLIST_NAME.into(),
        post(
            "playlist_rename",
            "Give a playlist a new name",
            "rename",
            generator.subschema_for::<PlaylistName>().to_value(),
        ),
    );
    paths.insert(
        routes::PLAYLIST_THEME.into(),
        post(
            "playlist_theme",
            "Set a playlist's songs and passages in one theme",
            "theme",
            generator.subschema_for::<PlaylistTheme>().to_value(),
        ),
    );
}
