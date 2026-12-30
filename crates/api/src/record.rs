//! Recording a screen with the mixed sound to a movie file on this Mac. Picture is encoded by
//! `VideoToolbox` when it will, else by software H.264 (`libopenh264`) or HEVC (`libkvazaar`).

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::command::{Operation, Scope};
use crate::routes;

/// The screen a recording takes its picture from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum RecordFeed {
    /// What the room sees.
    #[default]
    Audience,
    /// The stream screen, in its own look.
    Stream,
}

/// How the picture is encoded. Each goes into a `.mov` file with AAC sound.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum RecordFormat {
    /// H.264: plays anywhere, about 3 GB an hour.
    #[default]
    H264,
    /// HEVC: the same picture in about half the space.
    Hevc,
    /// `ProRes` 422 HQ: for editing afterwards, about 80 GB an hour.
    Prores,
}

/// What to record; anything left out takes its default.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct RecordStart {
    #[serde(default)]
    pub feed: Option<RecordFeed>,
    #[serde(default)]
    pub format: Option<RecordFormat>,
}

/// Stops the recording, as a macro's step.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StopRecording {}

pub(crate) const START_RECORDING: Operation = Operation {
    id: "live_start_recording",
    path: "/v1/live/start-recording",
    scope: Scope::LiveControl,
    cli: "record start",
    summary: "Start recording a screen with the sound, as a macro's step; one already going is left as it is",
};
pub(crate) const STOP_RECORDING: Operation = Operation {
    id: "live_stop_recording",
    path: "/v1/live/stop-recording",
    scope: Scope::LiveControl,
    cli: "record stop",
    summary: "Stop the recording and finish its movie, as a macro's step; with none going there is nothing to do",
};

/// Where recordings go.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct RecordFolder {
    /// The full path of a folder on this Mac or a drive connected to it; null for the Movies folder.
    pub folder: Option<String>,
}

/// The recording going on now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Recording {
    pub feed: RecordFeed,
    pub format: RecordFormat,
    /// FFmpeg's video encoder for this recording, such as `h264_videotoolbox`, `libopenh264`,
    /// `hevc_videotoolbox` or `libkvazaar`.
    pub encoder: String,
    /// The movie file's full path.
    pub file: String,
    /// How long it has been recording, in whole seconds.
    pub seconds: u64,
    /// How large the file is so far.
    pub bytes: u64,
    /// Frames sent again because the Mac fell behind; each one is a moment the picture held.
    pub frames_held: u64,
    /// About how much longer the disk has room for, in whole seconds, before the recording stops
    /// itself; null when the disk can't be read.
    pub seconds_left: Option<u64>,
}

/// Whether a recording is going on, where recordings go and the room left there.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct RecordStatus {
    /// Null while nothing is recording.
    pub recording: Option<Recording>,
    /// The folder the next recording goes in.
    pub folder: String,
    /// The folder chosen for recordings; null for the Movies folder.
    pub chosen_folder: Option<String>,
    /// Why recordings go in the Movies folder rather than the one chosen, such as its drive not
    /// being connected; null when nothing is wrong.
    pub folder_problem: Option<String>,
    /// Free space on the disk that folder is on, in bytes; null when it can't be read.
    pub disk_free_bytes: Option<u64>,
    /// The file the last recording made, once it has finished.
    pub last_file: Option<String>,
    /// Why the last recording stopped on its own, if it did; while one is going, what had it go on
    /// in a new file or outside the folder chosen, if anything did, or that its drive isn't answering.
    pub problem: Option<String>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let status = generator.subschema_for::<RecordStatus>().to_value();
    let ok = |description: &str| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": status } } },
            "default": problems,
        })
    };
    paths.insert(
        routes::RECORD.into(),
        json!({
            "get": {
                "operationId": "record_status",
                "summary": "Whether a recording is going on, how long and large it is, and the disk space left for recordings",
                "x-scope": "live:view",
                "x-cli": "record status",
                "responses": ok("Whether it is recording"),
            },
            "post": {
                "operationId": "record_start",
                "summary": "Start recording the audience or stream screen, with only the sound LivePresenter plays (no microphone or sound desk), to a movie file in the folder chosen, or the Movies folder",
                "x-scope": "live:control",
                "x-cli": "record start",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<RecordStart>().to_value() } } },
                "responses": ok("The recording that started"),
            },
            "delete": {
                "operationId": "record_stop",
                "summary": "Stop recording and finish the movie file",
                "x-scope": "live:control",
                "x-cli": "record stop",
                "responses": ok("The finished file, in last_file"),
            },
        }),
    );
    paths.insert(
        routes::RECORD_FOLDER.into(),
        json!({
            "put": {
                "operationId": "record_folder_set",
                "summary": "Choose the folder recordings go in, such as one on an external drive; they go to the Movies folder while that drive is away",
                "x-scope": "admin",
                "x-cli": "record folder",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<RecordFolder>().to_value() } } },
                "responses": ok("Where recordings go now"),
            },
        }),
    );
    crate::stream::add_paths(paths, generator, problems);
}
