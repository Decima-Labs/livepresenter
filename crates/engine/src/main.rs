#![forbid(unsafe_code)]

mod access;
mod app;
mod audio;
mod awake;
mod backups;
mod bibles;
mod bundles;
mod calendar;
mod decklink;
mod displays;
mod dmx;
mod duplicates;
mod ffmpeg;
mod follow;
mod home;
mod inputs;
mod keychain;
mod layouts;
mod leftovers;
mod macros;
mod media;
mod merge;
mod messages;
mod midi;
mod midi_out;
mod ndi;
mod openlyrics;
mod output_window;
mod pdf;
mod photo;
mod pictures;
mod places;
mod planning_center;
mod pointer;
mod pptx;
mod record;
mod remote;
mod render;
mod rtmp;
mod screen_looks;
mod server;
mod settings;
mod shelf;
mod singer;
mod songs;
mod sound_outputs;
mod speech;
mod stage_layouts;
mod stream;
mod sung;
mod sync;
mod themes;
mod timers;
mod tokens;
mod uses;
mod video;
mod words;
mod zip;

use livepresenter_api::xml;
use std::io::IsTerminal;
use std::path::PathBuf;
use std::process::ExitCode;

use anyhow::{Context, Result};
use clap::Parser;
use livepresenter_api::home::{
    DISPLAYS_FILE, PLANNING_CENTER_FILE, SETTINGS_FILE, STAGE_LAYOUTS_FILE,
};
use winit::event_loop::EventLoop;

#[derive(Debug, Parser)]
#[command(
    name = "livepresenterd",
    version,
    about = "Run the engine: render the screens and serve the API"
)]
struct Args {
    #[arg(long, env = "LIVEPRESENTER_HOME")]
    home: Option<PathBuf>,
    #[arg(long, default_value_t = 0)]
    port: u16,
    /// Show the audience screen in a window; without it the engine renders offscreen only
    #[arg(long, env = "LIVEPRESENTER_AUDIENCE_WINDOW", value_parser = clap::builder::BoolishValueParser::new())]
    audience_window: bool,
    /// Never show a window or Dock icon, whatever else asks for one, and run the speech model on the
    /// CPU, off the GPU that draws the screen; every verify loop sets it
    #[arg(long, env = livepresenter_api::HEADLESS_ENV, value_parser = clap::builder::BoolishValueParser::new())]
    headless: bool,
    /// Always cut between slides, whatever each screen's transition says; the verify loops set it
    /// so a frame read just after a change already shows it
    #[arg(long, env = "LIVEPRESENTER_CUT", value_parser = clap::builder::BoolishValueParser::new())]
    cut: bool,
}

fn main() -> Result<ExitCode> {
    if pdf::requested() {
        return Ok(pdf::serve());
    }
    if photo::requested() {
        return Ok(photo::serve());
    }
    if let Some((device, ask)) = access::requested() {
        return Ok(access::serve(device, ask));
    }
    run().map(|()| ExitCode::SUCCESS)
}

fn log_to_stderr() -> Result<()> {
    tracing_subscriber::fmt()
        .with_env_filter(log_filter()?)
        .with_writer(std::io::stderr)
        .with_ansi(std::io::stderr().is_terminal())
        .init();
    Ok(())
}

fn log_filter() -> Result<tracing_subscriber::EnvFilter> {
    let filter = tracing_subscriber::EnvFilter::try_from_default_env().unwrap_or_else(|_| {
        tracing_subscriber::EnvFilter::new("info,wgpu_core=warn,wgpu_hal=warn,naga=warn")
    });
    // ureq's trace dumps each request's bytes, the follow key's header among them.
    Ok(filter.add_directive("ureq_proto=info".parse()?))
}

/// The operator app is the one LivePresenter in the Dock and the menu bar: an engine that shows
/// screens is an accessory, whose windows show without an icon, and it leaves focus where it is.
fn event_loop(audience_window: bool) -> Result<EventLoop<app::UserEvent>> {
    let mut builder = EventLoop::<app::UserEvent>::with_user_event();
    #[cfg(target_os = "macos")]
    {
        use winit::platform::macos::{ActivationPolicy, EventLoopBuilderExtMacOS};
        builder
            .with_activation_policy(if audience_window {
                ActivationPolicy::Accessory
            } else {
                ActivationPolicy::Prohibited
            })
            .with_default_menu(false)
            .with_activate_ignoring_other_apps(false);
    }
    #[cfg(not(target_os = "macos"))]
    let _ = audience_window;
    builder.build().context("creating the window event loop")
}

fn run() -> Result<()> {
    if let Some(shim) = livepresenter_decklink_sys::requested() {
        return livepresenter_decklink_sys::serve(&shim)
            .map_err(|why| anyhow::anyhow!("{} {why}", livepresenter_decklink_sys::HOST_FLAG));
    }
    log_to_stderr()?;
    let args = Args::parse();
    leftovers::sweep(&std::env::temp_dir());
    let home_dir = match args.home {
        Some(dir) => dir,
        None => livepresenter_api::home::default_dir()
            .context("no data folder on this system; pass --home")?,
    };
    let home = home::Home::open(home_dir)?;
    tracing::info!(home = %home.dir().display(), product = livepresenter_api::PRODUCT_NAME, "engine starting");

    let audience_window = args.audience_window && !args.headless;
    let event_loop = event_loop(audience_window)?;
    let (ready_tx, ready_rx) = tokio::sync::oneshot::channel();
    let player = std::sync::Arc::new(video::Player::new(event_loop.create_proxy()));
    let (on_screen, looping) = (player.on_screen(), player.looping());
    let walls = std::sync::Arc::new(video::Walls::new(&event_loop.create_proxy()));
    let decklink = decklink::DeckLink::start(
        home.dir().join(livepresenter_api::home::DECKLINK_FILE),
        event_loop.create_proxy(),
    )?;
    let decklink_feed = decklink.feed();
    let ndi = ndi::Ndi::start(
        home.dir().join(livepresenter_api::home::NDI_FILE),
        event_loop.create_proxy(),
    )?;
    let taps = stream::Taps::open(home.dir())?;
    let media = media::Media::open(home.dir())?;
    let levels = media.levels();
    let dir = home.dir();
    let server = server::spawn(
        server::Config {
            port: args.port,
            tokens: tokens::Tokens::open(
                dir.join(livepresenter_api::home::TOKENS_FILE),
                home.token(),
            )?,
            themes: themes::Themes::open(dir.join(livepresenter_api::home::THEMES_FILE))?,
            songs: songs::Songs::open(dir)?,
            bibles: bibles::Bibles::open(&dir.join(bibles::DIR), bibles::bundled_dir().as_deref())?,
            media,
            messages: shelf::Shelf::open(dir.join(livepresenter_api::home::MESSAGES_FILE))?,
            timers: shelf::Shelf::open(dir.join(livepresenter_api::home::TIMERS_FILE))?,
            macros: shelf::Shelf::open(dir.join(livepresenter_api::home::MACROS_FILE))?,
            layouts: shelf::Shelf::open(dir.join(livepresenter_api::home::LAYOUTS_FILE))?,
            stage_layouts: shelf::Shelf::open(dir.join(STAGE_LAYOUTS_FILE))?,
            looks: shelf::Shelf::open(dir.join(livepresenter_api::home::LOOKS_FILE))?,
            sync: sync::Sharing::open(dir)?,
            backups: backups::Backups::open(dir.join(livepresenter_api::home::BACKUPS_DIR))?,
            planning_center: planning_center::PlanningCenter::open(dir.join(PLANNING_CENTER_FILE))?,
            settings: settings::Store::open(dir.join(SETTINGS_FILE))?,
            sound: settings::Store::open(dir.join(livepresenter_api::home::SOUND_FILE))?,
            remote: remote::Remote::open(dir.join(livepresenter_api::home::REMOTE_FILE))?,
            network: settings::Store::open(dir.join(livepresenter_api::home::NETWORK_FILE))?,
            engine_file: home.engine_file(),
            decklink,
            ndi: ndi.clone(),
            taps: taps.clone(),
            player,
            walls: std::sync::Arc::clone(&walls),
            speech_gpu: !args.headless,
        },
        event_loop.create_proxy(),
        ready_rx,
    )?;
    let mut app = app::App::new(
        ready_tx,
        audience_window,
        on_screen,
        decklink_feed,
        ndi.clone(),
        looping,
        args.cut,
    )
    .placing(
        settings::Store::open(home.dir().join(DISPLAYS_FILE))?,
        server.staging(),
    )
    .pressing(server.presses())
    .metering(levels)
    .walling(walls)
    .recording(taps.clone());
    let run = event_loop.run_app(&mut app);
    server.stop();
    taps.stop();
    ndi.stop();
    let ran = run.context("running the window event loop");
    home.stopped(ran.and_then(|()| app.into_result()))
}
