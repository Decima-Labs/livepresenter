use anyhow::Result;
use clap::{Subcommand, ValueEnum};
use livepresenter_api::client::Client;
use livepresenter_api::record::{RecordFeed, RecordFormat, RecordStart};

#[derive(Debug, Clone, Copy, Subcommand)]
pub enum RecordAction {
    /// Whether a recording is going on, how long and large it is, and the disk space left
    Status,
    /// Start recording a screen, with only the sound LivePresenter plays (no microphone or sound desk), to a movie file in the Movies folder
    Start {
        /// The screen to record; the audience screen if left out
        #[arg(long, value_enum)]
        feed: Option<Feed>,
        /// How the picture is encoded; H.264 if left out
        #[arg(long, value_enum)]
        format: Option<Format>,
    },
    /// Stop recording and finish the movie file
    Stop,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
pub enum Feed {
    Audience,
    Stream,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
pub enum Format {
    H264,
    Hevc,
    Prores,
}

pub fn run(action: RecordAction, client: &Client) -> Result<String> {
    Ok(match action {
        RecordAction::Status => serde_json::to_string(&client.record()?)?,
        RecordAction::Start { feed, format } => {
            serde_json::to_string(&client.record_start(&RecordStart {
                feed: feed.map(|feed| match feed {
                    Feed::Audience => RecordFeed::Audience,
                    Feed::Stream => RecordFeed::Stream,
                }),
                format: format.map(|format| match format {
                    Format::H264 => RecordFormat::H264,
                    Format::Hevc => RecordFormat::Hevc,
                    Format::Prores => RecordFormat::Prores,
                }),
            })?)?
        }
        RecordAction::Stop => serde_json::to_string(&client.record_stop()?)?,
    })
}
