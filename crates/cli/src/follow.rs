use anyhow::{Context, Result};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::follow::FollowSet;

#[derive(Debug, Subcommand)]
pub enum FollowAction {
    /// Say whether this computer follows a main computer as its backup, when the main last answered, and anything it can't show
    Status,
    /// Follow a main computer's live screens as its backup; the main's key, one that only watches, is read from standard input
    Set {
        /// The main's address from its `network status`, such as `http://booth-computer.local:1026`
        address: String,
    },
    /// Take over from the main: this computer runs its own screens from the slide the main last showed
    TakeOver,
    /// Follow the main again after taking over
    Resume,
    /// Stop being a backup, forgetting the main and its key
    Stop,
}

pub fn run(action: FollowAction, client: &Client) -> Result<String> {
    Ok(match action {
        FollowAction::Status => serde_json::to_string(&client.follow()?)?,
        FollowAction::Set { address } => {
            let key = crate::read_stdin().context("reading the main's key")?;
            serde_json::to_string(&client.follow_set(&FollowSet {
                address,
                key: key.trim().to_owned(),
            })?)?
        }
        FollowAction::TakeOver => serde_json::to_string(&client.follow_take_over()?)?,
        FollowAction::Resume => serde_json::to_string(&client.follow_resume()?)?,
        FollowAction::Stop => serde_json::to_string(&client.follow_stop()?)?,
    })
}
