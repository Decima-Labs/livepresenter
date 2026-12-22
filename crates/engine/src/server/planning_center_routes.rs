//! Planning Center: connecting a personal access token, listing the next plans, and pulling one
//! into a playlist. Connecting and disconnecting take a person's admin token, because the token
//! reads the church's whole Planning Center; its secret is never logged or answered.

use std::collections::HashMap;
use std::time::Instant;

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{delete, get, post};
use axum::{Json, Router};
use livepresenter_api::library::{Cue, Label, Playlist, PlaylistId, SongId};
use livepresenter_api::planning_center::{
    PlanningCenterConnect, PlanningCenterImport, PlanningCenterImported, PlanningCenterLink,
    PlanningCenterLive, PlanningCenterMatch, PlanningCenterMatched, PlanningCenterStatus,
};
use livepresenter_api::songs::{ARRANGEMENT_MAX, NamedArrangement, SectionId, Song};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::planning_center_sync::Taken;
use super::touches::{Item as Used, Touches, refusal};
use super::{Access, Shared, guarded, object_body, problem};
use crate::planning_center::{
    CALL_LIMIT, Item, Plan, PlanArrangement, Refusal, Seen, label_or, title_key,
};
use crate::shelf::StoreError;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    let admin = |route| guarded(Access::Person(Scope::Admin), route);
    Router::new()
        .route(
            routes::PLANNING_CENTER,
            guarded(Access::Scope(Scope::LibraryRead), get(status))
                .merge(admin(delete(disconnect))),
        )
        .route(routes::PLANNING_CENTER_CONNECT, admin(post(connect)))
        .route(routes::PLANNING_CENTER_LIVE, admin(post(live)))
        .route(
            routes::PLANNING_CENTER_PLANS,
            guarded(Access::Scope(Scope::LibraryRead), get(plans)),
        )
        .route(
            routes::PLANNING_CENTER_IMPORT,
            guarded(Access::Library(Touches::Body), post(import)),
        )
        .route(
            routes::PLANNING_CENTER_LINKS,
            guarded(Access::Scope(Scope::LibraryRead), get(links)),
        )
        .route(
            routes::PLANNING_CENTER_FILL,
            guarded(
                Access::Library(Touches::Body),
                post(super::planning_center_fill::fill),
            ),
        )
        .route(
            routes::PLANNING_CENTER_SYNC,
            guarded(Access::Library(Touches::Nothing), post(sync)),
        )
}

async fn links(State(shared): State<Shared>) -> Response {
    Json(super::planning_center_sync::links(&shared)).into_response()
}

async fn sync(State(shared): State<Shared>) -> Response {
    if matches!(shared.planning_center.status(), PlanningCenterStatus::Off) {
        return refused(Refusal::Off);
    }
    Json(super::planning_center_sync::check(&shared, true).await).into_response()
}

async fn status(State(shared): State<Shared>) -> Response {
    Json(shared.planning_center.status()).into_response()
}

async fn connect(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let PlanningCenterConnect { app_id, secret } = match object_body(body) {
        Ok(connect) => connect,
        Err(response) => return *response,
    };
    let outcome = off_thread(shared, move |shared| {
        shared.planning_center.connect(&app_id, &secret)
    })
    .await;
    if outcome.is_ok() {
        tracing::info!(by = caller.id, "connected Planning Center");
    }
    answer(outcome)
}

async fn live(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let PlanningCenterLive { advance } = match object_body(body) {
        Ok(live) => live,
        Err(response) => return *response,
    };
    let outcome = off_thread(shared, move |shared| {
        shared.planning_center.set_advance(advance)
    })
    .await;
    if outcome.is_ok() {
        tracing::info!(
            by = caller.id,
            advance,
            "set whether Services LIVE follows the show"
        );
    }
    answer(outcome)
}

async fn disconnect(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
) -> Response {
    let outcome = off_thread(shared, |shared| shared.planning_center.disconnect()).await;
    if outcome.is_ok() {
        tracing::info!(by = caller.id, "disconnected Planning Center");
    }
    answer(outcome)
}

async fn plans(State(shared): State<Shared>) -> Response {
    answer(off_thread(shared, |shared| shared.planning_center.plans()).await)
}

async fn import(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let PlanningCenterImport { service_type, plan } = match object_body(body) {
        Ok(import) => import,
        Err(response) => return *response,
    };
    let service_type_kept = service_type.clone();
    let checked = jiff::Timestamp::now().to_string();
    let fetched = off_thread(shared.clone(), move |shared| {
        let deadline = Instant::now() + CALL_LIMIT;
        let read = shared
            .planning_center
            .plan(&service_type, &plan, deadline)?;
        Ok((plan, read))
    })
    .await;
    let (plan, Plan { name, items, ends }) = match fetched {
        Ok(fetched) => fetched,
        Err(refusal) => return refused(refusal),
    };
    let Ok(id) = PlaylistId::try_from(format!("planning-center-{plan}")) else {
        return problem(
            ProblemCode::InvalidRequest,
            "that plan id makes no playlist id",
        );
    };
    if let Some(refusal) = refusal(&shared, &caller, [Used::Playlist(id.clone())]).await {
        return refusal;
    }
    let seen: Vec<Seen> = items.iter().map(Item::seen).collect();
    let link = PlanningCenterLink {
        playlist: id.clone(),
        service_type: service_type_kept,
        plan,
        checked,
        change: None,
        problem: None,
        files: Vec::new(),
    };
    let live = super::planning_center_sync::live_songs(&shared).await;
    let made = match_items(&shared, items, Some(&live));
    let (matched, placeholders) = (made.matched, made.placeholders);
    let _turn = super::planning_center_sync::one_at_a_time().await;
    let replaced = shared.songs.playlist(&id).is_some();
    let (saved, mut taken) = pulled(&shared, id, name, &seen, made.cues).await;
    taken.waiting = made.waiting;
    match saved {
        Ok(playlist) => {
            if let Err(error) = super::planning_center_sync::link(&shared, link, seen, taken, ends)
            {
                tracing::warn!(
                    error = format!("{error:#}"),
                    "couldn't keep the plan in step with its playlist"
                );
            }
            tracing::info!(
                by = caller.id,
                playlist = %playlist.id,
                matched = matched.len(),
                placeholders = placeholders.len(),
                "pulled a plan from Planning Center"
            );
            Json(PlanningCenterImported {
                playlist,
                replaced,
                matched,
                placeholders,
            })
            .into_response()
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

/// Puts a plan's items into its playlist, made new or pulled again. Pulled again, the live item
/// stays where it is and items the operator added stay after the item they followed.
async fn pulled(
    shared: &Shared,
    id: PlaylistId,
    name: Label,
    seen: &[Seen],
    cues: Vec<Cue>,
) -> (Result<Playlist, StoreError>, Taken) {
    use super::planning_center_sync::{bring, live_at};
    if shared.songs.playlist(&id).is_none() {
        let taken = bring(shared, None, &[], seen, cues, None);
        let made = shared.songs.playlist_create(Playlist {
            id,
            name,
            items: taken.items(),
            folder: None,
        });
        return (made, taken);
    }
    let linked = shared.planning_center.link_of(&id);
    let live = live_at(shared, &id).await;
    let mut taken = Taken::default();
    let saved = shared.songs.playlist_change(&id, |playlist| {
        taken = bring(shared, linked.as_ref(), &playlist.items, seen, cues, live);
        playlist.name = name;
        playlist.items = taken.items();
        Ok(())
    });
    (saved, taken)
}

/// What a plan's items make.
#[derive(Default)]
pub(super) struct Made {
    pub cues: Vec<Cue>,
    pub matched: Vec<PlanningCenterMatched>,
    pub placeholders: Vec<Label>,
    /// Songs whose new order in the plan was left off, because the operator's own stands.
    pub kept: Vec<Label>,
    /// Live songs as the plan last had them, whose new order waits.
    pub waiting: Vec<Seen>,
}

/// Turns a plan's items into cues: a song matches the library by CCLI number, then by title, and
/// sings in the plan's arrangement; a header becomes a playlist header, and one with no name is left
/// out; everything else becomes a placeholder. An arrangement a song has takes a new order only
/// when `live` names the songs on the screens and the song isn't one.
pub(super) fn match_items(shared: &Shared, items: Vec<Item>, live: Option<&[SongId]>) -> Made {
    let songs = shared.songs.list().songs;
    let mut by_ccli: HashMap<u32, SongId> = HashMap::new();
    let mut by_title: HashMap<String, SongId> = HashMap::new();
    for song in songs {
        if let Some(ccli) = song.ccli {
            by_ccli.entry(ccli).or_insert_with(|| song.id.clone());
        }
        let key = title_key(song.title.as_str());
        if !key.is_empty() {
            by_title.entry(key).or_insert(song.id);
        }
    }
    let mut made = Made::default();
    let plan: Vec<Seen> = items.iter().map(Item::seen).collect();
    for (item, seen) in items.into_iter().zip(&plan) {
        let (title, found, planned) = match item {
            Item::Header { title, .. } => {
                if let Some(title) = label_or(&title, "") {
                    made.cues.push(Cue::Header { title, color: None });
                }
                continue;
            }
            Item::Song {
                title,
                ccli,
                arrangement,
                ..
            } => {
                let found = ccli
                    .and_then(|ccli| by_ccli.get(&ccli))
                    .map(|song| (song.clone(), PlanningCenterMatch::Ccli))
                    .or_else(|| {
                        Some(title_key(&title))
                            .filter(|key| !key.is_empty())
                            .and_then(|key| by_title.get(&key))
                            .map(|song| (song.clone(), PlanningCenterMatch::Title))
                    });
                (title, found, arrangement)
            }
            Item::Other { title, .. } => (title, None, None),
        };
        let Some(label) = label_or(&title, "Untitled item") else {
            continue;
        };
        if let Some((song, by)) = found {
            let arrangement = planned.and_then(|planned| {
                let free = live.is_some_and(|live| !live.contains(&song));
                sung_in(shared, &song, (seen, &planned), &plan, free, &mut made)
            });
            made.cues.push(Cue::Song {
                r#macro: None,
                song: song.clone(),
                theme: None,
                background: None,
                arrangement,
                transition: None,
                advance_s: None,
                track: None,
            });
            made.matched.push(PlanningCenterMatched {
                item: label,
                song,
                by,
            });
        } else {
            made.cues.push(Cue::Placeholder {
                title: label.clone(),
            });
            made.placeholders.push(label);
        }
    }
    made
}

/// The name the song keeps the plan's arrangement under. One it already has by that name, ignoring
/// case, takes a new order only as a plan last gave it, sung so by no other item of `plan` and with
/// the song `free`; `made` is told when it's kept. Otherwise the plan's is added, its sections matched
/// by name ("Verse 1" sings `verse-1`, or `verse` when the song numbers none) and the rest left out.
/// None when no section matches or the song can't take another arrangement.
fn sung_in(
    shared: &Shared,
    id: &SongId,
    (item, planned): (&Seen, &PlanArrangement),
    plan: &[Seen],
    free: bool,
    made: &mut Made,
) -> Option<Label> {
    let mut name = label_or(&planned.name, "")?;
    let mut song = shared.songs.find(id)?;
    let order_of = |parts: &[String]| -> Vec<SectionId> {
        let named = parts.iter().filter_map(|part| section_named(&song, part));
        named.take(ARRANGEMENT_MAX).collect()
    };
    let order = order_of(&planned.sequence);
    let given = |seen: &Seen| Some(order_of(&seen.order_of(&item.title, &planned.name)?));
    let wanted: Vec<_> = plan.iter().filter_map(given).collect();
    let linked = shared.planning_center.linked();
    let last = linked.iter().flat_map(|k| k.waiting.iter().chain(&k.seen));
    let last: Vec<_> = last.filter_map(|s| Some((s, given(s)?))).collect();
    if let Some(kept) = song
        .arrangements
        .iter_mut()
        .find(|a| a.name.as_str().to_lowercase() == name.as_str().to_lowercase())
    {
        name = kept.name.clone();
        if wanted.contains(&kept.order) {
            return Some(name);
        }
        let from = last.iter().find(|(_, last)| *last == kept.order);
        let Some((from, _)) = from.filter(|_| !order.is_empty()) else {
            if !last.is_empty() && last.iter().all(|(_, last)| *last != order) {
                made.kept.extend(label_or(&item.title, "Untitled item"));
            }
            return Some(name);
        };
        if !free {
            made.waiting.push((*from).clone());
            return Some(name);
        }
        kept.order = order;
    } else if order.is_empty() {
        return None;
    } else {
        song.arrangements.push(NamedArrangement {
            name: name.clone(),
            order,
        });
    }
    match shared.songs.update(song, None) {
        Ok(_) => Some(name),
        Err(error) => {
            tracing::info!(song = %id, %error, "left a plan's arrangement off a song");
            None
        }
    }
}

fn section_named(song: &Song, part: &str) -> Option<SectionId> {
    let wanted = title_key(part).replace(' ', "-");
    let bare = wanted.strip_suffix("-1");
    song.sections
        .iter()
        .find(|s| s.id.as_str() == wanted)
        .or_else(|| song.sections.iter().find(|s| Some(s.id.as_str()) == bare))
        .or_else(|| {
            song.sections
                .iter()
                .find(|s| s.id.as_str() == format!("{wanted}-1"))
        })
        .map(|s| s.id.clone())
}

pub(super) async fn off_thread<T: Send + 'static>(
    shared: Shared,
    work: impl FnOnce(&Shared) -> Result<T, Refusal> + Send + 'static,
) -> Result<T, Refusal> {
    tokio::task::spawn_blocking(move || work(&shared))
        .await
        .unwrap_or_else(|error| {
            Err(Refusal::Unreachable(format!(
                "the request stopped: {error}"
            )))
        })
}

fn answer<T: serde::Serialize>(outcome: Result<T, Refusal>) -> Response {
    match outcome {
        Ok(value) => Json(value).into_response(),
        Err(refusal) => refused(refusal),
    }
}

pub(super) fn refused(refusal: Refusal) -> Response {
    match refusal {
        Refusal::Off => problem(
            ProblemCode::PlanningCenterOff,
            "connect it with livepresenter planning-center connect, or in Setup › Planning Center",
        ),
        Refusal::Refused(why) => problem(ProblemCode::PlanningCenterRefused, &why),
        Refusal::NotFound(why) => problem(ProblemCode::NotFound, &why),
        Refusal::Unreachable(why) => problem(ProblemCode::PlanningCenterUnreachable, &why),
        Refusal::TooLong(why) => problem(ProblemCode::PlaylistLibraryFull, &why),
        Refusal::Store(error) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't keep the Planning Center token"
            );
            problem(ProblemCode::PlanningCenterStoreFailed, "see the engine log")
        }
    }
}
