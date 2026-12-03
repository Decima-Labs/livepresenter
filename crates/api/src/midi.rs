//! MIDI in: a note or program change from a pad, keyboard or show controller on this Mac runs a
//! stored macro, as a remote that runs the screens would.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::MacroId;
use crate::routes;

pub const MIDI_TRIGGERS_MAX: usize = 128;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum MidiKind {
    /// A note on, from a key or pad; its number is the note, 60 being middle C. A note on at
    /// velocity 0 is a note off, and runs nothing.
    Note,
    /// A program change; its number is the program, 0 to 127 as sent.
    Program,
}

/// A MIDI message a trigger waits for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MidiMessage {
    pub kind: MidiKind,
    /// 1 to 16; any channel when not given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[schemars(range(min = 1, max = 16))]
    pub channel: Option<u8>,
    #[schemars(range(max = 127))]
    pub number: u8,
}

impl MidiMessage {
    /// Whether a message heard on `channel` (1 to 16) sets this trigger off.
    #[must_use]
    pub fn matches(&self, kind: MidiKind, channel: u8, number: u8) -> bool {
        self.kind == kind && self.number == number && self.channel.is_none_or(|c| c == channel)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MidiTrigger {
    pub on: MidiMessage,
    pub r#macro: MacroId,
}

/// Which MIDI messages run which macros. The first trigger that matches a message runs.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MidiTriggers {
    pub triggers: Vec<MidiTrigger>,
}

impl MidiTriggers {
    /// Why the engine won't keep these triggers, if it won't.
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        if self.triggers.len() > MIDI_TRIGGERS_MAX {
            return Some(format!("at most {MIDI_TRIGGERS_MAX} MIDI triggers"));
        }
        for (index, trigger) in self.triggers.iter().enumerate() {
            let on = trigger.on;
            if on
                .channel
                .is_some_and(|channel| !(1..=16).contains(&channel))
            {
                return Some("a MIDI channel is 1 to 16".into());
            }
            if on.number > 127 {
                return Some("a MIDI note or program is 0 to 127".into());
            }
            if self
                .triggers
                .iter()
                .take(index)
                .any(|before| before.on == on)
            {
                return Some("two triggers wait for the same MIDI message".into());
            }
        }
        None
    }
}

/// A message the engine heard, whether or not it ran a macro, so a person can see what a pad sends.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MidiHeard {
    /// The MIDI device it came from, as macOS names it.
    pub device: String,
    pub kind: MidiKind,
    #[schemars(range(min = 1, max = 16))]
    pub channel: u8,
    #[schemars(range(max = 127))]
    pub number: u8,
    /// The macro it ran, if a trigger matched.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub r#macro: Option<MacroId>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MidiStatus {
    pub triggers: Vec<MidiTrigger>,
    /// The MIDI devices this Mac has now; the engine listens to all of them.
    pub devices: Vec<String>,
    /// The last note or program change heard since the engine started.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub heard: Option<MidiHeard>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let status = generator.subschema_for::<MidiStatus>().to_value();
    let ok = json!({
        "200": { "description": "The MIDI triggers, the MIDI devices on this Mac and the last message heard", "content": { "application/json": { "schema": status } } },
        "default": problems,
    });
    paths.insert(
        routes::MIDI.into(),
        json!({
            "get": {
                "operationId": "midi_status",
                "summary": "List the MIDI triggers, the MIDI devices on this Mac and the last note or program change heard",
                "x-scope": "library:read",
                "x-cli": "midi status",
                "responses": ok.clone(),
            },
            "put": {
                "operationId": "midi_set",
                "summary": "Replace the MIDI triggers: each note or program change runs a stored macro, as a remote that runs the screens would; they are kept across restarts",
                "x-scope": "library:write",
                "x-cli": "midi set",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<MidiTriggers>().to_value() } } },
                "responses": ok,
            },
        }),
    );
}
