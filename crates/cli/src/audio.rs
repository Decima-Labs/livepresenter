use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::audio::{
    AudioOutputChoice, AudioPause, AudioPlay, AudioStop, CROSSFADE_DEFAULT_MS, FADE_DEFAULT_MS,
    FADE_MAX_MS, FadeMs,
};
use livepresenter_api::client::Client;
use livepresenter_api::library::MediaId;

#[derive(Debug, Subcommand)]
pub enum AudioAction {
    /// Print what the walk-in music is playing as JSON
    Status,
    /// Play sound items in turn, each dissolving into the next, in place of any playing
    Play {
        /// The sound items' ids, in the order they play
        #[arg(required = true, num_args = 1..)]
        media: Vec<String>,
        /// How long each track dissolves into the next, in milliseconds, up to 10000
        #[arg(long, default_value_t = CROSSFADE_DEFAULT_MS, value_parser = clap::value_parser!(u32).range(..=i64::from(FADE_MAX_MS)))]
        crossfade_ms: u32,
        /// Stop after the last track rather than starting the list again
        #[arg(long)]
        once: bool,
        /// Play the list in a new order each time through
        #[arg(long)]
        shuffle: bool,
    },
    /// Fade the walk-in music out and stop it
    Stop {
        /// How long the fade takes, in milliseconds, up to 10000; 0 stops at once
        #[arg(long, default_value_t = FADE_DEFAULT_MS, value_parser = clap::value_parser!(u32).range(..=i64::from(FADE_MAX_MS)))]
        fade_ms: u32,
    },
    /// Hold the walk-in music where it is
    Pause,
    /// Play the walk-in music on from where it was held
    Resume,
    /// List the Mac's sound outputs and the one walk-in music and video sound play through, as JSON
    Outputs,
    /// Choose the sound output walk-in music, and video sound until it has its own, play
    /// through, moving what is playing
    Output {
        /// A `device` from `livepresenter audio outputs`
        #[arg(required_unless_present = "default", conflicts_with = "default")]
        device: Option<String>,
        /// Play through the Mac's default sound output
        #[arg(long)]
        default: bool,
        /// The first of the pair of channels to play on, such as 3 for channels 3 and 4
        #[arg(long, requires = "device")]
        pair: Option<u16>,
    },
    /// Choose a sound output for video sound apart from walk-in music, such as the stream's desk,
    /// moving a video that is playing
    VideoOutput {
        /// A `device` from `livepresenter audio outputs`
        #[arg(
            required_unless_present = "same_as_music",
            conflicts_with = "same_as_music"
        )]
        device: Option<String>,
        /// Play video sound through walk-in music's output again
        #[arg(long)]
        same_as_music: bool,
        /// The first of the pair of channels to play on, such as 3 for channels 3 and 4
        #[arg(long, requires = "device")]
        pair: Option<u16>,
    },
}

pub fn run(action: AudioAction, client: &Client) -> Result<String> {
    Ok(match action {
        AudioAction::Status => serde_json::to_string(&client.audio_status()?)?,
        AudioAction::Play {
            media,
            crossfade_ms,
            once,
            shuffle,
        } => {
            let play = AudioPlay {
                media: media
                    .into_iter()
                    .map(MediaId::try_from)
                    .collect::<Result<_, _>>()?,
                crossfade_ms: FadeMs::try_from(crossfade_ms)?,
                repeat: !once,
                shuffle,
            };
            serde_json::to_string(&client.audio_play(&play)?)?
        }
        AudioAction::Stop { fade_ms } => {
            let stop = AudioStop {
                fade_ms: FadeMs::try_from(fade_ms)?,
            };
            serde_json::to_string(&client.audio_stop(&stop)?)?
        }
        AudioAction::Pause => {
            serde_json::to_string(&client.audio_pause(&AudioPause { paused: true })?)?
        }
        AudioAction::Resume => {
            serde_json::to_string(&client.audio_pause(&AudioPause { paused: false })?)?
        }
        AudioAction::Outputs => serde_json::to_string(&client.audio_outputs()?)?,
        AudioAction::Output { device, pair, .. } => {
            serde_json::to_string(&client.audio_output_choose(&AudioOutputChoice {
                device,
                video: false,
                pair,
            })?)?
        }
        AudioAction::VideoOutput { device, pair, .. } => {
            serde_json::to_string(&client.audio_output_choose(&AudioOutputChoice {
                device,
                video: true,
                pair,
            })?)?
        }
    })
}
