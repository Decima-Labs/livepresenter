//! The stage screen: what the people on stage see, with the slide that is live, the one after
//! it, a timer and the clock.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::SlideText;
use crate::library::TimerId;
use crate::routes;
use crate::screens::{NoteText, StageShows};
use crate::stage_layouts::StageBoxes;
use crate::timers::TimerReading;

/// What the stage screen shows now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StageView {
    /// The words live on the audience screens; absent when nothing with words is live.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current: Option<SlideText>,
    /// The words of the live cue's next slide; absent at its last slide or when it has none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next: Option<SlideText>,
    /// The live words with their chords in square brackets, as in `[G]Amazing [C]grace`; absent
    /// when the live slide has no chords.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chords: Option<SlideText>,
    /// The timer asked for, or else the first started one; absent when it isn't started.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timer: Option<TimerReading>,
    /// The time of day on the engine's clock, such as 9:05 AM.
    pub clock: String,
    /// What the stage screen's look has it show.
    #[serde(default)]
    pub shows: StageShows,
    /// The note for the stage, drawn in place of the words while it shows notes and between the
    /// clock and the timer while it shows the slides or chords.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note: Option<NoteText>,
    /// The live slide's notes: a page's speaker notes, drawn under a small copy of the page, or a
    /// song slide's own, shown in a stage layout's Notes box.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notes: Option<NoteText>,
    /// The name of the playlist's item after the live one; absent when what is live didn't go up
    /// from a playlist or is its last item.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub up_next: Option<String>,
    /// How long the live video has left, such as 1:05; absent when no video is live or its
    /// length isn't known.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_left: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub group: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub slides_left: Option<u32>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub timers: Vec<TimerReading>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pco_timer: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pco_seconds: Option<i64>,
    /// Where each part sits, from the stage layout in use; absent, the stage screen's own
    /// arrangement.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub boxes: Option<StageBoxes>,
}

/// One thing for each stage screen.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct PerStage<T> {
    pub stage: T,
    pub stage_two: T,
}

impl<T> PerStage<T> {
    /// The one for that stage screen.
    #[must_use]
    pub const fn of(&self, screen: StageScreen) -> &T {
        match screen {
            StageScreen::Stage => &self.stage,
            StageScreen::StageTwo => &self.stage_two,
        }
    }

    /// The one for that stage screen, to change.
    pub const fn of_mut(&mut self, screen: StageScreen) -> &mut T {
        match screen {
            StageScreen::Stage => &mut self.stage,
            StageScreen::StageTwo => &mut self.stage_two,
        }
    }

    /// Both, the first stage screen's first.
    pub fn iter(&self) -> impl Iterator<Item = &T> {
        [&self.stage, &self.stage_two].into_iter()
    }
}

/// One of the two stage screens, each with its own display and stage layout.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum StageScreen {
    #[default]
    Stage,
    /// The second stage screen, such as a confidence monitor at the back of the room.
    StageTwo,
}

impl StageScreen {
    pub const ALL: [Self; 2] = [Self::Stage, Self::StageTwo];

    /// As it's written in a query, such as `stage_two`.
    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Stage => "stage",
            Self::StageTwo => "stage_two",
        }
    }
}

/// Which stage screen to show, and which timer it shows.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StageQuery {
    /// The timer it shows; left out, the first started.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timer: Option<TimerId>,
    /// The stage screen; left out, the first.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub screen: Option<StageScreen>,
}

/// Words to draw on the stage screen as the people on stage would see them, for any slide and
/// not only the live one. The look, the note, the timer and the clock are the live ones.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StagePreview {
    /// The slide's words; left out, the stage shows no words.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub current: Option<SlideText>,
    /// The next slide's words; left out, there is no next slide.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub next: Option<SlideText>,
    /// The slide's words with their chords in square brackets; left out, it has none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chords: Option<SlideText>,
    /// The timer to show; left out, the first started one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub timer: Option<TimerId>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let asked = json!([{
        "name": "timer",
        "in": "query",
        "required": false,
        "description": "The timer to show; the first started one when left out",
        "schema": generator.subschema_for::<TimerId>().to_value(),
    }, {
        "name": "screen",
        "in": "query",
        "required": false,
        "description": "The stage screen; the first when left out",
        "schema": generator.subschema_for::<StageScreen>().to_value(),
    }]);
    let read = |id: &str, summary: &str, leaf: &str, kind: &str, schema: Value| {
        json!({ "get": {
            "operationId": id,
            "summary": summary,
            "x-scope": "live:view",
            "x-cli": format!("stage {leaf}"),
            "parameters": asked,
            "responses": {
                "200": { "description": "The stage screen", "content": { kind: { "schema": schema } } },
                "default": problems,
            },
        }})
    };
    let view = generator.subschema_for::<StageView>().to_value();
    paths.insert(
        routes::STAGE.into(),
        read(
            "stage",
            "Read what the stage screen shows: the live slide, the next one, a timer and the clock",
            "show",
            "application/json",
            view,
        ),
    );
    paths.insert(
        routes::STAGE_FRAME.into(),
        read(
            "stage_frame",
            "Capture the stage screen as it looks now",
            "frame",
            "image/png",
            json!({ "type": "string", "contentMediaType": "image/png" }),
        ),
    );
    let preview = generator.subschema_for::<StagePreview>().to_value();
    paths.insert(
        routes::STAGE_PREVIEW.into(),
        json!({ "post": {
            "operationId": "stage_preview",
            "summary": "Draw the stage screen for any slide's words, without changing what is live",
            "x-scope": "live:view",
            "x-cli": "stage preview",
            "requestBody": { "required": true, "content": { "application/json": { "schema": preview } } },
            "responses": {
                "200": { "description": "The drawn stage screen", "content": { "image/png": { "schema": { "type": "string", "contentMediaType": "image/png" } } } },
                "default": problems,
            },
        }}),
    );
}
