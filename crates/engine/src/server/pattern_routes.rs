//! Test patterns: one screen shows a grid, bars or white in place of what it draws, for lining up
//! a projector or checking a feed, while the other screens carry on.

use std::sync::Arc;

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::Response;
use axum::routing::post;
use axum::{Json, Router};
use livepresenter_api::screens::{Pattern, ScreenName, ShowPattern};
use livepresenter_api::{ArmedScope, ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, object_body, problem, screens, unarmed_agent};
use crate::app::ScreenOp;
use crate::tokens::Caller;

type Screen = Result<Path<ScreenName>, PathRejection>;
type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::SCREEN_PATTERN,
        guarded(Access::Scope(Scope::LiveControl), post(show).delete(off)),
    )
}

async fn show(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    screen: Screen,
    body: Body,
) -> Response {
    let screen = match named(&shared, &caller, screen) {
        Ok(screen) => screen,
        Err(response) => return *response,
    };
    let ShowPattern { pattern } = match object_body(body) {
        Ok(show) => show,
        Err(response) => return *response,
    };
    put(&shared, &caller, screen, Some(pattern)).await
}

async fn off(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    screen: Screen,
) -> Response {
    match named(&shared, &caller, screen) {
        Ok(screen) => put(&shared, &caller, screen, None).await,
        Err(response) => *response,
    }
}

fn named(shared: &Shared, caller: &Caller, screen: Screen) -> Result<ScreenName, Box<Response>> {
    if let Some(refusal) = unarmed_agent(shared, caller, ArmedScope::LiveControl) {
        return Err(Box::new(refusal));
    }
    screen.map(|Path(screen)| screen).map_err(|_| {
        Box::new(problem(
            ProblemCode::InvalidRequest,
            "a test pattern goes on the audience, stream or stage screen",
        ))
    })
}

async fn put(
    shared: &Shared,
    caller: &Caller,
    screen: ScreenName,
    pattern: Option<Pattern>,
) -> Response {
    let _turn = Arc::clone(&shared.live).lock_owned().await;
    tracing::info!(by = caller.id, ?screen, ?pattern, "test pattern");
    screens(shared, ScreenOp::Pattern(screen, pattern)).await
}
