use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{Cue, Label, PlaylistId, TemplateId};
use crate::routes;

pub const TEMPLATES_MAX: usize = 200;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlaylistTemplate {
    pub id: TemplateId,
    pub name: Label,
    pub items: Vec<Cue>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder: Option<Label>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlaylistTemplateList {
    pub templates: Vec<PlaylistTemplate>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TemplateSave {
    pub id: TemplateId,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub name: Option<Label>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TemplateUse {
    pub id: PlaylistId,
    pub name: Label,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder: Option<Label>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let template = generator.subschema_for::<PlaylistTemplate>().to_value();
    let playlist = generator
        .subschema_for::<crate::library::Playlist>()
        .to_value();
    let responses = |description: &str, schema: Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let body = |schema: Value| json!({ "required": true, "content": { "application/json": { "schema": schema } } });
    let id = json!({
        "name": "id", "in": "path", "required": true,
        "schema": generator.subschema_for::<TemplateId>().to_value(),
    });
    let playlist_id = json!({
        "name": "id", "in": "path", "required": true,
        "schema": generator.subschema_for::<PlaylistId>().to_value(),
    });
    paths.insert(
        routes::PLAYLIST_TEMPLATES.into(),
        json!({
            "get": {
                "operationId": "playlist_templates",
                "summary": "List the playlist templates a new service can start from",
                "x-scope": "library:read",
                "x-cli": "playlist template list",
                "responses": responses(
                    "The playlist templates",
                    generator.subschema_for::<PlaylistTemplateList>().to_value(),
                ),
            },
        }),
    );
    if let Some(Value::Object(list)) = paths.get_mut(routes::PLAYLIST_TEMPLATES) {
        list.insert(
            "post".into(),
            json!({
                "operationId": "playlist_template_create",
                "summary": "Save a playlist template; one with the id of a template already there is refused",
                "x-scope": "library:write",
                "x-cli": "playlist template create",
                "requestBody": body(template.clone()),
                "responses": responses("The template as stored", template.clone()),
            }),
        );
    }
    paths.insert(
        routes::PLAYLIST_TEMPLATE.into(),
        json!({
            "get": {
                "operationId": "playlist_template",
                "summary": "Read one playlist template",
                "x-scope": "library:read",
                "x-cli": "playlist template show",
                "parameters": [id.clone()],
                "responses": responses("The template", template.clone()),
            },
            "delete": {
                "operationId": "playlist_template_delete",
                "summary": "Delete a playlist template; playlists made from it stay",
                "x-scope": "library:write",
                "x-cli": "playlist template delete",
                "parameters": [id.clone()],
                "responses": responses("The template that was deleted", template.clone()),
            },
        }),
    );
    paths.insert(
        routes::PLAYLIST_TEMPLATE_SAVE.into(),
        json!({
            "post": {
                "operationId": "playlist_template_save",
                "summary": "Save a playlist as a template, copying its items",
                "x-scope": "library:write",
                "x-cli": "playlist template save",
                "parameters": [playlist_id],
                "requestBody": body(generator.subschema_for::<TemplateSave>().to_value()),
                "responses": responses("The template as stored", template),
            },
        }),
    );
    paths.insert(
        routes::PLAYLIST_TEMPLATE_USE.into(),
        json!({
            "post": {
                "operationId": "playlist_template_use",
                "summary": "Start a new playlist from a template, copying its items",
                "x-scope": "library:write",
                "x-cli": "playlist template use",
                "parameters": [id],
                "requestBody": body(generator.subschema_for::<TemplateUse>().to_value()),
                "responses": responses("The playlist as stored", playlist),
            },
        }),
    );
}
