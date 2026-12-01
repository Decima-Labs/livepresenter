use anyhow::{Result, anyhow};
use clap::Subcommand;
use livepresenter_api::client::Client;
use std::path::PathBuf;

use livepresenter_api::SlideText;
use livepresenter_api::layouts::{Layout, LayoutPreview};
use livepresenter_api::library::LayoutId;
use livepresenter_api::problem::json_fault;
use livepresenter_api::theme::ThemeId;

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
    /// Draw the layout read from standard input as a PNG, without saving it or changing what is
    /// live
    Preview {
        #[arg(long)]
        out: PathBuf,
        /// The theme the words are shown in; see `livepresenter theme list`
        #[arg(long)]
        theme: Option<String>,
        /// The words to put in the layout's words box
        #[arg(long)]
        text: Option<String>,
    },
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
        LayoutAction::Preview { out, theme, text } => {
            let preview = LayoutPreview {
                layout: read()?,
                theme: theme.map(ThemeId::try_from).transpose()?,
                text: text.map(SlideText::try_from).transpose()?,
            };
            crate::saved(&out, &client.layout_preview(&preview)?)?
        }
    })
}

fn read() -> Result<Layout> {
    let json = crate::read_stdin()?;
    serde_json::from_str(&json)
        .map_err(|error| anyhow!("the layout on standard input: {}", json_fault(&error)))
}
