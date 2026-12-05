use anyhow::{Context, Result};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::stream::StreamDestination;

#[derive(Debug, Clone, Subcommand)]
pub enum StreamAction {
    /// Where streams go and whether a stream key is kept
    Status,
    /// Set the server to stream to; the stream key is read from standard input and kept in the Keychain
    Set {
        /// The server's address, such as `rtmps://live.example.com/app`
        url: String,
    },
    /// Forget the server and take its stream key out of the Keychain
    Forget,
}

pub fn run(action: StreamAction, client: &Client) -> Result<String> {
    Ok(match action {
        StreamAction::Status => serde_json::to_string(&client.stream()?)?,
        StreamAction::Set { url } => {
            let key = crate::read_stdin().context("reading the stream key")?;
            serde_json::to_string(&client.stream_set(&StreamDestination {
                url,
                key: key.trim().to_owned(),
            })?)?
        }
        StreamAction::Forget => serde_json::to_string(&client.stream_forget()?)?,
    })
}
