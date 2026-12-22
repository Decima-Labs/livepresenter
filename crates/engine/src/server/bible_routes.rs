//! The Bible translations' routes: importing one from a file, deleting one, and finding verses
//! in one by reference or by their words.

use std::time::Duration;

use axum::BoxError;
use axum::body::Body;
use axum::extract::rejection::{JsonRejection, PathRejection, QueryRejection};
use axum::extract::{Extension, Path, Query, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, post};
use axum::{Json, Router};
use http_body_util::{BodyExt, Limited};
use livepresenter_api::bible::{
    BIBLE_FILE_MAX_BYTES, BibleImport, BibleLookup, BibleSearch, SEARCH_HITS_DEFAULT,
    SEARCH_HITS_MAX,
};
use livepresenter_api::library::BibleId;
use livepresenter_api::{ProblemCode, Scope, routes};
use tokio::sync::Semaphore;

use super::touches::{Item, Stored, Touches, refusal};
use super::{Access, Shared, guarded, object_body, problem};
use crate::bibles::{FindError, StoreError};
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
    let write = |touches, route| guarded(Access::Library(touches), route);
    let read = |route| guarded(Access::Scope(Scope::LibraryRead), route);
    router
        .route(routes::BIBLES, write(Touches::Body, post(import)))
        .route(
            routes::BIBLE,
            write(Touches::Named(Stored::Bible), delete(remove)),
        )
        .route(routes::BIBLE_LOOKUP, read(post(lookup)))
        .route(routes::BIBLE_SEARCH, read(post(search)))
}

type JsonBody = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

async fn lookup(
    State(shared): State<Shared>,
    id: Result<Path<String>, PathRejection>,
    body: JsonBody,
) -> Response {
    let id = match bible_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let asked: BibleLookup = match object_body(body) {
        Ok(asked) => asked,
        Err(response) => return *response,
    };
    match shared.bibles.lookup(&id, asked.reference.as_str()) {
        Ok(verses) => Json(verses).into_response(),
        Err(error) => found(&error),
    }
}

async fn search(
    State(shared): State<Shared>,
    id: Result<Path<String>, PathRejection>,
    body: JsonBody,
) -> Response {
    let id = match bible_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let asked: BibleSearch = match object_body(body) {
        Ok(asked) => asked,
        Err(response) => return *response,
    };
    let limit = asked.limit.unwrap_or(SEARCH_HITS_DEFAULT);
    if !(1..=SEARCH_HITS_MAX).contains(&limit) {
        return problem(
            ProblemCode::InvalidRequest,
            &format!("limit is how many verses to answer with, 1 to {SEARCH_HITS_MAX}"),
        );
    }
    let bibles = shared.bibles.clone();
    let hits =
        tokio::task::spawn_blocking(move || bibles.search(&id, asked.words.as_str(), limit)).await;
    match hits {
        Ok(Ok(hits)) => Json(hits).into_response(),
        Ok(Err(error)) => found(&error),
        Err(error) => {
            tracing::error!(%error, "a Bible search stopped");
            problem(ProblemCode::BibleStoreFailed, "see the engine log")
        }
    }
}

fn found(error: &FindError) -> Response {
    let code = match error {
        FindError::Bible(_) => ProblemCode::BibleNotFound,
        FindError::Passage(..) => ProblemCode::PassageNotFound,
        FindError::Reference(_) | FindError::Search(_) => ProblemCode::InvalidRequest,
    };
    problem(code, &error.to_string())
}

fn bible_id(id: Result<Path<String>, PathRejection>) -> Result<BibleId, Box<Response>> {
    id.ok()
        .and_then(|Path(id)| BibleId::try_from(id).ok())
        .ok_or_else(|| {
            Box::new(problem(
                ProblemCode::InvalidRequest,
                "a translation id is 1 to 64 lowercase letters, digits and dashes",
            ))
        })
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
    if let Some(refusal) = refusal(&shared, &caller, [Item::Bible(query.id.clone())]).await {
        return refusal;
    }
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
    _: super::in_use::Unused,
    id: Result<Path<String>, PathRejection>,
) -> Response {
    let id = match bible_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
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
        StoreError::Bundled(_) => ProblemCode::BibleBundled,
        StoreError::Save(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't save a Bible file");
            return problem(ProblemCode::BibleStoreFailed, "see the engine log");
        }
    };
    problem(code, &error.to_string())
}
