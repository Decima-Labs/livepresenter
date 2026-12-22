//! Where the playlist items that went up last, and the one a MIDI note picked, stand now, followed
//! through each change to their playlist, so Next goes on from the right one of two alike.

use std::collections::VecDeque;
use std::sync::{Mutex, PoisonError};

use livepresenter_api::library::{Cue, Playlist, PlaylistId, PlaylistPlace};

/// The live item, the sound beside it and the slide set aside, with a few to spare.
const FOLLOWED: usize = 8;

/// The latest to go up or be picked is first.
#[derive(Debug, Default)]
pub struct Places(Mutex<VecDeque<Followed>>);

#[derive(Debug)]
pub struct Followed {
    /// Where it stood as it went up or was picked, and the cue that was.
    pub from: PlaylistPlace,
    pub cue: Cue,
    /// Picked, but not up yet: one at a time, kept until the next pick.
    pub picked: bool,
    items: Vec<Cue>,
    /// Where it stands among `items`.
    pub at: Option<u32>,
}

impl Places {
    /// Follows the item that went up from the place, or was picked there.
    pub fn follow(&self, from: &PlaylistPlace, cue: &Cue, items: Vec<Cue>, picked: bool) {
        let mut places = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        places.retain(|place| {
            place.picked != picked || !(picked || (place.from == *from && place.cue.same_item(cue)))
        });
        if places.len() >= FOLLOWED
            && let Some(oldest) = places.iter().rposition(|place| !place.picked)
        {
            places.remove(oldest);
        }
        places.push_front(Followed {
            from: from.clone(),
            cue: cue.clone(),
            picked,
            items,
            at: Some(from.at),
        });
    }

    /// Follows items put in the stead of those there, as songs merged into another are.
    pub fn replaced(&self, playlist: &PlaylistId, by: &[(usize, Cue)]) {
        let mut places = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        for place in places.iter_mut().filter(|p| p.from.playlist == *playlist) {
            for (at, cue) in by {
                if let Some(item) = place.items.get_mut(*at) {
                    item.clone_from(cue);
                }
            }
        }
    }

    /// Follows the playlist's items to how it stands now, and says where the latest that `is` the
    /// one asked for stands.
    pub fn find(&self, now: &Playlist, is: impl Fn(&Followed) -> bool) -> Option<PlaylistPlace> {
        let mut places = self.0.lock().unwrap_or_else(PoisonError::into_inner);
        for place in places.iter_mut().filter(|p| p.from.playlist == now.id) {
            if place.items != now.items {
                place.at = place.at.and_then(|at| {
                    let at = moved(&place.items, &now.items, usize::try_from(at).ok()?)?;
                    u32::try_from(at).ok()
                });
                place.items.clone_from(&now.items);
            }
        }
        let mut here = places.iter().filter(|p| p.from.playlist == now.id);
        Some(PlaylistPlace {
            playlist: now.id.clone(),
            at: here.find(|place| is(place))?.at?,
        })
    }
}

/// Where the item at `at` of `was` stands in `now`: beside the same neighbours, else the same item
/// elsewhere, else the one put in its stead, as whatever fills a placeholder is. An edited item goes
/// in before the old one comes out, so one taken out is looked for just before.
fn moved(was: &[Cue], now: &[Cue], at: usize) -> Option<usize> {
    let alike = |(was, now): &(&Cue, &Cue)| was == now;
    let head = was.iter().zip(now).take_while(alike).count();
    if at < head {
        return Some(at);
    }
    let old = was.get(head..)?;
    let new = now.get(head..)?;
    let ends = old.iter().rev().zip(new.iter().rev());
    let tail = ends.take_while(alike).count();
    if at >= was.len() - tail {
        return (at + now.len()).checked_sub(was.len());
    }
    let item = was.get(at)?;
    let new = new.get(..new.len() - tail)?;
    let twins = old
        .iter()
        .take(at - head)
        .filter(|cue| *cue == item)
        .count();
    let same = |at: &usize| new.get(*at).is_some_and(|cue| cue.same_subject(item));
    let filled = matches!(item, Cue::Placeholder { .. }) && was.len() == now.len();
    (0..new.len())
        .filter(|at| new.get(*at) == Some(item))
        .nth(twins)
        .or_else(|| Some(at - head).filter(|at| filled || same(at)))
        .or_else(|| (0..new.len()).find(same))
        .map(|at| head + at)
        .or_else(|| {
            let before = head.checked_sub(1)?;
            now.get(before)?.same_subject(item).then_some(before)
        })
}
