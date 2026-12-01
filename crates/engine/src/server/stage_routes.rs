//! The stage screen's routes: what it shows, as JSON or as a captured frame.

use axum::extract::rejection::QueryRejection;
use axum::extract::{Query, State};
use axum::http::header;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::library::Slide;
use livepresenter_api::stage::{StageQuery, StageView};
use livepresenter_api::{Live, ProblemCode, Scope, SlideText, routes};

use super::{Access, Shared, ask, cue_slides, guarded, problem};
use crate::app::UserEvent;

type Asked = Result<Query<StageQuery>, QueryRejection>;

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
}

async fn show(State(shared): State<Shared>, asked: Asked) -> Response {
    match view(&shared, asked).await {
        Ok(view) => Json(view).into_response(),
        Err(response) => response,
    }
}

async fn frame(State(shared): State<Shared>, asked: Asked) -> Response {
    let view = match view(&shared, asked).await {
        Ok(view) => view,
        Err(response) => return response,
    };
    match ask(&shared.proxy, None, |reply| {
        UserEvent::Frame(Some(view), reply)
    })
    .await
    {
        Ok(Ok(png)) => ([(header::CONTENT_TYPE, "image/png")], png).into_response(),
        Ok(Err(message)) => {
            tracing::error!(error = message, "stage frame capture failed");
            problem(ProblemCode::FrameFailed, "see the engine log")
        }
        Err(response) => response,
    }
}

async fn view(shared: &Shared, asked: Asked) -> Result<StageView, Response> {
    let Ok(Query(StageQuery { timer })) = asked else {
        return Err(problem(
            ProblemCode::InvalidRequest,
            "name the timer with ?timer=, a timer id; see livepresenter timer list",
        ));
    };
    if let Some(id) = &timer
        && shared.timers.find(id).is_none()
    {
        return Err(problem(
            ProblemCode::TimerNotFound,
            &format!("no timer is called {id}; see livepresenter timer list"),
        ));
    }
    let state = ask(&shared.proxy, None, UserEvent::State).await?;
    let (current, next) = match &state.live {
        Live::Text { text, .. } => (Some(text.clone()), None),
        Live::Cue { cue, index, slide } => {
            let next = cue_slides(shared, cue).ok().and_then(|slides| {
                let at = usize::try_from(*index).ok()?.checked_add(1)?;
                words(slides.get(at)?)
            });
            (words(slide), next)
        }
        Live::Nothing => (None, None),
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
    })
}

fn words(slide: &Slide) -> Option<SlideText> {
    match slide {
        Slide::Text { text, .. } => Some(text.clone()),
        Slide::Page { .. } | Slide::Video { .. } => None,
    }
}
