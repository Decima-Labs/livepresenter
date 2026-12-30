//! An announcement loop: a playlist item set to advance holds each slide its seconds, then the
//! next goes up on its own, on through the playlist's next items and round to its first, as the
//! slides before a service run with nobody at the desk. A video in it plays to its end instead.

use std::sync::Arc;
use std::time::{Duration, Instant};

use livepresenter_api::Live;
use livepresenter_api::command::{Command, LiveCmd, ShowCue};
use livepresenter_api::library::{Cue, PlaylistPlace, Slide};

use super::{
    Shared, Step, UserEvent, as_it_stands, ask, cue_slides, end_on, first_on, holding,
    input_routes, item_at, perform, placed, shown_after, switched_off,
};

/// How often what is live is looked at, so a slide holds at most this much past its seconds.
const LOOK: Duration = Duration::from_millis(100);

/// Holds each advancing slide from when it was first seen live, then puts the next one up.
pub(super) async fn every_slide(shared: Shared) {
    let mut seen: Option<(Live, Instant)> = None;
    loop {
        tokio::time::sleep(LOOK).await;
        let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
            continue;
        };
        let Some((live, since)) = seen.as_ref().filter(|(live, _)| *live == state.live) else {
            seen = Some((state.live, Instant::now()));
            continue;
        };
        let due = held(&shared, live).is_some_and(|hold| since.elapsed() >= hold);
        if due {
            step(&shared, live).await;
            seen = None;
        }
    }
}

/// How long the live slide holds before the next goes up, when it is a picture or words from an
/// advancing playlist item.
fn held(shared: &Shared, live: &Live) -> Option<Duration> {
    let Live::Cue {
        cue,
        slide,
        from: Some(from),
        ..
    } = live
    else {
        return None;
    };
    if matches!(slide, Slide::Video { .. }) {
        return None;
    }
    let (_, item) = advancing(shared, cue, from)?;
    Some(item.advance()?.duration())
}

/// Puts the slide after the live one up, unless something else went up meanwhile.
async fn step(shared: &Shared, was: &Live) {
    let turn = Arc::clone(&shared.live).lock_owned().await;
    let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
        return;
    };
    let Live::Cue {
        cue,
        index,
        from: Some(from),
        ..
    } = &state.live
    else {
        return;
    };
    if state.live != *was {
        return;
    }
    let Some((place, _)) = advancing(shared, cue, from) else {
        return;
    };
    let item = as_it_stands(shared, Some(&place), cue.clone());
    let Some(show) = onward(shared, &place, &item, *index).await else {
        return;
    };
    let response = perform(shared, Command::Live(LiveCmd::ShowCue(show)), holding(turn)).await;
    if !response.status().is_success() {
        tracing::warn!(status = %response.status(), "the announcement loop's next slide didn't go up");
    }
}

/// The live item's place and its playlist item as it stands now, when that item advances.
pub(super) fn advancing(
    shared: &Shared,
    cue: &Cue,
    from: &PlaylistPlace,
) -> Option<(PlaylistPlace, Cue)> {
    let place = placed(shared, from.clone(), cue)?;
    let item = item_at(shared, &place)?;
    item.advance().map(|_| (place, item))
}

/// The slide after `index` of the item at `place`: its next slide, else the first of the
/// playlist's next item, else of its first, stepping over headers, switched-off slides and inputs
/// that can't be shown now.
pub(super) async fn onward(
    shared: &Shared,
    place: &PlaylistPlace,
    item: &Cue,
    index: u32,
) -> Option<ShowCue> {
    let count = u32::try_from(cue_slides(shared, item).ok()?.len()).ok()?;
    if let Some(slide) = first_on(&switched_off(shared, item), index.saturating_add(1)..count) {
        return Some(ShowCue {
            cue: item.clone(),
            slide,
            from: Some(place.clone()),
            build: 0,
        });
    }
    let items = shared.songs.playlist(&place.playlist)?.items;
    let mut at = place.at;
    for _ in 0..items.len() {
        at = shown_after(&items, at, Step::Next).or_else(|| {
            items
                .iter()
                .position(|item| !item.is_header())
                .and_then(|at| u32::try_from(at).ok())
        })?;
        let cue = items.get(usize::try_from(at).ok()?)?.clone();
        if let Some(slide) = end_on(shared, &cue, Step::Next)
            && input_routes::ready(shared, &cue).await
        {
            return Some(ShowCue {
                cue,
                slide,
                from: Some(PlaylistPlace {
                    at,
                    ..place.clone()
                }),
                build: 0,
            });
        }
    }
    None
}
