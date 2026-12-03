//! A video that runs on: when it plays to its end, the playlist's next item goes up, as a
//! video before the first carol goes straight to its lyrics.

use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Duration;

use tokio::sync::mpsc::{UnboundedReceiver, UnboundedSender};

use livepresenter_api::Live;
use livepresenter_api::command::{Command, LiveCmd, Next};
use livepresenter_api::library::Cue;

use super::{Shared, UserEvent, ask, perform};

/// How often a running video is checked for its end.
const LOOK: Duration = Duration::from_millis(25);

/// Hands each video that runs on, as it starts, to the task that watches for its end.
#[derive(Debug)]
pub(super) struct RunOn {
    watches: UnboundedSender<Watch>,
}

/// A video's playing session and the item it went up as.
#[derive(Debug)]
pub(super) struct Watch {
    session: u64,
    cue: Cue,
}

impl RunOn {
    pub(super) fn new() -> (Self, UnboundedReceiver<Watch>) {
        let (watches, receiver) = tokio::sync::mpsc::unbounded_channel();
        (Self { watches }, receiver)
    }
}

/// Watches the session that just started if its video went up from a playlist to run on.
pub(super) fn watch(shared: &Shared, live: &Live, session: u64) {
    if let Live::Cue {
        cue: cue @ Cue::Media {
            then_next: true, ..
        },
        from: Some(_),
        ..
    } = live
    {
        let _ = shared.run_on.watches.send(Watch {
            session,
            cue: cue.clone(),
        });
    }
}

/// Watches each video handed over until it ends, is replaced or another is handed over. Putting
/// the next item up runs the live path, which starts videos, so it runs here rather than in a
/// task the live path spawns.
pub(super) async fn run(shared: Shared, mut watches: UnboundedReceiver<Watch>) {
    let on_screen = shared.player.on_screen();
    let ended = shared.player.ended();
    let mut next = watches.recv().await;
    while let Some(watch) = next.take() {
        loop {
            tokio::time::sleep(LOOK).await;
            if let Ok(newer) = watches.try_recv() {
                next = Some(newer);
                break;
            }
            if ended.load(Ordering::Acquire) == watch.session {
                run_on(&shared, &watch).await;
                break;
            }
            if on_screen.load(Ordering::Acquire) != watch.session {
                break;
            }
        }
        if next.is_none() {
            next = watches.recv().await;
        }
    }
}

/// Puts the playlist's next item up, unless something else went up as the video ended.
async fn run_on(shared: &Shared, watch: &Watch) {
    let turn = Arc::clone(&shared.live).lock_owned().await;
    let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
        return;
    };
    let still = matches!(&state.live, Live::Cue { cue, .. } if cue.same_item(&watch.cue))
        && shared.player.on_screen().load(Ordering::Acquire) == watch.session;
    if !still {
        return;
    }
    let response = perform(shared, Command::Live(LiveCmd::Next(Next {})), Some(turn)).await;
    if !response.status().is_success() {
        tracing::warn!(status = %response.status(), "the playlist's next item didn't follow the video");
    }
}
