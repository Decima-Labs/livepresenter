//! The stored layouts' routes.

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::layouts::{Content, Layout, LayoutList};
use livepresenter_api::library::{LayoutId, Slide};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::song_routes::refused;
use super::{Access, Shared, guarded, object_body, problem};
use crate::shelf::StoreError;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    let read = |route| guarded(Access::Scope(Scope::LibraryRead), route);
    let write = |route| guarded(Access::Scope(Scope::LibraryWrite), route);
    router
        .route(routes::LAYOUTS, read(get(list)).merge(write(post(add))))
        .route(
            routes::LAYOUT,
            read(get(show)).merge(write(put(update).delete(remove))),
        )
}

fn layout_id(id: Id) -> Result<LayoutId, Box<Response>> {
    let Ok(Path(id)) = id else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the layout id isn't readable",
        )));
    };
    LayoutId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

/// The layout, once every picture it places is a still in the media library.
fn placed(shared: &Shared, body: Body) -> Result<Layout, Box<Response>> {
    let layout = object_body::<Layout>(body)?;
    for item in layout.items.items() {
        let Content::Media { media, .. } = &item.content else {
            continue;
        };
        match shared.media.slides(media).as_deref() {
            Some([Slide::Page { .. }, ..]) => {}
            Some(_) => {
                return Err(Box::new(problem(
                    ProblemCode::InvalidRequest,
                    &format!("{media} is a video; a layout places images and presentation pages"),
                )));
            }
            None => {
                return Err(Box::new(problem(
                    ProblemCode::MediaNotFound,
                    &format!("no media is called {media}; see livepresenter media list"),
                )));
            }
        }
    }
    Ok(layout)
}

async fn list(State(shared): State<Shared>) -> Json<LayoutList> {
    Json(LayoutList {
        layouts: shared.layouts.all(),
    })
}

async fn show(State(shared): State<Shared>, id: Id) -> Response {
    let id = match layout_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    shared.layouts.find(&id).map_or_else(
        || {
            problem(
                ProblemCode::LayoutNotFound,
                &format!("no layout is called {id}; see livepresenter layout list"),
            )
        },
        |layout| Json(layout).into_response(),
    )
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match placed(&shared, body) {
        Ok(layout) => logged(&caller, "added", shared.layouts.add(layout)),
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
    match placed(&shared, body) {
        Ok(layout) if layout.id != id => problem(
            ProblemCode::InvalidRequest,
            "the id in the body must be the one in the path",
        ),
        Ok(layout) => logged(&caller, "updated", shared.layouts.update(layout)),
        Err(response) => *response,
    }
}

async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
) -> Response {
    match layout_id(id) {
        Ok(id) => logged(&caller, "deleted", shared.layouts.delete(&id)),
        Err(response) => *response,
    }
}

fn logged(caller: &Caller, what: &str, outcome: Result<Layout, StoreError>) -> Response {
    match outcome {
        Ok(layout) => {
            tracing::info!(by = caller.id, layout = %layout.id, "{what} a layout");
            Json(layout).into_response()
        }
        Err(error) => refused(
            &error,
            [
                ProblemCode::LayoutExists,
                ProblemCode::LayoutNotFound,
                ProblemCode::LayoutLibraryFull,
                ProblemCode::LayoutStoreFailed,
            ],
        ),
    }
}
