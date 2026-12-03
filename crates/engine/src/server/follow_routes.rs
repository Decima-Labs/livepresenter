//! A backup Mac's routes ([`crate::follow`]).

use std::sync::Arc;

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::follow::{FollowSet, FollowStatus};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::{Access, Door, Shared, guarded, object_body, problem};
use crate::follow::Refusal;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::FOLLOW,
        guarded(Access::Scope(Scope::LiveView), get(status)).merge(guarded(
            Access::Person(Scope::Admin),
            axum::routing::put(set).delete(stop),
        )),
    )
}

async fn status(State(shared): State<Shared>) -> Json<FollowStatus> {
    Json(shared.follow.status())
}

fn local_only(door: Door) -> Option<Response> {
    (door != Door::Local).then(|| {
        problem(
            ProblemCode::FarDevice,
            "only a person on this Mac can set up, take over or stop its backup",
        )
    })
}

fn refused(refusal: Refusal) -> Response {
    match refusal {
        Refusal::Invalid(why) => problem(ProblemCode::InvalidRequest, &why),
        Refusal::Refused(why) => problem(ProblemCode::FollowRefused, &why),
        Refusal::Unreachable(why) => problem(ProblemCode::FollowUnreachable, &why),
        Refusal::Store(error) => {
            tracing::error!(error = format!("{error:#}"), "keeping the backup settings");
            problem(ProblemCode::FollowStoreFailed, "see the engine log")
        }
    }
}

async fn set(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
    body: Body,
) -> Response {
    if let Some(response) = local_only(door) {
        return response;
    }
    let FollowSet { address, key } = match object_body::<FollowSet>(body) {
        Ok(set) => set,
        Err(response) => return *response,
    };
    let follow = Arc::clone(&shared.follow);
    let set = tokio::task::spawn_blocking(move || follow.set(&address, &key)).await;
    match set {
        Ok(Ok(status)) => {
            if let FollowStatus::Following { main, .. } = &status {
                tracing::info!(by = caller.id, main, "following a main Mac as its backup");
            }
            Json(status).into_response()
        }
        Ok(Err(refusal)) => refused(refusal),
        Err(error) => {
            tracing::error!(%error, "setting the main Mac stopped");
            problem(ProblemCode::FollowStoreFailed, "see the engine log")
        }
    }
}

async fn stop(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
) -> Response {
    if let Some(response) = local_only(door) {
        return response;
    }
    let follow = Arc::clone(&shared.follow);
    let turn = shared.live.lock().await;
    let forgot = tokio::task::spawn_blocking(move || follow.forget()).await;
    drop(turn);
    match forgot {
        Ok(Ok(status)) => {
            tracing::info!(by = caller.id, "stopped being a backup Mac");
            Json(status).into_response()
        }
        Ok(Err(refusal)) => refused(refusal),
        Err(error) => {
            tracing::error!(%error, "forgetting the main Mac stopped");
            problem(ProblemCode::FollowStoreFailed, "see the engine log")
        }
    }
}
