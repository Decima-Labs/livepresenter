//! MIDI in: a note or program change from a pad, keyboard or show controller on this Mac runs a
//! stored macro, as a remote that runs the screens would. A note no trigger takes runs
//! ProPresenter's MIDI Map, so a band's Playback, Prime or Ableton Live set
//! made to run ProPresenter's slides runs these unchanged.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::MacroId;
use crate::routes;
use crate::songs::SectionId;

pub const MIDI_TRIGGERS_MAX: usize = 128;

/// ProPresenter's MIDI Map, in the order its Auto Fill numbers it from the start note: the note at
/// each place runs that action, and for those that pick one of several, the note's velocity, 1 to
/// 127, says which, counting from 1.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum ProAction {
    ClearAll,
    ClearSlide,
    ClearBackground,
    ClearProps,
    ClearAudio,
    BailToLogo,
    VideoToStart,
    VideoPlayPause,
    VideoPlay,
    VideoPause,
    NextItem,
    PreviousItem,
    NextSlide,
    PreviousSlide,
    StartTimeline,
    StopTimeline,
    RewindTimeline,
    /// Picks the playlist the next Select Item counts in, in the order `playlist list` gives.
    SelectPlaylist,
    /// Picks the item the next Trigger Slide counts in; nothing on the screens changes.
    SelectItem,
    /// Puts up the picked item's slide at the velocity's number, in the order it is sung; with
    /// no item picked, the live item's.
    TriggerSlide,
    SelectMediaPlaylist,
    TriggerMedia,
    SelectAudioPlaylist,
    TriggerAudio,
    TriggerProp,
    StartClock,
    StopClock,
    ResetClock,
    ClearMessages,
}

/// The actions in the MIDI Map's order: the note `from + n` runs `PRO_ACTIONS[n]`.
pub const PRO_ACTIONS: [ProAction; 29] = [
    ProAction::ClearAll,
    ProAction::ClearSlide,
    ProAction::ClearBackground,
    ProAction::ClearProps,
    ProAction::ClearAudio,
    ProAction::BailToLogo,
    ProAction::VideoToStart,
    ProAction::VideoPlayPause,
    ProAction::VideoPlay,
    ProAction::VideoPause,
    ProAction::NextItem,
    ProAction::PreviousItem,
    ProAction::NextSlide,
    ProAction::PreviousSlide,
    ProAction::StartTimeline,
    ProAction::StopTimeline,
    ProAction::RewindTimeline,
    ProAction::SelectPlaylist,
    ProAction::SelectItem,
    ProAction::TriggerSlide,
    ProAction::SelectMediaPlaylist,
    ProAction::TriggerMedia,
    ProAction::SelectAudioPlaylist,
    ProAction::TriggerAudio,
    ProAction::TriggerProp,
    ProAction::StartClock,
    ProAction::StopClock,
    ProAction::ResetClock,
    ProAction::ClearMessages,
];

/// The highest note the MIDI Map can start at and still fit under 128.
pub const PRO_MAP_FROM_MAX: u8 = 99;

impl ProAction {
    /// The action a note runs when the map starts at `from`.
    #[must_use]
    pub fn of(from: u8, note: u8) -> Option<Self> {
        PRO_ACTIONS
            .get(usize::from(note.checked_sub(from)?))
            .copied()
    }
}

/// Auto Fill from 0, as the Playback and Prime guides set ProPresenter's map.
#[expect(
    clippy::unnecessary_wraps,
    reason = "serde's default for an Option field"
)]
fn pro_map_from() -> Option<u8> {
    Some(0)
}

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

/// Which MIDI messages run which macros. The first trigger that matches a message runs; a note
/// none takes runs ProPresenter's MIDI Map.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MidiTriggers {
    pub triggers: Vec<MidiTrigger>,
    /// The note ProPresenter's MIDI Map starts at, as its Auto Fill box says: 0 unless given, as
    /// Playback, Prime and Ableton sets made for ProPresenter expect. `null` turns the map off.
    #[serde(default = "pro_map_from")]
    #[schemars(range(max = 99))]
    pub propresenter_map: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub output: Option<String>,
}

impl Default for MidiTriggers {
    fn default() -> Self {
        Self {
            triggers: Vec::new(),
            propresenter_map: pro_map_from(),
            output: None,
        }
    }
}

impl MidiTriggers {
    /// Why the engine won't keep these triggers, if it won't.
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        if self.triggers.len() > MIDI_TRIGGERS_MAX {
            return Some(format!("at most {MIDI_TRIGGERS_MAX} MIDI triggers"));
        }
        if self.output.as_ref().is_some_and(|name| {
            name.is_empty() || name.chars().count() > crate::midi_send::DEVICE_MAX_CHARS
        }) {
            return Some(format!(
                "a MIDI output name is 1 to {} characters",
                crate::midi_send::DEVICE_MAX_CHARS
            ));
        }
        if self
            .propresenter_map
            .is_some_and(|from| from > PRO_MAP_FROM_MAX)
        {
            return Some(format!(
                "ProPresenter's MIDI Map starts at note 0 to {PRO_MAP_FROM_MAX}, so all {} of its notes fit",
                PRO_ACTIONS.len()
            ));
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
    /// A note's velocity, 1 to 127; absent for a program change.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[schemars(range(min = 1, max = 127))]
    pub velocity: Option<u8>,
    /// The macro it ran, if a trigger matched.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub r#macro: Option<MacroId>,
    /// What ProPresenter's MIDI Map did with a note no trigger took.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub propresenter: Option<ProHeard>,
}

/// A note ProPresenter's MIDI Map ran.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ProHeard {
    pub action: ProAction,
    /// The playlist, item, slide or clock it picked, counting from 1, for an action that picks
    /// one by the note's velocity.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub number: Option<u8>,
    /// The song section the slide it put up is in, such as `chorus`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub section: Option<SectionId>,
    /// Why it did nothing, when it didn't.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub problem: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MidiStatus {
    pub triggers: Vec<MidiTrigger>,
    /// The MIDI devices this Mac has now, network sessions and the IAC bus among them; the
    /// engine listens to all of them.
    pub devices: Vec<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub outputs: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub output: Option<String>,
    /// The note ProPresenter's MIDI Map starts at, or absent while it's off.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub propresenter_map: Option<u8>,
    /// The last note or program change heard since the engine started.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub heard: Option<MidiHeard>,
    /// The last note ProPresenter's MIDI Map ran since the engine started, as a band's backing
    /// tracks send them.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cue: Option<MidiHeard>,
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
                "summary": "Replace the MIDI triggers: each note or program change runs a stored macro, as a remote that runs the screens would, and a note none takes runs ProPresenter's MIDI Map from `propresenter_map`; they are kept across restarts",
                "x-scope": "library:write",
                "x-cli": "midi set",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<MidiTriggers>().to_value() } } },
                "responses": ok,
            },
        }),
    );
}
