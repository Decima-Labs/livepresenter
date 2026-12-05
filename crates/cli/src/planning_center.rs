use anyhow::{Context, Result};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::planning_center::{
    PlanningCenterConnect, PlanningCenterFill, PlanningCenterImport, PlanningCenterLive,
};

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
    /// List the next plans of each service type, soonest first
    Plans,
    /// Pull a plan into a playlist; songs match the library by CCLI number, then by title, and anything else becomes a placeholder
    Import {
        /// The service type's id, as plans lists it
        #[arg(long)]
        service_type: String,
        /// The plan's id, as plans lists it
        #[arg(long)]
        plan: String,
    },
    /// Fill a pulled playlist's placeholders from the library in one step; without --apply it only says what would fill each
    Fill {
        /// The playlist's id, such as planning-center-9001
        playlist: String,
        /// Fill them, rather than only saying what would
        #[arg(long)]
        apply: bool,
        /// Make a song from the plan's lyrics for each song the library hasn't got
        #[arg(long)]
        lyrics: bool,
    },
    /// List the playlists kept in step with their plans, with when each was last read and what last changed
    Links,
    /// Move Planning Center Services LIVE to each pulled plan's item as it goes live, or stop; it's off until turned on
    Live {
        #[arg(value_parser = ["on", "off"])]
        state: String,
    },
    /// Read every linked plan now, rather than waiting for the next 30-second check; the live item is never moved
    Sync,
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
        PlanningCenterAction::Plans => serde_json::to_string(&client.planning_center_plans()?)?,
        PlanningCenterAction::Import { service_type, plan } => serde_json::to_string(
            &client.planning_center_import(&PlanningCenterImport { service_type, plan })?,
        )?,
        PlanningCenterAction::Fill {
            playlist,
            apply,
            lyrics,
        } => serde_json::to_string(
            &client.planning_center_fill(&PlanningCenterFill {
                playlist: livepresenter_api::library::PlaylistId::try_from(playlist)
                    .context("that isn't a playlist id")?,
                apply,
                lyrics,
            })?,
        )?,
        PlanningCenterAction::Links => serde_json::to_string(&client.planning_center_links()?)?,
        PlanningCenterAction::Live { state } => {
            serde_json::to_string(&client.planning_center_live(&PlanningCenterLive {
                advance: state == "on",
            })?)?
        }
        PlanningCenterAction::Sync => serde_json::to_string(&client.planning_center_sync()?)?,
    })
}
