//! The phone remote: its switch on this Mac's API, and its own small listener on the church's
//! network, so no token-bearing route is ever on the network.

use std::net::{Ipv4Addr, SocketAddr};
use std::sync::{Arc, OnceLock};

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use livepresenter_api::remote::{
    DEFAULT_PORT, PASSWORD_MAX_CHARS, PASSWORD_MIN_CHARS, RemoteOn, RemoteStatus,
};
use livepresenter_api::{ProblemCode, Scope, routes};
use tokio::net::TcpListener;
use tokio::sync::oneshot;

use super::{Access, Shared, guarded, object_body, problem};
use crate::tokens::Caller;

#[derive(Debug)]
pub(super) struct Lan {
    port: u16,
    stop: oneshot::Sender<()>,
}

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::REMOTE,
        guarded(Access::Scope(Scope::Admin), get(status)).merge(guarded(
            Access::Person(Scope::Admin),
            post(turn_on).delete(turn_off),
        )),
    )
}

/// Opens the page to phones again after a restart, when the remote was left on.
pub(super) async fn open_kept(shared: &Shared) {
    let Some(port) = shared.remote.port() else {
        return;
    };
    if let Ok(listener) = bind(port).await {
        *shared.lan.lock().await = Some(start(listener, port));
    } else {
        tracing::error!(
            port,
            "another program holds the phone remote's port; phones can't reach the screens until it is turned on again"
        );
    }
}

async fn status(State(shared): State<Shared>) -> Json<RemoteStatus> {
    Json(described(&shared).await)
}

async fn described(shared: &Shared) -> RemoteStatus {
    let Some(port) = shared.lan.lock().await.as_ref().map(|lan| lan.port) else {
        return RemoteStatus::Off;
    };
    RemoteStatus::On {
        port,
        address: format!("http://{}:{port}", mac_name().await),
    }
}

async fn turn_on(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let on = match object_body::<RemoteOn>(body) {
        Ok(on) => on,
        Err(response) => return *response,
    };
    if !(PASSWORD_MIN_CHARS..=PASSWORD_MAX_CHARS).contains(&on.password.chars().count()) {
        return problem(
            ProblemCode::InvalidRequest,
            &format!(
                "the password must be {PASSWORD_MIN_CHARS} to {PASSWORD_MAX_CHARS} characters"
            ),
        );
    }
    let port = on.port.unwrap_or(DEFAULT_PORT);
    if port == 0 {
        return problem(ProblemCode::InvalidRequest, "the port must be 1 to 65535");
    }
    let mut lan = shared.lan.lock().await;
    let fresh = if lan.as_ref().is_some_and(|lan| lan.port == port) {
        None
    } else {
        match bind(port).await {
            Ok(listener) => Some(listener),
            Err(response) => return response,
        }
    };
    let remote = Arc::clone(&shared.remote);
    let password = on.password;
    match tokio::task::spawn_blocking(move || remote.turn_on(&password, port)).await {
        Ok(Ok(())) => {}
        Ok(Err(error)) => return store_failed(&error),
        Err(error) => return store_failed(&error.into()),
    }
    if let Some(listener) = fresh {
        if let Some(old) = lan.take() {
            let _ = old.stop.send(());
        }
        *lan = Some(start(listener, port));
    }
    drop(lan);
    tracing::info!(by = caller.id, port, "turned the phone remote on");
    Json(described(&shared).await).into_response()
}

async fn turn_off(State(shared): State<Shared>, Extension(caller): Extension<Caller>) -> Response {
    let mut lan = shared.lan.lock().await;
    if let Some(old) = lan.take() {
        let _ = old.stop.send(());
    }
    let remote = Arc::clone(&shared.remote);
    let forgot = tokio::task::spawn_blocking(move || remote.turn_off()).await;
    drop(lan);
    match forgot {
        Ok(Ok(())) => {}
        Ok(Err(error)) => return store_failed(&error),
        Err(error) => return store_failed(&error.into()),
    }
    tracing::info!(by = caller.id, "turned the phone remote off");
    Json(RemoteStatus::Off).into_response()
}

fn store_failed(error: &anyhow::Error) -> Response {
    tracing::error!(
        error = format!("{error:#}"),
        "couldn't keep the phone remote's password"
    );
    problem(ProblemCode::RemoteStoreFailed, "see the engine log")
}

async fn bind(port: u16) -> Result<TcpListener, Response> {
    TcpListener::bind(SocketAddr::from((Ipv4Addr::UNSPECIFIED, port)))
        .await
        .map_err(|error| {
            if error.kind() == std::io::ErrorKind::AddrInUse {
                problem(
                    ProblemCode::RemotePortTaken,
                    &format!("port {port} is in use"),
                )
            } else {
                problem(
                    ProblemCode::InvalidRequest,
                    &format!("the remote can't listen on port {port}: {error}"),
                )
            }
        })
}

fn start(listener: TcpListener, port: u16) -> Lan {
    let (stop, stopped) = oneshot::channel::<()>();
    let app = Router::new();
    tokio::spawn(async move {
        let served = axum::serve(listener, app)
            .with_graceful_shutdown(async move {
                let _ = stopped.await;
            })
            .await;
        if let Err(error) = served {
            tracing::error!(%error, "the phone remote stopped");
        }
    });
    tracing::info!(port, "the phone remote is listening on this Mac's network");
    Lan { port, stop }
}

/// This Mac's Bonjour name, which phones on the same network resolve.
async fn mac_name() -> String {
    static NAME: OnceLock<String> = OnceLock::new();
    if let Some(name) = NAME.get() {
        return name.clone();
    }
    let found = tokio::task::spawn_blocking(|| {
        let out = std::process::Command::new("/usr/sbin/scutil")
            .args(["--get", "LocalHostName"])
            .output()
            .ok()
            .filter(|out| out.status.success())?;
        let name = String::from_utf8(out.stdout).ok()?.trim().to_owned();
        (!name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-'))
            .then_some(name)
    })
    .await
    .ok()
    .flatten();
    let name = found.map_or_else(
        || "this-mac.local".to_owned(),
        |name| format!("{name}.local"),
    );
    NAME.get_or_init(|| name).clone()
}
