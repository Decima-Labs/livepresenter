//! A backup computer's routes, and the beat that shows on this computer what the main shows
//! ([`crate::follow`]). While following, the beat is the only thing that changes the screens; it
//! holds the turn for each pass, and taking over takes the turn too, so nothing from the main
//! lands after a person takes over.

use livepresenter_api::wording::THIS_COMPUTER;
use std::sync::Arc;
use std::time::Duration;

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use livepresenter_api::command::{Clear, Command, LiveCmd, Pause, Play, Seek, ShowCue, ShowText};
use livepresenter_api::follow::{FollowSet, FollowStatus};
use livepresenter_api::library::TimerId;
use livepresenter_api::messages::{ClearMessage, ShowMessage};
use livepresenter_api::props::{ClearProp, ShowProp, ShownProp};
use livepresenter_api::screens::{ClearStageNote, Freeze, Look, SetLook, StageNote, Unfreeze};
use livepresenter_api::stage::StageScreen;
use livepresenter_api::stage_layouts::SetStageLayout;
use livepresenter_api::timers::TimerReading;
use livepresenter_api::{Live, ProblemCode, Scope, State as LiveState, routes};

use super::{
    Access, Door, Shared, UserEvent, ask, guarded, no_turn, object_body, perform_now, problem,
};
use crate::app::{Ticket, TimerOp};
use crate::follow::{Mode, Refusal};
use crate::tokens::Caller;

const BEAT: Duration = Duration::from_millis(500);
/// A playing video further than this from the main's is moved to the main's place.
const DRIFT_MS: u64 = 1500;
const DETAIL_MAX_BYTES: usize = 16 * 1024;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new()
        .route(
            routes::FOLLOW,
            guarded(Access::Scope(Scope::LiveView), get(status)).merge(guarded(
                Access::Person(Scope::Admin),
                axum::routing::put(set).delete(stop),
            )),
        )
        .route(
            routes::FOLLOW_TAKE_OVER,
            guarded(Access::Person(Scope::LiveControl), post(take_over)),
        )
        .route(
            routes::FOLLOW_RESUME,
            guarded(Access::Person(Scope::LiveControl), post(resume)),
        )
}

async fn status(State(shared): State<Shared>) -> Json<FollowStatus> {
    Json(shared.follow.status())
}

fn local_only(door: Door) -> Option<Response> {
    (door != Door::Local).then(|| {
        problem(
            ProblemCode::FarDevice,
            &format!("only a person at {THIS_COMPUTER} can set up, take over or stop its backup"),
        )
    })
}

fn refused(refusal: Refusal) -> Response {
    match refusal {
        Refusal::Off => problem(
            ProblemCode::FollowOff,
            &format!(
                "{THIS_COMPUTER} follows no main computer; livepresenter follow set <address>"
            ),
        ),
        Refusal::Invalid(why) => problem(ProblemCode::InvalidRequest, &why),
        Refusal::Refused(why) => problem(ProblemCode::FollowRefused, &why),
        Refusal::Unreachable(why) => problem(ProblemCode::FollowUnreachable, &why),
        Refusal::Store(error) => {
            tracing::error!(error = format!("{error:#}"), "keeping the backup settings");
            problem(ProblemCode::FollowStoreFailed, "see the engine log")
        }
    }
}

async fn set(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
    body: Body,
) -> Response {
    if let Some(response) = local_only(door) {
        return response;
    }
    let FollowSet { address, key } = match object_body::<FollowSet>(body) {
        Ok(set) => set,
        Err(response) => return *response,
    };
    let follow = Arc::clone(&shared.follow);
    let set = tokio::task::spawn_blocking(move || follow.set(&address, &key)).await;
    match set {
        Ok(Ok(status)) => {
            if let FollowStatus::Following { main, .. } = &status {
                tracing::info!(
                    by = caller.id,
                    main,
                    "following a main computer as its backup"
                );
            }
            Json(status).into_response()
        }
        Ok(Err(refusal)) => refused(refusal),
        Err(error) => {
            tracing::error!(%error, "setting the main computer stopped");
            problem(ProblemCode::FollowStoreFailed, "see the engine log")
        }
    }
}

async fn stop(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
) -> Response {
    if let Some(response) = local_only(door) {
        return response;
    }
    let follow = Arc::clone(&shared.follow);
    let turn = shared.live.lock().await;
    let forgot = tokio::task::spawn_blocking(move || follow.forget()).await;
    drop(turn);
    match forgot {
        Ok(Ok(status)) => {
            tracing::info!(by = caller.id, "stopped being a backup computer");
            Json(status).into_response()
        }
        Ok(Err(refusal)) => refused(refusal),
        Err(error) => {
            tracing::error!(%error, "forgetting the main computer stopped");
            problem(ProblemCode::FollowStoreFailed, "see the engine log")
        }
    }
}

async fn take_over(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
    body: Body,
) -> Response {
    switched(shared, caller, door, body, Mode::TookOver).await
}

async fn resume(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
    body: Body,
) -> Response {
    switched(shared, caller, door, body, Mode::Following).await
}

async fn switched(shared: Shared, caller: Caller, door: Door, body: Body, mode: Mode) -> Response {
    if let Some(response) = local_only(door) {
        return response;
    }
    if let Err(response) = object_body::<serde_json::Map<String, serde_json::Value>>(body) {
        return *response;
    }
    let turn = shared.live.lock().await;
    match shared.follow.switch(mode) {
        Ok(status) => {
            drop(turn);
            if mode == Mode::TookOver {
                tracing::warn!(by = caller.id, "took over from the main computer");
            } else {
                tracing::info!(by = caller.id, "following the main computer again");
            }
            Json(status).into_response()
        }
        Err(refusal) => refused(refusal),
    }
}

/// Twice a second while following, asks the main what it shows and shows the same here.
pub(super) async fn every_beat(shared: Shared) {
    let mut beats = tokio::time::interval(BEAT);
    beats.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    loop {
        beats.tick().await;
        if shared.follow.mode() != Mode::Following {
            continue;
        }
        let follow = Arc::clone(&shared.follow);
        match tokio::task::spawn_blocking(move || follow.fetch()).await {
            Ok(Ok(want)) => {
                shared.follow.answered();
                mirror(&shared, &want).await;
            }
            Ok(Err(why)) => {
                if shared.follow.unanswered(why.clone()) {
                    tracing::warn!(why, "the main computer didn't answer");
                }
            }
            Err(error) => tracing::error!(%error, "asking the main computer stopped"),
        }
    }
}

async fn mirror(shared: &Shared, want: &LiveState) {
    let turn = shared.live.lock().await;
    if shared.follow.mode() != Mode::Following {
        return;
    }
    let Ok(have) = ask(&shared.proxy, None, UserEvent::State).await else {
        return;
    };
    let missing = show_as(shared, &have, want).await;
    drop(turn);
    shared.kept.changed();
    if shared.follow.waiting(missing.clone()) {
        if let Some(what) = missing {
            tracing::warn!(what, "the backup can't show all the main shows");
        } else {
            tracing::info!("the backup shows all the main shows");
        }
    }
}

/// Makes the screens, showing `have`, show `want`, with the turn held, and says the first thing
/// that couldn't be shown.
pub(super) async fn show_as(shared: &Shared, have: &LiveState, want: &LiveState) -> Option<String> {
    let mut missing = None;
    for (what, command) in steps(have, want) {
        let response = perform_now(shared, Command::Live(command), no_turn()).await;
        if !response.status().is_success() && missing.is_none() {
            missing = Some(format!("{what}: {}", detail(response).await));
        }
    }
    for (timer, reads) in timer_steps(&have.timers, &want.timers) {
        let op = match reads {
            None => TimerOp::Reset(timer),
            Some((seconds, running)) => {
                let Some(stored) = shared.timers.find(&timer) else {
                    missing.get_or_insert_with(|| {
                        format!("timer: {timer} isn't in {THIS_COMPUTER}'s library")
                    });
                    continue;
                };
                TimerOp::Set {
                    timer: stored,
                    seconds,
                    running,
                }
            }
        };
        let ticket = Ticket::default();
        let event = |reply| UserEvent::Timer(op, ticket.clone(), reply);
        if ask(&shared.proxy, Some(&ticket), event).await.is_err() && missing.is_none() {
            missing = Some("timer: see the engine log".into());
        }
    }
    missing
}

/// The commands that make what this computer shows match what the main shows.
fn steps(have: &LiveState, want: &LiveState) -> Vec<(&'static str, LiveCmd)> {
    let mut steps = Vec::new();
    let (here, there) = (&have.screens, &want.screens);
    if there.frozen && !here.frozen {
        steps.push(("freeze", LiveCmd::Freeze(Freeze {})));
    }
    if here.look != there.look {
        let Look {
            audience,
            stream,
            stage,
            audience_languages,
            stage_languages,
        } = there.look;
        steps.push((
            "look",
            LiveCmd::SetLook(SetLook {
                audience: Some(audience),
                stream: Some(stream),
                stage: Some(stage),
                audience_languages: Some(audience_languages),
                stage_languages: Some(stage_languages),
            }),
        ));
    }
    if !same_live(&have.live, &want.live) {
        steps.push(("slide", shown(&want.live)));
    } else if let (Some(here), Some(there)) = (have.video, want.video) {
        if here.playing != there.playing {
            steps.push((
                "video",
                if there.playing {
                    LiveCmd::Play(Play::default())
                } else {
                    LiveCmd::Pause(Pause::default())
                },
            ));
        }
        if here.position_ms.abs_diff(there.position_ms) > DRIFT_MS {
            steps.push((
                "video",
                LiveCmd::Seek(Seek {
                    position_ms: there.position_ms,
                }),
            ));
        }
    }
    let message = |shown: &Option<livepresenter_api::messages::ShownMessage>| {
        shown
            .as_ref()
            .map(|shown| (shown.message.clone(), shown.values.clone()))
    };
    if message(&have.message) != message(&want.message) {
        steps.push((
            "message",
            match message(&want.message) {
                Some((message, values)) => LiveCmd::ShowMessage(ShowMessage { message, values }),
                None => LiveCmd::ClearMessage(ClearMessage {}),
            },
        ));
    }
    steps.extend(prop_steps(&have.props, &want.props).map(|step| ("prop", step)));
    if here.note != there.note {
        steps.push((
            "stage note",
            match &there.note {
                Some(text) => LiveCmd::StageNote(StageNote { text: text.clone() }),
                None => LiveCmd::ClearStageNote(ClearStageNote::default()),
            },
        ));
    }
    for screen in StageScreen::ALL {
        if here.stage_layout_of(screen) != there.stage_layout_of(screen) {
            steps.push((
                "stage layout",
                LiveCmd::SetStageLayout(SetStageLayout {
                    layout: there.stage_layout_of(screen).cloned(),
                    screen: Some(screen),
                }),
            ));
        }
    }
    if here.frozen && !there.frozen {
        steps.push(("unfreeze", LiveCmd::Unfreeze(Unfreeze {})));
    }
    steps
}

/// Each prop the follower has that the main doesn't, taken down, then each the main has that the
/// follower lacks or shows otherwise, put up.
fn prop_steps<'a>(
    have: &'a [ShownProp],
    want: &'a [ShownProp],
) -> impl Iterator<Item = LiveCmd> + 'a {
    let gone = have
        .iter()
        .filter(|gone| want.iter().all(|prop| prop.media != gone.media))
        .map(|gone| {
            LiveCmd::ClearProp(ClearProp {
                media: Some(gone.media.clone()),
            })
        });
    let shown = want.iter().filter(|prop| !have.contains(prop)).map(|prop| {
        LiveCmd::ShowProp(ShowProp {
            media: prop.media.clone(),
            place: prop.place,
            transition: prop.transition,
        })
    });
    gone.chain(shown)
}

/// Each timer to set to the main's reading, or to take off (`None`); one a second off is left
/// alone, as the two computers' seconds don't turn over together.
fn timer_steps(
    have: &[TimerReading],
    want: &[TimerReading],
) -> Vec<(TimerId, Option<(i64, bool)>)> {
    let mut steps: Vec<_> = want
        .iter()
        .filter(|there| {
            !have.iter().any(|here| {
                here.timer == there.timer
                    && here.running == there.running
                    && here.seconds.abs_diff(there.seconds) <= 1
            })
        })
        .map(|there| (there.timer.clone(), Some((there.seconds, there.running))))
        .collect();
    steps.extend(
        have.iter()
            .filter(|here| !want.iter().any(|there| there.timer == here.timer))
            .map(|here| (here.timer.clone(), None)),
    );
    steps
}

/// Whether two slides are the same one; what each slide holds is left out, so a song edited on
/// one computer and not yet synced to the other isn't put up again at every beat.
fn same_live(here: &Live, there: &Live) -> bool {
    match (here, there) {
        (Live::Nothing, Live::Nothing) => true,
        (Live::Text { .. }, Live::Text { .. }) => here == there,
        (
            Live::Cue {
                cue, index, from, ..
            },
            Live::Cue {
                cue: cue_there,
                index: index_there,
                from: from_there,
                ..
            },
        ) => cue == cue_there && index == index_there && from == from_there,
        _ => false,
    }
}

fn shown(live: &Live) -> LiveCmd {
    match live {
        Live::Nothing => LiveCmd::Clear(Clear::default()),
        Live::Text {
            text,
            theme,
            layout,
        } => LiveCmd::ShowText(ShowText {
            text: text.clone(),
            theme: Some(theme.clone()),
            layout: layout.clone(),
        }),
        Live::Cue {
            cue, index, from, ..
        } => LiveCmd::ShowCue(ShowCue {
            cue: cue.clone(),
            slide: *index,
            from: from.as_deref().cloned(),
        }),
    }
}

async fn detail(response: Response) -> String {
    let bytes = axum::body::to_bytes(response.into_body(), DETAIL_MAX_BYTES).await;
    bytes
        .ok()
        .and_then(|bytes| serde_json::from_slice::<serde_json::Value>(&bytes).ok())
        .and_then(|body| body.get("detail")?.as_str().map(str::to_owned))
        .unwrap_or_else(|| "see the engine log".into())
}
