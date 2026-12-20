use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;

#[derive(Debug, Clone, Copy, Subcommand)]
pub enum InputAction {
    /// List the cameras and capture cards connected to this computer as JSON; show one live with
    /// `livepresenter live cue '{"kind":"input","input":"<input>"}'`
    List,
}

pub fn run(action: InputAction, client: &Client) -> Result<String> {
    Ok(match action {
        InputAction::List => serde_json::to_string(&client.inputs()?)?,
    })
}
