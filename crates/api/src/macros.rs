//! Macros: one command that runs a stored list of commands in order, such as starting the
//! sermon timer and clearing the words for the talk.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::command::{Command, LiveCmd};
use crate::library::{Cue, Label, MacroId};
use crate::routes;

pub const MACROS_MAX: usize = 100;
pub const MACRO_STEPS_MAX: usize = 32;

/// A stored list of commands that one `run_macro` runs in order.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Macro {
    pub id: MacroId,
    pub name: Label,
    pub commands: MacroSteps,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MacroList {
    pub macros: Vec<Macro>,
}

/// A macro an item or slide set off as it went live that didn't finish.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MacroStopped {
    pub r#macro: MacroId,
    /// Which step was refused and why, or that the macro is gone.
    pub detail: String,
    /// How many have stopped since the engine started, so the same one stopping again shows.
    pub count: u32,
}

/// The macro a `run_macro` runs.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MacroRef {
    pub r#macro: MacroId,
}

/// A macro's commands: 1 to 32, none of them running a macro, so a macro can't run itself.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "Vec<Command>", into = "Vec<Command>")]
pub struct MacroSteps(Vec<Command>);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum MacroError {
    #[error("a macro runs 1 to {MACRO_STEPS_MAX} commands")]
    Count,
    #[error("a macro can't run a macro")]
    Nested,
}

impl MacroSteps {
    #[must_use]
    pub fn commands(&self) -> &[Command] {
        &self.0
    }

    /// The items its steps put up, each with its step's place.
    pub fn cues_mut(&mut self) -> impl Iterator<Item = (usize, &mut Cue)> {
        self.0
            .iter_mut()
            .enumerate()
            .filter_map(|(at, command)| match command {
                Command::Live(LiveCmd::ShowCue(show)) => Some((at, &mut show.cue)),
                Command::Live(_) => None,
            })
    }
}

impl TryFrom<Vec<Command>> for MacroSteps {
    type Error = MacroError;

    fn try_from(commands: Vec<Command>) -> Result<Self, MacroError> {
        if !(1..=MACRO_STEPS_MAX).contains(&commands.len()) {
            return Err(MacroError::Count);
        }
        if commands
            .iter()
            .any(|command| matches!(command, Command::Live(LiveCmd::RunMacro(_))))
        {
            return Err(MacroError::Nested);
        }
        Ok(Self(commands))
    }
}

impl From<MacroSteps> for Vec<Command> {
    fn from(steps: MacroSteps) -> Self {
        steps.0
    }
}

impl JsonSchema for MacroSteps {
    fn schema_name() -> Cow<'static, str> {
        "MacroSteps".into()
    }

    fn json_schema(generator: &mut SchemaGenerator) -> Schema {
        let command = generator.subschema_for::<Command>().to_value();
        json_schema!({
            "type": "array",
            "items": command,
            "minItems": 1,
            "maxItems": MACRO_STEPS_MAX,
            "description": "The commands the macro runs in order, each as POST /v1/commands takes it; none may run a macro",
        })
    }
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let stored = generator.subschema_for::<Macro>().to_value();
    let ok = |description: &str, schema: &Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let body = json!({ "required": true, "content": { "application/json": { "schema": stored } } });
    let id = json!([{ "name": "id", "in": "path", "required": true, "schema": generator.subschema_for::<MacroId>().to_value() }]);
    let write = |name: &str, summary: &str, leaf: &str, said: &str, extra: &[(&str, &Value)]| {
        let mut operation = json!({
            "operationId": name,
            "summary": summary,
            "x-scope": "library:write",
            "x-cli": format!("macro {leaf}"),
            "responses": ok(said, &stored),
        });
        if let Value::Object(fields) = &mut operation {
            for (key, value) in extra {
                fields.insert((*key).into(), (*value).clone());
            }
        }
        operation
    };
    paths.insert(
        routes::MACROS.into(),
        json!({
            "get": {
                "operationId": "macros",
                "summary": "List the macros, each a list of commands one run_macro runs in order",
                "x-scope": "library:read",
                "x-cli": "macro list",
                "responses": ok("The macros", &generator.subschema_for::<MacroList>().to_value()),
            },
            "post": write("macro_add", "Add a macro; one with the id of a macro already there is refused", "add", "The macro as stored", &[("requestBody", &body)]),
        }),
    );
    paths.insert(
        routes::MACRO.into(),
        json!({
            "put": write("macro_update", "Replace a macro; the id in the body must be the one in the path", "update", "The macro as stored", &[("requestBody", &body), ("parameters", &id)]),
            "delete": write("macro_delete", "Delete a macro", "delete", "The macro that was deleted", &[("parameters", &id)]),
        }),
    );
}
