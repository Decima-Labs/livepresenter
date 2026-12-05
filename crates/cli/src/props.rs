use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::library::MediaId;
use livepresenter_api::props::{ClearProp, Corner, PropPlace, PropWidth, ShowProp};
use livepresenter_api::screens::{Transition, TransitionKind, TransitionMs};
use livepresenter_api::{Command, LiveCmd};

#[derive(Debug, Subcommand)]
pub enum PropAction {
    /// Put a picture from Media, such as a logo, above the slides and any props up, such as
    /// `prop show church-logo`, or `prop show church-logo --corner top-right` for a logo bug
    Show {
        media: String,
        /// Set the picture in this corner rather than filling the screen with it
        #[arg(long, value_enum)]
        corner: Option<CornerArg>,
        /// How wide the corner picture is, as a percentage of the screen's width, 5 to 50; 12 when left out
        #[arg(long, requires = "corner")]
        width: Option<u8>,
        /// How this prop comes up and goes down; each screen's own transition when left out
        #[arg(long, value_enum)]
        transition: Option<PropKind>,
        /// How long the prop's transition takes, in milliseconds
        #[arg(long, requires = "transition")]
        ms: Option<u16>,
    },
    /// Take one prop down, such as `prop clear church-logo`, or every prop when none is named
    Clear { media: Option<String> },
}

#[derive(Debug, Clone, Copy, clap::ValueEnum)]
pub enum PropKind {
    Cut,
    Dissolve,
    Wipe,
}

#[derive(Debug, Clone, Copy, clap::ValueEnum)]
pub enum CornerArg {
    TopLeft,
    TopRight,
    BottomLeft,
    BottomRight,
}

impl From<CornerArg> for Corner {
    fn from(corner: CornerArg) -> Self {
        match corner {
            CornerArg::TopLeft => Self::TopLeft,
            CornerArg::TopRight => Self::TopRight,
            CornerArg::BottomLeft => Self::BottomLeft,
            CornerArg::BottomRight => Self::BottomRight,
        }
    }
}

pub fn run(action: PropAction, client: &Client) -> Result<String> {
    let command = match action {
        PropAction::Show {
            media,
            corner,
            width,
            transition,
            ms,
        } => LiveCmd::ShowProp(ShowProp {
            media: MediaId::try_from(media)?,
            place: corner
                .map(|corner| -> Result<PropPlace> {
                    Ok(PropPlace {
                        corner: corner.into(),
                        width: width
                            .map(PropWidth::try_from)
                            .transpose()?
                            .unwrap_or_default(),
                    })
                })
                .transpose()?,
            transition: transition
                .map(|kind| -> Result<Transition> {
                    Ok(Transition {
                        kind: match kind {
                            PropKind::Cut => TransitionKind::Cut,
                            PropKind::Dissolve => TransitionKind::Dissolve,
                            PropKind::Wipe => TransitionKind::Wipe,
                        },
                        ms: ms
                            .map(TransitionMs::try_from)
                            .transpose()?
                            .unwrap_or_default(),
                    })
                })
                .transpose()?,
        }),
        PropAction::Clear { media } => LiveCmd::ClearProp(ClearProp {
            media: media.map(MediaId::try_from).transpose()?,
        }),
    };
    Ok(serde_json::to_string(
        &client.send(&Command::Live(command))?,
    )?)
}
