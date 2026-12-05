//! Planning Center Services LIVE, driven from the booth: once it's turned on in Setup, taking an
//! item of a pulled plan's playlist live moves Services LIVE to that item of the plan.

use std::time::Duration;

use livepresenter_api::Live;
use livepresenter_api::library::{Cue, PlaylistId};

use super::planning_center_routes::off_thread;
use super::planning_center_sync::key;
use super::{Shared, UserEvent, ask, placed};

/// How often what is live is looked at, so Services LIVE follows within this much.
const LOOK: Duration = Duration::from_millis(200);

/// Moves Services LIVE each time another item of a pulled plan's playlist goes live. Items that go
/// live while it moves are caught up with once it's done, so it only ever chases the latest.
pub(super) async fn every_item(shared: Shared) {
    let mut was: Option<(PlaylistId, usize)> = None;
    loop {
        tokio::time::sleep(LOOK).await;
        let now = live_place(&shared).await;
        if now == was {
            continue;
        }
        was.clone_from(&now);
        let Some((playlist, at)) = now else {
            continue;
        };
        if !shared.planning_center.advances() {
            continue;
        }
        let Some((service_type, plan, item, items)) = plan_item(&shared, &playlist, at) else {
            continue;
        };
        let moved = off_thread(shared.clone(), move |shared| {
            shared
                .planning_center
                .advance(&service_type, &plan, item, items)
        })
        .await;
        match moved {
            Ok(()) => {
                tracing::info!(playlist = %playlist, item, "moved Services LIVE");
                shared.planning_center.note_live(None);
            }
            Err(refusal) => {
                tracing::warn!(playlist = %playlist, item, %refusal, "Services LIVE didn't move");
                shared.planning_center.note_live(Some(refusal.to_string()));
            }
        }
    }
}

/// The playlist and place the live item went up from, when it went up from one.
async fn live_place(shared: &Shared) -> Option<(PlaylistId, usize)> {
    let state = ask(&shared.proxy, None, UserEvent::State).await.ok()?;
    let Live::Cue {
        cue,
        from: Some(from),
        ..
    } = state.live
    else {
        return None;
    };
    let place = placed(shared, *from, &cue)?;
    Some((place.playlist, usize::try_from(place.at).ok()?))
}

/// The plan item a linked playlist's item came from: the plan's service type and id, the item's
/// place among the plan's items as last read, and how many there were. None for an item the
/// operator added, a header, or a playlist no plan was pulled into.
fn plan_item(
    shared: &Shared,
    playlist: &PlaylistId,
    at: usize,
) -> Option<(String, String, usize, usize)> {
    let linked = shared
        .planning_center
        .linked()
        .into_iter()
        .find(|kept| kept.link.playlist == *playlist)?;
    let items = shared.songs.playlist(playlist)?.items;
    if matches!(items.get(at)?, Cue::Header { .. }) {
        return None;
    }
    // The plan's items stand in the playlist in the plan's order, among any the operator added.
    let mut next = 0;
    let mut nth = None;
    for (place, cue) in items.iter().enumerate() {
        let ours = key(cue).is_some_and(|key| linked.ours.get(next) == Some(&key));
        if place == at {
            nth = ours.then_some(next);
            break;
        }
        if ours {
            next += 1;
        }
    }
    // A header with no name made no playlist item.
    let item = linked
        .seen
        .iter()
        .enumerate()
        .filter(|(_, seen)| seen.kind != "header" || !seen.title.is_empty())
        .nth(nth?)
        .map(|(place, _)| place)?;
    Some((
        linked.link.service_type,
        linked.link.plan,
        item,
        linked.seen.len(),
    ))
}
