//! Backups of the library and settings: taken as the API opens and once a day, listed, taken on
//! request and restored.

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use livepresenter_api::backups::{BackupReason, BackupRestore};
use livepresenter_api::sync::SyncStatus;
use livepresenter_api::{ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, object_body, problem};
use crate::backups::{Kept, RestoreError};
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

const DUE_CHECK: std::time::Duration = std::time::Duration::from_hours(1);

pub(super) fn routes() -> Router<Shared> {
    Router::new()
        .route(
            routes::BACKUPS,
            guarded(Access::Scope(Scope::LibraryRead), get(list))
                .merge(guarded(Access::Scope(Scope::LibraryWrite), post(take))),
        )
        .route(
            routes::BACKUP_RESTORE,
            guarded(Access::Scope(Scope::LibraryWrite), post(restore)),
        )
}

/// Every file a backup holds, each through the store that owns it.
fn kept(shared: &Shared) -> Vec<&dyn Kept> {
    let mut kept: Vec<&dyn Kept> = shared.songs.kept().to_vec();
    kept.extend([
        &*shared.themes as &dyn Kept,
        &*shared.messages,
        &*shared.timers,
        &*shared.macros,
        &*shared.layouts,
        &*shared.looks,
        &*shared.settings,
    ]);
    kept
}

/// Backs up as the API opens, then whenever a day has passed since the newest backup.
pub(super) async fn every_day(shared: Shared) {
    let mut reason = BackupReason::Start;
    let mut ticks = tokio::time::interval(DUE_CHECK);
    ticks.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    loop {
        ticks.tick().await;
        let shared = shared.clone();
        let taken = tokio::task::spawn_blocking(move || {
            (reason == BackupReason::Start || shared.backups.due())
                .then(|| shared.backups.take(&kept(&shared), reason))
        })
        .await;
        match taken {
            Ok(Some(Ok(backup))) => {
                tracing::info!(id = %backup.id, ?reason, "backed up the library");
            }
            Ok(Some(Err(error))) => {
                tracing::error!(error = format!("{error:#}"), "couldn't back up the library");
            }
            Ok(None) => {}
            Err(error) => tracing::error!(%error, "a backup stopped before it finished"),
        }
        reason = BackupReason::Daily;
    }
}

async fn list(State(shared): State<Shared>) -> Response {
    Json(shared.backups.list()).into_response()
}

async fn take(State(shared): State<Shared>, Extension(caller): Extension<Caller>) -> Response {
    match shared.backups.take(&kept(&shared), BackupReason::Asked) {
        Ok(backup) => {
            tracing::info!(by = caller.id, id = %backup.id, "backed up the library");
            Json(backup).into_response()
        }
        Err(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't back up the library");
            problem(ProblemCode::BackupFailed, "see the engine log")
        }
    }
}

async fn restore(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let BackupRestore { backup } = match object_body(body) {
        Ok(restore) => restore,
        Err(response) => return *response,
    };
    if matches!(shared.sync.status(), SyncStatus::On { .. }) {
        return problem(
            ProblemCode::SyncOn,
            "a restore would reach every computer sharing this library; leave it first with livepresenter sync leave",
        );
    }
    match shared.backups.restore(&kept(&shared), &backup) {
        Ok(restored) => {
            tracing::info!(by = caller.id, id = %backup, undo = %restored.undo, "restored a backup");
            Json(restored).into_response()
        }
        Err(error @ RestoreError::NotFound(_)) => {
            problem(ProblemCode::BackupNotFound, &error.to_string())
        }
        Err(error @ RestoreError::Invalid(_)) => {
            problem(ProblemCode::BackupInvalid, &error.to_string())
        }
        Err(RestoreError::Failed(error)) => {
            tracing::error!(error = format!("{error:#}"), "couldn't restore a backup");
            problem(ProblemCode::BackupFailed, &format!("{error}"))
        }
    }
}
