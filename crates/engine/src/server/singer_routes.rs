//! The sound input and channel the lead vocal arrives on ([`crate::singer`]): listing the Mac's
//! inputs with the chosen one's level, choosing one, and whether Follow advances the live song
//! from its words.

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, put};
use axum::{Json, Router};
use livepresenter_api::singer::{SingerChoice, SingerFollowSet};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, object_body, problem, unarmed_agent};
use crate::singer::{self, Kept, KeptSinger, Listed};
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
            routes::SINGER_FOLLOW,
            guarded(Access::Scope(Scope::LiveView), get(follow_status))
                .merge(guarded(Access::Scope(Scope::LiveControl), put(follow_set))),
        )
}

/// Starts listening to the input chosen before the engine last stopped, if any, keeping the speech
/// model in `speech_dir` and running it on the GPU when `gpu` is set.
pub(super) fn listen(shared: &Shared, speech_dir: std::path::PathBuf, gpu: bool) {
    shared.ear.want(shared.singer.get().chosen);
    let media = std::sync::Arc::clone(&shared.media);
    shared
        .ear
        .start(move || media.tools().ok(), speech_dir, gpu);
}

async fn heard(State(shared): State<Shared>) -> Response {
    Json(singer::heard(&shared.singer.get(), &shared.ear)).into_response()
}

async fn follow_status(State(shared): State<Shared>) -> Response {
    Json(singer::follow(&shared.singer.get())).into_response()
}

async fn follow_set(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, Scope::LiveControl) {
        return refusal;
    }
    let SingerFollowSet { follow } = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    let now = shared.singer.get();
    let kept = match shared.singer.set(Kept {
        chosen: now.chosen,
        follow,
    }) {
        Ok(kept) => kept,
        Err(error) => return problem(ProblemCode::SettingsStoreFailed, &format!("{error:#}")),
    };
    tracing::info!(by = caller.id, follow = kept.follow, "singer follow set");
    Json(singer::follow(&kept)).into_response()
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
    if let Some(refusal) = unarmed_agent(&shared, &caller, Scope::OutputsAdmin) {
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
    let now = shared.singer.get();
    let kept = match shared.singer.set(Kept {
        chosen,
        follow: now.follow,
    }) {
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
