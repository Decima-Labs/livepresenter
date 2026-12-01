use std::sync::Arc;
use std::sync::atomic::{AtomicU8, AtomicU64, Ordering};

use std::time::Instant;

use anyhow::Result;
use livepresenter_api::library::{Slide, TimerId};
use livepresenter_api::messages::ShownMessage;
use livepresenter_api::stage::StageView;
use livepresenter_api::timers::Timer;
use livepresenter_api::{Live, Playback, State, Theme};
use tokio::sync::oneshot;
use winit::application::ApplicationHandler;
use winit::dpi::LogicalSize;
use winit::event::WindowEvent;
use winit::event_loop::ActiveEventLoop;
use winit::window::{Window, WindowId};

use crate::decklink::{Feed, Frame};
use crate::render::{Picture, Renderer};
use crate::timers::{Clocks, Outcome};

#[derive(Debug)]
pub enum UserEvent {
    Show(
        Live,
        Option<Theme>,
        Option<Picture>,
        Ticket,
        oneshot::Sender<State>,
    ),
    State(oneshot::Sender<State>),
    /// Plays or holds the live video.
    Playback(bool, Rewind, oneshot::Sender<State>),
    /// Puts a message over what is live, or takes it down.
    Message(Option<ShownMessage>, Ticket, oneshot::Sender<State>),
    /// Starts, stops or resets a timer on the stage.
    Timer(TimerOp, Ticket, oneshot::Sender<(Outcome, State)>),
    /// A video session's frame and how far into the video it is, in milliseconds.
    VideoFrame(u64, Picture, u64),
    VideoEnded(u64),
    /// Captures the audience screen, or the stage screen showing the view given.
    Frame(Option<StageView>, oneshot::Sender<Result<Vec<u8>, String>>),
    /// A DeckLink output started or changed size and wants a frame now.
    DeckLinkStarted,
    Shutdown,
    Fail(anyhow::Error),
}

#[derive(Debug)]
pub enum TimerOp {
    Start(Timer),
    Stop(TimerId),
    Reset(TimerId),
}

/// Whether playback goes back to the start of the video, showing its first frame when it could
/// be read.
#[derive(Debug)]
pub enum Rewind {
    Hold,
    ToStart(Option<Picture>),
}

#[derive(Debug, Clone, Default)]
pub struct Ticket(Arc<AtomicU8>);

const WAITING: u8 = 0;
const TAKEN: u8 = 1;
const ABANDONED: u8 = 2;

impl Ticket {
    pub fn take(&self) -> bool {
        self.settle(TAKEN)
    }

    pub fn abandon(&self) -> bool {
        self.settle(ABANDONED)
    }

    fn settle(&self, to: u8) -> bool {
        self.0
            .compare_exchange(WAITING, to, Ordering::AcqRel, Ordering::Acquire)
            .is_ok()
    }
}

#[derive(Debug)]
pub struct App {
    ready: Option<oneshot::Sender<()>>,
    audience_window: bool,
    screen: Option<Screen>,
    state: State,
    clocks: Clocks,
    failure: Option<anyhow::Error>,
    video: Arc<AtomicU64>,
    decklink: Arc<Feed>,
}

#[derive(Debug)]
struct Screen {
    window: Option<Arc<Window>>,
    renderer: Renderer,
}

impl App {
    pub fn new(
        ready: oneshot::Sender<()>,
        audience_window: bool,
        video: Arc<AtomicU64>,
        decklink: Arc<Feed>,
    ) -> Self {
        Self {
            ready: Some(ready),
            audience_window,
            screen: None,
            state: State::default(),
            clocks: Clocks::default(),
            failure: None,
            video,
            decklink,
        }
    }

    pub fn into_result(self) -> Result<()> {
        self.failure.map_or(Ok(()), Err)
    }

    fn open_screen(&mut self, event_loop: &ActiveEventLoop) -> Result<()> {
        let window = if self.audience_window {
            let attributes = Window::default_attributes()
                .with_title(format!("{} · Audience", livepresenter_api::PRODUCT_NAME))
                .with_inner_size(LogicalSize::new(1280.0, 720.0));
            Some(Arc::new(event_loop.create_window(attributes)?))
        } else {
            None
        };
        let renderer = pollster::block_on(Renderer::new(window.clone()))?;
        self.screen = Some(Screen { window, renderer });
        Ok(())
    }

    fn apply(&mut self, live: Live, look: Option<&Theme>, picture: Option<&Picture>) {
        let video = matches!(
            live,
            Live::Cue {
                slide: Slide::Video { .. },
                ..
            }
        );
        self.state.video = video.then(Playback::default);
        self.state.live = live;
        if let Some(screen) = &mut self.screen {
            screen.renderer.set_live(&self.state.live, look, picture);
            screen.redraw(&self.decklink);
        }
    }

    fn set_message(&mut self, shown: Option<ShownMessage>) {
        self.state.message = shown;
        if let Some(screen) = &mut self.screen {
            let text = self.state.message.as_ref().map(|shown| shown.text.as_str());
            screen.renderer.set_message(text);
            screen.redraw(&self.decklink);
        }
    }

    fn show_picture(&mut self, picture: &Picture) {
        if let Some(screen) = &mut self.screen {
            screen.renderer.show_picture(picture);
            screen.redraw(&self.decklink);
        }
    }

    /// The state with each started timer read now.
    fn snapshot(&self) -> State {
        State {
            timers: self
                .clocks
                .readings(Instant::now(), &jiff::ZonedDateTime::now()),
            ..self.state.clone()
        }
    }

    fn on_screen(&self, session: u64) -> bool {
        self.state.video.is_some() && self.video.load(Ordering::Acquire) == session
    }
}

impl Screen {
    /// Draws the change in the window, if there is one, and on the DeckLink output, if one runs.
    fn redraw(&mut self, decklink: &Feed) {
        if let Some(window) = &self.window {
            window.request_redraw();
        }
        let Some((width, height)) = decklink.size() else {
            return;
        };
        match self.renderer.capture_bgra(width, height) {
            Ok(bgra) => decklink.send(Frame {
                bgra,
                width,
                height,
            }),
            Err(error) => tracing::warn!(%error, "couldn't draw a frame for DeckLink"),
        }
    }
}

impl ApplicationHandler<UserEvent> for App {
    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.screen.is_some() {
            return;
        }
        if let Err(error) = self.open_screen(event_loop) {
            tracing::error!(%error, "couldn't open the audience screen");
            self.failure = Some(error);
            event_loop.exit();
            return;
        }
        tracing::info!(window = self.audience_window, "audience screen ready");
        if let Some(screen) = &mut self.screen {
            screen.redraw(&self.decklink);
        }
        if let Some(ready) = self.ready.take() {
            let _ = ready.send(());
        }
    }

    fn window_event(&mut self, event_loop: &ActiveEventLoop, _: WindowId, event: WindowEvent) {
        let Some(screen) = &mut self.screen else {
            return;
        };
        match event {
            WindowEvent::CloseRequested => event_loop.exit(),
            WindowEvent::Resized(size) => {
                screen.renderer.resize(size.width, size.height);
                if let Some(window) = &screen.window {
                    window.request_redraw();
                }
            }
            WindowEvent::RedrawRequested => {
                if let Err(error) = screen.renderer.present() {
                    tracing::warn!(%error, "couldn't present a frame");
                }
            }
            _ => {}
        }
    }

    fn user_event(&mut self, event_loop: &ActiveEventLoop, event: UserEvent) {
        match event {
            UserEvent::Show(live, look, picture, ticket, reply) => {
                if ticket.take() {
                    self.apply(live, look.as_ref(), picture.as_ref());
                    let _ = reply.send(self.snapshot());
                } else {
                    tracing::warn!("skipped a command its caller had already given up on");
                }
            }
            UserEvent::Message(shown, ticket, reply) => {
                if ticket.take() {
                    self.set_message(shown);
                    let _ = reply.send(self.snapshot());
                }
            }
            UserEvent::Timer(op, ticket, reply) => {
                if ticket.take() {
                    let now = Instant::now();
                    let outcome = match op {
                        TimerOp::Start(timer) => {
                            self.clocks.start(timer, now);
                            Outcome::Done
                        }
                        TimerOp::Stop(id) => self.clocks.stop(&id, now),
                        TimerOp::Reset(id) => self.clocks.reset(&id),
                    };
                    let _ = reply.send((outcome, self.snapshot()));
                }
            }
            UserEvent::State(reply) => {
                let _ = reply.send(self.snapshot());
            }
            UserEvent::Playback(playing, rewind, reply) => {
                if let Some(video) = &mut self.state.video {
                    video.playing = playing;
                    if let Rewind::ToStart(first) = rewind {
                        video.position_ms = 0;
                        if let Some(first) = &first {
                            self.show_picture(first);
                        }
                    }
                }
                let _ = reply.send(self.snapshot());
            }
            UserEvent::VideoFrame(session, picture, position_ms) => {
                if self.on_screen(session) {
                    if let Some(video) = &mut self.state.video {
                        video.position_ms = position_ms;
                    }
                    self.show_picture(&picture);
                }
            }
            UserEvent::VideoEnded(session) => {
                if self.on_screen(session)
                    && let Some(video) = &mut self.state.video
                {
                    video.playing = false;
                }
            }
            UserEvent::Frame(stage, reply) => {
                let frame = match &mut self.screen {
                    Some(screen) => screen
                        .renderer
                        .capture_png(stage.as_ref())
                        .map_err(|e| format!("{e:#}")),
                    None => Err("the audience screen isn't open".to_owned()),
                };
                let _ = reply.send(frame);
            }
            UserEvent::DeckLinkStarted => {
                if let Some(screen) = &mut self.screen {
                    screen.redraw(&self.decklink);
                }
            }
            UserEvent::Shutdown => event_loop.exit(),
            UserEvent::Fail(error) => {
                self.failure = Some(error);
                event_loop.exit();
            }
        }
    }
}
