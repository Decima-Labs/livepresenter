use std::path::PathBuf;

use anyhow::{Context, Result};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::sync::{SyncCreate, SyncJoin};

#[derive(Debug, Subcommand)]
pub enum SyncAction {
    /// Say whether this engine shares its library, and through which folder
    Status,
    /// Start a shared library in a folder this Mac syncs, such as one in iCloud Drive or Dropbox, and print the code to join it with, once
    Create {
        #[arg(long)]
        folder: PathBuf,
    },
    /// Join a shared library; the code is read from standard input, so it stays out of your shell history
    Join {
        #[arg(long)]
        folder: PathBuf,
    },
    /// Print the code to join this engine's shared library with, for whoever lost it
    Code,
    /// Stop sharing the library; this engine keeps what it has
    Leave,
    /// Sync songs, playlists and imported themes with the folder now, rather than within 30 seconds
    Now,
}

pub fn run(action: SyncAction, client: &Client) -> Result<String> {
    Ok(match action {
        SyncAction::Status => serde_json::to_string(&client.sync_status()?)?,
        SyncAction::Create { folder } => {
            serde_json::to_string(&client.sync_create(&SyncCreate {
                folder: absolute(&folder)?,
            })?)?
        }
        SyncAction::Join { folder } => {
            let code = crate::read_stdin().context("reading the code")?;
            serde_json::to_string(&client.sync_join(&SyncJoin {
                folder: absolute(&folder)?,
                code: code.trim().to_owned(),
            })?)?
        }
        SyncAction::Code => serde_json::to_string(&client.sync_code()?)?,
        SyncAction::Leave => serde_json::to_string(&client.sync_leave()?)?,
        SyncAction::Now => serde_json::to_string(&client.sync_now()?)?,
    })
}

pub(crate) fn absolute(folder: &std::path::Path) -> Result<String> {
    let folder = std::path::absolute(folder)
        .with_context(|| format!("finding where {} is", folder.display()))?;
    folder
        .into_os_string()
        .into_string()
        .map_err(|_| anyhow::anyhow!("the folder's path isn't valid UTF-8"))
}
