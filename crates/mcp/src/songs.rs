//! The song library's tools: projections of the song routes.

use livepresenter_api::client::Client;
use livepresenter_api::library::SongId;
use livepresenter_api::songs::Song;
use livepresenter_api::songselect::SongImport;
use schemars::JsonSchema;
use schemars::generate::SchemaSettings;
use serde::Deserialize;
use serde_json::{Value, json};

use super::{as_text, refused};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum SongTool {
    List,
    Show,
    Add,
    Update,
    Delete,
    Import,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct ById {
    id: SongId,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct WithSong {
    song: Song,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Replacing {
    song: Song,
    /// The song exactly as `song` last returned it, before your changes
    was: Option<Song>,
}

impl SongTool {
    pub(crate) const ALL: [Self; 6] = [
        Self::List,
        Self::Show,
        Self::Add,
        Self::Update,
        Self::Delete,
        Self::Import,
    ];

    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::List => "songs",
            Self::Show => "song",
            Self::Add => "song_add",
            Self::Update => "song_update",
            Self::Delete => "song_delete",
            Self::Import => "song_import",
        }
    }

    pub(crate) fn describe(self) -> Value {
        let mut generator = SchemaSettings::draft2020_12()
            .with(|settings| {
                settings.inline_subschemas = true;
                settings.meta_schema = None;
            })
            .into_generator();
        let (description, schema, read_only) = match self {
            Self::List => (
                "List the songs in the library: id, title and CCLI number",
                json!({ "type": "object", "properties": {}, "additionalProperties": false }),
                true,
            ),
            Self::Show => (
                "Read one song: its details, its sections' words and the order they are sung in",
                generator.root_schema_for::<ById>().to_value(),
                true,
            ),
            Self::Add => (
                "Add a song to the library. A blank line in a section's words starts a new slide",
                generator.root_schema_for::<WithSong>().to_value(),
                false,
            ),
            Self::Update => (
                "Replace a song in the library, keeping its id. Read it first and pass it back unchanged as was: the change is then refused, rather than lost, when a person has edited the song meanwhile",
                generator.root_schema_for::<Replacing>().to_value(),
                false,
            ),
            Self::Delete => (
                "Delete a song from the library",
                generator.root_schema_for::<ById>().to_value(),
                false,
            ),
            Self::Import => (
                "Add a song from the text of a CCLI SongSelect lyrics .txt or .usr file",
                generator.root_schema_for::<SongImport>().to_value(),
                false,
            ),
        };
        json!({
            "name": self.name(),
            "description": description,
            "inputSchema": schema,
            "annotations": {
                "readOnlyHint": read_only,
                "destructiveHint": self == Self::Delete,
                "openWorldHint": false,
            },
        })
    }

    pub(crate) fn call(self, client: &Client, arguments: &Value) -> Value {
        let text = arguments.to_string();
        let wrong = |failure: serde_json::Error| {
            refused(&format!(
                "those aren't {}'s arguments: {}",
                self.name(),
                livepresenter_api::songs::file_fault(&failure)
            ))
        };
        match self {
            Self::List => {
                if arguments.as_object().is_some_and(|given| !given.is_empty()) {
                    return refused("songs takes no arguments");
                }
                as_text(client.songs())
            }
            Self::Show | Self::Delete => match serde_json::from_str::<ById>(&text) {
                Ok(ById { id }) if self == Self::Show => as_text(client.song(&id)),
                Ok(ById { id }) => as_text(client.song_delete(&id)),
                Err(failure) => wrong(failure),
            },
            Self::Add => match serde_json::from_str::<WithSong>(&text) {
                Ok(WithSong { song }) => as_text(client.song_add(&song)),
                Err(failure) => wrong(failure),
            },
            Self::Update => match serde_json::from_str::<Replacing>(&text) {
                Ok(Replacing { song, was }) => as_text(client.song_update(&song, was.as_ref())),
                Err(failure) => wrong(failure),
            },
            Self::Import => match serde_json::from_str::<SongImport>(&text) {
                Ok(import) => as_text(client.song_import(&import)),
                Err(failure) => wrong(failure),
            },
        }
    }
}
