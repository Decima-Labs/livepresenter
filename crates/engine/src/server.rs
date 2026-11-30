use std::net::{Ipv4Addr, SocketAddr};
use std::path::PathBuf;
use std::sync::Arc;
use std::thread::JoinHandle;
use std::time::Duration;

use anyhow::{Context, Result};
use axum::Json;
use axum::Router;
use axum::extract::{DefaultBodyLimit, Request};
use axum::http::{HeaderMap, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use livepresenter_api::{Command, ErrorBody, Health, State, routes};
use tokio::sync::oneshot;
use winit::event_loop::EventLoopProxy;

use crate::app::UserEvent;

const BODY_LIMIT_BYTES: usize = 64 * 1024;
const RENDER_TIMEOUT: Duration = Duration::from_secs(5);

#[derive(Debug)]
pub struct Config {
    pub port: u16,
    pub token: String,
    pub engine_file: PathBuf,
}

#[derive(Debug)]
pub struct Server {
    shutdown: Option<oneshot::Sender<()>>,
    thread: Option<JoinHandle<()>>,
}

impl Server {
    pub fn stop(mut self) {
        if let Some(shutdown) = self.shutdown.take() {
            let _ = shutdown.send(());
        }
        if let Some(thread) = self.thread.take()
            && thread.join().is_err()
        {
            tracing::error!("the API server thread panicked");
        }
    }
}

#[derive(Debug, Clone)]
struct Shared {
    proxy: EventLoopProxy<UserEvent>,
    authorization: Arc<str>,
    allowed_hosts: Arc<[String]>,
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
    let listener = runtime
        .block_on(tokio::net::TcpListener::bind(SocketAddr::from((
            Ipv4Addr::LOCALHOST,
            config.port,
        ))))
        .with_context(|| format!("listening on 127.0.0.1:{}", config.port))?;
    let port = listener
        .local_addr()
        .context("reading the API port")?
        .port();
    let shared = Shared {
        proxy: proxy.clone(),
        authorization: format!("Bearer {}", config.token).into(),
        allowed_hosts: [format!("127.0.0.1:{port}"), format!("localhost:{port}")].into(),
    };
    let (shutdown_tx, shutdown_rx) = oneshot::channel::<()>();
    let thread = std::thread::Builder::new()
        .name("api".into())
        .spawn(move || {
            runtime.block_on(serve(
                listener,
                shared,
                config.engine_file,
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
    })
}

async fn serve(
    listener: tokio::net::TcpListener,
    shared: Shared,
    engine_file: PathBuf,
    port: u16,
    ready: oneshot::Receiver<()>,
    shutdown: oneshot::Receiver<()>,
    proxy: EventLoopProxy<UserEvent>,
) {
    if ready.await.is_err() {
        tracing::error!("the renderer never became ready; the API stays closed");
        return;
    }
    let engine = livepresenter_api::EngineFile {
        port,
        pid: std::process::id(),
    };
    let written = serde_json::to_vec(&engine)
        .map_err(anyhow::Error::from)
        .and_then(|bytes| crate::home::write_private(&engine_file, &bytes));
    if let Err(error) = written {
        tracing::error!(%error, "couldn't write the engine file; the API stays closed");
        let _ = proxy.send_event(UserEvent::Shutdown);
        return;
    }
    tracing::info!(port, "API listening on 127.0.0.1");

    let signal_proxy = proxy.clone();
    tokio::spawn(async move {
        stop_signal().await;
        tracing::info!("stop signal received; shutting down");
        let _ = signal_proxy.send_event(UserEvent::Shutdown);
    });

    let router = Router::new()
        .route(routes::HEALTH, get(health))
        .route(routes::STATE, get(state))
        .route(routes::COMMANDS, post(command))
        .route(routes::AUDIENCE_FRAME, get(audience_frame))
        .layer(DefaultBodyLimit::max(BODY_LIMIT_BYTES))
        .layer(axum::middleware::from_fn_with_state(shared.clone(), guard))
        .with_state(shared);
    let served = axum::serve(listener, router)
        .with_graceful_shutdown(async {
            let _ = shutdown.await;
        })
        .await;
    if let Err(error) = served {
        tracing::error!(%error, "the API server stopped");
    }
}

async fn guard(
    axum::extract::State(shared): axum::extract::State<Shared>,
    request: Request,
    next: Next,
) -> Response {
    let headers = request.headers();
    let path = request.uri().path().to_owned();
    if let Some(refusal) = refusal(&shared, headers, &path) {
        tracing::warn!(
            path,
            status = refusal.0.as_u16(),
            reason = refusal.1,
            "refused a request"
        );
        return error(refusal.0, refusal.1);
    }
    next.run(request).await
}

fn refusal(shared: &Shared, headers: &HeaderMap, path: &str) -> Option<(StatusCode, &'static str)> {
    let host = headers.get(header::HOST).and_then(|h| h.to_str().ok());
    if !host.is_some_and(|host| shared.allowed_hosts.iter().any(|allowed| allowed == host)) {
        return Some((
            StatusCode::FORBIDDEN,
            "the Host header must be this engine's own loopback address",
        ));
    }
    if headers.contains_key(header::ORIGIN) {
        return Some((StatusCode::FORBIDDEN, "browser requests are not accepted"));
    }
    if path == routes::HEALTH {
        return None;
    }
    let presented = headers
        .get(header::AUTHORIZATION)
        .map(axum::http::HeaderValue::as_bytes)
        .unwrap_or_default();
    if !constant_time_eq(presented, shared.authorization.as_bytes()) {
        return Some((
            StatusCode::UNAUTHORIZED,
            "a valid bearer token from the home folder is required",
        ));
    }
    None
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0_u8, |acc, (x, y)| acc | (x ^ y)) == 0
}

fn error(status: StatusCode, message: &str) -> Response {
    (
        status,
        Json(ErrorBody {
            error: message.to_owned(),
        }),
    )
        .into_response()
}

async fn health() -> Json<Health> {
    Json(Health {
        product: livepresenter_api::PRODUCT_NAME.to_owned(),
        api_version: livepresenter_api::API_VERSION,
    })
}

async fn state(axum::extract::State(shared): axum::extract::State<Shared>) -> Response {
    match ask(&shared.proxy, UserEvent::State).await {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

async fn command(
    axum::extract::State(shared): axum::extract::State<Shared>,
    Json(command): Json<Command>,
) -> Response {
    tracing::info!(command = command_name(&command), "command received");
    match ask(&shared.proxy, |reply| UserEvent::Command(command, reply)).await {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

async fn audience_frame(axum::extract::State(shared): axum::extract::State<Shared>) -> Response {
    match ask(&shared.proxy, UserEvent::Frame).await {
        Ok(Ok(png)) => ([(header::CONTENT_TYPE, "image/png")], png).into_response(),
        Ok(Err(message)) => {
            tracing::error!(error = message, "frame capture failed");
            error(
                StatusCode::INTERNAL_SERVER_ERROR,
                "the frame couldn't be captured",
            )
        }
        Err(response) => response,
    }
}

fn command_name(command: &Command) -> &'static str {
    match command {
        Command::ShowText { .. } => "show_text",
        Command::Clear => "clear",
    }
}

async fn ask<T>(
    proxy: &EventLoopProxy<UserEvent>,
    make: impl FnOnce(oneshot::Sender<T>) -> UserEvent,
) -> Result<T, Response> {
    let (reply_tx, reply_rx) = oneshot::channel();
    if proxy.send_event(make(reply_tx)).is_err() {
        return Err(error(
            StatusCode::SERVICE_UNAVAILABLE,
            "the engine is shutting down",
        ));
    }
    match tokio::time::timeout(RENDER_TIMEOUT, reply_rx).await {
        Ok(Ok(value)) => Ok(value),
        Ok(Err(_)) => Err(error(
            StatusCode::SERVICE_UNAVAILABLE,
            "the engine dropped the request",
        )),
        Err(_) => Err(error(
            StatusCode::GATEWAY_TIMEOUT,
            "the renderer didn't answer in time",
        )),
    }
}

#[cfg(unix)]
async fn stop_signal() {
    use tokio::signal::unix::{SignalKind, signal};
    match signal(SignalKind::terminate()) {
        Ok(mut terminate) => {
            tokio::select! {
                _ = tokio::signal::ctrl_c() => {}
                _ = terminate.recv() => {}
            }
        }
        Err(error) => {
            tracing::warn!(%error, "can't listen for SIGTERM; only Ctrl-C stops the engine cleanly");
            let _ = tokio::signal::ctrl_c().await;
        }
    }
}

#[cfg(not(unix))]
async fn stop_signal() {
    let _ = tokio::signal::ctrl_c().await;
}
