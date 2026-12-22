use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;

#[derive(Debug, Clone, Copy, Subcommand)]
pub enum InputAction {
    /// List the cameras and capture cards connected to this Mac as JSON; show one live with
    /// `livepresenter live cue '{"kind":"input","input":"<input>"}'`
    List,
    /// Whether macOS lets `LivePresenter` use the cameras: allowed, undecided or blocked
    Access,
    /// Have macOS ask whoever is at the Mac to allow the cameras, if nobody has been asked yet
    Ask,
}

pub fn run(action: InputAction, client: &Client) -> Result<String> {
    Ok(match action {
        InputAction::List => serde_json::to_string(&client.inputs()?)?,
        InputAction::Access => serde_json::to_string(&client.input_access()?)?,
        InputAction::Ask => serde_json::to_string(&client.input_ask()?)?,
    })
}
