//! The Mac's displays and which one each screen goes to.

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, put};
use axum::{Json, Router};
use livepresenter_api::displays::{DisplayChoice, Placement, display_id_fault};
use livepresenter_api::{ArmedScope, ProblemCode, Scope, routes};

use super::{Access, Shared, ask, guarded, object_body, problem, unarmed_agent};
use crate::app::UserEvent;
use crate::tokens::Caller;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::SCREEN_DISPLAYS,
        guarded(Access::Scope(Scope::LiveView), get(list))
            .merge(guarded(Access::Scope(Scope::OutputsAdmin), put(choose))),
    )
}

async fn list(State(shared): State<Shared>) -> Response {
    answer(&shared, None).await
}

async fn choose(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    let choice: DisplayChoice = match object_body(body) {
        Ok(choice) => choice,
        Err(response) => return *response,
    };
    if let Placement::Display { display, .. } = &choice.placement
        && let Some(fault) = display_id_fault(display)
    {
        return problem(ProblemCode::InvalidRequest, fault);
    }
    tracing::info!(by = caller.id, "choosing a screen's display");
    answer(&shared, Some(choice)).await
}

async fn answer(shared: &Shared, choice: Option<DisplayChoice>) -> Response {
    match ask(&shared.proxy, None, |reply| {
        UserEvent::Displays(choice, reply)
    })
    .await
    {
        Ok(Ok(displays)) => Json(displays).into_response(),
        Ok(Err((code, detail))) => problem(code, &detail),
        Err(response) => response,
    }
}
