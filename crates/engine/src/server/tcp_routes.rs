use std::net::{Ipv4Addr, SocketAddr};
use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::tcp::{CONNECTIONS_MAX, DEFAULT_PORT, LINE_MAX_BYTES, TcpOn, TcpStatus};
use livepresenter_api::{ProblemCode, Scope, routes};
use serde::{Deserialize, Serialize};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::oneshot;

use super::{Access, Door, Shared, guarded, object_body, problem};
use crate::tokens::Caller;

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kept {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    port: Option<u16>,
}

#[derive(Debug)]
pub(super) struct Open {
    port: u16,
    _stop: oneshot::Sender<()>,
}

type BodyJson = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct Line {
    method: String,
    path: String,
    #[serde(default)]
    token: Option<String>,
    #[serde(default)]
    body: Option<serde_json::Value>,
}

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::TCP,
        guarded(Access::Scope(Scope::Admin), get(status)).merge(guarded(
            Access::Person(Scope::Admin),
            axum::routing::post(turn_on).delete(turn_off),
        )),
    )
}

async fn status(State(shared): State<Shared>) -> Json<TcpStatus> {
    Json(described(&shared).await)
}

async fn described(shared: &Shared) -> TcpStatus {
    match shared.tcp_open.lock().await.as_ref() {
        Some(open) => TcpStatus::On {
            port: open.port,
            address: format!("127.0.0.1:{}", open.port),
        },
        None => TcpStatus::Off,
    }
}

async fn turn_on(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
    body: BodyJson,
) -> Response {
    if door != Door::Local {
        return problem(
            ProblemCode::FarDevice,
            "only a person on this Mac can open or close the TCP control API",
        );
    }
    let on = match object_body::<TcpOn>(body) {
        Ok(on) => on,
        Err(response) => return *response,
    };
    let port = on.port.unwrap_or(DEFAULT_PORT);
    if port == 0 {
        return problem(ProblemCode::InvalidRequest, "the port must be 1 to 65535");
    }
    if shared
        .tcp_open
        .lock()
        .await
        .as_ref()
        .is_some_and(|open| open.port == port)
    {
        return Json(described(&shared).await).into_response();
    }
    if let Err(response) = open_on(&shared, port).await {
        return response;
    }
    if let Err(error) = shared.tcp.set(Kept { port: Some(port) }) {
        tracing::error!(
            error = format!("{error:#}"),
            "couldn't keep the TCP API open"
        );
        return problem(ProblemCode::SettingsStoreFailed, "see the engine log");
    }
    tracing::info!(by = caller.id, port, "opened the TCP control API");
    Json(described(&shared).await).into_response()
}

async fn turn_off(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
) -> Response {
    if door != Door::Local {
        return problem(
            ProblemCode::FarDevice,
            "only a person on this Mac can open or close the TCP control API",
        );
    }
    *shared.tcp_open.lock().await = None;
    if let Err(error) = shared.tcp.set(Kept { port: None }) {
        tracing::error!(
            error = format!("{error:#}"),
            "couldn't keep the TCP API closed"
        );
        return problem(ProblemCode::SettingsStoreFailed, "see the engine log");
    }
    tracing::info!(by = caller.id, "closed the TCP control API");
    Json(TcpStatus::Off).into_response()
}

pub(super) async fn open_kept(shared: &Shared) {
    let Some(port) = shared.tcp.get().port else {
        return;
    };
    if port != 0 && open_on(shared, port).await.is_ok() {
        return;
    }
    let _ = shared.tcp.set(Kept::default());
    tracing::error!(
        port,
        "the TCP control API couldn't listen, so it stays off until a person turns it on again"
    );
}

async fn open_on(shared: &Shared, port: u16) -> Result<(), Response> {
    let listener = TcpListener::bind(SocketAddr::from((Ipv4Addr::LOCALHOST, port)))
        .await
        .map_err(|_| problem(ProblemCode::InvalidRequest, "that TCP port is taken"))?;
    let (stop, mut stopped) = oneshot::channel();
    let shared_loop = shared.clone();
    let live = Arc::new(AtomicUsize::new(0));
    tokio::spawn(async move {
        loop {
            tokio::select! {
                _ = &mut stopped => break,
                accepted = listener.accept() => {
                    let Ok((stream, peer)) = accepted else { continue };
                    let taken = live.fetch_add(1, Ordering::Relaxed);
                    if taken >= CONNECTIONS_MAX {
                        live.fetch_sub(1, Ordering::Relaxed);
                        drop(stream);
                        continue;
                    }
                    let shared = shared_loop.clone();
                    let live = Arc::clone(&live);
                    tokio::spawn(async move {
                        serve_one(shared, stream, peer).await;
                        live.fetch_sub(1, Ordering::Relaxed);
                    });
                }
            }
        }
    });
    *shared.tcp_open.lock().await = Some(Open { port, _stop: stop });
    Ok(())
}

async fn serve_one(shared: Shared, stream: TcpStream, peer: SocketAddr) {
    let (mut reader, mut writer) = stream.into_split();
    let mut buf = Vec::new();
    loop {
        match read_line(&mut reader, &mut buf).await {
            Ok(0) | Err(_) => break,
            Ok(_) if buf.len() > LINE_MAX_BYTES => {
                let _ = writer
                    .write_all(b"{\"status\":413,\"body\":{\"detail\":\"the line is too long\"}}\n")
                    .await;
                break;
            }
            Ok(_) => {
                let reply = handle(&shared, peer, &buf).await;
                if writer.write_all(reply.as_bytes()).await.is_err() {
                    break;
                }
                if writer.write_all(b"\n").await.is_err() {
                    break;
                }
            }
        }
    }
}

async fn read_line(
    reader: &mut tokio::net::tcp::OwnedReadHalf,
    buf: &mut Vec<u8>,
) -> std::io::Result<usize> {
    buf.clear();
    let mut byte = [0_u8; 1];
    loop {
        let n = reader.read(&mut byte).await?;
        if n == 0 {
            return Ok(buf.len());
        }
        let [got] = byte;
        buf.push(got);
        if got == b'\n' || buf.len() > LINE_MAX_BYTES {
            return Ok(buf.len());
        }
    }
}

async fn handle(shared: &Shared, peer: SocketAddr, line: &[u8]) -> String {
    let parsed: Line = match serde_json::from_slice(line) {
        Ok(parsed) => parsed,
        Err(_) => {
            return "{\"status\":400,\"body\":{\"detail\":\"the line isn't a JSON object with method and path\"}}".into();
        }
    };
    if !parsed.path.starts_with('/') {
        return "{\"status\":400,\"body\":{\"detail\":\"the path must start with /\"}}".into();
    }
    let _ = peer;
    let port = shared.api_port;
    let method = parsed.method.clone();
    let path = parsed.path.clone();
    let token = parsed.token.clone();
    let body = parsed.body.clone();
    tokio::task::spawn_blocking(move || forward(port, &method, &path, token, body))
        .await
        .unwrap_or_else(|_| "{\"status\":500,\"body\":{\"detail\":\"the request failed\"}}".into())
}

fn forward(
    port: u16,
    method: &str,
    path: &str,
    token: Option<String>,
    body: Option<serde_json::Value>,
) -> String {
    let url = format!("http://127.0.0.1:{port}{path}");
    let mut request = ureq::http::Request::builder()
        .method(method)
        .uri(&url)
        .header("Host", format!("127.0.0.1:{port}"));
    if let Some(token) = token {
        request = request.header("Authorization", format!("Bearer {token}"));
    }
    if body.is_some() {
        request = request.header("Content-Type", "application/json");
    }
    let payload = body.map_or_default(|body| body.to_string());
    let built = request.body(payload);
    let Ok(built) = built else {
        return "{\"status\":400,\"body\":{\"detail\":\"that request isn't valid\"}}".into();
    };
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .timeout_global(Some(Duration::from_secs(10)))
        .http_status_as_error(false)
        .proxy(None)
        .build()
        .into();
    match agent.run(built) {
        Ok(mut response) => {
            let status = response.status().as_u16();
            let text = response
                .body_mut()
                .read_to_string()
                .unwrap_or_else(|_| String::new());
            let body = if text.starts_with('{') || text.starts_with('[') {
                text
            } else {
                serde_json::to_string(&text).unwrap_or_else(|_| "null".into())
            };
            format!("{{\"status\":{status},\"body\":{body}}}")
        }
        Err(_) => "{\"status\":502,\"body\":{\"detail\":\"the engine didn't answer\"}}".into(),
    }
}
