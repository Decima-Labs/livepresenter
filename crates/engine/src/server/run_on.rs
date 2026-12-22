//! A video that runs on: when it plays to its end, the playlist's next item goes up, as a
//! video before the first carol goes straight to its lyrics; in an announcement loop the
//! playlist's first item follows its last. Whether it runs on is read from its
//! playlist item as it ends, so setting it while the video plays counts.

use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Duration;

use tokio::sync::mpsc::{UnboundedReceiver, UnboundedSender};

use livepresenter_api::Live;
use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::library::{Cue, PlaylistPlace, Slide};

use super::announce::onward;
use super::{
    Reached, Shared, Step, UserEvent, ask, following, holding, item_at, landed_on, perform, placed,
    play_now, stepped,
};

/// How often a running video is checked for its end.
const LOOK: Duration = Duration::from_millis(25);

/// Hands each video that went up from a playlist, as it starts, to the task that watches for its end.
#[derive(Debug)]
pub(super) struct RunOn {
    watches: UnboundedSender<Watch>,
}

/// A video's playing session, the item it went up as and its place in the playlist.
#[derive(Debug)]
pub(super) struct Watch {
    session: u64,
    cue: Cue,
    from: PlaylistPlace,
}

impl RunOn {
    pub(super) fn new() -> (Self, UnboundedReceiver<Watch>) {
        let (watches, receiver) = tokio::sync::mpsc::unbounded_channel();
        (Self { watches }, receiver)
    }
}

/// Watches the session that just started if its video went up from a playlist.
pub(super) fn watch(shared: &Shared, live: &Live, session: u64) {
    if let Live::Cue {
        cue: cue @ Cue::Media { .. },
        from: Some(from),
        ..
    } = live
    {
        let _ = shared.run_on.watches.send(Watch {
            session,
            cue: cue.clone(),
            from: (**from).clone(),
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

/// Puts the playlist's next item up if the video's item is set to run on, unless something else
/// went up as the video ended; a video there plays, as a click on it would.
async fn run_on(shared: &Shared, watch: &Watch) {
    let Some((place, item)) = placed(shared, watch.from.clone(), &watch.cue)
        .and_then(|place| item_at(shared, &place).map(|item| (place, item)))
    else {
        return;
    };
    let runs_on = matches!(
        item,
        Cue::Media {
            then_next: true,
            ..
        }
    );
    if !runs_on && item.advance().is_none() {
        return;
    }
    let turn = Arc::clone(&shared.live).lock_owned().await;
    let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
        return;
    };
    let still = matches!(&state.live, Live::Cue { cue, .. } if cue.same_item(&watch.cue))
        && shared.player.on_screen().load(Ordering::Acquire) == watch.session;
    if !still {
        return;
    }
    let command = if item.advance().is_some() {
        let index = match &state.live {
            Live::Cue { index, .. } => *index,
            _ => 0,
        };
        let Some(show) = onward(shared, &place, &item, index).await else {
            return;
        };
        LiveCmd::ShowCue(show)
    } else {
        match stepped(shared, Step::Next).await {
            Ok(Reached::Slide(show)) => LiveCmd::ShowCue(show),
            Ok(Reached::Sound(place, media)) if following(shared).is_none() => {
                landed_on(shared, Some(place), media).await;
                return;
            }
            _ => return,
        }
    };
    let response = perform(shared, Command::Live(command), holding(turn)).await;
    if !response.status().is_success() {
        tracing::warn!(status = %response.status(), "the playlist's next item didn't follow the video");
        return;
    }
    let _turn = Arc::clone(&shared.live).lock_owned().await;
    let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
        return;
    };
    let video = matches!(
        state.live,
        Live::Cue {
            slide: Slide::Video { .. },
            ..
        }
    );
    if video && !state.video.is_some_and(|video| video.playing) {
        let played = play_now(shared).await;
        if !played.status().is_success() {
            tracing::warn!(status = %played.status(), "the video after the video didn't play");
        }
    }
}
