use std::time::Duration;

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::calendar::{Calendar, CalendarLast};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::touches::Touches;
use super::{Access, Shared, guarded, object_body, problem};
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::CALENDAR,
        guarded(Access::Scope(Scope::LibraryRead), get(status)).merge(guarded(
            Access::Library(Touches::Body),
            axum::routing::put(set),
        )),
    )
}

async fn status(State(shared): State<Shared>) -> Json<Calendar> {
    Json(shared.calendar.get().with_note())
}

async fn set(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let mut calendar = match object_body::<Calendar>(body) {
        Ok(calendar) => calendar,
        Err(response) => return *response,
    };
    calendar.missed.clear();
    if let Some(fault) = calendar.fault() {
        return problem(ProblemCode::InvalidRequest, &fault);
    }
    let kept = shared.calendar.get();
    for event in &mut calendar.events {
        if event.last.is_none() {
            event.last = kept
                .events
                .iter()
                .find(|old| old.id == event.id)
                .and_then(|old| old.last.clone());
        }
    }
    match shared.calendar.set(calendar) {
        Ok(kept) => {
            tracing::info!(by = caller.id, "changed the calendar");
            Json(kept.with_note()).into_response()
        }
        Err(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't save the calendar");
            problem(ProblemCode::SettingsStoreFailed, "see the engine log")
        }
    }
}

pub(super) async fn every_tick(shared: Shared) {
    let awake = crate::calendar::now();
    let mut kept = shared.calendar.get();
    if crate::calendar::mark_missed(&mut kept, &awake, &crate::calendar::now()) {
        let _ = shared.calendar.set(kept);
        tracing::info!(
            "calendar events due while the app was closed were marked missed and not run"
        );
    }
    let mut ticks = tokio::time::interval(Duration::from_secs(1));
    ticks.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Delay);
    loop {
        ticks.tick().await;
        fire_due(&shared, &awake).await;
    }
}

async fn fire_due(shared: &Shared, awake: &jiff::ZonedDateTime) {
    let now = crate::calendar::now();
    let kept = shared.calendar.get();
    let due: Vec<_> = kept
        .events
        .iter()
        .filter_map(|event| {
            crate::calendar::due_now(event, awake, &now).map(|when| (event.clone(), when))
        })
        .collect();
    for (event, when) in due {
        let Some(command) = command_for(shared, &event.action) else {
            tracing::warn!(
                id = event.id.as_str(),
                "a calendar event named something that is gone"
            );
            mark(
                shared,
                &event.id,
                CalendarLast::Missed {
                    at: when.to_string(),
                },
            );
            continue;
        };
        let response = super::run_on(
            State(shared.clone()),
            Extension(super::midi_routes::pad()),
            command,
        )
        .await;
        if response.status().is_success() {
            mark(
                shared,
                &event.id,
                CalendarLast::Fired {
                    at: when.to_string(),
                },
            );
            tracing::info!(id = event.id.as_str(), "a calendar event ran");
        } else {
            tracing::warn!(
                id = event.id.as_str(),
                status = %response.status(),
                "a calendar event was refused"
            );
        }
    }
}

fn command_for(
    shared: &Shared,
    action: &livepresenter_api::calendar::CalendarAction,
) -> Option<livepresenter_api::Command> {
    match action {
        livepresenter_api::calendar::CalendarAction::RunMacro { r#macro } => {
            Some(livepresenter_api::Command::Live(
                livepresenter_api::LiveCmd::RunMacro(livepresenter_api::macros::MacroRef {
                    r#macro: r#macro.clone(),
                }),
            ))
        }
        livepresenter_api::calendar::CalendarAction::StartPlaylist { playlist } => {
            let list = shared.songs.playlist(playlist)?;
            let cue = list.items.first()?.clone();
            Some(livepresenter_api::Command::Live(
                livepresenter_api::LiveCmd::ShowCue(livepresenter_api::ShowCue {
                    cue,
                    slide: 0,
                    from: Some(livepresenter_api::library::PlaylistPlace {
                        playlist: playlist.clone(),
                        at: 0,
                    }),
                }),
            ))
        }
    }
}

fn mark(shared: &Shared, id: &livepresenter_api::library::Label, last: CalendarLast) {
    let mut kept = shared.calendar.get();
    if let Some(event) = kept.events.iter_mut().find(|event| event.id == *id) {
        event.last = Some(last);
        let _ = shared.calendar.set(kept);
    }
}
