//! A song's backing track: it starts as the song's first slide goes up, and each slide after
//! follows at its time in the track, as a volunteer would press Next along with the recording.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use tokio::sync::mpsc::{UnboundedReceiver, UnboundedSender};

use livepresenter_api::command::{Command, LiveCmd, ShowCue};
use livepresenter_api::library::{BackingTrack, Cue, Label, MediaId, PlaylistPlace, SongId};
use livepresenter_api::{Live, ProblemCode};

use super::{Shared, UserEvent, ask, holding, perform, placed};

/// How often a following song checks where its track is.
const LOOK: Duration = Duration::from_millis(25);

/// Hands songs to follow their tracks, each numbered so one started later stops the last.
#[derive(Debug)]
pub(super) struct Backing {
    generation: AtomicU64,
    follows: UnboundedSender<Follow>,
}

/// A song to follow its track.
#[derive(Debug)]
pub(super) struct Follow {
    generation: u64,
    cue: Cue,
    track: Box<BackingTrack>,
    from: Option<PlaylistPlace>,
}

impl Backing {
    pub(super) fn new() -> (Self, UnboundedReceiver<Follow>) {
        let (follows, receiver) = tokio::sync::mpsc::unbounded_channel();
        let backing = Self {
            generation: AtomicU64::default(),
            follows,
        };
        (backing, receiver)
    }
}

/// Follows each song handed over in turn. Putting slides up runs the live path, which starts
/// songs, so it runs here rather than in a task the live path spawns.
pub(super) async fn run(shared: Shared, mut follows: UnboundedReceiver<Follow>) {
    while let Some(next) = follows.recv().await {
        follow(&shared, next).await;
    }
}

/// Why a song's track can't lead its slides, if it can't.
pub(super) fn fault(
    shared: &Shared,
    track: &BackingTrack,
    song: &SongId,
    arrangement: Option<&Label>,
) -> Option<(ProblemCode, String)> {
    let slides = shared.songs.slide_count(song, arrangement);
    unplayable(shared, &track.media)
        .or_else(|| misfit(track, slides).map(|detail| (ProblemCode::InvalidRequest, detail)))
}

fn unplayable(shared: &Shared, media: &MediaId) -> Option<(ProblemCode, String)> {
    match shared.media.slides(media) {
        None => Some((
            ProblemCode::MediaNotFound,
            format!("nothing in the media library is called {media}; see livepresenter media list"),
        )),
        Some(pictures) if !pictures.is_empty() => Some((
            ProblemCode::InvalidRequest,
            format!("{media} has pictures; a backing track is a sound item"),
        )),
        Some(_) => None,
    }
}

/// Why the track's times don't fit a song of `slides` slides, as after a verse is taken out.
fn misfit(track: &BackingTrack, slides: usize) -> Option<String> {
    if track.slides_ms.len() >= slides {
        return Some(format!(
            "the song has {slides} slides, so at most {} times for the slides after the first",
            slides.saturating_sub(1)
        ));
    }
    if track
        .slides_ms
        .iter()
        .zip(track.slides_ms.iter().skip(1))
        .any(|(was, next)| next <= was)
    {
        return Some("each slide's time comes after the one before's".to_owned());
    }
    None
}

/// The song and its playlist place when it has a track and its first slide is going up from
/// another item or none; Back to its first slide leaves the track playing on.
pub(super) async fn wanted(shared: &Shared, live: &Live) -> Option<(Cue, Option<PlaylistPlace>)> {
    let Live::Cue {
        cue: cue @ Cue::Song { track: Some(_), .. },
        index: 0,
        from,
        ..
    } = live
    else {
        return None;
    };
    let was = ask(&shared.proxy, None, UserEvent::State).await.ok()?.live;
    if matches!(&was, Live::Cue { cue: was, .. } if was.same_item(cue)) {
        return None;
    }
    Some((cue.clone(), from.as_deref().cloned()))
}

/// Starts the song's track and has its slides follow it. A track that is gone, or whose times no
/// longer fit the song, leaves the slides to Next.
pub(super) async fn start(shared: &Shared, cue: Cue, from: Option<PlaylistPlace>) {
    let Cue::Song {
        song,
        arrangement,
        track: Some(track),
        ..
    } = &cue
    else {
        return;
    };
    if let Some((_, detail)) = unplayable(shared, &track.media) {
        tracing::warn!(%detail, %song, "the song went up without its backing track; its slides wait for Next");
        return;
    }
    let misfit = misfit(track, shared.songs.slide_count(song, arrangement.as_ref()));
    let generation = shared.backing.generation.fetch_add(1, Ordering::AcqRel) + 1;
    if let Err(response) =
        super::audio_routes::start(shared, vec![track.media.clone()], Duration::ZERO, false).await
    {
        tracing::warn!(status = %response.status(), media = %track.media, "the song's backing track didn't start; its slides wait for Next");
        return;
    }
    if let Some(detail) = misfit {
        tracing::warn!(%detail, %song, "the backing track's times don't fit the song; its slides wait for Next");
        return;
    }
    let track = track.clone();
    let _ = shared.backing.follows.send(Follow {
        generation,
        cue,
        track,
        from,
    });
}

/// Puts each slide up at its time in the track while the track plays, no other song's track has
/// started and the song is still live.
async fn follow(shared: &Shared, follow: Follow) {
    let Follow {
        generation,
        cue,
        track,
        from,
    } = follow;
    let mut times = track.slides_ms.iter().copied().zip(1u32..).peekable();
    loop {
        tokio::time::sleep(LOOK).await;
        let Some(playing) = shared.audio.status().playing.filter(|playing| {
            playing.media == track.media
                && shared.backing.generation.load(Ordering::Acquire) == generation
        }) else {
            break;
        };
        let due = times
            .peek()
            .filter(|(at, _)| playing.position_ms >= u64::from(*at))
            .map(|(_, slide)| *slide);
        let due = match due {
            Some(slide) => Some((
                slide,
                holding(std::sync::Arc::clone(&shared.live).lock_owned().await),
            )),
            None => None,
        };
        let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
            break;
        };
        let Live::Cue {
            cue: live, index, ..
        } = state.live
        else {
            break;
        };
        if !live.same_item(&cue) {
            break;
        }
        let Some((slide, turn)) = due else {
            continue;
        };
        times.next();
        if index >= slide {
            continue;
        }
        let show = Command::Live(LiveCmd::ShowCue(ShowCue {
            cue: live,
            slide,
            from: from.clone().and_then(|place| placed(shared, place, &cue)),
        }));
        let response = perform(shared, show, turn).await;
        if !response.status().is_success() {
            tracing::warn!(status = %response.status(), slide, "a slide didn't follow the backing track");
            break;
        }
    }
}
