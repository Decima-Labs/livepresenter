//! A backup Mac's routes, and the beat that shows on this Mac what the main shows
//! ([`crate::follow`]). While following, the beat is the only thing that changes the screens; it
//! holds the turn for each pass, but for a camera still starting, and taking over takes the turn too, so nothing from the main
//! lands after a person takes over.

use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use livepresenter_api::command::{
    Clear, Command, LiveCmd, Pause, Play, Seek, SetBackground, ShowCue, ShowText,
};
use livepresenter_api::follow::{FollowSet, FollowStatus};
use livepresenter_api::library::{Slide, TimerId};
use livepresenter_api::lower_thirds::{ClearLowerThird, ShowLowerThird};
use livepresenter_api::messages::{ClearMessage, ShowMessage};
use livepresenter_api::props::{ClearProp, ShowProp, ShownProp};
use livepresenter_api::screens::{
    ClearStageNote, Freeze, Look, SetLook, StageNote, Unfreeze, WordsCleared,
};
use livepresenter_api::stage::StageScreen;
use livepresenter_api::stage_layouts::SetStageLayout;
use livepresenter_api::timers::TimerReading;
use livepresenter_api::{Live, ProblemCode, Scope, State as LiveState, routes};

use super::{
    Access, Door, Shared, Turn, UserEvent, ask, going_up, guarded, holding, object_body,
    perform_now, problem, remember_cleared,
};
use crate::app::{Ticket, TimerOp};
use crate::follow::{Mode, Refusal};
use crate::tokens::Caller;

const BEAT: Duration = Duration::from_millis(500);
/// A playing video further than this from the main's is moved to the main's place.
const DRIFT_MS: u64 = 1500;
/// How long after starting a camera that failed to start it again.
const CAMERA_AGAIN: Duration = Duration::from_secs(10);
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
            "only a person on this Mac can set up, take over or stop its backup",
        )
    })
}

fn refused(refusal: Refusal) -> Response {
    match refusal {
        Refusal::Off => problem(
            ProblemCode::FollowOff,
            "this Mac follows no main Mac; livepresenter follow set <address>",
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
                tracing::info!(by = caller.id, main, "following a main Mac as its backup");
            }
            Json(status).into_response()
        }
        Ok(Err(refusal)) => refused(refusal),
        Err(error) => {
            tracing::error!(%error, "setting the main Mac stopped");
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
            tracing::info!(by = caller.id, "stopped being a backup Mac");
            Json(status).into_response()
        }
        Ok(Err(refusal)) => refused(refusal),
        Err(error) => {
            tracing::error!(%error, "forgetting the main Mac stopped");
            problem(ProblemCode::FollowStoreFailed, "see the engine log")
        }
    }
}

async fn take_over(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
) -> Response {
    switched(shared, caller, door, Mode::TookOver).await
}

async fn resume(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Extension(door): Extension<Door>,
) -> Response {
    switched(shared, caller, door, Mode::Following).await
}

async fn switched(shared: Shared, caller: Caller, door: Door, mode: Mode) -> Response {
    if let Some(response) = local_only(door) {
        return response;
    }
    let turn = shared.live.lock().await;
    match shared.follow.switch(mode) {
        Ok(status) => {
            drop(turn);
            if mode == Mode::TookOver {
                tracing::warn!(by = caller.id, "took over from the main Mac");
            } else {
                tracing::info!(by = caller.id, "following the main Mac again");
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
    let mut camera = None;
    loop {
        beats.tick().await;
        if shared.follow.mode() != Mode::Following {
            camera = None;
            continue;
        }
        let follow = Arc::clone(&shared.follow);
        match tokio::task::spawn_blocking(move || follow.fetch()).await {
            Ok(Ok((want, new))) => {
                shared.follow.answered();
                mirror(&shared, (&want, new), &mut camera).await;
            }
            Ok(Err(why)) => {
                if shared.follow.unanswered(why.clone()) {
                    tracing::warn!(why, "the main Mac didn't answer");
                }
            }
            Err(error) => tracing::error!(%error, "asking the main Mac stopped"),
        }
    }
}

/// The main's camera, started here in a task of its own, so the beat goes on while it starts.
struct Camera {
    live: Live,
    began: Instant,
    /// Why it last didn't start.
    failed: Arc<Mutex<Option<String>>>,
}

impl Camera {
    fn start(shared: Shared, live: Live, show: LiveCmd, turn: Turn, before: Option<Self>) -> Self {
        let failed = before.map_or_default(|camera| camera.failed);
        let ended = Arc::clone(&failed);
        tokio::spawn(async move {
            let why = start_camera(&shared, show, turn).await;
            *ended.lock().unwrap_or_else(PoisonError::into_inner) = why;
        });
        Self {
            live,
            began: Instant::now(),
            failed,
        }
    }
}

/// Puts a camera up, and says why it didn't start.
pub(super) async fn start_camera(shared: &Shared, show: LiveCmd, turn: Turn) -> Option<String> {
    let response = perform_now(shared, Command::Live(show), turn).await;
    if response.status().is_success() {
        return None;
    }
    Some(format!("slide: {}", detail(response).await))
}

async fn mirror(
    shared: &Shared,
    (want, new): (&LiveState, Option<String>),
    camera: &mut Option<Camera>,
) {
    let turn = holding(Arc::clone(&shared.live).lock_owned().await);
    if shared.follow.mode() != Mode::Following {
        return;
    }
    let Ok(have) = ask(&shared.proxy, None, UserEvent::State).await else {
        return;
    };
    // What Next goes on from once this Mac takes over.
    if !same_live(&have.live, &want.live) {
        if want.live == Live::Nothing {
            remember_cleared(shared, &have.live, have.lost_input.as_ref());
        } else if going_up(shared, &shown(&want.live)).await.is_err() {
            return;
        }
    }
    let (missing, show) = show_as(shared, &have, want, &turn).await;
    camera.take_if(|camera| !same_live(&camera.live, &want.live));
    if let Some(show) = show
        && camera
            .as_ref()
            .is_none_or(|camera| camera.began.elapsed() >= CAMERA_AGAIN)
    {
        let before = camera.take();
        *camera = Some(Camera::start(
            shared.clone(),
            want.live.clone(),
            show,
            turn,
            before,
        ));
    } else {
        drop(turn);
    }
    let missing = missing.or_else(|| {
        let failed = &camera.as_ref()?.failed;
        failed
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    });
    let missing = missing.or(new);
    shared.kept.changed();
    if shared.follow.waiting(missing.clone()) {
        if let Some(what) = missing {
            tracing::warn!(what, "the backup can't show all the main shows");
        } else {
            tracing::info!("the backup shows all the main shows");
        }
    }
}

/// Makes the screens, showing `have`, show `want` in `turn`, and says the first thing that
/// couldn't be shown. A camera may take a minute to start and lets the turn go, so the command
/// that puts it up is handed back to run last.
pub(super) async fn show_as(
    shared: &Shared,
    have: &LiveState,
    want: &LiveState,
    turn: &Turn,
) -> (Option<String>, Option<LiveCmd>) {
    let mut missing = None;
    let mut camera = None;
    for (what, command) in steps(have, want) {
        if what == "slide" && shows_camera(&want.live) {
            camera = Some(command);
            continue;
        }
        let response = perform_now(shared, Command::Live(command), Arc::clone(turn)).await;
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
                        format!("timer: {timer} isn't in this Mac's library")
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
    (missing, camera)
}

fn clear_words(cleared: WordsCleared) -> LiveCmd {
    LiveCmd::SetLook(SetLook {
        words_cleared: Some(cleared),
        ..SetLook::default()
    })
}

/// The commands that make what this Mac shows match what the main shows.
fn steps(have: &LiveState, want: &LiveState) -> Vec<(&'static str, LiveCmd)> {
    let mut steps = Vec::new();
    let (here, there) = (&have.screens, &want.screens);
    if there.frozen && !here.frozen {
        steps.push(("freeze", LiveCmd::Freeze(Freeze {})));
    }
    let kept = Look {
        words_cleared: there.look.words_cleared,
        ..here.look
    };
    if kept != there.look {
        let Look {
            audience,
            stream,
            stage,
            audience_languages,
            stage_languages,
            words_cleared: _,
        } = there.look;
        steps.push((
            "look",
            LiveCmd::SetLook(SetLook {
                audience: Some(audience),
                stream: Some(stream),
                stage: Some(stage),
                audience_languages: Some(audience_languages),
                stage_languages: Some(stage_languages),
                words_cleared: Some(here.look.words_cleared),
            }),
        ));
    }
    let returns = have.lost_input.is_some() && want.lost_input.is_none();
    let relaid = !same_live(&have.live, &want.live) || returns;
    if relaid {
        steps.push(("slide", shown(&want.live)));
        build_step(&mut steps, 0, want.build);
    } else if have.build != want.build {
        build_step(&mut steps, have.build, want.build);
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
    steps.extend(background_step(have, want, relaid));
    // A slide going up shows its words, so clearing them follows it.
    let words_cleared = there.look.words_cleared;
    if words_cleared != here.look.words_cleared || (relaid && !words_cleared.is_none()) {
        steps.push(("clear words", clear_words(words_cleared)));
    }
    let message = |shown: &Option<livepresenter_api::messages::ShownMessage>| {
        shown.as_ref().map(|shown| ShowMessage {
            message: shown.message.clone(),
            values: shown.values.clone(),
            hide_after_s: shown.hide_after_s,
        })
    };
    let wanted = message(&want.message);
    if message(&have.message) != wanted {
        let clear = LiveCmd::ClearMessage(ClearMessage {});
        steps.push(("message", wanted.map_or(clear, LiveCmd::ShowMessage)));
    }
    steps.extend(prop_steps(&have.props, &want.props).map(|step| ("prop", step)));
    steps.extend(lower_third_step(have, want).map(|step| ("lower third", step)));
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

fn build_step(steps: &mut Vec<(&'static str, LiveCmd)>, have: u16, want: u16) {
    if have != want {
        steps.push((
            "build",
            LiveCmd::SetBuild(livepresenter_api::builds::SetBuild { step: want }),
        ));
    }
}

/// The background put behind the words, when it differs or the slide just went up without it.
fn background_step(
    have: &LiveState,
    want: &LiveState,
    relaid: bool,
) -> Option<(&'static str, LiveCmd)> {
    let media = want.background.clone();
    let due = have.background != media || (relaid && media.is_some());
    due.then_some((
        "background",
        LiveCmd::SetBackground(SetBackground { media }),
    ))
}

fn lower_third_step(have: &LiveState, want: &LiveState) -> Option<LiveCmd> {
    let words = |up: &ShowLowerThird| (up.name.clone(), up.second.clone(), up.on);
    let changed = have.lower_third.as_ref().map(words) != want.lower_third.as_ref().map(words);
    let clear = LiveCmd::ClearLowerThird(ClearLowerThird {});
    changed.then(|| {
        want.lower_third
            .clone()
            .map_or(clear, LiveCmd::ShowLowerThird)
    })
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
/// alone, as the two Macs' seconds don't turn over together.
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

pub(super) fn shows_camera(live: &Live) -> bool {
    matches!(
        live,
        Live::Cue {
            slide: Slide::Input { .. },
            ..
        }
    )
}

/// Whether two slides are the same one; what each slide holds is left out, so a song edited on
/// one Mac and not yet synced to the other isn't put up again at every beat.
pub(super) fn same_live(here: &Live, there: &Live) -> bool {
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
            build: 0,
        }),
        Live::Cue {
            cue, index, from, ..
        } => LiveCmd::ShowCue(ShowCue {
            cue: cue.clone(),
            slide: *index,
            from: from.as_deref().cloned(),
            build: 0,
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
