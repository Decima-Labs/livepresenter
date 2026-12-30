//! The church's own looks' routes, and switching the screens to a look.

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::library::LookId;
use livepresenter_api::screen_looks::{BUILT_IN_LOOKS, BuiltInLook, ScreenLook, ScreenLookList};
use livepresenter_api::screens::Screens;
use livepresenter_api::{ProblemCode, Scope, routes};

use super::song_routes::refused;
use super::touches::{Item, Stored, Touches, refusal};
use super::{Access, Shared, guarded, object_body, problem, screens, stage_layout_routes};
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
            routes::LOOKS,
            read(get(list)).merge(write(Touches::Body, post(add))),
        )
        .route(
            routes::LOOK,
            read(get(show)).merge(write(
                Touches::Named(Stored::Look),
                put(update).delete(remove),
            )),
        )
}

/// The church's own looks in the order it gave them.
pub(super) fn in_order(shared: &Shared) -> Vec<ScreenLook> {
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
/// so a mistyped id is caught when it is saved rather than when it is switched to. One the stored look
/// names already may have been deleted since, so the look can still be renamed or moved.
fn keepable(shared: &Shared, look: ScreenLook) -> Result<ScreenLook, Box<Response>> {
    if let Some(fault) = look.fault() {
        return Err(Box::new(problem(ProblemCode::InvalidRequest, &fault)));
    }
    let stored = shared.looks.find(&look.id);
    let held = stored
        .iter()
        .flat_map(|was| [&was.stage_layout, &was.stage_two_layout]);
    let held: Vec<_> = held.flatten().collect();
    for layout in [&look.stage_layout, &look.stage_two_layout]
        .into_iter()
        .flatten()
        .filter(|id| !held.contains(id))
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

/// Switches the screens to a built-in look, or to one of the church's own with its stage
/// layouts; the languages each screen shows stay as they are. A stage layout deleted since the
/// look was saved leaves that stage screen on its own arrangement.
pub(super) async fn use_look(shared: &Shared, id: &LookId) -> Response {
    if let Some(built_in) = BuiltInLook::find(&id.to_string()) {
        return screens(shared, ScreenOp::Look(built_in.change())).await;
    }
    match find(shared, id) {
        Ok(mut look) => {
            for layout in [&mut look.stage_layout, &mut look.stage_two_layout] {
                if layout
                    .as_ref()
                    .is_some_and(|id| shared.stage_layouts.find(id).is_none())
                {
                    *layout = None;
                }
            }
            screens(shared, ScreenOp::OwnLook(Box::new(look))).await
        }
        Err(response) => *response,
    }
}

/// Every look by id and name, the four built in first, then the church's own in order.
pub(super) fn every(shared: &Shared) -> Vec<(String, String)> {
    BUILT_IN_LOOKS
        .iter()
        .map(|look| (look.id.to_owned(), look.name.to_owned()))
        .chain(
            in_order(shared)
                .into_iter()
                .map(|look| (look.id.to_string(), String::from(look.name))),
        )
        .collect()
}

/// The look the screens show now, by id and name: one of the church's own whose every screen
/// matches, else a built-in one whose audience and stream layers match.
pub(super) fn showing(shared: &Shared, screens: &Screens) -> Option<(String, String)> {
    in_order(shared)
        .into_iter()
        .find(|look| {
            screens.look.audience == look.audience
                && screens.look.stream == look.stream
                && screens.look.stage == look.stage
                && screens.stage_layout == look.stage_layout
                && screens.stage_two_layout == look.stage_two_layout
                && screens.audience_screens == look.audience_screens
                && screens.audience_theme == look.audience_theme
                && screens.stream_theme == look.stream_theme
        })
        .map(|look| (look.id.to_string(), String::from(look.name)))
        .or_else(|| {
            BUILT_IN_LOOKS
                .iter()
                .find(|look| {
                    screens.look.audience == look.audience && screens.look.stream == look.stream
                })
                .map(|look| (look.id.to_owned(), look.name.to_owned()))
        })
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
        Ok(look) => refusal(&shared, &caller, [Item::Look(look.id.clone())])
            .await
            .unwrap_or_else(|| logged(&caller, "added", shared.looks.add(look))),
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
    _: super::in_use::Unused,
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
