//! Starting, joining and leaving a shared library. Only a person's admin token may, because the
//! code these carry opens the whole library; the code is never logged.

use std::sync::Arc;

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use livepresenter_api::sync::{SyncCreate, SyncJoin, SyncStatus};
use livepresenter_api::{ProblemCode, Scope, routes};
use serde::Serialize;

use super::{Access, Shared, guarded, object_body, problem};
use crate::sync::{Refusal, Sharing, used};
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    let admin = |route| guarded(Access::Person(Scope::Admin), route);
    router
        .route(
            routes::SYNC,
            guarded(Access::Scope(Scope::LibraryRead), get(status)).merge(admin(delete(leave))),
        )
        .route(routes::SYNC_CREATE, admin(post(create)))
        .route(routes::SYNC_JOIN, admin(post(join)))
        .route(routes::SYNC_CODE, admin(get(code)))
        .route(
            routes::SYNC_NOW,
            guarded(Access::Scope(Scope::LibraryWrite), post(now)),
        )
}

async fn now(State(shared): State<Shared>, body: Body) -> Response {
    if let Err(response) = object_body::<serde_json::Map<String, serde_json::Value>>(body) {
        return *response;
    }
    let (songs, themes, media) = (
        shared.songs.clone(),
        shared.themes.clone(),
        shared.media.clone(),
    );
    off_thread(shared.sync.clone(), move |sync| {
        sync.pass(&songs, &themes, &media)
    })
    .await
}

/// Lets a verify loop that asks for each pass itself pass less often than every 30 seconds.
pub const EVERY_ENV: &str = "LIVEPRESENTER_SYNC_EVERY_S";
const EVERY: std::time::Duration = std::time::Duration::from_secs(30);

/// Passes every 30 seconds while the library is shared; a pass that fails is logged and tried
/// again at the next.
pub(super) async fn every_pass(shared: Shared) {
    let every = std::env::var(EVERY_ENV)
        .ok()
        .and_then(|seconds| seconds.parse::<u64>().ok())
        .filter(|seconds| (1..=3600).contains(seconds))
        .map_or(EVERY, std::time::Duration::from_secs);
    let mut ticks = tokio::time::interval(every);
    ticks.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    loop {
        ticks.tick().await;
        let (sync, songs, themes, media) = (
            shared.sync.clone(),
            shared.songs.clone(),
            shared.themes.clone(),
            shared.media.clone(),
        );
        match tokio::task::spawn_blocking(move || sync.pass(&songs, &themes, &media)).await {
            Ok(Ok(_) | Err(Refusal::Off)) => {}
            Ok(Err(refusal)) => {
                tracing::warn!(error = format!("{refusal:#}"), "a sync pass failed");
            }
            Err(error) => tracing::error!(%error, "a sync pass stopped before it finished"),
        }
    }
}

async fn status(State(shared): State<Shared>) -> Response {
    let mut status = shared.sync.status();
    if let SyncStatus::On { left_out, .. } = &mut status {
        *left_out = super::bundle_routes::left_out(&shared, &used(&shared.songs, &shared.themes));
    }
    Json(status).into_response()
}

async fn create(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let create: SyncCreate = match object_body(body) {
        Ok(create) => create,
        Err(response) => return *response,
    };
    tracing::info!(by = caller.id, "starting a shared library");
    off_thread(shared.sync.clone(), move |sync| sync.create(&create.folder)).await
}

async fn join(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let join: SyncJoin = match object_body(body) {
        Ok(join) => join,
        Err(response) => return *response,
    };
    tracing::info!(by = caller.id, "joining a shared library");
    off_thread(shared.sync.clone(), move |sync| {
        sync.join(&join.folder, &join.code)
    })
    .await
}

async fn code(State(shared): State<Shared>, Extension(caller): Extension<Caller>) -> Response {
    tracing::info!(by = caller.id, "showing the shared library's code");
    off_thread(shared.sync.clone(), Sharing::code).await
}

async fn leave(State(shared): State<Shared>, Extension(caller): Extension<Caller>) -> Response {
    tracing::info!(by = caller.id, "leaving the shared library");
    off_thread(shared.sync.clone(), Sharing::leave).await
}

/// The synced folder may be a network share that stalls, so its calls stay off the API's
/// workers.
async fn off_thread<T: Serialize + Send + 'static>(
    sync: Arc<Sharing>,
    work: impl FnOnce(&Sharing) -> Result<T, Refusal> + Send + 'static,
) -> Response {
    let Ok(answer) = tokio::task::spawn_blocking(move || work(&sync)).await else {
        return problem(
            ProblemCode::SyncStoreFailed,
            "the sync call stopped before it finished",
        );
    };
    match answer {
        Ok(value) => Json(value).into_response(),
        Err(refusal) => {
            let code = match &refusal {
                Refusal::On(_) => ProblemCode::SyncOn,
                Refusal::Off => ProblemCode::SyncOff,
                Refusal::Folder(_) => ProblemCode::SyncFolderRefused,
                Refusal::WrongCode(_) => ProblemCode::SyncWrongCode,
                Refusal::Store(error) => {
                    tracing::error!(
                        error = format!("{error:#}"),
                        "the sync settings couldn't be saved"
                    );
                    ProblemCode::SyncStoreFailed
                }
            };
            problem(code, &format!("{refusal:#}"))
        }
    }
}
