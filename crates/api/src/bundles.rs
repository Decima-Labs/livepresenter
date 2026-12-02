//! A playlist bundle: one file holding a playlist with the songs, imported themes and media it
//! uses, to carry it to another Mac's library. It is a zip whose `bundle.json` part is a
//! [`BundleManifest`] and whose `media/<id>/` parts are each media item's files as the engine
//! keeps them.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{Label, MediaId, MediaKind, Playlist, PlaylistId};
use crate::routes;
use crate::songs::Song;
use crate::theme::Theme;

/// The bundle format this engine writes and reads.
pub const BUNDLE_FORMAT: u32 = 1;
/// The manifest's part name inside a bundle.
pub const BUNDLE_MANIFEST: &str = "bundle.json";
/// The largest bundle written or read: a zip without its 64-bit extension can't count past it.
pub const BUNDLE_MAX_BYTES: u64 = u32::MAX as u64;

/// What a bundle holds, besides the media files themselves.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BundleManifest {
    pub format: u32,
    pub playlist: Playlist,
    /// Every song the playlist names.
    pub songs: Vec<Song>,
    /// Every imported theme those songs and the playlist's passages are set in; the starter
    /// themes are in every library, so they're left out.
    pub themes: Vec<Theme>,
    /// Every media item the playlist names, or the songs set behind their words.
    pub media: Vec<BundledMedia>,
}

/// A media item in a bundle, with what the engine needs to check its files before keeping them.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BundledMedia {
    pub id: MediaId,
    pub name: Label,
    pub kind: MediaKind,
    pub pages: u32,
    pub width: u32,
    pub height: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<u64>,
}

/// The bundle part holding one of a media item's files.
#[must_use]
pub fn media_part(id: &MediaId, file: &str) -> String {
    format!("media/{id}/{file}")
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    generator.subschema_for::<BundleManifest>();
    paths.insert(
        routes::PLAYLIST_BUNDLE.into(),
        json!({ "get": {
            "operationId": "playlist_export",
            "summary": "A bundle of the playlist with the songs, imported themes and media it uses, to import on another Mac; refused while it names a song or media item the library doesn't hold",
            "x-scope": "library:read",
            "x-cli": "playlist export",
            "parameters": [{
                "name": "id", "in": "path", "required": true,
                "schema": generator.subschema_for::<PlaylistId>().to_value(),
            }],
            "responses": {
                "200": { "description": "The bundle, a zip with a bundle.json manifest", "content": { "application/zip": { "schema": { "type": "string", "contentMediaType": "application/zip" } } } },
                "default": problems,
            },
        }}),
    );
}
