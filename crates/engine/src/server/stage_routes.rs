//! The stage screen's routes: what it shows, as JSON or as a captured frame.

use axum::extract::rejection::{JsonRejection, QueryRejection};
use axum::extract::{Query, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use livepresenter_api::library::{Slide, TimerId};
use livepresenter_api::stage::{StagePreview, StageQuery, StageView};
use livepresenter_api::{Live, ProblemCode, Scope, SlideText, routes};

use super::{Access, Shared, ask, cue_slides, guarded, object_body, problem};
use crate::app::{Shot, UserEvent};

/// Previews are drawn one at a time on the thread that drives the screens, so a flood of them
/// can't hold up what goes live. Another is refused rather than queued.
static PREVIEWS: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(1);

type Asked = Result<Query<StageQuery>, QueryRejection>;
type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
/// The words to draw in place of the live ones: the slide's, then the next slide's.
type Words = (Option<SlideText>, Option<SlideText>);

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    router
        .route(
            routes::STAGE,
            guarded(Access::Scope(Scope::LiveView), get(show)),
        )
        .route(
            routes::STAGE_FRAME,
            guarded(Access::Scope(Scope::LiveView), get(frame)),
        )
        .route(
            routes::STAGE_PREVIEW,
            guarded(Access::Scope(Scope::LiveView), post(preview)),
        )
}

async fn show(State(shared): State<Shared>, asked: Asked) -> Response {
    let timer = match timer(asked) {
        Ok(timer) => timer,
        Err(response) => return *response,
    };
    match view(&shared, timer, None).await {
        Ok(view) => Json(view).into_response(),
        Err(response) => response,
    }
}

async fn frame(State(shared): State<Shared>, asked: Asked) -> Response {
    let timer = match timer(asked) {
        Ok(timer) => timer,
        Err(response) => return *response,
    };
    match view(&shared, timer, None).await {
        Ok(view) => super::frame(&shared, Shot::Stage(view)).await,
        Err(response) => response,
    }
}

async fn preview(State(shared): State<Shared>, body: Body) -> Response {
    let preview = match object_body::<StagePreview>(body) {
        Ok(preview) => preview,
        Err(response) => return *response,
    };
    let Ok(_turn) = PREVIEWS.try_acquire() else {
        return problem(
            ProblemCode::PreviewBusy,
            "one stage preview is drawn at a time; try again once the other finishes",
        );
    };
    let words = (preview.current, preview.next);
    match view(&shared, preview.timer, Some(words)).await {
        Ok(view) => super::frame(&shared, Shot::Stage(view)).await,
        Err(response) => response,
    }
}

fn timer(asked: Asked) -> Result<Option<TimerId>, Box<Response>> {
    let Ok(Query(StageQuery { timer })) = asked else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "name the timer with ?timer=, a timer id; see livepresenter timer list",
        )));
    };
    Ok(timer)
}

/// What the stage shows now, with `instead` in place of the live slide's when given.
async fn view(
    shared: &Shared,
    timer: Option<TimerId>,
    instead: Option<Words>,
) -> Result<StageView, Response> {
    if let Some(id) = &timer
        && shared.timers.find(id).is_none()
    {
        return Err(problem(
            ProblemCode::TimerNotFound,
            &format!("no timer is called {id}; see livepresenter timer list"),
        ));
    }
    let state = ask(&shared.proxy, None, UserEvent::State).await?;
    let (current, next) = match (instead, &state.live) {
        (Some(given), _) => given,
        (None, Live::Text { text, .. }) => (Some(text.clone()), None),
        (None, Live::Cue { cue, index, slide }) => {
            let next = cue_slides(shared, cue).ok().and_then(|slides| {
                let at = usize::try_from(*index).ok()?.checked_add(1)?;
                words(slides.get(at)?)
            });
            (words(slide), next)
        }
        (None, Live::Nothing) => (None, None),
    };
    let timer = state
        .timers
        .into_iter()
        .find(|reading| timer.as_ref().is_none_or(|id| *id == reading.timer));
    let clock = jiff::ZonedDateTime::now().strftime("%-I:%M %p").to_string();
    Ok(StageView {
        current,
        next,
        timer,
        clock,
        shows: state.screens.look.stage,
        note: state.screens.note,
    })
}

fn words(slide: &Slide) -> Option<SlideText> {
    match slide {
        Slide::Text { text, .. } => Some(text.clone()),
        Slide::Page { .. } | Slide::Video { .. } => None,
    }
}
