//! Planning Center: connecting a personal access token and forgetting it. Connecting and disconnecting take a person's admin token, because the token
//! reads the church's whole Planning Center; its secret is never logged or answered.

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use livepresenter_api::planning_center::PlanningCenterConnect;
use livepresenter_api::{ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, object_body, problem};
use crate::planning_center::Refusal;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    let admin = |route| guarded(Access::Person(Scope::Admin), route);
    Router::new()
        .route(
            routes::PLANNING_CENTER,
            guarded(Access::Scope(Scope::LibraryRead), get(status))
                .merge(admin(delete(disconnect))),
        )
        .route(routes::PLANNING_CENTER_CONNECT, admin(post(connect)))
}

async fn status(State(shared): State<Shared>) -> Response {
    Json(shared.planning_center.status()).into_response()
}

async fn connect(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let PlanningCenterConnect { app_id, secret } = match object_body(body) {
        Ok(connect) => connect,
        Err(response) => return *response,
    };
    let outcome = off_thread(shared, move |shared| {
        shared.planning_center.connect(&app_id, &secret)
    })
    .await;
    if outcome.is_ok() {
        tracing::info!(by = caller.id, "connected Planning Center");
    }
    answer(outcome)
}

async fn disconnect(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
) -> Response {
    let outcome = off_thread(shared, |shared| shared.planning_center.disconnect()).await;
    if outcome.is_ok() {
        tracing::info!(by = caller.id, "disconnected Planning Center");
    }
    answer(outcome)
}

async fn off_thread<T: Send + 'static>(
    shared: Shared,
    work: impl FnOnce(&Shared) -> Result<T, Refusal> + Send + 'static,
) -> Result<T, Refusal> {
    tokio::task::spawn_blocking(move || work(&shared))
        .await
        .unwrap_or_else(|error| {
            Err(Refusal::Unreachable(format!(
                "the request stopped: {error}"
            )))
        })
}

fn answer<T: serde::Serialize>(outcome: Result<T, Refusal>) -> Response {
    match outcome {
        Ok(value) => Json(value).into_response(),
        Err(refusal) => refused(refusal),
    }
}

fn refused(refusal: Refusal) -> Response {
    match refusal {
        Refusal::Refused(why) => problem(ProblemCode::PlanningCenterRefused, &why),
        Refusal::NotFound(why) => problem(ProblemCode::NotFound, &why),
        Refusal::Unreachable(why) => problem(ProblemCode::PlanningCenterUnreachable, &why),
        Refusal::Store(error) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't keep the Planning Center token"
            );
            problem(ProblemCode::PlanningCenterStoreFailed, "see the engine log")
        }
    }
}
