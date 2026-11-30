#![forbid(unsafe_code)]

use std::io::Write;
use std::path::PathBuf;

use anyhow::{Context, Result};
use clap::{Parser, Subcommand};
use livepresenter_api::client::Client;
use livepresenter_api::{Clear, Command, LiveCmd, ShowText, SlideText};

#[derive(Debug, Parser)]
#[command(
    name = "livepresenter",
    version,
    about = "Drive a running engine from the command line"
)]
struct Cli {
    #[arg(long, global = true, env = "LIVEPRESENTER_HOME")]
    home: Option<PathBuf>,
    #[command(subcommand)]
    action: Action,
}

#[derive(Debug, Subcommand)]
enum Action {
    /// What is on the audience screens
    #[command(subcommand)]
    Live(LiveAction),
    /// Whether the engine is up
    Health,
    /// Save the audience screen as a PNG
    Frame {
        #[arg(long)]
        out: PathBuf,
    },
    /// Print the `OpenAPI` 3.1 document for the engine's API
    Openapi,
}

#[derive(Debug, Subcommand)]
enum LiveAction {
    /// Put words on every audience screen
    Show { text: String },
    /// Clear the audience screens
    Clear,
    /// Print what is live
    Status,
}

fn main() -> Result<()> {
    let cli = Cli::parse();
    let printed = match cli.action {
        Action::Openapi => serde_json::to_string_pretty(&livepresenter_api::openapi::document())?,
        action => run(action, &client(cli.home)?)?,
    };
    writeln!(std::io::stdout().lock(), "{printed}")?;
    Ok(())
}

fn client(home: Option<PathBuf>) -> Result<Client> {
    let home = match home {
        Some(home) => home,
        None => livepresenter_api::home::default_dir()
            .context("no data folder on this system; pass --home")?,
    };
    Ok(Client::from_home(&home)?)
}

fn run(action: Action, client: &Client) -> Result<String> {
    Ok(match action {
        Action::Live(LiveAction::Show { text }) => {
            let text = SlideText::try_from(text)?;
            let command = Command::Live(LiveCmd::ShowText(ShowText { text }));
            serde_json::to_string(&client.send(&command)?)?
        }
        Action::Live(LiveAction::Clear) => {
            let command = Command::Live(LiveCmd::Clear(Clear {}));
            serde_json::to_string(&client.send(&command)?)?
        }
        Action::Live(LiveAction::Status) => serde_json::to_string(&client.state()?)?,
        Action::Health => serde_json::to_string(&client.health()?)?,
        Action::Frame { out } => {
            let png = client.audience_frame()?;
            std::fs::write(&out, &png).with_context(|| format!("writing {}", out.display()))?;
            serde_json::to_string(&serde_json::json!({ "path": out, "bytes": png.len() }))?
        }
        Action::Openapi => serde_json::to_string_pretty(&livepresenter_api::openapi::document())?,
    })
}
