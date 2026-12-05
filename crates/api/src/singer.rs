//! Following the singer: the sound input and channel the lead vocal arrives on, such as a Dante
//! Virtual Soundcard or Dante Via channel, which macOS lists as a sound input. The engine listens to
//! that one channel on this Mac; nothing it hears leaves the Mac.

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
                "responses": ok,
            },
        }),
    );
}
