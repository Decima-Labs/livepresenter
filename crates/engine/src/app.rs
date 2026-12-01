use std::sync::Arc;
use std::sync::atomic::{AtomicU8, Ordering};

use anyhow::Result;
use livepresenter_api::{Clear, Command, Live, LiveCmd, ShowText, State, Theme};
use tokio::sync::oneshot;
use winit::application::ApplicationHandler;
use winit::dpi::LogicalSize;
use winit::event::WindowEvent;
use winit::event_loop::ActiveEventLoop;
use winit::window::{Window, WindowId};

use crate::render::Renderer;

#[derive(Debug)]
pub enum UserEvent {
    Command(Command, Option<Theme>, Ticket, oneshot::Sender<State>),
    State(oneshot::Sender<State>),
    Frame(oneshot::Sender<Result<Vec<u8>, String>>),
    Shutdown,
    Fail(anyhow::Error),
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
    failure: Option<anyhow::Error>,
}

#[derive(Debug)]
struct Screen {
    window: Option<Arc<Window>>,
    renderer: Renderer,
}

impl App {
    pub fn new(ready: oneshot::Sender<()>, audience_window: bool) -> Self {
        Self {
            ready: Some(ready),
            audience_window,
            screen: None,
            state: State::default(),
            failure: None,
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

    fn apply(&mut self, command: Command, look: Option<Theme>) {
        let look = match command {
            Command::Live(LiveCmd::ShowText(ShowText { text, .. })) => look.inspect(|theme| {
                self.state.live = Live::Text {
                    text,
                    theme: theme.id.clone(),
                };
            }),
            Command::Live(LiveCmd::Clear(Clear {})) => {
                self.state.live = Live::Nothing;
                None
            }
        };
        if let Some(screen) = &mut self.screen {
            screen.renderer.set_live(&self.state.live, look.as_ref());
            if let Some(window) = &screen.window {
                window.request_redraw();
            }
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
            UserEvent::Command(command, look, ticket, reply) => {
                if ticket.take() {
                    self.apply(command, look);
                    let _ = reply.send(self.state.clone());
                } else {
                    tracing::warn!("skipped a command its caller had already given up on");
                }
            }
            UserEvent::State(reply) => {
                let _ = reply.send(self.state.clone());
            }
            UserEvent::Frame(reply) => {
                let frame = match &mut self.screen {
                    Some(screen) => screen.renderer.capture_png().map_err(|e| format!("{e:#}")),
                    None => Err("the audience screen isn't open".to_owned()),
                };
                let _ = reply.send(frame);
            }
            UserEvent::Shutdown => event_loop.exit(),
            UserEvent::Fail(error) => {
                self.failure = Some(error);
                event_loop.exit();
            }
        }
    }
}
