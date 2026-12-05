//! Filling a pulled playlist's placeholders from the library in one step. Each placeholder is
//! matched as the plan it was pulled from has it: a song by CCLI number, then by title, or made
//! from the plan's lyrics when asked; a Bible reading by the passage its title names; anything else
//! by the name of a video, picture, sound, presentation or timer, taken only when one name is
//! plainly closest. Only placeholders change, and a placeholder is never live.

use std::collections::HashSet;

use axum::Json;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use livepresenter_api::ProblemCode;
use livepresenter_api::library::{Cue, Label, Playlist, PlaylistId};
use livepresenter_api::planning_center::{
    PlanningCenterFill, PlanningCenterFillBy, PlanningCenterFilled, PlanningCenterFilling,
    PlanningCenterMatch,
};

use super::planning_center_routes::{match_items, off_thread};
use super::{Shared, object_body, problem};
use crate::planning_center::{Item, Refusal, label_or, title_key};
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, axum::extract::rejection::JsonRejection>;

/// What fills one placeholder, found but not yet put in.
struct Found {
    by: PlanningCenterFillBy,
    with: Label,
    cue: Option<Cue>,
    /// The plan's song item, for a song made from its lyrics once asked.
    lyrics: Option<Item>,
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
    let items = plan_items(&shared, &id).await;
    let mut found: Vec<(usize, Label, Option<Found>)> = playlist
        .items
        .iter()
        .enumerate()
        .filter_map(|(at, cue)| match cue {
            Cue::Placeholder { title } => Some((at, title.clone())),
            _ => None,
        })
        .map(|(at, title)| {
            let found = matched(&shared, &title, &items);
            (at, title, found)
        })
        .collect();
    if !apply {
        return Json(answer(playlist, &found, false)).into_response();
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
            let filled = found
                .iter()
                .filter(|(_, _, f)| f.as_ref().is_some_and(|f| f.cue.is_some()))
                .count();
            tracing::info!(by = caller.id, playlist = %id, filled, "filled a playlist's placeholders");
            Json(answer(playlist, &found, true)).into_response()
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

/// The plan's items, read again, when the playlist was pulled from one Planning Center can still
/// give; empty otherwise, so the placeholders match by their titles alone.
async fn plan_items(shared: &Shared, id: &PlaylistId) -> Vec<(Label, Item)> {
    let Some(link) = shared
        .planning_center
        .linked()
        .into_iter()
        .find(|kept| kept.link.playlist == *id)
        .map(|kept| kept.link)
    else {
        return Vec::new();
    };
    let read = off_thread(shared.clone(), move |shared| {
        shared.planning_center.plan(&link.service_type, &link.plan)
    })
    .await;
    match read {
        Ok((_, items)) => items
            .into_iter()
            .filter_map(|item| {
                let title = match &item {
                    Item::Song { title, .. } | Item::Other { title } => title.clone(),
                    Item::Header { .. } => return None,
                };
                Some((label_or(&title, "Untitled item")?, item))
            })
            .collect(),
        Err(refusal) => {
            if !matches!(refusal, Refusal::Off) {
                tracing::info!(playlist = %id, "filled placeholders by title alone: the plan couldn't be read");
            }
            Vec::new()
        }
    }
}

/// What fills the placeholder titled `title`.
fn matched(shared: &Shared, title: &Label, items: &[(Label, Item)]) -> Option<Found> {
    let item = items.iter().find(|(name, _)| name == title).map_or_else(
        || Item::Other {
            title: title.as_str().to_owned(),
        },
        |(_, item)| item.clone(),
    );
    if let Item::Song { lyrics, .. } = &item {
        return song(shared, &item).or_else(|| {
            lyrics.as_ref().map(|_| Found {
                by: PlanningCenterFillBy::Lyrics,
                with: title.clone(),
                cue: None,
                lyrics: Some(item.clone()),
            })
        });
    }
    passage(shared, title).or_else(|| named(shared, title))
}

/// The library's song for a plan's song item, by CCLI number, then by title, in the plan's
/// arrangement.
fn song(shared: &Shared, item: &Item) -> Option<Found> {
    let (cues, matched, _) = match_items(shared, vec![item.clone()]);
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
    })
}

/// The Bible passage a title such as "Scripture: John 3:16-17" names, in the first translation.
fn passage(shared: &Shared, title: &Label) -> Option<Found> {
    let bible = shared.bibles.list().bibles.into_iter().next()?.id;
    let written = title.as_str();
    let tail = written.split_once(':').map(|(_, rest)| rest.trim());
    let verses = std::iter::once(written)
        .chain(tail)
        .filter(|text| text.chars().any(|c| c.is_ascii_digit()))
        .find_map(|text| shared.bibles.lookup(&bible, text).ok())?;
    Some(Found {
        by: PlanningCenterFillBy::Passage,
        with: Label::try_from(verses.reference).ok()?,
        cue: Some(Cue::Scripture {
            r#macro: None,
            bible,
            passage: verses.passage,
            verses_per_slide: None,
            theme: None,
            parallel: None,
            transition: None,
            advance_s: None,
        }),
        lyrics: None,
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
    }
}
