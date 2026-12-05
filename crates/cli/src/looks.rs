use anyhow::{Result, anyhow};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::library::LookId;
use livepresenter_api::problem::json_fault;
use livepresenter_api::screen_looks::{ScreenLook, UseLook};

#[derive(Debug, Subcommand)]
pub enum LookAction {
    /// List the library's own looks as JSON, in order
    List,
    /// Print one look as JSON, as add and update read it
    Show { id: String },
    /// Store a look read as JSON from standard input
    Add,
    /// Replace the stored look with the id of the one read from standard input
    Update,
    /// Delete a look
    Delete { id: String },
    /// Switch the screens to a look: everything, words, room, stream, or one of the library's own
    Use { id: String },
}

pub fn run(action: LookAction, client: &Client) -> Result<String> {
    Ok(match action {
        LookAction::List => serde_json::to_string(&client.looks()?)?,
        LookAction::Show { id } => serde_json::to_string(&client.look(&LookId::try_from(id)?)?)?,
        LookAction::Add => serde_json::to_string(&client.look_add(&read()?)?)?,
        LookAction::Update => serde_json::to_string(&client.look_update(&read()?)?)?,
        LookAction::Delete { id } => {
            serde_json::to_string(&client.look_delete(&LookId::try_from(id)?)?)?
        }
        LookAction::Use { id } => {
            let look = LookId::try_from(id)?;
            let command = Command::Live(LiveCmd::UseLook(UseLook { look }));
            serde_json::to_string(&client.send(&command)?)?
        }
    })
}

fn read() -> Result<ScreenLook> {
    let json = crate::read_stdin()?;
    serde_json::from_str(&json)
        .map_err(|error| anyhow!("the look on standard input: {}", json_fault(&error)))
}
