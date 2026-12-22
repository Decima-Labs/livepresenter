//! How a tool is put to an assistant: its arguments cut to a size any assistant can hold, and the
//! API's pointers to CLI commands and routes named as the tools that do the same.

use std::sync::LazyLock;

use serde_json::{Map, Value, json};

use super::{Tool, operations};

/// Arguments longer than this are outlined in tools/list; `tool_schema` gives them whole.
const LISTED_BYTES: usize = 2500;
const OUTLINED: &str = ". Its arguments are only outlined here; tool_schema gives them in full";

/// Each CLI command and route a tool stands for, longest first, with that tool.
static POINTERS: LazyLock<Vec<(String, String)>> = LazyLock::new(|| {
    let mut pointers: Vec<(String, String)> = Tool::all()
        .into_iter()
        .filter_map(|tool| Some((tool.name(), operations::by_id(tool.serves()?)?)))
        .flat_map(|(name, operation)| {
            operation
                .pointers()
                .map(move |pointer| (pointer, format!("the {name} tool")))
        })
        .collect();
    pointers.sort_by_key(|(pointer, _)| std::cmp::Reverse(pointer.len()));
    pointers
});

fn pointed(text: &str) -> String {
    POINTERS
        .iter()
        .fold(text.to_owned(), |text, (pointer, tool)| {
            text.replace(pointer, tool)
        })
}

/// A refusal's words, for a reader with tools and no terminal.
pub(crate) fn refusal(text: &str) -> String {
    let text = pointed(text);
    if text.contains("livepresenter ") {
        format!("{text}. That command is for a person to run, not an assistant")
    } else {
        text
    }
}

/// `tool` with its arguments in full.
pub(crate) fn whole(tool: Tool) -> Value {
    let mut described = tool.describe();
    reword(&mut described);
    described
}

fn reword(value: &mut Value) {
    match value {
        Value::Object(object) => {
            for (key, value) in object {
                match value {
                    Value::String(text) if key == "description" => *text = pointed(text),
                    value => reword(value),
                }
            }
        }
        Value::Array(items) => items.iter_mut().for_each(reword),
        _ => {}
    }
}

/// `tool` as tools/list gives it: arguments too long for the list are cut to the deepest outline
/// that fits.
pub(crate) fn listed(tool: Tool) -> Value {
    let mut described = whole(tool);
    let Some(object) = described.as_object_mut() else {
        return described;
    };
    let Some(schema) = object
        .get("inputSchema")
        .filter(|schema| schema.to_string().len() > LISTED_BYTES)
    else {
        return described;
    };
    let outline = (2..=8)
        .rev()
        .map(|depth| cut(schema, depth))
        .find(|outline| outline.to_string().len() <= LISTED_BYTES)
        .unwrap_or_else(|| cut(schema, 1));
    let description = object
        .get("description")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let description = format!("{description}{OUTLINED}");
    object.insert("description".into(), json!(description));
    object.insert("inputSchema".into(), outline);
    described
}

/// `schema` down to `depth` levels. What is below them is left open rather than closed, so an
/// outline never refuses arguments the whole schema takes. `oneOf` becomes `anyOf`, since choices
/// cut alike all take the same value.
fn cut(schema: &Value, depth: usize) -> Value {
    let Value::Object(object) = schema else {
        return schema.clone();
    };
    let below = |value: &Value| cut(value, depth.saturating_sub(1));
    let mut kept = Map::new();
    for (key, value) in object {
        let value = match (key.as_str(), value) {
            ("$ref" | "$defs", _) => continue,
            (
                "properties"
                | "required"
                | "additionalProperties"
                | "items"
                | "oneOf"
                | "anyOf"
                | "allOf",
                _,
            ) if depth == 0 => continue,
            ("properties", Value::Object(properties)) => properties
                .iter()
                .map(|(name, value)| (name.clone(), below(value)))
                .collect(),
            ("oneOf" | "anyOf" | "allOf", Value::Array(schemas)) => {
                schemas.iter().map(below).collect()
            }
            ("items" | "additionalProperties", value) => below(value),
            (_, value) => value.clone(),
        };
        let key = match key.as_str() {
            "oneOf" => "anyOf",
            key => key,
        };
        kept.insert(key.to_owned(), value);
    }
    Value::Object(kept)
}
