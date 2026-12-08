//! Switching the live playlist item, or jumping to another group of the live song, from the words
//! the lead vocal sings. Conservative: only when Switch is on, the live cue came from a playlist,
//! the model is sure enough, and another song or group clearly matches the heard words better than
//! what is up now. Advances within a group are left to Follow.

use std::time::{Duration, Instant};

use livepresenter_api::Live;
use livepresenter_api::command::{Command, LiveCmd, ShowCue};
use livepresenter_api::library::{Cue, PlaylistPlace};
use livepresenter_api::songs::SectionId;

use super::{Shared, UserEvent, ask, holding, perform};
use crate::words::Wanted;

/// How often Switch looks at what was heard.
const LOOK: Duration = Duration::from_millis(500);
/// How sure the speech model must be before a switch is considered.
const SURE_MIN: u8 = 60;
/// How many content words must match a target before it can win.
const MATCH_MIN: usize = 2;
/// How much better another song or group must score than what is live now.
const MARGIN: usize = 2;
/// How long after a switch before another is considered, so one verse doesn't flip-flop.
const COOLDOWN: Duration = Duration::from_secs(8);

/// Small words that appear in too many songs to tell them apart.
const SKIP: &[&str] = &[
    "a", "an", "the", "and", "or", "but", "of", "to", "in", "on", "at", "for", "is", "am", "are",
    "was", "were", "be", "been", "being", "i", "you", "he", "she", "we", "they", "it", "my",
    "your", "our", "me", "him", "her", "us", "them", "this", "that", "with", "from", "as", "by",
    "not", "so", "if", "oh", "o", "do", "does", "did", "have", "has", "had", "will", "would",
    "can", "could", "shall", "should", "may", "might", "all", "no", "yes", "how", "like", "when",
    "then", "than", "there", "here", "what", "which", "who", "whom", "whose", "these", "those",
    "into", "over", "upon", "unto", "very", "just", "only", "also", "even", "much", "such", "each",
    "more", "most", "some", "any", "own", "same", "other", "too", "out", "off", "down", "about",
    "after", "before", "through", "between", "under", "again", "once", "lord", "god", "jesus",
    "christ",
];

/// Looks at heard words while Switch is on and puts up a clearer match when one is found.
pub(super) async fn run(shared: Shared) {
    let mut last = Instant::now()
        .checked_sub(COOLDOWN)
        .unwrap_or_else(Instant::now);
    let mut last_words = String::new();
    loop {
        tokio::time::sleep(LOOK).await;
        if !shared.singer.get().switch {
            continue;
        }
        if last.elapsed() < COOLDOWN {
            continue;
        }
        let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
            continue;
        };
        let Some(show) = decide(&shared, state, &last_words) else {
            continue;
        };
        let turn = std::sync::Arc::clone(&shared.live).lock_owned().await;
        let response = perform(
            &shared,
            Command::Live(LiveCmd::ShowCue(show)),
            holding(turn),
        )
        .await;
        if response.status().is_success() {
            tracing::info!("switched from the singer's words");
            last = Instant::now();
            if let Some(words) = shared.ear.speech.heard().1 {
                last_words = words.text;
            }
        } else {
            tracing::warn!(
                status = %response.status(),
                "a singer switch didn't put the match up"
            );
        }
    }
}

/// The `ShowCue` Switch would send now, if any.
fn decide(shared: &Shared, state: livepresenter_api::State, last_words: &str) -> Option<ShowCue> {
    let (_, words) = shared.ear.speech.heard();
    let words = words?;
    if words.sure < SURE_MIN || words.text == last_words {
        return None;
    }
    let heard = content_words(&words.text);
    if heard.len() < MATCH_MIN {
        return None;
    }
    let Live::Cue {
        cue,
        index,
        from: Some(from),
        ..
    } = state.live
    else {
        return None;
    };
    let from = *from;
    let playlist = shared.songs.playlist(&from.playlist)?;
    let current = match &cue {
        Cue::Song {
            song, arrangement, ..
        } => Some((song.clone(), arrangement.clone())),
        _ => None,
    };
    let current_score = current
        .as_ref()
        .map_or(Score::default(), |(song, arrangement)| {
            best_score(
                &heard,
                &shared.songs.slide_words(song, arrangement.as_ref()),
            )
        });

    let mut best_item: Option<(usize, ShowCue)> = None;
    for (at, item) in playlist.items.iter().enumerate() {
        let Cue::Song {
            song, arrangement, ..
        } = item
        else {
            continue;
        };
        let slides = shared.songs.slide_words(song, arrangement.as_ref());
        let score = best_score(&heard, &slides);
        if score.hits < MATCH_MIN {
            continue;
        }
        let same = current.as_ref().is_some_and(|(id, _)| id == song)
            && u32::try_from(at).ok() == Some(from.at);
        if same || score.hits < current_score.hits.saturating_add(MARGIN) {
            continue;
        }
        let place = PlaylistPlace {
            playlist: from.playlist.clone(),
            at: u32::try_from(at).ok()?,
        };
        let show = ShowCue {
            cue: item.clone(),
            slide: score.slide,
            from: Some(place),
        };
        if best_item
            .as_ref()
            .is_none_or(|(hits, _)| score.hits > *hits)
        {
            best_item = Some((score.hits, show));
        }
    }
    if let Some((_, show)) = best_item {
        return Some(show);
    }

    let (song, arrangement) = current?;
    let slides = shared.songs.slide_words(&song, arrangement.as_ref());
    other_group(&heard, &slides, index).map(|slide| ShowCue {
        cue,
        slide,
        from: Some(from),
    })
}

/// The first slide of the section the heard words fit clearly better than the one on screen.
fn other_group(heard: &[String], slides: &[(u32, SectionId, String)], index: u32) -> Option<u32> {
    let here_section = slides
        .iter()
        .find(|(at, ..)| *at == index)
        .map(|(_, section, _)| section.clone())?;
    let here_score = best_in_section(heard, slides, &here_section);
    let mut best_group: Option<(usize, u32)> = None;
    let mut seen = Vec::<SectionId>::new();
    for (_, section, _) in slides {
        if section == &here_section || seen.iter().any(|id| id == section) {
            continue;
        }
        seen.push(section.clone());
        let score = best_in_section(heard, slides, section);
        if score.hits < MATCH_MIN || score.hits < here_score.hits.saturating_add(MARGIN) {
            continue;
        }
        if best_group
            .as_ref()
            .is_none_or(|(hits, _)| score.hits > *hits)
        {
            best_group = Some((score.hits, score.slide));
        }
    }
    best_group.map(|(_, slide)| slide)
}

#[derive(Debug, Clone, Copy, Default)]
struct Score {
    hits: usize,
    slide: u32,
}

fn best_score(heard: &[String], slides: &[(u32, SectionId, String)]) -> Score {
    let mut best = Score::default();
    for (at, _, text) in slides {
        let hits = count_hits(heard, text);
        if hits > best.hits {
            best = Score { hits, slide: *at };
        }
    }
    best
}

fn best_in_section(
    heard: &[String],
    slides: &[(u32, SectionId, String)],
    section: &SectionId,
) -> Score {
    let mut best = Score::default();
    for (at, id, text) in slides {
        if id != section {
            continue;
        }
        let hits = count_hits(heard, text);
        if hits > best.hits {
            best = Score { hits, slide: *at };
        }
    }
    best
}

fn count_hits(heard: &[String], text: &str) -> usize {
    heard
        .iter()
        .filter(|word| Wanted::parse(word).is_ok_and(|one| one.in_text(text)))
        .count()
}

fn content_words(text: &str) -> Vec<String> {
    text.split(|c: char| !c.is_alphanumeric() && c != '\'' && c != '\u{2019}')
        .filter(|word| word.chars().any(char::is_alphanumeric))
        .filter_map(|word| {
            let folded: String = word
                .chars()
                .filter(|&c| c != '\'' && c != '\u{2019}')
                .flat_map(char::to_lowercase)
                .collect();
            if folded.len() < 3 || SKIP.contains(&folded.as_str()) {
                return None;
            }
            Some(folded)
        })
        .fold(Vec::new(), |mut words, word| {
            if !words.iter().any(|have| have == &word)
                && words.len() < livepresenter_api::bible::SEARCH_WORDS_MAX
            {
                words.push(word);
            }
            words
        })
}
