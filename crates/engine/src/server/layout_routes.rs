//! The stored layouts' routes.

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::layouts::{Content, Layout, LayoutList, LayoutPreview};
use livepresenter_api::library::{LayoutId, Slide};
use livepresenter_api::{Live, ProblemCode, Scope, SlideText, ThemeId, routes};

use super::song_routes::refused;
use super::touches::{Item, Stored, Touches, refusal};
use super::{Access, Shared, ask, find_theme, guarded, object_body, place, problem};
use crate::app::{Ticket, UserEvent};
use crate::render::Scene;
use crate::shelf::StoreError;
use crate::tokens::Caller;

/// Previews are drawn one at a time on the thread that drives the screens, so a flood of them
/// from a library reader can't hold up what goes live. Another is refused rather than queued.
static PREVIEWS: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(1);

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;

pub(super) fn routes() -> Router<Shared> {
    let read = |route| guarded(Access::Scope(Scope::LibraryRead), route);
    let write = |touches, route| guarded(Access::Library(touches), route);
    Router::new()
        .route(
            routes::LAYOUTS,
            read(get(list)).merge(write(Touches::Body, post(add))),
        )
        .route(
            routes::LAYOUT,
            read(get(show)).merge(write(
                Touches::Named(Stored::Layout),
                put(update).delete(remove),
            )),
        )
        .route(routes::LAYOUT_PREVIEW, read(post(preview)))
}

/// The stored layout called `id`.
pub(super) fn find(shared: &Shared, id: &LayoutId) -> Result<Layout, Box<Response>> {
    shared.layouts.find(id).ok_or_else(|| {
        Box::new(problem(
            ProblemCode::LayoutNotFound,
            &format!("no layout is called {id}; see livepresenter layout list"),
        ))
    })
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
    stills(shared, &layout)?;
    Ok(layout)
}

fn stills(shared: &Shared, layout: &Layout) -> Result<(), Box<Response>> {
    for item in layout.items.items() {
        let Content::Media { media, .. } = &item.content else {
            continue;
        };
        match shared.media.slides(media).as_deref() {
            Some([Slide::Page { .. }, ..]) => {}
            Some([]) => {
                return Err(Box::new(problem(
                    ProblemCode::InvalidRequest,
                    &format!("{media} is sound; a layout places images and presentation pages"),
                )));
            }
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
    Ok(())
}

async fn preview(State(shared): State<Shared>, body: Body) -> Response {
    let preview = match object_body::<LayoutPreview>(body) {
        Ok(preview) => preview,
        Err(response) => return *response,
    };
    if let Err(response) = stills(&shared, &preview.layout) {
        return *response;
    }
    let Ok(_turn) = PREVIEWS.try_acquire() else {
        return problem(
            ProblemCode::PreviewBusy,
            "one layout preview is drawn at a time; try again once the other finishes",
        );
    };
    let look = match find_theme(&shared, &preview.theme.unwrap_or_else(ThemeId::plain)) {
        Ok(look) => look,
        Err(response) => return *response,
    };
    let text = match preview.text {
        Some(text) => text,
        None => match SlideText::try_from("The words of each slide go here".to_owned()) {
            Ok(text) => text,
            Err(error) => return problem(ProblemCode::InvalidRequest, &error.to_string()),
        },
    };
    let live = Live::Text {
        text,
        theme: look.id.clone(),
        layout: Some(preview.layout.id.clone()),
    };
    let placed = match place(&shared, preview.layout.items).await {
        Ok(placed) => placed,
        Err(response) => return *response,
    };
    let scene = Scene {
        look: Some(look),
        picture: None,
        placed: Some(placed),
        ..Scene::default()
    };
    let ticket = Ticket::default();
    match ask(&shared.proxy, Some(&ticket), |reply| {
        UserEvent::Preview(live, scene, ticket.clone(), reply)
    })
    .await
    {
        Ok(Ok(capture)) => super::png_response(capture, "drawing a layout preview failed").await,
        Ok(Err(message)) => {
            tracing::error!(error = message, "drawing a layout preview failed");
            problem(ProblemCode::FrameFailed, "see the engine log")
        }
        Err(response) => response,
    }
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
    match find(&shared, &id) {
        Ok(layout) => Json(layout).into_response(),
        Err(response) => *response,
    }
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match placed(&shared, body) {
        Ok(layout) => refusal(&shared, &caller, [Item::Layout(layout.id.clone())])
            .await
            .unwrap_or_else(|| logged(&caller, "added", shared.layouts.add(layout))),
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
    _: super::in_use::Unused,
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
