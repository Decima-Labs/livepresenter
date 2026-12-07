use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::singer::{SingerChoice, SingerFollowSet};

#[derive(Debug, Subcommand)]
pub enum SingerAction {
    /// List the Mac's sound inputs, the one listened to for the lead vocal, and how loud it is now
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
    /// Whether the engine advances the live song as the lead vocal sings; turn it on or off, or
    /// show whether it is on
    Follow {
        /// Advance slides to match the lead vocal's words
        #[arg(long, conflicts_with = "off")]
        on: bool,
        /// Stop advancing from the lead vocal
        #[arg(long)]
        off: bool,
    },
}

pub fn run(action: SingerAction, client: &Client) -> Result<String> {
    Ok(match action {
        SingerAction::Status => serde_json::to_string(&client.singer()?)?,
        SingerAction::Heard => serde_json::to_string(&client.singer_heard()?)?,
        SingerAction::Choose {
            device, channel, ..
        } => serde_json::to_string(&client.singer_choose(&SingerChoice { device, channel })?)?,
        SingerAction::Follow { on, off } => {
            if on || off {
                serde_json::to_string(&client.singer_follow_set(&SingerFollowSet { follow: on })?)?
            } else {
                serde_json::to_string(&client.singer_follow()?)?
            }
        }
    })
}
