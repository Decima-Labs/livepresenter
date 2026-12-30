use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{DefaultBodyLimit, Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use livepresenter_api::library::{Playlist, PlaylistId, TemplateId};
use livepresenter_api::playlist_templates::{PlaylistTemplate, TemplateSave, TemplateUse};
use livepresenter_api::{LIBRARY_BODY_MAX_BYTES, ProblemCode, Scope, routes};

use super::song_routes::refused;
use super::touches::Touches;
use super::{Access, Shared, guarded, object_body, problem};
use crate::shelf::StoreError;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;

pub(super) fn routes() -> Router<Shared> {
    let write = |touches, route| guarded(Access::Library(touches), route);
    let whole = || DefaultBodyLimit::max(LIBRARY_BODY_MAX_BYTES);
    Router::new()
        .route(
            routes::PLAYLIST_TEMPLATES,
            guarded(Access::Scope(Scope::LibraryRead), get(list))
                .merge(write(Touches::Body, post(create).layer(whole()))),
        )
        .route(
            routes::PLAYLIST_TEMPLATE,
            guarded(Access::Scope(Scope::LibraryRead), get(show))
                .merge(write(Touches::Nothing, delete(remove))),
        )
        .route(
            routes::PLAYLIST_TEMPLATE_SAVE,
            write(Touches::Nothing, post(save).layer(whole())),
        )
        .route(
            routes::PLAYLIST_TEMPLATE_USE,
            write(Touches::Body, post(start).layer(whole())),
        )
}

fn template_id(id: Result<String, PathRejection>) -> Result<TemplateId, Box<Response>> {
    let id = id.map_err(|_| {
        Box::new(problem(
            ProblemCode::InvalidRequest,
            "the playlist template id isn't readable",
        ))
    })?;
    TemplateId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

fn playlist_id(id: Result<String, PathRejection>) -> Result<PlaylistId, Box<Response>> {
    super::playlist_routes::playlist_id(id)
}

async fn list(State(shared): State<Shared>) -> Response {
    Json(shared.songs.templates()).into_response()
}

async fn show(State(shared): State<Shared>, id: Id) -> Response {
    let id = match template_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match shared.songs.template(&id) {
        Some(template) => Json(template).into_response(),
        None => problem(
            ProblemCode::TemplateNotFound,
            &format!(
                "no playlist template is called {id}; see livepresenter playlist template list"
            ),
        ),
    }
}

async fn create(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match object_body::<PlaylistTemplate>(body) {
        Ok(template) => logged_template(&caller, "created", shared.songs.template_create(template)),
        Err(response) => *response,
    }
}

async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
) -> Response {
    match template_id(id.map(|Path(id)| id)) {
        Ok(id) => logged_template(&caller, "deleted", shared.songs.template_delete(&id)),
        Err(response) => *response,
    }
}

async fn save(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match playlist_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<TemplateSave>(body) {
        Ok(save) => match shared.songs.playlist(&id) {
            None => problem(
                ProblemCode::PlaylistNotFound,
                &format!("no playlist is called {id}; see livepresenter playlist list"),
            ),
            Some(_) => logged_template(&caller, "saved", shared.songs.template_save(&id, save)),
        },
        Err(response) => *response,
    }
}

async fn start(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match template_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<TemplateUse>(body) {
        Ok(used) => match shared.songs.template(&id) {
            None => problem(
                ProblemCode::TemplateNotFound,
                &format!(
                    "no playlist template is called {id}; see livepresenter playlist template list"
                ),
            ),
            Some(_) => logged_playlist(&caller, "started", shared.songs.template_use(&id, used)),
        },
        Err(response) => *response,
    }
}

fn logged_template(
    caller: &Caller,
    what: &str,
    outcome: Result<PlaylistTemplate, StoreError>,
) -> Response {
    match outcome {
        Ok(template) => {
            tracing::info!(by = caller.id, template = %template.id, "{what} a playlist template");
            Json(template).into_response()
        }
        Err(StoreError::Unknown(why)) if why.contains("playlist is called") => {
            problem(ProblemCode::PlaylistNotFound, &why)
        }
        Err(error) => refused(
            &error,
            [
                ProblemCode::TemplateExists,
                ProblemCode::TemplateNotFound,
                ProblemCode::TemplateLibraryFull,
                ProblemCode::TemplateStoreFailed,
            ],
        ),
    }
}

fn logged_playlist(caller: &Caller, what: &str, outcome: Result<Playlist, StoreError>) -> Response {
    match outcome {
        Ok(playlist) => {
            tracing::info!(by = caller.id, playlist = %playlist.id, "{what} a playlist from a template");
            Json(playlist).into_response()
        }
        Err(StoreError::Unknown(why)) if why.contains("playlist template") => {
            problem(ProblemCode::TemplateNotFound, &why)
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
