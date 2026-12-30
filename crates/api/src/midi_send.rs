use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

use crate::command::{Operation, Scope};

pub const DEVICE_MAX_CHARS: usize = 128;
pub const SLIDE_SENDS_MAX: usize = 8;

pub(crate) const SEND_MIDI: Operation = Operation {
    id: "live_send_midi",
    path: "/v1/live/send-midi",
    scope: Scope::LiveControl,
    cli: "midi send",
    summary: "Queue a MIDI note, program change, control change or MMC message for a chosen output; the screens do not wait for the device",
};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum MidiSendKind {
    NoteOn,
    NoteOff,
    Program,
    Control,
    Mmc,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum MmcCommand {
    Stop,
    Play,
    FastForward,
    Rewind,
    Record,
    RecordExit,
    Pause,
}

impl MmcCommand {
    #[must_use]
    pub fn code(self) -> u8 {
        match self {
            Self::Stop => 0x01,
            Self::Play => 0x02,
            Self::FastForward => 0x04,
            Self::Rewind => 0x05,
            Self::Record => 0x06,
            Self::RecordExit => 0x07,
            Self::Pause => 0x09,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SendMidi {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub device: Option<String>,
    pub kind: MidiSendKind,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[schemars(range(min = 1, max = 16))]
    pub channel: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[schemars(range(max = 127))]
    pub number: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[schemars(range(max = 127))]
    pub value: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mmc: Option<MmcCommand>,
}

impl SendMidi {
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        if self
            .device
            .as_ref()
            .is_some_and(|name| name.is_empty() || name.chars().count() > DEVICE_MAX_CHARS)
        {
            return Some(format!(
                "a MIDI output name is 1 to {DEVICE_MAX_CHARS} characters"
            ));
        }
        match self.kind {
            MidiSendKind::Mmc => {
                if self.mmc.is_none() {
                    return Some(
                        "an MMC send names stop, play, pause, record, rewind or fast_forward"
                            .into(),
                    );
                }
            }
            MidiSendKind::NoteOn
            | MidiSendKind::NoteOff
            | MidiSendKind::Program
            | MidiSendKind::Control => {
                if self
                    .channel
                    .is_some_and(|channel| !(1..=16).contains(&channel))
                {
                    return Some("a MIDI channel is 1 to 16".into());
                }
                if self.number.is_none_or(|number| number > 127) {
                    return Some("a MIDI note, program or controller is 0 to 127".into());
                }
                if matches!(
                    self.kind,
                    MidiSendKind::NoteOn | MidiSendKind::NoteOff | MidiSendKind::Control
                ) && self.value.is_some_and(|value| value > 127)
                {
                    return Some("a MIDI velocity or controller value is 0 to 127".into());
                }
                if self.kind == MidiSendKind::Control && self.value.is_none() {
                    return Some("a control change names its value, 0 to 127".into());
                }
            }
        }
        None
    }

    #[must_use]
    pub fn bytes(&self) -> Option<Vec<u8>> {
        if self.fault().is_some() {
            return None;
        }
        let channel = self.channel.unwrap_or(1).saturating_sub(1) & 0x0f;
        Some(match self.kind {
            MidiSendKind::NoteOn => vec![
                0x90 | channel,
                self.number.unwrap_or(0),
                self.value.unwrap_or(127),
            ],
            MidiSendKind::NoteOff => vec![
                0x80 | channel,
                self.number.unwrap_or(0),
                self.value.unwrap_or(0),
            ],
            MidiSendKind::Program => vec![0xc0 | channel, self.number.unwrap_or(0)],
            MidiSendKind::Control => vec![
                0xb0 | channel,
                self.number.unwrap_or(0),
                self.value.unwrap_or(0),
            ],
            MidiSendKind::Mmc => vec![0xf0, 0x7f, 0x7f, 0x06, self.mmc?.code(), 0xf7],
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SlideMidi {
    pub slide: u16,
    pub send: SendMidi,
}
