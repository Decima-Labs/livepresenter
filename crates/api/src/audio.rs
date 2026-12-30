//! Walk-in music: a list of sound items from the media library played through the Mac's sound
//! output, one dissolving into the next, until it's stopped with a fade.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::MediaId;
use crate::routes;

pub const FADE_MAX_MS: u32 = 10_000;
pub const CROSSFADE_DEFAULT_MS: u32 = 3000;
pub const FADE_DEFAULT_MS: u32 = 2000;
pub const TRACKS_MAX: usize = 200;

/// A crossfade or fade-out, in milliseconds, up to 10000.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u32", into = "u32")]
pub struct FadeMs(u32);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("a fade takes at most 10000 ms")]
pub struct FadeMsError;

impl TryFrom<u32> for FadeMs {
    type Error = FadeMsError;

    fn try_from(ms: u32) -> Result<Self, FadeMsError> {
        if ms > FADE_MAX_MS {
            return Err(FadeMsError);
        }
        Ok(Self(ms))
    }
}

impl From<FadeMs> for u32 {
    fn from(ms: FadeMs) -> Self {
        ms.0
    }
}

impl JsonSchema for FadeMs {
    fn schema_name() -> Cow<'static, str> {
        "FadeMs".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({ "type": "integer", "minimum": 0, "maximum": FADE_MAX_MS })
    }
}

fn crossfade_default() -> FadeMs {
    FadeMs(CROSSFADE_DEFAULT_MS)
}

fn fade_default() -> FadeMs {
    FadeMs(FADE_DEFAULT_MS)
}

fn yes() -> bool {
    true
}

/// Sound items to play in turn, each dissolving into the next.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AudioPlay {
    /// The sound items, in the order they play; 1 to 200 of them.
    #[schemars(length(min = 1, max = 200))]
    pub media: Vec<MediaId>,
    /// How long each track dissolves into the next; 3000 if left out.
    #[serde(default = "crossfade_default")]
    pub crossfade_ms: FadeMs,
    /// Whether the list starts again after its last track; true if left out.
    #[serde(default = "yes")]
    pub repeat: bool,
    /// Whether the tracks after the first play in a random order, as ProPresenter's shuffle does;
    /// the first still plays first, so a picked track starts the music. False if left out.
    #[serde(default)]
    pub shuffle: bool,
}

/// How long the music takes to fade out.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AudioStop {
    /// 2000 if left out; 0 stops at once.
    #[serde(default = "fade_default")]
    pub fade_ms: FadeMs,
}

/// Whether to hold the walk-in music where it is or play on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AudioPause {
    pub paused: bool,
}

/// The track playing now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AudioTrack {
    pub media: MediaId,
    /// Its place in the list, from 0.
    pub index: u32,
    /// How far into it the music is, in milliseconds.
    pub position_ms: u64,
}

/// What the walk-in music is doing.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[allow(clippy::struct_excessive_bools)]
pub struct AudioStatus {
    /// The track playing, or null when nothing is.
    pub playing: Option<AudioTrack>,
    /// The list playing; empty when nothing is.
    pub media: Vec<MediaId>,
    pub crossfade_ms: u32,
    pub repeat: bool,
    /// Whether the music is fading out after a stop.
    pub fading_out: bool,
    /// Whether the music is held where it is.
    #[serde(default)]
    pub paused: bool,
    /// Whether music is playing whose sound output is gone or takes no sound. The recording, the
    /// stream, NDI and DeckLink still get it, and it plays on once the output is back.
    #[serde(default)]
    pub output_lost: bool,
    /// Whether that is so of a video's sound, which can have an output of its own.
    #[serde(default)]
    pub video_output_lost: bool,
}

/// A sound output on this Mac that walk-in music can play through.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AudioOutput {
    /// macOS's id for the device, which stays the same when it's unplugged and plugged back in.
    pub device: String,
    pub name: String,
    /// Whether it is the Mac's default sound output.
    pub default: bool,
    /// How many channels it plays, two to a pair.
    pub channels: u16,
}

/// An output walk-in music or video sound is set to play through.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ChosenOutput {
    pub device: String,
    pub name: String,
    /// False while it isn't connected; the music won't start until it is, or another is chosen.
    pub connected: bool,
    /// The first of the pair of channels it plays on, counting from 1: 3 is channels 3 and 4.
    pub pair: u16,
}

/// The Mac's sound outputs and the one walk-in music and video sound play through.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AudioOutputs {
    /// Walk-in music's; null plays through the Mac's default output.
    pub chosen: Option<ChosenOutput>,
    /// Video sound's; null follows walk-in music's.
    #[serde(default)]
    pub video: Option<ChosenOutput>,
    pub outputs: Vec<AudioOutput>,
}

/// The output for walk-in music, or for video sound, kept across restarts.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AudioOutputChoice {
    /// A `device` from the list of outputs; null is the Mac's default output for walk-in music,
    /// and for video sound follows walk-in music's.
    pub device: Option<String>,
    /// Choose video sound's output rather than walk-in music's.
    #[serde(default)]
    pub video: bool,
    /// The first of the pair of channels to play on, an odd number counting from 1; null is
    /// channels 1 and 2. Needs a `device`.
    #[serde(default)]
    pub pair: Option<u16>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let status = generator.subschema_for::<AudioStatus>().to_value();
    let ok = |code: &str, description: &str| {
        json!({
            code: { "description": description, "content": { "application/json": { "schema": status } } },
            "default": problems,
        })
    };
    let body = |schema: Value| json!({ "required": true, "content": { "application/json": { "schema": schema } } });
    paths.insert(
        routes::AUDIO.into(),
        json!({ "get": {
            "operationId": "audio_status",
            "summary": "What the walk-in music is playing",
            "x-scope": "live:view",
            "x-cli": "audio status",
            "responses": ok("200", "What is playing"),
        }}),
    );
    paths.insert(
        routes::AUDIO_PLAY.into(),
        json!({ "post": {
            "operationId": "audio_play",
            "summary": "Play sound items in turn through the Mac's sound output, each dissolving into the next, in place of any playing",
            "x-scope": "live:control",
            "x-cli": "audio play",
            "requestBody": body(generator.subschema_for::<AudioPlay>().to_value()),
            "responses": ok("202", "The music has started"),
        }}),
    );
    paths.insert(
        routes::AUDIO_STOP.into(),
        json!({ "post": {
            "operationId": "audio_stop",
            "summary": "Fade the walk-in music out and stop it",
            "x-scope": "live:control",
            "x-cli": "audio stop",
            "requestBody": body(generator.subschema_for::<AudioStop>().to_value()),
            "responses": ok("200", "The music is fading out, or stopped"),
        }}),
    );
    paths.insert(
        routes::AUDIO_PAUSE.into(),
        json!({ "post": {
            "operationId": "audio_pause",
            "summary": "Hold the walk-in music where it is, or play on from there",
            "x-scope": "live:control",
            "x-cli": "audio pause",
            "requestBody": body(generator.subschema_for::<AudioPause>().to_value()),
            "responses": ok("200", "The music is held, or playing on"),
        }}),
    );
    let outputs = generator.subschema_for::<AudioOutputs>().to_value();
    let listed = |description: &str| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": outputs } } },
            "default": problems,
        })
    };
    paths.insert(
        routes::AUDIO_OUTPUT.into(),
        json!({
            "get": {
                "operationId": "audio_outputs",
                "summary": "List the Mac's sound outputs and the one walk-in music and video sound play through",
                "x-scope": "live:view",
                "x-cli": "audio outputs",
                "responses": listed("The outputs"),
            },
            "put": {
                "operationId": "audio_output_choose",
                "summary": "Choose the sound output walk-in music and video sound play through, moving what is playing; kept across restarts",
                "x-scope": "outputs:admin",
                "x-cli": "audio output",
                "requestBody": body(generator.subschema_for::<AudioOutputChoice>().to_value()),
                "responses": listed("The outputs, with the choice kept"),
            },
        }),
    );
}
