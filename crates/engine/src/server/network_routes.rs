//! The API on the church's network, for Companion or a second Mac. It is the same API this Mac's
//! apps reach, on a listener of its own that only a person on this Mac can open, and its guard
//! ([`super::Door::Network`]) takes no request without a token of the computer's own. The same
//! port takes OSC over UDP from a lighting desk ([`super::osc`]).

use std::net::{Ipv4Addr, SocketAddr};
use std::sync::Arc;
use std::sync::atomic::{AtomicU64, Ordering};

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::serve::ListenerExt;
use axum::{Json, Router};
use livepresenter_api::network::{DEFAULT_PORT, NetworkOn, NetworkStatus};
use livepresenter_api::{ProblemCode, Scope, routes};
use serde::{Deserialize, Serialize};
use tokio::net::{TcpListener, UdpSocket};
use tokio::sync::oneshot;
use tokio::task::AbortHandle;

use super::remote_routes::{capped, mac_name};
use super::{Access, Door, Shared, guarded, object_body, problem};
use crate::tokens::Caller;

/// Kept in network.json so the API stays open to the network after a restart.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kept {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    port: Option<u16>,
}

#[derive(Debug)]
pub(super) struct Wide {
    port: u16,
    number: u64,
    _stop: oneshot::Sender<()>,
    osc: AbortHandle,
}

impl Drop for Wide {
    fn drop(&mut self) {
        self.osc.abort();
    }
}

/// Refuses a request that came in on a network listener since closed or replaced.
pub(super) async fn closed(shared: &Shared, door: Door) -> Option<(ProblemCode, &'static str)> {
    let Door::Network(number) = door else {
        return None;
    };
    let open = shared.wide.lock().await.as_ref().map(|wide| wide.number);
    (open != Some(number)).then_some((
        ProblemCode::FarDevice,
        "the API is no longer open to the network",
    ))
}

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::NETWORK,
        guarded(Access::Scope(Scope::Admin), get(status)).merge(guarded(
            Access::Person(Scope::Admin),
            axum::routing::post(turn_on).delete(turn_off),
        )),
    )
}

/// Opens the API to the network again after a restart, when it was left open.
pub(super) async fn open_kept(shared: &Shared) {
    let Some(port) = shared.network.get().port else {
        return;
    };
    if port != 0
        && let Ok(sockets) = bind(port).await
    {
        *shared.wide.lock().await = Some(start(shared, sockets, port));
        return;
    }
    // Turned off rather than left waiting, so status says what other computers find and the
    // API doesn't open again by surprise at a later restart.
    let network = Arc::clone(&shared.network);
    let kept = tokio::task::spawn_blocking(move || network.set(Kept::default())).await;
    tracing::error!(
        port,
        turned_off = matches!(kept, Ok(Ok(_))),
        "the API couldn't listen on its network port, so it is off the network until a person turns it on again"
    );
}

async fn status(State(shared): State<Shared>) -> Json<NetworkStatus> {
    Json(described(&shared).await)
}

async fn described(shared: &Shared) -> NetworkStatus {
    let Some(port) = shared.wide.lock().await.as_ref().map(|wide| wide.port) else {
        return NetworkStatus::Off;
    };
    NetworkStatus::On {
        port,
        address: format!("http://{}:{port}", mac_name().await),
    }
}

async fn turn_on(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
    body: Body,
) -> Response {
    if door != Door::Local {
        return problem(
            ProblemCode::FarDevice,
            "only a person on this Mac can open or close the API to the network",
        );
    }
    let on = match object_body::<NetworkOn>(body) {
        Ok(on) => on,
        Err(response) => return *response,
    };
    let port = on.port.unwrap_or(DEFAULT_PORT);
    if port == 0 {
        return problem(ProblemCode::InvalidRequest, "the port must be 1 to 65535");
    }
    let mut wide = shared.wide.lock().await;
    let fresh = if wide.as_ref().is_some_and(|wide| wide.port == port) {
        None
    } else {
        match bind(port).await {
            Ok(sockets) => Some(sockets),
            Err(response) => return response,
        }
    };
    let network = Arc::clone(&shared.network);
    let kept = tokio::task::spawn_blocking(move || network.set(Kept { port: Some(port) })).await;
    if !matches!(kept, Ok(Ok(_))) {
        return store_failed(kept, "nothing was changed; see the engine log");
    }
    if let Some(sockets) = fresh {
        wide.take();
        *wide = Some(start(&shared, sockets, port));
    }
    drop(wide);
    tracing::info!(by = caller.id, port, "opened the API to this Mac's network");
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
            "only a person on this Mac can open or close the API to the network",
        );
    }
    let mut wide = shared.wide.lock().await;
    wide.take();
    let network = Arc::clone(&shared.network);
    let kept = tokio::task::spawn_blocking(move || network.set(Kept::default())).await;
    drop(wide);
    if !matches!(kept, Ok(Ok(_))) {
        return store_failed(
            kept,
            "the API is closed to the network now, but network.json couldn't be saved, so it opens again when the engine restarts; see the engine log",
        );
    }
    tracing::info!(by = caller.id, "closed the API to this Mac's network");
    Json(NetworkStatus::Off).into_response()
}

fn store_failed(
    kept: Result<anyhow::Result<Kept>, tokio::task::JoinError>,
    detail: &str,
) -> Response {
    let error = match kept {
        Ok(Err(error)) => format!("{error:#}"),
        Err(error) => error.to_string(),
        Ok(Ok(_)) => String::new(),
    };
    tracing::error!(
        error,
        "couldn't keep whether the API is open to the network"
    );
    problem(ProblemCode::NetworkStoreFailed, detail)
}

async fn bind(port: u16) -> Result<(TcpListener, UdpSocket), Response> {
    let address = SocketAddr::from((Ipv4Addr::UNSPECIFIED, port));
    let refused = |error: std::io::Error| {
        if error.kind() == std::io::ErrorKind::AddrInUse {
            problem(
                ProblemCode::NetworkPortTaken,
                &format!("port {port} is in use"),
            )
        } else {
            problem(
                ProblemCode::InvalidRequest,
                &format!("the API can't listen on port {port}: {error}"),
            )
        }
    };
    let listener = TcpListener::bind(address).await.map_err(refused)?;
    let socket = UdpSocket::bind(address).await.map_err(refused)?;
    Ok((listener, socket))
}

fn start(shared: &Shared, (listener, socket): (TcpListener, UdpSocket), port: u16) -> Wide {
    static OPENED: AtomicU64 = AtomicU64::new(0);
    let number = OPENED.fetch_add(1, Ordering::Relaxed);
    let (stop, stopped) = oneshot::channel::<()>();
    let listener = capped(listener);
    let app = super::router(shared.clone(), Door::Network(number))
        .layer(Extension(Arc::clone(&listener.waiting)))
        .into_make_service_with_connect_info::<SocketAddr>();
    // axum gives peer addresses only to its own listeners and to tapped ones.
    let listener = listener.tap_io(|_| {});
    tokio::spawn(async move {
        let served = axum::serve(listener, app)
            .with_graceful_shutdown(async move {
                let _ = stopped.await;
            })
            .await;
        if let Err(error) = served {
            tracing::error!(%error, "the API on the network stopped");
        }
    });
    let osc = super::osc::listen(shared.clone(), socket, number);
    tracing::info!(
        port,
        "the API is listening on this Mac's network, and for OSC"
    );
    Wide {
        port,
        number,
        _stop: stop,
        osc,
    }
}
