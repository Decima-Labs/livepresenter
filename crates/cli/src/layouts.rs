use anyhow::{Result, anyhow};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::layouts::Layout;
use livepresenter_api::library::LayoutId;
use livepresenter_api::problem::json_fault;

#[derive(Debug, Subcommand)]
pub enum LayoutAction {
    /// List the layouts as JSON
    List,
    /// Print one layout as JSON, as add and update read it
    Show { id: String },
    /// Store a layout read as JSON from standard input
    Add,
    /// Replace the stored layout with the id of the one read from standard input
    Update,
    /// Delete a layout
    Delete { id: String },
}

pub fn run(action: LayoutAction, client: &Client) -> Result<String> {
    Ok(match action {
        LayoutAction::List => serde_json::to_string(&client.layouts()?)?,
        LayoutAction::Show { id } => {
            serde_json::to_string(&client.layout(&LayoutId::try_from(id)?)?)?
        }
        LayoutAction::Add => serde_json::to_string(&client.layout_add(&read()?)?)?,
        LayoutAction::Update => serde_json::to_string(&client.layout_update(&read()?)?)?,
        LayoutAction::Delete { id } => {
            serde_json::to_string(&client.layout_delete(&LayoutId::try_from(id)?)?)?
        }
    })
}

fn read() -> Result<Layout> {
    let json = crate::read_stdin()?;
    serde_json::from_str(&json)
        .map_err(|error| anyhow!("the layout on standard input: {}", json_fault(&error)))
}
