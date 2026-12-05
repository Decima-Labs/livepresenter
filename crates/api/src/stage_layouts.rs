//! Stage layouts: where the current and next slides, the clock, a timer, the notes, the message,
//! the playlist's next item and the video's time left sit on the stage screen, as ProPresenter's
//! stage layouts place them. One is in use at a time; with none, the stage screen keeps its own
//! arrangement.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::command::{Operation, Scope};
use crate::layouts::Frame;
use crate::library::{Label, StageLayoutId, TimerId};
use crate::routes;
use crate::theme::{CANVAS_HEIGHT, CANVAS_WIDTH};

pub const STAGE_LAYOUTS_MAX: usize = 100;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StageLayout {
    pub id: StageLayoutId,
    pub name: Label,
    pub boxes: StageBoxes,
    /// The timer its timer box shows; left out, the first started one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timer: Option<TimerId>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StageLayoutList {
    pub layouts: Vec<StageLayout>,
}

/// One part of the stage screen and the box it fills, in pixels of the 1920 by 1080 stage screen.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StageBox {
    pub part: StagePart,
    pub frame: Frame,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum StagePart {
    /// The live slide's words, with their chords above them while the stage look is chords.
    Current,
    /// The next slide's words, dimmed.
    Next,
    /// The time of day.
    Clock,
    /// The timer the stage shows, red once a countdown runs over.
    Timer,
    /// The live slide's notes: a page's speaker notes or a song slide's own.
    Notes,
    /// The message to the stage, such as "wrap up in 5".
    Message,
    /// The playlist's next item, such as "Up next: Sermon".
    UpNext,
    /// How long the live video has left.
    VideoLeft,
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum StageLayoutError {
    #[error("a stage layout places 1 to 8 boxes, each part at most once")]
    Boxes,
    #[error("a stage box lies inside the {CANVAS_WIDTH} by {CANVAS_HEIGHT} stage screen")]
    Frame,
}

/// A stage layout's boxes: 1 to 8, each part at most once, each inside the stage screen.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "Vec<StageBox>", into = "Vec<StageBox>")]
pub struct StageBoxes(Vec<StageBox>);

impl StageBoxes {
    #[must_use]
    pub fn boxes(&self) -> &[StageBox] {
        &self.0
    }

    #[must_use]
    pub fn frame(&self, part: StagePart) -> Option<Frame> {
        self.0
            .iter()
            .find(|placed| placed.part == part)
            .map(|placed| placed.frame)
    }
}

impl TryFrom<Vec<StageBox>> for StageBoxes {
    type Error = StageLayoutError;

    fn try_from(boxes: Vec<StageBox>) -> Result<Self, StageLayoutError> {
        let parts: std::collections::HashSet<_> = boxes.iter().map(|placed| placed.part).collect();
        if boxes.is_empty() || parts.len() != boxes.len() {
            return Err(StageLayoutError::Boxes);
        }
        if boxes
            .iter()
            .any(|placed| u32::from(placed.frame.x) + u32::from(placed.frame.width) > CANVAS_WIDTH)
        {
            return Err(StageLayoutError::Frame);
        }
        Ok(Self(boxes))
    }
}

impl From<StageBoxes> for Vec<StageBox> {
    fn from(boxes: StageBoxes) -> Self {
        boxes.0
    }
}

impl JsonSchema for StageBoxes {
    fn schema_name() -> Cow<'static, str> {
        "StageBoxes".into()
    }

    fn json_schema(generator: &mut SchemaGenerator) -> Schema {
        let placed = generator.subschema_for::<StageBox>().to_value();
        json_schema!({
            "type": "array",
            "items": placed,
            "minItems": 1,
            "maxItems": 8,
            "description": "Each part at most once, inside the 1920 by 1080 stage screen",
        })
    }
}

/// Chooses the stage layout a stage screen uses.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetStageLayout {
    /// The stage layout to use; left out, the stage screen's own arrangement.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub layout: Option<StageLayoutId>,
    /// The stage screen it's for; left out, the first.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub screen: Option<crate::stage::StageScreen>,
}

pub(crate) const SET_STAGE_LAYOUT: Operation = Operation {
    id: "live_set_stage_layout",
    path: "/v1/live/set-stage-layout",
    scope: Scope::LiveControl,
    cli: "stage-layout use",
    summary: "Choose the stage layout a stage screen uses; left out, its own arrangement",
};

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let stored = generator.subschema_for::<StageLayout>().to_value();
    let ok = |description: &str, schema: &Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let body = json!({ "required": true, "content": { "application/json": { "schema": stored } } });
    let id = json!([{ "name": "id", "in": "path", "required": true, "schema": generator.subschema_for::<StageLayoutId>().to_value() }]);
    let operation = |name: &str, scope: &str, leaf: &str, summary: &str, said: &str| {
        json!({
            "operationId": name,
            "summary": summary,
            "x-scope": scope,
            "x-cli": format!("stage-layout {leaf}"),
            "responses": ok(said, &stored),
        })
    };
    let with = |mut operation: Value, extra: &[(&str, &Value)]| {
        if let Value::Object(fields) = &mut operation {
            for (key, value) in extra {
                fields.insert((*key).into(), (*value).clone());
            }
        }
        operation
    };
    paths.insert(
        routes::STAGE_LAYOUTS.into(),
        json!({
            "get": {
                "operationId": "stage_layouts",
                "summary": "List the stage layouts: where the slides, clock, timer, notes and message sit on the stage screen",
                "x-scope": "library:read",
                "x-cli": "stage-layout list",
                "responses": ok("The stage layouts", &generator.subschema_for::<StageLayoutList>().to_value()),
            },
            "post": with(operation("stage_layout_add", "library:write", "add", "Add a stage layout; one with the id of a stage layout already there is refused", "The stage layout as stored"), &[("requestBody", &body)]),
        }),
    );
    paths.insert(
        routes::STAGE_LAYOUT.into(),
        json!({
            "get": with(operation("stage_layout", "library:read", "show", "Read one stage layout", "The stage layout"), &[("parameters", &id)]),
            "put": with(operation("stage_layout_update", "library:write", "update", "Replace a stage layout; the id in the body must be the one in the path", "The stage layout as stored"), &[("requestBody", &body), ("parameters", &id)]),
            "delete": with(operation("stage_layout_delete", "library:write", "delete", "Delete a stage layout; the stage screen goes back to its own arrangement if it was in use", "The stage layout that was deleted"), &[("parameters", &id)]),
        }),
    );
}
