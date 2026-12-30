//! The MIDI triggers' routes, and running the macro a trigger names when its note or program
//! change is heard ([`crate::midi`]), or ProPresenter's MIDI Map for a note none takes.

use std::collections::BTreeSet;

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::auth::Grant;
use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::macros::MacroRef;
use livepresenter_api::midi::{MidiHeard, MidiKind, MidiStatus, MidiTriggers, ProAction};
use livepresenter_api::{ArmedScope, ProblemCode, Scope, routes};
use tokio::sync::mpsc::UnboundedReceiver;

use super::touches::{Touches, unless_armed};
use super::{Access, Shared, guarded, object_body, problem};
use crate::midi::Heard;
use crate::tokens::{Caller, LOCAL_ID};

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::MIDI,
        guarded(Access::Scope(Scope::LibraryRead), get(status)).merge(guarded(
            Access::Library(Touches::Body),
            axum::routing::put(set),
        )),
    )
}

fn described(shared: &Shared) -> MidiStatus {
    MidiStatus {
        triggers: shared.midi.get().triggers,
        devices: shared.midi_seen.devices(),
        outputs: shared.midi_seen.outputs(),
        output: shared.midi.get().output,
        heard: shared.midi_seen.heard(),
        cue: shared.midi_seen.cue(),
        propresenter_map: shared.midi.get().propresenter_map,
    }
}

async fn status(State(shared): State<Shared>) -> Json<MidiStatus> {
    Json(described(&shared))
}

async fn set(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let triggers = match object_body::<MidiTriggers>(body) {
        Ok(triggers) => triggers,
        Err(response) => return *response,
    };
    if let Some(fault) = triggers.fault() {
        return problem(ProblemCode::InvalidRequest, &fault);
    }
    // A trigger kept as it was may name a macro deleted since, so the rest can still be changed.
    let held = shared.midi.get().triggers;
    if let Some(missing) = triggers
        .triggers
        .iter()
        .find(|trigger| !held.contains(trigger) && shared.macros.find(&trigger.r#macro).is_none())
    {
        return problem(
            ProblemCode::MacroNotFound,
            &format!(
                "no macro is called {}; see livepresenter macro list",
                missing.r#macro
            ),
        );
    }
    let held = shared.midi.get();
    let new = triggers
        .triggers
        .iter()
        .filter(|on| !held.triggers.contains(on));
    let macros = new.map(|on| on.r#macro.clone()).collect();
    if let Some(refusal) =
        super::macro_routes::unpointable(&shared, &caller, &macros, &BTreeSet::new())
    {
        return refusal;
    }
    let map = triggers.propresenter_map;
    if map.is_some() && map != held.propresenter_map {
        let what = "ProPresenter's MIDI map lets any note run the screens";
        if let Some(refusal) = unless_armed(&shared, &caller, ArmedScope::LiveControl, what) {
            return refusal;
        }
    }
    match shared.midi.set(triggers) {
        Ok(kept) => {
            tracing::info!(
                by = caller.id,
                triggers = kept.triggers.len(),
                "changed the MIDI triggers"
            );
            Json(described(&shared)).into_response()
        }
        Err(error) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't save the MIDI triggers"
            );
            problem(ProblemCode::SettingsStoreFailed, "see the engine log")
        }
    }
}

/// A MIDI device, or a key pressed in an output's window, may do what a remote that runs the screens may, and no more, so a macro that
/// changes the outputs doesn't run from a pad.
pub(super) fn pad() -> Caller {
    Caller {
        id: LOCAL_ID.to_owned(),
        grant: Grant::Device {
            scopes: BTreeSet::from([Scope::LiveView, Scope::LiveCue, Scope::LiveControl]),
        },
    }
}

/// Runs the macro of the first trigger each message matches, or ProPresenter's MIDI Map for a
/// note none does, one message at a time.
pub(super) async fn run(shared: Shared, mut heard: UnboundedReceiver<Heard>) {
    while let Some(message) = heard.recv().await {
        let set = shared.midi.get();
        let found = set
            .triggers
            .into_iter()
            .find(|trigger| {
                trigger
                    .on
                    .matches(message.kind, message.channel, message.number)
            })
            .map(|trigger| trigger.r#macro);
        let mapped = set
            .propresenter_map
            .filter(|_| found.is_none() && message.kind == MidiKind::Note)
            .and_then(|from| ProAction::of(from, message.number));
        let propresenter = match mapped {
            Some(action) => {
                Some(super::pro_midi::run(&shared, &pad(), action, message.velocity).await)
            }
            None => None,
        };
        shared.midi_seen.hear(MidiHeard {
            device: message.device.clone(),
            kind: message.kind,
            channel: message.channel,
            number: message.number,
            velocity: (message.kind == MidiKind::Note).then_some(message.velocity),
            r#macro: found.clone(),
            propresenter,
        });
        let Some(id) = found else {
            continue;
        };
        let command = Command::Live(LiveCmd::RunMacro(MacroRef {
            r#macro: id.clone(),
        }));
        let response = super::run_on(State(shared.clone()), Extension(pad()), command).await;
        if response.status().is_success() {
            tracing::info!(device = message.device, r#macro = %id, "a MIDI message ran a macro");
        } else {
            tracing::warn!(device = message.device, r#macro = %id, status = %response.status(), "a MIDI message's macro was refused");
        }
    }
}
