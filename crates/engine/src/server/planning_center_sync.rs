//! Keeping a playlist pulled from Planning Center in step with its plan. Every 30 seconds while
//! Planning Center is connected, until a day after the plan ends, the engine reads each linked
//! plan; when one has changed, its playlist takes the change. Items still in the plan keep what the
//! operator set on them, a song taking an arrangement only when the plan gives it a new one, items
//! the operator added stay after the item they followed, and the live item stays exactly as it is:
//! when the plan drops it, it's held until it's off the screens.

use std::sync::OnceLock;
use std::time::{Duration, Instant};

use livepresenter_api::Live;
use livepresenter_api::library::{Cue, Label, PlaylistId, SongId};
use livepresenter_api::planning_center::{
    PlanningCenterChange, PlanningCenterFileProblem, PlanningCenterLink, PlanningCenterLinks,
};

use super::{Shared, UserEvent, ask, placed};
use crate::planning_center::{
    CALL_LIMIT, Item, LinkedPlan, Origin, Plan, Refusal, Row, Seen, at_once, key, label_or,
};

/// Lets a verify loop check more often than every 30 seconds.
pub const EVERY_ENV: &str = "LIVEPRESENTER_PLANNING_CENTER_EVERY_S";
const EVERY: Duration = Duration::from_secs(30);

/// Reads the linked plans on the interval, while Planning Center is connected. The first read since
/// the engine started takes ended plans too, since one may have been given a new date meanwhile.
pub(super) async fn every_check(shared: Shared) {
    let every = std::env::var(EVERY_ENV)
        .ok()
        .and_then(|seconds| seconds.parse::<u64>().ok())
        .filter(|seconds| (1..=3600).contains(seconds))
        .map_or(EVERY, Duration::from_secs);
    let mut tick = tokio::time::interval(every);
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut all = true;
    loop {
        tick.tick().await;
        if !shared.planning_center.linked().is_empty() {
            check(&shared, all).await;
            all = false;
        }
    }
}

/// One pull or check at a time, so one never writes back a link the other just changed.
pub(super) async fn one_at_a_time() -> tokio::sync::MutexGuard<'static, ()> {
    static TURN: OnceLock<tokio::sync::Mutex<()>> = OnceLock::new();
    TURN.get_or_init(Default::default).lock().await
}

/// Records a plan just pulled into a playlist as linked to it, the latest first.
pub(super) fn link(
    shared: &Shared,
    mut link: PlanningCenterLink,
    seen: Vec<Seen>,
    taken: Taken,
    ends: Option<String>,
) -> anyhow::Result<()> {
    shared.planning_center.change_links(|links| {
        let was = links.iter().find(|k| k.link.playlist == link.playlist);
        link.files = was.map_or_else(Vec::new, |was| was.link.files.clone());
        links.retain(|kept| kept.link.playlist != link.playlist);
        links.insert(
            0,
            LinkedPlan {
                link,
                seen,
                ours: Vec::new(),
                rows: Some(taken.rows),
                removed: taken.removed,
                waiting: taken.waiting,
                holding: taken.held.is_some(),
                ends,
            },
        );
    })
}

/// Reads the linked plans once, `all` of them or those not over, and brings each changed one into
/// its playlist. Pulls and fills wait only while the changes land, never on Planning Center.
pub(super) async fn check(shared: &Shared, all: bool) -> PlanningCenterLinks {
    let began = jiff::Timestamp::now();
    let mut due = shared.planning_center.linked();
    due.retain(|kept| all || kept.followed(began));
    let read = super::planning_center_routes::off_thread(shared.clone(), move |shared| {
        let deadline = Instant::now() + CALL_LIMIT;
        Ok(at_once(due, |kept| {
            let id = kept.link.playlist.clone();
            let stands = shared.songs.playlist(&id).is_some();
            let read = stands.then(|| shared.planning_center.linked_plan(&kept.link, deadline));
            (id, read)
        }))
    })
    .await
    .unwrap_or_default();
    let _turn = one_at_a_time().await;
    for (id, read) in read {
        // The link as pulls and edits made meanwhile left it.
        let linked = shared.planning_center.link_of(&id);
        let Some(linked) = linked.filter(|linked| !linked.read_since(began)) else {
            continue;
        };
        let outcome = match read {
            _ if shared.songs.playlist(&id).is_none() => None,
            // Pulled again since it was found gone.
            None => continue,
            Some(Err(Refusal::NotFound(_))) => None,
            Some(Err(Refusal::Off)) => break,
            Some(Err(refusal)) => Some(LinkedPlan {
                link: PlanningCenterLink {
                    checked: began.to_string(),
                    problem: Some(refusal.to_string()),
                    ..linked.link.clone()
                },
                ..linked.clone()
            }),
            Some(Ok(plan)) => Some(take(shared, linked.clone(), plan, began).await),
        };
        let kept = shared.planning_center.change_links(|links| {
            let at = links.iter().position(|kept| kept.link.playlist == id);
            match (at, outcome) {
                (Some(at), Some(outcome)) => {
                    if let Some(slot) = links.get_mut(at) {
                        *slot = outcome;
                    }
                }
                (Some(at), None) => {
                    links.remove(at);
                }
                (None, _) => {}
            }
        });
        if let Err(error) = kept {
            tracing::warn!(
                error = format!("{error:#}"),
                "couldn't keep the linked plans"
            );
        }
    }
    links(shared)
}

/// The playlists kept in step with their plans, the latest pulled first, each with the files that
/// didn't come in for the placeholders it still has.
pub(super) fn links(shared: &Shared) -> PlanningCenterLinks {
    let mut links: Vec<PlanningCenterLink> = Vec::new();
    for mut link in shared.planning_center.linked().into_iter().map(|k| k.link) {
        if !link.files.is_empty() {
            let items = shared.songs.playlist(&link.playlist).map(|p| p.items);
            let items = items.unwrap_or_default();
            link.files.retain(|file| {
                let waits =
                    |cue: &Cue| matches!(cue, Cue::Placeholder { title } if *title == file.title);
                items.iter().any(waits)
            });
        }
        links.push(link);
    }
    PlanningCenterLinks { links }
}

/// Keeps why the file attached to a plan's `item` didn't come in, or with none, that nothing is
/// wrong with it. The caller holds the turn.
pub(super) fn note_file(
    shared: &Shared,
    playlist: &PlaylistId,
    item: &str,
    problem: Option<PlanningCenterFileProblem>,
) {
    let kept = shared.planning_center.change_links(|links| {
        if let Some(kept) = links.iter_mut().find(|k| k.link.playlist == *playlist) {
            kept.link.files.retain(|file| file.item != item);
            kept.link.files.extend(problem);
        }
    });
    if let Err(error) = kept {
        tracing::warn!(
            error = format!("{error:#}"),
            "couldn't keep why a plan item's file didn't come in"
        );
    }
}

/// What a plan's items made of a playlist.
#[derive(Default)]
pub(super) struct Taken {
    /// The playlist's items, each with where it came from.
    pub rows: Vec<Row>,
    /// The plan's items the operator removed.
    pub removed: Vec<Row>,
    /// Live songs whose new order waits, as the plan last had them.
    pub waiting: Vec<Seen>,
    /// The live item the plan dropped, kept until it's off the screens.
    pub held: Option<Label>,
}

impl Taken {
    pub fn items(&self) -> Vec<Cue> {
        self.rows.iter().map(|row| row.cue.clone()).collect()
    }
}

/// Brings a plan's items as `seen`, making the `fresh` cues, into a playlist's standing ones,
/// keeping the live item where it is. For a playlist pulled before it was linked, every item that
/// could have come from a plan counts as the plan's.
pub(super) fn bring(
    shared: &Shared,
    linked: Option<&LinkedPlan>,
    standing: &[Cue],
    seen: &[Seen],
    fresh: Vec<Cue>,
    live: Option<(usize, Cue)>,
) -> Taken {
    let unlinked = |cue: &Cue| {
        let from = key(cue).map_or(Origin::Operator, |_| Origin::Dropped);
        Row::new(cue.clone(), from, None)
    };
    let mut linked = linked.cloned();
    if let Some(linked) = &mut linked {
        linked.follow(standing);
    }
    let (rows, removed, was) = linked.map_or_else(
        || (standing.iter().map(unlinked).collect(), vec![], vec![]),
        |linked| (linked.rows.unwrap_or_default(), linked.removed, linked.seen),
    );
    let (rows, held) = merged(rows, &was, seen, fresh, live);
    Taken {
        removed: still_out(removed, &rows, &paired(&was, seen)),
        waiting: Vec::new(),
        rows,
        held: held.and_then(|cue| title(shared, &cue)),
    }
}

/// Brings a plan just read into its playlist, when it changed since the last read or the playlist
/// still holds a live item the plan dropped or a live song still waits for its new order.
async fn take(
    shared: &Shared,
    linked: LinkedPlan,
    Plan { items, ends, .. }: Plan,
    began: jiff::Timestamp,
) -> LinkedPlan {
    let id = linked.link.playlist.clone();
    let seen: Vec<Seen> = items.iter().map(Item::seen).collect();
    let fresh_check = LinkedPlan {
        link: PlanningCenterLink {
            checked: began.to_string(),
            problem: None,
            ..linked.link.clone()
        },
        ends: ends.clone(),
        ..linked.clone()
    };
    // A file kept before ids were has none to compare.
    let same = |(was, now): (&Seen, &Seen)| {
        let id = was.id.clone().or_else(|| now.id.clone());
        Seen { id, ..was.clone() } == *now
    };
    let unchanged = seen.len() == linked.seen.len() && linked.seen.iter().zip(&seen).all(same);
    if unchanged && !linked.holding && linked.waiting.is_empty() {
        let mut now = LinkedPlan {
            seen,
            ..fresh_check
        };
        if let Some(playlist) = shared.songs.playlist(&id) {
            now.follow(&playlist.items);
        }
        return now;
    }
    let live = live_at(shared, &id).await;
    let songs = live_songs(shared).await;
    let made = super::planning_center_routes::match_items(shared, items, Some(&songs));
    let (mut taken, was) = (Taken::default(), Some(&linked));
    let saved = shared.songs.playlist_change(&id, |playlist| {
        taken = bring(shared, was, &playlist.items, &seen, made.cues, live);
        playlist.items = taken.items();
        Ok(())
    });
    if let Err(error) = saved {
        tracing::warn!(playlist = %id, %error, "couldn't bring a plan's change into its playlist");
        return LinkedPlan {
            link: PlanningCenterLink {
                problem: Some(format!(
                    "the playlist couldn't take the plan's change: {error}"
                )),
                ..fresh_check.link
            },
            ..linked
        };
    }
    let held = taken.held.clone();
    let change = if unchanged {
        linked
            .link
            .change
            .clone()
            .map(|change| PlanningCenterChange {
                held: held.clone(),
                ..change
            })
    } else {
        Some(PlanningCenterChange {
            held: held.clone(),
            kept: made.kept,
            ..changed(&linked.seen, &seen)
        })
    };
    tracing::info!(playlist = %id, held = held.is_some(), "a linked plan changed its playlist");
    LinkedPlan {
        link: PlanningCenterLink {
            change,
            ..fresh_check.link
        },
        seen,
        holding: held.is_some(),
        ours: Vec::new(),
        rows: Some(taken.rows),
        removed: taken.removed,
        waiting: made.waiting,
        ends,
    }
}

/// The songs Next steps through: the live one, or one a picture or video went up over.
pub(super) async fn live_songs(shared: &Shared) -> Vec<SongId> {
    let state = ask(&shared.proxy, None, UserEvent::State).await;
    let Ok(Live::Cue { cue, .. }) = state.map(|state| state.live) else {
        return Vec::new();
    };
    let under = super::remembered(&shared.set_aside).map(|under| under.cue);
    let songs = std::iter::once(cue)
        .chain(under)
        .filter_map(|cue| match cue {
            Cue::Song { song, .. } => Some(song),
            _ => None,
        });
    songs.collect()
}

/// The live item's place in the playlist, when what's on the screens went up from it.
pub(super) async fn live_at(shared: &Shared, id: &PlaylistId) -> Option<(usize, Cue)> {
    let state = ask(&shared.proxy, None, UserEvent::State).await.ok()?;
    let Live::Cue {
        cue,
        from: Some(from),
        ..
    } = state.live
    else {
        return None;
    };
    if from.playlist != *id {
        return None;
    }
    let place = placed(shared, *from, &cue)?;
    Some((usize::try_from(place.at).ok()?, cue))
}

/// The rows the plan's fresh items make of those standing. An item still in the plan stays the
/// operator's to change, taking only what the plan changes, as [`carried`] says; one they removed
/// stays out unless the plan makes it another; one they added stays after the item it followed. The
/// live item is kept exactly as it is, and what the plan last gave it with it, so a new
/// arrangement comes with the plan's next change. The live item is answered too when the plan
/// dropped it, since it stays until it's off the screens.
fn merged(
    rows: Vec<Row>,
    was: &[Seen],
    seen: &[Seen],
    fresh: Vec<Cue>,
    live: Option<(usize, Cue)>,
) -> (Vec<Row>, Option<Cue>) {
    let live = live
        .filter(|(at, cue)| rows.get(*at).is_some_and(|row| row.cue.same_item(cue)))
        .map(|(at, _)| at);
    let mut standing: Vec<Option<Row>> = rows.into_iter().map(Some).collect();
    // Each row with the place it stood at, for the operator's to follow.
    let mut out: Vec<(Option<usize>, Row)> = Vec::with_capacity(standing.len());
    let named = seen.iter().zip(paired(was, seen)).enumerate();
    let named = named.filter(|(_, (now, _))| !now.nameless());
    for ((at, (now, old)), cue) in named.zip(fresh) {
        let find = |wanted: &dyn Fn(&Row) -> bool| {
            let mut standing = standing.iter();
            standing.position(|row| row.as_ref().is_some_and(wanted))
        };
        let place = find(&|row| old.map(Origin::Plan) == Some(row.from)).or_else(|| {
            find(&|row| !matches!(row.from, Origin::Plan(_)) && key(&row.cue) == key(&cue))
        });
        let row = place.and_then(|place| standing.get(place)?.clone());
        let before = old.and_then(|old| was.get(old));
        let unchanged = before.is_some_and(|was| was.detail == now.detail && same_name(was, now));
        let next = row.as_ref().map(|row| carried(row, &cue, unchanged));
        // The live item the plan made another is held, and the other comes beside it.
        let (Some(mut row), Some(next)) = (
            row.filter(|row| place != live || next.as_ref().and_then(key) == key(&row.cue)),
            next,
        ) else {
            if place.is_some() || !before.is_some_and(|was| same_name(was, now)) {
                out.push((None, Row::new(cue.clone(), Origin::Plan(at), Some(cue))));
            }
            continue;
        };
        if let Some(slot) = place.and_then(|place| standing.get_mut(place)) {
            *slot = None;
        }
        row.from = Origin::Plan(at);
        if place != live {
            row.cue = next;
        }
        if place != live || arranged(&row.cue) == arranged(&cue) {
            row.gave = Some(cue);
        }
        out.push((place, row));
    }
    let mut held = None;
    for (at, row) in standing.into_iter().enumerate() {
        let Some(mut row) = row else { continue };
        if row.from != Origin::Operator {
            if Some(at) != live {
                continue;
            }
            row.from = Origin::Dropped;
            held = Some(row.cue.clone());
        }
        let after = (0..at)
            .rev()
            .find_map(|before| out.iter().position(|(place, _)| *place == Some(before)))
            .map_or(0, |before| before + 1);
        out.insert(after, (Some(at), row));
    }
    (out.into_iter().map(|(_, row)| row).collect(), held)
}

/// The operator's removed rows the plan still has, but for any it put back itself.
fn still_out(removed: Vec<Row>, rows: &[Row], pairs: &[Option<usize>]) -> Vec<Row> {
    let still = |mut row: Row| {
        let from = |old: &Option<usize>| old.map(Origin::Plan) == Some(row.from);
        row.from = Origin::Plan(pairs.iter().position(from)?);
        let back = rows.iter().any(|other| other.from == row.from);
        (!back).then_some(row)
    };
    removed.into_iter().filter_map(still).collect()
}

fn same_name(was: &Seen, now: &Seen) -> bool {
    was.kind == now.kind && was.title == now.title
}

/// Which item of the plan's last read each item of the fresh one is: by its id, then by its kind
/// and title, in order.
fn paired(was: &[Seen], seen: &[Seen]) -> Vec<Option<usize>> {
    let mut left: Vec<Option<&Seen>> = was.iter().map(Some).collect();
    let mut claim = |same: &dyn Fn(&Seen) -> bool| {
        let at = left.iter().position(|old| old.is_some_and(same))?;
        *left.get_mut(at)? = None;
        Some(at)
    };
    let by_id = |now: &Seen| claim(&|old| now.id.is_some() && old.id == now.id);
    let by_id: Vec<Option<usize>> = seen.iter().map(by_id).collect();
    let pairs = seen.iter().zip(by_id);
    pairs
        .map(|(now, at)| at.or_else(|| claim(&|old| same_name(old, now))))
        .collect()
}

/// What an item still in the plan becomes. One the operator swapped or renamed since the plan last
/// gave it stays theirs, and otherwise it becomes what the plan makes it now, a song taking an
/// arrangement when the plan has changed it, or when what it last gave isn't known. A plan that
/// names none leaves one the operator set, and a renamed header keeps its colour.
fn carried(row: &Row, fresh: &Cue, unchanged: bool) -> Cue {
    let mut kept = row.cue.clone();
    let unfilled = matches!(kept, Cue::Placeholder { .. });
    let known = (unchanged && !unfilled).then_some(fresh);
    let last = row.gave.as_ref().or(known);
    if key(fresh) != key(&kept) {
        return match (&mut kept, fresh) {
            _ if last.is_some_and(|last| key(last) != key(&row.cue)) => kept,
            (Cue::Header { title, .. }, Cue::Header { title: new, .. }) => {
                title.clone_from(new);
                kept
            }
            _ => fresh.clone(),
        };
    }
    let last = last.filter(|last| key(last) == key(fresh)).map(arranged);
    if let (
        Cue::Song {
            arrangement: standing,
            ..
        },
        Cue::Song { arrangement, .. },
    ) = (&mut kept, fresh)
    {
        let takes = last.map_or(arrangement.is_some(), |last| {
            arrangement.as_ref() != last && (arrangement.is_some() || standing.as_ref() == last)
        });
        if takes {
            standing.clone_from(arrangement);
        }
    }
    kept
}

/// The arrangement a song is sung in.
fn arranged(cue: &Cue) -> Option<&Label> {
    match cue {
        Cue::Song { arrangement, .. } => arrangement.as_ref(),
        _ => None,
    }
}

/// The name the operator knows a held item by.
fn title(shared: &Shared, cue: &Cue) -> Option<Label> {
    match cue {
        Cue::Song { song, .. } => shared
            .songs
            .find(song)
            .map(|song| song.title)
            .or_else(|| label_or(&song.to_string(), "The live song")),
        Cue::Placeholder { title } | Cue::Header { title, .. } => Some(title.clone()),
        _ => label_or("", "The live item"),
    }
}

/// What changed from one read of a plan to the next, by the items' titles.
fn changed(was: &[Seen], fresh: &[Seen]) -> PlanningCenterChange {
    fn named(seen: &Seen) -> (&str, &str) {
        (seen.kind.as_str(), seen.title.as_str())
    }
    let mut left: Vec<Option<&Seen>> = was.iter().map(Some).collect();
    let (mut added, mut changed, mut common_now) = (Vec::new(), Vec::new(), Vec::new());
    for item in fresh {
        let found = left
            .iter_mut()
            .find(|slot| slot.is_some_and(|old| named(old) == named(item)))
            .and_then(Option::take);
        match found {
            Some(old) => {
                if old.detail != item.detail {
                    changed.push(item);
                }
                common_now.push(named(item));
            }
            None => added.push(item),
        }
    }
    let removed: Vec<&Seen> = left.into_iter().flatten().collect();
    let gone: Vec<(&str, &str)> = removed.iter().map(|seen| named(seen)).collect();
    let mut common_was: Vec<(&str, &str)> = was.iter().map(named).collect();
    for item in &gone {
        if let Some(at) = common_was.iter().position(|old| old == item) {
            common_was.remove(at);
        }
    }
    let label = |items: &[&Seen]| -> Vec<Label> {
        items
            .iter()
            .filter_map(|seen| label_or(&seen.title, "Untitled item"))
            .collect()
    };
    PlanningCenterChange {
        at: now(),
        added: label(&added),
        removed: label(&removed),
        changed: label(&changed),
        moved: common_was != common_now,
        held: None,
        kept: Vec::new(),
    }
}

fn now() -> String {
    jiff::Timestamp::now().to_string()
}
