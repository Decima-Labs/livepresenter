//! A tool for every operation in the API document that an agent's token may reach and no
//! hand-written tool already serves. They are read from the document the engine itself is
//! built against, so a route added to the API reaches assistants with no change here.

use std::collections::BTreeMap;
use std::sync::LazyLock;

use livepresenter_api::Scope;
use livepresenter_api::client::{Answer, Client, Request, Sent, path_segment};
use serde::Deserialize;
use serde_json::{Map, Value, json};

use super::paths::{self, Roots};
use super::{as_image_bytes, refused};

/// The operations no generated tool stands for: `command` takes every live command, which have
/// tools of their own, and `openapi` is this document. `settings_set` and `media_settings` put
/// back to its default whatever they aren't given, so an assistant has `settings_change` and
/// `media_settings_change` in their place.
const LEFT_OUT: [&str; 4] = ["command", "openapi", "settings_set", "media_settings"];
const READ_SCOPES: [Scope; 2] = [Scope::LibraryRead, Scope::LiveView];
/// The POSTs that replace or remove something already there, as every PUT, PATCH and DELETE may.
const REPLACES: [&str; 4] = ["backup_restore", "song_merge", "media_relink", "media_swap"];
const SCHEMAS: &str = "#/components/schemas/";
const DEFS: &str = "#/$defs/";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Verb {
    Get,
    Post,
    Put,
    Patch,
    Delete,
}

#[derive(Debug, PartialEq, Eq)]
enum Place {
    Path,
    Query,
}

#[derive(Debug, PartialEq, Eq)]
struct Param {
    name: String,
    place: Place,
    required: bool,
    schema: Value,
}

#[derive(Debug, PartialEq, Eq)]
enum Body {
    None,
    Json(Value),
    File { media: String },
}

#[derive(Debug, PartialEq, Eq)]
pub(crate) struct Operation {
    pub(crate) id: String,
    verb: Verb,
    path: String,
    pub(crate) summary: String,
    pub(crate) scope: Option<Scope>,
    cli: Option<String>,
    people_only: bool,
    params: Vec<Param>,
    body: Body,
    /// The media type of an answer that is neither JSON nor a PNG, which goes to a file.
    saved: Option<String>,
}

struct Document {
    operations: Vec<Operation>,
    schemas: Map<String, Value>,
}

static DOCUMENT: LazyLock<Document> = LazyLock::new(|| {
    let document = livepresenter_api::openapi::document();
    let schemas = document
        .pointer("/components/schemas")
        .and_then(Value::as_object)
        .cloned()
        .unwrap_or_default();
    let mut operations = Vec::new();
    for (path, item) in document
        .get("paths")
        .and_then(Value::as_object)
        .into_iter()
        .flatten()
    {
        for (method, operation) in item.as_object().into_iter().flatten() {
            if let Some(operation) = Operation::read(path, method, operation) {
                operations.push(operation);
            }
        }
    }
    Document {
        operations,
        schemas,
    }
});

/// Every operation in the document an agent may reach, whether or not another tool serves it. An
/// agent's token never holds `admin`, and a people-only operation refuses it whatever it holds.
pub(crate) fn reachable() -> impl Iterator<Item = &'static Operation> {
    DOCUMENT.operations.iter().filter(|operation| {
        !LEFT_OUT.contains(&operation.id.as_str())
            && operation.scope != Some(Scope::Admin)
            && !operation.people_only
    })
}

pub(crate) fn by_id(id: &str) -> Option<&'static Operation> {
    DOCUMENT
        .operations
        .iter()
        .find(|operation| operation.id == id)
}

impl Operation {
    fn read(path: &str, method: &str, operation: &Value) -> Option<Self> {
        let verb = match method {
            "get" => Verb::Get,
            "post" => Verb::Post,
            "put" => Verb::Put,
            "patch" => Verb::Patch,
            "delete" => Verb::Delete,
            _ => return None,
        };
        let text = |key: &str| {
            operation
                .get(key)
                .and_then(Value::as_str)
                .map(str::to_owned)
        };
        let mut params = Vec::new();
        for param in operation
            .get("parameters")
            .and_then(Value::as_array)
            .into_iter()
            .flatten()
        {
            let place = match param.get("in").and_then(Value::as_str)? {
                "path" => Place::Path,
                "query" => Place::Query,
                _ => return None,
            };
            let mut schema = param.get("schema").cloned().unwrap_or_else(|| json!({}));
            if let (Some(described), Some(schema)) =
                (param.get("description"), schema.as_object_mut())
            {
                schema.insert("description".into(), described.clone());
            }
            params.push(Param {
                name: param.get("name").and_then(Value::as_str)?.to_owned(),
                place,
                required: place_required(param),
                schema,
            });
        }
        let body = match operation
            .pointer("/requestBody/content")
            .and_then(Value::as_object)
            .and_then(|content| content.iter().next())
        {
            None => Body::None,
            Some((media, content)) if media == "application/json" => {
                Body::Json(content.get("schema").cloned().unwrap_or_else(|| json!({})))
            }
            Some((media, _)) => Body::File {
                media: media.clone(),
            },
        };
        let saved = operation
            .pointer("/responses/200/content")
            .and_then(Value::as_object)
            .and_then(|content| content.keys().next())
            .filter(|media| *media != "application/json" && *media != "image/png")
            .cloned();
        Some(Self {
            id: text("operationId")?,
            verb,
            path: path.to_owned(),
            summary: text("summary").unwrap_or_default(),
            scope: operation
                .get("x-scope")
                .and_then(|scope| Scope::deserialize(scope).ok()),
            cli: text("x-cli"),
            people_only: operation.get("x-people-only") == Some(&Value::Bool(true)),
            params,
            body,
            saved,
        })
    }

    /// How the API's own words point a reader at this operation: its CLI command and its route.
    pub(crate) fn pointers(&self) -> impl Iterator<Item = String> {
        let verb = match self.verb {
            Verb::Get => "GET",
            Verb::Post => "POST",
            Verb::Put => "PUT",
            Verb::Patch => "PATCH",
            Verb::Delete => "DELETE",
        };
        let command = self.cli.as_ref().map(|cli| format!("livepresenter {cli}"));
        command
            .into_iter()
            .chain([format!("`{verb} {}`", self.path)])
    }

    pub(crate) fn describe(&self) -> Value {
        let mut properties = Map::new();
        let mut required = Vec::new();
        for param in &self.params {
            properties.insert(param.name.clone(), param.schema.clone());
            if param.required {
                required.push(param.name.clone());
            }
        }
        match &self.body {
            Body::None => {}
            Body::Json(schema) => {
                let mut schema = schema.clone();
                if let Some(schema) = schema.as_object_mut() {
                    schema.insert("description".into(), json!("The request's JSON body"));
                }
                properties.insert("body".into(), schema);
                required.push("body".into());
            }
            Body::File { media } => {
                properties.insert(
                    "file".into(),
                    json!({
                        "type": "string",
                        "description": format!("The absolute path of a file inside the engine home or the assistant's working folder to send, as {media}"),
                    }),
                );
                required.push("file".into());
            }
        }
        if let Some(media) = &self.saved {
            properties.insert(
                "save_to".into(),
                json!({
                    "type": "string",
                    "description": format!("The absolute path of a new file inside the engine home or the assistant's working folder to write the {media} answer to; a file already there is never replaced"),
                }),
            );
            required.push("save_to".into());
        }
        let mut schema = json!({
            "type": "object",
            "properties": properties,
            "required": required,
            "additionalProperties": false,
        });
        let defs = definitions(&mut schema);
        if !defs.is_empty()
            && let Some(object) = schema.as_object_mut()
        {
            object.insert("$defs".into(), Value::Object(defs));
        }
        let mut description = self.summary.clone();
        if self.scope == Some(Scope::LiveControl) {
            description.push_str(
                ". This changes what the congregation sees or hears, so it works only while a person in the booth has let AI run the screens",
            );
        }
        let read_only =
            self.verb == Verb::Get || self.scope.is_some_and(|scope| READ_SCOPES.contains(&scope));
        let replaces = matches!(self.verb, Verb::Put | Verb::Patch | Verb::Delete)
            || REPLACES.contains(&self.id.as_str());
        json!({
            "name": self.id,
            "description": description,
            "inputSchema": schema,
            "annotations": {
                "readOnlyHint": read_only,
                "destructiveHint": !read_only && replaces,
                "idempotentHint": self.verb != Verb::Post,
                "openWorldHint": false,
            },
        })
    }

    pub(crate) fn call(&self, client: &Client, arguments: &Value, roots: &Roots) -> Value {
        match self.request(client, arguments, roots) {
            Ok(result) | Err(result) => result,
        }
    }

    fn request(&self, client: &Client, arguments: &Value, roots: &Roots) -> Result<Value, Value> {
        let name = &self.id;
        let given = arguments.as_object().cloned().unwrap_or_default();
        let known = |key: &str| {
            self.params.iter().any(|param| param.name == key)
                || (key == "body" && matches!(self.body, Body::Json(_)))
                || (key == "file" && matches!(self.body, Body::File { .. }))
                || (key == "save_to" && self.saved.is_some())
        };
        if let Some(stranger) = given.keys().find(|key| !known(key)) {
            return Err(refused(&format!(
                "{name} takes no argument {stranger}; tool_schema gives its arguments"
            )));
        }
        let mut path = self.path.clone();
        let mut query = Vec::new();
        for param in &self.params {
            let Some(value) = given.get(&param.name) else {
                if param.required {
                    return Err(refused(&format!("{name} needs {}", param.name)));
                }
                continue;
            };
            let value = match value {
                Value::String(text) => text.clone(),
                Value::Number(number) => number.to_string(),
                Value::Bool(flag) => flag.to_string(),
                _ => {
                    return Err(refused(&format!(
                        "{name}'s {} is a string, number or true or false",
                        param.name
                    )));
                }
            };
            match param.place {
                Place::Path => {
                    path = path.replace(&format!("{{{}}}", param.name), &path_segment(&value));
                }
                Place::Query => query.push(format!("{}={}", param.name, path_segment(&value))),
            }
        }
        if !query.is_empty() {
            path = format!("{path}?{}", query.join("&"));
        }
        let sent = match &self.body {
            Body::None => Sent::Nothing,
            Body::Json(_) => Sent::Json(
                given
                    .get("body")
                    .cloned()
                    .ok_or_else(|| refused(&format!("{name} needs body")))?,
            ),
            Body::File { media } => Sent::File {
                media: media.clone(),
                file: paths::open_to_send(roots, name, given.get("file"))?,
            },
        };
        let request = match self.verb {
            Verb::Get => Request::Get,
            Verb::Delete => Request::Delete,
            Verb::Post => Request::Post(sent),
            Verb::Put => Request::Put(sent),
            Verb::Patch => Request::Patch(sent),
        };
        let Some(media) = &self.saved else {
            return Ok(answered(client.call(&path, request, None)));
        };
        let out = given
            .get("save_to")
            .and_then(Value::as_str)
            .ok_or_else(|| {
                refused(&format!(
                    "{name} needs save_to, a path to write the {media} to"
                ))
            })?;
        let out = paths::prepare_save(roots, name, out)?;
        let mut file = paths::create_save(name, &out)?;
        let outcome = client.call(&path, request, Some(&mut file));
        if outcome.is_err() {
            drop(file);
            let _ = std::fs::remove_file(&out);
        }
        Ok(answered(outcome))
    }
}

fn place_required(param: &Value) -> bool {
    param.get("in").and_then(Value::as_str) == Some("path")
        || param.get("required").and_then(Value::as_bool) == Some(true)
}

fn answered(outcome: Result<Answer, livepresenter_api::client::ClientError>) -> Value {
    match outcome {
        Ok(Answer::Json(Value::Null)) => json!({ "content": [{ "type": "text", "text": "done" }] }),
        Ok(Answer::Json(value)) => {
            json!({ "content": [{ "type": "text", "text": value.to_string() }] })
        }
        Ok(Answer::Bytes { media, bytes }) if media.starts_with("image/png") => {
            as_image_bytes(&bytes)
        }
        Ok(Answer::Bytes { media, bytes }) => refused(&format!(
            "the engine answered {} bytes of {media}, which this tool can't show",
            bytes.len()
        )),
        Ok(Answer::Saved { media, size }) => json!({ "content": [{
            "type": "text",
            "text": format!("wrote {size} bytes of {media}"),
        }] }),
        Err(failure) => refused(&failure.to_string()),
    }
}

/// `schema` with each definition it names written in place, as the hand-written tools' are,
/// since not every assistant follows a reference. A definition that holds itself stays a
/// reference into the `$defs` gathered with it.
fn definitions(schema: &mut Value) -> Map<String, Value> {
    let mut wanted = Vec::new();
    *schema = inline(schema, &mut Vec::new(), &mut wanted);
    let mut found = BTreeMap::new();
    while let Some(name) = wanted.pop() {
        if found.contains_key(&name) {
            continue;
        }
        let Some(definition) = DOCUMENT.schemas.get(&name) else {
            continue;
        };
        let definition = inline(definition, &mut vec![name.clone()], &mut wanted);
        found.insert(name, definition);
    }
    found.into_iter().collect()
}

fn inline(schema: &Value, within: &mut Vec<String>, wanted: &mut Vec<String>) -> Value {
    match schema {
        Value::Object(object) => {
            let named = object
                .get("$ref")
                .and_then(Value::as_str)
                .and_then(|text| text.strip_prefix(SCHEMAS));
            let rest: Map<String, Value> = object
                .iter()
                .filter(|(key, _)| *key != "$ref")
                .map(|(key, value)| (key.clone(), inline(value, within, wanted)))
                .collect();
            let Some(name) = named else {
                return Value::Object(rest);
            };
            let found = DOCUMENT.schemas.get(name);
            if within.iter().any(|held| held == name) || found.is_none() {
                wanted.push(name.to_owned());
                let mut kept = rest;
                kept.insert("$ref".into(), json!(format!("{DEFS}{name}")));
                return Value::Object(kept);
            }
            within.push(name.to_owned());
            let expanded = found.map_or(Value::Null, |found| inline(found, within, wanted));
            within.pop();
            match expanded {
                Value::Object(mut expanded) => {
                    expanded.extend(rest);
                    Value::Object(expanded)
                }
                other => other,
            }
        }
        Value::Array(items) => Value::Array(
            items
                .iter()
                .map(|item| inline(item, within, wanted))
                .collect(),
        ),
        other => other.clone(),
    }
}
