//! A countdown reaching zero: the message counting it down comes off, the walk-in music fades
//! and the service's first item goes up, as the slides before a service give way to it. A backup
//! following its main leaves that to the main and shows what it does; once taken over, it acts on
//! the countdown it carried on.

use std::sync::{Arc, PoisonError};
use std::time::Duration;

use livepresenter_api::Live;
use livepresenter_api::command::{Command, LiveCmd, Next};
use livepresenter_api::library::{Cue, PlaylistPlace, TimerId};
use livepresenter_api::messages::ClearMessage;
use livepresenter_api::timers::AtZero;

use super::{Reached, Shared, Step, UserEvent, ask, first_from, holding, landed_on, perform};

/// How often the timers are read, so zero is acted on at most this long after it shows.
const LOOK: Duration = Duration::from_millis(100);

/// Acts on each timer with something to do at zero as it comes down to zero from above, so a
/// countdown started after its time of day, or one already past zero, does nothing.
pub(super) async fn every_tick(shared: Shared) {
    let mut above: Vec<TimerId> = Vec::new();
    loop {
        tokio::time::sleep(LOOK).await;
        let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
            continue;
        };
        let mut now_above = Vec::new();
        for reading in &state.timers {
            if reading.seconds > 0 {
                now_above.push(reading.timer.clone());
            } else if reading.running
                && above.contains(&reading.timer)
                && shared.follow.mode() != crate::follow::Mode::Following
                && let Some(at_zero) = shared
                    .timers
                    .find(&reading.timer)
                    .and_then(|timer| timer.at_zero)
            {
                reached(&shared, &reading.timer, at_zero).await;
            }
        }
        above = now_above;
    }
}

/// Whether the live item is this timer's, put up from a playlist.
async fn its_item_live(shared: &Shared, timer: &TimerId) -> bool {
    ask(&shared.proxy, None, UserEvent::State)
        .await
        .is_ok_and(|state| {
            matches!(&state.live, Live::Cue {
                cue: Cue::Timer { timer: live, .. },
                from: Some(_),
                ..
            } if live == timer)
        })
}

/// Where a countdown puts up from: the item it was set to, wherever it now stands nearest the place
/// it was named at, else that place.
pub(super) fn going_up(
    shared: &Shared,
    named: &PlaylistPlace,
    item: Option<&Cue>,
) -> Option<PlaylistPlace> {
    let items = shared.songs.playlist(&named.playlist)?.items;
    let at = usize::try_from(named.at).ok()?;
    let nearest = |same: fn(&Cue, &Cue) -> bool| {
        (0..)
            .zip(&items)
            .filter(|(_, cue)| item.is_some_and(|item| same(cue, item)))
            .map(|(found, _)| found)
            .min_by_key(|found: &usize| found.abs_diff(at))
    };
    let found = nearest(Cue::same_item).or_else(|| nearest(Cue::same_subject));
    if item.is_some() && found.is_none() {
        tracing::warn!(playlist = %named.playlist, at, "the item set to go up at zero left the playlist, so the one in its place does");
    }
    let at = found.unwrap_or(at);
    Some(PlaylistPlace {
        at: u32::try_from(at).ok()?,
        ..named.clone()
    })
}

async fn reached(shared: &Shared, timer: &TimerId, at_zero: AtZero) {
    tracing::info!(%timer, "a timer reached zero");
    // What a person is putting up holds the turn, so each look at the screens waits for it.
    let turn = Arc::clone(&shared.live).lock_owned().await;
    let reads_it = shared
        .ticking
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .as_ref()
        .is_some_and(|ticking| ticking.timers.iter().any(|(_, id)| id == timer));
    if reads_it {
        let cleared = perform(
            shared,
            Command::Live(LiveCmd::ClearMessage(ClearMessage {})),
            holding(turn),
        )
        .await;
        if !cleared.status().is_success() {
            tracing::warn!(status = %cleared.status(), "the countdown's message didn't come off at zero");
        }
    } else {
        drop(turn);
    }
    if let Some(fade) = at_zero.fade_music_ms {
        let fade = Duration::from_millis(u32::from(fade).into());
        let audio = shared.audio.clone();
        if tokio::task::spawn_blocking(move || audio.stop(fade))
            .await
            .is_err()
        {
            tracing::warn!("the walk-in music didn't fade at zero");
        }
    }
    let turn = Arc::clone(&shared.live).lock_owned().await;
    if at_zero.next && its_item_live(shared, timer).await {
        let response = perform(shared, Command::Live(LiveCmd::Next(Next {})), holding(turn)).await;
        if !response.status().is_success() {
            tracing::warn!(status = %response.status(), "the playlist's next item didn't go up at zero");
        }
        return;
    }
    let Some(named) = at_zero.go else {
        return;
    };
    let Some(place) = going_up(shared, &named, at_zero.item.as_ref()) else {
        tracing::warn!(playlist = %named.playlist, at = named.at, "nothing to put up at zero");
        return;
    };
    let response = match first_from(shared, &place, Step::Next).await {
        Some(Reached::Slide(show)) => {
            perform(shared, Command::Live(LiveCmd::ShowCue(show)), holding(turn)).await
        }
        Some(Reached::Sound(place, media)) => landed_on(shared, Some(place), media).await,
        None => {
            tracing::warn!(playlist = %place.playlist, at = place.at, "nothing to put up at zero");
            return;
        }
    };
    if !response.status().is_success() {
        tracing::warn!(status = %response.status(), "the service's first item didn't go up at zero");
    }
}
