//! The macros a playlist item or a song slide runs as it goes live: an item's as it goes up from
//! another item, and a slide's as it goes up from another slide. A macro's own steps set off
//! neither, so a macro that moves the slides can't run another, or itself, in a loop.

use std::sync::Arc;

use livepresenter_api::library::{Cue, MacroId};
use livepresenter_api::{Live, State};

use super::{Shared, Turn, UserEvent, ask, macro_routes};

tokio::task_local! {
    /// Set on the task while a macro's steps run.
    static STEPPING: ();
}

/// Runs `steps` as a macro's steps, so the slides they put up run no macros of their own.
pub(super) async fn stepping<F: Future>(steps: F) -> F::Output {
    STEPPING.scope((), steps).await
}

/// The macros `live` runs as it replaces what is up now, the item's before the slide's; none
/// while a macro's steps put it up or while this Mac follows its main, which runs its own.
pub(super) async fn due(shared: &Shared, live: &Live) -> Vec<MacroId> {
    let Live::Cue { cue, index, .. } = live else {
        return Vec::new();
    };
    if STEPPING.try_with(|()| ()).is_ok() || shared.follow.mode() == crate::follow::Mode::Following
    {
        return Vec::new();
    }
    let item = cue.cue_macro().cloned();
    let slide = match cue {
        Cue::Song {
            song, arrangement, ..
        } => shared.songs.macro_at(song, arrangement.as_ref(), *index),
        _ => None,
    };
    if item.is_none() && slide.is_none() {
        return Vec::new();
    }
    let Ok(was) = ask(&shared.proxy, None, UserEvent::State).await else {
        return Vec::new();
    };
    let (same_item, same_slide) = match &was.live {
        Live::Cue {
            cue: was,
            index: at,
            ..
        } if was.same_item(cue) => (true, at == index),
        _ => (false, false),
    };
    item.filter(|_| !same_item)
        .into_iter()
        .chain(slide.filter(|_| !same_slide))
        .collect()
}

/// Runs each macro in turn, as a stored macro runs, telling the screens' state of one that is gone
/// or stops at a step so the operator hears of it, and answers with what is live after them; nothing when there were none. `turn` is shared so a
/// camera a macro shows can let the show go while it starts.
pub(super) async fn fire(shared: &Shared, due: Vec<MacroId>, turn: Turn) -> Option<State> {
    if due.is_empty() {
        return None;
    }
    for id in due {
        let Some(stored) = shared.macros.find(&id) else {
            tracing::warn!(r#macro = %id, "a slide's macro is gone from the library");
            let gone = UserEvent::MacroStopped(id, "it was deleted".to_owned());
            let _ = shared.proxy.send_event(gone);
            continue;
        };
        tracing::info!(r#macro = %id, "a slide went live and runs its macro");
        let response = Box::pin(macro_routes::steps(
            shared,
            &stored,
            "cue",
            Arc::clone(&turn),
        ))
        .await;
        if !response.status().is_success() {
            tracing::warn!(r#macro = %id, status = %response.status(), "a slide's macro stopped at a step");
            let detail = macro_routes::refusal(response).await;
            let _ = shared.proxy.send_event(UserEvent::MacroStopped(id, detail));
        }
    }
    ask(&shared.proxy, None, UserEvent::State).await.ok()
}

pub(super) async fn midi_due(
    shared: &Shared,
    live: &Live,
) -> Vec<livepresenter_api::midi_send::SendMidi> {
    let Live::Cue {
        cue: Cue::Song {
            song, arrangement, ..
        },
        index,
        ..
    } = live
    else {
        return Vec::new();
    };
    if STEPPING.try_with(|()| ()).is_ok() || shared.follow.mode() == crate::follow::Mode::Following
    {
        return Vec::new();
    }
    let sends = shared.songs.midi_at(song, arrangement.as_ref(), *index);
    if sends.is_empty() {
        return Vec::new();
    }
    let Ok(was) = ask(&shared.proxy, None, UserEvent::State).await else {
        return Vec::new();
    };
    let same_slide = match &was.live {
        Live::Cue {
            cue: was,
            index: at,
            ..
        } if was.same_item(match live {
            Live::Cue { cue, .. } => cue,
            _ => return Vec::new(),
        }) =>
        {
            at == index
        }
        _ => false,
    };
    if same_slide { Vec::new() } else { sends }
}

pub(super) fn offer_midi(shared: &Shared, sends: Vec<livepresenter_api::midi_send::SendMidi>) {
    let fallback = shared.midi.get().output;
    for send in sends {
        shared.midi_seen.out().offer(&send, fallback.as_deref());
    }
}

pub(super) async fn dmx_due(shared: &Shared, live: &Live) -> Vec<livepresenter_api::dmx::SlideDmx> {
    let Live::Cue {
        cue: Cue::Song {
            song, arrangement, ..
        },
        index,
        ..
    } = live
    else {
        return Vec::new();
    };
    if STEPPING.try_with(|()| ()).is_ok() || shared.follow.mode() == crate::follow::Mode::Following
    {
        return Vec::new();
    }
    let sends = shared.songs.dmx_at(song, arrangement.as_ref(), *index);
    if sends.is_empty() {
        return Vec::new();
    }
    let Ok(was) = ask(&shared.proxy, None, UserEvent::State).await else {
        return Vec::new();
    };
    let same_slide = match (&was.live, live) {
        (
            Live::Cue {
                cue: was,
                index: at,
                ..
            },
            Live::Cue { cue, .. },
        ) if was.same_item(cue) => at == index,
        _ => false,
    };
    if same_slide { Vec::new() } else { sends }
}

pub(super) fn offer_dmx(shared: &Shared, sends: Vec<livepresenter_api::dmx::SlideDmx>) {
    let settings = shared.dmx.get();
    for own in sends {
        if let Some(look) = &own.look {
            if let Ok(send) = crate::dmx::look_send(&settings, look.as_str()) {
                shared.dmx_out.offer(&settings, send);
            }
        } else if !own.channels.is_empty() {
            shared
                .dmx_out
                .offer(&settings, crate::dmx::channels_from(&own.channels));
        }
    }
}
