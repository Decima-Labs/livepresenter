//! What is on the screens, kept in the engine's home as it changes, so an engine that stops
//! without meaning to, as in a crash, puts it all back as it starts again: the live slide and the
//! playlist place it came from, the message, prop, lower third, stage note and stage layout, each
//! screen's look, a freeze and the timers, a running one where it would be by now. An engine
//! stopped on purpose forgets it ([`crate::home::Home::stopped`]), so it starts clear.

use std::path::PathBuf;
use std::sync::Arc;
use std::time::Duration;

use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::screens::{Freeze, Unfreeze};
use livepresenter_api::timers::TimerKind;
use livepresenter_api::{Live, State as LiveState};
use serde::{Deserialize, Serialize};
use tokio::sync::{Mutex, Notify, OwnedMutexGuard};

use super::{
    Shared, Turn, UserEvent, ask, cue_macros, follow_routes, holding, perform_now, reclaim,
};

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
    let Ok(Kept { at_ms, mut screens }) = serde_json::from_slice::<Kept>(&kept) else {
        tracing::warn!(
            "what was on the screens before the engine stopped can't be read; they stay clear"
        );
        return None;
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
    let frozen = screens.screens.frozen;
    // Frozen, the screens hold the frame they showed, so they freeze once the slide is back. A
    // camera may take a minute, and what goes up meanwhile must not show, so they freeze first.
    screens.screens.frozen &= follow_routes::shows_camera(&screens.live);
    let Ok(have) = ask(&shared.proxy, None, UserEvent::State).await else {
        return None;
    };
    let (mut missing, camera) =
        cue_macros::stepping(follow_routes::show_as(shared, &have, &screens, &turn)).await;
    let more = screens
        .lower_third
        .clone()
        .map(LiveCmd::ShowLowerThird)
        .into_iter()
        .chain((frozen && !screens.screens.frozen).then_some(LiveCmd::Freeze(Freeze {})));
    for command in more {
        let response = perform_now(shared, Command::Live(command), Arc::clone(&turn)).await;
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
