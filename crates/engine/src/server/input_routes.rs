//! Cameras and capture cards: listed for a cue to name, checked before one goes live and started
//! once it has.

use std::sync::Arc;

use axum::extract::State;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::inputs::{InputId, VideoInputs};
use livepresenter_api::library::Slide;
use livepresenter_api::{Live, ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, problem};
use crate::ffmpeg::Tools;
use crate::inputs;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::INPUTS,
        guarded(Access::Scope(Scope::LiveView), get(list)),
    )
}

async fn list(State(shared): State<Shared>) -> Response {
    let tools = match tools(&shared) {
        Ok(tools) => tools,
        Err(response) => return *response,
    };
    match tokio::task::spawn_blocking(move || inputs::list(&tools)).await {
        Ok(Ok(inputs)) => Json(VideoInputs { inputs }).into_response(),
        Ok(Err(error)) => listing_failed(&error),
        Err(_) => problem(ProblemCode::InputListFailed, "the input list stopped"),
    }
}

/// The input the live cue shows, refused before anything on the screens changes when it isn't
/// connected.
pub(super) async fn check(shared: &Shared, live: &Live) -> Result<Option<InputId>, Box<Response>> {
    let Live::Cue {
        slide: Slide::Input { input },
        ..
    } = live
    else {
        return Ok(None);
    };
    let tools = tools(shared)?;
    let id = input.clone();
    match tokio::task::spawn_blocking(move || inputs::connected(&tools, &id)).await {
        Ok(Ok(true)) => Ok(Some(input.clone())),
        Ok(Ok(false)) => Err(Box::new(problem(
            ProblemCode::InputNotConnected,
            &format!("{input} isn't connected; see livepresenter input list"),
        ))),
        Ok(Err(error)) => Err(Box::new(listing_failed(&error))),
        Err(_) => Err(Box::new(problem(
            ProblemCode::InputListFailed,
            "the input list stopped",
        ))),
    }
}

/// Starts the live input on the screens, the problem if it didn't.
pub(super) async fn start(shared: &Shared, input: Option<InputId>) -> Option<Response> {
    let input = input?;
    let tools = match tools(shared) {
        Ok(tools) => tools,
        Err(response) => return Some(*response),
    };
    let player = Arc::clone(&shared.player);
    let start: crate::video::Starter = Arc::new(move |_| {
        inputs::start(&tools, &input)
            .map_err(|error| crate::media::ImportError::Unreadable(format!("{error:#}")))
    });
    let detail = match tokio::task::spawn_blocking(move || player.play_input(start)).await {
        Ok(Ok(_)) => return None,
        Ok(Err(error)) => error.to_string(),
        Err(_) => "starting the input stopped".to_owned(),
    };
    tracing::warn!(%detail, "the input didn't start");
    Some(problem(ProblemCode::InputFailed, &detail))
}

fn tools(shared: &Shared) -> Result<Tools, Box<Response>> {
    shared.media.tools().map_err(|_| {
        Box::new(problem(
            ProblemCode::MediaToolsMissing,
            "this engine has no LGPL FFmpeg to read cameras and capture cards with",
        ))
    })
}

fn listing_failed(error: &anyhow::Error) -> Response {
    tracing::warn!("the inputs couldn't be listed: {error:#}");
    problem(ProblemCode::InputListFailed, &format!("{error:#}"))
}
