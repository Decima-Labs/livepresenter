//! What is on the screens, kept in the engine's home as it changes, so an engine that stops
//! without meaning to, as in a crash, puts it all back as it starts again: the live slide and the
//! playlist place it came from, the message, prop, lower third, stage note and stage layout, each
//! screen's look, a freeze and the timers, a running one where it would be by now. An engine
//! stopped on purpose forgets it ([`crate::home::Home::stopped`]), so it starts clear.

use std::path::PathBuf;
use std::time::Duration;

use livepresenter_api::State as LiveState;
use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::screens::Freeze;
use livepresenter_api::timers::TimerKind;
use serde::{Deserialize, Serialize};
use tokio::sync::{Mutex, Notify};

use super::{Shared, UserEvent, ask, follow_routes, no_turn, perform_now};

/// How often the screens are read, for what changes without a live command, such as a timer
/// reaching zero; a live command's change is kept before it answers.
const EVERY: Duration = Duration::from_millis(250);

#[derive(Debug)]
pub(super) struct Keeper {
    file: PathBuf,
    changed: Notify,
    /// The screens as last kept, compared as [`unmoving`] gives them; held while keeping, so two
    /// keeps never write out of order.
    last: Mutex<Option<LiveState>>,
}

impl Keeper {
    pub(super) fn new(file: PathBuf) -> Self {
        Self {
            file,
            changed: Notify::new(),
            last: Mutex::new(None),
        }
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

/// Keeps the screens each time they change, for as long as the engine runs.
pub(super) async fn every_change(shared: Shared) {
    loop {
        let _ = tokio::time::timeout(EVERY, shared.kept.changed.notified()).await;
        keep(&shared).await;
    }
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
    if last.as_ref() == Some(&seen) {
        return;
    }
    let kept = if screens == LiveState::default() {
        crate::home::remove_if_present(&shared.kept.file)
    } else {
        serde_json::to_vec(&Kept {
            at_ms: now_ms(),
            screens,
        })
        .map_err(anyhow::Error::from)
        .and_then(|bytes| crate::home::write_private(&shared.kept.file, &bytes))
    };
    match kept {
        Ok(()) => *last = Some(seen),
        Err(error) => tracing::warn!(
            error = format!("{error:#}"),
            "couldn't keep what is on the screens"
        ),
    }
}

/// Puts back what was on the screens when the engine last stopped without meaning to, as after a
/// crash, so the audience sees what they saw rather than a blank screen.
pub(super) async fn put_back(shared: &Shared) {
    let kept = match std::fs::read(&shared.kept.file) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return,
        Err(error) => {
            tracing::warn!(%error, "couldn't read what was on the screens before the engine stopped");
            return;
        }
    };
    let Ok(Kept { at_ms, mut screens }) = serde_json::from_slice::<Kept>(&kept) else {
        tracing::warn!(
            "what was on the screens before the engine stopped can't be read; they stay clear"
        );
        return;
    };
    let since = now_ms().saturating_sub(at_ms).max(0) / 1000;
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
    // Frozen, the screens hold the frame they showed, so they freeze once the slide is back.
    let frozen = std::mem::take(&mut screens.screens.frozen);
    let turn = shared.live.lock().await;
    let Ok(have) = ask(&shared.proxy, None, UserEvent::State).await else {
        return;
    };
    let mut missing = follow_routes::show_as(shared, &have, &screens).await;
    let more = screens
        .lower_third
        .clone()
        .map(LiveCmd::ShowLowerThird)
        .into_iter()
        .chain(frozen.then_some(LiveCmd::Freeze(Freeze {})));
    for command in more {
        let response = perform_now(shared, Command::Live(command), no_turn()).await;
        if !response.status().is_success() && missing.is_none() {
            missing = Some(format!("{}", response.status()));
        }
    }
    drop(turn);
    shared.kept.changed();
    match missing {
        None => tracing::info!("put back what was on the screens before the engine stopped"),
        Some(what) => tracing::warn!(
            what,
            "couldn't put back all that was on the screens before the engine stopped"
        ),
    }
}
