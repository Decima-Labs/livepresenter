//! Cameras, capture cards and NDI sources: listed for a cue to name, checked before one goes
//! live and started once it has.

use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, PoisonError};
use std::time::Duration;

use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use livepresenter_api::inputs::{CameraAccess, InputId, VideoInputs};
use livepresenter_api::library::{Cue, Slide};
use livepresenter_api::{ArmedScope, Live, LiveCmd, ProblemCode, Scope, routes};
use livepresenter_decklink_sys::access::Device;

use super::{
    Access, Shared, Turn, ask, cue_macros, follow_routes, following, guarded, holding, problem,
    reclaim, remember_cleared, unarmed_agent,
};
use crate::access;
use crate::app::{Ticket, UserEvent};
use crate::ffmpeg::Tools;
use crate::inputs;
use crate::tokens::Caller;

/// How often an input that stopped while live is looked for.
const LOST_LOOK: Duration = Duration::from_secs(2);

pub(super) fn routes() -> Router<Shared> {
    Router::new()
        .route(
            routes::INPUTS,
            guarded(Access::Scope(Scope::LiveView), get(list)),
        )
        .route(
            routes::INPUT_ACCESS,
            guarded(Access::Scope(Scope::LiveView), get(allowed))
                .merge(guarded(Access::Scope(Scope::OutputsAdmin), post(allow))),
        )
}

async fn allowed() -> Response {
    match tokio::task::spawn_blocking(|| access::status(Device::Camera)).await {
        Ok(access) => Json(CameraAccess { access }).into_response(),
        Err(_) => problem(ProblemCode::InputListFailed, "macOS's answer wasn't read"),
    }
}

async fn allow(State(shared): State<Shared>, Extension(caller): Extension<Caller>) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    access::ask(Device::Camera);
    allowed().await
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
/// connected or macOS doesn't allow the camera.
pub(super) async fn check(shared: &Shared, live: &Live) -> Result<Option<InputId>, Box<Response>> {
    let Some(input) = shown(live) else {
        return Ok(None);
    };
    usable(shared, input).await?;
    Ok(Some(input.clone()))
}

/// The input what is live shows, if it shows one.
pub(super) fn shown(live: &Live) -> Option<&InputId> {
    match live {
        Live::Cue {
            slide: Slide::Input { input },
            ..
        } => Some(input),
        Live::Cue { .. } | Live::Text { .. } | Live::Nothing => None,
    }
}

/// Whether a step can put the cue up now: a live input that isn't connected, or that
/// macOS doesn't allow, is passed over.
pub(super) async fn ready(shared: &Shared, cue: &Cue) -> bool {
    let Cue::Input { input, .. } = cue else {
        return true;
    };
    let ready = usable(shared, input).await.is_ok();
    if !ready {
        tracing::warn!(%input, "a step passed over a live input that isn't connected or allowed");
    }
    ready
}

async fn usable(shared: &Shared, input: &InputId) -> Result<(), Box<Response>> {
    let tools = tools(shared)?;
    let id = input.clone();
    let ndi = Arc::clone(&shared.ndi);
    match tokio::task::spawn_blocking(move || inputs::connected(&tools, &ndi, &id)).await {
        Ok(Ok(true)) if inputs::is_ndi(input) => Ok(()),
        Ok(Ok(true)) => match tokio::task::spawn_blocking(|| access::check(Device::Camera)).await {
            Ok(Err(refused)) => Err(Box::new(problem(
                ProblemCode::CameraNotAllowed,
                &refused.to_string(),
            ))),
            _ => Ok(()),
        },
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
/// start, including when a macro showed the camera. One that fails with nothing shown since takes the input off the
/// screens, as a clear does, so Next goes on from it.
pub(super) async fn start(shared: &Shared, input: Option<InputId>, turn: Turn) -> Option<Response> {
    let input = input?;
    let tools = match tools(shared) {
        Ok(tools) => tools,
        Err(response) => return Some(*response),
    };
    let sessions = shared.player.sessions();
    let ndi = Arc::clone(&shared.ndi);
    let mine = Arc::new(AtomicU64::new(0));
    let session = Arc::clone(&mine);
    // The player keeps the starter while the camera is live, so it must not keep the turn too.
    let slot = Arc::downgrade(&turn);
    let start: crate::video::Starter = Arc::new(move |_| {
        let at = sessions.load(Ordering::Acquire);
        session.store(at, Ordering::Release);
        if let Some(slot) = slot.upgrade() {
            drop(slot.lock().unwrap_or_else(PoisonError::into_inner).take());
        }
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
    reclaim(shared, &turn).await;
    if shared.player.sessions().load(Ordering::Acquire) == mine.load(Ordering::Acquire) {
        if let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await {
            remember_cleared(shared, &state.live, state.lost_input.as_ref());
        }
        let ticket = Ticket::default();
        let event = |reply| UserEvent::InputFailed(ticket.clone(), reply);
        let _ = ask(&shared.proxy, Some(&ticket), event).await;
    }
    Some(problem(ProblemCode::InputFailed, &detail))
}

/// Puts an input that stopped while live back up once it sends again. It is started once unseen
/// first, so one still gone leaves the screens as they are.
pub(super) async fn every_loss(shared: Shared) {
    loop {
        tokio::time::sleep(LOST_LOOK).await;
        let lost = async || {
            let state = ask(&shared.proxy, None, UserEvent::State).await.ok()?;
            state.lost_input.filter(|_| following(&shared).is_none())
        };
        let Some(show) = lost().await else { continue };
        let (Cue::Input { input, .. }, Ok(tools)) = (&show.cue, tools(&shared)) else {
            continue;
        };
        let (input, ndi, sessions) = (
            input.clone(),
            Arc::clone(&shared.ndi),
            shared.player.sessions(),
        );
        let at = sessions.load(Ordering::Acquire);
        let wanted: inputs::Wanted = Arc::new(move || sessions.load(Ordering::Acquire) == at);
        let sends = move || inputs::start(&tools, &ndi, &input, &wanted).is_ok();
        if !tokio::task::spawn_blocking(sends).await.unwrap_or(false) {
            continue;
        }
        let turn = holding(Arc::clone(&shared.live).lock_owned().await);
        if lost().await.as_ref() == Some(&show) {
            let start = follow_routes::start_camera(&shared, LiveCmd::ShowCue(show), turn);
            match cue_macros::stepping(start).await {
                None => tracing::info!("the live input sends again, so it's back on the screens"),
                Some(why) => tracing::warn!(why, "the live input didn't come back"),
            }
        }
    }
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
