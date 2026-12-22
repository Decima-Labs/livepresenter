//! The stored messages' routes. Showing one is a live command; see `run`.

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use std::sync::PoisonError;

use livepresenter_api::library::{MessageId, TimerId};
use livepresenter_api::messages::{
    Message, MessageError, MessageList, MessageText, ShownMessage, Values,
};
use livepresenter_api::timers::{Timer, TimerReading};
use livepresenter_api::{ProblemCode, Scope, SlideText, routes};

use super::song_routes::refused;
use super::touches::{Item, Stored, Touches, refusal};
use super::{Access, Shared, ask, guarded, object_body, problem};
use crate::app::UserEvent;
use crate::shelf::StoreError;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    let write = |touches, route| guarded(Access::Library(touches), route);
    router
        .route(
            routes::MESSAGES,
            guarded(Access::Scope(Scope::LibraryRead), get(list))
                .merge(write(Touches::Body, post(add))),
        )
        .route(
            routes::MESSAGE,
            write(Touches::Named(Stored::Message), put(update).delete(remove)),
        )
}

fn message_id(id: Id) -> Result<MessageId, Box<Response>> {
    let Ok(Path(id)) = id else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the message id isn't readable",
        )));
    };
    MessageId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

async fn list(State(shared): State<Shared>) -> Json<MessageList> {
    Json(MessageList {
        messages: shared.messages.all(),
    })
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match object_body::<Message>(body) {
        Ok(message) => refusal(&shared, &caller, [Item::Message(message.id.clone())])
            .await
            .unwrap_or_else(|| logged(&caller, "added", shared.messages.add(message))),
        Err(response) => *response,
    }
}

async fn update(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match message_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<Message>(body) {
        Ok(message) if message.id != id => problem(
            ProblemCode::InvalidRequest,
            "the id in the body must be the one in the path",
        ),
        Ok(message) => logged(&caller, "updated", shared.messages.update(message)),
        Err(response) => *response,
    }
}

async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    _: super::in_use::Unused,
    id: Id,
) -> Response {
    match message_id(id) {
        Ok(id) => logged(&caller, "deleted", shared.messages.delete(&id)),
        Err(response) => *response,
    }
}

fn logged(caller: &Caller, what: &str, outcome: Result<Message, StoreError>) -> Response {
    match outcome {
        Ok(message) => {
            tracing::info!(by = caller.id, message = %message.id, "{what} a message");
            Json(message).into_response()
        }
        Err(error) => refused(
            &error,
            [
                ProblemCode::MessageExists,
                ProblemCode::MessageNotFound,
                ProblemCode::MessageLibraryFull,
                ProblemCode::MessageStoreFailed,
            ],
        ),
    }
}

/// How often a shown message's timer blanks are read again, often enough that a countdown
/// never shows the same second for two.
const TIMER_TICK: std::time::Duration = std::time::Duration::from_millis(250);

/// A shown message whose blanks read timers, kept to fill again as they move.
#[derive(Debug, Clone)]
pub(super) struct Ticking {
    pub message: MessageId,
    pub text: MessageText,
    pub values: Values,
    /// Each blank that reads a timer, with that timer.
    pub timers: Vec<(String, TimerId)>,
}

/// The message's blanks that no value fills and that are a stored timer's name or id in any
/// case, so "Service starts in {Countdown}" counts with the timer called Countdown.
pub(super) fn timer_blanks(
    shared: &Shared,
    text: &MessageText,
    values: &Values,
) -> Vec<(String, Timer)> {
    let timers = shared.timers.all();
    text.blanks()
        .into_iter()
        .filter(|name| !values.has(name))
        .filter_map(|name| {
            let timer = timers.iter().find(|timer| {
                timer.name.as_str().eq_ignore_ascii_case(name)
                    || timer.id.to_string().eq_ignore_ascii_case(name)
            })?;
            Some((name.to_owned(), timer.clone()))
        })
        .collect()
}

/// The message filled in with each timer as it reads; None while a timer it reads isn't running.
pub(super) fn filled(
    ticking: &Ticking,
    readings: &[TimerReading],
) -> Option<Result<SlideText, MessageError>> {
    let mut values = ticking.values.clone();
    for (name, id) in &ticking.timers {
        let reading = readings.iter().find(|reading| reading.timer == *id)?;
        values = match values.and(name, reading.text.clone()) {
            Ok(values) => values,
            Err(error) => return Some(Err(error)),
        };
    }
    Some(ticking.text.fill(&values))
}

/// Fills the shown message's timer blanks again as the timers move. The screens take the new
/// words only over the words it read, so a message cleared or shown again meanwhile stays as
/// it was put.
pub(super) async fn every_tick(shared: Shared) {
    let mut tick = tokio::time::interval(TIMER_TICK);
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        tick.tick().await;
        let ticking = shared
            .ticking
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone();
        let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
            continue;
        };
        if let Some(now) = super::timer_routes::counted(&state.live, &state.timers)
            && shared
                .proxy
                .send_event(UserEvent::Recount(Box::new((state.live.clone(), now))))
                .is_err()
        {
            return;
        }
        let Some(ticking) = ticking else {
            continue;
        };
        let Some(shown) = state
            .message
            .filter(|shown| shown.message == ticking.message)
        else {
            continue;
        };
        let Some(Ok(text)) = filled(&ticking, &state.timers) else {
            continue;
        };
        if text != shown.text {
            let now = ShownMessage {
                message: ticking.message,
                text,
                values: shown.values.clone(),
                hide_after_s: shown.hide_after_s,
            };
            if shared
                .proxy
                .send_event(UserEvent::Retext(shown.text, now))
                .is_err()
            {
                return;
            }
        }
    }
}
