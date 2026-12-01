//! The song library's routes.

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use livepresenter_api::library::SongId;
use livepresenter_api::songs::Song;
use livepresenter_api::songselect::{self, SongImport};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, object_body, problem};
use crate::shelf::StoreError;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    let write = |route| guarded(Access::Scope(Scope::LibraryWrite), route);
    router
        .route(routes::SONGS, write(post(add)))
        .route(routes::SONGSELECT_IMPORT, write(post(import)))
        .route(
            routes::USAGE,
            guarded(Access::Scope(Scope::LibraryRead), get(usage)),
        )
        .route(
            routes::SONG,
            guarded(Access::Scope(Scope::LibraryRead), get(show))
                .merge(write(axum::routing::put(update).delete(delete))),
        )
}

async fn usage(State(shared): State<Shared>) -> Response {
    Json(shared.songs.usage()).into_response()
}

fn song_id(id: Result<Path<String>, PathRejection>) -> Result<SongId, Box<Response>> {
    let Ok(Path(id)) = id else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the song id isn't readable",
        )));
    };
    SongId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

async fn show(State(shared): State<Shared>, id: Result<Path<String>, PathRejection>) -> Response {
    let id = match song_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match shared.songs.find(&id) {
        Some(song) => Json(song).into_response(),
        None => problem(
            ProblemCode::SongNotFound,
            &format!("no song is called {id}; see livepresenter song list"),
        ),
    }
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let song: Song = match object_body(body) {
        Ok(song) => song,
        Err(response) => return *response,
    };
    let added = shared.songs.add(song);
    if let Ok(song) = &added {
        tracing::info!(by = caller.id, song = %song.id, "added a song");
    }
    stored(added)
}

/// Reads a `SongSelect` file into a song and adds it. The file is the caller's, so a refusal
/// says which rule it broke and never what it held.
async fn import(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let import: SongImport = match object_body(body) {
        Ok(import) => import,
        Err(response) => return *response,
    };
    let song = match songselect::parse(&import.file, import.id) {
        Ok(song) => song,
        Err(error) => {
            return problem(
                ProblemCode::InvalidRequest,
                &format!("that file can't be imported: {error}"),
            );
        }
    };
    let added = shared.songs.add(song);
    if let Ok(song) = &added {
        tracing::info!(by = caller.id, song = %song.id, "imported a song from SongSelect");
    }
    stored(added)
}

async fn update(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    body: Body,
) -> Response {
    let id = match song_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let song: Song = match object_body(body) {
        Ok(song) => song,
        Err(response) => return *response,
    };
    if song.id != id {
        return problem(
            ProblemCode::InvalidRequest,
            "the song's id must be the one in the path; to rename a song, add it under the new id and delete the old one",
        );
    }
    let updated = shared.songs.update(song);
    if updated.is_ok() {
        tracing::info!(by = caller.id, song = %id, "updated a song");
    }
    stored(updated)
}

async fn delete(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
) -> Response {
    let id = match song_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let deleted = shared.songs.delete(&id);
    if deleted.is_ok() {
        tracing::info!(by = caller.id, song = %id, "deleted a song");
    }
    stored(deleted)
}

fn stored(outcome: Result<Song, StoreError>) -> Response {
    match outcome {
        Ok(song) => Json(song).into_response(),
        Err(error) => refused(
            &error,
            [
                ProblemCode::SongExists,
                ProblemCode::SongNotFound,
                ProblemCode::SongLibraryFull,
                ProblemCode::SongStoreFailed,
            ],
        ),
    }
}

/// The problem for a library that refused a change, given its codes for an id taken, an id
/// unknown, no room, and a file that couldn't be saved.
pub(super) fn refused(error: &StoreError, codes: [ProblemCode; 4]) -> Response {
    let [exists, unknown, full, failed] = codes;
    match error {
        StoreError::Exists(why) => problem(exists, why),
        StoreError::Unknown(why) => problem(unknown, why),
        StoreError::Full(why) => problem(full, why),
        StoreError::Invalid(why) => problem(ProblemCode::InvalidRequest, why),
        StoreError::Save(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't save a library file");
            problem(failed, "see the engine log")
        }
    }
}
