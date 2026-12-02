//! Walk-in music: sound items from the media library played in turn, each dissolving into the
//! next, until stopped with a fade.

use std::time::Duration;

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::audio::{AudioOutputChoice, AudioPlay, AudioStop, TRACKS_MAX};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, object_body, problem, unarmed_agent};
use crate::audio::Track;
use crate::sound_outputs::{self, KeptOutput};
use crate::tokens::Caller;

pub(super) fn routes() -> Router<Shared> {
    Router::new()
        .route(
            routes::AUDIO,
            guarded(Access::Scope(Scope::LiveView), get(status)),
        )
        .route(
            routes::AUDIO_PLAY,
            guarded(Access::Scope(Scope::LiveControl), post(play)),
        )
        .route(
            routes::AUDIO_STOP,
            guarded(Access::Scope(Scope::LiveControl), post(stop)),
        )
        .route(
            routes::AUDIO_OUTPUT,
            guarded(Access::Scope(Scope::LiveView), get(outputs))
                .merge(guarded(Access::Scope(Scope::OutputsAdmin), put(choose))),
        )
}

async fn status(State(shared): State<Shared>) -> Response {
    Json(shared.audio.status()).into_response()
}

async fn play(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, Scope::LiveControl) {
        return refusal;
    }
    let request: AudioPlay = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    if !(1..=TRACKS_MAX).contains(&request.media.len()) {
        return problem(
            ProblemCode::InvalidRequest,
            &format!("play 1 to {TRACKS_MAX} sound items"),
        );
    }
    let mut tracks = Vec::with_capacity(request.media.len());
    for id in request.media {
        if shared.media.slides(&id).is_none() {
            return problem(
                ProblemCode::MediaNotFound,
                &format!("{id} isn't in the media library"),
            );
        }
        match shared.media.sound(&id) {
            Ok((source, length)) => tracks.push(Track {
                media: id,
                source,
                length,
            }),
            Err(error) => return problem(ProblemCode::MediaUnreadable, &error.to_string()),
        }
    }
    let Ok(tools) = shared.media.tools() else {
        return problem(
            ProblemCode::MediaToolsMissing,
            "this engine has no LGPL FFmpeg to play sound with",
        );
    };
    let crossfade = Duration::from_millis(u32::from(request.crossfade_ms).into());
    let audio = shared.audio.clone();
    let chosen = shared.sound.get().chosen;
    let started = tokio::task::spawn_blocking(move || {
        let device = match chosen {
            Some(chosen) => Some(device_index(&tools, &chosen)?),
            None => None,
        };
        audio.play(&tools, tracks, crossfade, request.repeat, device)
    })
    .await;
    match started {
        Ok(Ok(status)) => {
            tracing::info!(by = caller.id, "walk-in music started");
            (StatusCode::ACCEPTED, Json(status)).into_response()
        }
        Ok(Err(error)) => {
            tracing::warn!("walk-in music didn't start: {error:#}");
            problem(ProblemCode::AudioFailed, &format!("{error:#}"))
        }
        Err(_) => problem(ProblemCode::AudioFailed, "the music player stopped"),
    }
}

async fn stop(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, Scope::LiveControl) {
        return refusal;
    }
    let request: AudioStop = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    let fade = Duration::from_millis(u32::from(request.fade_ms).into());
    let audio = shared.audio.clone();
    match tokio::task::spawn_blocking(move || audio.stop(fade)).await {
        Ok(status) => {
            tracing::info!(by = caller.id, "walk-in music stopping");
            Json(status).into_response()
        }
        Err(_) => problem(ProblemCode::AudioFailed, "the music player stopped"),
    }
}

/// Where the chosen output sits in FFmpeg's list now, which changes as devices come and go.
fn device_index(tools: &crate::ffmpeg::Tools, chosen: &KeptOutput) -> anyhow::Result<u32> {
    let devices = sound_outputs::list(tools)?;
    let Some(found) = devices.iter().find(|d| d.output.device == chosen.device) else {
        anyhow::bail!(
            "the chosen sound output, {}, isn't connected; connect it or choose another",
            chosen.name
        );
    };
    tracing::info!(device = found.index, name = %found.output.name, "walk-in music plays through the chosen output");
    Ok(found.index)
}

async fn outputs(State(shared): State<Shared>) -> Response {
    let Ok(tools) = shared.media.tools() else {
        return problem(
            ProblemCode::MediaToolsMissing,
            "this engine has no LGPL FFmpeg to list sound outputs with",
        );
    };
    match tokio::task::spawn_blocking(move || sound_outputs::list(&tools)).await {
        Ok(Ok(devices)) => {
            Json(sound_outputs::outputs(&shared.sound.get(), &devices)).into_response()
        }
        Ok(Err(error)) => {
            tracing::warn!("the sound outputs couldn't be listed: {error:#}");
            problem(ProblemCode::AudioListFailed, &format!("{error:#}"))
        }
        Err(_) => problem(ProblemCode::AudioListFailed, "the device list stopped"),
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
    let request: AudioOutputChoice = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    if let Some(fault) = request
        .device
        .as_deref()
        .and_then(sound_outputs::device_fault)
    {
        return problem(ProblemCode::InvalidRequest, fault);
    }
    let Ok(tools) = shared.media.tools() else {
        return problem(
            ProblemCode::MediaToolsMissing,
            "this engine has no LGPL FFmpeg to list sound outputs with",
        );
    };
    let devices = match tokio::task::spawn_blocking(move || sound_outputs::list(&tools)).await {
        Ok(Ok(devices)) => devices,
        Ok(Err(error)) => {
            return problem(ProblemCode::AudioListFailed, &format!("{error:#}"));
        }
        Err(_) => {
            return problem(ProblemCode::AudioListFailed, "the device list stopped");
        }
    };
    let chosen = match request.device {
        None => None,
        Some(device) => match devices.iter().find(|d| d.output.device == device) {
            Some(found) => Some(KeptOutput {
                device,
                name: found.output.name.clone(),
            }),
            None => {
                return problem(
                    ProblemCode::AudioNoOutput,
                    "choose a device from livepresenter audio outputs",
                );
            }
        },
    };
    let kept = match shared.sound.set(sound_outputs::Kept { chosen }) {
        Ok(kept) => kept,
        Err(error) => return problem(ProblemCode::SettingsStoreFailed, &format!("{error:#}")),
    };
    tracing::info!(by = caller.id, "walk-in music's sound output chosen");
    Json(sound_outputs::outputs(&kept, &devices)).into_response()
}
