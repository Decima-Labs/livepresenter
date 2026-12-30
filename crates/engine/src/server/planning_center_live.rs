//! Planning Center Services LIVE, driven from the booth: once it's turned on in Setup, taking an
//! item of a pulled plan's playlist live moves Services LIVE to that item of the plan.

use std::time::{Duration, Instant};

use livepresenter_api::Live;
use livepresenter_api::library::PlaylistId;

use super::planning_center_routes::off_thread;
use super::{Shared, UserEvent, ask, placed};
use crate::planning_center::{Origin, Refusal};

/// How often what is live is looked at, so Services LIVE follows within this much.
const LOOK: Duration = Duration::from_millis(200);
/// How long a move Planning Center failed waits before it's tried again.
const AGAIN: Duration = Duration::from_secs(5);

/// Moves Services LIVE each time another item of a pulled plan's playlist goes live. Items that go
/// live while it moves are caught up with once it's done, so it only ever chases the latest. A move
/// Planning Center failed is tried again while its item stays live.
pub(super) async fn every_item(shared: Shared) {
    let mut was: Option<(PlaylistId, usize)> = None;
    let mut again: Option<Instant> = None;
    loop {
        tokio::time::sleep(LOOK).await;
        let now = live_place(&shared).await;
        if now == was && again.is_none_or(|due| Instant::now() < due) {
            continue;
        }
        was.clone_from(&now);
        again = None;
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
                if matches!(refusal, Refusal::Unreachable(_)) {
                    again = Some(Instant::now() + AGAIN);
                }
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
    let linked = shared.planning_center.link_of(playlist)?;
    let rows = linked.rows_of(&shared.songs.playlist(playlist)?.items);
    let Origin::Plan(item) = rows.get(at)?.from else {
        return None;
    };
    if linked.seen.get(item)?.kind == "header" {
        return None;
    }
    Some((
        linked.link.service_type,
        linked.link.plan,
        item,
        linked.seen.len(),
    ))
}
