use std::net::{Ipv4Addr, SocketAddr};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use anyhow::{Context, Result};
use axum::Json;
use axum::Router;
use axum::body::{Body, Bytes};
use axum::extract::rejection::{
    JsonRejection, PathRejection, QueryRejection, RawPathParamsRejection,
};
use axum::extract::{DefaultBodyLimit, Extension, Path, Query, RawPathParams, Request};
use axum::http::{HeaderMap, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use axum::routing::{MethodRouter, get, post};
use http_body_util::channel::Channel;
use livepresenter_api::home::SINGER_FILE;
use livepresenter_api::inputs::InputId;
use livepresenter_api::layouts::{Content, Items, Opacity, ShapeKind};
use livepresenter_api::library::{
    Cue, MEDIA_FILE_MAX_BYTES, MacroId, MediaId, MediaImport, MediaKind, PlaylistPlace, Scaling,
    Slide, SlideList,
};
use livepresenter_api::lower_thirds::{HideAfter, ShowLowerThird};
use livepresenter_api::messages::{ClearMessage, ShowMessage, ShownMessage};
use livepresenter_api::props::{ClearProp, PROPS_MAX, ShowProp, ShownProp};
use livepresenter_api::screens::{FrameQuery, SetLook};
use livepresenter_api::sync::SyncMedia;
use livepresenter_api::{
    AiArm, ArmRequest, ArmedScope, Command, Health, Kind, Me, MintedToken, NewToken, Problem,
    ProblemCode, Scope, State, Theme, ThemeId, ThemeList, TokenKind, TokenList, routes,
};
use livepresenter_api::{
    Clear, ClearLayer, ClearLayers, Live, LiveCmd, SetLoop, ShowCue, ShowText,
};
use serde_json::{Map, Value};
use tokio::sync::mpsc::{UnboundedReceiver, UnboundedSender};
use tokio::sync::{OwnedMutexGuard, oneshot};
use winit::event_loop::EventLoopProxy;

use crate::app::{Rewind, ScreenOp, Shot, Ticket, TimerOp, UserEvent};
use crate::bibles::{Bibles, Missing};
use crate::decklink::{DeckLink, Permit, Refusal, Role, Withdrawn};
use crate::layouts::Layouts;
use crate::macros::Macros;
use crate::media::{self, Media};
use crate::messages::Messages;
use crate::ndi::Ndi;
use crate::render::{Levels, Picture, Placed, Scene, fills_canvas};
use crate::screen_looks::ScreenLooks;
use crate::songs::Songs;
use crate::sound_outputs::Outlet;
use crate::stage_layouts::StageLayouts;
use crate::sync::Sharing;
use crate::themes::{DeleteError, ImportError, Themes};
use crate::timers::Timers;
use crate::tokens::{Caller, MintError, RevokeError, Tokens};
use crate::video::{Player, Soundtrack};

mod announce;
mod at_zero;
mod audio_routes;
mod backing;
mod backup_routes;
mod bible_routes;
mod bundle_routes;
mod calendar_routes;
mod cue_macros;
mod display_routes;
mod dmx_routes;
mod follow_routes;
mod identify_routes;
mod in_use;
mod input_routes;
mod kept;
mod layout_routes;
mod look_routes;
mod macro_routes;
mod media_routes;
mod message_routes;
mod midi_routes;
mod network_routes;
mod osc;
mod pattern_routes;
mod planning_center_files;
mod planning_center_fill;
mod planning_center_live;
mod planning_center_routes;
mod planning_center_sync;
mod playlist_routes;
mod pro_midi;
mod pro_remote;
mod record_routes;
mod remote_routes;
mod run_on;
mod settings_routes;
mod singer_routes;
mod singer_switch;
mod song_routes;
mod stage_layout_routes;
mod stage_routes;
mod stream_routes;
mod sync_routes;
mod tcp_routes;
mod timer_routes;
mod touches;

use touches::{Item, Stored, Touches};

const RENDER_TIMEOUT: Duration = Duration::from_secs(5);
/// A sender that stalls is cut off, so it can't hold the import queue.
pub(super) const UPLOAD_WITHIN: Duration = Duration::from_secs(600);

/// How long a command that let its turn go may take to answer before it is taken to be waiting for
/// a camera.
const ANSWERS_WITHIN: Duration = Duration::from_millis(250);

/// The live turn, shared so a camera start can let it go once under way without ending the
/// command that holds it — a macro's steps, or a cue that fires one.
pub(super) type Turn = Arc<Mutex<Option<OwnedMutexGuard<()>>>>;

/// A turn held alone for one command.
pub(super) fn holding(turn: OwnedMutexGuard<()>) -> Turn {
    Arc::new(Mutex::new(Some(turn)))
}

/// Takes the turn again after a camera start let it go, so the next macro step still runs alone.
async fn reclaim(shared: &Shared, turn: &Turn) {
    let empty = turn
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .is_none();
    if empty {
        let guard = Arc::clone(&shared.live).lock_owned().await;
        *turn.lock().unwrap_or_else(PoisonError::into_inner) = Some(guard);
    }
}
pub(super) const UPLOADS_AT_ONCE: usize = 12;

/// How many files are read at once: half the Mac's cores, so the show it is running keeps the
/// rest, and at most as many as may arrive at once.
pub(super) fn imports_at_once() -> u32 {
    let half = std::thread::available_parallelism().map_or(1, |cores| cores.get() / 2);
    u32::try_from(half.clamp(2, UPLOADS_AT_ONCE)).unwrap_or(2)
}

#[derive(Debug)]
pub struct Config {
    pub port: u16,
    pub tokens: Tokens,
    pub themes: Themes,
    pub songs: Songs,
    pub bibles: Bibles,
    pub media: Media,
    pub messages: Messages,
    pub timers: Timers,
    pub macros: Macros,
    pub layouts: Layouts,
    pub stage_layouts: StageLayouts,
    pub looks: ScreenLooks,
    pub sync: Sharing,
    pub settings: crate::settings::Store,
    pub sound: crate::settings::Store<crate::sound_outputs::Kept>,
    pub remote: crate::remote::Remote,
    pub network: crate::settings::Store<network_routes::Kept>,
    pub backups: crate::backups::Backups,
    pub planning_center: crate::planning_center::PlanningCenter,
    pub engine_file: PathBuf,
    pub decklink: DeckLink,
    pub ndi: Ndi,
    pub taps: crate::stream::Taps,
    pub player: Arc<Player>,
    pub walls: Arc<crate::video::Walls>,
    /// Whether the speech model runs on the GPU. Off when headless, so a verify loop never puts
    /// whisper's work on the GPU that draws this Mac's screen.
    pub speech_gpu: bool,
}

#[derive(Debug)]
pub struct Server {
    shutdown: Option<oneshot::Sender<()>>,
    thread: Option<JoinHandle<()>>,
    staging: Arc<crate::app::Staging>,
    speech: Arc<crate::speech::Speech>,
    presses: UnboundedSender<LiveCmd>,
}

impl Server {
    /// Takes what a key pressed in an output's window asks for.
    pub fn presses(&self) -> UnboundedSender<LiveCmd> {
        self.presses.clone()
    }

    /// The flags the screens set while each stage screen is in a window.
    pub fn staging(&self) -> Arc<crate::app::Staging> {
        Arc::clone(&self.staging)
    }

    pub fn stop(mut self) {
        if let Some(shutdown) = self.shutdown.take() {
            let _ = shutdown.send(());
        }
        if let Some(thread) = self.thread.take()
            && thread.join().is_err()
        {
            tracing::error!("the API server thread panicked");
        }
        self.speech.stop();
    }
}

#[derive(Debug, Clone)]
struct Shared {
    proxy: EventLoopProxy<UserEvent>,
    tokens: Arc<Tokens>,
    arm: Arc<Mutex<Option<Arm>>>,
    /// The slide a clear took off, so Next with nothing live goes on from it, as in ProPresenter.
    cleared: Arc<Mutex<Option<ShowCue>>>,
    /// The playlist slide a picture, video or live input went up over, so Next goes back to it.
    set_aside: Arc<Mutex<Option<ShowCue>>>,
    allowed_hosts: Arc<[String]>,
    openapi: Arc<str>,
    decklink: Arc<DeckLink>,
    ndi: Arc<Ndi>,
    /// The sound that goes out with the picture over NDI and DeckLink, and to a recording.
    bus: Arc<crate::audio::Bus>,
    themes: Arc<Themes>,
    songs: Arc<Songs>,
    bibles: Arc<Bibles>,
    media: Arc<Media>,
    messages: Arc<Messages>,
    timers: Arc<Timers>,
    macros: Arc<Macros>,
    layouts: Arc<Layouts>,
    stage_layouts: Arc<StageLayouts>,
    looks: Arc<ScreenLooks>,
    sync: Arc<Sharing>,
    settings: Arc<crate::settings::Store>,
    sound: Arc<crate::settings::Store<crate::sound_outputs::Kept>>,
    remote: Arc<crate::remote::Remote>,
    /// The listener phones reach, while the remote is on.
    lan: Arc<tokio::sync::Mutex<Option<remote_routes::Lan>>>,
    network: Arc<crate::settings::Store<network_routes::Kept>>,
    /// The listener other computers reach the API on, while it is open to the network.
    wide: Arc<tokio::sync::Mutex<Option<network_routes::Wide>>>,
    midi: Arc<crate::settings::Store<livepresenter_api::midi::MidiTriggers>>,
    midi_seen: Arc<crate::midi::Seen>,
    dmx: Arc<crate::settings::Store<livepresenter_api::dmx::DmxSettings>>,
    dmx_out: Arc<crate::dmx::Outbox>,
    calendar: Arc<crate::settings::Store<livepresenter_api::calendar::Calendar>>,
    tcp: Arc<crate::settings::Store<tcp_routes::Kept>>,
    tcp_open: Arc<tokio::sync::Mutex<Option<tcp_routes::Open>>>,
    api_port: u16,
    /// The input and channel the lead vocal arrives on, and the ear that listens to it.
    singer: Arc<crate::settings::Store<crate::singer::Kept>>,
    ear: Arc<crate::singer::Ear>,
    /// The main Mac this one follows as its backup, if any.
    follow: Arc<crate::follow::Follow>,
    backups: Arc<crate::backups::Backups>,
    planning_center: Arc<crate::planning_center::PlanningCenter>,
    player: Arc<Player>,
    walls: Arc<crate::video::Walls>,
    audio: Arc<crate::audio::Audio>,
    backing: Arc<backing::Backing>,
    run_on: Arc<run_on::RunOn>,
    /// Held while a command changes the screens, so each sees the last one's result.
    live: Arc<tokio::sync::Mutex<()>>,
    /// A media file being read holds one of these; a bundle, which brings many, holds them all.
    importing: Arc<tokio::sync::Semaphore>,
    uploads: Arc<tokio::sync::Semaphore>,
    /// Set while each stage screen is in a window, so its view is sent to be drawn there.
    staging: Arc<crate::app::Staging>,
    /// The shown message, while it has blanks that read a timer.
    ticking: Arc<Mutex<Option<message_routes::Ticking>>>,
    /// How many times a lower third has gone up or come down.
    lower_thirds: Arc<AtomicU64>,
    /// Counts each message put up or taken down.
    message_changes: Arc<AtomicU64>,
    /// What is on the screens, kept for a crashed engine to put back.
    kept: Arc<kept::Keeper>,
}

fn assemble_shared(
    config: Config,
    proxy: &EventLoopProxy<UserEvent>,
    port: u16,
    backing: backing::Backing,
    run_on: run_on::RunOn,
) -> Result<Shared> {
    let beside = |file| config.engine_file.with_file_name(file);
    let planning_center = Arc::new(config.planning_center);
    let _ = config.songs.planning_center.set(planning_center.clone());
    Ok(Shared {
        proxy: proxy.clone(),
        tokens: Arc::new(config.tokens),
        arm: Arc::default(),
        cleared: Arc::default(),
        set_aside: Arc::default(),
        allowed_hosts: [format!("127.0.0.1:{port}"), format!("localhost:{port}")].into(),
        openapi: livepresenter_api::openapi::document().to_string().into(),
        bus: crate::audio::Bus::new(config.ndi.clone(), config.decklink.feed(), config.taps),
        decklink: Arc::new(config.decklink),
        ndi: Arc::new(config.ndi),
        themes: Arc::new(config.themes),
        songs: Arc::new(config.songs),
        bibles: Arc::new(config.bibles),
        media: Arc::new(config.media),
        messages: Arc::new(config.messages),
        timers: Arc::new(config.timers),
        macros: Arc::new(config.macros),
        layouts: Arc::new(config.layouts),
        stage_layouts: Arc::new(config.stage_layouts),
        looks: Arc::new(config.looks),
        sync: Arc::new(config.sync),
        settings: Arc::new(config.settings),
        sound: Arc::new(config.sound),
        remote: Arc::new(config.remote),
        lan: Arc::default(),
        network: Arc::new(config.network),
        wide: Arc::default(),
        midi: Arc::new(crate::settings::Store::open(beside(
            livepresenter_api::home::MIDI_FILE,
        ))?),
        midi_seen: Arc::default(),
        dmx: Arc::new(crate::settings::Store::open(beside(
            livepresenter_api::home::DMX_FILE,
        ))?),
        dmx_out: Arc::new(crate::dmx::Outbox::default()),
        calendar: Arc::new(crate::settings::Store::open(beside(
            livepresenter_api::home::CALENDAR_FILE,
        ))?),
        tcp: Arc::new(crate::settings::Store::open(beside(
            livepresenter_api::home::TCP_FILE,
        ))?),
        tcp_open: Arc::default(),
        api_port: port,
        singer: Arc::new(crate::settings::Store::open(beside(SINGER_FILE))?),
        ear: Arc::default(),
        follow: Arc::new(crate::follow::Follow::open(beside(
            livepresenter_api::home::FOLLOW_FILE,
        ))?),
        backups: Arc::new(config.backups),
        planning_center,
        player: config.player,
        walls: config.walls,
        audio: Arc::default(),
        backing: Arc::new(backing),
        run_on: Arc::new(run_on),
        live: Arc::default(),
        importing: Arc::new(tokio::sync::Semaphore::new(imports_at_once() as usize)),
        uploads: Arc::new(tokio::sync::Semaphore::new(UPLOADS_AT_ONCE)),
        staging: Arc::default(),
        ticking: Arc::default(),
        lower_thirds: Arc::default(),
        message_changes: Arc::default(),
        kept: Arc::new(kept::Keeper::new(beside(
            livepresenter_api::home::LIVE_FILE,
        ))),
    })
}

pub fn spawn(
    config: Config,
    proxy: EventLoopProxy<UserEvent>,
    ready: oneshot::Receiver<()>,
) -> Result<Server> {
    let runtime = tokio::runtime::Builder::new_multi_thread()
        .worker_threads(2)
        .enable_all()
        .build()
        .context("starting the API runtime")?;
    let (listener, port) = bind(&runtime, config.port)?;
    let (backing, follows) = backing::Backing::new();
    let (run_on, watches) = run_on::RunOn::new();
    let (presses, asked) = tokio::sync::mpsc::unbounded_channel();
    let (midi_heard, midi_messages) = tokio::sync::mpsc::unbounded_channel();
    let engine_file = config.engine_file.clone();
    let speech_gpu = config.speech_gpu;
    let shared = assemble_shared(config, &proxy, port, backing, run_on)?;
    let speech_dir = engine_file.with_file_name(livepresenter_api::home::SPEECH_DIR);
    let (speech, staging) = (Arc::clone(&shared.ear.speech), Arc::clone(&shared.staging));
    let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();
    let thread = std::thread::Builder::new()
        .name("api".into())
        .spawn(move || {
            runtime.spawn(backing::run(shared.clone(), follows));
            runtime.spawn(run_on::run(shared.clone(), watches));
            runtime.spawn(input_routes::every_loss(shared.clone()));
            crate::midi::listen(midi_heard, Arc::clone(&shared.midi_seen));
            runtime.spawn(midi_routes::run(shared.clone(), midi_messages));
            runtime.spawn(every_press(shared.clone(), asked));
            singer_routes::listen(&shared, speech_dir, speech_gpu, runtime.handle());
            runtime.spawn(singer_switch::run(shared.clone()));
            runtime.block_on(serve(
                listener,
                shared,
                engine_file,
                port,
                ready,
                shutdown_rx,
                proxy,
            ));
        })
        .context("starting the API thread")?;
    Ok(Server {
        shutdown: Some(shutdown_tx),
        thread: Some(thread),
        staging,
        speech,
        presses,
    })
}

/// Listens on loopback at `port`, or a free port when it is 0, and says which port it got.
fn bind(runtime: &tokio::runtime::Runtime, port: u16) -> Result<(tokio::net::TcpListener, u16)> {
    let listener = runtime
        .block_on(tokio::net::TcpListener::bind(SocketAddr::from((
            Ipv4Addr::LOCALHOST,
            port,
        ))))
        .with_context(|| format!("listening on 127.0.0.1:{port}"))?;
    let port = listener
        .local_addr()
        .context("reading the API port")?
        .port();
    Ok((listener, port))
}

async fn serve(
    listener: tokio::net::TcpListener,
    shared: Shared,
    engine_file: PathBuf,
    port: u16,
    ready: oneshot::Receiver<()>,
    mut shutdown: oneshot::Receiver<()>,
    proxy: EventLoopProxy<UserEvent>,
) {
    tokio::select! {
        became_ready = ready => if became_ready.is_err() {
            tracing::error!("the renderer never became ready; the API stays closed");
            return;
        },
        _ = &mut shutdown => return,
    }
    let stop = stop_signal();
    let signal_proxy = proxy.clone();
    let player = Arc::clone(&shared.player);
    tokio::spawn(async move {
        stop.await;
        tracing::info!("stop signal received; shutting down");
        player.stop();
        let _ = signal_proxy.send_event(UserEvent::Shutdown);
    });
    let engine = livepresenter_api::EngineFile {
        port,
        pid: std::process::id(),
    };
    let written = serde_json::to_vec(&engine)
        .map_err(anyhow::Error::from)
        .and_then(|bytes| crate::home::write_private(&engine_file, &bytes));
    if let Err(error) = written {
        tracing::error!(%error, "couldn't write the engine file; the API stays closed");
        let _ = proxy.send_event(UserEvent::Fail(error.context("writing the engine file")));
        return;
    }
    tracing::info!(port, "API listening on 127.0.0.1");
    // Taken before anything is served, so the first command waits for what is put back.
    let turn = Arc::clone(&shared.live).lock_owned().await;
    let keeping = tokio::spawn(kept::every_change(shared.clone(), turn));
    let resuming = tokio::spawn(record_routes::resume(shared.clone()));
    let streaming = tokio::spawn(stream_routes::resume(shared.clone()));

    media_routes::watch_use(&shared);
    let media = Arc::clone(&shared.media);
    let passes = tokio::spawn(sync_routes::every_pass(shared.clone()));
    let plans = tokio::spawn(planning_center_sync::every_check(shared.clone()));
    let services_live = tokio::spawn(planning_center_live::every_item(shared.clone()));
    let backups = tokio::spawn(backup_routes::every_day(shared.clone()));
    let calendar = tokio::spawn(calendar_routes::every_tick(shared.clone()));
    let stage = tokio::spawn(stage_routes::every_view(shared.clone()));
    let ticks = tokio::spawn(message_routes::every_tick(shared.clone()));
    let zeros = tokio::spawn(at_zero::every_tick(shared.clone()));
    let announcing = tokio::spawn(announce::every_slide(shared.clone()));
    let following = tokio::spawn(follow_routes::every_beat(shared.clone()));
    remote_routes::open_kept(&shared).await;
    network_routes::open_kept(&shared).await;
    tcp_routes::open_kept(&shared).await;
    settings_routes::send_stream_theme(&shared);
    settings_routes::send_outputs(&shared).await;
    let router = router(shared, Door::Local);
    let served = axum::serve(listener, router)
        .with_graceful_shutdown(async move {
            let _ = shutdown.await;
            media.stop_imports();
        })
        .await;
    passes.abort();
    plans.abort();
    services_live.abort();
    backups.abort();
    calendar.abort();
    stage.abort();
    ticks.abort();
    zeros.abort();
    announcing.abort();
    following.abort();
    keeping.abort();
    resuming.abort();
    streaming.abort();
    if let Err(error) = served {
        tracing::error!(%error, "the API server stopped");
    }
}

/// DeckLink and NDI: what goes out to other video gear.
fn output_routes(router: Router<Shared>) -> Router<Shared> {
    router
        .route(
            routes::DECKLINK,
            guarded(Access::Scope(Scope::LiveView), get(decklink)),
        )
        .route(
            routes::DECKLINK_AUDIENCE,
            guarded(Access::Scope(Scope::LiveView), get(decklink_status)).merge(guarded(
                Access::Scope(Scope::OutputsAdmin),
                post(decklink_audience).delete(decklink_audience_off),
            )),
        )
        .route(
            routes::DECKLINK_OVERLAY,
            guarded(
                Access::Scope(Scope::OutputsAdmin),
                post(decklink_overlay).delete(decklink_overlay_off),
            ),
        )
        .route(
            routes::NDI,
            guarded(Access::Scope(Scope::LiveView), get(ndi)).merge(guarded(
                Access::Scope(Scope::OutputsAdmin),
                axum::routing::put(ndi_choose),
            )),
        )
        .route(
            routes::DECKLINK_PROFILE,
            guarded(Access::Scope(Scope::OutputsAdmin), post(decklink_profile)),
        )
}

/// Where a request came in: this Mac's loopback port, or the port open to the church's network.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Door {
    Local,
    /// The number of the listener it came in on; once that listener is closed, nothing more
    /// on its connections is served, even a request begun before.
    Network(u64),
}

fn router(shared: Shared, door: Door) -> Router {
    let mut router = Router::new()
        .route(routes::HEALTH, get(health))
        .route(
            routes::LIVE,
            guarded(Access::Scope(Scope::LiveView), get(state)),
        )
        .route(routes::COMMANDS, guarded(Access::AnyToken, post(command)))
        .route(
            routes::AUDIENCE_FRAME,
            guarded(Access::Scope(Scope::LiveView), get(audience_frame)),
        )
        .route(
            routes::STREAM_FRAME,
            guarded(Access::Scope(Scope::LiveView), get(stream_frame)),
        )
        .route(routes::OPENAPI, guarded(Access::AnyToken, get(openapi)))
        .route(
            routes::AI_ARM,
            guarded(Access::Scope(Scope::LiveView), get(arm_status)).merge(guarded(
                Access::Person(Scope::LiveControl),
                post(arm_open).delete(arm_close),
            )),
        )
        .route(routes::ME, guarded(Access::AnyToken, get(me)))
        .route(
            routes::FONTS,
            guarded(Access::Scope(Scope::LibraryRead), get(fonts)),
        )
        .route(
            routes::THEMES,
            guarded(Access::Scope(Scope::LibraryRead), get(themes))
                .merge(guarded(Access::Library(Touches::Body), post(theme_import))),
        )
        .route(
            routes::THEME,
            guarded(Access::Scope(Scope::LibraryRead), get(theme)).merge(guarded(
                Access::Library(Touches::Named(Stored::Theme)),
                axum::routing::delete(theme_delete).put(theme_update),
            )),
        )
        .route(
            routes::TOKENS,
            guarded(Access::Scope(Scope::Admin), get(tokens).post(token_new)),
        )
        .route(
            routes::TOKEN,
            guarded(
                Access::Scope(Scope::Admin),
                axum::routing::delete(token_revoke),
            ),
        );
    router = playlist_routes::routes(library_routes(router).merge(song_routes::routes()));
    router = router.merge(media_routes::routes());
    router = router.merge(pattern_routes::routes().merge(in_use::routes()));
    router = timer_routes::routes(message_routes::routes(bible_routes::routes(router)));
    router = macro_routes::routes(router)
        .merge(layout_routes::routes())
        .merge(stage_layout_routes::routes())
        .merge(look_routes::routes());
    router = router
        .merge(settings_routes::routes())
        .merge(remote_routes::routes())
        .merge(network_routes::routes())
        .merge(midi_routes::routes())
        .merge(dmx_routes::routes().merge(calendar_routes::routes()))
        .merge(tcp_routes::routes())
        .merge(singer_routes::routes())
        .merge(follow_routes::routes())
        .merge(backup_routes::routes())
        .merge(bundle_routes::routes())
        .merge(planning_center_routes::routes());
    router = output_routes(sync_routes::routes(stage_routes::routes(router)));
    router = router.merge(identify_routes::routes());
    router = router.merge(display_routes::routes().merge(record_routes::routes()));
    router = router.merge(stream_routes::routes().merge(audio_routes::routes()));
    router = router.merge(input_routes::routes());
    router = router.merge(pro_remote::routes());
    for kind in Kind::all() {
        router = router.route(
            kind.operation().path,
            guarded(
                Access::AnyToken,
                post(move |shared, caller, body| operation(kind, shared, caller, body)),
            ),
        );
    }
    router
        .fallback(|| async { problem(ProblemCode::NotFound, "no route has this path") })
        .method_not_allowed_fallback(|| async {
            problem(
                ProblemCode::MethodNotAllowed,
                ProblemCode::MethodNotAllowed.title(),
            )
        })
        .layer(DefaultBodyLimit::max(livepresenter_api::BODY_MAX_BYTES))
        .layer(axum::middleware::from_fn_with_state(
            (shared.clone(), door),
            guard,
        ))
        .with_state(shared)
}

fn library_routes(router: Router<Shared>) -> Router<Shared> {
    type Lib = axum::extract::State<Shared>;
    let read = |route| guarded(Access::Scope(Scope::LibraryRead), route);
    router
        .route(
            routes::SONGS,
            read(get(|s: Lib| async move { Json(s.songs.list()) })),
        )
        .route(
            routes::PLAYLISTS,
            read(get(|s: Lib| async move { Json(s.songs.playlists()) })),
        )
        .route(
            routes::BIBLES,
            read(get(|s: Lib| async move { Json(s.bibles.list()) })),
        )
        .route(
            routes::MEDIA,
            read(get(|s: Lib| async move { Json(s.media.list()) })),
        )
        .route(
            routes::MEDIA_ITEM,
            guarded(
                Access::Library(Touches::Named(Stored::Media)),
                post(media_import).delete(media_delete),
            ),
        )
        .route(routes::MEDIA_THUMBNAIL, read(get(media_thumbnail)))
        .route(routes::SLIDES, read(post(slides)))
}

fn media_id(id: Result<Path<String>, PathRejection>) -> Result<MediaId, Box<Response>> {
    let Ok(Path(id)) = id else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the media id isn't readable",
        )));
    };
    MediaId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

async fn media_import(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    query: Result<Query<MediaImport>, QueryRejection>,
    headers: HeaderMap,
    body: Body,
) -> Response {
    let id = match media_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let Ok(Query(MediaImport { name })) = query else {
        return problem(
            ProblemCode::InvalidRequest,
            "name the item with ?name=, one line of 1 to 200 characters",
        );
    };
    let declared = headers
        .get(header::CONTENT_LENGTH)
        .and_then(|length| length.to_str().ok()?.parse::<u64>().ok());
    if declared.is_some_and(|length| length > MEDIA_FILE_MAX_BYTES) {
        return too_large();
    }
    if let Err(error) = shared.media.check_new(&id) {
        return import_refused(error);
    }
    let Ok(arriving) = Arc::clone(&shared.uploads).try_acquire_owned() else {
        return problem(
            ProblemCode::MediaBusy,
            &format!("{UPLOADS_AT_ONCE} files are already arriving; try again once one finishes"),
        );
    };
    let mut staging = match shared.media.stage() {
        Ok(staging) => staging,
        Err(error) => return import_refused(error),
    };
    match tokio::time::timeout(UPLOAD_WITHIN, receive(body, &mut staging.file)).await {
        Ok(Ok(())) => {}
        Ok(Err(response)) => return *response,
        Err(_) => {
            return problem(
                ProblemCode::InvalidRequest,
                "the file didn't arrive within 10 minutes",
            );
        }
    }
    // The turn and the upload's place go into the blocking task with the import, so a caller who
    // hangs up can't free them while it still runs and start another beside it.
    let Ok(reading) = Arc::clone(&shared.importing).acquire_owned().await else {
        return problem(ProblemCode::MediaStoreFailed, "the engine is stopping");
    };
    let store = Arc::clone(&shared.media);
    let wanted = id.clone();
    let hung_up = HangUp::default();
    let abandoned = Arc::clone(&hung_up.0);
    let imported = tokio::task::spawn_blocking(move || {
        let _held = (reading, arriving);
        store.import(&staging, &wanted, name, &abandoned)
    });
    match imported.await {
        Ok(Ok(item)) => {
            tracing::info!(by = caller.id, media = %id, kind = ?item.kind, "imported media");
            Json(item).into_response()
        }
        Ok(Err(error)) => import_refused(error),
        Err(error) => {
            tracing::error!(%error, "a media import panicked");
            problem(ProblemCode::MediaStoreFailed, "see the engine log")
        }
    }
}

/// Set once the request it belongs to is dropped, as when its caller hangs up.
#[derive(Default)]
struct HangUp(Arc<AtomicBool>);

impl Drop for HangUp {
    fn drop(&mut self) {
        self.0.store(true, Ordering::Relaxed);
    }
}

/// Writes the body to `file`, refusing one larger than the library takes.
pub(super) async fn receive(body: Body, file: &mut std::fs::File) -> Result<(), Box<Response>> {
    use http_body_util::BodyExt as _;
    use std::io::Write as _;
    let mut body = body;
    let mut total: u64 = 0;
    while let Some(frame) = body.frame().await {
        let Ok(frame) = frame else {
            return Err(Box::new(problem(
                ProblemCode::InvalidRequest,
                "the file broke off before it all arrived",
            )));
        };
        let Ok(data) = frame.into_data() else {
            continue;
        };
        total += data.len() as u64;
        if total > MEDIA_FILE_MAX_BYTES {
            return Err(Box::new(too_large()));
        }
        if let Err(error) = file.write_all(&data) {
            tracing::error!(%error, "couldn't write an imported file");
            return Err(Box::new(problem(
                ProblemCode::MediaStoreFailed,
                "the file couldn't be written; see the engine log",
            )));
        }
    }
    if total == 0 {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "send the file as the body",
        )));
    }
    Ok(())
}

fn too_large() -> Response {
    problem(
        ProblemCode::BodyTooLarge,
        &format!("the media library takes files up to {MEDIA_FILE_MAX_BYTES} bytes"),
    )
}

pub(super) fn import_refused(error: media::ImportError) -> Response {
    match error {
        error @ media::ImportError::Exists(_) => {
            problem(ProblemCode::MediaExists, &error.to_string())
        }
        error @ media::ImportError::Full => problem(ProblemCode::MediaFull, &error.to_string()),
        media::ImportError::Unreadable(why) | media::ImportError::Unchecked(why) => {
            problem(ProblemCode::MediaUnreadable, &why)
        }
        media::ImportError::NoTools(why) => problem(ProblemCode::MediaToolsMissing, &why),
        media::ImportError::Save(error) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't save the media library"
            );
            problem(ProblemCode::MediaStoreFailed, crate::home::unsaved(&error))
        }
    }
}

async fn media_thumbnail(
    axum::extract::State(shared): axum::extract::State<Shared>,
    id: Result<Path<String>, PathRejection>,
) -> Response {
    let id = match media_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match shared.media.slides(&id) {
        None => {
            return problem(
                ProblemCode::MediaNotFound,
                &format!("{id} isn't in the media library"),
            );
        }
        Some(slides) if slides.is_empty() => {
            return problem(
                ProblemCode::MediaNotFound,
                &format!("{id} is sound, with no picture"),
            );
        }
        Some(_) => {}
    }
    let library = Arc::clone(&shared.media);
    let made = tokio::task::spawn_blocking(move || {
        let thumbnail = library.thumbnail(&id)?;
        crate::render::encode_png(&thumbnail.rgba, thumbnail.width, thumbnail.height)
    })
    .await;
    match made {
        Ok(Ok(png)) => ([(header::CONTENT_TYPE, "image/png")], png).into_response(),
        Ok(Err(error)) => {
            if let Some(media::ImportError::NoTools(why)) = error.downcast_ref() {
                return problem(ProblemCode::MediaToolsMissing, why);
            }
            tracing::warn!(error = format!("{error:#}"), "couldn't make a thumbnail");
            problem(ProblemCode::MediaUnreadable, "see the engine log")
        }
        Err(error) => {
            tracing::error!(error = %error, "making a thumbnail stopped");
            problem(ProblemCode::MediaUnreadable, "see the engine log")
        }
    }
}

async fn media_delete(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    _: in_use::Unused,
    id: Result<Path<String>, PathRejection>,
) -> Response {
    let id = match media_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match shared.media.delete(&id, media_routes::named(&shared, &id)) {
        Ok(item) => {
            tracing::info!(by = caller.id, media = %id, "deleted media");
            Json(item).into_response()
        }
        Err(error @ media::DeleteError::Unknown(_)) => {
            problem(ProblemCode::MediaNotFound, &error.to_string())
        }
        Err(media::DeleteError::Save(error)) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't save the media library"
            );
            problem(ProblemCode::MediaStoreFailed, crate::home::unsaved(&error))
        }
    }
}

#[derive(Debug)]
struct Arm {
    until: Instant,
    by: String,
}

/// How much of a body streamed in or out is held in memory at once.
const CHUNKS_AHEAD: usize = 4;

#[derive(Debug, Clone, Copy)]
enum Access {
    AnyToken,
    Scope(Scope),
    /// A write to the library, saying what it may change that is in use.
    Library(Touches),
    Person(Scope),
}

fn guarded(access: Access, route: MethodRouter<Shared>) -> MethodRouter<Shared> {
    route.route_layer(axum::middleware::from_fn(
        move |caller: Option<Extension<Caller>>,
              shared: Option<Extension<Shared>>,
              path: Result<RawPathParams, RawPathParamsRejection>,
              request: Request,
              next: Next| async move {
            let Some(Extension(caller)) = caller else {
                return problem(ProblemCode::Unauthorized, ProblemCode::Unauthorized.title());
            };
            let (scope, people_only) = match access {
                Access::AnyToken => return next.run(request).await,
                Access::Scope(scope) => (scope, false),
                Access::Library(_) => (Scope::LibraryWrite, false),
                Access::Person(scope) => (scope, true),
            };
            if people_only && caller.grant.kind() != TokenKind::Human {
                tracing::warn!(token = caller.id, "refused a token that isn't a person's");
                return problem(ProblemCode::PeopleOnly, ProblemCode::PeopleOnly.title());
            }
            if !caller.grant.allows(scope) {
                return scope_missing(&caller, scope);
            }
            if let Access::Library(Touches::Named(kind)) = access {
                let id = path.ok().and_then(|path| {
                    let (_, id) = path.iter().next()?;
                    Some(id.to_owned())
                });
                let (Some(Extension(shared)), Some(id)) = (shared, id) else {
                    return problem(ProblemCode::InvalidRequest, "the path names nothing");
                };
                let named = kind.item(id);
                if let Some(refusal) = touches::refusal(&shared, &caller, named.clone()).await {
                    return refusal;
                }
                let again = touches::refusal(&shared, &caller, named);
                return checked_again(next, request, again).await;
            }
            next.run(request).await
        },
    ))
}

/// Runs the handler, holding back the end of the body until `again` lets it go: a slow body can
/// end long after the first check, with what it changes gone live meanwhile.
async fn checked_again(
    next: Next,
    request: Request,
    again: impl Future<Output = Option<Response>>,
) -> Response {
    use http_body_util::BodyExt as _;
    let (head, mut body) = request.into_parts();
    let (mut sender, arriving) = Channel::<Bytes, axum::Error>::new(CHUNKS_AHEAD);
    let handled = next.run(Request::from_parts(head, Body::new(arriving)));
    let carried = async move {
        while let Some(frame) = body.frame().await {
            match frame {
                Ok(frame) => sender.send(frame).await.ok()?,
                Err(error) => {
                    sender.abort(error);
                    return None;
                }
            }
        }
        again.await
    };
    tokio::pin!(handled);
    tokio::select! {
        response = &mut handled => response,
        refusal = carried => match refusal {
            Some(refusal) => refusal,
            None => handled.await,
        },
    }
}

async fn fonts() -> Json<livepresenter_api::FontList> {
    static FONTS: std::sync::OnceLock<livepresenter_api::FontList> = std::sync::OnceLock::new();
    Json(
        tokio::task::spawn_blocking(|| FONTS.get_or_init(crate::render::installed_fonts).clone())
            .await
            .unwrap_or_else(|_| livepresenter_api::FontList { fonts: Vec::new() }),
    )
}

async fn themes(axum::extract::State(shared): axum::extract::State<Shared>) -> Json<ThemeList> {
    Json(shared.themes.list())
}

async fn theme_import(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    let theme: Theme = match object_body(body) {
        Ok(theme) => theme,
        Err(response) => return *response,
    };
    let used = touches::refusal(&shared, &caller, [Item::Theme(theme.id.clone())]).await;
    used.unwrap_or_else(|| theme_saved(&shared, &caller, "imported", shared.themes.import(theme)))
}

async fn theme_update(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    let Ok(Path(id)) = id else {
        return problem(ProblemCode::InvalidRequest, "the theme id isn't readable");
    };
    let id = match ThemeId::try_from(id) {
        Ok(id) => id,
        Err(error) => return problem(ProblemCode::InvalidRequest, &error.to_string()),
    };
    let theme: Theme = match object_body(body) {
        Ok(theme) => theme,
        Err(response) => return *response,
    };
    if theme.id != id {
        return problem(
            ProblemCode::InvalidRequest,
            "the id in the body must be the one in the path",
        );
    }
    theme_saved(&shared, &caller, "updated", shared.themes.update(theme))
}

/// Draws the stream with its theme as it is now kept, when that is the one just changed and the
/// caller may change what is live.
fn restyle_stream(shared: &Shared, caller: &Caller, theme: &ThemeId) {
    if shared.settings.get().stream_theme.as_ref() == Some(theme)
        && trusted(shared, caller, ArmedScope::LiveControl)
    {
        settings_routes::send_stream_theme(shared);
    }
}

fn theme_saved(
    shared: &Shared,
    caller: &Caller,
    what: &str,
    outcome: Result<Theme, ImportError>,
) -> Response {
    match outcome {
        Ok(theme) => {
            tracing::info!(by = caller.id, theme = theme.id.as_str(), "{what} a theme");
            restyle_stream(shared, caller, &theme.id);
            Json(theme).into_response()
        }
        Err(error @ ImportError::Unknown(_)) => {
            problem(ProblemCode::ThemeNotFound, &error.to_string())
        }
        Err(error @ ImportError::Starter(_)) => {
            problem(ProblemCode::ThemeReadOnly, &error.to_string())
        }
        Err(error @ (ImportError::Exists(_) | ImportError::StarterName(_))) => {
            problem(ProblemCode::ThemeExists, &error.to_string())
        }
        Err(error @ ImportError::Full) => problem(ProblemCode::LibraryFull, &error.to_string()),
        Err(ImportError::Save(error)) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't save the themes file"
            );
            problem(ProblemCode::ThemeStoreFailed, crate::home::unsaved(&error))
        }
    }
}

async fn theme_delete(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    _: in_use::Unused,
    id: Result<Path<String>, PathRejection>,
) -> Response {
    let Ok(Path(id)) = id else {
        return problem(ProblemCode::InvalidRequest, "the theme id isn't readable");
    };
    let id = match ThemeId::try_from(id) {
        Ok(id) => id,
        Err(error) => return problem(ProblemCode::InvalidRequest, &error.to_string()),
    };
    match shared.themes.delete(&id) {
        Ok(theme) => {
            tracing::info!(by = caller.id, theme = id.as_str(), "deleted a theme");
            restyle_stream(&shared, &caller, &id);
            Json(theme).into_response()
        }
        Err(error @ DeleteError::Starter(_)) => {
            problem(ProblemCode::ThemeReadOnly, &error.to_string())
        }
        Err(error @ DeleteError::Unknown(_)) => {
            problem(ProblemCode::ThemeNotFound, &error.to_string())
        }
        Err(DeleteError::Save(error)) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't save the themes file"
            );
            problem(ProblemCode::ThemeStoreFailed, crate::home::unsaved(&error))
        }
    }
}

async fn theme(
    axum::extract::State(shared): axum::extract::State<Shared>,
    id: Result<Path<String>, PathRejection>,
) -> Response {
    let Ok(Path(id)) = id else {
        return problem(ProblemCode::InvalidRequest, "the theme id isn't readable");
    };
    match ThemeId::try_from(id) {
        Ok(id) => match find_theme(&shared, &id) {
            Ok(theme) => Json(theme).into_response(),
            Err(response) => *response,
        },
        Err(error) => problem(ProblemCode::InvalidRequest, &error.to_string()),
    }
}

fn find_theme(shared: &Shared, id: &ThemeId) -> Result<Theme, Box<Response>> {
    shared.themes.find(id).ok_or_else(|| {
        Box::new(problem(
            ProblemCode::ThemeNotFound,
            &format!(
                "no theme is called {}; see livepresenter theme list",
                id.as_str()
            ),
        ))
    })
}

async fn slides(
    axum::extract::State(shared): axum::extract::State<Shared>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    let cue: Cue = match object_body(body) {
        Ok(cue) => cue,
        Err(response) => return *response,
    };
    match cue_slides(&shared, &cue) {
        Ok(slides) => Json(SlideList {
            off: switched_off(&shared, &cue),
            slides,
        })
        .into_response(),
        Err(response) => *response,
    }
}

/// The passage's theme, or the starter one when it has none or its own has been deleted.
fn bible_theme(shared: &Shared, theme: Option<&ThemeId>) -> Result<Theme, Box<Response>> {
    if let Some(theme) = theme.and_then(|theme| shared.themes.find(theme)) {
        return Ok(theme);
    }
    let starter = ThemeId::try_from(crate::bibles::THEME.to_owned())
        .map_err(|error| Box::new(problem(ProblemCode::ThemeNotFound, &error.to_string())))?;
    find_theme(shared, &starter)
}

/// A media item's slides; sound is refused, and so is a picture asked to play.
fn media_slides(
    shared: &Shared,
    media: &MediaId,
    plays: bool,
) -> Result<Vec<Slide>, Box<Response>> {
    let (code, detail) = match shared.media.slides(media) {
        Some(slides) if slides.is_empty() => (
            ProblemCode::InvalidRequest,
            format!("{media} is sound; play it with livepresenter audio play"),
        ),
        Some(slides) if plays && !matches!(slides.as_slice(), [Slide::Video { .. }]) => (
            ProblemCode::InvalidRequest,
            format!("{media} is a picture; only a video plays"),
        ),
        Some(slides) => return Ok(slides),
        None => not_held(shared, media),
    };
    Err(Box::new(problem(code, &detail)))
}

/// Why an item the library doesn't hold can't be played: it's still arriving, this Mac can't take
/// it in, or it never came.
fn not_held(shared: &Shared, media: &MediaId) -> (ProblemCode, String) {
    match shared.sync.arriving(&media.to_string()) {
        Some(SyncMedia {
            id,
            name,
            problem: Some(why),
            ..
        }) => (
            ProblemCode::MediaNotFound,
            format!(
                "{} is in the shared library but not on this Mac: {why}",
                name.unwrap_or(id)
            ),
        ),
        Some(arriving) => (
            ProblemCode::MediaArriving,
            format!(
                "{} is still arriving from the shared library, {}% here; it goes live once it has all arrived",
                arriving.name.unwrap_or(arriving.id),
                arriving
                    .bytes
                    .filter(|bytes| *bytes > 0)
                    .map_or(0, |bytes| arriving.have.saturating_mul(100) / bytes)
            ),
        ),
        None => (
            ProblemCode::MediaNotFound,
            format!("nothing in the media library is called {media}; see livepresenter media list"),
        ),
    }
}

fn header_detail(title: &livepresenter_api::library::Label) -> String {
    format!(
        "{} is a header; it divides the playlist and has no slides to show",
        title.as_str()
    )
}

/// Refuses a cue given outside a playlist whose own theme is gone or whose track can't lead it. A
/// playlist's item goes up without either, so a volunteer always gets its words.
fn check_named(shared: &Shared, cue: &Cue) -> Result<(), Box<Response>> {
    if let Cue::Song {
        theme: Some(theme), ..
    }
    | Cue::Scripture {
        theme: Some(theme), ..
    } = cue
    {
        find_theme(shared, theme)?;
    }
    if let Cue::Song {
        song,
        arrangement,
        track: Some(track),
        ..
    } = cue
        && shared.songs.find(song).is_some()
        && let Some((code, detail)) = backing::fault(shared, track, song, arrangement.as_ref())
    {
        return Err(Box::new(problem(code, &detail)));
    }
    Ok(())
}

/// A video filling the screen behind a slide's other boxes becomes the slide's background, since a
/// background plays and a box shows only a video's first frame.
fn play_behind(shared: &Shared, slide: &mut Slide) {
    let Slide::Text {
        background,
        items: Some(items),
        ..
    } = slide
    else {
        return;
    };
    let mut boxes = items.items().to_vec();
    let Some(first) = boxes.first_mut() else {
        return;
    };
    let (Content::Media { media, .. }, Ok(clear)) = (&first.content, Opacity::try_from(0)) else {
        return;
    };
    if !fills_canvas(first.frame) || !shared.media.is_video(media) {
        return;
    }
    let video = media.clone();
    // A slide's boxes are never none, so one that held only the video keeps a clear box.
    first.content = Content::Shape {
        shape: ShapeKind::Rectangle,
        fill: livepresenter_api::theme::Rgb([0; 3]),
        opacity: clear,
    };
    if let Ok(boxes) = Items::try_from(boxes) {
        *background = Some(video);
        *items = boxes;
    }
}

fn cue_slides(shared: &Shared, cue: &Cue) -> Result<Vec<Slide>, Box<Response>> {
    let (code, detail) = match cue {
        Cue::Song {
            song,
            theme,
            background,
            arrangement,
            ..
        } => match shared.songs.slides(
            song,
            (theme.as_ref(), background.as_ref(), arrangement.as_ref()),
            shared.settings.get().song_theme.as_ref(),
            |theme| shared.themes.find(theme),
            shared.settings.get().ccli_licence,
        ) {
            Some(mut slides) => {
                for slide in &mut slides {
                    play_behind(shared, slide);
                }
                return Ok(slides);
            }
            None => (
                ProblemCode::SongNotFound,
                format!("no song is called {song}; see livepresenter song list"),
            ),
        },
        Cue::Scripture {
            bible,
            passage,
            verses_per_slide,
            theme,
            parallel,
            background,
            ..
        } => match shared.bibles.slides(
            bible,
            passage,
            *verses_per_slide,
            &bible_theme(shared, theme.as_ref())?,
            parallel.as_ref(),
        ) {
            Ok(mut slides) => {
                for slide in &mut slides {
                    if let Slide::Text {
                        background: own, ..
                    } = slide
                    {
                        own.clone_from(background);
                    }
                }
                return Ok(slides);
            }
            Err(Missing::Bible(bible)) => (
                ProblemCode::BibleNotFound,
                format!("no translation is called {bible}; see livepresenter bible list"),
            ),
            Err(Missing::Passage(bible)) => (
                ProblemCode::PassageNotFound,
                format!("{bible} has no such passage"),
            ),
        },
        Cue::Input { input, .. } => {
            return Ok(vec![Slide::Input {
                input: input.clone(),
            }]);
        }
        Cue::Media {
            media,
            play,
            then_next,
            ..
        } => return media_slides(shared, media, *play || *then_next),
        Cue::Layout { layout, .. } => {
            return layout_routes::find(shared, layout).map(|_| {
                vec![Slide::Layout {
                    layout: layout.clone(),
                }]
            });
        }
        Cue::Timer {
            timer, background, ..
        } => match shared.timers.find(timer) {
            Some(found) => return timer_routes::slide(shared, &found, background.clone()),
            None => (
                ProblemCode::TimerNotFound,
                format!("no timer is called {timer}; see livepresenter timer list"),
            ),
        },
        Cue::Placeholder { title } => (
            ProblemCode::PlaceholderCue,
            format!(
                "{} has nothing in the library yet; add its song or slides, then bring the plan or playlist in again",
                title.as_str()
            ),
        ),
        Cue::Header { title, .. } => (ProblemCode::HeaderCue, header_detail(title)),
    };
    Err(Box::new(problem(code, &detail)))
}

async fn decklink(
    axum::extract::State(shared): axum::extract::State<Shared>,
) -> Json<livepresenter_api::DeckLinkReport> {
    Json(shared.decklink.report().await)
}

async fn ndi(
    axum::extract::State(shared): axum::extract::State<Shared>,
) -> Json<livepresenter_api::NdiStatus> {
    Json(shared.ndi.status())
}

async fn ndi_choose(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    let choice: livepresenter_api::NdiChoice = match object_body(body) {
        Ok(choice) => choice,
        Err(response) => return *response,
    };
    tracing::info!(by = caller.id, "choosing what goes out over NDI");
    match shared.ndi.choose(choice) {
        Ok((status, changed)) => {
            if changed {
                let _ = shared.proxy.send_event(UserEvent::NdiChosen);
            }
            Json(status).into_response()
        }
        Err(crate::ndi::Refusal::Choice(why)) => problem(ProblemCode::NdiChoiceRefused, why),
        Err(crate::ndi::Refusal::Unavailable(why)) => problem(ProblemCode::NdiUnavailable, &why),
        Err(crate::ndi::Refusal::Store(why)) => problem(ProblemCode::NdiStoreFailed, why),
    }
}

async fn decklink_status(axum::extract::State(shared): axum::extract::State<Shared>) -> Response {
    decklink_answer(shared.decklink.status().await)
}

async fn decklink_audience(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    let choice: livepresenter_api::DeckLinkAudienceChoice = match object_body(body) {
        Ok(choice) => choice,
        Err(response) => return *response,
    };
    tracing::info!(by = caller.id, "choosing the DeckLink audience output");
    decklink_answer(
        shared
            .decklink
            .choose(
                Role::Audience,
                Some(choice.into()),
                permit(&shared, &caller),
            )
            .await,
    )
}

async fn decklink_audience_off(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    tracing::info!(by = caller.id, "turning the DeckLink audience output off");
    decklink_answer(
        shared
            .decklink
            .choose(Role::Audience, None, permit(&shared, &caller))
            .await,
    )
}

async fn decklink_overlay(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    let choice: livepresenter_api::DeckLinkOverlayChoice = match object_body(body) {
        Ok(choice) => choice,
        Err(response) => return *response,
    };
    tracing::info!(by = caller.id, "choosing the DeckLink Words Overlay output");
    decklink_answer(
        shared
            .decklink
            .choose(Role::Overlay, Some(choice.into()), permit(&shared, &caller))
            .await,
    )
}

async fn decklink_overlay_off(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    tracing::info!(
        by = caller.id,
        "turning the DeckLink Words Overlay output off"
    );
    decklink_answer(
        shared
            .decklink
            .choose(Role::Overlay, None, permit(&shared, &caller))
            .await,
    )
}

async fn decklink_profile(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    let choice: livepresenter_api::DeckLinkProfileChoice = match object_body(body) {
        Ok(choice) => choice,
        Err(response) => return *response,
    };
    tracing::info!(by = caller.id, "changing a DeckLink card's profile");
    decklink_answer(
        shared
            .decklink
            .profile(choice, permit(&shared, &caller))
            .await,
    )
}

fn decklink_answer<T: serde::Serialize>(answer: Result<T, Refusal>) -> Response {
    match answer {
        Ok(answer) => Json(answer).into_response(),
        Err(Refusal::Choice(why)) => problem(ProblemCode::DecklinkChoiceRefused, &why),
        Err(Refusal::Failed(why)) => problem(ProblemCode::DecklinkFailed, &why),
        Err(Refusal::Store(why)) => problem(ProblemCode::DecklinkStoreFailed, &why),
        Err(Refusal::Unfinished(why)) => problem(ProblemCode::DecklinkUnfinished, &why),
        Err(Refusal::Withdrawn(why @ Withdrawn::Disarmed)) => {
            problem(ProblemCode::AiNotArmed, &why.to_string())
        }
        Err(Refusal::Withdrawn(why @ Withdrawn::Revoked)) => {
            problem(ProblemCode::Unauthorized, &why.to_string())
        }
    }
}

/// What the DeckLink worker checks again just before it makes the caller's change.
fn permit(shared: &Shared, caller: &Caller) -> Permit {
    let (shared, caller) = (shared.clone(), caller.clone());
    Permit(Box::new(move || {
        withdrawn(&shared, &caller, Scope::OutputsAdmin)
    }))
}

/// Whether the caller lost the right to `scope` while its request waited its turn.
fn withdrawn(shared: &Shared, caller: &Caller, scope: Scope) -> Result<(), Withdrawn> {
    if !shared.tokens.holds(&caller.id) {
        return Err(Withdrawn::Revoked);
    }
    if scope
        .agents_need_arm()
        .is_some_and(|scope| !trusted(shared, caller, scope))
    {
        return Err(Withdrawn::Disarmed);
    }
    Ok(())
}

fn scope_missing(caller: &Caller, scope: Scope) -> Response {
    let name = serde_json::to_value(scope)
        .ok()
        .and_then(|value| value.as_str().map(str::to_owned))
        .unwrap_or_default();
    tracing::warn!(
        token = caller.id,
        scope = name,
        "refused a token without the scope"
    );
    problem(
        ProblemCode::ScopeMissing,
        &format!("this needs the {name} scope, which the token doesn't hold"),
    )
}

async fn guard(
    axum::extract::State((shared, door)): axum::extract::State<(Shared, Door)>,
    mut request: Request,
    next: Next,
) -> Response {
    let mut wait = None;
    let headers = request.headers();
    let path = request.uri().path().to_owned();
    let peer = request
        .extensions()
        .get::<axum::extract::ConnectInfo<SocketAddr>>()
        .map(|info| info.0);
    let refused = match refusal(&shared, door, peer.map(|peer| peer.ip()), headers) {
        None => network_routes::closed(&shared, door).await,
        some => some,
    };
    if let Some((code, detail)) = refused {
        if refusal_logged() {
            tracing::warn!(
                path = shown_path(&path),
                ?door,
                ?peer,
                code = <&str>::from(code),
                "refused a request"
            );
        }
        return problem(code, detail);
    }
    // On the network every route, health too, needs a token, and never this Mac's own: it sits
    // in a file any app here can read, so it proves nothing about a computer elsewhere.
    // Companion's ProPresenter connection can't send a header, so it signs in with its first
    // message instead, under the same rules.
    if (door != Door::Local || path != routes::HEALTH) && path != pro_remote::PATH {
        let presented = headers
            .get(header::AUTHORIZATION)
            .map_or_default(axum::http::HeaderValue::as_bytes);
        let Some(caller) = shared
            .tokens
            .resolve(presented)
            .filter(|caller| door == Door::Local || caller.id != crate::tokens::LOCAL_ID)
        else {
            if refusal_logged() {
                tracing::warn!(
                    path = shown_path(&path),
                    ?door,
                    ?peer,
                    "refused a request without a valid token"
                );
            }
            return problem(ProblemCode::Unauthorized, ProblemCode::Unauthorized.title());
        };
        request.extensions_mut().insert(caller);
        let waiting = request.extensions_mut().remove::<remote_routes::Waiting>();
        if let (Some(waiting), Some(peer)) = (waiting, peer) {
            let (awaited, begun) = remote_routes::awaited(waiting, peer, request);
            (request, wait) = (awaited, Some(begun));
        }
    }
    request.extensions_mut().insert(door);
    request.extensions_mut().insert(shared);
    let response = next.run(request).await;
    drop(wait);
    response
}

/// A computer on the network with no token can send refusals as fast as it likes, so the log
/// keeps at most this many a second and the start of each path.
const REFUSALS_LOGGED_PER_SECOND: u32 = 10;
const PATH_LOGGED_CHARS: usize = 120;

fn refusal_logged() -> bool {
    static SECOND: Mutex<(u64, u32)> = Mutex::new((0, 0));
    let now = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |since| since.as_secs());
    let mut second = SECOND.lock().unwrap_or_else(PoisonError::into_inner);
    if second.0 != now {
        *second = (now, 0);
    }
    second.1 += 1;
    second.1 <= REFUSALS_LOGGED_PER_SECOND
}

fn shown_path(path: &str) -> &str {
    path.char_indices()
        .nth(PATH_LOGGED_CHARS)
        .map_or(path, |(at, _)| &path[..at])
}

fn refusal(
    shared: &Shared,
    door: Door,
    peer: Option<std::net::IpAddr>,
    headers: &HeaderMap,
) -> Option<(ProblemCode, &'static str)> {
    let host = headers.get(header::HOST).and_then(|h| h.to_str().ok());
    match door {
        Door::Local => {
            if !host.is_some_and(|host| shared.allowed_hosts.iter().any(|allowed| allowed == host))
            {
                return Some((ProblemCode::ForeignHost, ProblemCode::ForeignHost.title()));
            }
        }
        Door::Network(_) => {
            if !peer.is_some_and(remote_routes::nearby) {
                return Some((ProblemCode::FarDevice, ProblemCode::FarDevice.title()));
            }
            if !host.is_some_and(remote_routes::own_name) {
                return Some((
                    ProblemCode::ForeignHost,
                    "reach the API by this Mac's .local name or its address",
                ));
            }
        }
    }
    if headers.contains_key(header::ORIGIN) {
        return Some((
            ProblemCode::BrowserRequest,
            ProblemCode::BrowserRequest.title(),
        ));
    }
    None
}

fn problem(code: ProblemCode, detail: &str) -> Response {
    let status = StatusCode::from_u16(code.status()).unwrap_or(StatusCode::INTERNAL_SERVER_ERROR);
    let mut response = (status, Json(Problem::new(code, detail))).into_response();
    response.headers_mut().insert(
        header::CONTENT_TYPE,
        header::HeaderValue::from_static(Problem::CONTENT_TYPE),
    );
    response
}

fn object_body<T: serde::de::DeserializeOwned>(
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Result<T, Box<Response>> {
    let Json(body) = body.map_err(|rejection| Box::new(rejected(&rejection)))?;
    if !body.get().starts_with('{') {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the body must be a JSON object",
        )));
    }
    serde_json::from_str(body.get()).map_err(|error| Box::new(json_refused(&error)))
}

/// `kept` with each part `change` names set to its value, inside an object too, and each it gives
/// as null cleared.
fn merged<T: serde::Serialize + serde::de::DeserializeOwned + schemars::JsonSchema>(
    kept: &T,
    change: Map<String, Value>,
) -> Result<T, serde_json::Error> {
    let schema = schemars::generate::SchemaSettings::draft2020_12()
        .with(|settings| settings.inline_subschemas = true)
        .into_generator()
        .into_root_schema_for::<T>();
    let mut whole = serde_json::to_value(kept)?;
    merge(&mut whole, Value::Object(change), schema.as_value());
    serde_json::from_value(whole)
}

/// Only a type with one fixed set of parts lists `properties`. One of several kinds, such as a back
/// wall or a mask, holds only its own kind's parts, so it's changed whole.
fn merge(kept: &mut Value, change: Value, schema: &Value) {
    let (change, parts) = match (change, schema.get("properties")) {
        (Value::Object(change), Some(parts)) => (change, parts),
        (change, _) => {
            *kept = change;
            return;
        }
    };
    if !kept.is_object() {
        *kept = Value::Object(Map::new());
    }
    for (name, value) in change {
        if let Value::Object(kept) = &mut *kept {
            let part = parts.get(&name);
            if part.is_some() && value.is_null() {
                kept.remove(&name);
            } else {
                // An unknown part goes in as it came, even as null, for the type to refuse.
                let part = part.unwrap_or(&Value::Null);
                merge(kept.entry(name).or_insert(Value::Null), value, part);
            }
        }
    }
}

/// The one way a body the engine can't read is refused. axum's own text quotes the body, so
/// none of it is passed on.
fn rejected(rejection: &JsonRejection) -> Response {
    match rejection.status() {
        StatusCode::UNSUPPORTED_MEDIA_TYPE => problem(
            ProblemCode::UnsupportedMediaType,
            "send the body as JSON, with Content-Type: application/json",
        ),
        StatusCode::PAYLOAD_TOO_LARGE => problem(
            ProblemCode::BodyTooLarge,
            "the body is larger than this route takes",
        ),
        _ => problem(ProblemCode::InvalidRequest, "the body isn't valid JSON"),
    }
}

fn json_refused(error: &serde_json::Error) -> Response {
    problem(
        ProblemCode::InvalidRequest,
        &livepresenter_api::problem::json_fault(error),
    )
}

async fn health() -> Json<Health> {
    Json(Health {
        product: livepresenter_api::PRODUCT_NAME.to_owned(),
        api_version: livepresenter_api::API_VERSION,
    })
}

async fn state(axum::extract::State(shared): axum::extract::State<Shared>) -> Response {
    match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => {
            let audio = Some(audio_routes::now(&shared))
                .filter(|now| now.playing.is_some() || now.output_lost || now.video_output_lost);
            Json(State { audio, ..state }).into_response()
        }
        Err(response) => response,
    }
}

async fn openapi(axum::extract::State(shared): axum::extract::State<Shared>) -> Response {
    (
        [(header::CONTENT_TYPE, "application/json")],
        shared.openapi.to_string(),
    )
        .into_response()
}

async fn operation(
    kind: Kind,
    shared: axum::extract::State<Shared>,
    caller: Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    match body.map_err(|rejection| rejected(&rejection)) {
        Ok(Json(body)) => match kind.parse(body.get()) {
            Ok(command) => run(shared, caller, command).await,
            Err(error) => json_refused(&error),
        },
        Err(response) => response,
    }
}

async fn command(
    shared: axum::extract::State<Shared>,
    caller: Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    match body.map_err(|rejection| rejected(&rejection)) {
        Ok(Json(body)) => match serde_json::from_str::<Command>(body.get()) {
            Ok(command) => run(shared, caller, command).await,
            Err(error) => json_refused(&error),
        },
        Err(response) => response,
    }
}

async fn run(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    command: Command,
) -> Response {
    if let Some(response) = forbidden(&shared, &caller, &command) {
        return response;
    }
    tracing::info!(
        command = command.kind().operation().id,
        token = caller.id,
        "command received"
    );
    let turn = Arc::clone(&shared.live).lock_owned().await;
    match withdrawn(&shared, &caller, command.required_scope()) {
        Ok(()) => {}
        Err(why @ Withdrawn::Disarmed) => {
            return problem(ProblemCode::AiNotArmed, &why.to_string());
        }
        Err(why @ Withdrawn::Revoked) => {
            return problem(ProblemCode::Unauthorized, &why.to_string());
        }
    }
    if let Some(response) = following(&shared) {
        return response;
    }
    match command {
        Command::Live(LiveCmd::Play(_)) => play(shared, turn).await,
        Command::Live(LiveCmd::Seek(to)) => seek(shared, turn, to.position_ms).await,
        Command::Live(LiveCmd::RunMacro(on)) => {
            macro_routes::run(shared, &caller, &on.r#macro, turn).await
        }
        command @ Command::Live(_) => perform(&shared, command, holding(turn)).await,
    }
}

/// Runs a command from a device whose messages come one after another, such as a MIDI pad.
async fn run_on(
    state: axum::extract::State<Shared>,
    caller: Extension<Caller>,
    command: Command,
) -> Response {
    let live = Arc::clone(&state.live);
    or_waiting(&live, run(state, caller, command)).await
}

/// Runs what each key pressed in an output's window asks for, one at a time.
async fn every_press(shared: Shared, mut pressed: UnboundedReceiver<LiveCmd>) {
    while let Some(asked) = pressed.recv().await {
        tracing::info!(?asked, "a key was pressed in an output's window");
        let caller = Extension(midi_routes::pad());
        let done = run_on(
            axum::extract::State(shared.clone()),
            caller,
            Command::Live(asked),
        )
        .await;
        if !done.status().is_success() {
            tracing::info!(status = %done.status(), "the key did nothing");
        }
    }
}

/// Runs a command that takes or holds the turn on `live` until it has run or only a camera of its
/// own is still starting, so that camera holds up nothing its sender sends next. One still
/// starting answers as accepted and goes on.
async fn or_waiting(
    live: &tokio::sync::Mutex<()>,
    run: impl Future<Output = Response> + Send + 'static,
) -> Response {
    let mut run = Box::pin(run);
    // Turns come in the order they are asked for, so this one comes once the command's is over.
    tokio::select! {
        biased;
        response = &mut run => return response,
        _ = live.lock() => {}
    }
    if let Ok(response) = tokio::time::timeout(ANSWERS_WITHIN, &mut run).await {
        return response;
    }
    tokio::spawn(run);
    StatusCode::ACCEPTED.into_response()
}

/// Why the caller's token may not send the command, if it may not.
fn forbidden(shared: &Shared, caller: &Caller, command: &Command) -> Option<Response> {
    let scope = command.required_scope();
    if !caller.grant.allows(scope) {
        return Some(scope_missing(caller, scope));
    }
    unarmed_agent(shared, caller, scope.agents_need_arm()?)
}

/// Refuses a command while this Mac follows its main, whose screens it shows until a person takes over.
fn following(shared: &Shared) -> Option<Response> {
    (shared.follow.mode() == crate::follow::Mode::Following).then(|| {
        problem(
            ProblemCode::Following,
            "this Mac shows what its main Mac shows; take over first with livepresenter follow take-over",
        )
    })
}

/// Whether the caller may do what `scope` covers now: an agent only when it holds the scope and a
/// person has armed AI, anyone else whenever the route let them in.
fn trusted(shared: &Shared, caller: &Caller, scope: ArmedScope) -> bool {
    caller.grant.kind() != TokenKind::Agent || (caller.grant.allows(scope.into()) && armed(shared))
}

const ARM_FIRST: &str =
    "a person must let AI run the screens first: livepresenter mcp arm --minutes <n>";

/// Refuses an agent that doesn't hold `scope`, or that uses it while no person has armed AI. A
/// route a lesser scope opens asks this before it changes what the screens show.
fn unarmed_agent(shared: &Shared, caller: &Caller, scope: ArmedScope) -> Option<Response> {
    if trusted(shared, caller, scope) {
        return None;
    }
    if !caller.grant.allows(scope.into()) {
        return Some(scope_missing(caller, scope.into()));
    }
    tracing::warn!(token = caller.id, "refused an assistant: AI isn't armed");
    Some(problem(ProblemCode::AiNotArmed, ARM_FIRST))
}

#[derive(Debug, Clone, Copy)]
enum Step {
    Next,
    Back,
}

/// Why a step can't be taken from what is live.
enum Stepless {
    Unanswered(Response),
    NothingLive,
    Gone,
    Edge(Step),
    PlaylistEdge(Step),
}

impl Stepless {
    fn why(&self) -> &'static str {
        match self {
            Self::Unanswered(_) | Self::NothingLive => "nothing with slides is live",
            Self::Gone => "the live item is gone from the library; pick it again on the Mac",
            Self::Edge(Step::Next) => "this is the item's last slide",
            Self::Edge(Step::Back) => "this is the item's first slide",
            Self::PlaylistEdge(Step::Next) => "this is the playlist's last slide",
            Self::PlaylistEdge(Step::Back) => "this is the playlist's first slide",
        }
    }
}

/// The live item's slide one step from the one showing; past either end of an item that went up
/// from a playlist, or from one deleted since, the playlist's next item's first slide or the one
/// before's last.
async fn stepped(shared: &Shared, step: Step) -> Result<Reached, Stepless> {
    let state = ask(&shared.proxy, None, UserEvent::State)
        .await
        .map_err(Stepless::Unanswered)?;
    let (cue, index, from) = match (state.live, step) {
        (
            Live::Cue {
                cue, index, from, ..
            },
            _,
        ) => (cue, index, from.map(|place| *place)),
        (_, Step::Next) => {
            let Some(was) = shared
                .cleared
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .clone()
            else {
                return Err(Stepless::NothingLive);
            };
            (was.cue, was.slide, was.from)
        }
        _ => return Err(Stepless::NothingLive),
    };
    if from.is_none()
        && matches!(step, Step::Next)
        && let Some(back) = remembered(&shared.set_aside)
    {
        return back_to(shared, back).await;
    }
    let from = from.and_then(|place| placed(shared, place, &cue));
    if let Some(place) = &from
        && let Some(sound) = past_sound(shared, state.landed, place, step)
    {
        return beyond(shared, &sound, step)
            .await
            .ok_or(Stepless::PlaylistEdge(step));
    }
    let cue = as_it_stands(shared, from.as_ref(), cue);
    let count = match cue_slides(shared, &cue) {
        Ok(slides) => slides.len(),
        Err(_) if from.is_some() => 0,
        Err(_) => return Err(Stepless::Gone),
    };
    let count = u32::try_from(count).unwrap_or(u32::MAX);
    let off = switched_off(shared, &cue);
    let to = match step {
        Step::Next => first_on(&off, index.saturating_add(1)..count),
        Step::Back => first_on(&off, (0..index.min(count)).rev()),
    };
    match (to, from) {
        (Some(slide), from) => Ok(Reached::Slide(ShowCue { cue, slide, from })),
        (None, Some(place)) => beyond(shared, &place, step)
            .await
            .ok_or(Stepless::PlaylistEdge(step)),
        (None, None) => Err(Stepless::Edge(step)),
    }
}

/// The sound item the steps have landed on since the live one at the place, the step's way of it.
fn past_sound(
    shared: &Shared,
    landed: Option<PlaylistPlace>,
    place: &PlaylistPlace,
    step: Step,
) -> Option<PlaylistPlace> {
    let sound = |cue: &Cue| matches!(cue, Cue::Media { .. });
    landed
        .map(|landed| shared.songs.place_now(&landed, sound).unwrap_or(landed))
        .filter(|sound| {
            sound.playlist == place.playlist
                && match step {
                    Step::Next => sound.at > place.at,
                    Step::Back => sound.at < place.at,
                }
        })
}

fn remembered(slot: &Mutex<Option<ShowCue>>) -> Option<ShowCue> {
    slot.lock().unwrap_or_else(PoisonError::into_inner).clone()
}

/// The playlist slide a picture, video or live input went up over, at its place found again and in
/// the song its own was merged into, or the item after it once it is deleted.
async fn back_to(shared: &Shared, back: ShowCue) -> Result<Reached, Stepless> {
    let from = back.from.and_then(|place| placed(shared, place, &back.cue));
    let cue = as_it_stands(shared, from.as_ref(), back.cue);
    let there = cue_slides(shared, &cue)
        .is_ok_and(|slides| usize::try_from(back.slide).is_ok_and(|slide| slide < slides.len()));
    if !there {
        let place = from.ok_or(Stepless::Gone)?;
        return beyond(shared, &place, Step::Next)
            .await
            .ok_or(Stepless::PlaylistEdge(Step::Next));
    }
    Ok(Reached::Slide(ShowCue {
        cue,
        slide: back.slide,
        from,
    }))
}

/// The live item's place in its playlist as it stands now, once the playlist has been changed or
/// the item arranged or dressed otherwise; none once the item is gone from it.
fn placed(shared: &Shared, place: PlaylistPlace, cue: &Cue) -> Option<PlaylistPlace> {
    shared
        .songs
        .place_now(&place, |went_up| went_up.same_item(cue))
        .or_else(|| shared.songs.place_of(place, cue))
}

/// The live cue as its playlist's item stands now, so a transition changed on it moves its next
/// slide. Once the item is arranged or dressed otherwise the cue stays as it went up, since its
/// slides are counted in the order it went up in. A song merged into another goes on as that one.
fn as_it_stands(shared: &Shared, place: Option<&PlaylistPlace>, cue: Cue) -> Cue {
    place
        .and_then(|place| item_at(shared, place))
        .filter(|item| item.same_item(&cue) || cue_slides(shared, &cue).is_err())
        .unwrap_or(cue)
}

fn item_at(shared: &Shared, place: &PlaylistPlace) -> Option<Cue> {
    let items = shared.songs.playlist(&place.playlist)?.items;
    items.get(usize::try_from(place.at).ok()?).cloned()
}

/// Where a step reaches: a slide to put up, or a playlist's sound item to play beside what is live.
enum Reached {
    Slide(ShowCue),
    Sound(PlaylistPlace, MediaId),
}

/// The first slide of the playlist's item after the place, or the last slide of the one before,
/// stepping over headers, switched-off slides, items whose every slide is off and inputs that can't
/// be shown now. Either way lands on a sound item, as ProPresenter plays a playlist's audio cue when
/// the cue reaches it. With only such inputs left it is the first of them, whose refusal says why.
async fn beyond(shared: &Shared, place: &PlaylistPlace, step: Step) -> Option<Reached> {
    let mut place = place.clone();
    let items = shared.songs.playlist(&place.playlist)?.items;
    place.at = shown_after(&items, place.at, step)?;
    first_from(shared, &place, step).await
}

/// What `beyond` finds, looking at the item in the place too.
async fn first_from(shared: &Shared, place: &PlaylistPlace, step: Step) -> Option<Reached> {
    let items = shared.songs.playlist(&place.playlist)?.items;
    let mut next = Some(place.at);
    let mut passed = None;
    while let Some(at) = next {
        next = shown_after(&items, at, step);
        let cue = items.get(usize::try_from(at).ok()?)?.clone();
        let from = PlaylistPlace {
            at,
            ..place.clone()
        };
        if let Some(media) = sound(shared, &cue) {
            return Some(Reached::Sound(from, media));
        }
        if let Some(slide) = end_on(shared, &cue, step) {
            let ready = input_routes::ready(shared, &cue).await;
            let reached = Reached::Slide(ShowCue {
                cue,
                slide,
                from: Some(from),
            });
            if ready {
                return Some(reached);
            }
            passed.get_or_insert(reached);
        }
    }
    passed
}

/// The sound the cue plays, when it is one.
fn sound(shared: &Shared, cue: &Cue) -> Option<MediaId> {
    let Cue::Media { media, .. } = cue else {
        return None;
    };
    let slides = shared.media.slides(media)?;
    slides.is_empty().then(|| media.clone())
}

/// The slide of the live cue that Next shows after the one at `index`, unless it goes on past it.
fn next_within(shared: &Shared, cue: &Cue, index: u32) -> Option<Slide> {
    let slides = cue_slides(shared, cue).ok()?;
    let count = u32::try_from(slides.len()).ok()?;
    let next = first_on(&switched_off(shared, cue), index.saturating_add(1)..count)?;
    slides.into_iter().nth(usize::try_from(next).ok()?)
}

/// The places of the cue's switched-off slides.
fn switched_off(shared: &Shared, cue: &Cue) -> Vec<u32> {
    match cue {
        Cue::Song {
            song, arrangement, ..
        } => shared.songs.switched_off(song, arrangement.as_ref()),
        _ => Vec::new(),
    }
}

/// The first of `slides` that isn't switched off.
fn first_on(off: &[u32], mut slides: impl Iterator<Item = u32>) -> Option<u32> {
    slides.find(|slide| !off.contains(slide))
}

/// The cue's first slide that is switched on, or its last going back; none when it has no slides
/// or every one is off.
fn end_on(shared: &Shared, cue: &Cue, step: Step) -> Option<u32> {
    let count = u32::try_from(cue_slides(shared, cue).ok()?.len()).ok()?;
    let off = switched_off(shared, cue);
    match step {
        Step::Next => first_on(&off, 0..count),
        Step::Back => first_on(&off, (0..count).rev()),
    }
}

/// The place of the first item past `at`, going the step's way, that isn't a header.
fn shown_after(items: &[Cue], at: u32, step: Step) -> Option<u32> {
    let mut at = at;
    loop {
        at = match step {
            Step::Next => at.checked_add(1),
            Step::Back => at.checked_sub(1),
        }?;
        if !items.get(usize::try_from(at).ok()?)?.is_header() {
            return Some(at);
        }
    }
}

/// Plays the sound item a step or a cue landed on, through the music player as Play on the Audio shelf does,
/// and answers with what is live, which stays up. One that won't play is landed on all the same, so
/// the next step goes on past it.
async fn landed_on(shared: &Shared, place: Option<PlaylistPlace>, media: MediaId) -> Response {
    if let Some(response) = following(shared) {
        return response;
    }
    let played = audio_routes::start(shared, vec![media], Duration::ZERO, false).await;
    if let Some(place) = place {
        if let Some(sound) = item_at(shared, &place) {
            shared.songs.went_up(&place, &sound);
        }
        let _ = shared.proxy.send_event(UserEvent::Landed(place));
    }
    if let Err(response) = played {
        return *response;
    }
    match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

/// Turns Next and Back into the slide they reach, so what is kept live is that slide, and a clear
/// of chosen layers into the plain clear of the live slide it comes to, if any. Next that lands on
/// a sound item, or a sound item shown as a cue, plays it and is answered at once. Next with the logo up over the whole screen
/// takes the logo down, showing the slide under it again, and steps on only from the press after.
async fn resolved(shared: &Shared, command: Command) -> Result<Command, Response> {
    let step = match command {
        Command::Live(LiveCmd::Next(_)) => {
            if let Some(logo) = covering_logo(shared).await? {
                return Ok(Command::Live(LiveCmd::ClearProp(ClearProp {
                    media: Some(logo),
                })));
            }
            Step::Next
        }
        Command::Live(LiveCmd::Back(_)) => Step::Back,
        Command::Live(LiveCmd::Clear(Clear {
            layers: Some(layers),
        })) => return cleared(shared, &layers).await,
        Command::Live(LiveCmd::Clear(Clear { layers: None })) => {
            let state = ask(&shared.proxy, None, UserEvent::State).await?;
            remember_cleared(shared, &state.live, state.lost_input.as_ref());
            return Ok(command);
        }
        Command::Live(LiveCmd::ShowCue(show)) => {
            if show.from.is_none() {
                check_named(shared, &show.cue).map_err(|response| *response)?;
            }
            if let Cue::Media { media, .. } = &show.cue
                && shared
                    .media
                    .slides(media)
                    .is_some_and(|slides| slides.is_empty())
            {
                let place = show.from.and_then(|place| placed(shared, place, &show.cue));
                return Err(landed_on(shared, place, media.clone()).await);
            }
            return Ok(Command::Live(LiveCmd::ShowCue(show)));
        }
        command @ Command::Live(_) => return Ok(command),
    };
    match stepped(shared, step).await {
        Ok(Reached::Slide(show)) => Ok(Command::Live(LiveCmd::ShowCue(show))),
        Ok(Reached::Sound(place, media)) => Err(landed_on(shared, Some(place), media).await),
        Err(Stepless::Unanswered(response)) => Err(response),
        Err(stepless @ (Stepless::Edge(Step::Next) | Stepless::PlaylistEdge(Step::Next))) => {
            Err(problem(ProblemCode::LastSlide, stepless.why()))
        }
        Err(stepless) => Err(problem(ProblemCode::SlideNotFound, stepless.why())),
    }
}

/// The logo, when it is up as a prop over the whole screen rather than set in a corner.
async fn covering_logo(shared: &Shared) -> Result<Option<MediaId>, Response> {
    let Some(logo) = shared.settings.get().logo else {
        return Ok(None);
    };
    let state = ask(&shared.proxy, None, UserEvent::State).await?;
    Ok(state
        .props
        .iter()
        .any(|prop| prop.media == logo && prop.place.is_none())
        .then_some(logo))
}

/// Takes the message, prop and lower third off when asked, and says whether the live slide goes too: words for
/// `slide`, a picture or video for `media`, which takes off a background put behind live words too. When it stays,
/// a look left as it is answers with the state.
async fn cleared(shared: &Shared, layers: &ClearLayers) -> Result<Command, Response> {
    let state = ask(&shared.proxy, None, UserEvent::State).await?;
    if layers.has(ClearLayer::Message) && state.message.is_some() {
        let gone = message(shared, None).await;
        if !gone.status().is_success() {
            return Err(gone);
        }
    }
    if layers.has(ClearLayer::Props) && !state.props.is_empty() {
        let gone = screens(shared, ScreenOp::ClearProps(None)).await;
        if !gone.status().is_success() {
            return Err(gone);
        }
    }
    if matches!(layers, ClearLayers::Some(named) if named.contains(&ClearLayer::Audio)) {
        let audio = shared.audio.clone();
        if tokio::task::spawn_blocking(move || audio.stop(Duration::from_secs(2)))
            .await
            .is_err()
        {
            return Err(problem(
                ProblemCode::AudioFailed,
                "the music player stopped",
            ));
        }
    }
    if layers.has(ClearLayer::LowerThird) && state.lower_third.is_some() {
        let gone = lower_third(shared, None).await;
        if !gone.status().is_success() {
            return Err(gone);
        }
    }
    let words = state.live.has_words();
    if state.background.is_some() && layers.has(ClearLayer::Media) && !layers.has(ClearLayer::Slide)
    {
        let gone = set_background(shared, None).await;
        if !gone.status().is_success() {
            return Err(gone);
        }
    }
    // A camera that stopped sending would go back up by itself, so it goes with the picture it was.
    let pictured = (matches!(state.live, Live::Cue { .. }) && !words) || state.lost_input.is_some();
    Ok(Command::Live(
        if (words && layers.has(ClearLayer::Slide)) || (pictured && layers.has(ClearLayer::Media)) {
            remember_cleared(shared, &state.live, state.lost_input.as_ref());
            LiveCmd::Clear(Clear::default())
        } else {
            LiveCmd::SetLook(SetLook::default())
        },
    ))
}

/// Keeps the slide a clear takes off, for Next to go on from, through a second clear.
fn remember_cleared(shared: &Shared, live: &Live, lost: Option<&ShowCue>) {
    let was = live.show_cue().or_else(|| lost.cloned());
    if was.is_none() && matches!(live, Live::Nothing) {
        return;
    }
    *shared
        .cleared
        .lock()
        .unwrap_or_else(PoisonError::into_inner) = was;
}

/// Carries out one command with the turn held: alone, or shared across a macro's steps so a
/// camera start can let it go once under way. The singer waits after one that changes the live slide.
///
/// It runs in its own task, so a caller that hangs up while a camera starts leaves none of it undone.
async fn perform(shared: &Shared, command: Command, turn: Turn) -> Response {
    let shared = shared.clone();
    let task = tokio::spawn(async move { performed(&shared, command, turn).await });
    task.await.unwrap_or_else(|error| {
        tracing::error!(%error, "a live command stopped");
        problem(ProblemCode::MediaStoreFailed, "see the engine log")
    })
}

async fn performed(shared: &Shared, command: Command, turn: Turn) -> Response {
    if let Some(response) = following(shared) {
        return response;
    }
    let command = match resolved(shared, command).await {
        Ok(command) => command,
        Err(response) => return response,
    };
    if matches!(
        command,
        Command::Live(LiveCmd::ShowText(_) | LiveCmd::ShowCue(_) | LiveCmd::Clear(_))
    ) {
        shared.ear.speech.moved_by_hand();
    }
    carry_out(shared, command, turn).await
}

/// Carries out a command [`resolved`] leaves as it is, for [`perform`] or for the singer.
async fn carry_out(shared: &Shared, command: Command, turn: Turn) -> Response {
    let Command::Live(given) = &command;
    let given = given.clone();
    if matches!(given, LiveCmd::ShowText(_) | LiveCmd::ShowCue(_))
        && let Err(response) = going_up(shared, &given).await
    {
        return response;
    }
    let response = perform_now(shared, command, turn).await;
    if response.status().is_success() {
        kept::keep(shared).await;
    }
    response
}

/// Lets a cleared slide go as something goes up. Keeps the playlist slide that a picture, video or
/// live input from outside the playlist goes up over, and lets it go when anything else goes up.
async fn going_up(shared: &Shared, given: &LiveCmd) -> Result<(), Response> {
    *shared
        .cleared
        .lock()
        .unwrap_or_else(PoisonError::into_inner) = None;
    let over = matches!(
        given,
        LiveCmd::ShowCue(ShowCue {
            cue: Cue::Media { .. } | Cue::Input { .. },
            from: None,
            ..
        })
    );
    let under = if over {
        match ask(&shared.proxy, None, UserEvent::State).await?.live {
            Live::Cue {
                cue,
                index,
                from: Some(from),
                ..
            } => Some(ShowCue {
                cue,
                slide: index,
                from: Some(*from),
            }),
            _ => remembered(&shared.set_aside),
        }
    } else {
        None
    };
    *shared
        .set_aside
        .lock()
        .unwrap_or_else(PoisonError::into_inner) = under;
    Ok(())
}

/// Starts or stops the recording or the stream and answers with the live state. One already so is
/// left as it is, so a macro runs on. FFmpeg can take many seconds to finish a movie, so the live
/// turn goes free meanwhile and the operator's Next never waits on it.
async fn capture(shared: &Shared, command: LiveCmd, turn: &Turn) -> Response {
    *turn.lock().unwrap_or_else(PoisonError::into_inner) = None;
    let taps = shared.bus.taps();
    let recording = taps.record.going().0.is_some();
    let streaming = taps.stream.tap().going().0.is_some();
    let by = "live command";
    let done = match command {
        LiveCmd::StartRecording(start) if !recording => {
            record_routes::begin(shared, start, by).await
        }
        LiveCmd::StopRecording(_) if recording => record_routes::end(shared, by).await,
        LiveCmd::StartStream(start) if !streaming => stream_routes::begin(shared, start, by).await,
        LiveCmd::StopStream(_) if streaming => stream_routes::end(shared, by).await,
        _ => StatusCode::OK.into_response(),
    };
    if !done.status().is_success() {
        return done;
    }
    match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

/// Carries out a command that leaves the live slide as it is.
async fn perform_beside(shared: &Shared, command: LiveCmd, turn: &Turn) -> Response {
    match command {
        LiveCmd::Play(_) => play_now(shared).await,
        LiveCmd::SetBackground(set) => set_background(shared, set.media).await,
        LiveCmd::RunMacro(_) => problem(ProblemCode::InvalidRequest, "a macro can't run a macro"),
        LiveCmd::Pause(_) => pause(shared).await,
        LiveCmd::Stop(_) => stop(shared).await,
        LiveCmd::Seek(to) => seek_now(shared, to.position_ms).await,
        LiveCmd::SetLoop(set) => set_loop(shared, &set).await,
        LiveCmd::ShowMessage(show) => show_message(shared, show).await,
        LiveCmd::ClearMessage(_) => message(shared, None).await,
        LiveCmd::ShowProp(show) => show_prop(shared, show).await,
        LiveCmd::ClearProp(clear) => clear_prop(shared, clear).await,
        LiveCmd::ShowLowerThird(show) => show_lower_third(shared, show).await,
        LiveCmd::ClearLowerThird(_) => lower_third(shared, None).await,
        LiveCmd::Freeze(_) => screens(shared, ScreenOp::Freeze).await,
        LiveCmd::Unfreeze(_) => screens(shared, ScreenOp::Unfreeze).await,
        LiveCmd::SetLook(change) => screens(shared, ScreenOp::Look(change)).await,
        LiveCmd::UseLook(chosen) => look_routes::use_look(shared, &chosen.look).await,
        LiveCmd::SetTransition(change) => screens(shared, ScreenOp::Transition(change)).await,
        LiveCmd::StageNote(note) => screens(shared, ScreenOp::Note(Some(note.text))).await,
        LiveCmd::ClearStageNote(_) => screens(shared, ScreenOp::Note(None)).await,
        LiveCmd::SetStageLayout(set) => {
            match set
                .layout
                .map(|id| stage_layout_routes::find(shared, &id))
                .transpose()
            {
                Ok(layout) => {
                    screens(
                        shared,
                        ScreenOp::StageLayout(
                            set.screen.unwrap_or_default(),
                            layout.map(|layout| layout.id),
                        ),
                    )
                    .await
                }
                Err(response) => *response,
            }
        }
        LiveCmd::SendMidi(send) => send_midi(shared, send).await,
        LiveCmd::SendDmx(send) => send_dmx(shared, send).await,
        LiveCmd::RecallLook(look) => recall_look(shared, &look).await,
        LiveCmd::StartTimer(on) => timer_routes::start(shared, &on.timer).await,
        LiveCmd::StopTimer(on) => timer_routes::run(shared, &on.timer, TimerOp::Stop).await,
        LiveCmd::ResetTimer(on) => timer_routes::run(shared, &on.timer, TimerOp::Reset).await,
        LiveCmd::ShowText(_)
        | LiveCmd::ShowCue(_)
        | LiveCmd::Clear(_)
        | LiveCmd::Next(_)
        | LiveCmd::Back(_) => problem(
            ProblemCode::InvalidRequest,
            "that command changes the live slide",
        ),
        LiveCmd::StartRecording(_)
        | LiveCmd::StopRecording(_)
        | LiveCmd::StartStream(_)
        | LiveCmd::StopStream(_) => capture(shared, command, turn).await,
    }
}

/// How the live picture or video fills the screen, and where a video starts, in milliseconds.
fn framed(
    shared: &Shared,
    live: &Live,
    look: Option<Theme>,
    picture: Option<Picture>,
    placed: Option<Placed>,
) -> Scene {
    let (scaling, start_ms) = match live {
        Live::Cue {
            slide: Slide::Video { media } | Slide::Page { media, .. },
            ..
        } => (shared.media.scaling(media), shared.media.start(media)),
        _ => (Scaling::Fit, 0),
    };
    Scene {
        look,
        picture,
        placed,
        scaling,
        start_ms,
        background: None,
    }
}

/// The background put behind the live words, when `live` is another of the same item's slides, and
/// the picture to show behind `live`.
async fn behind(
    shared: &Shared,
    live: &Live,
) -> Result<(Option<MediaId>, Option<Picture>), Box<Response>> {
    let state = ask(&shared.proxy, None, UserEvent::State).await?;
    let holds = live.has_words()
        && match (&state.live, live) {
            (Live::Cue { cue: was, .. }, Live::Cue { cue, .. }) => was.same_subject(cue),
            (was, now) => was == now,
        };
    let Some(media) = state.background.filter(|_| holds) else {
        return Ok((None, picture(shared, live).await?));
    };
    let still = still(shared, &media).await;
    Ok((Some(media), still))
}

/// Puts a picture or video behind the live words, or brings the slide's own background back. The
/// slide itself doesn't go up again, so nothing it starts, such as a macro, runs twice.
async fn set_background(shared: &Shared, background: Option<MediaId>) -> Response {
    let state = match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => state,
        Err(response) => return response,
    };
    if let Some(media) = &background {
        if !state.live.has_words() {
            return problem(
                ProblemCode::InvalidRequest,
                "no words are live to put it behind; show it by itself with livepresenter live cue",
            );
        }
        if let Err(response) = media_slides(shared, media, false) {
            return *response;
        }
    }
    if background == state.background {
        return Json::<State>(state).into_response();
    }
    let shows = background.as_ref().or_else(|| state.live.background());
    let picture = match shows {
        Some(media) => still(shared, media).await,
        None => None,
    };
    if background.is_some() && picture.is_none() {
        return problem(
            ProblemCode::MediaStoreFailed,
            "the media library couldn't read that item; delete it and import it again",
        );
    }
    let backdrop = moving(shared, shows);
    let carried = backdrop
        .as_ref()
        .is_some_and(|media| shared.player.behind(media));
    if !carried {
        shared.player.stop();
    }
    let changed = screens(shared, ScreenOp::Background(background, picture)).await;
    if let Some(media) = backdrop.filter(|_| !carried && changed.status().is_success()) {
        play_backdrop(shared, media).await;
    }
    changed
}

/// Plays the video just put up if it is set to play, runs what is live's macros and starts its live
/// input. A macro can wait many seconds, on a recording to finish, with the turn free for the
/// operator to go on, so the video plays first and an input no longer live isn't started.
async fn set_off(
    shared: &Shared,
    mut state: State,
    autoplay: bool,
    due: Vec<MacroId>,
    input: Option<InputId>,
    turn: Turn,
) -> Response {
    let video = if autoplay {
        Some(play_now(shared).await)
    } else {
        None
    };
    // A slide's macros share this turn so a camera they show can let it go while starting.
    let after = cue_macros::fire(shared, due, Arc::clone(&turn)).await;
    if let Some(video) = video.filter(|video| after.is_none() || !video.status().is_success()) {
        return video;
    }
    if let Some(now) = after {
        state = now;
    }
    let input = input.filter(|input| input_routes::shown(&state.live) == Some(input));
    input_routes::start(shared, input, turn)
        .await
        .unwrap_or_else(|| Json::<State>(state).into_response())
}

async fn perform_now(shared: &Shared, command: Command, turn: Turn) -> Response {
    let shared = shared.clone();
    let shown = match command {
        Command::Live(LiveCmd::ShowText(show)) => show_text(&shared, show),
        Command::Live(LiveCmd::ShowCue(show)) => show_cue(&shared, show),
        Command::Live(LiveCmd::Clear(_)) => Ok((Live::Nothing, None, None)),
        Command::Live(other) => return perform_beside(&shared, other, &turn).await,
    };
    let (live, look, layout) = match shown {
        Ok(shown) => shown,
        Err(response) => return *response,
    };
    let input = match input_routes::check(&shared, &live).await {
        Ok(input) => input,
        Err(response) => return *response,
    };
    let (background, picture) = match behind(&shared, &live).await {
        Ok(behind) => behind,
        Err(response) => return *response,
    };
    let placed = match layout {
        Some(layout) => match place(&shared, layout).await {
            Ok(placed) => Some(placed),
            Err(response) => return *response,
        },
        None => None,
    };
    let song = match &live {
        Live::Cue {
            cue: Cue::Song { song, .. },
            ..
        } => Some(song.clone()),
        _ => None,
    };
    let track = backing::wanted(&shared, &live).await;
    let due = cue_macros::due(&shared, &live).await;
    let midi = cue_macros::midi_due(&shared, &live).await;
    let dmx = cue_macros::dmx_due(&shared, &live).await;
    let counts = match &live {
        Live::Cue {
            cue: Cue::Timer { timer, .. },
            ..
        } => Some(timer.clone()),
        _ => None,
    };
    let autoplay = matches!(
        &live,
        Live::Cue {
            cue: cue @ Cue::Media { play, .. },
            slide: Slide::Video { .. },
            ..
        } if *play || cue.advance().is_some()
    );
    let backdrop = moving(&shared, background.as_ref().or_else(|| live.background()));
    let carried = backdrop
        .as_ref()
        .is_some_and(|media| shared.player.behind(media));
    if !carried {
        shared.player.stop();
    }
    let ticket = Ticket::default();
    let scene = Scene {
        background,
        ..framed(&shared, &live, look, picture, placed)
    };
    let event = |reply| UserEvent::Show(live, scene, ticket.clone(), reply);
    match ask(&shared.proxy, Some(&ticket), event).await {
        Ok(state) => {
            // While following, the main logs the song; logging it here too would count it twice.
            if let Some(song) =
                song.filter(|_| shared.follow.mode() != crate::follow::Mode::Following)
            {
                shared.songs.log_use(&song);
            }
            if let Some((cue, from)) = track {
                backing::start(&shared, cue, from).await;
            }
            // While following, the main starts the timer and this Mac's carries on from its.
            if let Some(timer) =
                counts.filter(|_| shared.follow.mode() != crate::follow::Mode::Following)
            {
                let started = timer_routes::start(&shared, &timer).await;
                if !started.status().is_success() {
                    tracing::warn!(%timer, status = %started.status(), "a timer item's timer didn't start");
                }
            }
            if let Some(media) = backdrop.filter(|_| !carried) {
                play_backdrop(&shared, media).await;
            }
            cue_macros::offer_midi(&shared, midi);
            cue_macros::offer_dmx(&shared, dmx);
            Box::pin(set_off(&shared, state, autoplay, due, input, turn)).await
        }
        Err(response) => response,
    }
}

/// Sets whether the live video loops, and keeps it on that video for each time it goes live
/// again, as ProPresenter keeps it per media cue.
async fn set_loop(shared: &Shared, set: &SetLoop) -> Response {
    if let Ok((_, media)) = live_video(shared).await
        && let Err(error) = shared.media.set_looping(&media, set)
    {
        tracing::error!(error = format!("{error:#}"), media = %media, "keeping a video's loop");
        return problem(ProblemCode::MediaStoreFailed, "see the engine log");
    }
    loop_videos(shared, set);
    playback(shared, None, Rewind::Hold).await
}

fn loop_videos(shared: &Shared, set: &SetLoop) {
    let looping = shared.player.looping();
    looping.soft.store(set.soft, Ordering::Release);
    looping.on.store(set.on, Ordering::Release);
}

/// The background behind the live words, when it's a video.
fn moving(shared: &Shared, background: Option<&MediaId>) -> Option<MediaId> {
    background
        .filter(|media| shared.media.is_video(media))
        .cloned()
}

/// Starts a song's video background looping, silent, behind its words. One that won't start
/// leaves its first frame there, as a picture background would be.
async fn play_backdrop(shared: &Shared, media: MediaId) {
    let player = Arc::clone(&shared.player);
    let start = starter(shared, &media, false);
    let started = tokio::task::spawn_blocking(move || player.play_backdrop(&media, start)).await;
    match started {
        Ok(Ok(_)) => {}
        Ok(Err(error)) => tracing::warn!(%error, "the background video didn't start"),
        Err(error) => tracing::warn!(%error, "starting the background video stopped"),
    }
}

type Shown = Result<(Live, Option<Theme>, Option<Items>), Box<Response>>;

/// A stored message over whatever is live, with its blanks filled in.
async fn show_message(shared: &Shared, show: ShowMessage) -> Response {
    let Some(stored) = shared.messages.find(&show.message) else {
        return problem(
            ProblemCode::MessageNotFound,
            &format!(
                "no message is called {}; see livepresenter message list",
                show.message
            ),
        );
    };
    let blanks = message_routes::timer_blanks(shared, &stored.text, &show.values);
    let trial = blanks
        .iter()
        .try_fold(show.values.clone(), |values, (name, _)| {
            values.and(name, "0:00".to_owned())
        })
        .and_then(|values| stored.text.fill(&values));
    if let Err(error) = trial {
        return problem(ProblemCode::InvalidRequest, &error.to_string());
    }
    let mut readings = Vec::new();
    for (_, timer) in &blanks {
        let ticket = Ticket::default();
        let start = |reply| UserEvent::Timer(TimerOp::Start(timer.clone()), ticket.clone(), reply);
        match ask(&shared.proxy, Some(&ticket), start).await {
            Ok((_, state)) => readings = state.timers,
            Err(response) => return response,
        }
    }
    let ticking = message_routes::Ticking {
        message: stored.id,
        text: stored.text,
        values: show.values,
        timers: blanks
            .into_iter()
            .map(|(name, timer)| (name, timer.id))
            .collect(),
    };
    match message_routes::filled(&ticking, &readings) {
        Some(Ok(text)) => {
            let shown = ShownMessage {
                message: ticking.message.clone(),
                text,
                values: ticking.values.clone(),
                hide_after_s: show.hide_after_s,
            };
            *shared
                .ticking
                .lock()
                .unwrap_or_else(PoisonError::into_inner) =
                Some(ticking).filter(|ticking| !ticking.timers.is_empty());
            let response = message(shared, Some(shown)).await;
            if let Some(after) = show.hide_after_s
                && response.status().is_success()
            {
                hide_message(shared, after);
            }
            response
        }
        Some(Err(error)) => problem(ProblemCode::InvalidRequest, &error.to_string()),
        None => problem(
            ProblemCode::InvalidRequest,
            "a timer the message reads didn't start",
        ),
    }
}

/// Takes the message now up down after the seconds asked, unless another has gone up or it was
/// cleared first.
fn hide_message(shared: &Shared, after: HideAfter) {
    let up = shared.message_changes.load(Ordering::SeqCst);
    let shared = shared.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_secs(u64::from(after.seconds()))).await;
        let turn = Arc::clone(&shared.live).lock_owned().await;
        if shared.message_changes.load(Ordering::SeqCst) == up {
            let clear = Command::Live(LiveCmd::ClearMessage(ClearMessage {}));
            let _ = carry_out(&shared, clear, holding(turn)).await;
        }
    });
}

/// Takes one prop down, refusing one that isn't up, or all of them.
async fn clear_prop(shared: &Shared, clear: ClearProp) -> Response {
    if let Some(media) = &clear.media {
        match ask(&shared.proxy, None, UserEvent::State).await {
            Ok(state) if state.props.iter().any(|up| up.media == *media) => {}
            Ok(_) => {
                return problem(
                    ProblemCode::PropNotUp,
                    &format!("{media} isn't up as a prop; see livepresenter state"),
                );
            }
            Err(response) => return response,
        }
    }
    screens(shared, ScreenOp::ClearProps(clear.media)).await
}

/// A picture from Media above the slides, read and decoded off the async workers.
async fn show_prop(shared: &Shared, show: ShowProp) -> Response {
    let kind = shared
        .media
        .list()
        .media
        .into_iter()
        .find(|item| item.id == show.media)
        .map(|item| item.kind);
    match kind {
        None => {
            return problem(
                ProblemCode::MediaNotFound,
                &format!(
                    "no media item is called {}; see livepresenter media list",
                    show.media
                ),
            );
        }
        Some(MediaKind::Image) => {}
        Some(_) => {
            return problem(
                ProblemCode::InvalidRequest,
                &format!(
                    "{} isn't a picture; a prop is a picture from Media",
                    show.media
                ),
            );
        }
    }
    let up = match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => state.props,
        Err(response) => return response,
    };
    if up.len() >= PROPS_MAX && up.iter().all(|up| up.media != show.media) {
        return problem(
            ProblemCode::PropsFull,
            &format!("{PROPS_MAX} props are up; take one down with livepresenter prop clear"),
        );
    }
    let library = Arc::clone(&shared.media);
    let media = show.media.clone();
    let read = tokio::task::spawn_blocking(move || library.page(&media, 0).map(Levels::of))
        .await
        .map_err(|error| anyhow::anyhow!("reading a prop stopped: {error}"))
        .and_then(|read| read);
    match read {
        Ok(levels) => {
            let shown = ShownProp {
                media: show.media,
                place: show.place,
                transition: show.transition,
            };
            screens(shared, ScreenOp::ShowProp(shown, levels)).await
        }
        Err(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't show a prop");
            problem(
                ProblemCode::MediaStoreFailed,
                "the media library couldn't read that picture; delete it and import it again",
            )
        }
    }
}

async fn screens(shared: &Shared, op: ScreenOp) -> Response {
    let ticket = Ticket::default();
    let event = |reply| UserEvent::Screens(op, ticket.clone(), reply);
    match ask(&shared.proxy, Some(&ticket), event).await {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

/// A lower third in the chosen lower-third theme, or the starter one, which takes itself down
/// after the seconds asked unless another has gone up or it was cleared first.
async fn show_lower_third(shared: &Shared, show: ShowLowerThird) -> Response {
    let theme = shared
        .settings
        .get()
        .lower_third_theme
        .and_then(|id| shared.themes.find(&id))
        .or_else(|| {
            livepresenter_api::theme::starter_pack()
                .into_iter()
                .find(|theme| theme.id.as_str() == "lower-third")
        });
    let Some(theme) = theme else {
        return problem(
            ProblemCode::ThemeNotFound,
            "the lower-third theme is missing",
        );
    };
    let hide = show.hide_after_s;
    let response = lower_third(shared, Some(Box::new((show, theme)))).await;
    if let Some(after) = hide.filter(|_| response.status().is_success()) {
        let up = shared.lower_thirds.load(Ordering::SeqCst);
        let shared = shared.clone();
        tokio::spawn(async move {
            tokio::time::sleep(Duration::from_secs(u64::from(after.seconds()))).await;
            if shared.lower_thirds.load(Ordering::SeqCst) == up {
                let _ = lower_third(&shared, None).await;
            }
        });
    }
    response
}

/// Puts up or takes down the lower third; each change counts, so a lower third's timer only
/// takes down the one it went up with.
async fn lower_third(shared: &Shared, shown: Option<Box<(ShowLowerThird, Theme)>>) -> Response {
    let ticket = Ticket::default();
    let event = |reply| UserEvent::LowerThird(shown, ticket.clone(), reply);
    let state = ask(&shared.proxy, Some(&ticket), event).await;
    shared.lower_thirds.fetch_add(1, Ordering::SeqCst);
    match state {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

async fn message(shared: &Shared, shown: Option<ShownMessage>) -> Response {
    let ticket = Ticket::default();
    let event = |reply| UserEvent::Message(shown, ticket.clone(), reply);
    let state = ask(&shared.proxy, Some(&ticket), event).await;
    shared.message_changes.fetch_add(1, Ordering::SeqCst);
    match state {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

/// Words on the screens, with the theme they're shown in.
fn show_text(shared: &Shared, show: ShowText) -> Shown {
    let theme = find_theme(shared, &show.theme.unwrap_or_else(ThemeId::plain))?;
    let layout = show
        .layout
        .map(|id| layout_routes::find(shared, &id))
        .transpose()?;
    let live = Live::Text {
        text: show.text,
        theme: theme.id.clone(),
        layout: layout.as_ref().map(|layout| layout.id.clone()),
    };
    let items = layout
        .map(|layout| layout.items)
        .or_else(|| theme.items.clone());
    Ok((live, Some(theme), items))
}

/// A cue's slide on the screens, with the theme its words are shown in.
fn show_cue(shared: &Shared, show: ShowCue) -> Shown {
    let slides = cue_slides(shared, &show.cue)?;
    let Some(slide) = usize::try_from(show.slide).ok().and_then(|i| slides.get(i)) else {
        return Err(Box::new(problem(
            ProblemCode::SlideNotFound,
            &format!(
                "the cue has {} slides, counted from 0; see livepresenter library slides",
                slides.len()
            ),
        )));
    };
    let (look, layout) = match slide {
        Slide::Text { theme, items, .. } => {
            let theme = find_theme(shared, theme)?;
            let items = items.clone().or_else(|| theme.items.clone());
            (Some(theme), items)
        }
        Slide::Layout { layout } => (
            Some(find_theme(shared, &ThemeId::plain())?),
            Some(layout_routes::find(shared, layout)?.items),
        ),
        Slide::Page { .. } | Slide::Video { .. } | Slide::Input { .. } => (None, None),
    };
    if let Slide::Video { media } = slide {
        loop_videos(shared, &shared.media.looping(media).unwrap_or_default());
    }
    let from = show
        .from
        .and_then(|place| shared.songs.place_of(place, &show.cue));
    let cue = as_it_stands(shared, from.as_ref(), show.cue);
    if let Some(from) = &from {
        shared.songs.went_up(from, &cue);
    }
    let live = Live::Cue {
        cue,
        index: show.slide,
        slide: slide.clone(),
        from: from.map(Box::new),
    };
    Ok((live, look, layout))
}

/// What is live, when it's a video.
async fn live_video(shared: &Shared) -> Result<(Live, MediaId), Response> {
    let state = ask(&shared.proxy, None, UserEvent::State).await?;
    match &state.live {
        Live::Cue {
            slide: Slide::Video { media },
            ..
        } => {
            let media = media.clone();
            Ok((state.live, media))
        }
        Live::Cue { .. } | Live::Text { .. } | Live::Nothing => Err(problem(
            ProblemCode::NoVideoLive,
            r#"cue a video first: livepresenter live cue '{"kind":"media","media":"<id>"}'"#,
        )),
    }
}

/// Starts the live video. It runs to the end in its own task, so a caller that hangs up while a
/// slow video starts can't leave the status saying it isn't playing.
async fn play(shared: Shared, turn: OwnedMutexGuard<()>) -> Response {
    let task = tokio::spawn(async move {
        let _turn = turn;
        play_now(&shared).await
    });
    task.await.unwrap_or_else(|error| {
        tracing::error!(%error, "starting a video stopped");
        problem(ProblemCode::MediaStoreFailed, "see the engine log")
    })
}

async fn send_dmx(shared: &Shared, send: livepresenter_api::dmx::SendDmx) -> Response {
    if let Err(why) = shared.dmx_out.enqueue(&shared.dmx.get(), send) {
        return problem(ProblemCode::InvalidRequest, &why);
    }
    match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

async fn recall_look(shared: &Shared, look: &livepresenter_api::dmx::RecallLook) -> Response {
    match crate::dmx::look_send(&shared.dmx.get(), look.look.as_str()) {
        Ok(send) => send_dmx(shared, send).await,
        Err(why) => problem(ProblemCode::InvalidRequest, &why),
    }
}

async fn send_midi(shared: &Shared, send: livepresenter_api::midi_send::SendMidi) -> Response {
    let fallback = shared.midi.get().output;
    if let Err(why) = shared.midi_seen.out().enqueue(&send, fallback.as_deref()) {
        return problem(ProblemCode::InvalidRequest, &why);
    }
    match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

async fn play_now(shared: &Shared) -> Response {
    let (live, media) = match live_video(shared).await {
        Ok(live) => live,
        Err(response) => return response,
    };
    let player = Arc::clone(&shared.player);
    let start = starter(shared, &media, true);
    let started = tokio::task::spawn_blocking(move || player.play(&media, start))
        .await
        .unwrap_or_else(|error| {
            Err(media::ImportError::Save(anyhow::anyhow!(
                "starting a video stopped: {error}"
            )))
        });
    match started {
        Ok(session) => run_on::watch(shared, &live, session),
        Err(error) => return import_refused(error),
    }
    playback(shared, Some(true), Rewind::Hold).await
}

/// Starts the live video again from a point in it, in its own task as `play` does.
async fn seek(shared: Shared, turn: OwnedMutexGuard<()>, at_ms: u64) -> Response {
    let task = tokio::spawn(async move {
        let _turn = turn;
        seek_now(&shared, at_ms).await
    });
    task.await.unwrap_or_else(|error| {
        tracing::error!(%error, "moving a video stopped");
        problem(ProblemCode::MediaStoreFailed, "see the engine log")
    })
}

async fn seek_now(shared: &Shared, at_ms: u64) -> Response {
    let (live, media) = match live_video(shared).await {
        Ok(live) => live,
        Err(response) => return response,
    };
    let player = Arc::clone(&shared.player);
    let start = starter(shared, &media, true);
    let at = Duration::from_millis(at_ms);
    let started = tokio::task::spawn_blocking(move || player.seek(&media, at, start))
        .await
        .unwrap_or_else(|error| {
            Err(media::ImportError::Save(anyhow::anyhow!(
                "moving a video stopped: {error}"
            )))
        });
    match started {
        Ok(playing) => {
            run_on::watch(
                shared,
                &live,
                shared.player.on_screen().load(Ordering::Acquire),
            );
            playback(shared, Some(playing), Rewind::To(at_ms)).await
        }
        Err(error) => import_refused(error),
    }
}

/// Starts the video `media` from a point in it, with its sound through the chosen output when
/// `with_sound`. The room goes without the sound while a chosen output isn't connected.
fn starter(shared: &Shared, media: &MediaId, with_sound: bool) -> crate::video::Starter {
    let library = Arc::clone(&shared.media);
    let kept = Arc::clone(&shared.sound);
    let looping = shared.player.looping();
    let bus = Arc::clone(&shared.bus);
    let media = media.clone();
    Arc::new(move |from| {
        let mut stream = library.playback(&media, from)?;
        let sound = stream.sound.take().filter(|_| with_sound);
        stream.sound = sound.map(|sound| Soundtrack {
            outlet: Some(Outlet {
                kept: Arc::clone(&kept),
                video: true,
            }),
            looping: Some(Arc::clone(&looping)),
            bus: Some(Arc::clone(&bus)),
            ..sound
        });
        Ok(stream)
    })
}

async fn pause(shared: &Shared) -> Response {
    if let Err(response) = live_video(shared).await {
        return response;
    }
    shared.player.pause();
    playback(shared, Some(false), Rewind::Hold).await
}

async fn stop(shared: &Shared) -> Response {
    let (live, media) = match live_video(shared).await {
        Ok(live) => live,
        Err(response) => return response,
    };
    shared.player.stop();
    let first = picture(shared, &live).await.unwrap_or(None);
    let start = shared.media.start(&media);
    playback(shared, Some(false), Rewind::ToStart(first, start)).await
}

async fn playback(shared: &Shared, playing: Option<bool>, rewind: Rewind) -> Response {
    let event = |reply| UserEvent::Playback(playing, rewind, reply);
    match ask(&shared.proxy, None, event).await {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

/// The page a live media slide shows, read and decoded off the async workers. A video shows its
/// first frame.
async fn picture(shared: &Shared, live: &Live) -> Result<Option<Picture>, Box<Response>> {
    let (media, page) = match live {
        Live::Cue {
            slide: Slide::Page { media, page, .. },
            ..
        } => (media.clone(), *page),
        Live::Cue {
            slide: Slide::Video { media },
            ..
        } => (media.clone(), 0),
        Live::Cue { .. } | Live::Text { .. } | Live::Nothing => {
            return Ok(match live.background() {
                Some(media) => still(shared, media).await,
                None => None,
            });
        }
    };
    let library = Arc::clone(&shared.media);
    let read = tokio::task::spawn_blocking(move || library.page(&media, page))
        .await
        .map_err(|error| anyhow::anyhow!("reading a media page stopped: {error}"))
        .and_then(|read| read);
    match read {
        Ok(picture) => Ok(Some(picture)),
        Err(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't show a media page");
            Err(Box::new(problem(
                ProblemCode::MediaStoreFailed,
                "the media library couldn't read that page; delete the item and import it again",
            )))
        }
    }
}

/// A background as a still picture. One deleted or unreadable leaves the words on the theme's colour
/// rather than keeping them off the screen.
async fn still(shared: &Shared, media: &MediaId) -> Option<Picture> {
    let library = Arc::clone(&shared.media);
    let media = media.clone();
    let read = tokio::task::spawn_blocking(move || library.behind(&media))
        .await
        .map_err(|error| anyhow::anyhow!("reading a background stopped: {error}"))
        .and_then(|read| read);
    read.inspect_err(|error| {
        tracing::warn!(
            error = format!("{error:#}"),
            "showing the words without their background"
        );
    })
    .ok()
}

/// The layout with its stills read and its shapes drawn, off the async workers.
async fn place(shared: &Shared, items: Items) -> Result<Placed, Box<Response>> {
    let library = Arc::clone(&shared.media);
    tokio::task::spawn_blocking(move || Placed::new(items, |media| library.page(media, 0)))
        .await
        .map_err(|error| {
            tracing::error!(%error, "placing a layout's pictures stopped");
            Box::new(problem(ProblemCode::MediaStoreFailed, "see the engine log"))
        })
}

fn armed(shared: &Shared) -> bool {
    arm_view(shared).armed
}

fn arm_view(shared: &Shared) -> AiArm {
    let mut arm = shared.arm.lock().unwrap_or_else(PoisonError::into_inner);
    let now = Instant::now();
    if arm.as_ref().is_some_and(|open| open.until <= now) {
        *arm = None;
    }
    arm.as_ref().map_or(
        AiArm {
            armed: false,
            seconds_left: 0,
            by: None,
        },
        |open| AiArm {
            armed: true,
            seconds_left: open.until.duration_since(now).as_secs(),
            by: Some(open.by.clone()),
        },
    )
}

async fn arm_status(axum::extract::State(shared): axum::extract::State<Shared>) -> Json<AiArm> {
    Json(arm_view(&shared))
}

async fn arm_open(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    let request: ArmRequest = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    if !(1..=livepresenter_api::auth::AI_ARM_MAX_SECONDS).contains(&request.seconds) {
        return problem(
            ProblemCode::InvalidRequest,
            &format!(
                "seconds must be 1 to {}",
                livepresenter_api::auth::AI_ARM_MAX_SECONDS
            ),
        );
    }
    *shared.arm.lock().unwrap_or_else(PoisonError::into_inner) = Some(Arm {
        until: Instant::now() + Duration::from_secs(u64::from(request.seconds)),
        by: caller.id.clone(),
    });
    tracing::warn!(
        token = caller.id,
        seconds = request.seconds,
        "AI may run the screens"
    );
    Json(arm_view(&shared)).into_response()
}

async fn arm_close(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
) -> Json<AiArm> {
    *shared.arm.lock().unwrap_or_else(PoisonError::into_inner) = None;
    tracing::warn!(token = caller.id, "AI may no longer run the screens");
    Json(arm_view(&shared))
}

async fn me(Extension(caller): Extension<Caller>) -> Json<Me> {
    Json(Me {
        id: caller.id,
        grant: caller.grant,
    })
}

async fn tokens(axum::extract::State(shared): axum::extract::State<Shared>) -> Json<TokenList> {
    Json(shared.tokens.list())
}

async fn token_new(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    let new: NewToken = match object_body(body) {
        Ok(new) => new,
        Err(response) => return *response,
    };
    if new.grant.scopes().is_empty() {
        return problem(
            ProblemCode::InvalidRequest,
            "a token needs at least one scope",
        );
    }
    if new.grant.kind() == TokenKind::Human && caller.grant.kind() != TokenKind::Human {
        tracing::warn!(
            token = caller.id,
            "refused a person's token asked for by a token that isn't a person's"
        );
        return problem(ProblemCode::PeopleOnly, ProblemCode::PeopleOnly.title());
    }
    match shared.tokens.mint(new) {
        Ok(minted) => {
            tracing::warn!(by = caller.id, token = minted.info.id, "minted a token");
            Json::<MintedToken>(minted).into_response()
        }
        Err(MintError::Full) => problem(ProblemCode::InvalidRequest, &MintError::Full.to_string()),
        Err(MintError::Save(error)) => {
            tracing::error!(%error, "couldn't save the token file");
            problem(ProblemCode::TokenStoreFailed, "see the engine log")
        }
    }
}

async fn token_revoke(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
) -> Response {
    let Ok(Path(id)) = id else {
        return problem(ProblemCode::NotFound, "no token has that id");
    };
    let revoked = shared.tokens.revoke(&id);
    if matches!(revoked, Ok(_) | Err(RevokeError::Unsaved(_))) {
        tracing::warn!(by = caller.id, token = id, "revoked a token");
        let mut arm = shared.arm.lock().unwrap_or_else(PoisonError::into_inner);
        if arm.as_ref().is_some_and(|open| open.by == id) {
            *arm = None;
            tracing::warn!(
                token = id,
                "AI may no longer run the screens: the token that let it was revoked"
            );
        }
    }
    match revoked {
        Ok(list) => Json(list).into_response(),
        Err(error @ RevokeError::Local) => problem(ProblemCode::InvalidRequest, &error.to_string()),
        Err(error @ RevokeError::Unknown(_)) => problem(ProblemCode::NotFound, &error.to_string()),
        Err(error @ RevokeError::Unsaved(_)) => {
            tracing::error!(error = format!("{error:#}"), "couldn't save the token file");
            problem(
                ProblemCode::TokenStoreFailed,
                "the token is revoked now, but the token file couldn't be saved, so it comes back when the engine restarts; see the engine log",
            )
        }
    }
}

type FrameAsked = Result<Query<FrameQuery>, QueryRejection>;

async fn audience_frame(
    axum::extract::State(shared): axum::extract::State<Shared>,
    asked: FrameAsked,
) -> Response {
    settled_frame(&shared, Shot::Audience, asked).await
}

async fn stream_frame(
    axum::extract::State(shared): axum::extract::State<Shared>,
    asked: FrameAsked,
) -> Response {
    settled_frame(&shared, Shot::Stream, asked).await
}

/// A screen's frame or, asked `?settled=true`, `still_moving` while it goes from one slide to the
/// next, so a monitor that asks again never keeps a picture holding both.
async fn settled_frame(shared: &Shared, shot: Shot, asked: FrameAsked) -> Response {
    let Ok(Query(FrameQuery { settled, width })) = asked else {
        return problem(
            ProblemCode::InvalidRequest,
            "ask ?settled=true for a screen that has finished moving, ?width= for a smaller picture, or nothing for it as it is",
        );
    };
    match ask(&shared.proxy, None, |r| UserEvent::Frame(shot, width, r)).await {
        Ok(Ok(capture)) if settled && capture.moving() => problem(
            ProblemCode::StillMoving,
            "the screen is still moving to the next slide; ask again",
        ),
        Ok(Ok(capture)) => png_response(capture, "frame capture failed").await,
        Ok(Err(message)) => {
            tracing::error!(error = message, "frame capture failed");
            problem(ProblemCode::FrameFailed, "see the engine log")
        }
        Err(response) => response,
    }
}

async fn frame(shared: &Shared, shot: Shot) -> Response {
    match ask(&shared.proxy, None, |r| UserEvent::Frame(shot, None, r)).await {
        Ok(Ok(capture)) => png_response(capture, "frame capture failed").await,
        Ok(Err(message)) => {
            tracing::error!(error = message, "frame capture failed");
            problem(ProblemCode::FrameFailed, "see the engine log")
        }
        Err(response) => response,
    }
}

/// The capture as a PNG, encoded on a blocking thread.
pub(crate) async fn png_response(capture: crate::render::Capture, failed: &str) -> Response {
    match tokio::task::spawn_blocking(move || capture.png()).await {
        Ok(Ok(png)) => ([(header::CONTENT_TYPE, "image/png")], png).into_response(),
        Ok(Err(error)) => {
            tracing::error!(error = format!("{error:#}"), "{failed}");
            problem(ProblemCode::FrameFailed, "see the engine log")
        }
        Err(error) => {
            tracing::error!(%error, "{failed}");
            problem(ProblemCode::FrameFailed, "see the engine log")
        }
    }
}

async fn ask<T>(
    proxy: &EventLoopProxy<UserEvent>,
    ticket: Option<&Ticket>,
    make: impl FnOnce(oneshot::Sender<T>) -> UserEvent,
) -> Result<T, Response> {
    let (reply_tx, mut reply_rx) = oneshot::channel();
    if proxy.send_event(make(reply_tx)).is_err() {
        return Err(problem(
            ProblemCode::ShuttingDown,
            "the engine stopped taking requests",
        ));
    }
    let answer = match tokio::time::timeout(RENDER_TIMEOUT, &mut reply_rx).await {
        Ok(answer) => answer,
        Err(_) if ticket.is_none_or(Ticket::abandon) => {
            return Err(problem(
                ProblemCode::RendererTimeout,
                "the renderer didn't answer within 5 seconds",
            ));
        }
        Err(_) => reply_rx.await,
    };
    answer.map_err(|_| problem(ProblemCode::ShuttingDown, "the engine dropped the request"))
}

#[cfg(unix)]
fn stop_signal() -> impl Future<Output = ()> {
    use tokio::signal::unix::{SignalKind, signal};
    let terminate = signal(SignalKind::terminate());
    let interrupt = signal(SignalKind::interrupt());
    async move {
        match (terminate, interrupt) {
            (Ok(mut terminate), Ok(mut interrupt)) => {
                tokio::select! {
                    _ = terminate.recv() => {}
                    _ = interrupt.recv() => {}
                }
            }
            (Err(error), _) | (_, Err(error)) => {
                tracing::warn!(%error, "can't listen for stop signals, so stopping the engine won't finish a recording");
                std::future::pending::<()>().await;
            }
        }
    }
}

#[cfg(not(unix))]
fn stop_signal() -> impl Future<Output = ()> {
    async {
        let _ = tokio::signal::ctrl_c().await;
    }
}
