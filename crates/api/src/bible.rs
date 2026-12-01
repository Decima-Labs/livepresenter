//! Importing Bible translations from the files other Bible software reads.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{BibleId, BibleSummary, Label};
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
    paths.insert(
        routes::BIBLE.into(),
        json!({ "delete": {
            "operationId": "bible_delete",
            "summary": "Delete a translation",
            "x-scope": "library:write",
            "x-cli": "bible delete",
            "parameters": [{ "name": "id", "in": "path", "required": true, "schema": generator.subschema_for::<BibleId>().to_value() }],
            "responses": ok("The translation that was deleted", generator.subschema_for::<BibleSummary>().to_value()),
        }}),
    );
}
