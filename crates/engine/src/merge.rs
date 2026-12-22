//! Folding copies of a song into the one kept, and taking that back.

use std::collections::{BTreeMap, HashMap, HashSet};

use livepresenter_api::duplicates::{MERGE_MAX, MergeUndone, SongMerge, SongMerged};
use livepresenter_api::library::{Cue, Label, MacroId, MergeId, PlaylistId, SongId, TimerId};
use livepresenter_api::songs::{NamedArrangement, Section, SectionId, Song};
use serde::{Deserialize, Serialize};

use crate::macros::Macros;
use crate::shelf::{Shelved, StoreError};
use crate::songs::Songs;
use crate::timers::Timers;

/// Merges kept to undo; the oldest goes when another is made.
const MERGES_KEPT: usize = 100;

/// What a merge changed, kept so it can be taken back.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct MergeRecord {
    id: MergeId,
    keeper: Song,
    merged: Vec<Song>,
    moved: Vec<Moved>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    cued: Vec<Cued>,
}

/// A playlist item as it was before the merge pointed it at the kept song.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Moved {
    playlist: PlaylistId,
    at: usize,
    cue: Cue,
}

/// What a macro's step or a countdown cued before the merge pointed it at the kept song.
#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Cued {
    by: CuedBy,
    cue: Cue,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
enum CuedBy {
    Step { r#macro: MacroId, at: usize },
    Zero(TimerId),
}

impl CuedBy {
    /// Cues `to` in place of a cue `was` picks; false when it's gone or cues something else by now.
    fn swap(
        &self,
        macros: &Macros,
        timers: &Timers,
        was: impl Fn(&Cue) -> bool,
        to: &Cue,
    ) -> Result<bool, StoreError> {
        let mut swapped = false;
        let mut swap = |cue: &mut Cue| {
            if was(cue) {
                cue.clone_from(to);
                swapped = true;
            }
        };
        match self {
            Self::Step { r#macro, at } if macros.find(r#macro).is_some() => {
                macros.change(r#macro, |held| {
                    if let Some((_, cue)) = held.commands.cues_mut().find(|(step, _)| step == at) {
                        swap(cue);
                    }
                    Ok(())
                })?;
            }
            Self::Zero(timer) if timers.find(timer).is_some() => {
                timers.change(timer, |held| {
                    if let Some(cue) = held.at_zero.as_mut().and_then(|zero| zero.item.as_mut()) {
                        swap(cue);
                    }
                    Ok(())
                })?;
            }
            Self::Step { .. } | Self::Zero(_) => {}
        }
        Ok(swapped)
    }
}

/// Every cue a macro's step puts up or a countdown puts up at zero.
fn all_cued(macros: &Macros, timers: &Timers) -> Vec<Cued> {
    let mut cued = Vec::new();
    for mut held in macros.all() {
        let id = held.id.clone();
        cued.extend(held.commands.cues_mut().map(|(at, cue)| Cued {
            by: CuedBy::Step {
                r#macro: id.clone(),
                at,
            },
            cue: cue.clone(),
        }));
    }
    cued.extend(timers.all().into_iter().filter_map(|timer| {
        Some(Cued {
            cue: timer.at_zero?.item?,
            by: CuedBy::Zero(timer.id),
        })
    }));
    cued
}

impl Shelved for MergeRecord {
    type Id = MergeId;
    const NOUN: &'static str = "song merge";
    const KEY: &'static str = "merges";
    const MAX: usize = MERGES_KEPT;

    fn id(&self) -> MergeId {
        self.id.clone()
    }
}

#[derive(Debug)]
pub enum MergeFault {
    Asked(String),
    Missing(SongId),
    Back(SongId),
    Store(StoreError),
}

impl From<StoreError> for MergeFault {
    fn from(error: StoreError) -> Self {
        Self::Store(error)
    }
}

/// Where a merged song's playlist items land on the kept song: the arrangement for its own order,
/// and for each of its named arrangements; `None` is the kept song's own order.
struct Landing {
    own: Option<Label>,
    named: HashMap<String, Option<Label>>,
}

impl Landing {
    fn of(&self, asked: Option<&Label>) -> Option<Label> {
        asked
            .and_then(|name| self.named.get(name.as_str()))
            .unwrap_or(&self.own)
            .clone()
    }
}

/// The cue pointed at the kept song, when it cues a merged one.
fn landed(cue: &Cue, keep: &SongId, landings: &HashMap<SongId, Landing>) -> Option<Cue> {
    let mut now = cue.clone();
    let Cue::Song {
        song, arrangement, ..
    } = &mut now
    else {
        return None;
    };
    *arrangement = landings.get(song)?.of(arrangement.as_ref());
    song.clone_from(keep);
    Some(now)
}

impl Songs {
    pub fn merge(
        &self,
        asked: &SongMerge,
        macros: &Macros,
        timers: &Timers,
    ) -> Result<SongMerged, MergeFault> {
        let unique: HashSet<&SongId> = asked.merge.iter().collect();
        if !(1..=MERGE_MAX).contains(&asked.merge.len())
            || unique.len() != asked.merge.len()
            || unique.contains(&asked.keep)
        {
            return Err(MergeFault::Asked(format!(
                "merge names 1 to {MERGE_MAX} different songs, none of them the song kept"
            )));
        }
        let find = |id: &SongId| self.find(id).ok_or_else(|| MergeFault::Missing(id.clone()));
        let keeper = find(&asked.keep)?;
        let merged = asked
            .merge
            .iter()
            .map(find)
            .collect::<Result<Vec<_>, _>>()?;
        let (song, landings) = folded(&keeper, &merged).map_err(|error| {
            MergeFault::Asked(format!("the songs together would break a rule: {error}"))
        })?;

        let mut moved = Vec::new();
        let mut changes: BTreeMap<PlaylistId, Vec<(usize, Cue)>> = BTreeMap::new();
        for playlist in self.playlists().playlists {
            for (at, cue) in playlist.items.iter().enumerate() {
                let Some(now) = landed(cue, &asked.keep, &landings) else {
                    continue;
                };
                moved.push(Moved {
                    playlist: playlist.id.clone(),
                    at,
                    cue: cue.clone(),
                });
                changes
                    .entry(playlist.id.clone())
                    .or_default()
                    .push((at, now));
            }
        }

        let mut cued = all_cued(macros, timers);
        cued.retain(|held| landed(&held.cue, &asked.keep, &landings).is_some());

        let record = MergeRecord {
            id: self.next_merge()?,
            keeper,
            merged,
            moved,
            cued: cued.clone(),
        };
        let undo = record.id.clone();
        let count = u32::try_from(record.moved.len()).unwrap_or(u32::MAX);
        self.merges.add(record)?;
        let song = self.update(song, None)?;
        for (id, items) in changes {
            self.places.replaced(&id, &items);
            self.playlist_change(&id, |playlist| {
                for (at, cue) in items {
                    if let Some(item) = playlist.items.get_mut(at) {
                        *item = cue;
                    }
                }
                Ok(())
            })?;
        }
        let mut macro_steps = 0u32;
        for held in &cued {
            if let Some(now) = landed(&held.cue, &asked.keep, &landings)
                && held.by.swap(macros, timers, |cue| *cue == held.cue, &now)?
                && matches!(held.by, CuedBy::Step { .. })
            {
                macro_steps += 1;
            }
        }
        for id in &asked.merge {
            self.delete(id)?;
        }
        Ok(SongMerged {
            song,
            moved: count,
            macro_steps,
            undo,
        })
    }

    /// The song the merge kept.
    pub fn merged_into(&self, id: &MergeId) -> Option<SongId> {
        Some(self.merges.find(id)?.keeper.id)
    }

    pub fn merge_undo(
        &self,
        id: &MergeId,
        macros: &Macros,
        timers: &Timers,
    ) -> Result<MergeUndone, MergeFault> {
        let all = self.merges.all();
        let record = all.iter().find(|record| &record.id == id).ok_or_else(|| {
            MergeFault::Asked(
                "no merge to undo has that id; it was undone already or is too old".to_owned(),
            )
        })?;
        let keep = &record.keeper.id;
        if all.iter().any(|later| {
            later.id > record.id
                && (&later.keeper.id == keep || later.merged.iter().any(|song| &song.id == keep))
        }) {
            return Err(MergeFault::Asked(
                "a later merge changed the same song; undo that one first".to_owned(),
            ));
        }
        if let Some(back) = record
            .merged
            .iter()
            .find(|song| self.find(&song.id).is_some())
        {
            return Err(MergeFault::Back(back.id.clone()));
        }
        let now = self.find(keep);
        let edited = now.as_ref().is_some_and(|now| {
            !folded(&record.keeper, &record.merged).is_ok_and(|(merged, _)| merged == *now)
        });
        let song = match now {
            Some(now) if edited => now,
            Some(_) => self.update(record.keeper.clone(), None)?,
            None => self.add(record.keeper.clone())?,
        };
        for merged in &record.merged {
            self.add(merged.clone())?;
        }
        let mut by_playlist: BTreeMap<&PlaylistId, Vec<&Moved>> = BTreeMap::new();
        for moved in &record.moved {
            by_playlist.entry(&moved.playlist).or_default().push(moved);
        }
        let kept = |cue: &Cue| matches!(cue, Cue::Song { song, .. } if song == keep);
        let mut count = 0u32;
        for (playlist, items) in by_playlist {
            let Some(now) = self.playlist(playlist) else {
                continue;
            };
            let back: Vec<(usize, Cue)> = items
                .iter()
                .filter(|moved| now.items.get(moved.at).is_some_and(kept))
                .map(|moved| (moved.at, moved.cue.clone()))
                .collect();
            self.places.replaced(playlist, &back);
            self.playlist_change(playlist, |list| {
                for (at, cue) in back {
                    if let Some(item) = list.items.get_mut(at).filter(|item| kept(item)) {
                        *item = cue;
                        count += 1;
                    }
                }
                Ok(())
            })?;
        }
        let mut macro_steps = 0u32;
        for held in &record.cued {
            if held.by.swap(macros, timers, kept, &held.cue)?
                && matches!(held.by, CuedBy::Step { .. })
            {
                macro_steps += 1;
            }
        }
        self.merges.delete(id)?;
        Ok(MergeUndone {
            song,
            back: record.merged.iter().map(|song| song.id.clone()).collect(),
            moved: count,
            edited,
            macro_steps,
        })
    }

    /// A merge id after every kept one, the oldest kept going first when there's no room.
    fn next_merge(&self) -> Result<MergeId, MergeFault> {
        let mut kept = self.merges.all();
        kept.sort_by(|a, b| a.id.cmp(&b.id));
        let last = kept
            .last()
            .and_then(|record| {
                record
                    .id
                    .to_string()
                    .strip_prefix("merge-")?
                    .parse::<u64>()
                    .ok()
            })
            .unwrap_or(0);
        for old in kept
            .iter()
            .take((kept.len() + 1).saturating_sub(MERGES_KEPT))
        {
            let _ = self.merges.delete(&old.id);
        }
        MergeId::try_from(format!("merge-{:010}", last + 1))
            .map_err(|error| MergeFault::Asked(error.to_string()))
    }
}

/// `keeper` with every one of `merged` folded in, as it reads back from the library, and where
/// each one's playlist items land on it.
fn folded(
    keeper: &Song,
    merged: &[Song],
) -> Result<(Song, HashMap<SongId, Landing>), serde_json::Error> {
    let mut song = keeper.clone();
    let landings = merged
        .iter()
        .map(|other| (other.id.clone(), fold(&mut song, other)))
        .collect();
    let song = serde_json::to_value(&song).and_then(serde_json::from_value)?;
    Ok((song, landings))
}

fn fill<T: Clone>(kept: &mut Option<T>, copy: Option<&T>) {
    if kept.is_none() {
        *kept = copy.cloned();
    }
}

/// Gives `kept` the chords and translation it lacks from `section`, or answers false, changing
/// nothing, when their words differ or either doesn't fit.
fn complete(kept: &mut Section, section: &Section) -> bool {
    let mut whole = kept.clone();
    fill(&mut whole.chords, section.chords.as_ref());
    fill(&mut whole.translation, section.translation.as_ref());
    let fits = words(&kept.text) == words(&section.text)
        && whole.chords_fit()
        && (whole.translation == kept.translation
            || kept.slides().count() == section.slides().count())
        && (section.translation.is_none() || whole.translation == section.translation);
    if fits {
        *kept = whole;
    }
    fits
}

/// Folds `other` into `keeper`: the details and look the keeper lacks, its sections whose words
/// the keeper lacks, chords and a translation the keeper's matching section lacks, and its orders
/// as named arrangements.
fn fold(keeper: &mut Song, other: &Song) -> Landing {
    fill(&mut keeper.ccli, other.ccli.as_ref());
    fill(&mut keeper.author, other.author.as_ref());
    fill(&mut keeper.copyright, other.copyright.as_ref());
    fill(&mut keeper.notes, other.notes.as_ref());
    fill(&mut keeper.theme, other.theme.as_ref());
    fill(&mut keeper.background, other.background.as_ref());
    let own_before = sung(keeper);
    let mut map: HashMap<&SectionId, SectionId> = HashMap::new();
    for section in &other.sections {
        if let Some(kept) = keeper
            .sections
            .iter_mut()
            .find_map(|kept| complete(kept, section).then_some(kept))
        {
            map.insert(&section.id, kept.id.clone());
        } else {
            if keeper.arrangement.is_empty() {
                keeper.arrangement.clone_from(&own_before);
            }
            let id = fresh_id(keeper, &section.id);
            keeper.sections.push(Section {
                id: id.clone(),
                ..section.clone()
            });
            map.insert(&section.id, id);
        }
    }
    let mapped = |order: &[SectionId]| -> Vec<SectionId> {
        order.iter().filter_map(|id| map.get(id).cloned()).collect()
    };
    let own = place(keeper, mapped(&sung(other)), &other.title);
    let named = other
        .arrangements
        .iter()
        .map(|named| {
            (
                named.name.as_str().to_owned(),
                place(keeper, mapped(&named.order), &named.name),
            )
        })
        .collect();
    Landing { own, named }
}

/// The arrangement on `keeper` sung in `order`, added under `name` when it has none.
fn place(keeper: &mut Song, order: Vec<SectionId>, name: &Label) -> Option<Label> {
    if order.is_empty() || order == sung(keeper) {
        return None;
    }
    if let Some(named) = keeper
        .arrangements
        .iter()
        .find(|named| named.order == order)
    {
        return Some(named.name.clone());
    }
    let taken = |name: &str| {
        keeper
            .arrangements
            .iter()
            .any(|named| named.name.as_str().to_lowercase() == name.to_lowercase())
    };
    let base: String = name.as_str().chars().take(190).collect();
    let name = (1..=keeper.arrangements.len() + 1)
        .map(|n| {
            if n == 1 {
                base.clone()
            } else {
                format!("{base} ({n})")
            }
        })
        .find(|name| !taken(name))
        .and_then(|name| Label::try_from(name).ok())?;
    keeper.arrangements.push(NamedArrangement {
        name: name.clone(),
        order,
    });
    Some(name)
}

fn sung(song: &Song) -> Vec<SectionId> {
    if song.arrangement.is_empty() {
        song.sections
            .iter()
            .map(|section| section.id.clone())
            .collect()
    } else {
        song.arrangement.clone()
    }
}

fn fresh_id(keeper: &Song, wanted: &SectionId) -> SectionId {
    let taken = |id: &SectionId| keeper.sections.iter().any(|section| &section.id == id);
    if !taken(wanted) {
        return wanted.clone();
    }
    let base: String = wanted.as_str().chars().take(20).collect();
    (2..=999)
        .filter_map(|n| SectionId::try_from(format!("{base}-{n}")).ok())
        .find(|id| !taken(id))
        .unwrap_or_else(|| wanted.clone())
}

fn words(text: &livepresenter_api::SlideText) -> String {
    text.as_str()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .map(str::to_lowercase)
        .collect::<Vec<_>>()
        .join(" ")
}
