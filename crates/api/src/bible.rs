//! Importing Bible translations from the files other Bible software reads, and finding verses
//! in them by reference or by their words.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{BibleId, BibleSummary, Label, Number, Passage};
use crate::routes;

/// The largest file `POST /v1/library/bibles` reads: a whole canon as USFM with every footnote
/// and cross reference is about 15 MiB.
pub const BIBLE_FILE_MAX_BYTES: usize = 32 * 1024 * 1024;

/// Who a translation is and who may copy it, sent as the query of an import.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BibleImport {
    pub id: BibleId,
    pub name: Label,
    /// Who may copy it, such as "Public domain".
    pub license: Label,
}

impl From<BibleImport> for BibleSummary {
    fn from(import: BibleImport) -> Self {
        Self {
            id: import.id,
            name: import.name,
            license: import.license,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BibleImported {
    pub bible: BibleSummary,
    pub books: u32,
    pub verses: u32,
    /// Books in the file outside the 66-book canon, such as the Apocrypha, which were left out.
    pub skipped_books: u32,
}

/// The most verses one search answers with, and how many it answers with unless asked.
pub const SEARCH_HITS_MAX: u16 = 200;
pub const SEARCH_HITS_DEFAULT: u16 = 50;
/// The most words one search looks for.
pub const SEARCH_WORDS_MAX: usize = 8;

/// A reference to look up, sent to `POST /v1/library/bibles/{id}/lookup`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BibleLookup {
    /// Verses in one chapter, such as "John 3:16-18", "1 Cor 13", "Ps 23:1" or "Jude 3".
    pub reference: Label,
}

/// The verses a reference names, and the passage that cues them.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BibleVerses {
    pub bible: BibleId,
    /// The reference written out in full, such as "John 3:16-18".
    pub reference: String,
    pub passage: Passage,
    pub verses: Vec<BibleVerse>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BibleVerse {
    /// The chapter the verse is in, which changes along a passage such as John 3:16-4:2.
    pub chapter: Number,
    pub verse: Number,
    pub text: String,
}

/// Words to look for, sent to `POST /v1/library/bibles/{id}/search`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BibleSearch {
    /// Up to 8 words a verse must all have, in any order and any case. Each matches a word
    /// that starts with it, so "love" finds "loved" and "loveth".
    pub words: Label,
    /// How many verses to answer with, 1 to 200; 50 unless given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[schemars(range(min = 1, max = 200))]
    pub limit: Option<u16>,
}

/// The verses that have every word, in canon order.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BibleHits {
    pub bible: BibleId,
    pub hits: Vec<BibleHit>,
    /// More verses have every word than the limit let through.
    pub more: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BibleHit {
    /// Such as "John 3:16".
    pub reference: String,
    pub passage: Passage,
    pub text: String,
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
    let query = |name: &str, description: &str| json!({ "name": name, "in": "query", "required": true, "description": description, "schema": { "type": "string" } });
    if let Some(Value::Object(bibles)) = paths.get_mut(routes::BIBLES) {
        bibles.insert(
            "post".into(),
            json!({
                "operationId": "bible_import",
                "summary": "Import a translation from a USFM, OSIS or Zefania file; one with the id of a translation already there is refused",
                "x-scope": "library:write",
                "x-cli": "bible import",
                "parameters": [
                    query("id", "The id it is cued by, such as kjv"),
                    query("name", "Its full name, such as King James Version"),
                    query("license", "Who may copy it, such as Public domain"),
                ],
                "requestBody": { "required": true, "content": { "application/octet-stream": {
                    "schema": { "type": "string", "format": "binary", "maxLength": BIBLE_FILE_MAX_BYTES },
                } } },
                "responses": ok("What was imported", generator.subschema_for::<BibleImported>().to_value()),
            }),
        );
    }
    let id = json!({ "name": "id", "in": "path", "required": true, "schema": generator.subschema_for::<BibleId>().to_value() });
    let read = |operation: &str, summary: &str, cli: &str, body: Value, answer: (&str, Value)| {
        json!({ "post": {
            "operationId": operation,
            "summary": summary,
            "x-scope": "library:read",
            "x-cli": cli,
            "parameters": [id.clone()],
            "requestBody": { "required": true, "content": { "application/json": { "schema": body } } },
            "responses": ok(answer.0, answer.1),
        }})
    };
    paths.insert(
        routes::BIBLE_LOOKUP.into(),
        read(
            "bible_lookup",
            "Read the verses a reference such as John 3:16-18 names, with the passage that cues them",
            "bible lookup",
            generator.subschema_for::<BibleLookup>().to_value(),
            ("The verses", generator.subschema_for::<BibleVerses>().to_value()),
        ),
    );
    paths.insert(
        routes::BIBLE_SEARCH.into(),
        read(
            "bible_search",
            "Find the verses that have every one of some words, in canon order",
            "bible search",
            generator.subschema_for::<BibleSearch>().to_value(),
            (
                "The verses found",
                generator.subschema_for::<BibleHits>().to_value(),
            ),
        ),
    );
    paths.insert(
        routes::BIBLE.into(),
        json!({ "delete": {
            "operationId": "bible_delete",
            "summary": "Delete a translation",
            "x-scope": "library:write",
            "x-cli": "bible delete",
            "parameters": [id],
            "responses": ok("The translation that was deleted", generator.subschema_for::<BibleSummary>().to_value()),
        }}),
    );
}
