//! Finding songs across the library by their words, title, author or CCLI number.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{Label, SongId};
use crate::routes;

pub const SONG_HITS_MAX: u16 = 200;
pub const SONG_HITS_DEFAULT: u16 = 50;

/// Words to look for, sent to `POST /v1/library/song-find`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SongFind {
    /// Up to 8 words a slide, or the song's title, author and CCLI number together, must all
    /// have, in any order and any case. Each matches a word that starts with it, so "grac" finds
    /// "Grace" and "12345" finds CCLI 1234567.
    pub words: Label,
    /// How many songs to answer with, 1 to 200; 50 unless given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[schemars(range(min = 1, max = 200))]
    pub limit: Option<u16>,
}

/// The songs found: those whose title, author or CCLI number has every word first, then those
/// with a slide that does, each in title order.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SongHits {
    pub hits: Vec<SongHit>,
    /// More songs have every word than the limit let through.
    pub more: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SongHit {
    pub song: SongId,
    pub title: Label,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ccli: Option<u32>,
    /// The first slide, counting from 0 in the order the song is sung, with every word; left out
    /// when only the title, author or CCLI number has them.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub slide: Option<u32>,
    /// That slide's words, in the language that has the wanted ones.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub words: Option<String>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    paths.insert(
        routes::SONG_FIND.into(),
        json!({ "post": {
            "operationId": "song_find",
            "summary": "Find the songs whose words, title, author or CCLI number have every one of some words, with the first slide that has them",
            "x-scope": "library:read",
            "x-cli": "song find",
            "requestBody": { "required": true, "content": { "application/json": {
                "schema": generator.subschema_for::<SongFind>().to_value(),
            } } },
            "responses": {
                "200": { "description": "The songs found", "content": { "application/json": {
                    "schema": generator.subschema_for::<SongHits>().to_value(),
                } } },
                "default": problems,
            },
        } }),
    );
}
