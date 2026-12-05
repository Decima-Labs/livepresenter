use std::path::PathBuf;

use anyhow::Result;
use clap::{Subcommand, ValueEnum};
use livepresenter_api::client::Client;
use livepresenter_api::library::TimerId;
use livepresenter_api::screens::{ClearStageNote, NoteText, StageNote};
use livepresenter_api::stage::{StagePreview, StageQuery, StageScreen};
use livepresenter_api::{Command, LiveCmd, SlideText};

#[derive(Debug, Subcommand)]
pub enum StageAction {
    /// Print what the stage screen shows as JSON: the live words, the next slide's, a timer and the clock
    Show {
        /// Show this timer rather than the first started one
        #[arg(long)]
        timer: Option<String>,
        /// The stage screen to show
        #[arg(long, value_enum, default_value_t = StageScreenArg::Stage)]
        screen: StageScreenArg,
    },
    /// Save the stage screen as a PNG
    Frame {
        #[arg(long)]
        out: PathBuf,
        /// Show this timer rather than the first started one
        #[arg(long)]
        timer: Option<String>,
        /// The stage screen to save
        #[arg(long, value_enum, default_value_t = StageScreenArg::Stage)]
        screen: StageScreenArg,
    },
    /// Save the stage screen as a PNG as it would look with these words live, without changing what is live
    Preview {
        #[arg(long)]
        out: PathBuf,
        /// The slide's words; left out, the stage shows no words
        words: Option<String>,
        /// The next slide's words
        #[arg(long)]
        next: Option<String>,
        /// The slide's words with chords in square brackets, as in `[G]Amazing [C]grace`, drawn while the stage shows chords
        #[arg(long)]
        chords: Option<String>,
        /// Show this timer rather than the first started one
        #[arg(long)]
        timer: Option<String>,
    },
    /// Put a note on the stage screen; it shows while the stage's look is notes
    Note { text: String },
    /// Take the note off the stage screen
    ClearNote,
}

pub fn run(action: StageAction, client: &Client) -> Result<String> {
    Ok(match action {
        StageAction::Show { timer, screen } => {
            serde_json::to_string(&client.stage(&asked(timer, screen)?)?)?
        }
        StageAction::Frame { out, timer, screen } => {
            crate::saved(&out, &client.stage_frame(&asked(timer, screen)?)?)?
        }
        StageAction::Preview {
            out,
            words,
            next,
            chords,
            timer,
        } => {
            let preview = StagePreview {
                current: words.map(SlideText::try_from).transpose()?,
                next: next.map(SlideText::try_from).transpose()?,
                chords: chords.map(SlideText::try_from).transpose()?,
                timer: timer_id(timer)?,
            };
            crate::saved(&out, &client.stage_preview(&preview)?)?
        }
        StageAction::Note { text } => {
            let text = NoteText::try_from(text)?;
            let command = Command::Live(LiveCmd::StageNote(StageNote { text }));
            serde_json::to_string(&client.send(&command)?)?
        }
        StageAction::ClearNote => {
            let command = Command::Live(LiveCmd::ClearStageNote(ClearStageNote {}));
            serde_json::to_string(&client.send(&command)?)?
        }
    })
}

fn timer_id(timer: Option<String>) -> Result<Option<TimerId>> {
    Ok(timer.map(TimerId::try_from).transpose()?)
}

/// One of the two stage screens.
#[derive(Debug, Clone, Copy, PartialEq, Eq, ValueEnum)]
pub enum StageScreenArg {
    /// The first stage screen
    Stage,
    /// The second stage screen, such as a confidence monitor at the back
    StageTwo,
}

impl From<StageScreenArg> for StageScreen {
    fn from(screen: StageScreenArg) -> Self {
        match screen {
            StageScreenArg::Stage => Self::Stage,
            StageScreenArg::StageTwo => Self::StageTwo,
        }
    }
}

fn asked(timer: Option<String>, screen: StageScreenArg) -> Result<StageQuery> {
    Ok(StageQuery {
        timer: timer_id(timer)?,
        screen: (screen == StageScreenArg::StageTwo).then_some(screen.into()),
    })
}
