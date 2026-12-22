//! ProPresenter's MIDI Map, for a note no MIDI trigger takes: a band's Playback, Prime or Ableton
//! Live set made to run ProPresenter's slides sends a note per action and the velocity as the
//! number to pick, and runs these slides unchanged. Select Playlist and Select Item only pick, as
//! ProPresenter's do; Trigger Slide then puts up that item's slide.

use axum::extract::{Extension, State};
use livepresenter_api::library::{Cue, PlaylistId, PlaylistPlace};
use livepresenter_api::midi::{ProAction, ProHeard};
use livepresenter_api::songs::SectionId;
use livepresenter_api::{Command, Live, State as Screens};
use serde_json::{Value, json};

use super::{Shared, UserEvent, ask};
use crate::tokens::Caller;

/// Runs `action` with the note's velocity, as `caller`, and says what it did.
pub(super) async fn run(
    shared: &Shared,
    caller: &Caller,
    action: ProAction,
    velocity: u8,
) -> ProHeard {
    let picks = matches!(
        action,
        ProAction::SelectPlaylist
            | ProAction::SelectItem
            | ProAction::TriggerSlide
            | ProAction::StartClock
            | ProAction::StopClock
            | ProAction::ResetClock
    );
    let mut heard = ProHeard {
        action,
        number: picks.then_some(velocity),
        section: None,
        problem: None,
    };
    let number = usize::from(velocity);
    let ran = match action {
        ProAction::SelectPlaylist => select_playlist(shared, number),
        ProAction::SelectItem => select_item(shared, number).await,
        ProAction::TriggerSlide => trigger_slide(shared, caller, number).await,
        ProAction::NextItem | ProAction::PreviousItem => {
            step_item(shared, caller, action == ProAction::NextItem).await
        }
        _ => match body(shared, action, number).await {
            Ok(body) => send(shared, caller, body).await.map(|()| None),
            Err(problem) => Err(problem),
        },
    };
    match ran {
        Ok(section) => heard.section = section,
        Err(problem) => {
            tracing::warn!(
                ?action,
                velocity,
                problem,
                "a ProPresenter MIDI note did nothing"
            );
            heard.problem = Some(problem);
        }
    }
    heard
}

/// The command an action that only acts on the screens sends.
async fn body(shared: &Shared, action: ProAction, number: usize) -> Result<Value, String> {
    let clear = |layers: Value| json!({ "type": "clear", "layers": layers });
    Ok(match action {
        ProAction::ClearAll => clear(json!("all")),
        ProAction::ClearSlide => clear(json!(["slide"])),
        ProAction::ClearBackground => clear(json!(["media"])),
        ProAction::ClearProps => clear(json!(["props"])),
        ProAction::ClearMessages => clear(json!(["message"])),
        ProAction::VideoToStart => json!({ "type": "seek", "position_ms": 0 }),
        ProAction::VideoPlay => json!({ "type": "play" }),
        ProAction::VideoPause => json!({ "type": "pause" }),
        ProAction::VideoPlayPause => {
            let playing = screens(shared)
                .await?
                .video
                .is_some_and(|video| video.playing);
            json!({ "type": if playing { "pause" } else { "play" } })
        }
        ProAction::NextSlide => json!({ "type": "next" }),
        ProAction::PreviousSlide => json!({ "type": "back" }),
        ProAction::StartClock | ProAction::StopClock | ProAction::ResetClock => {
            let timers = shared.timers.all();
            let timer = nth(&timers, number, "clock")?;
            let kind = match action {
                ProAction::StartClock => "start_timer",
                ProAction::StopClock => "stop_timer",
                _ => "reset_timer",
            };
            json!({ "type": kind, "timer": timer.id })
        }
        _ => return Err("LivePresenter doesn't run this ProPresenter MIDI action".to_owned()),
    })
}

/// What the screens show now.
async fn screens(shared: &Shared) -> Result<Screens, String> {
    ask(&shared.proxy, None, UserEvent::State)
        .await
        .map_err(|_| "the screens didn't say what they show".to_owned())
}

/// The live item and the playlist place it went up from, if any.
async fn live_item(shared: &Shared) -> Result<(Cue, Option<PlaylistPlace>), String> {
    match screens(shared).await?.live {
        Live::Cue { cue, from, .. } => Ok((cue, from.map(|from| *from))),
        _ => Err("nothing is picked and no item is live".to_owned()),
    }
}

/// The `number`th of `all`, counting from 1.
fn nth<'a, T>(all: &'a [T], number: usize, what: &str) -> Result<&'a T, String> {
    number
        .checked_sub(1)
        .and_then(|at| all.get(at))
        .ok_or_else(|| format!("there's no {what} {number}; there are {}", all.len()))
}

fn items(shared: &Shared, playlist: &PlaylistId) -> Result<Vec<Cue>, String> {
    Ok(shared
        .songs
        .playlist(playlist)
        .ok_or("the playlist is gone")?
        .items)
}

fn at(index: usize) -> u32 {
    u32::try_from(index).unwrap_or(u32::MAX)
}

fn select_playlist(shared: &Shared, number: usize) -> Result<Option<SectionId>, String> {
    let playlists = shared.songs.playlists().playlists;
    let playlist = nth(&playlists, number, "playlist")?;
    shared.midi_seen.pick(Some(playlist.id.clone()), None);
    Ok(None)
}

async fn select_item(shared: &Shared, number: usize) -> Result<Option<SectionId>, String> {
    let playlist = match shared.midi_seen.picked().0 {
        Some(playlist) => playlist,
        None => {
            live_item(shared)
                .await?
                .1
                .ok_or("no playlist is picked and the live item isn't from one")?
                .playlist
        }
    };
    nth(&items(shared, &playlist)?, number, "item")?;
    shared
        .midi_seen
        .pick(Some(playlist), Some(at(number.saturating_sub(1))));
    Ok(None)
}

async fn trigger_slide(
    shared: &Shared,
    caller: &Caller,
    number: usize,
) -> Result<Option<SectionId>, String> {
    let (cue, from) = match shared.midi_seen.picked() {
        (Some(playlist), Some(item)) => {
            let cue = items(shared, &playlist)?
                .get(item as usize)
                .cloned()
                .ok_or("the picked item is gone")?;
            (cue, Some(PlaylistPlace { playlist, at: item }))
        }
        _ => live_item(shared).await?,
    };
    let slide = number.checked_sub(1).ok_or("there's no slide 0")?;
    show(shared, caller, cue, at(slide), from).await
}

/// The item after or before the live one in its playlist, stepping over headers, at its start.
async fn step_item(
    shared: &Shared,
    caller: &Caller,
    forward: bool,
) -> Result<Option<SectionId>, String> {
    let from = live_item(shared)
        .await?
        .1
        .ok_or("the live item isn't from a playlist")?;
    let items = items(shared, &from.playlist)?;
    let mut index = from.at as usize;
    let cue = loop {
        index = if forward {
            index.checked_add(1)
        } else {
            index.checked_sub(1)
        }
        .ok_or("there's no item that way in the playlist")?;
        let cue = items
            .get(index)
            .ok_or("there's no item that way in the playlist")?;
        if !cue.is_header() {
            break cue.clone();
        }
    };
    shared.midi_seen.pick(None, None);
    let place = PlaylistPlace {
        playlist: from.playlist,
        at: at(index),
    };
    show(shared, caller, cue, 0, Some(place)).await
}

/// Puts up `cue` at `slide`, and says which song section that slide is in.
async fn show(
    shared: &Shared,
    caller: &Caller,
    cue: Cue,
    slide: u32,
    from: Option<PlaylistPlace>,
) -> Result<Option<SectionId>, String> {
    let section = match &cue {
        Cue::Song {
            song, arrangement, ..
        } => Some(
            shared
                .songs
                .section_at(song, arrangement.as_ref(), slide)
                .ok_or_else(|| {
                    let count = shared.songs.slide_count(song, arrangement.as_ref());
                    format!(
                        "the song has no slide {}; it has {count}",
                        u64::from(slide) + 1
                    )
                })?,
        ),
        _ => None,
    };
    let body = json!({ "type": "show_cue", "cue": cue, "slide": slide, "from": from });
    send(shared, caller, body).await?;
    Ok(section)
}

async fn send(shared: &Shared, caller: &Caller, mut body: Value) -> Result<(), String> {
    if let Some(body) = body.as_object_mut() {
        body.insert("area".into(), json!("live"));
    }
    let command = serde_json::from_value::<Command>(body).map_err(|error| error.to_string())?;
    let id = command.kind().operation().id;
    let response = super::run_on(State(shared.clone()), Extension(caller.clone()), command).await;
    if response.status().is_success() {
        Ok(())
    } else {
        Err(format!("{id} was refused with {}", response.status()))
    }
}
