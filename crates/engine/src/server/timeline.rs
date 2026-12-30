use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Mutex, OnceLock, PoisonError};
use std::time::{Duration, Instant};

use axum::Json;
use axum::response::{IntoResponse, Response};
use livepresenter_api::command::{Command, LiveCmd, ShowCue};
use livepresenter_api::library::{Cue, SongId};
use livepresenter_api::songs::Song;
use livepresenter_api::timelines::{
    CLOCK_ENV, Timeline, TimelineClock, TimelineLoop, TimelineReading, TimelineSeek,
    TimelineTimecode, Transport, slide_at,
};
use livepresenter_api::{Live, ProblemCode, State};

use super::{Shared, Turn, UserEvent, ask, holding, perform_now, problem};
use crate::audio::{Destination, Track};
use crate::sound_outputs::Outlet;

const LOOK: Duration = Duration::from_millis(25);
const JITTER_MS: u64 = 80;

#[derive(Debug)]
struct Timelines {
    inner: Mutex<Inner>,
    origin: Instant,
    armed: AtomicBool,
    started: AtomicBool,
    own: AtomicBool,
    generation: AtomicU64,
}

#[derive(Debug, Default)]
struct Inner {
    song: Option<SongId>,
    cue: Option<Cue>,
    slide: Option<u32>,
    from: Option<livepresenter_api::library::PlaylistPlace>,
    timeline: Option<Timeline>,
    transport: Transport,
    fired_through: Option<u32>,
    timecode_ms: Option<u64>,
    pending_back: Option<u64>,
    audio_origin_ms: u64,
}

impl Timelines {
    pub(super) fn new() -> Self {
        Self {
            inner: Mutex::new(Inner::default()),
            origin: Instant::now(),
            armed: AtomicBool::new(false),
            started: AtomicBool::new(false),
            own: AtomicBool::new(false),
            generation: AtomicU64::new(0),
        }
    }
    fn lock(&self) -> std::sync::MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }
    fn bump(&self) {
        self.generation.fetch_add(1, Ordering::AcqRel);
    }
}

fn timelines() -> &'static Timelines {
    static HELD: OnceLock<Timelines> = OnceLock::new();
    HELD.get_or_init(Timelines::new)
}

pub(super) async fn run(shared: Shared) {
    loop {
        tokio::time::sleep(LOOK).await;
        if !armed(&shared) {
            timelines().started.store(false, Ordering::Release);
            return;
        }
        tick(&shared, None).await;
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
    if timelines().own.load(Ordering::Acquire) {
        if let Live::Cue {
            cue: cue @ Cue::Song { song, .. },
            index,
            from,
            ..
        } = live
            && timelines().lock().song.as_ref() == Some(song)
        {
            let mut inner = timelines().lock();
            inner.cue = Some(cue.clone());
            inner.slide = Some(*index);
            inner.from = from.as_deref().cloned();
        }
        return;
    }
    let Live::Cue {
        cue: cue @ Cue::Song { song, .. },
        index,
        from,
        ..
    } = live
    else {
        stop_if_armed(shared);
        return;
    };
    if armed(shared) {
        let inner = timelines().lock();
        let same = inner.song.as_ref() == Some(song)
            && inner.slide == Some(*index)
            && inner.cue.as_ref().is_some_and(|was| was.same_item(cue));
        drop(inner);
        if !same {
            stop_held();
        } else {
            return;
        }
    }
    let Some(timeline) = shared.songs.timeline(song) else {
        stop_if_armed(shared);
        return;
    };
    let mut inner = timelines().lock();
    inner.song = Some(song.clone());
    inner.cue = Some(cue.clone());
    inner.slide = Some(*index);
    inner.from = from.as_deref().cloned();
    inner.transport = Transport {
        looping: timeline.looping,
        ..Transport::default()
    };
    inner.timeline = Some(timeline);
    inner.fired_through = None;
    inner.timecode_ms = None;
    inner.pending_back = None;
    inner.audio_origin_ms = 0;
    timelines().armed.store(true, Ordering::Release);
    timelines().bump();
    if !timelines().started.swap(true, Ordering::AcqRel) {
        tokio::spawn(run(shared.clone()));
    }
}

pub(super) fn song_changed(shared: &Shared, song: &Song) {
    if !armed(shared) || timelines().lock().song.as_ref() != Some(&song.id) {
        return;
    }
    let Some(timeline) = song.timeline.clone() else {
        stop_held();
        return;
    };
    let mut inner = timelines().lock();
    inner.timeline = Some(timeline);
    inner.fired_through = None;
    timelines().bump();
}

pub(super) fn song_gone(_shared: &Shared, id: &SongId) {
    if timelines().lock().song.as_ref() == Some(id) {
        stop_held();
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
    timelines().bump();
    shared.audio.pause(true);
    answer(shared).await
}

pub(super) async fn seek(shared: &Shared, to: TimelineSeek, turn: &Turn) -> Response {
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
        inner.pending_back = None;
        (
            inner.cue.clone(),
            inner.from.clone(),
            slide_at(&timeline.cues, to.position_ms),
            matches!(timeline.clock, TimelineClock::Audio { .. }),
        )
    };
    timelines().bump();
    if audio {
        start_clock(shared, Some(to.position_ms)).await;
        if !timelines().lock().transport.playing {
            shared.audio.pause(true);
        }
    }
    if let Some(cue) = cue
        && timelines().lock().slide != Some(slide)
    {
        let response = fire(
            shared,
            Command::Live(LiveCmd::ShowCue(ShowCue { cue, slide, from })),
            turn,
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

pub(super) async fn timecode(shared: &Shared, at: TimelineTimecode, turn: &Turn) -> Response {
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
        if !inner.transport.playing {
            None
        } else {
            let last = inner.timecode_ms.unwrap_or(inner.transport.held_ms);
            if at.position_ms < last
                && last - at.position_ms <= JITTER_MS
                && inner.pending_back.is_none()
            {
                inner.pending_back = Some(at.position_ms);
                None
            } else {
                inner.pending_back = None;
                let back = at.position_ms < last;
                inner.timecode_ms = Some(at.position_ms);
                inner.transport.held_ms = at.position_ms;
                Some(back)
            }
        }
    };
    let Some(back) = back else {
        return answer(shared).await;
    };
    if back {
        return seek(
            shared,
            TimelineSeek {
                position_ms: at.position_ms,
            },
            turn,
        )
        .await;
    }
    tick(shared, Some(turn)).await;
    answer(shared).await
}

async fn tick(shared: &Shared, turn: Option<&Turn>) {
    if !armed(shared) || shared.follow.mode() == crate::follow::Mode::Following {
        return;
    }
    let clock = clock_ms(shared);
    let generation = timelines().generation.load(Ordering::Acquire);
    let due = {
        let mut inner = timelines().lock();
        if !inner.transport.playing {
            return;
        }
        let Some(timeline) = inner.timeline.clone() else {
            return;
        };
        let mut position_ms = position_at(shared, &inner, clock);
        let fired =
            livepresenter_api::timelines::due(&timeline.cues, inner.fired_through, position_ms)
                .into_iter()
                .cloned()
                .collect::<Vec<_>>();
        if let Some(last) = fired.last() {
            inner.fired_through = Some(last.at_ms);
        }
        let end = livepresenter_api::timelines::end_ms(&timeline.cues);
        let mut looped = false;
        if position_ms > end && end > 0 {
            if inner.transport.looping {
                inner.transport.seek(0, clock);
                inner.fired_through = None;
                inner.audio_origin_ms = 0;
                inner.timecode_ms = Some(0);
                position_ms = 0;
                looped = true;
            } else {
                inner.transport.pause(clock);
                inner.transport.held_ms = end;
            }
        }
        let mut groups: Vec<(u32, Option<u32>, Vec<Command>)> = Vec::new();
        for cue in fired {
            if groups.last().is_none_or(|group| group.0 != cue.at_ms) {
                groups.push((cue.at_ms, None, Vec::new()));
            }
            let group = groups.last_mut().expect("a cue starts a group");
            if cue.slide.is_some() {
                group.1 = cue.slide;
            }
            if let Some(action) = cue.action {
                group.2.push(action);
            }
        }
        (inner.cue.clone(), inner.from.clone(), groups, looped)
    };
    let (cue, from, groups, looped) = due;
    if looped {
        start_clock(shared, Some(0)).await;
    }
    let Some(cue) = cue else {
        return;
    };
    for (_, slide, actions) in groups {
        if let Some(slide) = slide
            && timelines().lock().slide != Some(slide)
            && let Some(turn) = hold(shared, turn).await
            && timelines().generation.load(Ordering::Acquire) == generation
        {
            let response = fire(
                shared,
                Command::Live(LiveCmd::ShowCue(ShowCue {
                    cue: cue.clone(),
                    slide,
                    from: from.clone(),
                })),
                &turn,
            )
            .await;
            if !response.status().is_success() {
                tracing::warn!(status = %response.status(), "a timeline slide didn't go up");
            }
        }
        for action in actions {
            let Some(turn) = hold(shared, turn).await else {
                return;
            };
            if timelines().generation.load(Ordering::Acquire) != generation {
                return;
            }
            let response = fire(shared, action, &turn).await;
            if !response.status().is_success() {
                tracing::warn!(status = %response.status(), "a timeline action didn't run");
            }
        }
    }
}

async fn hold(shared: &Shared, turn: Option<&Turn>) -> Option<Turn> {
    if let Some(turn) = turn {
        if turn
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .is_none()
        {
            let guard = Arc::clone(&shared.live).lock_owned().await;
            *turn.lock().unwrap_or_else(PoisonError::into_inner) = Some(guard);
        }
        return Some(Arc::clone(turn));
    }
    Some(holding(Arc::clone(&shared.live).lock_owned().await))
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

async fn fire(shared: &Shared, command: Command, turn: &Turn) -> Response {
    timelines().own.store(true, Ordering::Release);
    let response = Box::pin(perform_now(shared, command, Arc::clone(turn))).await;
    timelines().own.store(false, Ordering::Release);
    response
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
    timelines().bump();
}

fn clock_ms(shared: &Shared) -> u64 {
    if shared.headless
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
