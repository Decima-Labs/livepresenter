#![forbid(unsafe_code)]

mod audio;
mod bibles;
mod decklink;
mod follow;
mod inputs;
mod install;
mod layouts;
mod looks;
mod lower_thirds;
mod macros;
mod messages;
mod midi;
mod network;
mod planning_center;
mod playlists;
mod props;
mod record;
mod remote;
mod screens;
mod singer;
mod songs;
mod stage;
mod stage_layouts;
mod stream;
mod sync;
mod timers;
mod usage;

use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::ExitCode;

use anyhow::{Context, Result, bail};
use clap::{Parser, Subcommand, ValueEnum};
use livepresenter_api::client::{Client, ClientError};
use livepresenter_api::library::{Label, MediaId};
use livepresenter_api::propresenter;
use livepresenter_api::screens::{Freeze, Unfreeze};
use livepresenter_api::theme::{THEME_FILE_MAX_BYTES, file_fault};
use livepresenter_api::{
    AllLayers, Back, Clear, ClearLayer, ClearLayers, Command, Grant, LiveCmd, NewToken, Next,
    Pause, Play, ProblemCode, Seek, SetBackground, SetLoop, ShowCue, ShowText, SlideText, Stop,
    ThemeFile, ThemeFileFormat, ThemeId, TokenKind, TokenName,
};
use serde_json::{Map, Value, json};

#[derive(Debug, Parser)]
#[command(
    name = "livepresenter",
    version,
    about = "Drive a running engine from the command line",
    after_help = "Exit codes: 0 done; 1 refused or failed; 2 wrong arguments; 3 no such item; 4 it clashes with what is there; 5 the token may not do it; 6 no engine answered, or not in time, so read the live status before trying again; 7 the engine did it, but its answer is from another version"
)]
struct Cli {
    #[arg(long, global = true, env = "LIVEPRESENTER_HOME")]
    home: Option<PathBuf>,
    /// Use this token instead of the engine's local one
    #[arg(
        long,
        global = true,
        env = "LIVEPRESENTER_TOKEN",
        hide_env_values = true
    )]
    token: Option<String>,
    /// Delete a stored item even while something, such as a playlist, uses it, or put back a song that
    /// holds a video in a small slide box
    #[arg(long, global = true)]
    anyway: bool,
    #[command(subcommand)]
    action: Action,
}

#[derive(Debug, Subcommand)]
enum Action {
    /// What is on the audience screens
    #[command(subcommand)]
    Live(LiveAction),
    /// Whether AI assistants may run the screens
    #[command(subcommand)]
    Mcp(McpAction),
    /// The tokens this engine accepts
    #[command(subcommand)]
    Tokens(TokensAction),
    /// The outputs the engine can drive
    #[command(subcommand)]
    Output(decklink::OutputAction),
    /// Walk-in music from the media library's sound items
    #[command(subcommand)]
    Audio(audio::AudioAction),
    /// Cameras and capture cards to show live
    #[command(subcommand)]
    Input(inputs::InputAction),
    /// The screens and every output, together
    #[command(subcommand)]
    Screens(screens::ScreensAction),
    /// How words look on the screens
    #[command(subcommand)]
    Theme(ThemeAction),
    /// The songs in the library
    #[command(subcommand)]
    Song(songs::SongAction),
    /// List what uses a stored item, such as `uses songs amazing-grace`
    Uses { shelf: String, id: String },
    /// Services' running orders
    #[command(subcommand)]
    Playlist(playlists::PlaylistAction),
    /// Messages shown over the audience screens, such as a page for a child's parent
    #[command(subcommand)]
    Message(messages::MessageAction),
    /// Props: a picture, such as the church's logo, shown above the slides until taken down
    #[command(subcommand)]
    Prop(props::PropAction),
    /// Lower thirds: a name over a second line low on the stream, and a quick list of people
    #[command(subcommand)]
    LowerThird(lower_thirds::LowerThirdAction),
    /// Timers for the stage: countdowns, count-ups and countdowns to a time of day
    #[command(subcommand)]
    Timer(timers::TimerAction),
    /// The stage screen: the live words, the next slide's, a timer and the clock
    #[command(subcommand)]
    Stage(stage::StageAction),
    /// Stage layouts: where the slides, clock, timer, notes and message sit on the stage screen
    #[command(subcommand)]
    StageLayout(stage_layouts::StageLayoutAction),
    /// Looks: what the audience, stream and stage screens each show, switched with one command
    #[command(subcommand)]
    Look(looks::LookAction),
    /// Macros: one command that runs a stored list of commands in order
    #[command(subcommand)]
    Macro(macros::MacroAction),
    /// Layouts: where a slide's words, fixed text, shapes and pictures sit
    #[command(subcommand)]
    Layout(layouts::LayoutAction),
    /// The CCLI usage log: each song shown live, once for each day it was shown
    #[command(subcommand)]
    Usage(usage::UsageAction),
    /// The Bible translations
    #[command(subcommand)]
    Bible(bibles::BibleAction),
    /// Videos, images and presentations
    #[command(subcommand)]
    Media(MediaAction),
    /// What songs, passages and media open as
    #[command(subcommand)]
    Library(LibraryAction),
    /// Sharing the library with other engines through a folder this Mac syncs
    #[command(subcommand)]
    Sync(sync::SyncAction),
    /// Pulling service plans from Planning Center into playlists
    #[command(subcommand)]
    PlanningCenter(planning_center::PlanningCenterAction),
    /// The API on this Mac's network, for Companion or a second Mac, each with a token of its own
    #[command(subcommand)]
    Network(network::NetworkAction),
    /// MIDI in: a note or program change from a pad or keyboard on this Mac runs a stored macro
    #[command(subcommand)]
    Midi(midi::MidiAction),
    /// Following the singer: the sound input and channel the lead vocal arrives on, such as Dante
    #[command(subcommand)]
    Singer(singer::SingerAction),
    /// Recording a screen, with only the sound LivePresenter plays (no microphone or sound desk), to a movie file on this Mac
    #[command(subcommand)]
    Record(record::RecordAction),
    /// Streaming a screen, with only the sound LivePresenter plays (no microphone or sound desk), to an RTMP or RTMPS server
    #[command(subcommand)]
    Stream(stream::StreamAction),
    /// A backup Mac: follow the main Mac's live screens, and take over when it fails
    #[command(subcommand)]
    Follow(follow::FollowAction),
    /// Bringing a ProPresenter library over
    #[command(subcommand)]
    Propresenter(ProPresenterAction),
    /// The phone remote: a page phones on this network pair with to run or watch the screens
    #[command(subcommand)]
    Remote(remote::RemoteAction),
    /// The operator's settings, kept across restarts
    #[command(subcommand)]
    Settings(SettingsAction),
    /// Backups of the library and settings, without media
    #[command(subcommand)]
    Backup(BackupAction),
    /// Whether the engine is up
    Health,
    /// Run any command written as JSON, read from standard input when not given
    Run { json: Option<String> },
    /// Save the audience or stream screen as a PNG
    Frame {
        #[arg(long)]
        out: PathBuf,
        #[arg(long, value_enum, default_value_t)]
        screen: screens::Screen,
        /// Wait until the screen has finished moving to the live slide
        #[arg(long)]
        settled: bool,
    },
    /// Print the `OpenAPI` 3.1 document for the engine's API
    Openapi,
    /// Link livepresenter and lp in a folder on your PATH to this copy
    Install {
        #[arg(long, default_value = install::DEFAULT_DIR)]
        dir: PathBuf,
    },
}

#[derive(Debug, Subcommand)]
enum ProPresenterAction {
    /// Import every song and playlist in a ProPresenter library folder, skipping what is already here, and print what happened to each file and what it left out
    Bring {
        /// The library folder; Documents/ProPresenter when left out
        folder: Option<PathBuf>,
    },
}

#[derive(Debug, Subcommand)]
enum MediaAction {
    /// List them as JSON
    List,
    /// Add a video, image, sound or presentation to the library; a folder's pictures become one presentation, a page per picture in name order
    Import {
        file: PathBuf,
        /// Its id, such as welcome-loop
        #[arg(long)]
        id: String,
        /// The name the operator sees; the file's name when not given
        #[arg(long)]
        name: Option<String>,
    },
    /// Save a picture's or presentation's first page, fitted inside 640 by 360, as a PNG
    Thumbnail {
        id: String,
        #[arg(long)]
        out: PathBuf,
    },
    /// Delete an item and its files
    Delete { id: String },
    /// List the media ids that playlists, layouts and macros name but the library doesn't hold
    Missing,
    /// Point everything naming a missing media id at an item the library holds
    Relink { from: String, to: String },
    /// Set how loud a video or sound item plays, 0 to 100; anything playing it takes it at once
    Volume { id: String, volume: u8 },
    /// Give a media item a new name; its id, and every playlist that names it, stays
    Rename { id: String, name: String },
    /// Swap a media item's file with another item's of the same kind, each keeping its name and
    /// volume while a turn or flip goes with its file; the same swap again puts both back
    Swap { id: String, with: String },
    /// Change how a picture or video fills the screen (fit, fill or stretch), where a video starts
    /// and ends, in milliseconds, and whether it loops; a setting left out stays as it is. --soft
    /// dissolves across the loop point and is ignored when the video doesn't loop
    Settings {
        id: String,
        #[arg(long)]
        scaling: Option<String>,
        /// Turn it clockwise on the screens: none, right, half or left
        #[arg(long)]
        rotation: Option<String>,
        /// Mirror it left to right, before any turn; --flip=false stops
        #[arg(long, num_args = 0..=1, require_equals = true, default_missing_value = "true")]
        flip: Option<bool>,
        #[arg(long)]
        start_ms: Option<u64>,
        #[arg(long)]
        end_ms: Option<u64>,
        /// Loop it; --loops=false stops it at its end
        #[arg(long, num_args = 0..=1, require_equals = true, default_missing_value = "true")]
        loops: Option<bool>,
        /// Dissolve from the last frame into the first when the video loops; --soft=false cuts
        #[arg(long, num_args = 0..=1, require_equals = true, default_missing_value = "true")]
        soft: Option<bool>,
        /// Play it from its start, or to its end, again
        #[arg(long)]
        clear: Vec<MediaTrim>,
    },
    /// Put a media item in a folder on its shelf, or take it out of the one it's in with no folder
    Folder {
        id: String,
        #[arg(long)]
        folder: Option<String>,
    },
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum MediaTrim {
    StartMs,
    EndMs,
}

#[derive(Debug, Subcommand)]
enum BackupAction {
    /// List them as JSON, newest first
    List,
    /// Back up now, unless nothing changed since the newest backup
    Take,
    /// Put the library and settings back as a backup holds them; prints the backup that undoes it
    Restore {
        /// The backup's id, from backup list
        id: String,
    },
}

#[derive(Debug, Subcommand)]
enum SettingsAction {
    /// Print them as JSON
    Show,
    /// Change the settings given and keep the rest; --clear puts one back to its default
    Set {
        /// At most this many verses on a Bible slide; cleared, as many as fit
        #[arg(long)]
        verses_per_slide: Option<std::num::NonZeroU8>,
        /// The translation Scripture opens in, such as kjv
        #[arg(long)]
        bible: Option<String>,
        /// The church's CCLI copyright licence number, shown in a song's copyright line
        #[arg(long)]
        ccli_licence: Option<livepresenter_api::settings::LicenceNumber>,
        /// The theme the stream screen's words and the Words Overlay are drawn in, such as
        /// lower-third; cleared, the stream shows the room's words
        #[arg(long)]
        stream_theme: Option<String>,
        /// The theme every song is shown in unless it has its own, such as a church's own theme;
        /// cleared, the starter lyrics theme
        #[arg(long)]
        song_theme: Option<String>,
        /// The church's logo, a picture from Media that F12 puts on every screen
        #[arg(long)]
        logo: Option<String>,
        /// The theme lower thirds are set in; cleared, the starter lower third
        #[arg(long)]
        lower_third_theme: Option<String>,
        /// The clear groups as JSON, such as
        /// `'[{"name":"Words and props","icon":"words","layers":["slide","props"]}]'`; `[]` removes them
        #[arg(long)]
        clear_groups: Option<String>,
        /// Put this setting back to its default; repeat it for more
        #[arg(long)]
        clear: Vec<Clearable>,
    },
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum Clearable {
    VersesPerSlide,
    Bible,
    CcliLicence,
    StreamTheme,
    SongTheme,
    Logo,
    LowerThirdTheme,
    ClearGroups,
}

#[derive(Debug, Subcommand)]
enum LibraryAction {
    /// Print the slides a cue opens as, such as '{"kind":"song","song":"amazing-grace"}'
    Slides { cue: String },
}

#[derive(Debug, Subcommand)]
enum LiveAction {
    /// Put words on every audience screen
    Show {
        text: String,
        /// The theme to show them in, such as lyrics; see `livepresenter theme list`
        #[arg(long)]
        theme: Option<String>,
        /// The layout to place them in; see `livepresenter layout list`
        #[arg(long)]
        layout: Option<String>,
    },
    /// Put one slide of a song, passage or media item on every audience screen
    Cue {
        /// The cue as JSON, such as '{"kind":"song","song":"amazing-grace"}'
        cue: String,
        /// Which slide, counting from 0; see `livepresenter library slides`
        #[arg(long, default_value_t = 0)]
        slide: u32,
        /// The playlist it went up from, so Next and Back run on through that playlist, and Switch
        /// can match other items in it
        #[arg(long, requires = "at")]
        from: Option<String>,
        /// That item's place in the playlist, counting from 0; needs `--from`
        #[arg(long, requires = "from")]
        at: Option<u32>,
    },
    /// Put the live item's next slide on every audience screen
    Next,
    /// Put the live item's slide before the one showing on every audience screen
    Back,
    /// Clear the audience screens: the live slide or media, unless layers are named
    Clear {
        /// Take live words off
        #[arg(long)]
        slide: bool,
        /// Take a live picture or video off, or the one put behind live words
        #[arg(long)]
        media: bool,
        /// Take the message off
        #[arg(long)]
        message: bool,
        /// Take the prop off
        #[arg(long)]
        props: bool,
        /// Take the lower third off
        #[arg(long)]
        lower_third: bool,
        /// Fade the music out over two seconds
        #[arg(long)]
        audio: bool,
        /// Take everything off, as ProPresenter's Clear All
        #[arg(long, conflicts_with_all = ["slide", "media", "message", "props", "lower_third", "audio"])]
        all: bool,
    },
    /// Put a picture or video behind the live words, which stay up; it holds while their item's
    /// slides go by
    Background {
        /// The picture or video, from `livepresenter media list`; left out, the item's own
        /// background comes back
        media: Option<String>,
    },
    /// Play the video on the audience screens, from where it is
    Play,
    /// Pause the video on the audience screens
    Pause,
    /// Stop the video on the audience screens and show its first frame
    Stop,
    /// Hold the audience and stream screens on the frame they show; the stage keeps following
    Freeze,
    /// Let the audience and stream screens show what is live again
    Unfreeze,
    /// Choose what the audience, stream and stage screens show
    Look(screens::LookArgs),
    /// Choose how the audience or stream screen goes from one slide to the next
    Transition(screens::TransitionArgs),
    /// Move the video on the audience screens to a point in it
    Seek {
        /// How far into the video, in milliseconds
        position_ms: u64,
    },
    /// Say whether the live video starts again when it ends, rather than stopping; it keeps this
    /// for each time it goes live after
    Loop {
        #[arg(value_enum)]
        switch: Switch,
        /// Dissolve from the last frame into the first, for a video that wasn't made to loop
        #[arg(long)]
        soft: bool,
    },
    /// Print what is live
    Status,
    TimelinePlay,
    TimelinePause,
    TimelineSeek {
        position_ms: u64,
    },
    /// Say whether the live song's timeline starts again when it ends; a free-running clock loops at the last cue, an audio clock loops at the track's end, and a timecode timeline refuses looping
    TimelineLoop {
        #[arg(value_enum)]
        switch: Switch,
    },
    TimelineTimecode {
        position_ms: u64,
        #[arg(value_enum)]
        source: TimecodeArg,
    },
}

#[derive(Debug, Clone, Copy, clap::ValueEnum)]
enum TimecodeArg {
    Ltc,
    Mtc,
}

#[derive(Debug, Clone, Copy, clap::ValueEnum)]
enum Switch {
    On,
    Off,
}

#[derive(Debug, Subcommand)]
enum McpAction {
    /// Let AI run the screens for a while; a person's token only
    Arm {
        #[arg(long, default_value_t = 30)]
        minutes: u32,
        /// A window in seconds instead of minutes
        #[arg(long, conflicts_with = "minutes")]
        seconds: Option<u32>,
    },
    /// Stop AI running the screens now
    Disarm,
    /// Say whether AI may run the screens, and for how long
    ArmStatus,
    /// Serve the MCP tools on standard input and output; needs an agent token
    Serve,
    /// Mint an agent token and print the MCP client settings that use it
    Install {
        #[arg(long, default_value = "AI assistant")]
        name: String,
        /// Let the assistant run the screens, still only while a person allows it
        #[arg(long)]
        allow_live: bool,
        /// Let the assistant change DeckLink outputs and card profiles, still only while a person allows it
        #[arg(long)]
        allow_outputs: bool,
    },
}

#[derive(Debug, Subcommand)]
enum ThemeAction {
    /// List the themes
    List,
    /// List the fonts installed on the engine's computer that a theme can name
    Fonts,
    /// Print one theme as JSON
    Show { id: String },
    /// Add a theme from a file `theme export` wrote
    Import { file: PathBuf },
    /// Write one theme to a file another engine can import
    Export {
        id: String,
        /// The file to write; it mustn't exist yet
        #[arg(long)]
        out: PathBuf,
    },
    /// Replace an imported theme with the one in a file `theme export` wrote, keeping its id
    Update { file: PathBuf },
    /// Delete an imported theme
    Delete { id: String },
}

#[derive(Debug, Subcommand)]
enum TokensAction {
    /// List the tokens, without their secrets
    List,
    /// Say which token this is, its kind and its scopes
    Me,
    /// Mint a token and print its secret once
    New {
        name: String,
        #[arg(long, value_enum)]
        kind: Kind,
        /// A scope, such as live:control; repeat for more
        #[arg(long = "scope", required = true)]
        scopes: Vec<String>,
    },
    /// Revoke a token by its id
    Revoke { id: String },
}

#[derive(Debug, Clone, Copy, ValueEnum)]
enum Kind {
    Human,
    Device,
    Agent,
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let printed = match cli.action {
        Action::Openapi => serde_json::to_string_pretty(&livepresenter_api::openapi::document())
            .map(Some)
            .map_err(anyhow::Error::from),
        Action::Install { dir } => install::install(&dir).map(Some),
        Action::Mcp(McpAction::Serve) => mcp_serve(cli.home, cli.token.as_deref()).map(|()| None),
        Action::Mcp(McpAction::Install {
            name,
            allow_live,
            allow_outputs,
        }) => mcp_install(
            cli.home,
            cli.token.as_deref(),
            name,
            Allow {
                live: allow_live,
                outputs: allow_outputs,
            },
        )
        .map(|()| None),
        action => client(cli.home, cli.token.as_deref())
            .and_then(|client| run(action, &client.anyway(cli.anyway)).map(Some)),
    };
    match printed {
        Ok(None) => ExitCode::SUCCESS,
        Ok(Some(printed)) => {
            let _ = writeln!(std::io::stdout().lock(), "{printed}");
            ExitCode::SUCCESS
        }
        Err(error) => {
            let _ = writeln!(std::io::stderr().lock(), "livepresenter: {error:#}");
            ExitCode::from(exit_code(&error))
        }
    }
}

#[derive(Debug)]
struct MalformedToken;

impl std::fmt::Display for MalformedToken {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("that token holds characters a LivePresenter token never has; copy it again")
    }
}

impl std::error::Error for MalformedToken {}

#[derive(Debug)]
struct NotAnAgent;

impl std::fmt::Display for NotAnAgent {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("the MCP server runs only with an agent token, so an assistant never holds a person's powers; mint one with `livepresenter mcp install`")
    }
}

impl std::error::Error for NotAnAgent {}

/// Something this program looked for itself and didn't find, as the engine's own 404s say.
#[derive(Debug)]
struct NotFound(String);

impl std::fmt::Display for NotFound {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl std::error::Error for NotFound {}

fn mcp_serve(home: Option<PathBuf>, token: Option<&str>) -> Result<()> {
    let home = home_dir(home, token)?;
    if !token.is_some_and(|token| token.starts_with(livepresenter_api::AGENT_TOKEN)) {
        return Err(NotAnAgent.into());
    }
    // An assistant often opens before LivePresenter does and starts this only once, so an engine
    // that isn't up yet is left for each call to find.
    match Client::from_home(&home, token).and_then(|client| client.me()) {
        Ok(me) if me.grant.kind() != TokenKind::Agent => return Err(NotAnAgent.into()),
        Ok(_)
        | Err(
            ClientError::NotRunning { .. }
            | ClientError::Stale { .. }
            | ClientError::Unanswered
            | ClientError::Transport(_),
        ) => {}
        Err(failure) => return Err(failure.into()),
    }
    livepresenter_mcp::serve(
        &home,
        || Client::from_home(&home, token),
        std::io::stdin().lock(),
        std::io::stdout(),
    )
    .context("talking to the assistant")
}

#[derive(Debug, Clone, Copy)]
struct Allow {
    live: bool,
    outputs: bool,
}

fn mcp_install(
    home: Option<PathBuf>,
    token: Option<&str>,
    name: String,
    allow: Allow,
) -> Result<()> {
    let explicit_home = home.is_some();
    let home = std::path::absolute(home_dir(home, token)?)?;
    let client = Client::from_home(&home, token)?;
    let mut scopes = ["library:read", "library:write", "live:view", "live:cue"]
        .map(String::from)
        .to_vec();
    if allow.live {
        scopes.push("live:control".into());
    }
    if allow.outputs {
        scopes.push("outputs:admin".into());
    }
    stdout_open()?;
    let minted = client.mint(&NewToken {
        name: TokenName::try_from(name)?,
        grant: grant(Kind::Agent, &scopes)?,
    })?;
    let program = std::env::current_exe().context("finding this program's own path")?;
    let mut env = Map::new();
    env.insert("LIVEPRESENTER_TOKEN".into(), minted.token.into());
    if explicit_home {
        env.insert("LIVEPRESENTER_HOME".into(), serde_json::json!(home));
    }
    let settings = serde_json::to_string_pretty(&serde_json::json!({
        "mcpServers": { "livepresenter": { "command": program, "args": ["mcp", "serve"], "env": env } }
    }))?;
    let mut stdout = std::io::stdout().lock();
    if let Err(failure) = writeln!(stdout, "{settings}").and_then(|()| stdout.flush()) {
        client
            .revoke(&minted.info.id)
            .context("revoking the token whose settings couldn't be printed")?;
        return Err(failure).context("printing the settings, so the token was revoked");
    }
    let _ = writeln!(
        std::io::stderr().lock(),
        "livepresenter: minted {}; add these settings to your assistant, and revoke it any time with `livepresenter tokens revoke {}`",
        minted.info.id,
        minted.info.id
    );
    Ok(())
}

/// A token printed nowhere is minted and lost. Rust reopens a closed stdout on the null device
/// before main runs, so refuse that device too, before minting.
fn stdout_open() -> Result<()> {
    let out = rustix::fs::fstat(std::io::stdout()).context("stdout is closed")?;
    let null = rustix::fs::stat("/dev/null").context("reading /dev/null")?;
    if rustix::fs::FileType::from_raw_mode(out.st_mode) == rustix::fs::FileType::CharacterDevice
        && out.st_rdev == null.st_rdev
    {
        anyhow::bail!(
            "stdout is closed or goes to /dev/null, so a new token would be lost; no token was made"
        );
    }
    Ok(())
}

fn exit_code(error: &anyhow::Error) -> u8 {
    if error.is::<MalformedToken>() || error.is::<NotAnAgent>() {
        return 5;
    }
    if error.is::<NotFound>() {
        return 3;
    }
    match error.downcast_ref::<ClientError>() {
        Some(ClientError::Unreadable(_)) => 7,
        Some(ClientError::Refused { code, status, .. }) => match code {
            Some(
                ProblemCode::Unauthorized
                | ProblemCode::ScopeMissing
                | ProblemCode::AiNotArmed
                | ProblemCode::PeopleOnly,
            ) => 5,
            Some(code) if code.status() == 404 => 3,
            _ if *status == 409 => 4,
            _ => 1,
        },
        Some(
            ClientError::NotRunning { .. }
            | ClientError::Stale { .. }
            | ClientError::Unanswered
            | ClientError::Transport(_),
        ) => 6,
        _ => 1,
    }
}

fn read_theme_file(path: &Path) -> Result<ThemeFile> {
    // Opening a FIFO or a device would wait on its writer, so anything but a plain file is refused first.
    let kind = std::fs::metadata(path).with_context(|| format!("opening {}", path.display()))?;
    if !kind.is_file() {
        bail!(
            "{} isn't a plain file, so it can't be a theme file",
            path.display()
        );
    }
    let file = std::fs::File::open(path).with_context(|| format!("opening {}", path.display()))?;
    let mut bytes = Vec::new();
    file.take(THEME_FILE_MAX_BYTES + 1)
        .read_to_end(&mut bytes)
        .with_context(|| format!("reading {}", path.display()))?;
    if bytes.len() as u64 > THEME_FILE_MAX_BYTES {
        bail!(
            "{} is larger than a theme file can be ({THEME_FILE_MAX_BYTES} bytes)",
            path.display()
        );
    }
    serde_json::from_slice(&bytes).map_err(|error| {
        anyhow::anyhow!(
            "{} isn't a LivePresenter theme file: {}, at line {} column {}; `livepresenter theme export plain --out <file>` writes one to start from",
            path.display(),
            file_fault(&error),
            error.line(),
            error.column()
        )
    })
}

fn media_import(
    client: &Client,
    file: &Path,
    id: String,
    name: Option<String>,
) -> Result<livepresenter_api::library::MediaSummary> {
    let name = match name {
        Some(name) => name,
        None => file
            .file_stem()
            .and_then(|stem| stem.to_str())
            .map(str::to_owned)
            .context("the file's name isn't readable; pass --name")?,
    };
    let (id, name) = (MediaId::try_from(id)?, Label::try_from(name)?);
    if file.is_dir() {
        let found = livepresenter_api::picture_folder::pictures(file)?;
        let item = client.media_import_pictures(&id, &name, found.pictures)?;
        if found.left_out > 0 {
            writeln!(
                std::io::stderr().lock(),
                "{} in {}; only pictures come in",
                match found.left_out {
                    1 => "left out 1 file".to_owned(),
                    many => format!("left out {many} files"),
                },
                file.display()
            )?;
        }
        return Ok(item);
    }
    let opened =
        std::fs::File::open(file).with_context(|| format!("opening {}", file.display()))?;
    Ok(client.media_import(&id, &name, opened)?)
}

/// "Slides 2-4 and 6 lost parts…", for the slides of a .pptx deck that aren't as designed.
fn loss(slides: &[u32]) -> String {
    let runs: Vec<String> = slides
        .chunk_by(|one, next| one + 1 == *next)
        .filter_map(|run| match (run.first()?, run.last()?) {
            (first, last) if first == last => Some(first.to_string()),
            (first, last) => Some(format!("{first}-{last}")),
        })
        .collect();
    let named = match runs.split_last() {
        Some((last, rest)) if !rest.is_empty() => format!("{} and {last}", rest.join(", ")),
        _ => runs.concat(),
    };
    let (plural, whose) = if slides.len() == 1 {
        ("", "its")
    } else {
        ("s", "their")
    };
    format!(
        "Slide{plural} {named} lost parts of {whose} design, such as colors, text styles, tables or logos. For an exact copy, export a PDF from PowerPoint and import the PDF."
    )
}

fn write_new(path: &Path, bytes: &[u8]) -> Result<()> {
    let mut file = std::fs::OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .with_context(|| format!("creating {}; it mustn't exist yet", path.display()))?;
    file.write_all(bytes)
        .and_then(|()| file.sync_all())
        .with_context(|| format!("writing {}", path.display()))
}

fn client(home: Option<PathBuf>, token: Option<&str>) -> Result<Client> {
    Ok(Client::from_home(&home_dir(home, token)?, token)?)
}

fn home_dir(home: Option<PathBuf>, token: Option<&str>) -> Result<PathBuf> {
    if token.is_some_and(|token| !token.bytes().all(|b| b.is_ascii_graphic())) {
        return Err(MalformedToken.into());
    }
    match home {
        Some(home) => Ok(home),
        None => livepresenter_api::home::default_dir()
            .context("no data folder on this system; pass --home"),
    }
}

fn live(action: LiveAction, client: &Client) -> Result<String> {
    Ok(match action {
        LiveAction::Show {
            text,
            theme,
            layout,
        } => {
            let text = SlideText::try_from(text)?;
            let theme = theme.map(ThemeId::try_from).transpose()?;
            let layout = layout
                .map(livepresenter_api::library::LayoutId::try_from)
                .transpose()?;
            let command = Command::Live(LiveCmd::ShowText(ShowText {
                text,
                theme,
                layout,
            }));
            serde_json::to_string(&client.send(&command)?)?
        }
        LiveAction::Clear {
            slide,
            media,
            message,
            props,
            lower_third,
            audio,
            all,
        } => {
            let named = [
                (slide, ClearLayer::Slide),
                (media, ClearLayer::Media),
                (message, ClearLayer::Message),
                (props, ClearLayer::Props),
                (lower_third, ClearLayer::LowerThird),
                (audio, ClearLayer::Audio),
            ];
            let layers: Vec<ClearLayer> = named
                .into_iter()
                .filter(|(on, _)| *on)
                .map(|(_, layer)| layer)
                .collect();
            let layers = if all {
                Some(ClearLayers::All(AllLayers::All))
            } else {
                (!layers.is_empty()).then_some(ClearLayers::Some(layers))
            };
            serde_json::to_string(&client.send(&Command::Live(LiveCmd::Clear(Clear { layers })))?)?
        }
        action @ (LiveAction::Next
        | LiveAction::Back
        | LiveAction::Play
        | LiveAction::Pause
        | LiveAction::Stop
        | LiveAction::Seek { .. }
        | LiveAction::Loop { .. }
        | LiveAction::Freeze
        | LiveAction::Unfreeze) => transport_live(&action, client)?,
        LiveAction::Status => serde_json::to_string(&client.state()?)?,
        action @ (LiveAction::TimelinePlay
        | LiveAction::TimelinePause
        | LiveAction::TimelineSeek { .. }
        | LiveAction::TimelineLoop { .. }
        | LiveAction::TimelineTimecode { .. }) => timeline_live(&action, client)?,
        LiveAction::Background { media } => {
            let media = media.map(MediaId::try_from).transpose()?;
            let command = Command::Live(LiveCmd::SetBackground(SetBackground { media }));
            serde_json::to_string(&client.send(&command)?)?
        }
        LiveAction::Cue {
            cue,
            slide,
            from,
            at,
        } => {
            let cue =
                serde_json::from_str(&cue).context("the cue isn't one LivePresenter knows")?;
            let from = match (from, at) {
                (Some(playlist), Some(at)) => Some(livepresenter_api::library::PlaylistPlace {
                    playlist: livepresenter_api::library::PlaylistId::try_from(playlist)?,
                    at,
                }),
                _ => None,
            };
            let command = Command::Live(LiveCmd::ShowCue(ShowCue { cue, slide, from }));
            serde_json::to_string(&client.send(&command)?)?
        }
        LiveAction::Look(args) => screens::look(&args, client)?,
        LiveAction::Transition(args) => screens::transition(&args, client)?,
    })
}

fn backup(action: BackupAction, client: &Client) -> Result<String> {
    Ok(match action {
        BackupAction::List => serde_json::to_string(&client.backups()?)?,
        BackupAction::Take => serde_json::to_string(&client.backup_take()?)?,
        BackupAction::Restore { id } => serde_json::to_string(&client.backup_restore(
            &livepresenter_api::backups::BackupRestore {
                backup: livepresenter_api::library::BackupId::try_from(id)?,
            },
        )?)?,
    })
}

fn transport_live(action: &LiveAction, client: &Client) -> Result<String> {
    let command = Command::Live(match action {
        LiveAction::Next => LiveCmd::Next(Next {}),
        LiveAction::Back => LiveCmd::Back(Back {}),
        LiveAction::Play => LiveCmd::Play(Play {}),
        LiveAction::Pause => LiveCmd::Pause(Pause {}),
        LiveAction::Stop => LiveCmd::Stop(Stop {}),
        LiveAction::Seek { position_ms } => LiveCmd::Seek(Seek {
            position_ms: *position_ms,
        }),
        LiveAction::Loop { switch, soft } => LiveCmd::SetLoop(SetLoop {
            on: matches!(switch, Switch::On),
            soft: *soft,
        }),
        LiveAction::Freeze => LiveCmd::Freeze(Freeze {}),
        _ => LiveCmd::Unfreeze(Unfreeze {}),
    });
    Ok(serde_json::to_string(&client.send(&command)?)?)
}

fn timeline_live(action: &LiveAction, client: &Client) -> Result<String> {
    use livepresenter_api::timelines::{
        TimecodeSource, TimelineLoop, TimelinePause, TimelinePlay, TimelineSeek, TimelineTimecode,
    };
    let command = Command::Live(match action {
        LiveAction::TimelinePlay => LiveCmd::TimelinePlay(TimelinePlay {}),
        LiveAction::TimelinePause => LiveCmd::TimelinePause(TimelinePause {}),
        LiveAction::TimelineSeek { position_ms } => LiveCmd::TimelineSeek(TimelineSeek {
            position_ms: *position_ms,
        }),
        LiveAction::TimelineLoop { switch } => LiveCmd::TimelineLoop(TimelineLoop {
            on: matches!(switch, Switch::On),
        }),
        LiveAction::TimelineTimecode {
            position_ms,
            source,
        } => LiveCmd::TimelineTimecode(TimelineTimecode {
            position_ms: *position_ms,
            source: match source {
                TimecodeArg::Ltc => TimecodeSource::Ltc,
                TimecodeArg::Mtc => TimecodeSource::Mtc,
            },
        }),
        _ => bail!("that isn't a timeline command"),
    });
    Ok(serde_json::to_string(&client.send(&command)?)?)
}

/// What to change: the settings `given` that aren't null, and each of `clear` as null, which puts it
/// back to its default.
fn changes(given: Value, clear: &[impl ValueEnum]) -> Result<Map<String, Value>> {
    let mut change: Map<String, Value> = serde_json::from_value(given)?;
    change.retain(|_, value| !value.is_null());
    for option in clear.iter().filter_map(ValueEnum::to_possible_value) {
        let option = option.get_name();
        let cleared = change.insert(option.replace('-', "_"), Value::Null);
        if cleared.is_some_and(|value| !value.is_null()) {
            bail!("--{option} and --clear {option} can't both be given");
        }
    }
    if change.is_empty() {
        bail!("give at least one setting to change; --help lists them");
    }
    Ok(change)
}

fn settings(action: &SettingsAction, client: &Client) -> Result<String> {
    Ok(match action {
        SettingsAction::Show => serde_json::to_string(&client.settings()?)?,
        SettingsAction::Set {
            verses_per_slide,
            bible,
            ccli_licence,
            stream_theme,
            song_theme,
            logo,
            lower_third_theme,
            clear_groups,
            clear,
        } => {
            let clear_groups: Option<Vec<livepresenter_api::settings::ClearGroup>> = clear_groups
                .as_deref()
                .map(serde_json::from_str)
                .transpose()?;
            let given = json!({
                "verses_per_slide": verses_per_slide,
                "bible": bible,
                "ccli_licence": ccli_licence,
                "stream_theme": stream_theme,
                "song_theme": song_theme,
                "logo": logo,
                "lower_third_theme": lower_third_theme,
                "clear_groups": clear_groups,
            });
            serde_json::to_string(&client.settings_change(&changes(given, clear)?)?)?
        }
    })
}

fn media_volume(id: String, volume: u8, client: &Client) -> Result<String> {
    let volume = livepresenter_api::library::MediaVolume {
        volume: livepresenter_api::library::Volume::try_from(volume)?,
    };
    Ok(serde_json::to_string(
        &client.media_volume(&MediaId::try_from(id)?, &volume)?,
    )?)
}

fn media_folder(id: String, folder: Option<String>, client: &Client) -> Result<String> {
    let folder = livepresenter_api::library::MediaFolder {
        folder: folder.map(Label::try_from).transpose()?,
    };
    Ok(serde_json::to_string(
        &client.media_folder(&MediaId::try_from(id)?, &folder)?,
    )?)
}

fn bring(client: &Client, folder: Option<PathBuf>) -> Result<String> {
    let folder = match folder {
        Some(folder) => folder,
        None => propresenter::bring::default_folder().ok_or_else(|| {
            anyhow::anyhow!("this Mac has no Documents folder; name the ProPresenter folder")
        })?,
    };
    Ok(serde_json::to_string(&propresenter::bring::bring(
        client,
        &folder,
        &propresenter::bring::Progress::default(),
    )?)?)
}

fn media(action: MediaAction, client: &Client) -> Result<String> {
    Ok(match action {
        MediaAction::List => serde_json::to_string(&client.media()?)?,
        MediaAction::Import { file, id, name } => {
            let item = media_import(client, &file, id, name)?;
            if !item.lossy_slides.is_empty() {
                let _ = writeln!(std::io::stderr().lock(), "{}", loss(&item.lossy_slides));
            }
            serde_json::to_string(&item)?
        }
        MediaAction::Thumbnail { id, out } => {
            saved(&out, &client.media_thumbnail(&MediaId::try_from(id)?)?)?
        }
        MediaAction::Missing => serde_json::to_string(&client.missing_media()?)?,
        MediaAction::Relink { from, to } => serde_json::to_string(&client.media_relink(
            &livepresenter_api::library::MediaRelink {
                from: MediaId::try_from(from)?,
                to: MediaId::try_from(to)?,
            },
        )?)?,
        MediaAction::Volume { id, volume } => media_volume(id, volume, client)?,
        MediaAction::Folder { id, folder } => media_folder(id, folder, client)?,
        MediaAction::Rename { id, name } => serde_json::to_string(&client.media_rename(
            &MediaId::try_from(id)?,
            &livepresenter_api::library::MediaName {
                name: Label::try_from(name)?,
            },
        )?)?,
        MediaAction::Swap { id, with } => serde_json::to_string(&client.media_swap(
            &MediaId::try_from(id)?,
            &livepresenter_api::library::MediaSwap {
                with: MediaId::try_from(with)?,
            },
        )?)?,
        MediaAction::Settings {
            id,
            scaling,
            rotation,
            flip,
            start_ms,
            end_ms,
            loops,
            soft,
            clear,
        } => {
            let given = json!({
                "scaling": scaling,
                "rotation": rotation,
                "flip": flip,
                "start_ms": start_ms,
                "end_ms": end_ms,
                "loops": loops,
                "soft": soft,
            });
            let change = changes(given, &clear)?;
            serde_json::to_string(&client.media_settings_change(&MediaId::try_from(id)?, &change)?)?
        }
        MediaAction::Delete { id } => {
            serde_json::to_string(&client.media_delete(&MediaId::try_from(id)?)?)?
        }
    })
}

fn run(action: Action, client: &Client) -> Result<String> {
    Ok(match action {
        Action::Live(action) => live(action, client)?,
        Action::Mcp(McpAction::Arm { minutes, seconds }) => {
            let seconds = seconds.unwrap_or_else(|| minutes.saturating_mul(60));
            serde_json::to_string(&client.arm(seconds)?)?
        }
        Action::Mcp(McpAction::Disarm) => serde_json::to_string(&client.disarm()?)?,
        Action::Mcp(McpAction::ArmStatus) => serde_json::to_string(&client.ai_arm()?)?,
        Action::Tokens(TokensAction::Me) => serde_json::to_string(&client.me()?)?,
        Action::Tokens(TokensAction::List) => serde_json::to_string(&client.tokens()?)?,
        Action::Tokens(TokensAction::New { name, kind, scopes }) => {
            let new = NewToken {
                name: TokenName::try_from(name)?,
                grant: grant(kind, &scopes)?,
            };
            stdout_open()?;
            serde_json::to_string(&client.mint(&new)?)?
        }
        Action::Tokens(TokensAction::Revoke { id }) => serde_json::to_string(&client.revoke(&id)?)?,
        Action::Health => serde_json::to_string(&client.health()?)?,
        Action::Backup(action) => backup(action, client)?,
        Action::Settings(action) => settings(&action, client)?,
        Action::Song(action) => songs::run(action, client)?,
        Action::Playlist(action) => playlists::run(action, client)?,
        Action::Message(action) => messages::run(action, client)?,
        Action::Prop(action) => props::run(action, client)?,
        Action::LowerThird(action) => lower_thirds::run(action, client)?,
        Action::Timer(action) => timers::run(action, client)?,
        Action::Macro(action) => macros::run(action, client)?,
        Action::Layout(action) => layouts::run(action, client)?,
        Action::Stage(action) => stage::run(action, client)?,
        Action::StageLayout(action) => stage_layouts::run(action, client)?,
        Action::Look(action) => looks::run(action, client)?,
        Action::Audio(action) => audio::run(action, client)?,
        Action::Input(action) => inputs::run(action, client)?,
        Action::Screens(action) => screens::run(action, client)?,
        Action::Usage(action) => usage::run(&action, client)?,
        Action::Bible(action) => bibles::run(action, client)?,
        Action::Sync(action) => sync::run(action, client)?,
        Action::PlanningCenter(action) => planning_center::run(action, client)?,
        Action::Propresenter(ProPresenterAction::Bring { folder }) => bring(client, folder)?,
        Action::Remote(action) => remote::run(&action, client)?,
        Action::Network(action) => network::run(&action, client)?,
        Action::Midi(action) => midi::run(&action, client)?,
        Action::Singer(action) => singer::run(action, client)?,
        Action::Record(action) => record::run(action, client)?,
        Action::Stream(action) => stream::run(action, client)?,
        Action::Follow(action) => follow::run(action, client)?,
        Action::Media(action) => media(action, client)?,
        Action::Library(LibraryAction::Slides { cue }) => slides(&cue, client)?,
        Action::Theme(ThemeAction::List) => serde_json::to_string(&client.themes()?)?,
        Action::Theme(ThemeAction::Fonts) => serde_json::to_string(&client.fonts()?)?,
        Action::Theme(ThemeAction::Show { id }) => {
            serde_json::to_string(&client.theme(&ThemeId::try_from(id)?)?)?
        }
        Action::Theme(ThemeAction::Import { file }) => {
            serde_json::to_string(&client.theme_import(&read_theme_file(&file)?.theme)?)?
        }
        Action::Theme(ThemeAction::Update { file }) => {
            serde_json::to_string(&client.theme_update(&read_theme_file(&file)?.theme)?)?
        }
        Action::Theme(ThemeAction::Export { id, out }) => {
            let file = ThemeFile {
                format: ThemeFileFormat::V1,
                theme: client.theme(&ThemeId::try_from(id)?)?,
            };
            write_new(&out, &serde_json::to_vec_pretty(&file)?)?;
            serde_json::to_string(&file.theme)?
        }
        Action::Theme(ThemeAction::Delete { id }) => {
            serde_json::to_string(&client.theme_delete(&ThemeId::try_from(id)?)?)?
        }
        Action::Uses { shelf, id } => serde_json::to_string(&client.uses(&shelf, &id)?)?,
        Action::Output(action) => decklink::run(action, client)?,
        Action::Run { json } => {
            let json = json.map_or_else(read_stdin, Ok)?;
            let command: Command = serde_json::from_str(&json).context(
                "that isn't a command; see components.schemas.Command in `livepresenter openapi`",
            )?;
            serde_json::to_string(&client.send(&command)?)?
        }
        Action::Frame {
            out,
            screen,
            settled,
        } => saved(&out, &screens::frame(screen, settled, client)?)?,
        Action::Openapi => serde_json::to_string_pretty(&livepresenter_api::openapi::document())?,
        Action::Install { dir } => install::install(&dir)?,
        Action::Mcp(McpAction::Serve | McpAction::Install { .. }) => {
            anyhow::bail!("main runs the MCP server and its install itself")
        }
    })
}

fn slides(cue: &str, client: &Client) -> Result<String> {
    let cue = serde_json::from_str(cue).context("the cue isn't one LivePresenter knows")?;
    Ok(serde_json::to_string(&client.slides(&cue)?)?)
}

const MAX_COMMAND_BYTES: u64 = 1 << 20;

/// Writes a captured frame to `out` and says where it went and how big it is.
fn saved(out: &Path, png: &[u8]) -> Result<String> {
    std::fs::write(out, png).with_context(|| format!("writing {}", out.display()))?;
    Ok(serde_json::to_string(
        &serde_json::json!({ "path": out, "bytes": png.len() }),
    )?)
}

fn read_stdin() -> Result<String> {
    let mut json = String::new();
    std::io::stdin()
        .lock()
        .take(MAX_COMMAND_BYTES + 1)
        .read_to_string(&mut json)
        .context("reading the command from standard input")?;
    anyhow::ensure!(
        json.len() as u64 <= MAX_COMMAND_BYTES,
        "a command is at most 1 MiB of JSON"
    );
    Ok(json)
}

fn grant(kind: Kind, scopes: &[String]) -> Result<Grant> {
    let kind = match kind {
        Kind::Human => "human",
        Kind::Device => "device",
        Kind::Agent => "agent",
    };
    serde_json::from_value(serde_json::json!({ "kind": kind, "scopes": scopes }))
        .with_context(|| format!("a {kind} token can't hold one of those scopes"))
}
