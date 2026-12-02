//! The three screens, audience, stream and stage, and the look that says what each one shows.
//! Freezing holds the audience and stream screens on the frame they show while the operator
//! moves on; the stage keeps following, and messages still go up over the held frame.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::command::{Operation, Scope};
use crate::{SlideText, routes, shows_something};

/// Which parts of what is live a screen draws.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[allow(clippy::struct_excessive_bools)]
pub struct Layers {
    /// The words of a slide, on its theme's background.
    pub slide: bool,
    /// Pictures and video.
    pub media: bool,
    /// The message band.
    pub message: bool,
}

impl Default for Layers {
    fn default() -> Self {
        Self {
            slide: true,
            media: true,
            message: true,
        }
    }
}

/// What the stage screen shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum StageShows {
    /// The live words, the next slide's, a timer and the clock.
    #[default]
    Slides,
    /// The note for the stage, a timer and the clock.
    Notes,
    /// The same picture as the audience screen.
    Audience,
    /// Nothing.
    Blank,
}

/// What each screen shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Look {
    pub audience: Layers,
    pub stream: Layers,
    pub stage: StageShows,
}

/// Changes part of the look; a screen left out keeps what it shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetLook {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience: Option<Layers>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream: Option<Layers>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stage: Option<StageShows>,
}

impl Look {
    #[must_use]
    pub fn with(self, change: SetLook) -> Self {
        Self {
            audience: change.audience.unwrap_or(self.audience),
            stream: change.stream.unwrap_or(self.stream),
            stage: change.stage.unwrap_or(self.stage),
        }
    }
}

/// How the screens stand now.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Screens {
    pub look: Look,
    /// Whether the audience and stream screens are held on the frame they showed when frozen.
    #[serde(default)]
    pub frozen: bool,
    /// The note for the stage; absent when there is none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note: Option<NoteText>,
    /// The test pattern each screen shows in place of what it draws; absent when none does.
    #[serde(default, skip_serializing_if = "Patterns::is_none")]
    pub patterns: Patterns,
}

impl Screens {
    #[must_use]
    pub fn is_default(&self) -> bool {
        *self == Self::default()
    }
}

/// A picture for lining up a projector or checking a feed end to end.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Pattern {
    /// White lines on black every sixteenth of the width, a border and a circle in the middle,
    /// for focus, keystone and the edges of the picture.
    Grid,
    /// Colour bars at 75% over a grey ramp from black to white, for colour and levels.
    Bars,
    /// Full white, for brightness and an even picture.
    White,
}

/// A screen a test pattern can go on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum ScreenName {
    Audience,
    Stream,
    Stage,
}

/// The test pattern on each screen.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Patterns {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience: Option<Pattern>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream: Option<Pattern>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stage: Option<Pattern>,
}

impl Patterns {
    #[must_use]
    pub fn is_none(&self) -> bool {
        *self == Self::default()
    }

    #[must_use]
    pub fn on(&self, screen: ScreenName) -> Option<Pattern> {
        match screen {
            ScreenName::Audience => self.audience,
            ScreenName::Stream => self.stream,
            ScreenName::Stage => self.stage,
        }
    }

    pub fn set(&mut self, screen: ScreenName, pattern: Option<Pattern>) {
        *match screen {
            ScreenName::Audience => &mut self.audience,
            ScreenName::Stream => &mut self.stream,
            ScreenName::Stage => &mut self.stage,
        } = pattern;
    }
}

/// Puts a test pattern on one screen in place of what it draws, until it is taken off.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShowPattern {
    pub pattern: Pattern,
}

pub(crate) const FREEZE: Operation = Operation {
    id: "live_freeze",
    path: "/v1/live/freeze",
    scope: Scope::LiveControl,
    cli: "live freeze",
    summary: "Hold the audience and stream screens on the frame they show, while the stage follows what goes live",
};
pub(crate) const UNFREEZE: Operation = Operation {
    id: "live_unfreeze",
    path: "/v1/live/unfreeze",
    scope: Scope::LiveControl,
    cli: "live unfreeze",
    summary: "Let the audience and stream screens show what is live again",
};
pub(crate) const SET_LOOK: Operation = Operation {
    id: "live_set_look",
    path: "/v1/live/set-look",
    scope: Scope::LiveControl,
    cli: "live look",
    summary: "Choose what the audience, stream and stage screens show; a screen left out keeps what it shows",
};
pub(crate) const STAGE_NOTE: Operation = Operation {
    id: "live_stage_note",
    path: "/v1/live/stage-note",
    scope: Scope::LiveControl,
    cli: "stage note",
    summary: "Put a note on the stage screen for the people on stage; the stage shows it while its look is notes",
};
pub(crate) const CLEAR_STAGE_NOTE: Operation = Operation {
    id: "live_clear_stage_note",
    path: "/v1/live/clear-stage-note",
    scope: Scope::LiveControl,
    cli: "stage clear-note",
    summary: "Take the note off the stage screen",
};

/// Holds the audience and stream screens on the frame they show now.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Freeze {}

/// Lets the audience and stream screens show what is live again.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Unfreeze {}

/// Puts a note on the stage screen for the people on stage, such as "wrap up in 5".
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StageNote {
    pub text: NoteText,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ClearStageNote {}

/// Slide words that draw something.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct NoteText(SlideText);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("a note is slide words that show something; take a note away with stage clear-note")]
pub struct NoteError;

impl NoteText {
    #[must_use]
    pub fn as_str(&self) -> &str {
        self.0.as_str()
    }
}

impl TryFrom<String> for NoteText {
    type Error = NoteError;

    fn try_from(text: String) -> Result<Self, NoteError> {
        if !shows_something(&text) {
            return Err(NoteError);
        }
        SlideText::try_from(text).map(Self).map_err(|_| NoteError)
    }
}

impl From<NoteText> for String {
    fn from(text: NoteText) -> Self {
        text.0.into()
    }
}

impl JsonSchema for NoteText {
    fn schema_name() -> Cow<'static, str> {
        "NoteText".into()
    }

    fn json_schema(generator: &mut SchemaGenerator) -> Schema {
        let mut schema = SlideText::json_schema(generator);
        schema.insert("minLength".into(), json!(1));
        schema
    }
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let state = generator.subschema_for::<crate::State>().to_value();
    let screen = json!([{ "name": "screen", "in": "path", "required": true, "schema": generator.subschema_for::<ScreenName>().to_value() }]);
    let ok = json!({
        "200": { "description": "How the screens stand now", "content": { "application/json": { "schema": state } } },
        "default": problems,
    });
    paths.insert(
        routes::SCREEN_PATTERN.into(),
        json!({
            "post": {
                "operationId": "screen_pattern",
                "summary": "Put a test pattern on one screen in place of what it draws: grid, bars or white; the other screens carry on",
                "x-scope": "live:control",
                "x-cli": "screens pattern",
                "parameters": screen,
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<ShowPattern>().to_value() } } },
                "responses": ok,
            },
            "delete": {
                "operationId": "screen_pattern_off",
                "summary": "Take the test pattern off one screen, so it draws what is live again",
                "x-scope": "live:control",
                "x-cli": "screens pattern",
                "parameters": screen,
                "responses": ok,
            },
        }),
    );
    let png = json!({ "type": "string", "contentMediaType": "image/png" });
    paths.insert(
        routes::STREAM_FRAME.into(),
        json!({ "get": {
            "operationId": "stream_frame",
            "summary": "Capture the stream screen as it looks now",
            "x-scope": "live:view",
            "x-cli": "frame --screen stream",
            "responses": {
                "200": { "description": "The frame", "content": { "image/png": { "schema": png } } },
                "default": problems,
            },
        }}),
    );
}
