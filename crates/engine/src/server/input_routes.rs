//! Cameras, capture cards and NDI sources: listed for a cue to name, checked before one goes
//! live and started once it has.

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use axum::extract::State;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::inputs::{InputId, VideoInputs};
use livepresenter_api::library::Slide;
use livepresenter_api::{Live, ProblemCode, Scope, routes};
use tokio::sync::OwnedMutexGuard;

use super::{Access, Shared, ask, guarded, problem};
use crate::app::{Ticket, UserEvent};
use crate::ffmpeg::Tools;
use crate::inputs;
use crate::render::Scene;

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
    let ndi = Arc::clone(&shared.ndi);
    match tokio::task::spawn_blocking(move || inputs::list(&tools, &ndi)).await {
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
    let ndi = Arc::clone(&shared.ndi);
    match tokio::task::spawn_blocking(move || inputs::connected(&tools, &ndi, &id)).await {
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

/// Starts the live input on the screens, the problem if it didn't. A camera may take a minute to
/// refuse every rate, so the turn is let go once its start is under way: Clear or words go out at once and end the
/// start. One that fails with nothing shown since takes the input off the screens.
pub(super) async fn start(
    shared: &Shared,
    input: Option<InputId>,
    turn: Option<OwnedMutexGuard<()>>,
) -> Option<Response> {
    let input = input?;
    let tools = match tools(shared) {
        Ok(tools) => tools,
        Err(response) => return Some(*response),
    };
    let sessions = shared.player.sessions();
    let ndi = Arc::clone(&shared.ndi);
    let mine = Arc::new(AtomicU64::new(0));
    let session = Arc::clone(&mine);
    let held_by_caller = turn.is_none();
    let turn = Mutex::new(turn);
    let start: crate::video::Starter = Arc::new(move |_| {
        let at = sessions.load(Ordering::Acquire);
        session.store(at, Ordering::Release);
        drop(turn.lock().map(|mut turn| turn.take()));
        let sessions = Arc::clone(&sessions);
        let wanted: inputs::Wanted = Arc::new(move || sessions.load(Ordering::Acquire) == at);
        inputs::start(&tools, &ndi, &input, &wanted)
            .map_err(|error| crate::media::ImportError::Unreadable(format!("{error:#}")))
    });
    let player = Arc::clone(&shared.player);
    let detail = match tokio::task::spawn_blocking(move || player.play_input(start)).await {
        Ok(Ok(_)) => return None,
        Ok(Err(error)) => error.to_string(),
        Err(_) => "starting the input stopped".to_owned(),
    };
    tracing::warn!(%detail, "the input didn't start");
    let _turn = if held_by_caller {
        None
    } else {
        Some(Arc::clone(&shared.live).lock_owned().await)
    };
    if shared.player.sessions().load(Ordering::Acquire) == mine.load(Ordering::Acquire) {
        let ticket = Ticket::default();
        let event = |reply| UserEvent::Show(Live::Nothing, Scene::default(), ticket.clone(), reply);
        let _ = ask(&shared.proxy, Some(&ticket), event).await;
    }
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
