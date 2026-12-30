//! The song library's routes.

use std::collections::BTreeSet;
use std::sync::Arc;

use axum::body::Bytes;
use axum::extract::rejection::{BytesRejection, JsonRejection, PathRejection, QueryRejection};
use axum::extract::{DefaultBodyLimit, Extension, Path, Query, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use livepresenter_api::duplicates::{MergeUndo, SongMerge};
use livepresenter_api::library::{MacroId, SongId};
use livepresenter_api::propresenter::{self, PRO_FILE_MAX_BYTES, ProImport};
use livepresenter_api::song_find::{SONG_HITS_DEFAULT, SONG_HITS_MAX, SongFind};
use livepresenter_api::songs::{Song, SongReplace};
use livepresenter_api::songselect::{self, SongImport};
use livepresenter_api::{LIBRARY_BODY_MAX_BYTES, ProblemCode, Scope, routes};

use super::in_use::Anyway;
use super::macro_routes::unpointable;
use super::touches::{Item, Stored, Touches, refusal};
use super::{Access, Shared, guarded, media_routes, object_body, problem};
use crate::merge::MergeFault;
use crate::shelf::StoreError;
use crate::tokens::Caller;
use crate::uses::Uses;
use crate::words::Wanted;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    let write = |touches, route| guarded(Access::Library(touches), route);
    let whole = || DefaultBodyLimit::max(LIBRARY_BODY_MAX_BYTES);
    Router::new()
        .route(
            routes::SONGS,
            write(Touches::Body, post(add).layer(whole())),
        )
        .route(
            routes::SONGSELECT_IMPORT,
            write(Touches::Body, post(import)),
        )
        .route(
            routes::PROPRESENTER_IMPORT,
            write(
                Touches::Body,
                post(import_pro).layer(DefaultBodyLimit::max(PRO_FILE_MAX_BYTES)),
            ),
        )
        .route(
            routes::SONG_FIND,
            guarded(Access::Scope(Scope::LibraryRead), post(find)),
        )
        .route(
            routes::SONG_DUPLICATES,
            guarded(Access::Scope(Scope::LibraryRead), get(duplicates)),
        )
        .route(routes::SONG_MERGE, write(Touches::Body, post(merge)))
        .route(
            routes::SONG_MERGE_UNDO,
            write(Touches::Body, post(merge_undo)),
        )
        .route(
            routes::USAGE,
            guarded(Access::Scope(Scope::LibraryRead), get(usage)),
        )
        .route(
            routes::SONG,
            guarded(Access::Scope(Scope::LibraryRead), get(show)).merge(write(
                Touches::Named(Stored::Song),
                axum::routing::put(update).delete(delete).layer(whole()),
            )),
        )
}

async fn find(State(shared): State<Shared>, body: Body) -> Response {
    let asked: SongFind = match object_body(body) {
        Ok(asked) => asked,
        Err(response) => return *response,
    };
    let limit = asked.limit.unwrap_or(SONG_HITS_DEFAULT);
    if !(1..=SONG_HITS_MAX).contains(&limit) {
        return problem(
            ProblemCode::InvalidRequest,
            &format!("limit is how many songs to answer with, 1 to {SONG_HITS_MAX}"),
        );
    }
    match Wanted::parse(asked.words.as_str()) {
        Ok(wanted) => {
            let songs = Arc::clone(&shared.songs);
            match tokio::task::spawn_blocking(move || songs.find_words(&wanted, usize::from(limit)))
                .await
            {
                Ok(hits) => Json(hits).into_response(),
                Err(error) => {
                    tracing::error!(%error, "song search stopped before it finished");
                    problem(ProblemCode::SongStoreFailed, "see the engine log")
                }
            }
        }
        Err(error) => problem(ProblemCode::InvalidRequest, &error.to_string()),
    }
}

async fn duplicates(State(shared): State<Shared>) -> Response {
    Json(shared.songs.duplicates()).into_response()
}

async fn merge(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let asked: SongMerge = match object_body(body) {
        Ok(asked) => asked,
        Err(response) => return *response,
    };
    let mut songs = vec![Item::Song(asked.keep.clone())];
    songs.extend(asked.merge.iter().cloned().map(Item::Song));
    if let Some(refusal) = refusal(&shared, &caller, songs).await {
        return refusal;
    }
    match shared.songs.merge(&asked, &shared.macros, &shared.timers) {
        Ok(merged) => {
            tracing::info!(by = caller.id, song = %merged.song.id, undo = %merged.undo, "merged songs");
            Json(merged).into_response()
        }
        Err(fault) => merge_refused(fault),
    }
}

async fn merge_undo(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let asked: MergeUndo = match object_body(body) {
        Ok(asked) => asked,
        Err(response) => return *response,
    };
    let kept = shared.songs.merged_into(&asked.undo).map(Item::Song);
    if let Some(refusal) = refusal(&shared, &caller, kept).await {
        return refusal;
    }
    match shared
        .songs
        .merge_undo(&asked.undo, &shared.macros, &shared.timers)
    {
        Ok(undone) => {
            tracing::info!(by = caller.id, song = %undone.song.id, undo = %asked.undo, "undid a song merge");
            Json(undone).into_response()
        }
        Err(fault) => merge_refused(fault),
    }
}

fn merge_refused(fault: MergeFault) -> Response {
    match fault {
        MergeFault::Asked(why) => problem(ProblemCode::InvalidRequest, &why),
        MergeFault::Missing(id) => problem(
            ProblemCode::SongNotFound,
            &format!("no song is called {id}; see livepresenter song list"),
        ),
        MergeFault::Back(id) => problem(
            ProblemCode::SongExists,
            &format!("a song called {id} is in the library again; delete it to undo the merge"),
        ),
        MergeFault::Store(error) => refused(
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

/// The refusal for a slide box holding a video, which would show its first frame and never play.
fn boxed_video(shared: &Shared, song: &Song, stored: Option<&Song>) -> Option<Response> {
    let media = media_routes::boxed_video(shared, song, stored)?;
    Some(problem(
        ProblemCode::InvalidRequest,
        &format!(
            "{media} is a video; a slide's box places images and presentation pages, and a video goes behind the words as a background or a first box filling the screen; to put back a song that already held it there, pass anyway"
        ),
    ))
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

/// The macros a song's slides run.
fn macros(song: &Song) -> BTreeSet<MacroId> {
    let mut uses = Uses::default();
    uses.song(song);
    uses.macros
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Anyway(anyway): Anyway,
    body: Body,
) -> Response {
    let song: Song = match object_body(body) {
        Ok(song) => song,
        Err(response) => return *response,
    };
    if let Some(response) = unpointable(&shared, &caller, &macros(&song), &BTreeSet::new()) {
        return response;
    }
    if let Some(refusal) = refusal(&shared, &caller, [Item::Song(song.id.clone())]).await {
        return refusal;
    }
    if !anyway && let Some(refusal) = boxed_video(&shared, &song, None) {
        return refusal;
    }
    let songs = Arc::clone(&shared.songs);
    let added = saved(move || songs.add(song)).await;
    if let Ok(song) = &added {
        tracing::info!(by = caller.id, song = %song.id, "added a song");
    }
    stored(added)
}

/// Reads a `SongSelect`, `ChordPro` or `OpenLyrics` file into a song and adds it, or with
/// `preview` gives it back unstored. The file is the caller's, so a refusal says which rule it
/// broke and never what it held.
async fn import(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let import: SongImport = match object_body(body) {
        Ok(import) => import,
        Err(response) => return *response,
    };
    let parsed = if songselect::is_openlyrics(&import.file) {
        crate::openlyrics::parse(&import.file, import.id)
    } else {
        songselect::parse(&import.file, import.id)
    };
    let song = match parsed {
        Ok(song) if import.preview => return Json(song).into_response(),
        Ok(song) => song,
        Err(error) => {
            return problem(
                ProblemCode::InvalidRequest,
                &format!("that file can't be imported: {error}"),
            );
        }
    };
    if let Some(refusal) = refusal(&shared, &caller, [Item::Song(song.id.clone())]).await {
        return refusal;
    }
    let songs = Arc::clone(&shared.songs);
    let added = saved(move || songs.add(song)).await;
    if let Ok(song) = &added {
        tracing::info!(by = caller.id, song = %song.id, "imported a song from SongSelect");
    }
    stored(added)
}

/// Reads a `ProPresenter` 7 file into a song and adds it, refusing with the rule it broke and
/// never what it held.
async fn import_pro(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    query: Result<Query<ProImport>, QueryRejection>,
    body: Result<Bytes, BytesRejection>,
) -> Response {
    let Ok(Query(query)) = query else {
        return problem(
            ProblemCode::InvalidRequest,
            "the query takes only id, the id to keep the song under, and title, its title when the file names none",
        );
    };
    let body = match body {
        Ok(body) => body,
        Err(rejection) if rejection.status() == axum::http::StatusCode::PAYLOAD_TOO_LARGE => {
            return problem(
                ProblemCode::BodyTooLarge,
                &format!("a ProPresenter file is at most {PRO_FILE_MAX_BYTES} bytes"),
            );
        }
        Err(_) => return problem(ProblemCode::InvalidRequest, "the file didn't arrive whole"),
    };
    let song = match tokio::task::spawn_blocking(move || {
        propresenter::read_with(&body, &query).map(|read| read.song)
    })
    .await
    {
        Ok(Ok(song)) => song,
        Ok(Err(error)) => {
            return problem(
                ProblemCode::InvalidRequest,
                &format!("that file can't be imported: {error}"),
            );
        }
        Err(error) => {
            tracing::error!(%error, "the ProPresenter import stopped");
            return problem(ProblemCode::SongStoreFailed, "see the engine log");
        }
    };
    if let Some(refusal) = refusal(&shared, &caller, [Item::Song(song.id.clone())]).await {
        return refusal;
    }
    let songs = Arc::clone(&shared.songs);
    let added = saved(move || songs.add(song)).await;
    if let Ok(song) = &added {
        tracing::info!(by = caller.id, song = %song.id, "imported a song from ProPresenter");
    }
    stored(added)
}

async fn update(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    query: Result<Query<SongReplace>, QueryRejection>,
    body: Body,
) -> Response {
    let id = match song_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let Ok(Query(SongReplace { was, anyway })) = query else {
        return problem(
            ProblemCode::InvalidRequest,
            "the query takes only was, the digest of the song as it was read, and anyway, true or false",
        );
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
    let standing = shared.songs.find(&id).as_ref().map(macros);
    let standing = standing.unwrap_or_default();
    if let Some(response) = unpointable(&shared, &caller, &macros(&song), &standing) {
        return response;
    }
    if !anyway && let Some(refusal) = boxed_video(&shared, &song, shared.songs.find(&id).as_ref()) {
        return refusal;
    }
    let songs = Arc::clone(&shared.songs);
    let was = was.clone();
    let updated = saved(move || songs.update(song, was.as_deref())).await;
    if let Err(StoreError::Exists(changed)) = &updated {
        return problem(ProblemCode::SongChanged, changed);
    }
    if updated.is_ok() {
        tracing::info!(by = caller.id, song = %id, "updated a song");
    }
    stored(updated)
}

async fn delete(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    _: super::in_use::Unused,
    id: Result<Path<String>, PathRejection>,
) -> Response {
    let id = match song_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let songs = Arc::clone(&shared.songs);
    let gone = id.clone();
    let deleted = saved(move || songs.delete(&gone)).await;
    if deleted.is_ok() {
        tracing::info!(by = caller.id, song = %id, "deleted a song");
    }
    stored(deleted)
}

async fn saved<T: Send + 'static>(
    work: impl FnOnce() -> Result<T, StoreError> + Send + 'static,
) -> Result<T, StoreError> {
    tokio::task::spawn_blocking(work).await.unwrap_or_else(|error| {
        Err(StoreError::Save(anyhow::anyhow!(
            "the save stopped: {error}"
        )))
    })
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
            problem(failed, crate::home::unsaved(error))
        }
    }
}
