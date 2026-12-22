//! Streaming a screen with the mixed sound ([`crate::stream`]): where streams go, starting one
//! and stopping it. Only a person at this Mac sets or forgets the server and its key.

use std::sync::Arc;

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::stream::{StreamDestination, StreamStart, StreamStatus};
use livepresenter_api::{ArmedScope, ProblemCode, Scope, routes};

use super::{Access, Door, Shared, guarded, object_body, problem, unarmed_agent};
use crate::app::UserEvent;
use crate::stream::{Refusal, Streamer};
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new()
        .route(
            routes::STREAM,
            guarded(Access::Scope(Scope::LiveView), get(status)).merge(guarded(
                Access::Scope(Scope::LiveControl),
                post(start).delete(stop),
            )),
        )
        .route(
            routes::STREAM_DESTINATION,
            guarded(Access::Person(Scope::Admin), put(set).delete(forget)),
        )
}

async fn run(
    shared: &Shared,
    work: impl FnOnce(&Streamer) -> Result<StreamStatus, Refusal> + Send + 'static,
) -> Response {
    let streamer = Arc::clone(&shared.bus.taps().stream);
    match tokio::task::spawn_blocking(move || work(&streamer)).await {
        Ok(Ok(status)) => Json(status).into_response(),
        Ok(Err(refusal)) => refused(&refusal),
        Err(_) => problem(ProblemCode::StreamFailed, "the streamer stopped"),
    }
}

/// Streams on when the engine last stopped mid-stream without meaning to.
pub(super) async fn resume(shared: Shared) {
    let tools = shared.media.tools().ok();
    let streamer = Arc::clone(&shared.bus.taps().stream);
    let size = crate::render::canvas();
    if let Ok(true) =
        tokio::task::spawn_blocking(move || streamer.resume(tools.as_ref(), size)).await
    {
        let _ = shared.proxy.send_event(UserEvent::Record);
    }
}

async fn status(State(shared): State<Shared>) -> Response {
    run(&shared, |streamer| Ok(streamer.status())).await
}

fn far(door: Door) -> Option<Response> {
    (door != Door::Local).then(|| {
        problem(
            ProblemCode::FarDevice,
            "only a person on this Mac can set or forget where it streams",
        )
    })
}

async fn set(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
    body: Body,
) -> Response {
    if let Some(response) = far(door) {
        return response;
    }
    let StreamDestination { url, key } = match object_body(body) {
        Ok(set) => set,
        Err(response) => return *response,
    };
    tracing::info!(by = caller.id, "setting the stream server");
    run(&shared, move |streamer| streamer.set(&url, &key)).await
}

async fn forget(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
) -> Response {
    if let Some(response) = far(door) {
        return response;
    }
    tracing::info!(by = caller.id, "forgetting the stream server");
    let response = run(&shared, Streamer::forget).await;
    let _ = shared.proxy.send_event(UserEvent::Record);
    response
}

async fn start(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::LiveControl) {
        return refusal;
    }
    match object_body(body) {
        Ok(request) => begin(&shared, request, &caller.id).await,
        Err(response) => *response,
    }
}

/// Starts the stream, for `by`.
pub(super) async fn begin(shared: &Shared, request: StreamStart, by: &str) -> Response {
    let Ok(tools) = shared.media.tools() else {
        return problem(
            ProblemCode::MediaToolsMissing,
            "this engine has no LGPL FFmpeg to stream with",
        );
    };
    let size = crate::render::canvas();
    let response = run(shared, move |streamer| {
        streamer.start(&tools, request, size)
    })
    .await;
    if response.status().is_success() {
        tracing::info!(by, "stream started");
        let _ = shared.proxy.send_event(UserEvent::Record);
    }
    response
}

async fn stop(State(shared): State<Shared>, Extension(caller): Extension<Caller>) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::LiveControl) {
        return refusal;
    }
    end(&shared, &caller.id).await
}

/// Ends the stream, for `by`.
pub(super) async fn end(shared: &Shared, by: &str) -> Response {
    tracing::info!(by, "stopping the stream");
    let response = run(shared, Streamer::stop).await;
    let _ = shared.proxy.send_event(UserEvent::Record);
    response
}

fn refused(refusal: &Refusal) -> Response {
    let code = match refusal {
        Refusal::Streaming => ProblemCode::Streaming,
        Refusal::NotStreaming => ProblemCode::NotStreaming,
        Refusal::NoDestination => ProblemCode::NoStreamDestination,
        Refusal::Invalid(_) => ProblemCode::InvalidRequest,
        Refusal::Failed(_) => ProblemCode::StreamFailed,
    };
    problem(code, &refusal.to_string())
}
