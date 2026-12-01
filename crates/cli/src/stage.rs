use std::path::PathBuf;

use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::library::TimerId;

#[derive(Debug, Subcommand)]
pub enum StageAction {
    /// Print what the stage screen shows as JSON: the live words, the next slide's, a timer and the clock
    Show {
        /// Show this timer rather than the first started one
        #[arg(long)]
        timer: Option<String>,
    },
    /// Save the stage screen as a PNG
    Frame {
        #[arg(long)]
        out: PathBuf,
        /// Show this timer rather than the first started one
        #[arg(long)]
        timer: Option<String>,
    },
}

pub fn run(action: StageAction, client: &Client) -> Result<String> {
    Ok(match action {
        StageAction::Show { timer } => {
            serde_json::to_string(&client.stage(timer_id(timer)?.as_ref())?)?
        }
        StageAction::Frame { out, timer } => {
            crate::saved(&out, &client.stage_frame(timer_id(timer)?.as_ref())?)?
        }
    })
}

fn timer_id(timer: Option<String>) -> Result<Option<TimerId>> {
    Ok(timer.map(TimerId::try_from).transpose()?)
}
