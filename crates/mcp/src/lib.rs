#![forbid(unsafe_code)]
//! Model Context Protocol server over the engine's API, spoken as newline-delimited JSON-RPC
//! on standard input and output. Its tools are projections of the API: one per `Command` kind,
//! hand-written ones for the library an assistant uses most, and one built from the API document
//! for every other operation an agent's token may reach.

mod bibles;
mod decklink;
mod listing;
mod looks;
mod operations;
mod paths;
mod playlists;
mod songs;

use std::fmt;
use std::io::{self, BufRead, Read, Write};
use std::path::Path;
use std::sync::{Mutex, PoisonError};
use std::thread::{self, ScopedJoinHandle};

use paths::Roots;

use base64::Engine as _;
use livepresenter_api::client::{Client, ClientError};
use livepresenter_api::library::Cue;
use livepresenter_api::stage::StageQuery;
use livepresenter_api::{Kind, PRODUCT_NAME, Scope};
use schemars::SchemaGenerator;
use schemars::generate::SchemaSettings;
use serde::de::{self, DeserializeSeed, MapAccess, SeqAccess, Visitor};
use serde_json::{Map, Value, json};

pub const MAX_MESSAGE_BYTES: u64 = 1 << 20;
/// Slow calls waited on at once, so an assistant that keeps asking can't pile up threads.
const SLOW_AT_ONCE: usize = 8;
const PROTOCOL_VERSIONS: [&str; 4] = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"];
const INSTRUCTIONS: &str = "LivePresenter puts words on a church's screens during a live service. \
Read what is live before changing it, change the screens only when you are asked to, and expect a \
refusal unless a person in the booth has let AI run the screens. Every setting, library item and \
output this Mac's operator can change has a tool; `me` says which scopes your token holds.";

const PARSE_ERROR: i64 = -32700;
const INVALID_REQUEST: i64 = -32600;
const METHOD_NOT_FOUND: i64 = -32601;
const INVALID_PARAMS: i64 = -32602;
const NO_SUCH_TOOL: &str = "no tool has that name; tools/list names them all";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Reading {
    LiveStatus,
    AiArmStatus,
    AudienceFrame,
    StreamFrame,
    Stage,
    StageFrame,
    DeckLinkDevices,
    DeckLinkStatus,
    NdiStatus,
    Themes,
    Messages,
    Timers,
    Macros,
    Layouts,
    SyncStatus,
    Media,
    Usage,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Tool {
    Read(Reading),
    Command(Kind),
    Song(songs::SongTool),
    Playlist(playlists::PlaylistTool),
    Bible(bibles::BibleTool),
    DeckLink(decklink::DeckLinkTool),
    Look(looks::LookTool),
    Slides,
    SyncNow,
    Schema,
    Operation(&'static operations::Operation),
}

#[derive(serde::Deserialize, schemars::JsonSchema)]
#[serde(deny_unknown_fields)]
struct SlidesOf {
    /// A song, a passage of a Bible translation, or an item from the media tool.
    cue: Cue,
}

#[derive(serde::Deserialize, schemars::JsonSchema)]
#[serde(deny_unknown_fields)]
struct SchemaOf {
    /// A tool's name, as tools/list gives it.
    name: String,
}

impl Tool {
    fn all() -> Vec<Self> {
        let written = [
            Reading::LiveStatus,
            Reading::AiArmStatus,
            Reading::AudienceFrame,
            Reading::StreamFrame,
            Reading::Stage,
            Reading::StageFrame,
            Reading::DeckLinkDevices,
            Reading::DeckLinkStatus,
            Reading::NdiStatus,
            Reading::Themes,
            Reading::Messages,
            Reading::Timers,
            Reading::Macros,
            Reading::Layouts,
            Reading::SyncStatus,
            Reading::Media,
            Reading::Usage,
        ]
        .into_iter()
        .map(Self::Read)
        .chain(Kind::all().into_iter().map(Self::Command))
        .chain(songs::SongTool::ALL.into_iter().map(Self::Song))
        .chain(playlists::PlaylistTool::ALL.into_iter().map(Self::Playlist))
        .chain(bibles::BibleTool::ALL.into_iter().map(Self::Bible))
        .chain(decklink::DeckLinkTool::ALL.into_iter().map(Self::DeckLink))
        .chain(looks::LookTool::ALL.into_iter().map(Self::Look))
        .chain([Self::Slides, Self::SyncNow, Self::Schema])
        .collect::<Vec<_>>();
        let served: Vec<&str> = written.iter().filter_map(|tool| tool.serves()).collect();
        written
            .into_iter()
            .chain(
                operations::reachable()
                    .filter(|operation| !served.contains(&operation.id.as_str()))
                    .map(Self::Operation),
            )
            .collect()
    }

    /// The operation in the API document this tool sends, if it sends just one.
    fn serves(self) -> Option<&'static str> {
        match self {
            Self::Read(Reading::LiveStatus) => Some("live"),
            Self::Read(Reading::AiArmStatus) => Some("ai_arm"),
            Self::Command(kind) => Some(kind.operation().id),
            Self::Bible(bibles::BibleTool::Show) => None,
            Self::Look(looks::LookTool::ThemeAdd) => Some("theme_import"),
            Self::Operation(operation) => Some(&operation.id),
            tool => Some(tool.name()),
        }
    }

    /// The scope a token needs to use it.
    fn scope(self) -> Option<Scope> {
        match self {
            Self::Bible(bibles::BibleTool::Show) => Some(Scope::LiveControl),
            tool => operations::by_id(tool.serves()?)?.scope,
        }
    }

    fn name(self) -> &'static str {
        match self {
            Self::Read(Reading::LiveStatus) => "live_status",
            Self::Read(Reading::AiArmStatus) => "ai_arm_status",
            Self::Read(Reading::AudienceFrame) => "audience_frame",
            Self::Read(Reading::StreamFrame) => "stream_frame",
            Self::Read(Reading::Stage) => "stage",
            Self::Read(Reading::StageFrame) => "stage_frame",
            Self::Read(Reading::DeckLinkDevices) => "decklink_devices",
            Self::Read(Reading::DeckLinkStatus) => "decklink_status",
            Self::Read(Reading::NdiStatus) => "ndi_status",
            Self::Read(Reading::Themes) => "themes",
            Self::Read(Reading::Messages) => "messages",
            Self::Read(Reading::Timers) => "timers",
            Self::Read(Reading::Macros) => "macros",
            Self::Read(Reading::Layouts) => "layouts",
            Self::Read(Reading::SyncStatus) => "sync_status",
            Self::Read(Reading::Media) => "media",
            Self::Read(Reading::Usage) => "usage",
            Self::Command(kind) => kind.operation().id,
            Self::Song(tool) => tool.name(),
            Self::Playlist(tool) => tool.name(),
            Self::Bible(tool) => tool.name(),
            Self::DeckLink(tool) => tool.name(),
            Self::Look(tool) => tool.name(),
            Self::Slides => "slides",
            Self::SyncNow => "sync_now",
            Self::Schema => "tool_schema",
            Self::Operation(operation) => &operation.id,
        }
    }

    fn asks(self, description: &str, schema: &Value) -> Value {
        json!({
            "name": self.name(),
            "description": description,
            "inputSchema": schema,
            "annotations": { "readOnlyHint": true, "openWorldHint": false },
        })
    }

    fn describe(self) -> Value {
        let read = |description: &str| {
            self.asks(
                description,
                &json!({ "type": "object", "properties": {}, "additionalProperties": false }),
            )
        };
        match self {
            Self::Song(tool) => tool.describe(),
            Self::Playlist(tool) => tool.describe(),
            Self::Bible(tool) => tool.describe(),
            Self::DeckLink(tool) => tool.describe(),
            Self::Look(tool) => tool.describe(),
            Self::Operation(operation) => operation.describe(),
            Self::Slides => self.asks(
                "Read the slides a song, Bible passage or media item opens as, without showing anything",
                &schema_of::<SlidesOf>(),
            ),
            Self::Schema => self.asks(
                "Read a tool's arguments in full, for a tool whose description says they are only outlined",
                &schema_of::<SchemaOf>(),
            ),
            Self::SyncNow => json!({
                "name": self.name(),
                "description": "Sync the library with the church's shared folder now rather than at the next pass: send this Mac's changes and take the others'. A slow folder can take minutes; every other tool still answers meanwhile",
                "inputSchema": { "type": "object", "properties": {}, "additionalProperties": false },
                "annotations": { "readOnlyHint": false, "destructiveHint": false, "idempotentHint": true, "openWorldHint": false },
            }),
            Self::Read(Reading::Media) => read(
                "List the media library: pictures, videos and imported presentations, with the ids a media cue takes",
            ),
            Self::Read(Reading::Usage) => read(
                "Read the CCLI usage log: which songs were shown on which day, with their CCLI numbers, for the church's report",
            ),
            Self::Read(Reading::LiveStatus) => read("Read what is on the audience screens now"),
            Self::Read(Reading::AiArmStatus) => read(
                "Say whether a person has let AI run the screens, and for how many more seconds",
            ),
            Self::Read(Reading::AudienceFrame) => read(
                "See the audience screen as a PNG image, once it has finished moving to the live slide",
            ),
            Self::Read(Reading::StreamFrame) => read(
                "See the stream screen as a PNG image, once it has finished moving to the live slide",
            ),
            Self::Read(Reading::Stage) => self.asks(
                "Read what a stage screen shows: the live words, the next slide's, a timer and the clock",
                &schema_of::<StageQuery>(),
            ),
            Self::Read(Reading::StageFrame) => self.asks(
                "See a stage screen as a PNG image",
                &schema_of::<StageQuery>(),
            ),
            Self::Read(Reading::DeckLinkDevices) => read(
                "List the Blackmagic DeckLink cards and their outputs, or say why none can be used",
            ),
            Self::Read(Reading::Layouts) => {
                read("List the layouts: where a slide's words, fixed text, shapes and pictures sit")
            }
            Self::Read(Reading::SyncStatus) => read(
                "Say whether the library syncs through a shared folder, how the last pass went, and which items two engines changed at once and whose edit was kept",
            ),
            Self::Read(Reading::Macros) => read(
                "List the stored macros, each a list of commands that live_run_macro runs in order",
            ),
            Self::Read(Reading::NdiStatus) => {
                read("Say whether the NDI runtime is installed, and where to get it if not")
            }
            Self::Read(Reading::DeckLinkStatus) => read(
                "Say which DeckLink output the audience screen goes to and whether frames are going out on it",
            ),
            Self::Read(Reading::Timers) => read(
                "List the stored timers the stage can show: countdowns, count-ups and countdowns to a time of day, each started with live_start_timer",
            ),
            Self::Read(Reading::Messages) => read(
                "List the stored messages, such as a page for a child's parent, with each blank in braces that live_show_message fills in",
            ),
            Self::Read(Reading::Themes) => read(
                "List the themes words can be shown in, with their colours, font and placement",
            ),
            Self::Command(kind) => {
                let operation = kind.operation();
                let mut generator = schema_generator();
                let mut description = operation.summary.to_owned();
                if operation.scope == Scope::LiveControl {
                    description.push_str(
                        ". This changes what the congregation sees, so it works only while a person in the booth has let AI run the screens",
                    );
                }
                json!({
                    "name": operation.id,
                    "description": description,
                    "inputSchema": kind.request_schema(&mut generator).to_value(),
                    "annotations": { "readOnlyHint": false, "destructiveHint": false, "openWorldHint": false },
                })
            }
        }
    }

    fn by_name(name: &str) -> Option<Self> {
        Self::all().into_iter().find(|tool| tool.name() == name)
    }
}

fn schema_of<T: schemars::JsonSchema>() -> Value {
    schema_generator().root_schema_for::<T>().to_value()
}

fn schema_generator() -> SchemaGenerator {
    SchemaSettings::draft2020_12()
        .with(|settings| {
            settings.inline_subschemas = true;
            settings.meta_schema = None;
        })
        .into_generator()
}

/// Answers each message on `input` until it ends. A bad message gets a JSON-RPC error and the
/// server reads on; only an I/O error stops it early. Each tool call asks `connect` for a fresh
/// client, so a restarted engine is found where it now listens and a dead one's port is never
/// trusted. Calls are answered in turn, but a slow one is waited on beside the rest, so a clear
/// sent after it takes effect at once.
///
/// # Errors
/// Reading `input` or writing `output` failed.
pub fn serve(
    home: &Path,
    connect: impl Fn() -> Result<Client, ClientError> + Sync,
    input: impl BufRead,
    output: impl Write + Send,
) -> io::Result<()> {
    let output = Mutex::new(output);
    thread::scope(|scope| answer_all(scope, &connect, home, input, &output))
}

fn answer_all<'scope>(
    scope: &'scope thread::Scope<'scope, '_>,
    connect: &'scope (impl Fn() -> Result<Client, ClientError> + Sync),
    home: &'scope Path,
    mut input: impl BufRead,
    output: &'scope Mutex<impl Write + Send>,
) -> io::Result<()> {
    let mut waiting: Vec<ScopedJoinHandle<'_, io::Result<()>>> = Vec::new();
    loop {
        let mut line = Vec::new();
        let read = input
            .by_ref()
            .take(MAX_MESSAGE_BYTES + 2)
            .read_until(b'\n', &mut line)?;
        if read == 0 {
            return Ok(());
        }
        let ended = line.last() == Some(&b'\n');
        if ended {
            line.pop();
            if line.last() == Some(&b'\r') {
                line.pop();
            }
        }
        let reply = if line.len() as u64 > MAX_MESSAGE_BYTES {
            if !ended {
                skip_line(&mut input)?;
            }
            Some(error(
                &Value::Null,
                INVALID_REQUEST,
                "a message is at most 1 MiB",
            ))
        } else if let Some(id) = slow_call(&line) {
            waiting.retain(|one| !one.is_finished());
            if waiting.len() < SLOW_AT_ONCE {
                let work = move || say(output, answer(connect, home, &line));
                waiting.push(thread::Builder::new().spawn_scoped(scope, work)?);
                continue;
            }
            let full = "too many slow calls are waiting; read sync_status or record_status";
            Some(success(&id, refused(full)))
        } else {
            answer(connect, home, &line)
        };
        say(output, reply)?;
    }
}

/// The id of a call the client waits on for longer than its usual 10 seconds.
fn slow_call(line: &[u8]) -> Option<Value> {
    let message = parse_strict(line).ok()?;
    let name = message.pointer("/params/name")?.as_str()?;
    let slow = message.get("method")? == "tools/call" && matches!(name, "sync_now" | "record_stop");
    message.get("id").filter(|_| slow).cloned()
}

fn say(output: &Mutex<impl Write>, reply: Option<Value>) -> io::Result<()> {
    if let Some(reply) = reply {
        let mut output = output.lock().unwrap_or_else(PoisonError::into_inner);
        serde_json::to_writer(&mut *output, &reply)?;
        output.write_all(b"\n")?;
        output.flush()?;
    }
    Ok(())
}

fn skip_line(input: &mut impl BufRead) -> io::Result<()> {
    loop {
        let buffer = input.fill_buf()?;
        if buffer.is_empty() {
            return Ok(());
        }
        if let Some(end) = buffer.iter().position(|&b| b == b'\n') {
            input.consume(end + 1);
            return Ok(());
        }
        let all = buffer.len();
        input.consume(all);
    }
}

fn answer(
    connect: &impl Fn() -> Result<Client, ClientError>,
    home: &Path,
    line: &[u8],
) -> Option<Value> {
    if line.trim_ascii().is_empty() {
        return None;
    }
    let message = match parse_strict(line) {
        Ok(message) => message,
        Err(failure) => {
            return Some(error(
                &Value::Null,
                PARSE_ERROR,
                &format!(
                    "that line isn't JSON with each key once: {}",
                    livepresenter_api::problem::json_fault(&failure)
                ),
            ));
        }
    };
    let Some(message) = message.as_object() else {
        return Some(error(
            &Value::Null,
            INVALID_REQUEST,
            "send one JSON-RPC object a line; batches aren't accepted",
        ));
    };
    let id = match message.get("id") {
        None => None,
        Some(id) if id.is_string() || id.is_i64() || id.is_u64() => Some(id),
        Some(_) => {
            return Some(error(
                &Value::Null,
                INVALID_REQUEST,
                "a request id is a string or an integer",
            ));
        }
    };
    let reply_id = id.unwrap_or(&Value::Null);
    if message.get("jsonrpc").and_then(Value::as_str) != Some("2.0") {
        return Some(error(
            reply_id,
            INVALID_REQUEST,
            "every message carries \"jsonrpc\": \"2.0\"",
        ));
    }
    let method = match message.get("method") {
        Some(Value::String(method)) => method.as_str(),
        None if message.contains_key("result") || message.contains_key("error") => return None,
        _ => {
            return Some(error(
                reply_id,
                INVALID_REQUEST,
                "a request names its method as a string",
            ));
        }
    };
    let id = id?;
    let empty = Map::new();
    let params = match message.get("params") {
        None => &empty,
        Some(Value::Object(params)) => params,
        Some(_) => return Some(error(id, INVALID_PARAMS, "params is an object")),
    };
    Some(match method {
        "initialize" => success(id, initialize(params)),
        "ping" => success(id, json!({})),
        "tools/list" => success(
            id,
            json!({ "tools": usable(connect).into_iter().map(listing::listed).collect::<Vec<_>>() }),
        ),
        "tools/call" => match call(connect, home, params) {
            Ok(result) => success(id, result),
            Err(message) => error(id, INVALID_PARAMS, &message),
        },
        _ => error(
            id,
            METHOD_NOT_FOUND,
            "this server answers initialize, ping, tools/list and tools/call",
        ),
    })
}

/// The tools the token's scopes allow, or all of them while no engine says which it holds.
fn usable(connect: &impl Fn() -> Result<Client, ClientError>) -> Vec<Tool> {
    let mut tools = Tool::all();
    if let Ok(me) = connect().and_then(|client| client.me()) {
        tools.retain(|tool| tool.scope().is_none_or(|scope| me.grant.allows(scope)));
    }
    tools
}

fn initialize(params: &Map<String, Value>) -> Value {
    let asked = params.get("protocolVersion").and_then(Value::as_str);
    let version = PROTOCOL_VERSIONS
        .into_iter()
        .find(|version| Some(*version) == asked)
        .unwrap_or(PROTOCOL_VERSIONS[0]);
    json!({
        "protocolVersion": version,
        "capabilities": { "tools": { "listChanged": false } },
        "serverInfo": { "name": "livepresenter", "title": PRODUCT_NAME, "version": env!("CARGO_PKG_VERSION") },
        "instructions": INSTRUCTIONS,
    })
}

fn call(
    connect: &impl Fn() -> Result<Client, ClientError>,
    home: &Path,
    params: &Map<String, Value>,
) -> Result<Value, String> {
    let name = params
        .get("name")
        .and_then(Value::as_str)
        .ok_or("tools/call needs the tool's name")?;
    let tool = Tool::by_name(name).ok_or(NO_SUCH_TOOL)?;
    let arguments = match params.get("arguments") {
        None | Some(Value::Null) => Value::Object(Map::new()),
        Some(arguments @ Value::Object(_)) => arguments.clone(),
        Some(_) => return Err("arguments is an object".into()),
    };
    let wrong = |failure: &serde_json::Error| {
        refused(&format!(
            "those aren't {name}'s arguments: {}",
            livepresenter_api::problem::json_fault(failure)
        ))
    };
    if tool == Tool::Schema {
        return Ok(
            match serde_json::from_str::<SchemaOf>(&arguments.to_string()) {
                Ok(asked) => {
                    let tool = Tool::by_name(&asked.name).ok_or(NO_SUCH_TOOL)?;
                    as_text(Ok(listing::whole(tool).get("inputSchema")))
                }
                Err(failure) => wrong(&failure),
            },
        );
    }
    let client = match connect() {
        Ok(client) => client,
        Err(failure) => return Ok(refused(&failure.to_string())),
    };
    Ok(match tool {
        Tool::Read(reading @ (Reading::Stage | Reading::StageFrame)) => {
            match serde_json::from_str::<StageQuery>(&arguments.to_string()) {
                Ok(asked) if reading == Reading::Stage => as_text(client.stage(&asked)),
                Ok(asked) => as_image(client.stage_frame(&asked)),
                Err(failure) => wrong(&failure),
            }
        }
        Tool::Read(reading) => {
            if arguments.as_object().is_some_and(|given| !given.is_empty()) {
                return Ok(refused(&format!("{name} takes no arguments")));
            }
            match reading {
                Reading::LiveStatus => as_text(client.state()),
                Reading::AiArmStatus => as_text(client.ai_arm()),
                Reading::DeckLinkDevices => as_text(client.decklink()),
                Reading::DeckLinkStatus => as_text(client.decklink_status()),
                Reading::NdiStatus => as_text(client.ndi()),
                Reading::Themes => as_text(client.themes()),
                Reading::Messages => as_text(client.messages()),
                Reading::Timers => as_text(client.timers()),
                Reading::Macros => as_text(client.macros()),
                Reading::Layouts => as_text(client.layouts()),
                Reading::SyncStatus => as_text(client.sync_status()),
                Reading::Media => as_text(client.media()),
                Reading::Usage => as_text(client.usage()),
                Reading::AudienceFrame => as_settled(client.audience_frame_settled()),
                Reading::StreamFrame => as_settled(client.stream_frame_settled()),
                Reading::Stage | Reading::StageFrame => refused(NO_SUCH_TOOL),
            }
        }
        Tool::Command(kind) => match kind.parse(&arguments.to_string()) {
            Ok(command) => as_text(client.send(&command)),
            Err(failure) => wrong(&failure),
        },
        Tool::Song(tool) => tool.call(&client, &arguments),
        Tool::Playlist(tool) => tool.call(&client, &arguments),
        Tool::Bible(tool) => tool.call(&client, &arguments),
        Tool::DeckLink(tool) => tool.call(&client, arguments),
        Tool::Look(tool) => tool.call(&client, &arguments),
        Tool::Operation(operation) => operation.call(&client, &arguments, &Roots::open(home)),
        Tool::Slides => match serde_json::from_str::<SlidesOf>(&arguments.to_string()) {
            Ok(SlidesOf { cue }) => as_text(client.slides(&cue)),
            Err(failure) => wrong(&failure),
        },
        Tool::Schema => refused(NO_SUCH_TOOL),
        Tool::SyncNow => {
            if arguments.as_object().is_some_and(|given| !given.is_empty()) {
                return Ok(refused(&format!("{name} takes no arguments")));
            }
            as_text(client.sync_now())
        }
    })
}

fn as_text<T: serde::Serialize>(outcome: Result<T, ClientError>) -> Value {
    match outcome {
        Ok(value) => match serde_json::to_string(&value) {
            Ok(text) => json!({ "content": [{ "type": "text", "text": text }] }),
            Err(failure) => refused(&failure.to_string()),
        },
        Err(failure) => refused(&failure.to_string()),
    }
}

/// A screen's picture, with a word of warning when it never stopped moving.
fn as_settled(outcome: Result<(Vec<u8>, bool), ClientError>) -> Value {
    let moving = outcome.as_ref().is_ok_and(|(_, settled)| !settled);
    let mut result = as_image(outcome.map(|(png, _)| png));
    if moving && let Some(content) = result.get_mut("content").and_then(Value::as_array_mut) {
        content.push(json!({
            "type": "text",
            "text": "this screen was still moving from one slide to the next, so the picture may hold both; look again",
        }));
    }
    result
}

fn as_image(outcome: Result<Vec<u8>, ClientError>) -> Value {
    match outcome {
        Ok(png) => as_image_bytes(&png),
        Err(failure) => refused(&failure.to_string()),
    }
}

fn as_image_bytes(png: &[u8]) -> Value {
    json!({ "content": [{
        "type": "image",
        "mimeType": "image/png",
        "data": base64::engine::general_purpose::STANDARD.encode(png),
    }] })
}

fn refused(text: &str) -> Value {
    json!({ "content": [{ "type": "text", "text": listing::refusal(text) }], "isError": true })
}

fn success(id: &Value, result: Value) -> Value {
    let mut reply = Map::new();
    reply.insert("jsonrpc".into(), "2.0".into());
    reply.insert("id".into(), id.clone());
    reply.insert("result".into(), result);
    Value::Object(reply)
}

fn error(id: &Value, code: i64, message: &str) -> Value {
    json!({ "jsonrpc": "2.0", "id": id, "error": { "code": code, "message": message } })
}

fn parse_strict(line: &[u8]) -> Result<Value, serde_json::Error> {
    let mut deserializer = serde_json::Deserializer::from_slice(line);
    let value = Strict.deserialize(&mut deserializer)?;
    deserializer.end()?;
    Ok(value)
}

/// Builds a `Value` but refuses a repeated key, where `serde_json::Value` lets the last copy
/// win: a check and the engine must never read two different messages from one line.
#[derive(Clone, Copy)]
struct Strict;

impl<'de> DeserializeSeed<'de> for Strict {
    type Value = Value;

    fn deserialize<D: serde::Deserializer<'de>>(self, deserializer: D) -> Result<Value, D::Error> {
        deserializer.deserialize_any(self)
    }
}

impl<'de> Visitor<'de> for Strict {
    type Value = Value;

    fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.write_str("a JSON value")
    }

    fn visit_bool<E: de::Error>(self, v: bool) -> Result<Value, E> {
        Ok(Value::Bool(v))
    }

    fn visit_i64<E: de::Error>(self, v: i64) -> Result<Value, E> {
        Ok(Value::from(v))
    }

    fn visit_u64<E: de::Error>(self, v: u64) -> Result<Value, E> {
        Ok(Value::from(v))
    }

    fn visit_f64<E: de::Error>(self, v: f64) -> Result<Value, E> {
        Ok(Value::from(v))
    }

    fn visit_str<E: de::Error>(self, v: &str) -> Result<Value, E> {
        Ok(Value::String(v.to_owned()))
    }

    fn visit_string<E: de::Error>(self, v: String) -> Result<Value, E> {
        Ok(Value::String(v))
    }

    fn visit_unit<E: de::Error>(self) -> Result<Value, E> {
        Ok(Value::Null)
    }

    fn visit_seq<A: SeqAccess<'de>>(self, mut seq: A) -> Result<Value, A::Error> {
        let mut items = Vec::new();
        while let Some(item) = seq.next_element_seed(self)? {
            items.push(item);
        }
        Ok(Value::Array(items))
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Value, A::Error> {
        let mut object = Map::new();
        while let Some(key) = map.next_key::<String>()? {
            if object.contains_key(&key) {
                return Err(de::Error::custom("a key appears twice in one object"));
            }
            let value = map.next_value_seed(self)?;
            object.insert(key, value);
        }
        Ok(Value::Object(object))
    }
}
