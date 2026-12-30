//! The stored timers' routes, and starting, stopping and resetting them, which are live commands;
//! see `run` in the server.

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::library::{Cue, MediaId, Slide, TimerId};
use livepresenter_api::theme::ThemeId;
use livepresenter_api::timers::{Timer, TimerKind, TimerList, TimerReading, clock_text};
use livepresenter_api::{ArmedScope, Live, ProblemCode, Scope, SlideText, routes};

use super::song_routes::refused;
use super::touches::{Stored, Touches, unless_armed};
use super::{Access, Shared, ask, guarded, object_body, problem};
use crate::app::{Ticket, TimerOp, UserEvent};
use crate::shelf::StoreError;
use crate::timers::Outcome;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    let write = |touches, route| guarded(Access::Library(touches), route);
    router
        .route(
            routes::TIMERS,
            guarded(Access::Scope(Scope::LibraryRead), get(list))
                .merge(write(Touches::Body, post(add))),
        )
        .route(
            routes::TIMER,
            write(Touches::Named(Stored::Timer), put(update).delete(remove)),
        )
}

/// Starts a stored timer with its setting as stored now.
pub(super) async fn start(shared: &Shared, id: &TimerId) -> Response {
    match shared.timers.find(id) {
        Some(timer) => run(shared, id, |_| TimerOp::Start(timer)).await,
        None => not_found(id),
    }
}

/// Stops or resets a started timer, which may since have been deleted.
pub(super) async fn run(
    shared: &Shared,
    id: &TimerId,
    op: impl FnOnce(TimerId) -> TimerOp,
) -> Response {
    let ticket = Ticket::default();
    let event = |reply| UserEvent::Timer(op(id.clone()), ticket.clone(), reply);
    match ask(&shared.proxy, Some(&ticket), event).await {
        Ok((Outcome::NotStarted, _)) if shared.timers.find(id).is_none() => not_found(id),
        Ok((Outcome::CantHold, _)) => problem(
            ProblemCode::TimerCantHold,
            &format!("{id} counts to a time of day; reset it to take it off the stage"),
        ),
        Ok((_, state)) => Json(state).into_response(),
        Err(response) => response,
    }
}

/// A timer item's one slide: the timer as it reads before it starts, in the songs' theme, over
/// the item's background. Once it is live its words follow the timer as it counts.
pub(super) fn slide(
    shared: &Shared,
    timer: &Timer,
    background: Option<MediaId>,
) -> Result<Vec<Slide>, Box<Response>> {
    let seconds = match timer.kind {
        TimerKind::Countdown { seconds } => i64::from(u32::from(seconds)),
        TimerKind::CountUp {} | TimerKind::TimeOfDay { .. } => 0,
    };
    let text = SlideText::try_from(clock_text(seconds))
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))?;
    let theme = shared
        .settings
        .get()
        .song_theme
        .filter(|theme| shared.themes.find(theme).is_some())
        .unwrap_or_else(ThemeId::plain);
    Ok(vec![Slide::Text {
        text,
        theme,
        background,
        chords: None,
        beside: None,
        translation: None,
        copyright: None,
        items: None,
        transition: None,
        notes: None,
    }])
}

/// What is live with a live timer item's words as its timer reads now, when they have moved on.
pub(super) fn counted(live: &Live, timers: &[TimerReading]) -> Option<Live> {
    let Live::Cue {
        cue: Cue::Timer { timer, .. },
        slide: Slide::Text { text, .. },
        ..
    } = live
    else {
        return None;
    };
    let reading = timers.iter().find(|reading| reading.timer == *timer)?;
    if reading.text == text.as_str() {
        return None;
    }
    let mut now = live.clone();
    if let Live::Cue {
        slide: Slide::Text { text, .. },
        ..
    } = &mut now
    {
        *text = SlideText::try_from(reading.text.clone()).ok()?;
    }
    Some(now)
}

fn not_found(id: &TimerId) -> Response {
    problem(
        ProblemCode::TimerNotFound,
        &format!("no timer is called {id}; see livepresenter timer list"),
    )
}

fn timer_id(id: Id) -> Result<TimerId, Box<Response>> {
    let Ok(Path(id)) = id else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the timer id isn't readable",
        )));
    };
    TimerId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

async fn list(State(shared): State<Shared>) -> Json<TimerList> {
    Json(TimerList {
        timers: shared.timers.all(),
    })
}

/// The timer with the item its place at zero names, so a playlist changed before then still puts
/// that item up. The first place means the start of the service, whatever item is there by then.
fn with_item(shared: &Shared, mut timer: Timer) -> Timer {
    if let Some(at_zero) = &mut timer.at_zero
        && at_zero.item.is_none()
        && let Some(place) = at_zero.go.as_ref().filter(|place| place.at > 0)
    {
        at_zero.item = shared
            .songs
            .playlist(&place.playlist)
            .and_then(|playlist| playlist.items.get(usize::try_from(place.at).ok()?).cloned());
    }
    timer
}

/// The timer without the item it was read back with, once its place at zero has changed: that
/// item stood at the old place.
fn moved(shared: &Shared, mut timer: Timer) -> Timer {
    let before = shared
        .timers
        .find(&timer.id)
        .and_then(|stored| stored.at_zero);
    if let (Some(at_zero), Some(before)) = (&mut timer.at_zero, before)
        && at_zero.go != before.go
        && at_zero.item == before.item
    {
        at_zero.item = None;
    }
    timer
}

/// Refuses an agent an `at_zero` the timer doesn't have yet, unless it may run the screens now: it
/// runs for whoever starts the timer next.
fn new_at_zero(shared: &Shared, caller: &Caller, timer: &Timer) -> Option<Response> {
    let at_zero = timer.at_zero.as_ref()?;
    let held = shared.timers.find(&timer.id);
    let held = held.and_then(|held| with_item(shared, held).at_zero);
    if held.as_ref() == Some(at_zero) {
        return None;
    }
    let what = "at_zero changes the screens or the music by itself";
    unless_armed(shared, caller, ArmedScope::LiveControl, what)
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match object_body::<Timer>(body) {
        Ok(timer) => {
            let timer = with_item(&shared, timer);
            new_at_zero(&shared, &caller, &timer)
                .unwrap_or_else(|| logged(&caller, "added", shared.timers.add(timer)))
        }
        Err(response) => *response,
    }
}

async fn update(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match timer_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<Timer>(body) {
        Ok(timer) if timer.id != id => problem(
            ProblemCode::InvalidRequest,
            "the id in the body must be the one in the path",
        ),
        Ok(timer) => {
            let timer = with_item(&shared, moved(&shared, timer));
            new_at_zero(&shared, &caller, &timer)
                .unwrap_or_else(|| logged(&caller, "updated", shared.timers.update(timer)))
        }
        Err(response) => *response,
    }
}

async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    _: super::in_use::Unused,
    id: Id,
) -> Response {
    let id = match timer_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let deleted = shared.timers.delete(&id);
    if deleted.is_ok() {
        run(&shared, &id, TimerOp::Reset).await;
    }
    logged(&caller, "deleted", deleted)
}

fn logged(caller: &Caller, what: &str, outcome: Result<Timer, StoreError>) -> Response {
    match outcome {
        Ok(timer) => {
            tracing::info!(by = caller.id, timer = %timer.id, "{what} a timer");
            Json(timer).into_response()
        }
        Err(error) => refused(
            &error,
            [
                ProblemCode::TimerExists,
                ProblemCode::TimerNotFound,
                ProblemCode::TimerLibraryFull,
                ProblemCode::TimerStoreFailed,
            ],
        ),
    }
}
