//! When Follow is on, match the lead vocal's heard words to the live song's upcoming slides and
//! put the best match live, as Next would. Matching reads slide text already in memory; it never
//! rebuilds the library.

use std::time::{Duration, Instant};

use livepresenter_api::Live;
use livepresenter_api::command::{Command, LiveCmd, ShowCue};
use livepresenter_api::library::{Cue, SongId};
use livepresenter_api::songs::SectionId;

use super::{Shared, UserEvent, ask, perform};
use crate::words::{covered, folded};

/// How often Follow looks at what was heard when it is on.
const LOOK: Duration = Duration::from_millis(250);
/// Ignore a window the model is less sure of than this.
const MIN_SURE: u8 = 45;
/// A slide needs at least this many of its words covered, and this share of them.
const MIN_WORDS: usize = 2;
const MIN_SHARE: f32 = 0.55;
/// The match ahead must beat the live slide by this many covered words, so a window that still
/// holds the live line doesn't thrash forward.
const AHEAD_MARGIN: usize = 1;
/// Jumping backwards needs this many more covered words than staying or going ahead.
const BACK_MARGIN: usize = 3;
/// After putting a slide up, wait before following again, so one sung line doesn't fire twice.
const COOLDOWN: Duration = Duration::from_millis(1200);

#[derive(Debug, Default)]
struct Last {
    song: Option<SongId>,
    slide: u32,
    heard: String,
    at: Option<Instant>,
}

/// Watches heard words while Follow is on and advances the live song when the singer moves on.
pub(super) async fn run(shared: Shared) {
    let mut last = Last::default();
    loop {
        tokio::time::sleep(LOOK).await;
        if !shared.singer.get().follow {
            last = Last::default();
            continue;
        }
        if let Some(at) = last.at
            && at.elapsed() < COOLDOWN
        {
            continue;
        }
        follow_once(&shared, &mut last).await;
    }
}

async fn follow_once(shared: &Shared, last: &mut Last) {
    let kept = shared.singer.get();
    if !kept.follow || kept.chosen.is_none() {
        return;
    }
    let (_, words) = shared.ear.speech.heard();
    let Some(words) = words.filter(|words| words.sure >= MIN_SURE && !words.text.is_empty()) else {
        return;
    };
    if last.heard == words.text {
        return;
    }
    let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
        return;
    };
    let Live::Cue {
        cue: cue @ Cue::Song {
            song, arrangement, ..
        },
        index,
        from,
        ..
    } = state.live
    else {
        return;
    };
    let Some(slides) = shared.songs.sung_words(song, arrangement.as_ref()) else {
        return;
    };
    let heard = folded(&words.text);
    if heard.len() < MIN_WORDS {
        return;
    }
    let scored: Vec<Scored> = slides
        .into_iter()
        .filter(|(_, _, _, off)| !*off)
        .map(|(at, text, section, _)| {
            let slide_words = folded(&text);
            let hit = covered(&heard, &slide_words);
            let share = if slide_words.is_empty() {
                0.0
            } else {
                hit as f32 / slide_words.len() as f32
            };
            Scored {
                at,
                section,
                hit,
                share,
                words: slide_words.len(),
            }
        })
        .filter(|s| s.hit >= MIN_WORDS && s.share >= MIN_SHARE && s.words >= MIN_WORDS)
        .collect();
    let live_hit = scored.iter().find(|s| s.at == index).map_or(0, |s| s.hit);
    let ahead = scored
        .iter()
        .filter(|s| s.at > index)
        .max_by_key(|s| (s.hit, ordered_share(s.share), u32::MAX - s.at));
    let behind = scored
        .iter()
        .filter(|s| s.at < index)
        .max_by_key(|s| (s.hit, ordered_share(s.share), s.at));
    let target = match (ahead, behind) {
        (Some(a), Some(b))
            if b.hit >= a.hit.saturating_add(BACK_MARGIN)
                && b.hit >= live_hit.saturating_add(BACK_MARGIN) =>
        {
            Some(b)
        }
        (Some(a), _) if a.hit >= live_hit.saturating_add(AHEAD_MARGIN) => Some(a),
        (None, Some(b)) if b.hit >= live_hit.saturating_add(BACK_MARGIN) => Some(b),
        _ => None,
    };
    let Some(pick) = target.map(|pick| prefer_group_start(&scored, pick, index)) else {
        return;
    };
    if pick.at == index {
        return;
    }
    if last.song.as_ref() == Some(song) && last.slide == pick.at {
        return;
    }
    let from = from.map(|place| *place);
    let show = Command::Live(LiveCmd::ShowCue(ShowCue {
        cue: cue.clone(),
        slide: pick.at,
        from,
    }));
    let turn = Some(std::sync::Arc::clone(&shared.live).lock_owned().await);
    let response = perform(shared, show, turn).await;
    if response.status().is_success() {
        tracing::info!(
            song = %song,
            from = index,
            to = pick.at,
            hit = pick.hit,
            "followed the singer to a slide"
        );
        last.song = Some(song.clone());
        last.slide = pick.at;
        last.heard = words.text;
        last.at = Some(Instant::now());
    } else {
        tracing::warn!(
            status = %response.status(),
            song = %song,
            slide = pick.at,
            "following the singer didn't put the slide up"
        );
    }
}

#[derive(Debug, Clone)]
struct Scored {
    at: u32,
    section: SectionId,
    hit: usize,
    share: f32,
    words: usize,
}

fn ordered_share(share: f32) -> u32 {
    (share * 1000.0).round().clamp(0.0, 1000.0) as u32
}

/// When the pick is mid-group and its section's first on-slide ahead of the live mark scores nearly
/// as well, land on that first slide so Follow jumps by group the way an operator would.
fn prefer_group_start<'a>(scored: &'a [Scored], pick: &'a Scored, live: u32) -> &'a Scored {
    let Some(first) = scored
        .iter()
        .filter(|s| s.section == pick.section && s.at > live)
        .min_by_key(|s| s.at)
    else {
        return pick;
    };
    if first.at == pick.at {
        return pick;
    }
    if first.hit + 1 >= pick.hit && first.share + 0.15 >= pick.share {
        first
    } else {
        pick
    }
}
