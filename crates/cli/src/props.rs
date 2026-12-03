use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::library::MediaId;
use livepresenter_api::props::{ClearProp, ShowProp};
use livepresenter_api::{Command, LiveCmd};

#[derive(Debug, Subcommand)]
pub enum PropAction {
    /// Put a picture from Media, such as a logo, above the slides, such as `prop show church-logo`
    Show { media: String },
    /// Take the prop down, leaving the slides under it
    Clear,
}

pub fn run(action: PropAction, client: &Client) -> Result<String> {
    let command = match action {
        PropAction::Show { media } => LiveCmd::ShowProp(ShowProp {
            media: MediaId::try_from(media)?,
        }),
        PropAction::Clear => LiveCmd::ClearProp(ClearProp {}),
    };
    Ok(serde_json::to_string(
        &client.send(&Command::Live(command))?,
    )?)
}
