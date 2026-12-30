use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::SlideText;
use crate::command::{Operation, Scope};
use crate::layouts::Frame;
use crate::library::{Label, StageLayoutId, TimerId};
use crate::routes;
use crate::theme::{Align, CANVAS_HEIGHT, CANVAS_WIDTH, Rgb};

pub const STAGE_LAYOUTS_MAX: usize = 100;
pub const STAGE_BOXES_MAX: usize = 32;
pub const STAGE_FONT_MIN: u16 = 8;
pub const STAGE_FONT_MAX: u16 = 400;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StageLayout {
    pub id: StageLayoutId,
    pub name: Label,
    pub boxes: StageBoxes,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timer: Option<TimerId>,
}

impl StageLayout {
    pub fn timer_ids(&self) -> impl Iterator<Item = &TimerId> {
        self.timer.iter().chain(
            self.boxes
                .boxes()
                .iter()
                .filter_map(|placed| placed.timer.as_ref()),
        )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StageLayoutList {
    pub layouts: Vec<StageLayout>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StageBox {
    pub part: StagePart,
    pub frame: Frame,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<StageFontSize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color: Option<Rgb>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub align: Option<Align>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fit: Option<StageFit>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<SlideText>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timer: Option<TimerId>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub screen: Option<PreviewScreen>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum StagePart {
    Current,
    Next,
    Clock,
    Timer,
    Notes,
    Message,
    UpNext,
    VideoLeft,
    Chords,
    Group,
    SlidesLeft,
    Text,
    Preview,
    PcoTimer,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum StageFit {
    #[default]
    Shrink,
    Wrap,
    Clip,
    Fit,
    Fill,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum PreviewScreen {
    #[default]
    Audience,
    Stream,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct StageFontSize(u16);

impl StageFontSize {
    #[must_use]
    pub fn get(self) -> u16 {
        self.0
    }
}

impl TryFrom<u16> for StageFontSize {
    type Error = StageLayoutError;

    fn try_from(size: u16) -> Result<Self, StageLayoutError> {
        if (STAGE_FONT_MIN..=STAGE_FONT_MAX).contains(&size) {
            Ok(Self(size))
        } else {
            Err(StageLayoutError::Size)
        }
    }
}

impl From<StageFontSize> for u16 {
    fn from(size: StageFontSize) -> Self {
        size.0
    }
}

impl JsonSchema for StageFontSize {
    fn schema_name() -> Cow<'static, str> {
        "StageFontSize".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": STAGE_FONT_MIN,
            "maximum": STAGE_FONT_MAX,
            "description": "Pixels on the 1920 by 1080 stage screen",
        })
    }
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum StageLayoutError {
    #[error("a stage layout places 1 to {STAGE_BOXES_MAX} boxes")]
    Boxes,
    #[error("a stage box lies inside the {CANVAS_WIDTH} by {CANVAS_HEIGHT} stage screen")]
    Frame,
    #[error("a stage font size is {STAGE_FONT_MIN} to {STAGE_FONT_MAX} pixels")]
    Size,
}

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

    #[must_use]
    pub fn has(&self, part: StagePart) -> bool {
        self.0.iter().any(|placed| placed.part == part)
    }
}

impl TryFrom<Vec<StageBox>> for StageBoxes {
    type Error = StageLayoutError;

    fn try_from(boxes: Vec<StageBox>) -> Result<Self, StageLayoutError> {
        if boxes.is_empty() || boxes.len() > STAGE_BOXES_MAX {
            return Err(StageLayoutError::Boxes);
        }
        if boxes.iter().any(|placed| {
            u32::from(placed.frame.x) + u32::from(placed.frame.width) > CANVAS_WIDTH
                || u32::from(placed.frame.y) + u32::from(placed.frame.height) > CANVAS_HEIGHT
        }) {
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
            "maxItems": STAGE_BOXES_MAX,
            "description": "Each box inside the 1920 by 1080 stage screen",
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetStageLayout {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub layout: Option<StageLayoutId>,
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
