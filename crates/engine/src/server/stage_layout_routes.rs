//! The stored stage layouts' routes.

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::library::StageLayoutId;
use livepresenter_api::stage_layouts::{StageLayout, StageLayoutList};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::song_routes::refused;
use super::touches::{Item, Stored, Touches, refusal};
use super::{Access, Shared, guarded, object_body, problem, screens};
use crate::app::ScreenOp;
use crate::shelf::StoreError;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;

pub(super) fn routes() -> Router<Shared> {
    let read = |route| guarded(Access::Scope(Scope::LibraryRead), route);
    let write = |touches, route| guarded(Access::Library(touches), route);
    Router::new()
        .route(
            routes::STAGE_LAYOUTS,
            read(get(list)).merge(write(Touches::Body, post(add))),
        )
        .route(
            routes::STAGE_LAYOUT,
            read(get(show)).merge(write(
                Touches::Named(Stored::StageLayout),
                put(update).delete(remove),
            )),
        )
}

/// The stored stage layout called `id`.
pub(super) fn find(shared: &Shared, id: &StageLayoutId) -> Result<StageLayout, Box<Response>> {
    shared.stage_layouts.find(id).ok_or_else(|| {
        Box::new(problem(
            ProblemCode::StageLayoutNotFound,
            &format!("no stage layout is called {id}; see livepresenter stage-layout list"),
        ))
    })
}

/// The layout, if the timer its timer box shows is a stored one, so a mistyped id is caught
/// when it is saved rather than as a blank box during the service.
fn known_timer(shared: &Shared, layout: StageLayout) -> Result<StageLayout, Box<Response>> {
    if let Some(id) = layout
        .timer_ids()
        .find(|id| shared.timers.find(id).is_none())
    {
        return Err(Box::new(problem(
            ProblemCode::TimerNotFound,
            &format!("no timer is called {id}; see livepresenter timer list"),
        )));
    }
    Ok(layout)
}

fn layout_id(id: Id) -> Result<StageLayoutId, Box<Response>> {
    let Ok(Path(id)) = id else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the stage layout id isn't readable",
        )));
    };
    StageLayoutId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

async fn list(State(shared): State<Shared>) -> Json<StageLayoutList> {
    Json(StageLayoutList {
        layouts: shared.stage_layouts.all(),
    })
}

async fn show(State(shared): State<Shared>, id: Id) -> Response {
    match layout_id(id).and_then(|id| find(&shared, &id)) {
        Ok(layout) => Json(layout).into_response(),
        Err(response) => *response,
    }
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match object_body::<StageLayout>(body).and_then(|layout| known_timer(&shared, layout)) {
        Ok(layout) => refusal(&shared, &caller, [Item::StageLayout(layout.id.clone())])
            .await
            .unwrap_or_else(|| logged(&caller, "added", shared.stage_layouts.add(layout))),
        Err(response) => *response,
    }
}

async fn update(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match layout_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<StageLayout>(body).and_then(|layout| known_timer(&shared, layout)) {
        Ok(layout) if layout.id != id => problem(
            ProblemCode::InvalidRequest,
            "the id in the body must be the one in the path",
        ),
        Ok(layout) => logged(&caller, "updated", shared.stage_layouts.update(layout)),
        Err(response) => *response,
    }
}

/// Deletes a stage layout; the stage screen goes back to its own arrangement if it used it.
async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    _: super::in_use::Unused,
    id: Id,
) -> Response {
    let id = match layout_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let response = logged(&caller, "deleted", shared.stage_layouts.delete(&id));
    if response.status().is_success() {
        let _ = screens(&shared, ScreenOp::StageLayoutGone(id)).await;
    }
    response
}

fn logged(caller: &Caller, what: &str, outcome: Result<StageLayout, StoreError>) -> Response {
    match outcome {
        Ok(layout) => {
            tracing::info!(by = caller.id, stage_layout = %layout.id, "{what} a stage layout");
            Json(layout).into_response()
        }
        Err(error) => refused(
            &error,
            [
                ProblemCode::StageLayoutExists,
                ProblemCode::StageLayoutNotFound,
                ProblemCode::StageLayoutLibraryFull,
                ProblemCode::StageLayoutStoreFailed,
            ],
        ),
    }
}
