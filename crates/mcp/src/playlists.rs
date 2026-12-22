//! The playlists' tools: projections of the playlist routes.

use livepresenter_api::client::Client;
use livepresenter_api::library::{Cue, Label, Playlist, PlaylistId};
use livepresenter_api::playlists::{PlaylistAdd, PlaylistFolder, PlaylistMove, PlaylistReplace};
use schemars::JsonSchema;
use schemars::generate::SchemaSettings;
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

use super::{as_text, refused};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum PlaylistTool {
    List,
    Show,
    Create,
    Add,
    Replace,
    Remove,
    Move,
    Folder,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Find {
    /// Only the playlists with these words in their name; left out, every one
    name: Option<String>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct ById {
    id: PlaylistId,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Create {
    id: PlaylistId,
    name: Label,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Add {
    id: PlaylistId,
    cue: Cue,
    /// Where it goes, counting from 0; the end when left out
    at: Option<u32>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Replace {
    id: PlaylistId,
    /// The place of the cue to replace, counting from 0
    at: u32,
    cue: Cue,
    /// The cue expected there; the change is refused when that place holds another
    was: Option<Cue>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Remove {
    id: PlaylistId,
    /// The place of the cue to take out, counting from 0
    at: u32,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Move {
    id: PlaylistId,
    from: u32,
    to: u32,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Folder {
    id: PlaylistId,
    /// The folder to put it in; left out, it comes out of the one it's in
    folder: Option<Label>,
}

impl PlaylistTool {
    pub(crate) const ALL: [Self; 8] = [
        Self::List,
        Self::Show,
        Self::Create,
        Self::Add,
        Self::Replace,
        Self::Remove,
        Self::Move,
        Self::Folder,
    ];

    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::List => "playlists",
            Self::Show => "playlist",
            Self::Create => "playlist_create",
            Self::Add => "playlist_add",
            Self::Replace => "playlist_replace",
            Self::Remove => "playlist_remove",
            Self::Move => "playlist_move",
            Self::Folder => "playlist_folder",
        }
    }

    pub(crate) fn describe(self) -> Value {
        let mut generator = SchemaSettings::draft2020_12()
            .with(|settings| {
                settings.inline_subschemas = true;
                settings.meta_schema = None;
            })
            .into_generator();
        let (description, schema) = match self {
            Self::List => (
                "List the playlists, each with its id, name, folder and how many cues it has; the playlist tool gives one's cues in order",
                generator.root_schema_for::<Find>().to_value(),
            ),
            Self::Show => (
                "Read one playlist and its cues in order",
                generator.root_schema_for::<ById>().to_value(),
            ),
            Self::Create => (
                "Create an empty playlist",
                generator.root_schema_for::<Create>().to_value(),
            ),
            Self::Add => (
                "Put a song, passage or media cue in a playlist, at a place or at the end",
                generator.root_schema_for::<Add>().to_value(),
            ),
            Self::Replace => (
                "Put a cue in place of the one at a place in a playlist, such as the same song with another theme",
                generator.root_schema_for::<Replace>().to_value(),
            ),
            Self::Remove => (
                "Take the cue at a place out of a playlist",
                generator.root_schema_for::<Remove>().to_value(),
            ),
            Self::Move => (
                "Move the cue at one place in a playlist to another",
                generator.root_schema_for::<Move>().to_value(),
            ),
            Self::Folder => (
                "Put a playlist in a folder on the Playlists shelf, or take it out of one",
                generator.root_schema_for::<Folder>().to_value(),
            ),
        };
        json!({
            "name": self.name(),
            "description": description,
            "inputSchema": schema,
            "annotations": {
                "readOnlyHint": matches!(self, Self::List | Self::Show),
                "destructiveHint": matches!(self, Self::Replace | Self::Remove),
                "openWorldHint": false,
            },
        })
    }

    pub(crate) fn call(self, client: &Client, arguments: &Value) -> Value {
        match self {
            Self::List => self.with(arguments, |Find { name }| {
                let words = name.unwrap_or_default().to_lowercase();
                as_text(client.playlists().map(|list| {
                    let found = list.playlists.iter().filter(|playlist| {
                        playlist.name.as_str().to_lowercase().contains(&words)
                    });
                    let playlists: Vec<Value> = found
                        .map(|Playlist { id, name, folder, items }| {
                            json!({ "id": id, "name": name, "folder": folder, "items": items.len() })
                        })
                        .collect();
                    json!({ "playlists": playlists })
                }))
            }),
            Self::Show => self.with(arguments, |ById { id }| as_text(client.playlist(&id))),
            Self::Create => self.with(arguments, |Create { id, name }| {
                as_text(client.playlist_create(&Playlist {
                    id,
                    name,
                    items: Vec::new(),
                    folder: None,
                }))
            }),
            Self::Add => self.with(arguments, |Add { id, cue, at }| {
                as_text(client.playlist_add(&id, &PlaylistAdd { cue, at }))
            }),
            Self::Replace => self.with(arguments, |Replace { id, at, cue, was }| {
                as_text(client.playlist_replace(&id, at, &PlaylistReplace { cue, was }))
            }),
            Self::Remove => self.with(arguments, |Remove { id, at }| {
                as_text(client.playlist_remove(&id, at, None))
            }),
            Self::Move => self.with(arguments, |Move { id, from, to }| {
                as_text(client.playlist_move(
                    &id,
                    &PlaylistMove {
                        from,
                        to,
                        was: None,
                    },
                ))
            }),
            Self::Folder => self.with(arguments, |Folder { id, folder }| {
                as_text(client.playlist_folder(&id, &PlaylistFolder { folder }))
            }),
        }
    }

    fn with<A: DeserializeOwned>(self, arguments: &Value, run: impl FnOnce(A) -> Value) -> Value {
        match serde_json::from_str::<A>(&arguments.to_string()) {
            Ok(given) => run(given),
            Err(failure) => refused(&format!(
                "those aren't {}'s arguments: {}",
                self.name(),
                livepresenter_api::problem::json_fault(&failure)
            )),
        }
    }
}
