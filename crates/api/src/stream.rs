//! Streaming a screen with the mixed sound to an RTMP or RTMPS server, such as a video
//! site's. The stream key is kept in the Keychain and never shown or logged.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::command::{Operation, Scope};
use crate::record::RecordFeed;
use crate::routes;

/// The lowest and highest picture bitrate a stream may ask for, and the one it gets when it
/// doesn't ask, in kilobits a second.
pub const KBPS_MIN: u32 = 500;
pub const KBPS_MAX: u32 = 20_000;
pub const KBPS_DEFAULT: u32 = 6000;

/// Where to stream: the server's address and the stream key it gave.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StreamDestination {
    /// The server's address without the key, such as `rtmps://a.rtmps.youtube.com/live2`.
    pub url: String,
    /// The stream key; kept in the Keychain and never sent back.
    pub key: String,
}

/// Leaves the key out, so a log of the request never holds it.
impl std::fmt::Debug for StreamDestination {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("StreamDestination")
            .field("url", &self.url)
            .finish_non_exhaustive()
    }
}

/// What to stream; anything left out takes its default.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StreamStart {
    #[serde(default)]
    pub feed: Option<RecordFeed>,
    /// The picture's bitrate in kilobits a second, from 500 to 20000; 6000 if left out.
    #[serde(default)]
    pub kbps: Option<u32>,
}

/// Ends the stream, as a macro's step.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StopStream {}

pub(crate) const START_STREAM: Operation = Operation {
    id: "live_start_stream",
    path: "/v1/live/start-stream",
    scope: Scope::LiveControl,
    cli: "stream start",
    summary: "Start streaming to the server kept, as a macro's step; a stream already going is left as it is",
};
pub(crate) const STOP_STREAM: Operation = Operation {
    id: "live_stop_stream",
    path: "/v1/live/stop-stream",
    scope: Scope::LiveControl,
    cli: "stream stop",
    summary: "End the stream, as a macro's step; with none going there is nothing to do",
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum StreamState {
    /// Reaching the server for the first time.
    Connecting,
    /// The server is taking the stream.
    Live,
    /// The server was lost; trying again every few seconds.
    Reconnecting,
}

/// The stream going on now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Streaming {
    pub feed: RecordFeed,
    pub state: StreamState,
    /// How long it has been streaming, in whole seconds.
    pub seconds: u64,
    /// The picture bitrate asked for, in kilobits a second.
    pub kbps_target: u32,
    /// What went to the server over the last second or two, in kilobits a second.
    pub kbps_sent: u32,
    /// Frames left out because the network fell behind or the server was lost.
    pub frames_dropped: u64,
    /// How many times the server was lost and reached again.
    pub reconnects: u64,
}

/// Where streams go, whether a key is kept, and the stream going on now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StreamStatus {
    /// The server's address; null until one is set.
    pub url: Option<String>,
    /// Whether a stream key is kept in the Keychain.
    pub key_kept: bool,
    /// Null while nothing is streaming.
    pub streaming: Option<Streaming>,
    /// Why the last stream stopped on its own, or what is wrong with the server now.
    pub problem: Option<String>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let status = generator.subschema_for::<StreamStatus>().to_value();
    let ok = |description: &str| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": status } } },
            "default": problems,
        })
    };
    let body = |schema: Value| json!({ "required": true, "content": { "application/json": { "schema": schema } } });
    paths.insert(
        routes::STREAM.into(),
        json!({
            "get": {
                "operationId": "stream_status",
                "summary": "Whether a stream is going on, with its bitrate, dropped frames and reconnects, and where streams go",
                "x-scope": "live:view",
                "x-cli": "stream status",
                "responses": ok("Whether it is streaming"),
            },
            "post": {
                "operationId": "stream_start",
                "summary": "Start streaming the audience or stream screen, with only the sound LivePresenter plays (no microphone or sound desk), to the server set",
                "x-scope": "live:control",
                "x-cli": "stream start",
                "requestBody": body(generator.subschema_for::<StreamStart>().to_value()),
                "responses": ok("The stream that started"),
            },
            "delete": {
                "operationId": "stream_stop",
                "summary": "Stop streaming",
                "x-scope": "live:control",
                "x-cli": "stream stop",
                "responses": ok("Nothing streaming"),
            },
        }),
    );
    let people_only = "Only a person's admin token may call this";
    paths.insert(
        routes::STREAM_DESTINATION.into(),
        json!({
            "put": {
                "operationId": "stream_destination_set",
                "summary": "Set the server to stream to and its stream key, which goes in the Keychain",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "stream set",
                "requestBody": body(generator.subschema_for::<StreamDestination>().to_value()),
                "responses": ok("Where streams go now"),
            },
            "delete": {
                "operationId": "stream_destination_forget",
                "summary": "Forget the server and remove its stream key from the Keychain",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "stream forget",
                "responses": ok("Nowhere to stream"),
            },
        }),
    );
}
