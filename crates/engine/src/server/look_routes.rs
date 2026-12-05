//! The church's own looks' routes.

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::library::LookId;
use livepresenter_api::screen_looks::{ScreenLook, ScreenLookList};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::song_routes::refused;
use super::{Access, Shared, guarded, object_body, problem, stage_layout_routes};
use crate::shelf::StoreError;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;

pub(super) fn routes() -> Router<Shared> {
    let read = |route| guarded(Access::Scope(Scope::LibraryRead), route);
    let write = |route| guarded(Access::Scope(Scope::LibraryWrite), route);
    Router::new()
        .route(routes::LOOKS, read(get(list)).merge(write(post(add))))
        .route(
            routes::LOOK,
            read(get(show)).merge(write(put(update).delete(remove))),
        )
}

/// The church's own looks in the order it gave them.
fn in_order(shared: &Shared) -> Vec<ScreenLook> {
    let mut looks = shared.looks.all();
    looks.sort_by(|a, b| (a.place, &a.id).cmp(&(b.place, &b.id)));
    looks
}

fn find(shared: &Shared, id: &LookId) -> Result<ScreenLook, Box<Response>> {
    shared.looks.find(id).ok_or_else(|| {
        Box::new(problem(
            ProblemCode::LookNotFound,
            &format!("no look is called {id}; see livepresenter look list"),
        ))
    })
}

/// The look, if its id isn't a built-in look's and the stage layouts it uses are stored ones,
/// so a mistyped id is caught when it is saved rather than when it is switched to.
fn keepable(shared: &Shared, look: ScreenLook) -> Result<ScreenLook, Box<Response>> {
    if let Some(fault) = look.fault() {
        return Err(Box::new(problem(ProblemCode::InvalidRequest, &fault)));
    }
    for layout in [&look.stage_layout, &look.stage_two_layout]
        .into_iter()
        .flatten()
    {
        stage_layout_routes::find(shared, layout)?;
    }
    Ok(look)
}

fn look_id(id: Id) -> Result<LookId, Box<Response>> {
    let Ok(Path(id)) = id else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the look id isn't readable",
        )));
    };
    LookId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

async fn list(State(shared): State<Shared>) -> Json<ScreenLookList> {
    Json(ScreenLookList {
        looks: in_order(&shared),
    })
}

async fn show(State(shared): State<Shared>, id: Id) -> Response {
    match look_id(id).and_then(|id| find(&shared, &id)) {
        Ok(look) => Json(look).into_response(),
        Err(response) => *response,
    }
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match object_body::<ScreenLook>(body).and_then(|look| keepable(&shared, look)) {
        Ok(look) => logged(&caller, "added", shared.looks.add(look)),
        Err(response) => *response,
    }
}

async fn update(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match look_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<ScreenLook>(body).and_then(|look| keepable(&shared, look)) {
        Ok(look) if look.id != id => problem(
            ProblemCode::InvalidRequest,
            "the id in the body must be the one in the path",
        ),
        Ok(look) => logged(&caller, "updated", shared.looks.update(look)),
        Err(response) => *response,
    }
}

async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
) -> Response {
    match look_id(id) {
        Ok(id) => logged(&caller, "deleted", shared.looks.delete(&id)),
        Err(response) => *response,
    }
}

fn logged(caller: &Caller, what: &str, outcome: Result<ScreenLook, StoreError>) -> Response {
    match outcome {
        Ok(look) => {
            tracing::info!(by = caller.id, look = %look.id, "{what} a look");
            Json(look).into_response()
        }
        Err(error) => refused(
            &error,
            [
                ProblemCode::LookExists,
                ProblemCode::LookNotFound,
                ProblemCode::LookLibraryFull,
                ProblemCode::LookStoreFailed,
            ],
        ),
    }
}
