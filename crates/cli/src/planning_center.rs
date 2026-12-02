use anyhow::{Context, Result};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::planning_center::PlanningCenterConnect;

#[derive(Debug, Subcommand)]
pub enum PlanningCenterAction {
    /// Say whether this engine is connected to Planning Center, and to which church
    Status,
    /// Connect with a personal access token; the secret is read from standard input, so it stays out of your shell history, and kept in the macOS Keychain
    Connect {
        /// The token's application id
        #[arg(long)]
        app_id: String,
    },
    /// Forget the token, taking its secret out of the Keychain; playlists already pulled stay
    Disconnect,
}

pub fn run(action: PlanningCenterAction, client: &Client) -> Result<String> {
    Ok(match action {
        PlanningCenterAction::Status => serde_json::to_string(&client.planning_center_status()?)?,
        PlanningCenterAction::Connect { app_id } => {
            let secret = crate::read_stdin().context("reading the secret")?;
            serde_json::to_string(&client.planning_center_connect(&PlanningCenterConnect {
                app_id,
                secret: secret.trim().to_owned(),
            })?)?
        }
        PlanningCenterAction::Disconnect => {
            serde_json::to_string(&client.planning_center_disconnect()?)?
        }
    })
}
