//! The sound input and channel the lead vocal arrives on ([`crate::singer`]): listing the Mac's
//! inputs with the chosen one's level, choosing one, and turning Switch on or off so heard words can
//! put another playlist song or group live.

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, put};
use axum::{Json, Router};
use livepresenter_api::command::{Command, LiveCmd, ShowCue};
use livepresenter_api::library::Cue;
use livepresenter_api::singer::SingerChoice;
use livepresenter_api::{ArmedScope, Live, ProblemCode, Scope, routes};

use super::{
    Access, Shared, UserEvent, ask, carry_out, following, guarded, holding, object_body,
    or_waiting, problem, unarmed_agent,
};
use crate::singer::{self, KeptSinger, Listed};
use crate::tokens::Caller;

pub(super) fn routes() -> Router<Shared> {
    Router::new()
        .route(
            routes::SINGER,
            guarded(Access::Scope(Scope::LiveView), get(status))
                .merge(guarded(Access::Scope(Scope::OutputsAdmin), put(choose))),
        )
        .route(
            routes::SINGER_HEARD,
            guarded(Access::Scope(Scope::LiveView), get(heard)),
        )
        .route(
            routes::SINGER_SWITCH,
            guarded(Access::Scope(Scope::LiveControl), put(set_switch)),
        )
}

/// Starts listening to the input chosen before the engine last stopped, if any, keeping the speech
/// model in `speech_dir` and running it on the GPU when `gpu` is set, and following the live song's
/// lyrics on `runtime`.
pub(super) fn listen(
    shared: &Shared,
    speech_dir: std::path::PathBuf,
    gpu: bool,
    runtime: &tokio::runtime::Handle,
) {
    runtime.spawn(follow(shared.clone()));
    shared.ear.want(shared.singer.get().chosen);
    let media = std::sync::Arc::clone(&shared.media);
    shared
        .ear
        .start(move || media.tools().ok(), speech_dir, gpu);
}

/// Puts up the slide the singer's words call for while `was` is live, unless something else went up
/// or a hand moved while it waited its turn. Whether it went up.
pub(super) async fn put_up(shared: &Shared, was: &Live, show: ShowCue) -> bool {
    let turn = std::sync::Arc::clone(&shared.live).lock_owned().await;
    let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
        return false;
    };
    if state.live != *was || shared.ear.speech.sung().is_none() || following(shared).is_some() {
        return false;
    }
    let own = shared.clone();
    let response = or_waiting(&shared.live, async move {
        let command = Command::Live(LiveCmd::ShowCue(show));
        carry_out(&own, command, holding(turn)).await
    })
    .await;
    if !response.status().is_success() {
        tracing::warn!(status = %response.status(), "the singer's slide was refused");
    }
    response.status().is_success()
}

/// Each time the speech model hears new words, puts up the live song's slide that holds them, if
/// it isn't up already.
async fn follow(shared: Shared) {
    loop {
        shared.ear.speech.new_words().await;
        let Some(words) = shared.ear.speech.sung() else {
            continue;
        };
        let Ok(screens) = ask(&shared.proxy, None, UserEvent::State).await else {
            continue;
        };
        let Live::Cue {
            cue, index, from, ..
        } = &screens.live
        else {
            continue;
        };
        let Cue::Song {
            song, arrangement, ..
        } = cue
        else {
            continue;
        };
        let Some(slides) = shared.songs.sung_words(song, arrangement.as_ref()) else {
            continue;
        };
        let heard = crate::words::folded(&words.text);
        let Some(to) = crate::sung::sung_slide(&slides, *index as usize, &heard) else {
            continue;
        };
        let slide = u32::try_from(to).unwrap_or(u32::MAX);
        let show = ShowCue {
            cue: cue.clone(),
            slide,
            from: from.as_deref().cloned(),
            build: 0,
        };
        if put_up(&shared, &screens.live, show).await {
            tracing::info!(
                from = index,
                to = slide,
                heard = words.text,
                "the singer moved the live slide"
            );
        }
    }
}

async fn heard(State(shared): State<Shared>) -> Response {
    Json(singer::heard(&shared.singer.get(), &shared.ear)).into_response()
}

async fn inputs(shared: &Shared, fresh: bool) -> Result<Vec<Listed>, Response> {
    let Ok(tools) = shared.media.tools() else {
        return Err(problem(
            ProblemCode::MediaToolsMissing,
            "this engine has no LGPL FFmpeg to list sound inputs with",
        ));
    };
    let ear = std::sync::Arc::clone(&shared.ear);
    match tokio::task::spawn_blocking(move || ear.inputs(&tools, fresh)).await {
        Ok(Ok(inputs)) => Ok(inputs),
        Ok(Err(error)) => {
            tracing::warn!("the sound inputs couldn't be listed: {error:#}");
            Err(problem(ProblemCode::AudioListFailed, &format!("{error:#}")))
        }
        Err(_) => Err(problem(
            ProblemCode::AudioListFailed,
            "the device list stopped",
        )),
    }
}

async fn status(State(shared): State<Shared>) -> Response {
    match inputs(&shared, false).await {
        Ok(inputs) => {
            Json(singer::status(&shared.singer.get(), &inputs, &shared.ear)).into_response()
        }
        Err(response) => response,
    }
}

async fn choose(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
        return refusal;
    }
    let request: SingerChoice = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    if let Some(fault) = request
        .device
        .as_deref()
        .and_then(crate::sound_outputs::device_fault)
    {
        return problem(ProblemCode::InvalidRequest, fault);
    }
    let inputs = match inputs(&shared, true).await {
        Ok(inputs) => inputs,
        Err(response) => return response,
    };
    let chosen = match request.device {
        None if request.channel.is_some() => {
            return problem(
                ProblemCode::InvalidRequest,
                "a channel needs a device; choose one from livepresenter singer status",
            );
        }
        None => None,
        Some(device) => {
            let Some(found) = inputs.iter().find(|l| l.input.device == device) else {
                return problem(
                    ProblemCode::AudioNoInput,
                    "choose a device from the inputs livepresenter singer status lists",
                );
            };
            let channel = request.channel.unwrap_or(1);
            if let Some(fault) = singer::channel_fault(channel, &found.input) {
                return problem(ProblemCode::InvalidRequest, &fault);
            }
            Some(KeptSinger {
                device,
                name: found.input.name.clone(),
                channel,
            })
        }
    };
    let switch = shared.singer.get().switch;
    let kept = match shared.singer.set(singer::Kept { chosen, switch }) {
        Ok(kept) => kept,
        Err(error) => return problem(ProblemCode::SettingsStoreFailed, &format!("{error:#}")),
    };
    shared.ear.want(kept.chosen.clone());
    tracing::info!(
        by = caller.id,
        listening = kept.chosen.is_some(),
        "the singer's input chosen"
    );
    Json(singer::status(&kept, &inputs, &shared.ear)).into_response()
}

async fn set_switch(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::LiveControl) {
        return refusal;
    }
    let request: livepresenter_api::singer::SingerSwitch = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    let mut kept = shared.singer.get();
    kept.switch = request.on;
    let kept = match shared.singer.set(kept) {
        Ok(kept) => kept,
        Err(error) => return problem(ProblemCode::SettingsStoreFailed, &format!("{error:#}")),
    };
    tracing::info!(by = caller.id, switch = kept.switch, "singer switch set");
    let inputs = match inputs(&shared, false).await {
        Ok(inputs) => inputs,
        Err(response) => return response,
    };
    Json(singer::status(&kept, &inputs, &shared.ear)).into_response()
}
