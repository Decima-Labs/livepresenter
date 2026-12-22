//! Keeping a playlist pulled from Planning Center in step with its plan. Every 30 seconds while
//! Planning Center is connected, the engine reads each linked plan; when one has changed, its
//! playlist takes the change. Items still in the plan keep what the operator set on them, a song
//! taking an arrangement only when the plan gives it a new one, items the operator added stay
//! after the item they followed, and the live item stays exactly as it is: when the plan drops it,
//! it's held until it's off the screens.

use std::collections::HashSet;
use std::sync::OnceLock;
use std::time::Duration;

use livepresenter_api::Live;
use livepresenter_api::library::{Cue, Label, PlaylistId};
use livepresenter_api::planning_center::{
    PlanningCenterChange, PlanningCenterLink, PlanningCenterLinks,
};

use super::{Shared, UserEvent, ask, placed};
use crate::planning_center::{Item, LinkedPlan, Refusal, Seen, Sung, label_or};

/// Lets a verify loop check more often than every 30 seconds.
pub const EVERY_ENV: &str = "LIVEPRESENTER_PLANNING_CENTER_EVERY_S";
const EVERY: Duration = Duration::from_secs(30);

/// Reads every linked plan on the interval, while Planning Center is connected.
pub(super) async fn every_check(shared: Shared) {
    let every = std::env::var(EVERY_ENV)
        .ok()
        .and_then(|seconds| seconds.parse::<u64>().ok())
        .filter(|seconds| (1..=3600).contains(seconds))
        .map_or(EVERY, Duration::from_secs);
    let mut tick = tokio::time::interval(every);
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    loop {
        tick.tick().await;
        if !shared.planning_center.linked().is_empty() {
            check(&shared).await;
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
    link: PlanningCenterLink,
    seen: Vec<Seen>,
    taken: Taken,
) -> anyhow::Result<()> {
    shared.planning_center.change_links(|links| {
        links.retain(|kept| kept.link.playlist != link.playlist);
        links.insert(
            0,
            LinkedPlan {
                link,
                seen,
                ours: taken.ours,
                sung: taken.sung,
                holding: taken.held.is_some(),
            },
        );
    })
}

/// Reads every linked plan once and brings each changed one into its playlist.
pub(super) async fn check(shared: &Shared) -> PlanningCenterLinks {
    let _turn = one_at_a_time().await;
    for linked in shared.planning_center.linked() {
        let id = linked.link.playlist.clone();
        let read = {
            let (service_type, plan) = (linked.link.service_type.clone(), linked.link.plan.clone());
            super::planning_center_routes::off_thread(shared.clone(), move |shared| {
                shared.planning_center.plan(&service_type, &plan)
            })
            .await
        };
        let outcome = match read {
            _ if shared.songs.playlist(&id).is_none() => None,
            Err(Refusal::NotFound(_)) => None,
            Err(Refusal::Off) => break,
            Err(refusal) => Some(LinkedPlan {
                link: PlanningCenterLink {
                    checked: now(),
                    problem: Some(refusal.to_string()),
                    ..linked.link.clone()
                },
                ..linked.clone()
            }),
            Ok((_, items)) => Some(take(shared, linked.clone(), items).await),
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

/// The playlists kept in step with their plans, the latest pulled first.
pub(super) fn links(shared: &Shared) -> PlanningCenterLinks {
    PlanningCenterLinks {
        links: shared
            .planning_center
            .linked()
            .into_iter()
            .map(|kept| kept.link)
            .collect(),
    }
}

/// What a plan's items made of a playlist.
#[derive(Default)]
pub(super) struct Taken {
    /// The items the plan put there, by item key.
    pub ours: Vec<String>,
    /// The arrangement the plan gave each song, as [`LinkedPlan`] keeps it.
    pub sung: Option<Vec<Sung>>,
    /// The live item the plan dropped, kept until it's off the screens.
    pub held: Option<Label>,
}

/// What the plan last made of a playlist pulled before. For one pulled before it was linked, every
/// item that could have come from a plan counts as the plan's.
pub(super) fn before(shared: &Shared, id: &PlaylistId, standing: &[Cue], plan: &[Item]) -> Taken {
    shared
        .planning_center
        .linked()
        .into_iter()
        .find(|kept| kept.link.playlist == *id)
        .map_or_else(
            || Taken {
                ours: standing.iter().filter_map(key).collect(),
                ..Taken::default()
            },
            |kept| Taken {
                sung: Some(given(shared, &kept, plan)),
                ours: kept.ours,
                held: None,
            },
        )
}

/// The arrangements the plan had given at its last read. A link an older build kept has none, so
/// they're the ones of the songs the plan sings now just as it did then; any other song's is left
/// unknown.
fn given(shared: &Shared, linked: &LinkedPlan, plan: &[Item]) -> Vec<Sung> {
    if let Some(sung) = &linked.sung {
        return sung.clone();
    }
    let now: Vec<Seen> = plan.iter().map(Item::seen).collect();
    let as_it_was = plan
        .iter()
        .zip(&now)
        .filter(|(_, item)| titled(&linked.seen, &item.title).eq(titled(&now, &item.title)))
        .map(|(item, _)| item.clone())
        .collect();
    let (cues, _, _) = super::planning_center_routes::match_items(shared, as_it_was);
    cues.iter().filter_map(sung).collect()
}

fn titled<'a>(seen: &'a [Seen], title: &'a str) -> impl Iterator<Item = &'a Seen> {
    seen.iter().filter(move |item| item.title == title)
}

/// Brings a plan's fresh items into a playlist's standing ones, keeping the live item where it is.
/// `was` is what the plan last made of it. The answer's items go into the playlist.
pub(super) fn bring(
    shared: &Shared,
    standing: &[Cue],
    fresh: Vec<Cue>,
    was: Taken,
    live: Option<(usize, Cue)>,
) -> (Vec<Cue>, Taken) {
    let ours = fresh.iter().filter_map(key).collect();
    let (items, kept_live, sung) = merged(standing, fresh, was, live);
    let mut taken = Taken {
        ours,
        sung: Some(sung),
        held: None,
    };
    if let Some(cue) = kept_live {
        taken.ours.extend(key(&cue));
        taken.held = title(shared, &cue);
    }
    (items, taken)
}

/// Brings a plan just read into its playlist, when it changed since the last read or the playlist
/// still holds a live item the plan dropped.
async fn take(shared: &Shared, linked: LinkedPlan, items: Vec<Item>) -> LinkedPlan {
    let id = linked.link.playlist.clone();
    let seen: Vec<Seen> = items.iter().map(Item::seen).collect();
    let fresh_check = LinkedPlan {
        link: PlanningCenterLink {
            checked: now(),
            problem: None,
            ..linked.link.clone()
        },
        ..linked.clone()
    };
    let given = given(shared, &linked, &items);
    if seen == linked.seen && !linked.holding {
        return LinkedPlan {
            sung: Some(given),
            ..fresh_check
        };
    }
    let live = live_at(shared, &id).await;
    let (cues, _, _) = super::planning_center_routes::match_items(shared, items);
    let mut taken = Taken::default();
    let saved = shared.songs.playlist_change(&id, |playlist| {
        let was = Taken {
            ours: linked.ours.clone(),
            sung: Some(given),
            held: None,
        };
        let (items, made) = bring(shared, &playlist.items, cues, was, live);
        playlist.items = items;
        taken = made;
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
    let change = if seen == linked.seen {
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
        ours: taken.ours,
        sung: taken.sung,
    }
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

/// The playlist the plan's fresh items make of the one standing. An item still in the plan keeps
/// what the operator set on it, taking an arrangement as [`carried`] says; the live item is kept
/// exactly as it is, and what the plan last gave it with it, so a new arrangement comes with the
/// plan's next change; an item the plan never put there stays after the item it followed. A
/// placeholder the plan put there that's gone, filled or removed by the operator, doesn't come
/// back. The live item is answered too when the plan dropped it, since it stays until it's off the
/// screens, then the arrangements the plan has now given.
fn merged(
    now: &[Cue],
    fresh: Vec<Cue>,
    was: Taken,
    live: Option<(usize, Cue)>,
) -> (Vec<Cue>, Option<Cue>, Vec<Sung>) {
    let live_at = live
        .filter(|(at, cue)| now.get(*at).is_some_and(|item| item.same_item(cue)))
        .map(|(at, _)| at);
    let ours: HashSet<&str> = was.ours.iter().map(String::as_str).collect();
    let (mut given, mut sung_now) = (was.sung.unwrap_or_default(), Vec::new());
    let mut placed: Vec<Option<usize>> = vec![None; now.len()];
    let mut out = Vec::with_capacity(fresh.len());
    for cue in fresh {
        let last = sung(&cue)
            .and_then(|now| given.iter().position(|last| last.song == now.song))
            .map(|at| given.remove(at));
        let found = key(&cue).and_then(|wanted| {
            now.iter().enumerate().position(|(at, item)| {
                placed.get(at) == Some(&None) && key(item).as_ref() == Some(&wanted)
            })
        });
        let Some(at) = found else {
            let gone = matches!(cue, Cue::Placeholder { .. })
                && key(&cue).is_some_and(|k| ours.contains(k.as_str()));
            if !gone {
                sung_now.extend(sung(&cue));
                out.push(cue);
            }
            continue;
        };
        if let Some(slot) = placed.get_mut(at) {
            *slot = Some(out.len());
        }
        let Some(item) = now.get(at) else { continue };
        if Some(at) == live_at {
            let has_it = sung(item) == sung(&cue);
            sung_now.extend(if has_it { sung(&cue) } else { last });
            out.push(item.clone());
        } else {
            sung_now.extend(sung(&cue));
            out.push(carried(item, &cue, last.as_ref()));
        }
    }
    let mut held = None;
    for (at, item) in now.iter().enumerate() {
        let theirs = key(item).is_none_or(|k| !ours.contains(k.as_str()));
        if placed.get(at) != Some(&None) || !(theirs || Some(at) == live_at) {
            continue;
        }
        if Some(at) == live_at && !theirs {
            held = Some(item.clone());
        }
        let after = (0..at)
            .rev()
            .find_map(|before| placed.get(before).copied().flatten())
            .map_or(0, |before| before + 1);
        for slot in placed.iter_mut().flatten() {
            if *slot >= after {
                *slot += 1;
            }
        }
        if let Some(slot) = placed.get_mut(at) {
            *slot = Some(after);
        }
        out.insert(after, item.clone());
    }
    (out, held, sung_now)
}

/// The standing item, taking the plan's arrangement when the plan has changed it since it `last`
/// gave one, or when what it last gave isn't known. A plan that names none leaves one the operator
/// set.
fn carried(item: &Cue, fresh: &Cue, last: Option<&Sung>) -> Cue {
    let mut kept = item.clone();
    if let (
        Cue::Song {
            arrangement: standing,
            ..
        },
        Cue::Song { arrangement, .. },
    ) = (&mut kept, fresh)
    {
        let takes = last.map_or(arrangement.is_some(), |last| {
            *arrangement != last.arrangement
                && (arrangement.is_some() || *standing == last.arrangement)
        });
        if takes {
            standing.clone_from(arrangement);
        }
    }
    kept
}

/// The arrangement a plan's song is sung in.
fn sung(cue: &Cue) -> Option<Sung> {
    match cue {
        Cue::Song {
            song, arrangement, ..
        } => Some(Sung {
            song: song.clone(),
            arrangement: arrangement.clone(),
        }),
        _ => None,
    }
}

/// What a plan could have put in a playlist, named so the next pull finds it again.
pub(super) fn key(cue: &Cue) -> Option<String> {
    match cue {
        Cue::Song { song, .. } => Some(format!("song {song}")),
        Cue::Placeholder { title } => Some(format!("placeholder {}", title.as_str())),
        Cue::Header { title, .. } => Some(format!("header {}", title.as_str())),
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
    }
}

fn now() -> String {
    jiff::Timestamp::now().to_string()
}
