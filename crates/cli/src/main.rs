#![forbid(unsafe_code)]

use std::io::Write;
use std::path::PathBuf;

use anyhow::{Context, Result};
use clap::{Parser, Subcommand};
use livepresenter_api::client::Client;
use livepresenter_api::{Command, SlideText};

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
    Show {
        text: String,
    },
    Clear,
    State,
    Health,
    Frame {
        #[arg(long)]
        out: PathBuf,
    },
    Schema,
}

fn main() -> Result<()> {
    let cli = Cli::parse();
    let printed = match cli.action {
        Action::Schema => serde_json::to_string_pretty(&livepresenter_api::schema_document())?,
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
        Action::Show { text } => {
            let text = SlideText::try_from(text)?;
            serde_json::to_string(&client.send(&Command::ShowText { text })?)?
        }
        Action::Clear => serde_json::to_string(&client.send(&Command::Clear {})?)?,
        Action::State => serde_json::to_string(&client.state()?)?,
        Action::Health => serde_json::to_string(&client.health()?)?,
        Action::Frame { out } => {
            let png = client.audience_frame()?;
            std::fs::write(&out, &png).with_context(|| format!("writing {}", out.display()))?;
            serde_json::to_string(&serde_json::json!({ "path": out, "bytes": png.len() }))?
        }
        Action::Schema => serde_json::to_string_pretty(&livepresenter_api::schema_document())?,
    })
}
