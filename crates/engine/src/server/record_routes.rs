//! Recording a screen with the mixed sound ([`crate::record`]): whether one is going, starting
//! one and stopping it.

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use livepresenter_api::record::RecordStart;
use livepresenter_api::{ArmedScope, ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, object_body, problem, unarmed_agent};
use crate::app::UserEvent;
use crate::record::Refusal;
use crate::tokens::Caller;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::RECORD,
        guarded(Access::Scope(Scope::LiveView), get(status))
            .merge(guarded(Access::Scope(Scope::LiveControl), post(start)))
            .merge(guarded(Access::Scope(Scope::LiveControl), delete(stop))),
    )
}

/// Records on in a new file when the engine last stopped mid-recording without meaning to.
pub(super) async fn resume(shared: Shared) {
    let recorder = shared.bus.taps().record.clone();
    let tools = shared.media.tools().ok();
    let size = crate::render::canvas();
    if let Ok(true) =
        tokio::task::spawn_blocking(move || recorder.resume(tools.as_ref(), size)).await
    {
        let _ = shared.proxy.send_event(UserEvent::Record);
    }
}

async fn status(State(shared): State<Shared>) -> Response {
    let recorder = shared.bus.taps().record.clone();
    match tokio::task::spawn_blocking(move || recorder.status()).await {
        Ok(status) => Json(status).into_response(),
        Err(_) => problem(ProblemCode::RecordFailed, "the recorder stopped"),
    }
}

async fn start(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::LiveControl) {
        return refusal;
    }
    match object_body(body) {
        Ok(request) => begin(&shared, request, &caller.id).await,
        Err(response) => *response,
    }
}

/// Starts a recording, for `by`.
pub(super) async fn begin(shared: &Shared, request: RecordStart, by: &str) -> Response {
    let Ok(tools) = shared.media.tools() else {
        return problem(
            ProblemCode::MediaToolsMissing,
            "this engine has no LGPL FFmpeg to record with",
        );
    };
    let recorder = shared.bus.taps().record.clone();
    let size = crate::render::canvas();
    match tokio::task::spawn_blocking(move || recorder.start(&tools, request, size)).await {
        Ok(Ok(status)) => {
            tracing::info!(by, "recording started");
            let _ = shared.proxy.send_event(UserEvent::Record);
            Json(status).into_response()
        }
        Ok(Err(refusal)) => refused(&refusal),
        Err(_) => problem(ProblemCode::RecordFailed, "the recorder stopped"),
    }
}

async fn stop(State(shared): State<Shared>, Extension(caller): Extension<Caller>) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::LiveControl) {
        return refusal;
    }
    end(&shared, &caller.id).await
}

/// Stops the recording, for `by`, and answers once its movie is finished.
pub(super) async fn end(shared: &Shared, by: &str) -> Response {
    let recorder = shared.bus.taps().record.clone();
    match tokio::task::spawn_blocking(move || recorder.stop()).await {
        Ok(Ok(status)) => {
            tracing::info!(by, "recording stopped");
            let _ = shared.proxy.send_event(UserEvent::Record);
            Json(status).into_response()
        }
        Ok(Err(refusal)) => refused(&refusal),
        Err(_) => problem(ProblemCode::RecordFailed, "the recorder stopped"),
    }
}

fn refused(refusal: &Refusal) -> Response {
    let code = match refusal {
        Refusal::Recording => ProblemCode::Recording,
        Refusal::NotRecording => ProblemCode::NotRecording,
        Refusal::Failed(_) => ProblemCode::RecordFailed,
    };
    problem(code, &refusal.to_string())
}
