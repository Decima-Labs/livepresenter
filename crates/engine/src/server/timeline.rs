use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

use axum::Json;
use axum::response::{IntoResponse, Response};
use livepresenter_api::command::{Command, LiveCmd, ShowCue};
use livepresenter_api::library::{Cue, SongId};
use livepresenter_api::timelines::{
    CLOCK_ENV, Timeline, TimelineClock, TimelineLoop, TimelineReading, TimelineSeek,
    TimelineTimecode, Transport, slide_at,
};
use livepresenter_api::{Live, ProblemCode, State};

use super::{Shared, UserEvent, ask, holding, perform, problem};
use crate::audio::{Destination, Track};
use crate::sound_outputs::Outlet;

const LOOK: Duration = Duration::from_millis(25);

#[derive(Debug)]
pub(super) struct Timelines {
    inner: Mutex<Inner>,
    origin: Instant,
}

#[derive(Debug, Default)]
struct Inner {
    song: Option<SongId>,
    cue: Option<Cue>,
    from: Option<livepresenter_api::library::PlaylistPlace>,
    timeline: Option<Timeline>,
    transport: Transport,
    fired_through: Option<u32>,
    timecode_ms: Option<u64>,
    audio_origin_ms: u64,
}

impl Timelines {
    pub(super) fn new() -> Self {
        Self {
            inner: Mutex::new(Inner::default()),
            origin: Instant::now(),
        }
    }

    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

pub(super) async fn run(shared: Shared) {
    loop {
        tokio::time::sleep(LOOK).await;
        tick(&shared).await;
    }
}

pub(super) fn reading(shared: &Shared) -> Option<TimelineReading> {
    let inner = shared.timeline.lock();
    let song = inner.song.clone()?;
    let timeline = inner.timeline.as_ref()?;
    Some(TimelineReading {
        song,
        playing: inner.transport.playing,
        looping: inner.transport.looping,
        position_ms: position(shared, &inner),
        clock: timeline.clock.clone(),
    })
}

pub(super) async fn attach(shared: &Shared, live: &Live) {
    let Live::Cue {
        cue: cue @ Cue::Song { song, .. },
        from,
        ..
    } = live
    else {
        stop_held(shared);
        return;
    };
    let Some(stored) = shared.songs.find(song) else {
        stop_held(shared);
        return;
    };
    let Some(timeline) = stored.timeline.clone() else {
        stop_held(shared);
        return;
    };
    let mut inner = shared.timeline.lock();
    if inner.song.as_ref() == Some(song) && inner.cue.as_ref().is_some_and(|was| was.same_item(cue))
    {
        inner.cue = Some(cue.clone());
        inner.from = from.as_deref().cloned();
        inner.timeline = Some(timeline);
        return;
    }
    inner.song = Some(song.clone());
    inner.cue = Some(cue.clone());
    inner.from = from.as_deref().cloned();
    inner.transport = Transport {
        looping: timeline.looping,
        ..Transport::default()
    };
    inner.timeline = Some(timeline);
    inner.fired_through = None;
    inner.timecode_ms = None;
    inner.audio_origin_ms = 0;
}

pub(super) async fn play(shared: &Shared) -> Response {
    if shared.follow.mode() == crate::follow::Mode::Following {
        return problem(ProblemCode::Following, "this Mac is following its main");
    }
    {
        let inner = shared.timeline.lock();
        if inner.timeline.is_none() {
            return missing();
        }
    }
    start_clock(shared, None).await;
    let clock = clock_ms(shared);
    shared.timeline.lock().transport.play(clock);
    answer(shared).await
}

pub(super) async fn pause(shared: &Shared) -> Response {
    let clock = clock_ms(shared);
    {
        let mut inner = shared.timeline.lock();
        if inner.timeline.is_none() {
            return missing();
        }
        let at = position(shared, &inner);
        inner.transport.pause(clock);
        inner.transport.held_ms = at;
    }
    shared.audio.pause(true);
    answer(shared).await
}

pub(super) async fn seek(shared: &Shared, to: TimelineSeek) -> Response {
    let clock = clock_ms(shared);
    let (cue, from, slide, audio) = {
        let mut inner = shared.timeline.lock();
        let Some(timeline) = inner.timeline.clone() else {
            return missing();
        };
        inner.transport.seek(to.position_ms, clock);
        inner.fired_through = timeline
            .cues
            .iter()
            .filter(|cue| u64::from(cue.at_ms) <= to.position_ms)
            .map(|cue| cue.at_ms)
            .next_back();
        inner.audio_origin_ms = to.position_ms;
        inner.timecode_ms = Some(to.position_ms);
        let slide = slide_at(&timeline.cues, to.position_ms);
        (
            inner.cue.clone(),
            inner.from.clone(),
            slide,
            matches!(timeline.clock, TimelineClock::Audio { .. }),
        )
    };
    if audio {
        start_clock(shared, Some(to.position_ms)).await;
        if !shared.timeline.lock().transport.playing {
            shared.audio.pause(true);
        }
    }
    if let Some(cue) = cue {
        let turn = holding(Arc::clone(&shared.live).lock_owned().await);
        let show = Command::Live(LiveCmd::ShowCue(ShowCue { cue, slide, from }));
        let response = perform(shared, show, turn).await;
        if !response.status().is_success() {
            return response;
        }
    }
    answer(shared).await
}

pub(super) async fn set_loop(shared: &Shared, set: &TimelineLoop) -> Response {
    {
        let mut inner = shared.timeline.lock();
        if inner.timeline.is_none() {
            return missing();
        }
        inner.transport.looping = set.on;
        if let Some(timeline) = inner.timeline.as_mut() {
            timeline.looping = set.on;
        }
    }
    answer(shared).await
}

pub(super) async fn timecode(shared: &Shared, at: TimelineTimecode) -> Response {
    {
        let mut inner = shared.timeline.lock();
        let Some(timeline) = inner.timeline.as_ref() else {
            return missing();
        };
        match timeline.clock {
            TimelineClock::Timecode { source } if source == at.source => {}
            TimelineClock::Timecode { .. } => {
                return problem(
                    ProblemCode::InvalidRequest,
                    "that timecode source isn't the one this timeline follows",
                );
            }
            _ => {
                return problem(
                    ProblemCode::InvalidRequest,
                    "this timeline isn't following timecode",
                );
            }
        }
        inner.timecode_ms = Some(at.position_ms);
        inner.transport.held_ms = at.position_ms;
        inner.transport.playing = true;
        inner.transport.started_at = None;
    }
    tick(shared).await;
    answer(shared).await
}

async fn tick(shared: &Shared) {
    if shared.follow.mode() == crate::follow::Mode::Following {
        return;
    }
    let clock = clock_ms(shared);
    let due = {
        let mut inner = shared.timeline.lock();
        if !inner.transport.playing {
            return;
        }
        let Some(timeline) = inner.timeline.clone() else {
            return;
        };
        let mut position_ms = position_at(shared, &inner, clock);
        let end = livepresenter_api::timelines::end_ms(&timeline.cues);
        if position_ms > end && end > 0 {
            if inner.transport.looping {
                inner.transport.seek(0, clock);
                inner.fired_through = None;
                inner.audio_origin_ms = 0;
                inner.timecode_ms = Some(0);
                position_ms = 0;
            } else {
                inner.transport.pause(clock);
                inner.transport.held_ms = end;
                return;
            }
        }
        let fired =
            livepresenter_api::timelines::due(&timeline.cues, inner.fired_through, position_ms)
                .into_iter()
                .cloned()
                .collect::<Vec<_>>();
        if let Some(last) = fired.last() {
            inner.fired_through = Some(last.at_ms);
        }
        let looped =
            position_ms == 0 && inner.fired_through.is_none() && inner.transport.held_ms == 0;
        (inner.cue.clone(), inner.from.clone(), fired, looped)
    };
    let (cue, from, fired, looped) = due;
    if looped {
        start_clock(shared, Some(0)).await;
    }
    let Some(cue) = cue else {
        return;
    };
    for item in fired {
        if let Some(slide) = item.slide {
            let turn = holding(Arc::clone(&shared.live).lock_owned().await);
            let show = Command::Live(LiveCmd::ShowCue(ShowCue {
                cue: cue.clone(),
                slide,
                from: from.clone(),
            }));
            let _ = perform(shared, show, turn).await;
        }
        if let Some(action) = item.action {
            let turn = holding(Arc::clone(&shared.live).lock_owned().await);
            let _ = perform(shared, action, turn).await;
        }
    }
}

async fn start_clock(shared: &Shared, from_ms: Option<u64>) {
    let clock = shared
        .timeline
        .lock()
        .timeline
        .as_ref()
        .map(|timeline| timeline.clock.clone());
    let Some(TimelineClock::Audio { media }) = clock else {
        if from_ms.is_none() {
            shared.audio.pause(false);
        }
        return;
    };
    let from =
        Duration::from_millis(from_ms.unwrap_or_else(|| position(shared, &shared.timeline.lock())));
    let Ok((source, length)) = shared.media.sound(&media) else {
        tracing::warn!(%media, "the timeline's audio track isn't in the library");
        return;
    };
    let Ok(tools) = shared.media.tools() else {
        tracing::warn!("this engine has no LGPL FFmpeg to play the timeline's track");
        return;
    };
    let track = Track {
        media,
        source,
        length,
        from,
        until: None,
        video: false,
        hush: None,
    };
    let audio = shared.audio.clone();
    let turn = shared.audio.turn();
    let to = Destination {
        outlet: Some(Outlet {
            kept: Arc::clone(&shared.sound),
            video: false,
        }),
        bus: Some(Arc::clone(&shared.bus)),
        levels: shared.media.levels(),
    };
    let started = tokio::task::spawn_blocking(move || {
        audio.play(turn, &tools, vec![track], Duration::ZERO, false, to)
    })
    .await;
    if !matches!(started, Ok(Ok(_))) {
        tracing::warn!("the timeline's audio track didn't start");
    }
    if from_ms.is_some() {
        shared.timeline.lock().audio_origin_ms = from.as_millis().try_into().unwrap_or(u64::MAX);
    }
}

fn missing() -> Response {
    problem(ProblemCode::InvalidRequest, "the live song has no timeline")
}

fn stop_held(shared: &Shared) {
    *shared.timeline.lock() = Inner::default();
}

fn clock_ms(shared: &Shared) -> u64 {
    if let Ok(path) = std::env::var(CLOCK_ENV)
        && let Ok(text) = std::fs::read_to_string(path)
        && let Ok(ms) = text.trim().parse()
    {
        return ms;
    }
    u64::try_from(shared.timeline.origin.elapsed().as_millis()).unwrap_or(u64::MAX)
}

fn position(shared: &Shared, inner: &Inner) -> u64 {
    position_at(shared, inner, clock_ms(shared))
}

fn position_at(shared: &Shared, inner: &Inner, clock: u64) -> u64 {
    let Some(timeline) = inner.timeline.as_ref() else {
        return 0;
    };
    match timeline.clock {
        TimelineClock::Audio { .. } if inner.transport.playing => shared
            .audio
            .status()
            .playing
            .map(|playing| inner.audio_origin_ms.saturating_add(playing.position_ms))
            .unwrap_or(inner.transport.held_ms),
        TimelineClock::Timecode { .. } => inner.timecode_ms.unwrap_or(inner.transport.held_ms),
        _ => inner.transport.position(clock),
    }
}

async fn answer(shared: &Shared) -> Response {
    match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => Json::<State>(with_reading(shared, state)).into_response(),
        Err(response) => response,
    }
}

pub(super) fn with_reading(shared: &Shared, mut state: State) -> State {
    state.timeline = reading(shared);
    state
}
