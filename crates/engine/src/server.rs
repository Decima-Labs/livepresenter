use std::net::{Ipv4Addr, SocketAddr};
use std::path::PathBuf;
use std::sync::Arc;
use std::thread::JoinHandle;
use std::time::Duration;

use anyhow::{Context, Result};
use axum::Json;
use axum::Router;
use axum::extract::rejection::JsonRejection;
use axum::extract::{DefaultBodyLimit, Request};
use axum::http::{HeaderMap, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use livepresenter_api::{Command, Health, Kind, Problem, ProblemCode, State, routes};
use tokio::sync::oneshot;
use winit::event_loop::EventLoopProxy;

use crate::app::{Ticket, UserEvent};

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
    openapi: Arc<str>,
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
        openapi: livepresenter_api::openapi::document().to_string().into(),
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
    tokio::spawn(async move {
        stop.await;
        tracing::info!("stop signal received; shutting down");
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

    let mut router = Router::new()
        .route(routes::HEALTH, get(health))
        .route(routes::LIVE, get(state))
        .route(routes::COMMANDS, post(command))
        .route(routes::AUDIENCE_FRAME, get(audience_frame))
        .route(routes::OPENAPI, get(openapi));
    for kind in Kind::all() {
        router = router.route(
            kind.operation().path,
            post(move |shared, body| operation(kind, shared, body)),
        );
    }
    let router = router
        .fallback(|| async { problem(ProblemCode::NotFound, "no route has this path") })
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
    if let Some(code) = refusal(&shared, headers, &path) {
        tracing::warn!(path, code = <&str>::from(code), "refused a request");
        return problem(code, code.title());
    }
    next.run(request).await
}

fn refusal(shared: &Shared, headers: &HeaderMap, path: &str) -> Option<ProblemCode> {
    let host = headers.get(header::HOST).and_then(|h| h.to_str().ok());
    if !host.is_some_and(|host| shared.allowed_hosts.iter().any(|allowed| allowed == host)) {
        return Some(ProblemCode::ForeignHost);
    }
    if headers.contains_key(header::ORIGIN) {
        return Some(ProblemCode::BrowserRequest);
    }
    if path == routes::HEALTH {
        return None;
    }
    let presented = headers
        .get(header::AUTHORIZATION)
        .map(axum::http::HeaderValue::as_bytes)
        .unwrap_or_default();
    if !constant_time_eq(presented, shared.authorization.as_bytes()) {
        return Some(ProblemCode::Unauthorized);
    }
    None
}

fn constant_time_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0_u8, |acc, (x, y)| acc | (x ^ y)) == 0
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

fn rejected(rejection: &JsonRejection) -> Response {
    let code = match rejection.status() {
        StatusCode::UNSUPPORTED_MEDIA_TYPE => ProblemCode::UnsupportedMediaType,
        StatusCode::PAYLOAD_TOO_LARGE => ProblemCode::BodyTooLarge,
        _ => ProblemCode::InvalidRequest,
    };
    problem(code, &rejection.body_text())
}

async fn health() -> Json<Health> {
    Json(Health {
        product: livepresenter_api::PRODUCT_NAME.to_owned(),
        api_version: livepresenter_api::API_VERSION,
    })
}

async fn state(axum::extract::State(shared): axum::extract::State<Shared>) -> Response {
    match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => Json::<State>(state).into_response(),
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
    body: Result<Json<serde_json::Value>, JsonRejection>,
) -> Response {
    match body.map_err(|rejection| rejected(&rejection)) {
        Ok(Json(body)) => match kind.parse(body) {
            Ok(command) => run(shared, command).await,
            Err(error) => problem(ProblemCode::InvalidRequest, &error.to_string()),
        },
        Err(response) => response,
    }
}

async fn command(
    shared: axum::extract::State<Shared>,
    body: Result<Json<Command>, JsonRejection>,
) -> Response {
    match body {
        Ok(Json(command)) => run(shared, command).await,
        Err(rejection) => rejected(&rejection),
    }
}

async fn run(
    axum::extract::State(shared): axum::extract::State<Shared>,
    command: Command,
) -> Response {
    tracing::info!(command = command.kind().operation().id, "command received");
    let ticket = Ticket::default();
    let event = |reply| UserEvent::Command(command, ticket.clone(), reply);
    match ask(&shared.proxy, Some(&ticket), event).await {
        Ok(state) => Json::<State>(state).into_response(),
        Err(response) => response,
    }
}

async fn audience_frame(axum::extract::State(shared): axum::extract::State<Shared>) -> Response {
    match ask(&shared.proxy, None, UserEvent::Frame).await {
        Ok(Ok(png)) => ([(header::CONTENT_TYPE, "image/png")], png).into_response(),
        Ok(Err(message)) => {
            tracing::error!(error = message, "frame capture failed");
            problem(ProblemCode::FrameFailed, "see the engine log")
        }
        Err(response) => response,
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
                tracing::warn!(%error, "can't listen for stop signals; close the window to stop the engine");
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
