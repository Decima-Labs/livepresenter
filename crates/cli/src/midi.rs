use anyhow::{Result, anyhow};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::midi::MidiTriggers;
use livepresenter_api::midi_send::{MidiSendKind, MmcCommand, SendMidi};
use livepresenter_api::problem::json_fault;

#[derive(Debug, Subcommand)]
pub enum MidiAction {
    /// List the MIDI triggers, the MIDI devices on this Mac and the last note or program change heard
    Status,
    /// Replace the MIDI triggers with those on standard input, such as
    /// {"triggers":[{"on":{"kind":"note","channel":1,"number":60},"macro":"sermon"}]}; a program
    /// change is "kind":"program", and a trigger with no channel takes any
    Set,
    /// Queue a MIDI message for a chosen output; the screens do not wait for the device
    Send {
        #[arg(long)]
        device: Option<String>,
        #[arg(long, value_enum)]
        kind: SendKind,
        #[arg(long)]
        channel: Option<u8>,
        #[arg(long)]
        number: Option<u8>,
        #[arg(long)]
        value: Option<u8>,
        #[arg(long, value_enum)]
        mmc: Option<MmcArg>,
    },
}

#[derive(Debug, Clone, Copy, clap::ValueEnum)]
pub enum SendKind {
    NoteOn,
    NoteOff,
    Program,
    Control,
    Mmc,
}

#[derive(Debug, Clone, Copy, clap::ValueEnum)]
pub enum MmcArg {
    Stop,
    Play,
    FastForward,
    Rewind,
    Record,
    RecordExit,
    Pause,
}

pub fn run(action: &MidiAction, client: &Client) -> Result<String> {
    Ok(match action {
        MidiAction::Status => serde_json::to_string(&client.midi()?)?,
        MidiAction::Set => {
            let json = crate::read_stdin()?;
            let triggers: MidiTriggers = serde_json::from_str(&json).map_err(|error| {
                anyhow!("the triggers on standard input: {}", json_fault(&error))
            })?;
            serde_json::to_string(&client.midi_set(&triggers)?)?
        }
        MidiAction::Send {
            device,
            kind,
            channel,
            number,
            value,
            mmc,
        } => {
            let send = SendMidi {
                device: device.clone(),
                kind: match kind {
                    SendKind::NoteOn => MidiSendKind::NoteOn,
                    SendKind::NoteOff => MidiSendKind::NoteOff,
                    SendKind::Program => MidiSendKind::Program,
                    SendKind::Control => MidiSendKind::Control,
                    SendKind::Mmc => MidiSendKind::Mmc,
                },
                channel: *channel,
                number: *number,
                value: *value,
                mmc: mmc.map(|mmc| match mmc {
                    MmcArg::Stop => MmcCommand::Stop,
                    MmcArg::Play => MmcCommand::Play,
                    MmcArg::FastForward => MmcCommand::FastForward,
                    MmcArg::Rewind => MmcCommand::Rewind,
                    MmcArg::Record => MmcCommand::Record,
                    MmcArg::RecordExit => MmcCommand::RecordExit,
                    MmcArg::Pause => MmcCommand::Pause,
                }),
            };
            serde_json::to_string(&client.send(&Command::Live(LiveCmd::SendMidi(send)))?)?
        }
    })
}
