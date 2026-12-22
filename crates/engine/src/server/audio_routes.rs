//! Walk-in music: sound items from the media library played in turn, each dissolving into the
//! next, until stopped with a fade.

use std::sync::Arc;
use std::time::Duration;

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::audio::{
    AudioOutputChoice, AudioPause, AudioPlay, AudioStatus, AudioStop, TRACKS_MAX,
};
use livepresenter_api::library::MediaId;
use livepresenter_api::{ArmedScope, ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, object_body, problem, unarmed_agent};
use crate::audio::{Destination, Track};
use crate::sound_outputs::{self, KeptOutput, Outlet};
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
            routes::AUDIO_PAUSE,
            guarded(Access::Scope(Scope::LiveControl), post(pause)),
        )
        .route(
            routes::AUDIO_OUTPUT,
            guarded(Access::Scope(Scope::LiveView), get(outputs))
                .merge(guarded(Access::Scope(Scope::OutputsAdmin), put(choose))),
        )
}

/// What the music is doing, and whether the room can hear it.
pub(super) fn now(shared: &Shared) -> AudioStatus {
    AudioStatus {
        output_lost: shared.media.levels().output_lost(false),
        video_output_lost: shared.media.levels().output_lost(true),
        ..shared.audio.status()
    }
}

async fn status(State(shared): State<Shared>) -> Response {
    Json(now(&shared)).into_response()
}

async fn play(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::LiveControl) {
        return refusal;
    }
    let mut request: AudioPlay = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    if !(1..=TRACKS_MAX).contains(&request.media.len()) {
        return problem(
            ProblemCode::InvalidRequest,
            &format!("play 1 to {TRACKS_MAX} sound items"),
        );
    }
    if request.shuffle
        && let Some(rest) = request.media.get_mut(1..)
    {
        shuffle(rest);
    }
    let crossfade = Duration::from_millis(u32::from(request.crossfade_ms).into());
    match start(&shared, request.media, crossfade, request.repeat).await {
        Ok(status) => {
            tracing::info!(by = caller.id, "walk-in music started");
            (StatusCode::ACCEPTED, Json(status)).into_response()
        }
        Err(response) => *response,
    }
}

/// Puts `items` in a random order, each order as likely as any other.
fn shuffle<T>(items: &mut [T]) {
    for last in (1..items.len()).rev() {
        let mut bytes = [0; 8];
        if let Err(error) = getrandom::fill(&mut bytes) {
            tracing::warn!(%error, "couldn't shuffle the walk-in music");
            return;
        }
        let bound = u64::try_from(last + 1).unwrap_or(u64::MAX);
        let pick = usize::try_from(u64::from_le_bytes(bytes) % bound).unwrap_or(last);
        items.swap(last, pick);
    }
}

/// Plays the sound items in turn in place of any playing, through the chosen output.
pub(super) async fn start(
    shared: &Shared,
    media: Vec<MediaId>,
    crossfade: Duration,
    repeat: bool,
) -> Result<AudioStatus, Box<Response>> {
    let turn = shared.audio.turn();
    let refuse = |code, detail: &str| Err(Box::new(problem(code, detail)));
    let mut tracks = Vec::with_capacity(media.len());
    for id in media {
        if shared.media.slides(&id).is_none() {
            return refuse(
                ProblemCode::MediaNotFound,
                &format!("{id} isn't in the media library"),
            );
        }
        match shared.media.sound(&id) {
            Ok((source, length)) => tracks.push(Track {
                media: id,
                source,
                length,
                from: Duration::ZERO,
                until: None,
                video: false,
                hush: None,
            }),
            Err(error) => return refuse(ProblemCode::MediaUnreadable, &error.to_string()),
        }
    }
    let Ok(tools) = shared.media.tools() else {
        return refuse(
            ProblemCode::MediaToolsMissing,
            "this engine has no LGPL FFmpeg to play sound with",
        );
    };
    let audio = shared.audio.clone();
    let to = Destination {
        outlet: Some(Outlet {
            kept: Arc::clone(&shared.sound),
            video: false,
        }),
        bus: Some(Arc::clone(&shared.bus)),
        levels: shared.media.levels(),
    };
    let started = tokio::task::spawn_blocking(move || {
        audio.play(turn, &tools, tracks, crossfade, repeat, to)
    })
    .await;
    match started {
        Ok(Ok(status)) => Ok(status),
        Ok(Err(error)) => {
            tracing::warn!("the sound didn't start: {error:#}");
            refuse(ProblemCode::AudioFailed, &format!("{error:#}"))
        }
        Err(_) => refuse(ProblemCode::AudioFailed, "the music player stopped"),
    }
}

async fn stop(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::LiveControl) {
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

async fn pause(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::LiveControl) {
        return refusal;
    }
    let request: AudioPause = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    let status = shared.audio.pause(request.paused);
    tracing::info!(
        by = caller.id,
        paused = request.paused,
        "walk-in music held or played on"
    );
    Json(status).into_response()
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
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::OutputsAdmin) {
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
        None if request.pair.is_some() => {
            return problem(
                ProblemCode::InvalidRequest,
                "a pair of channels needs a device; choose one from livepresenter audio outputs",
            );
        }
        None => None,
        Some(device) => match devices.iter().find(|d| d.output.device == device) {
            Some(found) => {
                if let Some(fault) = request
                    .pair
                    .and_then(|pair| sound_outputs::pair_fault(pair, &found.output))
                {
                    return problem(ProblemCode::InvalidRequest, &fault);
                }
                Some(KeptOutput {
                    device,
                    name: found.output.name.clone(),
                    pair: request.pair.filter(|&pair| pair != 1),
                })
            }
            None => {
                return problem(
                    ProblemCode::AudioNoOutput,
                    "choose a device from livepresenter audio outputs",
                );
            }
        },
    };
    let now = shared.sound.get();
    let kept = if request.video {
        sound_outputs::Kept {
            video: chosen,
            ..now
        }
    } else {
        sound_outputs::Kept { chosen, ..now }
    };
    let kept = match shared.sound.set(kept) {
        Ok(kept) => kept,
        Err(error) => return problem(ProblemCode::SettingsStoreFailed, &format!("{error:#}")),
    };
    tracing::info!(
        by = caller.id,
        video = request.video,
        "a sound output chosen"
    );
    Json(sound_outputs::outputs(&kept, &devices)).into_response()
}
