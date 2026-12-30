//! The playlists' routes: a service's running order, built and reordered a cue at a time.

use std::collections::BTreeSet;
use std::sync::Arc;

use axum::extract::rejection::{JsonRejection, PathRejection, QueryRejection};
use axum::extract::{DefaultBodyLimit, Extension, Path, Query, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use livepresenter_api::library::{Cue, MacroId, Playlist, PlaylistId};
use livepresenter_api::playlists::{
    PlaylistAdd, PlaylistFolder, PlaylistMove, PlaylistName, PlaylistRemove, PlaylistReplace,
    PlaylistTheme,
};
use livepresenter_api::{LIBRARY_BODY_MAX_BYTES, ProblemCode, Scope, routes};

use super::macro_routes::unpointable;
use super::song_routes::{refused, saved};
use super::touches::{Item, Stored, Touches, goes_on, refusal};
use super::{Access, Shared, guarded, object_body, problem};
use crate::shelf::StoreError;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;
type Place = Result<Path<(String, u32)>, PathRejection>;

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    let write = |touches, route| guarded(Access::Library(touches), route);
    router
        .route(
            routes::PLAYLISTS,
            write(
                Touches::Body,
                post(create).layer(DefaultBodyLimit::max(LIBRARY_BODY_MAX_BYTES)),
            ),
        )
        .route(
            routes::PLAYLIST,
            guarded(Access::Scope(Scope::LibraryRead), get(show))
                .merge(write(Touches::Named(Stored::Playlist), delete(remove))),
        )
        .route(
            routes::PLAYLIST_ITEMS,
            write(Touches::Named(Stored::Playlist), post(add)),
        )
        .route(
            routes::PLAYLIST_ITEM,
            write(
                Touches::Named(Stored::Playlist),
                delete(take_out).put(replace),
            ),
        )
        .route(
            routes::PLAYLIST_MOVE,
            write(Touches::Named(Stored::Playlist), post(reorder)),
        )
        .route(routes::PLAYLIST_FOLDER, write(Touches::Nothing, post(file)))
        .route(routes::PLAYLIST_NAME, write(Touches::Nothing, post(rename)))
        .route(
            routes::PLAYLIST_THEME,
            write(Touches::Named(Stored::Playlist), post(dress)),
        )
}

pub(super) fn playlist_id(id: Result<String, PathRejection>) -> Result<PlaylistId, Box<Response>> {
    let id = id.map_err(|_| {
        Box::new(problem(
            ProblemCode::InvalidRequest,
            "the playlist id isn't readable",
        ))
    })?;
    PlaylistId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

async fn show(State(shared): State<Shared>, id: Id) -> Response {
    let id = match playlist_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match shared.songs.playlist(&id) {
        Some(playlist) => Json(playlist).into_response(),
        None => problem(
            ProblemCode::PlaylistNotFound,
            &format!("no playlist is called {id}; see livepresenter playlist list"),
        ),
    }
}

/// The macros these items run as they go up.
fn macros(items: &[Cue]) -> BTreeSet<MacroId> {
    items.iter().filter_map(Cue::cue_macro).cloned().collect()
}

/// Refuses an agent an item that puts the next one up by itself in the playlist a person is
/// stepping through, unless it may run the screens now.
async fn taking_over(
    shared: &Shared,
    caller: &Caller,
    id: &PlaylistId,
    items: &[Cue],
) -> Option<Response> {
    let goes = items.iter().any(goes_on);
    refusal(shared, caller, goes.then(|| Item::LivePlaylist(id.clone()))).await
}

async fn create(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let playlist: Playlist = match object_body(body) {
        Ok(playlist) => playlist,
        Err(response) => return *response,
    };
    let id = &playlist.id;
    let same = refusal(&shared, &caller, [Item::Playlist(id.clone())]).await;
    if let Some(refusal) = same.or(taking_over(&shared, &caller, id, &playlist.items).await) {
        return refusal;
    }
    let none = BTreeSet::new();
    if let Some(response) = unpointable(&shared, &caller, &macros(&playlist.items), &none) {
        return response;
    }
    let songs = Arc::clone(&shared.songs);
    logged(
        &caller,
        "created",
        saved(move || songs.playlist_create(playlist)).await,
    )
}

async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    _: super::in_use::Unused,
    id: Id,
) -> Response {
    match playlist_id(id.map(|Path(id)| id)) {
        Ok(id) => {
            let songs = Arc::clone(&shared.songs);
            logged(
                &caller,
                "deleted",
                saved(move || songs.playlist_delete(&id)).await,
            )
        }
        Err(response) => *response,
    }
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match playlist_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<PlaylistAdd>(body) {
        Ok(add) => {
            let items = std::slice::from_ref(&add.cue);
            if let Some(refusal) = taking_over(&shared, &caller, &id, items).await {
                return refusal;
            }
            let named = macros(items);
            if let Some(response) = unpointable(&shared, &caller, &named, &BTreeSet::new()) {
                return response;
            }
            let songs = Arc::clone(&shared.songs);
            logged(
                &caller,
                "added to",
                saved(move || songs.playlist_add(&id, add)).await,
            )
        }
        Err(response) => *response,
    }
}

async fn take_out(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    path: Place,
    query: Result<Query<PlaylistRemove>, QueryRejection>,
) -> Response {
    let (id, at) = match place(path) {
        Ok(place) => place,
        Err(response) => return *response,
    };
    let Ok(Query(PlaylistRemove { was })) = query else {
        return problem(
            ProblemCode::InvalidRequest,
            "the query takes only was, the cue expected at that place, as JSON",
        );
    };
    let Ok(was) = was.map(|was| serde_json::from_str::<Cue>(&was)).transpose() else {
        return problem(ProblemCode::InvalidRequest, "was isn't a cue as JSON");
    };
    let songs = Arc::clone(&shared.songs);
    logged(
        &caller,
        "removed from",
        saved(move || songs.playlist_remove(&id, at, was.as_ref())).await,
    )
}

async fn replace(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    path: Place,
    body: Body,
) -> Response {
    let (id, at) = match place(path) {
        Ok(place) => place,
        Err(response) => return *response,
    };
    match object_body::<PlaylistReplace>(body) {
        Ok(to) => {
            let items = std::slice::from_ref(&to.cue);
            if let Some(refusal) = taking_over(&shared, &caller, &id, items).await {
                return refusal;
            }
            let named = macros(items);
            let standing = shared.songs.playlist(&id).map(|held| macros(&held.items));
            if let Some(response) =
                unpointable(&shared, &caller, &named, &standing.unwrap_or_default())
            {
                return response;
            }
            let songs = Arc::clone(&shared.songs);
            logged(
                &caller,
                "changed an item in",
                saved(move || songs.playlist_replace(&id, at, to)).await,
            )
        }
        Err(response) => *response,
    }
}

fn place(path: Place) -> Result<(PlaylistId, u32), Box<Response>> {
    let Ok(Path((id, at))) = path else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the path names a playlist and a place in it, counting from 0",
        )));
    };
    Ok((playlist_id(Ok(id))?, at))
}

async fn reorder(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match playlist_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<PlaylistMove>(body) {
        Ok(step) => {
            let songs = Arc::clone(&shared.songs);
            logged(
                &caller,
                "reordered",
                saved(move || songs.playlist_move(&id, &step)).await,
            )
        }
        Err(response) => *response,
    }
}

async fn dress(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match playlist_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<PlaylistTheme>(body) {
        Ok(to) => {
            let songs = Arc::clone(&shared.songs);
            logged(
                &caller,
                "themed",
                saved(move || songs.playlist_theme(&id, &to)).await,
            )
        }
        Err(response) => *response,
    }
}

async fn file(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match playlist_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<PlaylistFolder>(body) {
        Ok(to) => {
            let songs = Arc::clone(&shared.songs);
            logged(
                &caller,
                "filed",
                saved(move || songs.playlist_file(&id, to)).await,
            )
        }
        Err(response) => *response,
    }
}

async fn rename(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match playlist_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<PlaylistName>(body) {
        Ok(to) => {
            let songs = Arc::clone(&shared.songs);
            logged(
                &caller,
                "renamed",
                saved(move || songs.playlist_rename(&id, to.name)).await,
            )
        }
        Err(response) => *response,
    }
}

fn logged(caller: &Caller, what: &str, outcome: Result<Playlist, StoreError>) -> Response {
    match outcome {
        Ok(playlist) => {
            tracing::info!(by = caller.id, playlist = %playlist.id, "{what} a playlist");
            Json(playlist).into_response()
        }
        Err(error) => refused(
            &error,
            [
                ProblemCode::PlaylistExists,
                ProblemCode::PlaylistNotFound,
                ProblemCode::PlaylistLibraryFull,
                ProblemCode::PlaylistStoreFailed,
            ],
        ),
    }
}
