use anyhow::{Result, bail};
use clap::{Args, Subcommand, ValueEnum};
use livepresenter_api::client::Client;
use livepresenter_api::displays::{DisplayChoice, DisplayScreen, Placement};
use livepresenter_api::screens::{
    Languages, Layers, Pattern, ScreenName, SetLook, SetTransition, StageShows, TransitionKind,
    TransitionMs, TransitionScreen,
};
use livepresenter_api::{Command, LiveCmd};

#[derive(Debug, Args)]
pub struct LookArgs {
    /// What the audience screen draws: any of slide, media, message, props and lower-third, joined by commas, or none
    #[arg(long, value_parser = layers)]
    audience: Option<Layers>,
    /// What the stream screen draws, written the same way
    #[arg(long, value_parser = layers)]
    stream: Option<Layers>,
    /// What the stage screen shows
    #[arg(long)]
    stage: Option<Stage>,
    /// Which of a song's languages the audience screen shows, and with it the stream's words
    #[arg(long)]
    audience_languages: Option<LanguagesArg>,
    /// Which of a song's languages the stage screen shows
    #[arg(long)]
    stage_languages: Option<LanguagesArg>,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum LanguagesArg {
    Both,
    First,
    Second,
}

impl From<LanguagesArg> for Languages {
    fn from(arg: LanguagesArg) -> Self {
        match arg {
            LanguagesArg::Both => Self::Both,
            LanguagesArg::First => Self::First,
            LanguagesArg::Second => Self::Second,
        }
    }
}

#[derive(Debug, Args)]
pub struct TransitionArgs {
    /// The screen whose transition changes, or clear for how Clear takes both to nothing
    #[arg(value_enum)]
    screen: TransitionFor,
    /// cut goes straight to the next slide, dissolve fades it in, push slides it in from the right,
    /// fade-through-black fades out to black and up again, wipe uncovers it from the left
    #[arg(value_enum)]
    kind: Kind,
    /// How long it takes, in milliseconds, up to 5000; 500 when left out
    #[arg(long, value_parser = clap::value_parser!(u16).range(..=5000))]
    ms: Option<u16>,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum Kind {
    Cut,
    Dissolve,
    Push,
    FadeThroughBlack,
    Wipe,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum TransitionFor {
    Audience,
    Stream,
    Clear,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum Stage {
    Slides,
    Chords,
    Notes,
    Audience,
    Blank,
}

#[derive(Debug, Clone, Copy, Default, ValueEnum)]
pub enum Screen {
    #[default]
    Audience,
    Stream,
}

#[derive(Debug, Clone, Subcommand)]
pub enum ScreensAction {
    /// List this Mac's displays and where each screen goes, as JSON
    Displays,
    /// Put a screen full screen on a display, kept across launches; or in a window, or nowhere
    Display {
        screen: DisplayScreenArg,
        /// An `id` from `livepresenter screens displays`
        #[arg(required_unless_present_any = ["window", "off"], conflicts_with_all = ["window", "off"])]
        display: Option<String>,
        /// Sit in a window on the display rather than fill it
        #[arg(long, requires = "display")]
        windowed: bool,
        /// Go in a window the operator can move, on no display in particular
        #[arg(long, conflicts_with = "off")]
        window: bool,
        /// Go to no display
        #[arg(long)]
        off: bool,
    },
    /// Put each output's name on it for 5 seconds: the screens, each DeckLink output and NDI sender
    Identify,
    /// Put a test pattern on one screen in place of what it draws, or take it off with --off
    Pattern {
        screen: PatternScreen,
        #[arg(required_unless_present = "off", conflicts_with = "off")]
        pattern: Option<PatternName>,
        /// Take the pattern off, so the screen draws what is live again
        #[arg(long)]
        off: bool,
    },
    /// Extra audience screens, each with its own layers and theme
    #[command(subcommand)]
    Audience(AudienceScreenAction),
}

#[derive(Debug, Clone, Subcommand)]
pub enum AudienceScreenAction {
    /// List the extra audience screens as JSON
    List,
    /// Add an audience screen
    Add { id: String, name: String },
    /// Take an audience screen away
    Delete { id: String },
    /// Save an extra audience screen as a PNG
    Frame { id: String },
    /// Put an extra audience screen in a window, or nowhere
    Display {
        id: String,
        #[arg(long, conflicts_with = "off")]
        window: bool,
        #[arg(long)]
        off: bool,
    },
}

#[derive(Debug, Clone, Copy, ValueEnum)]
pub enum DisplayScreenArg {
    Audience,
    Stage,
    /// The second stage screen, such as a confidence monitor at the back
    StageTwo,
    /// The stream screen, for a lobby or back-wall display
    Stream,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
pub enum PatternScreen {
    Audience,
    Stream,
    Stage,
}

#[derive(Debug, Clone, Copy, ValueEnum)]
pub enum PatternName {
    /// Lines every sixteenth of the width, a border and a circle, for focus and keystone
    Grid,
    /// Colour bars over a grey ramp, for colour and levels
    Bars,
    /// Full white, for brightness
    White,
}

pub fn run(action: ScreensAction, client: &Client) -> Result<String> {
    let (screen, pattern) = match action {
        ScreensAction::Identify => return Ok(serde_json::to_string(&client.screens_identify()?)?),
        ScreensAction::Displays => return Ok(serde_json::to_string(&client.screen_displays()?)?),
        ScreensAction::Display {
            screen,
            display,
            windowed,
            off,
            ..
        } => {
            let choice = DisplayChoice {
                screen: match screen {
                    DisplayScreenArg::Audience => DisplayScreen::Audience,
                    DisplayScreenArg::Stage => DisplayScreen::Stage,
                    DisplayScreenArg::StageTwo => DisplayScreen::StageTwo,
                    DisplayScreenArg::Stream => DisplayScreen::Stream,
                },
                placement: match display {
                    Some(display) => Placement::Display {
                        display,
                        full_screen: !windowed,
                    },
                    None if off => Placement::Off,
                    None => Placement::Window,
                },
            };
            return Ok(serde_json::to_string(
                &client.screen_display_choose(&choice)?,
            )?);
        }
        ScreensAction::Pattern {
            screen, pattern, ..
        } => (screen, pattern),
        ScreensAction::Audience(action) => return audience(action, client),
    };
    let screen = match screen {
        PatternScreen::Audience => ScreenName::Audience,
        PatternScreen::Stream => ScreenName::Stream,
        PatternScreen::Stage => ScreenName::Stage,
    };
    let pattern = pattern.map(|pattern| match pattern {
        PatternName::Grid => Pattern::Grid,
        PatternName::Bars => Pattern::Bars,
        PatternName::White => Pattern::White,
    });
    Ok(serde_json::to_string(
        &client.screen_pattern(screen, pattern)?,
    )?)
}

pub fn look(args: &LookArgs, client: &Client) -> Result<String> {
    let change = SetLook {
        audience: args.audience,
        stream: args.stream,
        stage: args.stage.map(|stage| match stage {
            Stage::Slides => StageShows::Slides,
            Stage::Chords => StageShows::Chords,
            Stage::Notes => StageShows::Notes,
            Stage::Audience => StageShows::Audience,
            Stage::Blank => StageShows::Blank,
        }),
        audience_languages: args.audience_languages.map(Languages::from),
        stage_languages: args.stage_languages.map(Languages::from),
        words_cleared: None,
        audience_screens: None,
        audience_theme: None,
        stream_theme: None,
    };
    if change == SetLook::default() {
        bail!(
            "say what changes: --audience, --stream, --stage, --audience-languages or --stage-languages"
        );
    }
    Ok(serde_json::to_string(
        &client.send(&Command::Live(LiveCmd::SetLook(change)))?,
    )?)
}

pub fn transition(args: &TransitionArgs, client: &Client) -> Result<String> {
    let change = SetTransition {
        screen: match args.screen {
            TransitionFor::Audience => TransitionScreen::Audience,
            TransitionFor::Stream => TransitionScreen::Stream,
            TransitionFor::Clear => TransitionScreen::Clear,
        },
        kind: match args.kind {
            Kind::Cut => TransitionKind::Cut,
            Kind::Dissolve => TransitionKind::Dissolve,
            Kind::Push => TransitionKind::Push,
            Kind::FadeThroughBlack => TransitionKind::FadeThroughBlack,
            Kind::Wipe => TransitionKind::Wipe,
        },
        ms: args.ms.map(TransitionMs::try_from).transpose()?,
    };
    Ok(serde_json::to_string(
        &client.send(&Command::Live(LiveCmd::SetTransition(change)))?,
    )?)
}

pub fn frame(screen: Screen, settled: bool, client: &Client) -> Result<Vec<u8>> {
    if settled {
        let (png, still) = match screen {
            Screen::Audience => client.audience_frame_settled()?,
            Screen::Stream => client.stream_frame_settled()?,
        };
        if !still {
            bail!("that screen never stopped moving from one slide to the next");
        }
        return Ok(png);
    }
    Ok(match screen {
        Screen::Audience => client.audience_frame(false, None)?,
        Screen::Stream => client.stream_frame(false, None)?,
    })
}

fn audience(action: AudienceScreenAction, client: &Client) -> Result<String> {
    Ok(match action {
        AudienceScreenAction::List => serde_json::to_string(&client.audience_screens()?)?,
        AudienceScreenAction::Add { id, name } => {
            let add = livepresenter_api::screens::AddAudienceScreen {
                id: livepresenter_api::library::ScreenId::try_from(id)?,
                name: livepresenter_api::library::Label::try_from(name)?,
            };
            serde_json::to_string(&client.audience_screen_add(&add)?)?
        }
        AudienceScreenAction::Delete { id } => serde_json::to_string(
            &client.audience_screen_delete(&livepresenter_api::library::ScreenId::try_from(id)?)?,
        )?,
        AudienceScreenAction::Frame { id } => {
            let png = client.audience_screen_frame(
                &livepresenter_api::library::ScreenId::try_from(id)?,
                false,
                None,
            )?;
            format!("{} bytes", png.len())
        }
        AudienceScreenAction::Display { id, window, off } => {
            let id = livepresenter_api::library::ScreenId::try_from(id)?;
            let choice = livepresenter_api::displays::AudienceScreenChoice {
                id: id.clone(),
                placement: if off || !window {
                    livepresenter_api::displays::Placement::Off
                } else {
                    livepresenter_api::displays::Placement::Window
                },
            };
            serde_json::to_string(&client.audience_screen_choose(&choice)?)?
        }
    })
}

fn layers(given: &str) -> Result<Layers, String> {
    let mut layers = Layers {
        slide: false,
        media: false,
        message: false,
        props: false,
        lower_third: false,
        announcements: false,
    };
    if given == "none" {
        return Ok(layers);
    }
    for part in given.split(',') {
        let on = match part.trim() {
            "slide" => &mut layers.slide,
            "media" => &mut layers.media,
            "message" => &mut layers.message,
            "props" => &mut layers.props,
            "lower-third" => &mut layers.lower_third,
            "announcements" => &mut layers.announcements,
            _ => {
                return Err(
                    "name slide, media, message, props, lower-third and announcements, joined by commas, or none"
                        .into(),
                );
            }
        };
        *on = true;
    }
    Ok(layers)
}
