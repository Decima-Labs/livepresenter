//! Where the library names a stored item, so a delete says it before the item goes.

use std::collections::BTreeSet;

use axum::extract::{FromRequestParts, Path, Query, State};
use axum::http::request::Parts;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::library::UsedBy;
use livepresenter_api::messages::Values;
use livepresenter_api::screens::{OutputName, Wall};
use livepresenter_api::{ProblemCode, Scope, routes};
use serde::Deserialize;

use super::{Access, Shared, guarded, message_routes, problem};
use crate::uses::Uses;

/// The most places a refusal names; the rest are counted.
const NAMED_MAX: usize = 4;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::USES,
        guarded(Access::Scope(Scope::LibraryRead), get(used)),
    )
}

/// Everything stored that names something else stored, by what a person calls it.
fn holders(shared: &Shared) -> Vec<(String, Uses)> {
    let mut found = Vec::new();
    let mut hold = |name: String, fill: &dyn Fn(&mut Uses)| {
        let mut uses = Uses::default();
        fill(&mut uses);
        found.push((name, uses));
    };
    let (songs, playlists) = shared.songs.synced();
    for list in playlists.all() {
        hold(format!("the playlist {}", list.name.as_str()), &|uses| {
            list.items.iter().for_each(|cue| uses.cue(cue));
        });
    }
    for layout in shared.layouts.all() {
        hold(format!("the layout {}", layout.name.as_str()), &|uses| {
            uses.items(&layout.items);
        });
    }
    for stored in shared.macros.all() {
        hold(format!("the macro {}", stored.name.as_str()), &|uses| {
            let commands = stored.commands.commands().iter();
            commands.for_each(|command| uses.command(command));
        });
    }
    for song in songs.all() {
        hold(format!("the song {}", song.title.as_str()), &|uses| {
            uses.song(&song);
        });
    }
    for theme in shared.themes.imported() {
        hold(format!("the theme {}", theme.name.as_str()), &|uses| {
            uses.theme(&theme);
        });
    }
    for timer in shared.timers.all() {
        let go = timer.at_zero.and_then(|zero| zero.go);
        hold(format!("the timer {}", timer.name.as_str()), &|uses| {
            uses.playlists
                .extend(go.as_ref().map(|go| go.playlist.clone()));
        });
    }
    for message in shared.messages.all() {
        let blanks = message_routes::timer_blanks(shared, &message.text, &Values::default());
        hold(format!("the message {}", message.name.as_str()), &|uses| {
            uses.timers
                .extend(blanks.iter().map(|(_, timer)| timer.id.clone()));
        });
    }
    for layout in shared.stage_layouts.all() {
        hold(
            format!("the stage layout {}", layout.name.as_str()),
            &|uses| uses.timers.extend(layout.timer.clone()),
        );
    }
    for look in shared.looks.all() {
        hold(format!("the look {}", look.name.as_str()), &|uses| {
            uses.stage_layouts.extend(look.stage_layout.clone());
            uses.stage_layouts.extend(look.stage_two_layout.clone());
        });
    }
    for trigger in shared.midi.get().triggers {
        hold("a MIDI trigger".into(), &|uses| {
            uses.macros.insert(trigger.r#macro.clone());
        });
    }
    let settings = shared.settings.get();
    hold("the church's logo".into(), &|uses| {
        uses.media.extend(settings.logo.clone());
    });
    for (name, theme) in [
        ("the stream's theme", &settings.stream_theme),
        ("the church's song theme", &settings.song_theme),
        ("the lower thirds' theme", &settings.lower_third_theme),
    ] {
        hold(name.into(), &|uses| uses.themes.extend(theme.clone()));
    }
    for output in OutputName::ALL {
        if let Some(Wall::Media { media }) = &settings.outputs.of(output).wall {
            hold("an output's back wall".into(), &|uses| {
                uses.media.insert(media.clone());
            });
        }
    }
    found
}

fn has<T: Clone + Into<String>>(ids: &BTreeSet<T>, id: &str) -> bool {
    ids.iter().any(|named| named.clone().into() == id)
}

/// An item's name on a shelf, and whether something stored names it there.
macro_rules! shelf {
    ($items:expr, $id:expr, $uses:ident, $name:ident) => {
        (
            $items
                .into_iter()
                .find(|item| String::from(item.id.clone()) == $id)
                .map(|item| item.$name.into()),
            |uses, id| has(&uses.$uses, id),
        )
    };
}

/// What the item on that shelf is called, and each place that names it; None when the library holds
/// no such item, or it is a starter theme, both of which the delete itself refuses.
fn places(shared: &Shared, shelf: &str, id: &str) -> Option<(String, Vec<String>)> {
    let (songs, playlists) = shared.songs.synced();
    let (name, names): (_, fn(&Uses, &str) -> bool) = match shelf {
        "songs" => shelf!(songs.all(), id, songs, title),
        "playlists" => shelf!(playlists.all(), id, playlists, name),
        "themes" => shelf!(shared.themes.imported(), id, themes, name),
        "media" => shelf!(shared.media.list().media, id, media, name),
        "layouts" => shelf!(shared.layouts.all(), id, layouts, name),
        "stage-layouts" => shelf!(shared.stage_layouts.all(), id, stage_layouts, name),
        "looks" => shelf!(shared.looks.all(), id, looks, name),
        "messages" => shelf!(shared.messages.all(), id, messages, name),
        "timers" => shelf!(shared.timers.all(), id, timers, name),
        "macros" => shelf!(shared.macros.all(), id, macros, name),
        "bibles" => shelf!(shared.bibles.list().bibles, id, bibles, name),
        _ => return None,
    };
    let mut places = Vec::new();
    for (place, uses) in holders(shared) {
        if names(&uses, id) && !places.contains(&place) {
            places.push(place);
        }
    }
    Some((name?, places))
}

async fn used(State(shared): State<Shared>, Path((shelf, id)): Path<(String, String)>) -> Response {
    let Some((name, used_by)) = places(&shared, &shelf, &id) else {
        return problem(
            ProblemCode::NotFound,
            "the library holds no such item to delete",
        );
    };
    Json(UsedBy { name, used_by }).into_response()
}

#[derive(Debug, Deserialize)]
struct AnywayQuery {
    #[serde(default)]
    anyway: bool,
}

/// Whether the caller asked to go on past a refusal it can overrule.
#[derive(Debug)]
pub(super) struct Anyway(pub(super) bool);

impl FromRequestParts<Shared> for Anyway {
    type Rejection = Response;

    async fn from_request_parts(parts: &mut Parts, shared: &Shared) -> Result<Self, Response> {
        match Query::from_request_parts(parts, shared).await {
            Ok(Query(AnywayQuery { anyway })) => Ok(Self(anyway)),
            Err(_) => Err(problem(
                ProblemCode::InvalidRequest,
                "anyway is true or false",
            )),
        }
    }
}

/// Lets a delete go on when nothing stored names the item, or its caller asked for it anyway.
#[derive(Debug)]
pub(super) struct Unused;

impl FromRequestParts<Shared> for Unused {
    type Rejection = Response;

    async fn from_request_parts(parts: &mut Parts, shared: &Shared) -> Result<Self, Response> {
        let Anyway(anyway) = Anyway::from_request_parts(parts, shared).await?;
        let shelf = parts.uri.path().split('/').nth(3).unwrap_or_default();
        let shelf = shelf.to_owned();
        let Ok(Path(id)) = Path::<String>::from_request_parts(parts, shared).await else {
            return Ok(Self);
        };
        match places(shared, &shelf, &id) {
            Some((name, places)) if !anyway && !places.is_empty() => Err(problem(
                ProblemCode::InUse,
                &format!("{name} is used by {}", listed(places)),
            )),
            _ => Ok(Self),
        }
    }
}

/// "a", "a and b", "a, b and c", or the first few "and 3 more".
fn listed(mut places: Vec<String>) -> String {
    let more = places.len().saturating_sub(NAMED_MAX);
    let last = if more == 0 {
        places.pop().unwrap_or_default()
    } else {
        places.truncate(NAMED_MAX);
        format!("{more} more")
    };
    if places.is_empty() {
        last
    } else {
        format!("{} and {last}", places.join(", "))
    }
}
