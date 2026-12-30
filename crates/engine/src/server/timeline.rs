use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};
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

use super::{Shared, UserEvent, ask, holding, perform_now, problem};
use crate::audio::{Destination, Track};
use crate::sound_outputs::Outlet;

const LOOK: Duration = Duration::from_millis(25);

#[derive(Debug)]
struct Timelines {
    inner: Mutex<Inner>,
    origin: Instant,
    armed: AtomicBool,
    started: AtomicBool,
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
            armed: AtomicBool::new(false),
            started: AtomicBool::new(false),
        }
    }
    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn timelines() -> &'static Timelines {
    static HELD: OnceLock<Timelines> = OnceLock::new();
    HELD.get_or_init(Timelines::new)
}

pub(super) async fn run(shared: Shared) {
    loop {
        tokio::time::sleep(LOOK).await;
        tick(&shared, true).await;
    }
}

pub(super) fn armed(_shared: &Shared) -> bool {
    timelines().armed.load(Ordering::Acquire)
}

pub(super) fn reading(shared: &Shared) -> Option<TimelineReading> {
    if !armed(shared) {
        return None;
    }
    let inner = timelines().lock();
    Some(TimelineReading {
        song: inner.song.clone()?,
        playing: inner.transport.playing,
        looping: inner.transport.looping,
        position_ms: position_at(shared, &inner, clock_ms(shared)),
        clock: inner.timeline.as_ref()?.clock.clone(),
    })
}

pub(super) fn attach(shared: &Shared, live: &Live) {
    let Live::Cue {
        cue: cue @ Cue::Song { song, .. },
        from,
        ..
    } = live
    else {
        if matches!(live, Live::Nothing) {
            stop_if_armed(shared);
        }
        return;
    };
    let Some(timeline) = shared
        .songs
        .find(song)
        .and_then(|stored| stored.timeline.clone())
    else {
        stop_if_armed(shared);
        return;
    };
    let mut inner = timelines().lock();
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
    timelines().armed.store(true, Ordering::Release);
    if !timelines().started.swap(true, Ordering::AcqRel) {
        tokio::spawn(run(shared.clone()));
    }
}

pub(super) async fn play(shared: &Shared) -> Response {
    if shared.follow.mode() == crate::follow::Mode::Following {
        return problem(ProblemCode::Following, "this Mac is following its main");
    }
    if timelines().lock().timeline.is_none() {
        return missing();
    }
    start_clock(shared, None).await;
    timelines().lock().transport.play(clock_ms(shared));
    answer(shared).await
}

pub(super) async fn pause(shared: &Shared) -> Response {
    let clock = clock_ms(shared);
    {
        let mut inner = timelines().lock();
        if inner.timeline.is_none() {
            return missing();
        }
        let at = position_at(shared, &inner, clock);
        inner.transport.pause(clock);
        inner.transport.held_ms = at;
    }
    shared.audio.pause(true);
    answer(shared).await
}

pub(super) async fn seek(shared: &Shared, to: TimelineSeek) -> Response {
    let clock = clock_ms(shared);
    let (cue, from, slide, audio) = {
        let mut inner = timelines().lock();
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
        (
            inner.cue.clone(),
            inner.from.clone(),
            slide_at(&timeline.cues, to.position_ms),
            matches!(timeline.clock, TimelineClock::Audio { .. }),
        )
    };
    if audio {
        start_clock(shared, Some(to.position_ms)).await;
        if !timelines().lock().transport.playing {
            shared.audio.pause(true);
        }
    }
    if let Some(cue) = cue {
        let response = fire(
            shared,
            Command::Live(LiveCmd::ShowCue(ShowCue { cue, slide, from })),
            false,
        )
        .await;
        if !response.status().is_success() {
            return response;
        }
    }
    answer(shared).await
}

pub(super) async fn set_loop(shared: &Shared, set: &TimelineLoop) -> Response {
    {
        let mut inner = timelines().lock();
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
    let back = {
        let mut inner = timelines().lock();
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
        let back = inner.timecode_ms.is_some_and(|was| at.position_ms < was);
        inner.timecode_ms = Some(at.position_ms);
        inner.transport.held_ms = at.position_ms;
        inner.transport.playing = true;
        inner.transport.started_at = None;
        back
    };
    if back {
        return seek(
            shared,
            TimelineSeek {
                position_ms: at.position_ms,
            },
        )
        .await;
    }
    tick(shared, false).await;
    answer(shared).await
}

async fn tick(shared: &Shared, take: bool) {
    if !armed(shared) || shared.follow.mode() == crate::follow::Mode::Following {
        return;
    }
    let clock = clock_ms(shared);
    let due = {
        let mut inner = timelines().lock();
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
            let show = Command::Live(LiveCmd::ShowCue(ShowCue {
                cue: cue.clone(),
                slide,
                from: from.clone(),
            }));
            let _ = fire(shared, show, take).await;
        }
        if let Some(action) = item.action {
            let _ = fire(shared, action, take).await;
        }
    }
}

async fn start_clock(shared: &Shared, from_ms: Option<u64>) {
    let clock = timelines()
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
    let from = Duration::from_millis(from_ms.unwrap_or(timelines().lock().transport.held_ms));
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
        timelines().lock().audio_origin_ms = from.as_millis().try_into().unwrap_or(u64::MAX);
    }
}

async fn fire(shared: &Shared, command: Command, take: bool) -> Response {
    let turn = if take {
        holding(Arc::clone(&shared.live).lock_owned().await)
    } else {
        Arc::new(Mutex::new(None))
    };
    Box::pin(perform_now(shared, command, turn)).await
}

fn missing() -> Response {
    problem(ProblemCode::InvalidRequest, "the live song has no timeline")
}

fn stop_if_armed(shared: &Shared) {
    if armed(shared) {
        stop_held();
    }
}

fn stop_held() {
    *timelines().lock() = Inner::default();
    timelines().armed.store(false, Ordering::Release);
}

fn clock_ms(_shared: &Shared) -> u64 {
    let headless = std::env::var_os(livepresenter_api::HEADLESS_ENV)
        .is_some_and(|value| !value.is_empty() && value != "0");
    if headless
        && let Ok(path) = std::env::var(CLOCK_ENV)
        && let Ok(text) = std::fs::read_to_string(path)
        && let Ok(ms) = text.trim().parse()
    {
        return ms;
    }
    u64::try_from(timelines().origin.elapsed().as_millis()).unwrap_or(u64::MAX)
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
            .map_or(inner.transport.held_ms, |playing| {
                inner.audio_origin_ms.saturating_add(playing.position_ms)
            }),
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
