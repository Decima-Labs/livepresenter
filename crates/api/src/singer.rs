//! Following the singer: the sound input and channel the lead vocal arrives on, such as a Dante
//! Virtual Soundcard or Dante Via channel, which macOS lists as a sound input. The engine listens to
//! that one channel on this Mac; nothing it hears leaves the Mac. When Switch is on, heard words that
//! clearly match another song in the live playlist put that item up, or jump to another group of the
//! live song when the singer skips.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::routes;

/// A sound input on this Mac the lead vocal can arrive on.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SingerInput {
    /// macOS's id for the device, which stays the same when it's unplugged and plugged back in.
    pub device: String,
    pub name: String,
    /// How many channels it brings in; a Dante Virtual Soundcard brings up to 64.
    pub channels: u16,
}

/// The input and channel the engine listens to for the lead vocal.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ChosenSinger {
    pub device: String,
    pub name: String,
    /// The channel the lead vocal is on, counting from 1.
    pub channel: u16,
    /// False while it isn't connected; the engine hears nothing until it is, or another is chosen.
    pub connected: bool,
}

/// The input and channel to listen to for the lead vocal, kept across restarts.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SingerChoice {
    /// A `device` from the list of inputs; null stops listening.
    pub device: Option<String>,
    /// The channel the lead vocal is on, counting from 1; none is channel 1.
    #[serde(default)]
    #[schemars(range(min = 1))]
    pub channel: Option<u16>,
}

/// The Mac's sound inputs, the one the engine listens to for the lead vocal, and how loud it is.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SingerStatus {
    /// Null while the engine listens to nothing.
    pub chosen: Option<ChosenSinger>,
    pub inputs: Vec<SingerInput>,
    /// The chosen channel's loudest sample in the last tenth of a second or so, in dBFS: -60 to
    /// 0. Null while nothing is heard, or nothing is chosen.
    pub peak_db: Option<i8>,
    /// Why the chosen input can't be heard, while it can't.
    pub problem: Option<String>,
    /// True while macOS blocks the microphone, which System Settings › Privacy & Security allows.
    #[serde(default)]
    pub blocked: bool,
    pub speech: SpeechState,
    /// The words last heard, while they're fresh.
    pub words: Option<HeardWords>,
    /// When true, heard words that clearly match another song in the live playlist put that item
    /// up, or jump to another group of the live song; kept across restarts.
    pub switch: bool,
}

/// Whether the engine should switch the live playlist item, or jump to another group, from what the
/// lead vocal sings.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SingerSwitch {
    /// When true, a clearer match in the live playlist's songs goes live from the words heard, or
    /// another group of the live song when the singer skips.
    pub on: bool,
}

/// The speech model that turns what the singer sings into words, on this Mac.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "state", rename_all = "snake_case", deny_unknown_fields)]
pub enum SpeechState {
    /// Nothing is chosen to listen to, so the model isn't needed.
    Off,
    /// Coming down, once, before it's first used; it is checked against its pinned SHA-256.
    Fetching {
        /// 0 to 100.
        percent: u8,
    },
    Loading,
    Ready,
    /// It couldn't be fetched or loaded; the engine tries again by itself.
    Failed {
        why: String,
    },
}

/// The words the speech model heard in the last few seconds, and how sure it is of them.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct HeardWords {
    pub text: String,
    /// 0 to 100: the model's average certainty of each word.
    pub sure: u8,
}

/// What the engine hears from the lead vocal now, without listing the Mac's inputs.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SingerHeard {
    /// False while nothing is chosen to listen to.
    pub listening: bool,
    /// As in the singer's status.
    pub peak_db: Option<i8>,
    pub problem: Option<String>,
    pub speech: SpeechState,
    pub words: Option<HeardWords>,
    /// As in the singer's status: Switch is on.
    pub switch: bool,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let status = generator.subschema_for::<SingerStatus>().to_value();
    let ok = json!({
        "200": { "description": "The Mac's sound inputs, the one listened to for the lead vocal, and its level", "content": { "application/json": { "schema": status } } },
        "default": problems,
    });
    paths.insert(
        routes::SINGER.into(),
        json!({
            "get": {
                "operationId": "singer_status",
                "summary": "List the Mac's sound inputs, the input and channel listened to for the lead vocal, and how loud it is now",
                "x-scope": "live:view",
                "x-cli": "singer status",
                "responses": ok.clone(),
            },
            "put": {
                "operationId": "singer_choose",
                "summary": "Choose the sound input and channel the lead vocal arrives on, such as a Dante Virtual Soundcard channel, or null to stop listening; kept across restarts",
                "x-scope": "outputs:admin",
                "x-cli": "singer choose",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<SingerChoice>().to_value() } } },
                "responses": ok.clone(),
            },
        }),
    );
    paths.insert(
        routes::SINGER_HEARD.into(),
        json!({
            "get": {
                "operationId": "singer_heard",
                "summary": "The words heard from the lead vocal in the last few seconds and how sure the speech model is of them, its level, and the speech model's state",
                "x-scope": "live:view",
                "x-cli": "singer heard",
                "responses": {
                    "200": { "description": "What the engine hears from the lead vocal now", "content": { "application/json": { "schema": generator.subschema_for::<SingerHeard>().to_value() } } },
                    "default": problems,
                },
            },
        }),
    );
    paths.insert(
        routes::SINGER_SWITCH.into(),
        json!({
            "put": {
                "operationId": "singer_switch",
                "summary": "Turn on or off switching the live playlist item, or jumping to another group of the live song, from the lead vocal's heard words; kept across restarts",
                "x-scope": "live:control",
                "x-cli": "singer switch",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<SingerSwitch>().to_value() } } },
                "responses": ok,
            },
        }),
    );
}
