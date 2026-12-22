//! Filling a pulled playlist's placeholders from the library in one step. Each placeholder is
//! matched as the plan it was pulled from has it: a song by CCLI number, then by title, or made
//! from the plan's lyrics when asked; a Bible reading by the passage its title names; anything else
//! by the name of a video, picture, sound, presentation or timer, taken only when one name is
//! plainly closest; failing those, by the file attached to the plan's item. Only placeholders
//! change, and a placeholder is never live.

use std::collections::HashSet;
use std::time::Instant;

use axum::Json;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use livepresenter_api::ProblemCode;
use livepresenter_api::library::{Cue, Label, Playlist, PlaylistId};
use livepresenter_api::planning_center::{
    PlanningCenterFill, PlanningCenterFillBy, PlanningCenterFilled, PlanningCenterFilling,
    PlanningCenterMatch,
};

use super::planning_center_files::{PlanItem, Wanted, attached, bring_in};
use super::planning_center_routes::{Made, match_items, off_thread};
use super::touches::{Item as Used, refusal};
use super::{Shared, object_body, problem};
use crate::planning_center::{CALL_LIMIT, Item, Refusal, Row, label_or, title_key};
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, axum::extract::rejection::JsonRejection>;

/// What fills one placeholder, found but not yet put in.
struct Found {
    by: PlanningCenterFillBy,
    with: Label,
    cue: Option<Cue>,
    /// The plan's song item, for a song made from its lyrics once asked.
    lyrics: Option<Item>,
    /// The file attached to the plan's item, brought in once asked.
    file: Option<Wanted>,
}

pub(super) async fn fill(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let PlanningCenterFill {
        playlist: id,
        apply,
        lyrics,
    } = match object_body(body) {
        Ok(fill) => fill,
        Err(response) => return *response,
    };
    let Some(playlist) = shared.songs.playlist(&id) else {
        return problem(
            ProblemCode::PlaylistNotFound,
            "there's no playlist with that id",
        );
    };
    let deadline = Instant::now() + CALL_LIMIT;
    let (plan, items, mut problem) = plan_items(&shared, &id, deadline).await;
    let items = own_items(&shared, &playlist, &items);
    let mut found: Vec<(usize, Label, Option<Found>)> = playlist
        .items
        .iter()
        .enumerate()
        .filter_map(|(at, cue)| match cue {
            Cue::Placeholder { title } => Some((at, title.clone())),
            _ => None,
        })
        .map(|(at, title)| {
            let found = matched(&shared, &title, items.get(at).and_then(Option::as_ref));
            (at, title, found)
        })
        .collect();
    if let Some(plan) = plan {
        problem = with_files(&shared, &plan, &items, &mut found, deadline).await;
    }
    if !apply {
        return Json(answer(playlist, &found, false, problem)).into_response();
    }
    if let Some(refusal) = refusal(&shared, &caller, [Used::Playlist(id.clone())]).await {
        return refusal;
    }
    if lyrics {
        for (_, _, slot) in &mut found {
            made_from_lyrics(&shared, slot);
        }
    }
    let _turn = super::planning_center_sync::one_at_a_time().await;
    let saved = shared.songs.playlist_change(&id, |playlist| {
        put_in(playlist, &found);
        Ok(())
    });
    match saved {
        Ok(playlist) => {
            for (_, title, slot) in &found {
                if let Some(Found {
                    cue: None,
                    file: Some(file),
                    ..
                }) = slot
                {
                    bring_in(&shared, id.clone(), title.clone(), file.clone());
                }
            }
            let filled = found
                .iter()
                .filter(|(_, _, f)| f.as_ref().is_some_and(|f| f.cue.is_some()))
                .count();
            tracing::info!(by = caller.id, playlist = %id, filled, "filled a playlist's placeholders");
            Json(answer(playlist, &found, true, problem)).into_response()
        }
        Err(error) => super::song_routes::refused(
            &error,
            [
                ProblemCode::PlaylistExists,
                ProblemCode::PlaylistNotFound,
                ProblemCode::PlaylistLibraryFull,
                ProblemCode::PlaylistStoreFailed,
            ],
        ),
    }
}

/// Offers each placeholder nothing in the library fills the file attached to its plan item, and
/// answers which ones Planning Center didn't say that of.
async fn with_files(
    shared: &Shared,
    plan: &(String, String),
    items: &[Option<Item>],
    found: &mut [(usize, Label, Option<Found>)],
    deadline: Instant,
) -> Option<String> {
    let open: Vec<(usize, PlanItem)> = found
        .iter()
        .enumerate()
        .filter(|(_, (_, _, slot))| slot.is_none())
        .filter_map(|(at, (place, _, _))| {
            let Some(Item::Other { id: Some(item), .. }) = items.get(*place)? else {
                return None;
            };
            Some((
                at,
                PlanItem {
                    service_type: plan.0.clone(),
                    plan: plan.1.clone(),
                    item: item.clone(),
                },
            ))
        })
        .collect();
    let (places, asked): (Vec<usize>, Vec<PlanItem>) = open.into_iter().unzip();
    let (mut unsaid, mut why) = (Vec::new(), None);
    for (at, offered) in places
        .into_iter()
        .zip(attached(shared, asked, deadline).await)
    {
        let (wanted, cue) = match offered {
            Ok(Some(offered)) => offered,
            Ok(None) => continue,
            Err(refusal) => {
                unsaid.extend(found.get(at).map(|(_, title, _)| title.as_str().to_owned()));
                why = Some(refusal);
                continue;
            }
        };
        let Ok(with) = Label::try_from(wanted.attachment.name.clone()) else {
            continue;
        };
        if let Some((_, _, slot)) = found.get_mut(at) {
            *slot = Some(Found {
                by: PlanningCenterFillBy::Attachment,
                with,
                cue,
                lyrics: None,
                file: Some(wanted),
            });
        }
    }
    let unsaid = unsaid.join(", ");
    why.map(|why| {
        format!("Planning Center didn't say whether a file is attached to {unsaid}: {why}")
    })
}

/// The plan's items, read again, when the playlist was pulled from one Planning Center can still
/// give, with the plan's service type and id; empty otherwise, so the placeholders match by their
/// titles alone, with why when Planning Center should have given it.
async fn plan_items(
    shared: &Shared,
    id: &PlaylistId,
    deadline: Instant,
) -> (Option<(String, String)>, Vec<(Label, Item)>, Option<String>) {
    let Some(link) = shared
        .planning_center
        .linked()
        .into_iter()
        .find(|kept| kept.link.playlist == *id)
        .map(|kept| kept.link)
    else {
        return (None, Vec::new(), None);
    };
    let plan = (link.service_type.clone(), link.plan.clone());
    let read = off_thread(shared.clone(), move |shared| {
        shared.planning_center.linked_plan(&link, deadline)
    })
    .await;
    match read {
        Ok(read) => (
            Some(plan),
            read.items
                .into_iter()
                .filter_map(|item| {
                    let title = match &item {
                        Item::Song { title, .. } | Item::Other { title, .. } => title.clone(),
                        Item::Header { .. } => return None,
                    };
                    Some((label_or(&title, "Untitled item")?, item))
                })
                .collect(),
            None,
        ),
        Err(refusal) => {
            let problem = (!matches!(refusal, Refusal::Off)).then(|| {
                tracing::info!(playlist = %id, "filled placeholders by title alone: the plan couldn't be read");
                format!("The plan couldn't be read, so each was matched by its title alone: {refusal}")
            });
            (None, Vec::new(), problem)
        }
    }
}

/// The plan's item each of the playlist's placeholders came from, by its id, or by its title when
/// that isn't known.
fn own_items(shared: &Shared, playlist: &Playlist, items: &[(Label, Item)]) -> Vec<Option<Item>> {
    let Some(linked) = shared.planning_center.link_of(&playlist.id) else {
        return Vec::new();
    };
    let own = |row: &Row| {
        let Cue::Placeholder { title } = &row.cue else {
            return None;
        };
        let titled = || items.iter().filter(|(name, _)| name == title);
        let mine = titled().find(|(_, item)| item.seen().id.as_deref() == linked.id_of(row));
        mine.or_else(|| titled().next())
            .map(|(_, item)| item.clone())
    };
    linked.rows_of(&playlist.items).iter().map(own).collect()
}

/// What fills the placeholder titled `title`, which came from the plan's `item`.
fn matched(shared: &Shared, title: &Label, item: Option<&Item>) -> Option<Found> {
    if let Some(item @ Item::Song { lyrics, .. }) = item {
        return song(shared, item).or_else(|| {
            lyrics.as_ref().map(|_| Found {
                by: PlanningCenterFillBy::Lyrics,
                with: title.clone(),
                cue: None,
                lyrics: Some(item.clone()),
                file: None,
            })
        });
    }
    passage(shared, title).or_else(|| named(shared, title))
}

/// The library's song for a plan's song item, by CCLI number, then by title, in the plan's
/// arrangement.
fn song(shared: &Shared, item: &Item) -> Option<Found> {
    let Made { cues, matched, .. } = match_items(shared, vec![item.clone()], None);
    let cue = cues
        .into_iter()
        .next()
        .filter(|cue| matches!(cue, Cue::Song { .. }))?;
    let found = matched.into_iter().next()?;
    let with = shared
        .songs
        .find(&found.song)
        .map_or(found.item, |song| song.title);
    Some(Found {
        by: match found.by {
            PlanningCenterMatch::Ccli => PlanningCenterFillBy::Ccli,
            PlanningCenterMatch::Title => PlanningCenterFillBy::Title,
        },
        with,
        cue: Some(cue),
        lyrics: None,
        file: None,
    })
}

/// The Bible passage a title such as "Scripture: John 3:16-17" names, in the translation Scripture
/// opens in.
fn passage(shared: &Shared, title: &Label) -> Option<Found> {
    let held = shared.bibles.list().bibles;
    let picked = shared.settings.get().bible;
    let bible = held
        .iter()
        .find(|bible| Some(&bible.id) == picked.as_ref())
        .or_else(|| held.iter().find(|bible| bible.id.to_string() == "kjv"))
        .or_else(|| held.first())?
        .id
        .clone();
    let written = title.as_str();
    let tail = written.split_once(':').map(|(_, rest)| rest.trim());
    let verses = std::iter::once(written)
        .chain(tail)
        .filter(|text| text.chars().any(|c| c.is_ascii_digit()))
        .find_map(|text| shared.bibles.lookup(&bible, text).ok())?;
    Some(Found {
        by: PlanningCenterFillBy::Passage,
        with: Label::try_from(format!(
            "{} {}",
            verses.reference,
            bible.to_string().to_uppercase()
        ))
        .ok()?,
        cue: Some(Cue::Scripture {
            r#macro: None,
            bible,
            passage: verses.passage,
            verses_per_slide: None,
            theme: None,
            parallel: None,
            background: None,
            transition: None,
            advance_s: None,
        }),
        lyrics: None,
        file: None,
    })
}

/// The video, picture, sound, presentation or timer whose name is closest to the title, when one
/// alone is closest.
fn named(shared: &Shared, title: &Label) -> Option<Found> {
    let media = shared.media.list().media.into_iter().map(|item| {
        let cue = Cue::Media {
            r#macro: None,
            media: item.id,
            transition: None,
            advance_s: None,
            play: false,
            then_next: false,
        };
        (item.name, cue)
    });
    let timers = shared.timers.all().into_iter().map(|timer| {
        let cue = Cue::Timer {
            r#macro: None,
            timer: timer.id,
            background: None,
            transition: None,
        };
        (timer.name, cue)
    });
    let mut scored: Vec<(u8, Label, Cue)> = media
        .chain(timers)
        .map(|(name, cue)| (closeness(title.as_str(), name.as_str()), name, cue))
        .filter(|(score, _, _)| *score > 0)
        .collect();
    scored.sort_by_key(|a| std::cmp::Reverse(a.0));
    let mut best = scored.into_iter();
    let (score, with, cue) = best.next()?;
    if best.next().is_some_and(|(next, _, _)| next == score) {
        return None;
    }
    Some(Found {
        by: PlanningCenterFillBy::Name,
        with,
        cue: Some(cue),
        lyrics: None,
        file: None,
    })
}

/// How close a library name is to a plan item's title: 3 the same words, 2 one's words within
/// the other's, 1 at least two words and half the title's shared, 0 not close.
fn closeness(title: &str, name: &str) -> u8 {
    let bare = name
        .rsplit_once('.')
        .filter(|(_, ext)| (2..=4).contains(&ext.len()) && ext.chars().all(char::is_alphanumeric))
        .map_or(name, |(stem, _)| stem);
    let (want, have) = (title_key(title), title_key(bare));
    if want.is_empty() || have.is_empty() {
        return 0;
    }
    let within = |a: &str, b: &str| format!(" {a} ").contains(&format!(" {b} "));
    if want == have {
        return 3;
    }
    if within(&want, &have) || within(&have, &want) {
        return 2;
    }
    let words: HashSet<&str> = want.split(' ').collect();
    let shared = have.split(' ').filter(|word| words.contains(word)).count();
    u8::from(shared >= 2 && shared * 2 >= words.len())
}

/// Makes the song the plan's lyrics hold and fills the placeholder with it; a song the lyrics can't
/// make leaves the placeholder for the operator.
fn made_from_lyrics(shared: &Shared, slot: &mut Option<Found>) {
    let Some(Item::Song {
        title,
        ccli,
        lyrics: Some(words),
        ..
    }) = slot.as_ref().and_then(|found| found.lyrics.clone())
    else {
        return;
    };
    let text = format!("{title}\n\n{words}");
    let made = livepresenter_api::songselect::parse(&text, None)
        .or_else(|_| livepresenter_api::songselect::parse(&headed(&title, &words), None));
    let Ok(mut new) = made else {
        tracing::info!(song = %title, "the plan's lyrics made no song");
        *slot = None;
        return;
    };
    new.ccli = new.ccli.or(ccli);
    let item = slot.as_ref().and_then(|found| found.lyrics.clone());
    match shared.songs.add(new) {
        Ok(added) => {
            let cue = item
                .and_then(|item| song(shared, &item))
                .and_then(|f| f.cue);
            *slot = Some(Found {
                by: PlanningCenterFillBy::Lyrics,
                with: added.title,
                cue,
                lyrics: None,
                file: None,
            });
        }
        Err(error) => {
            tracing::info!(song = %title, %error, "couldn't keep a song made from the plan's lyrics");
            *slot = None;
        }
    }
}

/// Lyrics with no section headings, each block made a numbered verse.
fn headed(title: &str, words: &str) -> String {
    let blocks = words
        .replace("\r\n", "\n")
        .split("\n\n")
        .map(str::trim)
        .filter(|block| !block.is_empty())
        .enumerate()
        .map(|(at, block)| format!("Verse {}\n{block}", at + 1))
        .collect::<Vec<_>>();
    format!("{title}\n\n{}", blocks.join("\n\n"))
}

/// Puts each found item where its placeholder still stands.
fn put_in(playlist: &mut Playlist, found: &[(usize, Label, Option<Found>)]) {
    for (at, title, found) in found {
        let Some(cue) = found.as_ref().and_then(|found| found.cue.clone()) else {
            continue;
        };
        if let Some(item) = playlist.items.get_mut(*at)
            && matches!(item, Cue::Placeholder { title: standing } if standing == title)
        {
            *item = cue;
        }
    }
}

fn answer(
    playlist: Playlist,
    found: &[(usize, Label, Option<Found>)],
    applied: bool,
    problem: Option<String>,
) -> PlanningCenterFilled {
    let placeholders = found
        .iter()
        .map(|(at, title, found)| PlanningCenterFilling {
            at: u32::try_from(*at).unwrap_or(u32::MAX),
            title: title.clone(),
            by: found.as_ref().map(|found| found.by),
            with: found.as_ref().map(|found| found.with.clone()),
            filled: applied
                && found.as_ref().is_some_and(|found| found.cue.is_some())
                && playlist
                    .items
                    .get(*at)
                    .is_some_and(|cue| !matches!(cue, Cue::Placeholder { .. })),
        })
        .collect();
    PlanningCenterFilled {
        playlist,
        placeholders,
        problem,
    }
}
