use anyhow::{Result, anyhow};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::library::StageLayoutId;
use livepresenter_api::problem::json_fault;
use livepresenter_api::stage_layouts::{SetStageLayout, StageLayout};

use crate::stage::StageScreenArg;

#[derive(Debug, Subcommand)]
pub enum StageLayoutAction {
    /// List the stage layouts as JSON
    List,
    /// Print one stage layout as JSON, as add and update read it
    Show { id: String },
    /// Store a stage layout read as JSON from standard input
    Add,
    /// Replace the stored stage layout with the id of the one read from standard input
    Update,
    /// Delete a stage layout
    Delete { id: String },
    /// Put a stage layout on a stage screen; left out, the stage screen's own arrangement
    Use {
        id: Option<String>,
        /// The stage screen to put it on
        #[arg(long, value_enum, default_value_t = StageScreenArg::Stage)]
        screen: StageScreenArg,
    },
}

pub fn run(action: StageLayoutAction, client: &Client) -> Result<String> {
    Ok(match action {
        StageLayoutAction::List => serde_json::to_string(&client.stage_layouts()?)?,
        StageLayoutAction::Show { id } => {
            serde_json::to_string(&client.stage_layout(&StageLayoutId::try_from(id)?)?)?
        }
        StageLayoutAction::Add => serde_json::to_string(&client.stage_layout_add(&read()?)?)?,
        StageLayoutAction::Update => serde_json::to_string(&client.stage_layout_update(&read()?)?)?,
        StageLayoutAction::Delete { id } => {
            serde_json::to_string(&client.stage_layout_delete(&StageLayoutId::try_from(id)?)?)?
        }
        StageLayoutAction::Use { id, screen } => {
            let layout = id.map(StageLayoutId::try_from).transpose()?;
            let screen = (screen == StageScreenArg::StageTwo).then_some(screen.into());
            let command = Command::Live(LiveCmd::SetStageLayout(SetStageLayout { layout, screen }));
            serde_json::to_string(&client.send(&command)?)?
        }
    })
}

fn read() -> Result<StageLayout> {
    let json = crate::read_stdin()?;
    serde_json::from_str(&json)
        .map_err(|error| anyhow!("the stage layout on standard input: {}", json_fault(&error)))
}
