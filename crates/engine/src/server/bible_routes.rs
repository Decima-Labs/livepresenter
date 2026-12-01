//! The Bible translations' routes: importing one from a file, and deleting one.

use std::time::Duration;

use axum::BoxError;
use axum::body::Body;
use axum::extract::rejection::{PathRejection, QueryRejection};
use axum::extract::{Extension, Path, Query, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, post};
use axum::{Json, Router};
use http_body_util::{BodyExt, Limited};
use livepresenter_api::bible::{BIBLE_FILE_MAX_BYTES, BibleImport};
use livepresenter_api::library::BibleId;
use livepresenter_api::{ProblemCode, Scope, routes};
use tokio::sync::Semaphore;

use super::{Access, Shared, guarded, problem};
use crate::bibles::StoreError;
use crate::tokens::Caller;

/// One import at a time: each holds up to 32 MiB and a core while it parses, and the engine
/// is also putting slides on screen. Another is refused rather than queued, so a client sending
/// slowly holds up nobody past its own deadline.
static IMPORTS: Semaphore = Semaphore::const_new(1);

/// How long one upload may hold the import turn, so a client sending slowly can't hold it for
/// good. 32 MiB at 1 MB/s fits.
const UPLOAD_TIME: Duration = Duration::from_secs(60);

/// Reads the whole body, or reads and drops it when `keep` is false so the refusal still reaches
/// a client that is mid-upload instead of a reset connection.
async fn collect_or_drain(mut body: Limited<Body>, keep: bool) -> Result<Vec<u8>, BoxError> {
    let mut kept = Vec::new();
    while let Some(frame) = body.frame().await {
        if let (true, Ok(data)) = (keep, frame?.into_data()) {
            kept.extend_from_slice(&data);
        }
    }
    Ok(kept)
}

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    let write = |route| guarded(Access::Scope(Scope::LibraryWrite), route);
    router
        .route(routes::BIBLES, write(post(import)))
        .route(routes::BIBLE, write(delete(remove)))
}

async fn import(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    query: Result<Query<BibleImport>, QueryRejection>,
    body: Body,
) -> Response {
    let Ok(Query(query)) = query else {
        return problem(
            ProblemCode::InvalidRequest,
            "the query is id, name and license and nothing else: an id of 1 to 64 lowercase letters, digits and dashes, and a name and licence of 1 to 200 characters on one line, with no control or invisible characters",
        );
    };
    let Ok(_turn) = IMPORTS.try_acquire() else {
        return problem(
            ProblemCode::BibleBusy,
            "one translation is imported at a time; try again once the other finishes",
        );
    };
    let room = shared.bibles.room_for(&query.id);
    let read = tokio::time::timeout(
        UPLOAD_TIME,
        collect_or_drain(Limited::new(body, BIBLE_FILE_MAX_BYTES), room.is_ok()),
    )
    .await;
    if let Err(error) = room {
        return stored(&error);
    }
    let body = match read {
        Ok(Ok(body)) => body,
        Ok(Err(error)) if error.is::<http_body_util::LengthLimitError>() => {
            return problem(
                ProblemCode::BodyTooLarge,
                &format!("a Bible file is at most {BIBLE_FILE_MAX_BYTES} bytes"),
            );
        }
        Ok(Err(_)) => {
            return problem(ProblemCode::InvalidRequest, "the file didn't arrive whole");
        }
        Err(_) => {
            return problem(
                ProblemCode::InvalidRequest,
                &format!(
                    "the file didn't arrive within {} seconds",
                    UPLOAD_TIME.as_secs()
                ),
            );
        }
    };
    let bibles = shared.bibles.clone();
    let imported = tokio::task::spawn_blocking(move || bibles.import(query, &body)).await;
    match imported {
        Ok(Ok(imported)) => {
            tracing::info!(
                by = caller.id,
                bible = %imported.bible.id,
                verses = imported.verses,
                "imported a Bible translation"
            );
            Json(imported).into_response()
        }
        Ok(Err(error)) => stored(&error),
        Err(error) => {
            tracing::error!(%error, "the Bible import stopped");
            problem(ProblemCode::BibleStoreFailed, "see the engine log")
        }
    }
}

async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
) -> Response {
    let Ok(Path(id)) = id else {
        return problem(
            ProblemCode::InvalidRequest,
            "the translation id isn't readable",
        );
    };
    let Ok(id) = BibleId::try_from(id) else {
        return problem(
            ProblemCode::InvalidRequest,
            "a translation id is 1 to 64 lowercase letters, digits and dashes",
        );
    };
    match shared.bibles.delete(&id) {
        Ok(bible) => {
            tracing::info!(by = caller.id, bible = %id, "deleted a Bible translation");
            Json(bible).into_response()
        }
        Err(error) => stored(&error),
    }
}

fn stored(error: &StoreError) -> Response {
    let code = match error {
        StoreError::Rejected(_) => ProblemCode::BibleFileRejected,
        StoreError::Exists(_) => ProblemCode::BibleExists,
        StoreError::Full => ProblemCode::BibleLibraryFull,
        StoreError::Unknown(_) => ProblemCode::BibleNotFound,
        StoreError::Save(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't save a Bible file");
            return problem(ProblemCode::BibleStoreFailed, "see the engine log");
        }
    };
    problem(code, &error.to_string())
}
