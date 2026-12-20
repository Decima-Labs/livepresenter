use anyhow::Result;
use clap::{Subcommand, ValueEnum};
use livepresenter_api::client::Client;
use livepresenter_api::singer::{SingerChoice, SingerSwitch};

#[derive(Debug, Subcommand)]
pub enum SingerAction {
    /// List the computer's sound inputs, the one listened to for the lead vocal, and how loud it is now
    Status,
    /// The words heard from the lead vocal in the last few seconds and how sure the speech model
    /// is of them
    Heard,
    /// Choose the sound input and channel the lead vocal arrives on, such as a Dante Virtual
    /// Soundcard channel; kept across restarts
    Choose {
        /// A `device` from `livepresenter singer status`
        #[arg(required_unless_present = "off", conflicts_with = "off")]
        device: Option<String>,
        /// Stop listening
        #[arg(long)]
        off: bool,
        /// The channel the lead vocal is on, counting from 1; none is channel 1
        #[arg(long, requires = "device")]
        channel: Option<u16>,
    },
    /// Turn on or off switching the live playlist item, or jumping to another group, from heard
    /// words; kept across restarts
    Switch {
        /// `on` puts matching playlist songs and groups up from what is heard; `off` leaves the
        /// live item alone
        state: SwitchState,
    },
}

#[derive(Debug, Clone, Copy, ValueEnum)]
pub enum SwitchState {
    On,
    Off,
}

pub fn run(action: SingerAction, client: &Client) -> Result<String> {
    Ok(match action {
        SingerAction::Status => serde_json::to_string(&client.singer()?)?,
        SingerAction::Heard => serde_json::to_string(&client.singer_heard()?)?,
        SingerAction::Choose {
            device, channel, ..
        } => serde_json::to_string(&client.singer_choose(&SingerChoice { device, channel })?)?,
        SingerAction::Switch { state } => {
            serde_json::to_string(&client.singer_switch(&SingerSwitch {
                on: matches!(state, SwitchState::On),
            })?)?
        }
    })
}
