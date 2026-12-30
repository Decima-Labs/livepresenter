//! A playlist bundle: one file holding a playlist with the songs, imported themes, layouts and media
//! it uses, to carry it to another Mac's library. It is a zip whose `bundle.json` part is a
//! [`BundleManifest`] and whose `media/<id>/` parts are each media item's files as the engine
//! keeps them.

use std::collections::BTreeMap;

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::SetLoop;
use crate::layouts::Layout;
use crate::library::{
    Label, LayoutId, MediaId, MediaKind, Playlist, PlaylistId, Rotation, Scaling, SongId, Volume,
};
use crate::routes;
use crate::screens::NoteText;
use crate::songs::Song;
use crate::theme::{Theme, ThemeId};

/// The bundle format this engine writes and reads.
pub const BUNDLE_FORMAT: u32 = 1;
/// The manifest's part name inside a bundle.
pub const BUNDLE_MANIFEST: &str = "bundle.json";
/// The largest bundle written or read: a zip without its 64-bit extension can't count past it.
pub const BUNDLE_MAX_BYTES: u64 = u32::MAX as u64;
/// The header an exported bundle comes with, a JSON list of [`LeftOut`].
pub const LEFT_OUT_HEADER: &str = "x-left-out";

/// What a bundle holds, besides the media files themselves.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BundleManifest {
    pub format: u32,
    pub playlist: Playlist,
    /// Every song the playlist names.
    pub songs: Vec<Song>,
    /// Every imported theme those songs, their sections and the passages are set in; the starter
    /// themes are in every library, so they're left out.
    pub themes: Vec<Theme>,
    /// Every layout the playlist shows; absent when it shows none.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub layouts: Vec<Layout>,
    /// Every media item the playlist and its songs, themes and layouts show or play.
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
    /// How loud a video or sound item plays; absent when it plays as recorded.
    #[serde(default, skip_serializing_if = "Volume::is_full")]
    pub volume: Volume,
    /// Whether a video loops when it ends; absent when it follows the last `live loop`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub looping: Option<SetLoop>,
    /// The speaker notes that came with a presentation, by page.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub notes: BTreeMap<u32, NoteText>,
    /// The file names of a set of pictures, by page.
    #[serde(default, skip_serializing_if = "BTreeMap::is_empty")]
    pub titles: BTreeMap<u32, Label>,
    #[serde(default, skip_serializing_if = "Scaling::is_fit")]
    pub scaling: Scaling,
    #[serde(default, skip_serializing_if = "Rotation::is_none")]
    pub rotation: Rotation,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub flip: bool,
    /// Where a video starts playing; absent when it plays from its beginning.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start_ms: Option<u64>,
    /// Where a video stops playing; absent when it plays to its end.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub end_ms: Option<u64>,
}

/// What importing a bundle did: the playlist it made, and of the songs, themes and media the
/// bundle carried, which the library took and which it already held and kept as they were.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BundleImported {
    pub playlist: Playlist,
    pub added: BundleItems,
    pub kept: BundleItems,
    /// What the playlist and its new songs use that no bundle carries and this library lacks, each
    /// by its id; absent when it lacks nothing.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub lacks: Vec<LeftOut>,
}

/// Something a playlist or song uses that stays on the Mac that made it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct LeftOut {
    pub kind: LeftOutKind,
    /// Its name, or its id where this library doesn't hold it.
    pub name: String,
    /// Whether this library holds it.
    pub here: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum LeftOutKind {
    Timer,
    Layout,
    Macro,
    /// An imported translation; the bundled ones are on every Mac.
    Bible,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BundleItems {
    pub songs: Vec<SongId>,
    pub themes: Vec<ThemeId>,
    pub media: Vec<MediaId>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub layouts: Vec<LayoutId>,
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
        routes::BUNDLES.into(),
        json!({ "post": {
            "operationId": "playlist_import",
            "summary": "Imports a bundle another Mac exported: its playlist, and the songs, imported themes, layouts and media it carries that the library doesn't hold; what the library holds already is kept as it is. Refused whole, with nothing added, when any of it doesn't check out or the playlist's id is taken. `lacks` names the timers, macros and imported Bibles it uses that this library doesn't hold",
            "x-scope": "library:write",
            "x-cli": "playlist import",
            "requestBody": { "required": true, "content": { "application/zip": { "schema": { "type": "string", "contentMediaType": "application/zip", "maxLength": BUNDLE_MAX_BYTES } } } },
            "responses": {
                "200": { "description": "What the import added and kept", "content": { "application/json": { "schema": generator.subschema_for::<BundleImported>().to_value() } } },
                "default": problems,
            },
        }}),
    );
    paths.insert(
        routes::PLAYLIST_BUNDLE.into(),
        json!({ "get": {
            "operationId": "playlist_export",
            "summary": "A bundle of the playlist with the songs, imported themes, layouts and media it uses, to import on another Mac; refused while it uses a song, layout or media item the library doesn't hold. Timers, macros and imported Bibles aren't carried: the x-left-out header names those it uses, as a JSON list",
            "x-scope": "library:read",
            "x-cli": "playlist export",
            "parameters": [{
                "name": "id", "in": "path", "required": true,
                "schema": generator.subschema_for::<PlaylistId>().to_value(),
            }],
            "responses": {
                "200": { "description": "The bundle, a zip with a bundle.json manifest", "headers": { LEFT_OUT_HEADER: { "description": "What the playlist uses that the bundle doesn't carry", "content": { "application/json": { "schema": generator.subschema_for::<Vec<LeftOut>>().to_value() } } } }, "content": { "application/zip": { "schema": { "type": "string", "contentMediaType": "application/zip" } } } },
                "default": problems,
            },
        }}),
    );
}
