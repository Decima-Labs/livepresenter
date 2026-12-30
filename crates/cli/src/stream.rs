use anyhow::{Context, Result};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::record::RecordFeed;
use livepresenter_api::stream::{StreamDestination, StreamStart};

use crate::record::Feed;

#[derive(Debug, Clone, Subcommand)]
pub enum StreamAction {
    /// Where streams go, whether one is going, and its bitrate, dropped frames and reconnects
    Status,
    /// Set the server to stream to; the stream key is read from standard input and kept in the Keychain
    Set {
        /// The server's address, such as `rtmps://live.example.com/app`
        url: String,
    },
    /// Forget the server and take its stream key out of the Keychain
    Forget,
    /// Start streaming a screen, with only the sound LivePresenter plays (no microphone or sound desk), to the server set
    Start {
        /// The screen to stream; the stream screen if left out
        #[arg(long, value_enum)]
        feed: Option<Feed>,
        /// The video bitrate in kilobits a second; 6000 if left out
        #[arg(long)]
        kbps: Option<u32>,
    },
    /// Stop streaming
    Stop,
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
        StreamAction::Start { feed, kbps } => {
            serde_json::to_string(&client.stream_start(&StreamStart {
                feed: feed.map(|feed| match feed {
                    Feed::Audience => RecordFeed::Audience,
                    Feed::Stream => RecordFeed::Stream,
                }),
                kbps,
            })?)?
        }
        StreamAction::Stop => serde_json::to_string(&client.stream_stop()?)?,
    })
}
