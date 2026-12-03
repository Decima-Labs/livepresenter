//! The three screens, audience, stream and stage, and the look that says what each one shows.
//! Freezing holds the audience and stream screens on the frame they show while the operator
//! moves on; the stage keeps following, and messages still go up over the held frame.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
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
    /// The prop, above the slides and under the message; shown when left out, as before props.
    #[serde(default = "shown")]
    pub props: bool,
    /// The lower third, where it was put; shown when left out, as before lower thirds.
    #[serde(default = "shown")]
    pub lower_third: bool,
}

fn shown() -> bool {
    true
}

impl Default for Layers {
    fn default() -> Self {
        Self {
            slide: true,
            media: true,
            message: true,
            props: true,
            lower_third: true,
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
    /// The live words with each chord above the syllable it falls on, the next slide's words, a
    /// timer and the clock. A slide with no chords shows its words alone.
    Chords,
    /// The note for the stage, a timer and the clock.
    Notes,
    /// The same picture as the audience screen.
    Audience,
    /// Nothing.
    Blank,
}

/// Which of a song's two languages a screen shows. A slide without a translation shows its words
/// whichever is chosen.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Languages {
    /// The words with their translation: under them on the audience screen when the theme has a
    /// translation style, and after them on the stage.
    #[default]
    Both,
    /// The words alone.
    First,
    /// The translation alone, in the words' place and style.
    Second,
}

impl Languages {
    #[must_use]
    pub fn is_both(&self) -> bool {
        *self == Self::Both
    }
}

/// What each screen shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Look {
    pub audience: Layers,
    pub stream: Layers,
    pub stage: StageShows,
    /// The languages the audience screen shows; the stream's words follow it.
    #[serde(default, skip_serializing_if = "Languages::is_both")]
    pub audience_languages: Languages,
    /// The languages the stage screen shows.
    #[serde(default, skip_serializing_if = "Languages::is_both")]
    pub stage_languages: Languages,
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
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience_languages: Option<Languages>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stage_languages: Option<Languages>,
}

impl Look {
    #[must_use]
    pub fn with(self, change: SetLook) -> Self {
        Self {
            audience: change.audience.unwrap_or(self.audience),
            stream: change.stream.unwrap_or(self.stream),
            stage: change.stage.unwrap_or(self.stage),
            audience_languages: change.audience_languages.unwrap_or(self.audience_languages),
            stage_languages: change.stage_languages.unwrap_or(self.stage_languages),
        }
    }
}

/// The longest a transition may take, so a slide never lingers half drawn.
pub const TRANSITION_MAX_MS: u16 = 5000;
/// A dissolve this long reads as a change of slide without slowing a song down.
const TRANSITION_DEFAULT_MS: u16 = 500;

/// How long a transition takes, in milliseconds, up to 5000.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct TransitionMs(u16);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("a transition takes at most 5000 ms")]
pub struct TransitionMsError;

impl TransitionMs {
    #[must_use]
    pub fn get(self) -> u16 {
        self.0
    }
}

impl Default for TransitionMs {
    fn default() -> Self {
        Self(TRANSITION_DEFAULT_MS)
    }
}

impl TryFrom<u16> for TransitionMs {
    type Error = TransitionMsError;

    fn try_from(ms: u16) -> Result<Self, TransitionMsError> {
        if ms > TRANSITION_MAX_MS {
            return Err(TransitionMsError);
        }
        Ok(Self(ms))
    }
}

impl From<TransitionMs> for u16 {
    fn from(ms: TransitionMs) -> Self {
        ms.0
    }
}

impl JsonSchema for TransitionMs {
    fn schema_name() -> Cow<'static, str> {
        "TransitionMs".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": 0,
            "maximum": TRANSITION_MAX_MS,
        })
    }
}

/// How a screen goes from one slide or picture to the next.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum TransitionKind {
    /// Straight to the next.
    Cut,
    /// The next fades in over the last.
    #[default]
    Dissolve,
    /// The next slides in from the right, pushing the last off to the left.
    Push,
}

/// A screen's transition and how long it takes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Transition {
    pub kind: TransitionKind,
    pub ms: TransitionMs,
}

impl Default for Transition {
    fn default() -> Self {
        Self {
            kind: TransitionKind::Dissolve,
            ms: TransitionMs::default(),
        }
    }
}

impl Transition {
    /// Whether the screen goes straight to the next slide.
    #[must_use]
    pub fn cuts(self) -> bool {
        self.kind == TransitionKind::Cut || self.ms.get() == 0
    }
}

/// The screens that move between slides; the stage always cuts, so the people on stage read
/// the next words at once.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum MovingScreen {
    Audience,
    Stream,
}

/// Each screen's transition.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Transitions {
    pub audience: Transition,
    pub stream: Transition,
}

impl Transitions {
    #[must_use]
    pub fn of(self, screen: MovingScreen) -> Transition {
        match screen {
            MovingScreen::Audience => self.audience,
            MovingScreen::Stream => self.stream,
        }
    }

    #[must_use]
    pub fn with(self, screen: MovingScreen, transition: Transition) -> Self {
        match screen {
            MovingScreen::Audience => Self {
                audience: transition,
                ..self
            },
            MovingScreen::Stream => Self {
                stream: transition,
                ..self
            },
        }
    }
}

/// Sets how one screen goes from slide to slide.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetTransition {
    pub screen: MovingScreen,
    pub kind: TransitionKind,
    /// How long it takes, in milliseconds; 500 when left out, and ignored by a cut.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ms: Option<TransitionMs>,
}

/// How the screens stand now.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Screens {
    pub look: Look,
    /// How the audience and stream screens go from one slide to the next.
    #[serde(default)]
    pub transitions: Transitions,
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
pub(crate) const SET_TRANSITION: Operation = Operation {
    id: "live_set_transition",
    path: "/v1/live/set-transition",
    scope: Scope::LiveControl,
    cli: "live transition",
    summary: "Choose how the audience or stream screen goes from one slide or picture to the next: cut, dissolve or push",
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

/// How long each output shows its name after an identify.
pub const IDENTIFY_MS: u64 = 5000;

/// The outputs now showing their own names, and when the names come off.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Identified {
    /// When the names come off, in milliseconds since the Unix epoch on the engine's clock.
    pub until: u64,
    /// The name each output shows, such as Audience, Stage or Audience · NDI Sanctuary.
    pub outputs: Vec<String>,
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
    paths.insert(
        routes::SCREENS_IDENTIFY.into(),
        json!({ "post": {
            "operationId": "screens_identify",
            "summary": "Put each output's name on it for 5 seconds, so the booth can see which screen, DeckLink output and NDI sender is which",
            "x-scope": "live:control",
            "x-cli": "screens identify",
            "responses": {
                "202": {
                    "description": "The names are up",
                    "content": { "application/json": { "schema": generator.subschema_for::<Identified>().to_value() } },
                },
                "default": problems,
            },
        }}),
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
