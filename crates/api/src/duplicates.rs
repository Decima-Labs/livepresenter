//! Songs that look like copies of each other, as bringing over years of another program's files
//! leaves them: "Amazing Grace", "Amazing Grace (2)" and "AMAZING GRACE - new".

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{Label, SongId};
use crate::routes;

/// The library's likely copies, answered by `GET /v1/library/song-duplicates`, in the order of
/// each group's first song's title.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SongDuplicates {
    pub groups: Vec<DuplicateGroup>,
}

/// Songs that look like one song. Two songs belong together when they have the same CCLI number,
/// or when neither has a different one, their titles match once case, brackets, a " - " tail and
/// a trailing "copy" or "new" are set aside, and at least half their words run alike.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DuplicateGroup {
    pub why: DuplicateWhy,
    /// The song to keep first: the one most playlist items cue, then the one with the most
    /// arrangements, then the most sections, then the shortest title.
    pub songs: Vec<DuplicateSong>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum DuplicateWhy {
    /// Every song in the group has the same CCLI number.
    Ccli,
    /// The songs' titles match and their words run alike.
    TitleAndWords,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DuplicateSong {
    pub song: SongId,
    pub title: Label,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ccli: Option<u32>,
    /// How many playlist items cue it.
    pub cued: u32,
    /// How alike its words run to the first song's, 0 to 100, by pairs of words in a row.
    pub alike: u8,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    paths.insert(
        routes::SONG_DUPLICATES.into(),
        json!({ "get": {
            "operationId": "song_duplicates",
            "summary": "List the songs that look like copies of each other, by CCLI number or by title and words, the one to keep first",
            "x-scope": "library:read",
            "x-cli": "song duplicates",
            "responses": {
                "200": { "description": "The likely copies", "content": { "application/json": {
                    "schema": generator.subschema_for::<SongDuplicates>().to_value(),
                } } },
                "default": problems,
            },
        } }),
    );
}
