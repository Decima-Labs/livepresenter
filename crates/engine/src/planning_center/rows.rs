//! Which of a plan's items each item of its playlist came from. It's followed through every edit
//! as it's made, so an item the operator filled, swapped, renamed or moved is still known as its
//! plan item's, and one they removed as removed.

use livepresenter_api::library::{Cue, Playlist, PlaylistId};
use serde::{Deserialize, Serialize};

use super::{LinkedPlan, PlanningCenter};

/// Where a playlist's item came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Origin {
    Operator,
    /// The plan's item at this place in [`LinkedPlan::seen`].
    Plan(usize),
    /// An item the plan has dropped since.
    Dropped,
}

/// One item of a linked playlist.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct Row {
    pub cue: Cue,
    pub from: Origin,
    /// What the plan last made of the item, so what it changes is told from what the operator set.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub gave: Option<Cue>,
}

impl Row {
    pub fn new(cue: Cue, from: Origin, gave: Option<Cue>) -> Self {
        Self { cue, from, gave }
    }
}

/// What a plan could have put in a playlist, named so the next pull finds it again.
pub fn key(cue: &Cue) -> Option<String> {
    match cue {
        Cue::Song { song, .. } => Some(format!("song {song}")),
        Cue::Placeholder { title } => Some(format!("placeholder {}", title.as_str())),
        Cue::Header { title, .. } => Some(format!("header {}", title.as_str())),
        _ => None,
    }
}

impl LinkedPlan {
    /// The playlist's items as they stand, each with where it came from.
    pub fn rows_of(&self, items: &[Cue]) -> Vec<Row> {
        let mut now = self.clone();
        now.follow(items);
        now.rows.unwrap_or_default()
    }

    /// Takes the playlist's items as they stand.
    pub fn follow(&mut self, items: &[Cue]) {
        self.rows = Some(match self.rows.take() {
            Some(rows) => followed(rows, &mut self.removed, items),
            None => self.told(items),
        });
    }

    /// The rows of a link kept before rows were: the plan's are told by their keys, in its order.
    fn told(&self, items: &[Cue]) -> Vec<Row> {
        let named = (0_usize..).zip(&self.seen);
        let named = named.filter(|(_, seen)| !seen.nameless());
        let places = named.map(|(at, _)| Origin::Plan(at));
        let places = places.chain(std::iter::repeat(Origin::Dropped));
        let mut ours: Vec<(&String, Origin)> = self.ours.iter().zip(places).collect();
        let told = |cue: &Cue| {
            let key = key(cue);
            let at = ours
                .iter()
                .position(|(left, _)| Some(*left) == key.as_ref());
            let from = at.map_or(Origin::Operator, |at| ours.remove(at).1);
            Row::new(cue.clone(), from, None)
        };
        items.iter().map(told).collect()
    }

    /// The id of the plan's item a row came from.
    pub fn id_of(&self, row: &Row) -> Option<&str> {
        match row.from {
            Origin::Plan(at) => self.seen.get(at)?.id.as_deref(),
            _ => None,
        }
    }
}

impl PlanningCenter {
    /// Follows an edit just made to a playlist, when it's linked to a plan. `now` reads it.
    pub fn follow(&self, id: &PlaylistId, now: impl FnOnce() -> Option<Playlist>) {
        if self.link_of(id).is_none() {
            return;
        }
        let kept = self.change_links(|links| {
            let linked = links.iter_mut().find(|kept| kept.link.playlist == *id);
            if let (Some(linked), Some(now)) = (linked, now()) {
                linked.follow(&now.items);
            }
        });
        if let Err(error) = kept {
            tracing::warn!(playlist = %id, error = format!("{error:#}"), "couldn't follow a linked playlist's change");
        }
    }
}

/// The rows once their items read as `items`: those that read the same keep where they came from,
/// and when as many are new as are gone, each new one stands in for one gone, in order. Otherwise
/// the plan's that are gone go to `removed`, and a new one that reads as one there is it, put back.
fn followed(mut rows: Vec<Row>, removed: &mut Vec<Row>, items: &[Cue]) -> Vec<Row> {
    let same = |(row, item): &(&Row, &Cue)| row.cue == **item;
    let head = rows.iter().zip(items).take_while(same).count();
    let (left, now) = (rows.iter().skip(head).rev(), items.iter().skip(head).rev());
    let tail = left.zip(now).take_while(same).count();
    let last = rows.split_off(rows.len() - tail);
    let mut gone: Vec<Option<Row>> = rows.drain(head..).map(Some).collect();
    let middle = items.get(head..items.len() - tail).unwrap_or_default();
    let mut find = |item: &Cue| {
        let mut gone = gone.iter_mut();
        gone.find(|row| row.as_ref().is_some_and(|row| row.cue == *item))?
            .take()
    };
    let mut found: Vec<Option<Row>> = middle.iter().map(&mut find).collect();
    let gone: Vec<Row> = gone.into_iter().flatten().collect();
    if gone.len() == found.iter().filter(|row| row.is_none()).count() {
        for (slot, row) in found.iter_mut().filter(|row| row.is_none()).zip(gone) {
            *slot = Some(row);
        }
    } else {
        let new = found.iter_mut().zip(middle);
        for (slot, item) in new.filter(|(slot, _)| slot.is_none()) {
            let back = removed.iter().rposition(|row| row.cue == *item);
            *slot = back.map(|at| removed.remove(at));
        }
        removed.extend(gone.into_iter().filter(|row| row.from != Origin::Operator));
    }
    rows.extend(found.into_iter().zip(middle).map(|(row, item)| {
        let mut row = row.unwrap_or_else(|| Row::new(item.clone(), Origin::Operator, None));
        row.cue = item.clone();
        row
    }));
    rows.extend(last);
    rows
}
