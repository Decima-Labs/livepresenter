use axum::extract::rejection::{JsonRejection, PathRejection, QueryRejection};
use axum::extract::{Extension, Path, Query, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, put};
use axum::{Json, Router};
use livepresenter_api::displays::AudienceScreenChoice;
use livepresenter_api::library::ScreenId;
use livepresenter_api::screens::{AddAudienceScreen, FrameQuery};
use livepresenter_api::{ArmedScope, ProblemCode, Scope, routes};

use super::{Access, Shared, ask, guarded, object_body, problem, unarmed_agent};
use crate::app::{AudienceScreenOp, Shot, UserEvent};
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;
type FrameAsked = Result<Query<FrameQuery>, QueryRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new()
        .route(
            routes::AUDIENCE_SCREENS,
            guarded(Access::Scope(Scope::LiveView), get(list)).merge(guarded(
                Access::Scope(Scope::OutputsAdmin),
                axum::routing::post(add),
            )),
        )
        .route(
            routes::AUDIENCE_SCREEN,
            guarded(Access::Scope(Scope::OutputsAdmin), put(choose)).merge(guarded(
                Access::Scope(Scope::OutputsAdmin),
                axum::routing::delete(remove),
            )),
        )
        .route(
            routes::AUDIENCE_SCREEN_FRAME,
            guarded(Access::Scope(Scope::LiveView), get(frame)),
        )
}

async fn list(State(shared): State<Shared>) -> Response {
    match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => Json(state).into_response(),
        Err(response) => response,
    }
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    let add: AddAudienceScreen = match object_body(body) {
        Ok(add) => add,
        Err(response) => return *response,
    };
    match ask(&shared.proxy, None, |reply| {
        UserEvent::AudienceScreen(AudienceScreenOp::Add(add), reply)
    })
    .await
    {
        Ok(Ok(state)) => Json(state).into_response(),
        Ok(Err((code, detail))) => problem(code, &detail),
        Err(response) => response,
    }
}

async fn choose(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    let Ok(Path(id)) = id else {
        return problem(ProblemCode::InvalidRequest, "the screen id isn't readable");
    };
    let Ok(id) = ScreenId::try_from(id) else {
        return problem(ProblemCode::InvalidRequest, "the screen id isn't readable");
    };
    let choice: AudienceScreenChoice = match object_body(body) {
        Ok(choice) => choice,
        Err(response) => return *response,
    };
    if choice.id != id {
        return problem(
            ProblemCode::InvalidRequest,
            "the id in the body must be the one in the path",
        );
    }
    match ask(&shared.proxy, None, |reply| {
        UserEvent::AudienceScreen(AudienceScreenOp::Choose(choice), reply)
    })
    .await
    {
        Ok(Ok(state)) => Json(state).into_response(),
        Ok(Err((code, detail))) => problem(code, &detail),
        Err(response) => response,
    }
}

async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    let Ok(Path(id)) = id else {
        return problem(ProblemCode::InvalidRequest, "the screen id isn't readable");
    };
    let Ok(id) = ScreenId::try_from(id) else {
        return problem(ProblemCode::InvalidRequest, "the screen id isn't readable");
    };
    match ask(&shared.proxy, None, |reply| {
        UserEvent::AudienceScreen(AudienceScreenOp::Remove(id), reply)
    })
    .await
    {
        Ok(Ok(state)) => Json(state).into_response(),
        Ok(Err((code, detail))) => problem(code, &detail),
        Err(response) => response,
    }
}

async fn frame(State(shared): State<Shared>, id: Id, asked: FrameAsked) -> Response {
    let Ok(Path(id)) = id else {
        return problem(ProblemCode::InvalidRequest, "the screen id isn't readable");
    };
    let Ok(id) = ScreenId::try_from(id) else {
        return problem(ProblemCode::InvalidRequest, "the screen id isn't readable");
    };
    let Ok(Query(FrameQuery { settled, width })) = asked else {
        return problem(
            ProblemCode::InvalidRequest,
            "ask ?settled=true for a screen that has finished moving, ?width= for a smaller picture, or nothing for it as it is",
        );
    };
    match ask(&shared.proxy, None, |reply| {
        UserEvent::Frame(Shot::AudienceScreen(id), width, reply)
    })
    .await
    {
        Ok(Ok(capture)) if settled && capture.moving() => problem(
            ProblemCode::StillMoving,
            "the screen is still moving to the next slide; ask again",
        ),
        Ok(Ok(capture)) => super::png_response(capture, "frame capture failed").await,
        Ok(Err(message)) => {
            tracing::error!(error = message, "frame capture failed");
            problem(ProblemCode::FrameFailed, "see the engine log")
        }
        Err(response) => response,
    }
}
