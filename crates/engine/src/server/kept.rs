//! What is on the screens, kept in the engine's home as it changes, so an engine that stops
//! without meaning to, as in a crash, puts it all back as it starts again: the live slide and the
//! playlist place it came from, the message, prop, lower third, stage note and stage layout, each
//! screen's look, a freeze and the timers, a running one where it would be by now. An engine
//! stopped on purpose forgets it ([`crate::home::Home::stopped`]), so it starts clear, as does one
//! that keeps crashing soon after it put them back or that was away too long.

use std::path::PathBuf;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::time::{Duration, Instant};

use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::screens::{Freeze, Unfreeze};
use livepresenter_api::timers::TimerKind;
use livepresenter_api::{Live, State as LiveState};
use serde::{Deserialize, Serialize};
use tokio::sync::{Mutex, Notify, OwnedMutexGuard};

use super::{
    Shared, Turn, UserEvent, ask, cue_macros, follow_routes, holding, perform_now, reclaim,
    remember_cleared,
};

/// How often the screens are read, for what changes without a live command, such as a timer
/// reaching zero; a live command's change is kept before it answers.
const EVERY: Duration = Duration::from_millis(250);

/// How often what stays up is kept again, so its age says when the screens last showed it.
const AGAIN_MS: i64 = 60_000;

/// How long an engine must last after putting the screens back for them not to be what crashed it.
const STEADY: Duration = Duration::from_secs(30);

/// How many times in a row the screens go back without the engine lasting before it starts clear.
const TRIES: u32 = 3;

#[derive(Debug)]
pub(super) struct Keeper {
    file: PathBuf,
    changed: Notify,
    /// The screens as last kept, compared as [`unmoving`] gives them; held while keeping, so two
    /// keeps never write out of order.
    last: Mutex<Option<Last>>,
    started: Instant,
    /// How many times in a row the screens were put back, this start's too.
    tries: AtomicU32,
    /// Whether the last keep failed, so a full disk is logged once, not four times a second.
    failing: AtomicBool,
}

#[derive(Debug)]
struct Last {
    at_ms: i64,
    tries: u32,
    seen: LiveState,
}

impl Keeper {
    pub(super) fn new(file: PathBuf) -> Self {
        Self {
            file,
            changed: Notify::new(),
            last: Mutex::new(None),
            started: Instant::now(),
            tries: AtomicU32::new(0),
            failing: AtomicBool::new(false),
        }
    }

    fn tries(&self) -> u32 {
        if self.started.elapsed() < STEADY {
            self.tries.load(Ordering::Relaxed)
        } else {
            0
        }
    }

    fn write(&self, kept: &Kept) -> anyhow::Result<()> {
        crate::home::write_private(&self.file, &serde_json::to_vec(kept)?)
    }

    /// Says the screens may have changed, so they are kept now rather than at the next read.
    pub(super) fn changed(&self) {
        self.changed.notify_one();
    }
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Kept {
    /// When the screens were read, in ms since the Unix epoch.
    at_ms: i64,
    screens: LiveState,
    /// How many times in a row they were put back by an engine that then didn't last.
    #[serde(default)]
    tries: u32,
}

fn now_ms() -> i64 {
    jiff::Timestamp::now().as_millisecond()
}

/// The screens as kept: without the sound level, walk-in music or a video's place, as a video
/// comes back on its first frame.
fn steady(mut state: LiveState) -> LiveState {
    state.sound = None;
    state.audio = None;
    if let Some(video) = &mut state.video {
        video.position_ms = 0;
    }
    state
}

/// The screens as compared with those kept last: a running timer's reading moves every second,
/// and is worked out from when it was kept instead.
fn unmoving(state: &LiveState) -> LiveState {
    let mut state = state.clone();
    for reading in state.timers.iter_mut().filter(|reading| reading.running) {
        reading.seconds = 0;
        reading.text.clear();
    }
    state
}

/// Puts back what a crash took off the screens, in `turn`, then keeps them each time they change,
/// for as long as the engine runs.
pub(super) async fn every_change(shared: Shared, turn: OwnedMutexGuard<()>) {
    let camera = put_back(&shared, holding(turn)).await;
    let keeping = async {
        loop {
            let _ = tokio::time::timeout(EVERY, shared.kept.changed.notified()).await;
            keep(&shared).await;
        }
    };
    tokio::join!(put_camera_back(&shared, camera), keeping);
}

/// Keeps the screens now, when they changed since they were last kept, so an engine killed the
/// moment a command has answered still comes back to what that command put up.
pub(super) async fn keep(shared: &Shared) {
    let mut last = shared.kept.last.lock().await;
    let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
        return;
    };
    let screens = steady(state);
    let seen = unmoving(&screens);
    let (at_ms, tries) = (now_ms(), shared.kept.tries());
    if last.as_ref().is_some_and(|last| {
        last.seen == seen && last.tries == tries && (0..AGAIN_MS).contains(&(at_ms - last.at_ms))
    }) {
        return;
    }
    let kept = if screens == LiveState::default() {
        crate::home::remove_if_present(&shared.kept.file)
    } else {
        shared.kept.write(&Kept {
            at_ms,
            screens,
            tries,
        })
    };
    let failed = shared.kept.failing.swap(kept.is_err(), Ordering::Relaxed);
    match kept {
        Ok(()) => *last = Some(Last { at_ms, tries, seen }),
        Err(error) if !failed => tracing::warn!(
            error = format!("{error:#}"),
            "couldn't keep what is on the screens"
        ),
        Err(_) => {}
    }
}

/// Puts back what was on the screens when the engine last stopped without meaning to, as after a
/// crash, so the audience sees what they saw rather than a blank screen, all but a camera, which
/// it hands back. A macro ran when its slide first went up, so none runs again.
async fn put_back(shared: &Shared, turn: Turn) -> Option<Camera> {
    let kept = match crate::tokens::read_if_present(&shared.kept.file) {
        Ok(Some(bytes)) => bytes,
        Ok(None) => return None,
        Err(error) => {
            tracing::warn!(%error, "couldn't read what was on the screens before the engine stopped");
            return None;
        }
    };
    let Ok(mut kept) = serde_json::from_slice::<Kept>(&kept) else {
        tracing::warn!(
            "what was on the screens before the engine stopped can't be read; they stay clear"
        );
        return None;
    };
    let away = now_ms().saturating_sub(kept.at_ms).max(0);
    if away / 1000 > crate::record::OVER_SECS {
        tracing::warn!(
            away_ms = away,
            "what was on the screens before the engine stopped is too old; they stay clear"
        );
        return None;
    }
    if kept.tries >= TRIES {
        tracing::warn!(
            tries = kept.tries,
            "the engine keeps stopping with what was on the screens; they stay clear, and Next goes on from there"
        );
        remember_cleared(shared, &kept.screens.live, None);
        return None;
    }
    kept.tries += 1;
    shared.kept.tries.store(kept.tries, Ordering::Relaxed);
    if let Err(error) = shared.kept.write(&kept) {
        tracing::warn!(
            error = format!("{error:#}"),
            "couldn't count putting the screens back"
        );
    }
    let mut screens = kept.screens;
    let since = away / 1000;
    for reading in screens.timers.iter_mut().filter(|reading| reading.running) {
        let up = matches!(
            shared.timers.find(&reading.timer).map(|timer| timer.kind),
            Some(TimerKind::CountUp {})
        );
        reading.seconds = if up {
            reading.seconds.saturating_add(since)
        } else {
            reading.seconds.saturating_sub(since)
        };
    }
    let frozen = screens.screens.frozen;
    // Frozen, the screens hold the frame they showed, so they freeze once the slide is back. A
    // camera may take a minute, and what goes up meanwhile must not show, so they freeze first.
    screens.screens.frozen &= follow_routes::shows_camera(&screens.live);
    let Ok(have) = ask(&shared.proxy, None, UserEvent::State).await else {
        return None;
    };
    let (mut missing, camera) =
        cue_macros::stepping(follow_routes::show_as(shared, &have, &screens, &turn)).await;
    if frozen && !screens.screens.frozen {
        let freeze = Command::Live(LiveCmd::Freeze(Freeze {}));
        let response = perform_now(shared, freeze, Arc::clone(&turn)).await;
        if !response.status().is_success() && missing.is_none() {
            missing = Some(format!("{}", response.status()));
        }
    }
    match missing {
        None => tracing::info!("put back what was on the screens before the engine stopped"),
        Some(what) => tracing::warn!(
            what,
            "couldn't put back all that was on the screens before the engine stopped"
        ),
    }
    camera.map(|show| Camera {
        show,
        live: screens.live,
        frozen,
        turn,
    })
}

/// The camera that was live, put back once all else is and the engine answers.
struct Camera {
    show: LiveCmd,
    live: Live,
    frozen: bool,
    turn: Turn,
}

async fn put_camera_back(shared: &Shared, camera: Option<Camera>) {
    let Some(Camera {
        show,
        live,
        frozen,
        turn,
    }) = camera
    else {
        return;
    };
    let start = follow_routes::start_camera(shared, show, Arc::clone(&turn));
    if let Some(what) = cue_macros::stepping(start).await {
        tracing::warn!(what, "couldn't put back the camera that was live");
        return;
    }
    if !frozen {
        return;
    }
    reclaim(shared, &turn).await;
    // Let go only to take the camera's picture, which the screens then hold.
    if let Ok(now) = ask(&shared.proxy, None, UserEvent::State).await
        && now.screens.frozen
        && follow_routes::same_live(&now.live, &live)
    {
        for command in [LiveCmd::Unfreeze(Unfreeze {}), LiveCmd::Freeze(Freeze {})] {
            perform_now(shared, Command::Live(command), Arc::clone(&turn)).await;
        }
    }
}
