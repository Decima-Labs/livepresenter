//! The Bible translations' routes: importing one from a file.

use axum::body::Bytes;
use axum::extract::rejection::{BytesRejection, QueryRejection};
use axum::extract::{DefaultBodyLimit, Extension, Query, State};
use axum::response::{IntoResponse, Response};
use axum::routing::post;
use axum::{Json, Router};
use livepresenter_api::bible::{BIBLE_FILE_MAX_BYTES, BibleImport};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, problem};
use crate::bibles::StoreError;
use crate::tokens::Caller;

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    let write = |route| guarded(Access::Scope(Scope::LibraryWrite), route);
    router.route(
        routes::BIBLES,
        write(post(import).layer(DefaultBodyLimit::max(BIBLE_FILE_MAX_BYTES))),
    )
}

async fn import(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    query: Result<Query<BibleImport>, QueryRejection>,
    body: Result<Bytes, BytesRejection>,
) -> Response {
    let query = match query {
        Ok(Query(query)) => query,
        Err(rejection) => return problem(ProblemCode::InvalidRequest, &rejection.body_text()),
    };
    let body = match body {
        Ok(body) => body,
        Err(rejection) if rejection.status() == axum::http::StatusCode::PAYLOAD_TOO_LARGE => {
            return problem(
                ProblemCode::BodyTooLarge,
                &format!("a Bible file is at most {BIBLE_FILE_MAX_BYTES} bytes"),
            );
        }
        Err(rejection) => return problem(ProblemCode::InvalidRequest, &rejection.body_text()),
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

fn stored(error: &StoreError) -> Response {
    let code = match error {
        StoreError::Rejected(_) => ProblemCode::BibleFileRejected,
        StoreError::Exists(_) => ProblemCode::BibleExists,
        StoreError::Full => ProblemCode::BibleLibraryFull,
        StoreError::Save(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't save a Bible file");
            return problem(ProblemCode::BibleStoreFailed, "see the engine log");
        }
    };
    problem(code, &error.to_string())
}
