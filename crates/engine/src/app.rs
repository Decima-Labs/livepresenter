use std::sync::Arc;

use anyhow::Result;
use livepresenter_api::{Command, Live, State};
use tokio::sync::oneshot;
use winit::application::ApplicationHandler;
use winit::dpi::LogicalSize;
use winit::event::WindowEvent;
use winit::event_loop::ActiveEventLoop;
use winit::window::{Window, WindowId};

use crate::render::Renderer;

#[derive(Debug)]
pub enum UserEvent {
    Command(Command, oneshot::Sender<State>),
    State(oneshot::Sender<State>),
    Frame(oneshot::Sender<Result<Vec<u8>, String>>),
    Shutdown,
}

#[derive(Debug)]
pub struct App {
    ready: Option<oneshot::Sender<()>>,
    screen: Option<Screen>,
    state: State,
    failure: Option<anyhow::Error>,
}

#[derive(Debug)]
struct Screen {
    window: Arc<Window>,
    renderer: Renderer,
}

impl App {
    pub fn new(ready: oneshot::Sender<()>) -> Self {
        Self {
            ready: Some(ready),
            screen: None,
            state: State::default(),
            failure: None,
        }
    }

    pub fn into_result(self) -> Result<()> {
        self.failure.map_or(Ok(()), Err)
    }

    fn open_screen(&mut self, event_loop: &ActiveEventLoop) -> Result<()> {
        let attributes = Window::default_attributes()
            .with_title(format!("{} · Audience", livepresenter_api::PRODUCT_NAME))
            .with_inner_size(LogicalSize::new(1280.0, 720.0));
        let window = Arc::new(event_loop.create_window(attributes)?);
        let renderer = pollster::block_on(Renderer::new(Arc::clone(&window), &self.state.live))?;
        self.screen = Some(Screen { window, renderer });
        Ok(())
    }

    fn apply(&mut self, command: Command) {
        self.state.live = match command {
            Command::ShowText { text } => Live::Text { text },
            Command::Clear => Live::Nothing,
        };
        if let Some(screen) = &mut self.screen {
            screen.renderer.set_live(&self.state.live);
            screen.window.request_redraw();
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
        tracing::info!("audience screen ready");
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
                screen.window.request_redraw();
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
            UserEvent::Command(command, reply) => {
                self.apply(command);
                let _ = reply.send(self.state.clone());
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
        }
    }
}
