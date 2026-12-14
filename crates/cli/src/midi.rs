use anyhow::{Result, anyhow};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::midi::MidiTriggers;
use livepresenter_api::problem::json_fault;

#[derive(Debug, Subcommand)]
pub enum MidiAction {
    /// List the MIDI triggers, the MIDI devices on this computer and the last note or program change heard
    Status,
    /// Replace the MIDI triggers with those on standard input, such as
    /// {"triggers":[{"on":{"kind":"note","channel":1,"number":60},"macro":"sermon"}]}; a program
    /// change is "kind":"program", and a trigger with no channel takes any
    Set,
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
    })
}
