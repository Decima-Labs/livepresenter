//! Songs that look like copies of each other, as bringing over years of another program's files
//! leaves them: "Amazing Grace", "Amazing Grace (2)" and "AMAZING GRACE - new".

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{Label, MergeId, SongId};
use crate::routes;
use crate::songs::Song;

/// Songs one merge folds into the song kept.
pub const MERGE_MAX: usize = 20;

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

/// Songs to fold into one, sent to `POST /v1/library/song-merge`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SongMerge {
    /// The song kept.
    pub keep: SongId,
    /// 1 to 20 other songs folded into it and taken out of the library. A CCLI number, author,
    /// copyright, notes, theme or background the kept song lacks comes from the first that has
    /// one. Their sections whose words the kept song lacks are added to it, chords and a
    /// translation it lacks are copied onto the section they fit, or added with a section of
    /// their own when they fit none, and each order they're sung in that the kept song lacks becomes one of
    /// its named arrangements. Every playlist item, macro step and countdown that cued them cues
    /// the kept song instead, in the same order of sections.
    #[schemars(length(min = 1, max = 20))]
    pub merge: Vec<SongId>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SongMerged {
    /// The kept song as it now is.
    pub song: Song,
    /// How many playlist items now cue the kept song in place of a merged one.
    pub moved: u32,
    /// How many macro steps now cue the kept song in place of a merged one.
    #[serde(default)]
    pub macro_steps: u32,
    /// Sent to `POST /v1/library/song-merge/undo`, puts back the songs and what cued them.
    pub undo: MergeId,
}

/// A merge to take back, sent to `POST /v1/library/song-merge/undo`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MergeUndo {
    pub undo: MergeId,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MergeUndone {
    /// The kept song as it now is: as before the merge, unless it was edited since.
    pub song: Song,
    /// The merged songs, back in the library.
    pub back: Vec<SongId>,
    /// How many playlist items cue their old song again; an item changed since the merge stays.
    pub moved: u32,
    /// How many macro steps cue their old song again; a step changed since the merge stays.
    #[serde(default)]
    pub macro_steps: u32,
    /// Set when the kept song was edited after the merge, so it stays as edited, with what came
    /// from the merged songs still in it.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub edited: bool,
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
    paths.insert(
        routes::SONG_MERGE.into(),
        json!({ "post": {
            "operationId": "song_merge",
            "summary": "Fold copies of a song into the one kept, moving every playlist item and macro step over and keeping their other arrangements and translations",
            "x-scope": "library:write",
            "x-cli": "song merge",
            "requestBody": { "required": true, "content": { "application/json": {
                "schema": generator.subschema_for::<SongMerge>().to_value(),
            } } },
            "responses": {
                "200": { "description": "The kept song and how to undo the merge", "content": { "application/json": {
                    "schema": generator.subschema_for::<SongMerged>().to_value(),
                } } },
                "default": problems,
            },
        } }),
    );
    paths.insert(
        routes::SONG_MERGE_UNDO.into(),
        json!({ "post": {
            "operationId": "song_merge_undo",
            "summary": "Take back a merge of songs: the kept song as it was, the merged songs back and their playlist items and macro steps cueing them again",
            "x-scope": "library:write",
            "x-cli": "song merge-undo",
            "requestBody": { "required": true, "content": { "application/json": {
                "schema": generator.subschema_for::<MergeUndo>().to_value(),
            } } },
            "responses": {
                "200": { "description": "What was put back", "content": { "application/json": {
                    "schema": generator.subschema_for::<MergeUndone>().to_value(),
                } } },
                "default": problems,
            },
        } }),
    );
}
