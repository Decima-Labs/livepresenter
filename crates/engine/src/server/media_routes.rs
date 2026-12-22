//! The media that playlists, layouts and macros name but the library no longer holds, such as an
//! item deleted after it was put in a playlist, and pointing them at an item it does hold; and how
//! loud a video or sound item plays.

use std::collections::{BTreeMap, BTreeSet};
use std::sync::Arc;

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use livepresenter_api::Live;
use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::layouts::{Content, Items};
use livepresenter_api::library::{
    Cue, MediaFolder, MediaId, MediaKind, MediaName, MediaRelink, MediaRelinked, MediaSettings,
    MediaSwap, MediaUse, MediaVolume, MissingMedia, MissingMediaList, Slide,
};
use livepresenter_api::macros::MacroSteps;
use livepresenter_api::screens::{OutputName, Wall};
use livepresenter_api::{ArmedScope, ProblemCode, Scope, routes};

use super::song_routes::refused;
use super::{
    Access, Shared, ask, guarded, json_refused, media_id, merged, object_body, problem, trusted,
    unarmed_agent,
};
use crate::app::{Turned, UserEvent};
use crate::media::{SettingsError, SwapError, VolumeError};
use crate::render::{Picture, Placed};
use crate::shelf::StoreError;
use crate::tokens::Caller;
use crate::uses::Uses;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new()
        .route(
            routes::MISSING_MEDIA,
            guarded(Access::Scope(Scope::LibraryRead), get(missing)),
        )
        .route(
            routes::MEDIA_RELINK,
            guarded(Access::Scope(Scope::LibraryWrite), post(relink)),
        )
        .route(
            routes::MEDIA_VOLUME,
            guarded(Access::Scope(Scope::LiveControl), post(volume)),
        )
        .route(
            routes::MEDIA_FOLDER,
            guarded(Access::Scope(Scope::LibraryWrite), post(file)),
        )
        .route(
            routes::MEDIA_NAME,
            guarded(Access::Scope(Scope::LibraryWrite), post(rename)),
        )
        .route(
            routes::MEDIA_SETTINGS,
            guarded(
                Access::Scope(Scope::LibraryWrite),
                post(settings).patch(change_settings),
            ),
        )
        .route(
            routes::MEDIA_SWAP,
            guarded(Access::Scope(Scope::LibraryWrite), post(swap)),
        )
}

async fn swap(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    body: Body,
) -> Response {
    let id = match media_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let MediaSwap { with } = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    if let Some(refusal) = unarmed_on_screen(&shared, &caller, [&id, &with]).await {
        return refusal;
    }
    match shared.media.swap(&id, &with) {
        Ok(item) => {
            tracing::info!(by = caller.id, media = %id, %with, "swapped two media items' files");
            Json(item).into_response()
        }
        Err(error @ SwapError::Unknown(_)) => {
            problem(ProblemCode::MediaNotFound, &error.to_string())
        }
        Err(error @ (SwapError::Same | SwapError::Kind(..))) => {
            problem(ProblemCode::InvalidRequest, &error.to_string())
        }
        Err(SwapError::Save(error)) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't swap two media items' files"
            );
            problem(ProblemCode::MediaStoreFailed, "see the engine log")
        }
    }
}

/// Sets every setting, as the operator app does with the ones it read.
async fn settings(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    body: Body,
) -> Response {
    match object_body::<MediaSettings>(body) {
        Ok(settings) => keep_settings(&shared, &caller, id, |_| Ok(settings)).await,
        Err(response) => *response,
    }
}

/// Changes the settings the body names and keeps the rest.
async fn change_settings(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    body: Body,
) -> Response {
    match object_body(body) {
        Ok(change) => keep_settings(&shared, &caller, id, |kept| merged(kept, change)).await,
        Err(response) => *response,
    }
}

async fn keep_settings(
    shared: &Shared,
    caller: &Caller,
    id: Result<Path<String>, PathRejection>,
    next: impl FnOnce(&MediaSettings) -> Result<MediaSettings, serde_json::Error>,
) -> Response {
    let id = match media_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let trusted = trusted(shared, caller, ArmedScope::LiveControl);
    if let Some(refusal) = unarmed_on_screen(shared, caller, [&id]).await {
        return refusal;
    }
    let was = shared.media.orientation(&id);
    match shared.media.set_settings(&id, next) {
        Ok((item, settings)) => {
            tracing::info!(by = caller.id, media = %id, ?settings, "set a media item's settings");
            // Should it have gone up since it was found off the screens, it takes the change the
            // next time it goes up.
            if !trusted {
                return Json(item).into_response();
            }
            let page = live_page(shared, &id).await;
            let _ = shared
                .proxy
                .send_event(UserEvent::Rescale(id.clone(), settings.scaling, page));
            if shared.media.orientation(&id) != was {
                turn_playing(shared, &id).await;
                show_turned(shared, &id).await;
            }
            Json(item).into_response()
        }
        Err(error @ SettingsError::Unknown(_)) => {
            problem(ProblemCode::MediaNotFound, &error.to_string())
        }
        Err(SettingsError::Unread(error)) => json_refused(&error),
        Err(
            error @ (SettingsError::Unshown(_) | SettingsError::Still(_) | SettingsError::Span(_)),
        ) => problem(ProblemCode::InvalidRequest, &error.to_string()),
        Err(SettingsError::Save(error)) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't save the media library"
            );
            problem(ProblemCode::MediaStoreFailed, "see the engine log")
        }
    }
}

/// Refuses an agent a change to items when a screen shows one, unless it may run the screens now. A
/// playing video opens its file and reads its turn again on every loop, so the change would show.
pub(super) async fn unarmed_on_screen<const N: usize>(
    shared: &Shared,
    caller: &Caller,
    items: [&MediaId; N],
) -> Option<Response> {
    if trusted(shared, caller, ArmedScope::LiveControl) {
        return None;
    }
    for media in items {
        match on_screen(shared, media).await {
            Ok(false) => {}
            Ok(true) => return unarmed_agent(shared, caller, ArmedScope::LiveControl),
            Err(response) => return Some(response),
        }
    }
    None
}

/// Whether any screen shows the item now: live, behind the words, in the live layout, as a prop or
/// as an output's back wall.
async fn on_screen(shared: &Shared, media: &MediaId) -> Result<bool, Response> {
    let outputs = shared.settings.get().outputs;
    if OutputName::ALL.into_iter().any(
        |output| matches!(&outputs.of(output).wall, Some(Wall::Media { media: wall }) if wall == media),
    ) {
        return Ok(true);
    }
    let showing = ask(&shared.proxy, None, |reply| {
        UserEvent::Showing(media.clone(), reply)
    })
    .await?;
    let live = matches!(
        &showing.live,
        Live::Cue {
            slide: Slide::Page { media: live, .. } | Slide::Video { media: live },
            ..
        } if live == media
    );
    Ok(live
        || showing.background
        || showing.layout.is_some()
        || showing.prop
        || shared.player.runs(media))
}

async fn file(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    body: Body,
) -> Response {
    let id = match media_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let MediaFolder { folder } = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    match shared.media.set_shelf_folder(&id, folder) {
        Ok(Some(item)) => {
            tracing::info!(by = caller.id, media = %id, folder = ?item.folder, "filed a media item");
            Json(item).into_response()
        }
        Ok(None) => problem(
            ProblemCode::MediaNotFound,
            &format!("nothing in the media library is called {id}; see livepresenter media list"),
        ),
        Err(error) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't save the media library"
            );
            problem(ProblemCode::MediaStoreFailed, "see the engine log")
        }
    }
}

async fn rename(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    body: Body,
) -> Response {
    let id = match media_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let MediaName { name } = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    match shared.media.rename(&id, name) {
        Ok(Some(item)) => {
            tracing::info!(by = caller.id, media = %id, "renamed a media item");
            Json(item).into_response()
        }
        Ok(None) => problem(
            ProblemCode::MediaNotFound,
            &format!("nothing in the media library is called {id}; see livepresenter media list"),
        ),
        Err(error) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't save the media library"
            );
            problem(ProblemCode::MediaStoreFailed, "see the engine log")
        }
    }
}

/// What can take the place of a media item a cue names: a playlist plays sound as well as slides,
/// a background is only ever seen and a backing track only ever heard.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Takes {
    Any,
    Slides,
    Sound,
}

impl Takes {
    /// Whether an item of that kind can fill the place; a layout places no video.
    fn fits(self, place: &MediaUse, kind: MediaKind) -> bool {
        match self {
            Self::Any => true,
            Self::Sound => kind == MediaKind::Audio,
            Self::Slides if kind == MediaKind::Video => !matches!(place, MediaUse::Layout { .. }),
            Self::Slides => kind != MediaKind::Audio,
        }
    }
}

fn cue_media(cue: &mut Cue, alone: Takes) -> Vec<(&mut MediaId, Takes)> {
    match cue {
        Cue::Media { media, .. } => vec![(media, alone)],
        Cue::Song {
            background, track, ..
        } => {
            let heard = track.iter_mut().map(|t| (&mut t.media, Takes::Sound));
            let shown = background.iter_mut().map(|media| (media, Takes::Slides));
            shown.chain(heard).collect()
        }
        Cue::Scripture { background, .. } | Cue::Timer { background, .. } => {
            let shown = background.iter_mut();
            shown.map(|media| (media, Takes::Slides)).collect()
        }
        _ => Vec::new(),
    }
}

fn step_media(command: &mut Command) -> Vec<(&mut MediaId, Takes)> {
    let Command::Live(command) = command;
    match command {
        LiveCmd::ShowCue(show) => cue_media(&mut show.cue, Takes::Slides),
        LiveCmd::SetBackground(set) => {
            let shown = set.media.iter_mut();
            shown.map(|media| (media, Takes::Slides)).collect()
        }
        _ => Vec::new(),
    }
}

/// Every place a playlist, layout or macro names media, with the id it names.
fn uses(shared: &Shared) -> Vec<(MediaId, Takes, MediaUse)> {
    let mut found = Vec::new();
    for playlist in shared.songs.playlists().playlists {
        for (at, mut cue) in playlist.items.into_iter().enumerate() {
            for (media, takes) in cue_media(&mut cue, Takes::Any) {
                let at = count(at);
                found.push((
                    media.clone(),
                    takes,
                    MediaUse::Playlist {
                        playlist: playlist.id.clone(),
                        at,
                    },
                ));
            }
        }
    }
    for layout in shared.layouts.all() {
        for (item, placed) in layout.items.items().iter().enumerate() {
            if let Content::Media { media, .. } = &placed.content {
                let item = count(item);
                found.push((
                    media.clone(),
                    Takes::Slides,
                    MediaUse::Layout {
                        layout: layout.id.clone(),
                        item,
                    },
                ));
            }
        }
    }
    for stored in shared.macros.all() {
        for (step, command) in stored.commands.commands().iter().enumerate() {
            for (media, takes) in step_media(&mut command.clone()) {
                let step = count(step);
                found.push((
                    media.clone(),
                    takes,
                    MediaUse::Macro {
                        r#macro: stored.id.clone(),
                        step,
                    },
                ));
            }
        }
    }
    found
}

pub(super) fn named(shared: &Shared, id: &MediaId) -> bool {
    uses(shared).iter().any(|(media, ..)| media == id)
}

fn count(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}

fn held(shared: &Shared) -> BTreeSet<MediaId> {
    shared
        .media
        .list()
        .media
        .into_iter()
        .map(|item| item.id)
        .collect()
}

async fn missing(State(shared): State<Shared>) -> Response {
    let held = held(&shared);
    let mut missing: BTreeMap<MediaId, MissingMedia> = BTreeMap::new();
    for (media, takes, place) in uses(&shared) {
        if held.contains(&media) {
            continue;
        }
        let gone = missing
            .entry(media.clone())
            .or_insert_with(|| MissingMedia {
                was: shared.media.was(&media),
                media,
                kinds: vec![
                    MediaKind::Video,
                    MediaKind::Image,
                    MediaKind::Presentation,
                    MediaKind::Audio,
                ],
                uses: Vec::new(),
            });
        gone.kinds.retain(|kind| takes.fits(&place, *kind));
        gone.uses.push(place);
    }
    Json(MissingMediaList {
        missing: missing.into_values().collect(),
    })
    .into_response()
}

async fn relink(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let MediaRelink { from, to } = match object_body(body) {
        Ok(relink) => relink,
        Err(response) => return *response,
    };
    if held(&shared).contains(&from) {
        return problem(
            ProblemCode::MediaNotMissing,
            &format!("{from} is in the media library; see livepresenter media missing"),
        );
    }
    let Some(slides) = shared.media.slides(&to) else {
        return problem(
            ProblemCode::MediaNotFound,
            &format!("no media is called {to}; see livepresenter media list"),
        );
    };
    let (takes, places): (Vec<Takes>, Vec<MediaUse>) = uses(&shared)
        .into_iter()
        .filter_map(|(media, takes, place)| (media == from).then_some((takes, place)))
        .unzip();
    if places.is_empty() {
        return problem(
            ProblemCode::MediaNotFound,
            &format!("nothing names {from}; see livepresenter media missing"),
        );
    }
    if slides.is_empty() && takes.contains(&Takes::Slides) {
        return problem(
            ProblemCode::InvalidRequest,
            &format!("{to} is sound, and {from} is shown on a slide"),
        );
    }
    if !slides.is_empty() && takes.contains(&Takes::Sound) {
        return problem(
            ProblemCode::InvalidRequest,
            &format!("{to} isn't sound, and {from} is a song's backing track"),
        );
    }
    let still = matches!(slides.as_slice(), [Slide::Page { .. }, ..]);
    if !still
        && places
            .iter()
            .any(|place| matches!(place, MediaUse::Layout { .. }))
    {
        return problem(
            ProblemCode::InvalidRequest,
            &format!(
                "{to} is a video; a layout that names {from} places images and presentation pages"
            ),
        );
    }
    for place in &places {
        let changed = repoint(&shared, place, &from, &to);
        if let Err((error, failed)) = changed {
            return refused(
                &error,
                [
                    ProblemCode::MediaExists,
                    ProblemCode::MediaNotFound,
                    ProblemCode::MediaFull,
                    failed,
                ],
            );
        }
    }
    tracing::info!(by = caller.id, %from, %to, "relinked media");
    Json(MediaRelinked {
        from,
        to,
        uses: places,
    })
    .into_response()
}

fn repoint(
    shared: &Shared,
    place: &MediaUse,
    from: &MediaId,
    to: &MediaId,
) -> Result<(), (StoreError, ProblemCode)> {
    let swap = |media: &mut MediaId| {
        if media == from {
            *media = to.clone();
        }
    };
    match place {
        MediaUse::Playlist { playlist, .. } => shared
            .songs
            .playlist_change(playlist, |playlist| {
                for cue in &mut playlist.items {
                    for (media, _) in cue_media(cue, Takes::Any) {
                        swap(media);
                    }
                }
                Ok(())
            })
            .map(drop)
            .map_err(|error| (error, ProblemCode::PlaylistStoreFailed)),
        MediaUse::Layout { layout, .. } => shared
            .layouts
            .change(layout, |layout| {
                let mut items = layout.items.items().to_vec();
                for item in &mut items {
                    if let Content::Media { media, .. } = &mut item.content {
                        swap(media);
                    }
                }
                layout.items = Items::try_from(items)
                    .map_err(|error| StoreError::Invalid(error.to_string()))?;
                Ok(())
            })
            .map(drop)
            .map_err(|error| (error, ProblemCode::LayoutStoreFailed)),
        MediaUse::Macro { r#macro, .. } => shared
            .macros
            .change(r#macro, |stored| {
                let mut commands = stored.commands.commands().to_vec();
                for command in &mut commands {
                    for (media, _) in step_media(command) {
                        swap(media);
                    }
                }
                stored.commands = MacroSteps::try_from(commands)
                    .map_err(|error| StoreError::Invalid(error.to_string()))?;
                Ok(())
            })
            .map(drop)
            .map_err(|error| (error, ProblemCode::MacroStoreFailed)),
    }
}

async fn volume(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    body: Body,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::LiveControl) {
        return refusal;
    }
    let id = match media_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let MediaVolume { volume } = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    match shared.media.set_volume(&id, volume) {
        Ok(item) => {
            tracing::info!(by = caller.id, media = %id, volume = u8::from(volume), "set a volume");
            Json(item).into_response()
        }
        Err(error @ VolumeError::Unknown(_)) => {
            problem(ProblemCode::MediaNotFound, &error.to_string())
        }
        Err(error @ VolumeError::Silent(_)) => {
            problem(ProblemCode::InvalidRequest, &error.to_string())
        }
        Err(VolumeError::Save(error)) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't save the media library"
            );
            problem(ProblemCode::MediaStoreFailed, "see the engine log")
        }
    }
}

/// The page of `media` the screens show, read again after its settings changed; None when none of
/// it is live or it can't be read.
/// Starts a video that's playing or held part way again where it is, so a turn shows on the
/// screens at once rather than the next time it plays. A video behind a song's words starts its
/// loop again.
async fn turn_playing(shared: &Shared, media: &MediaId) {
    if shared.player.behind(media) {
        super::play_backdrop(shared, media.clone()).await;
        return;
    }
    if !shared.player.runs(media) {
        return;
    }
    let _turn = Arc::clone(&shared.live).lock_owned().await;
    let Ok(state) = ask(&shared.proxy, None, UserEvent::State).await else {
        return;
    };
    let live = matches!(&state.live, Live::Cue { slide: Slide::Video { media: live }, .. } if live == media);
    if live && shared.player.runs(media) {
        let at = state.video.map_or(0, |video| video.position_ms);
        let moved = super::seek_now(shared, at).await;
        if !moved.status().is_success() {
            tracing::warn!(%media, status = %moved.status(), "the playing video didn't take its new turn");
        }
    }
}

/// Has a change from another Mac wait while a screen shows the item or it plays, in the live item,
/// behind its words, in a box, as a prop or as walk-in music. An engine that doesn't answer waits.
pub(super) fn watch_use(shared: &Shared) {
    let runtime = tokio::runtime::Handle::current();
    let (proxy, audio) = (shared.proxy.clone(), Arc::clone(&shared.audio));
    let (player, walls) = (Arc::clone(&shared.player), Arc::clone(&shared.walls));
    shared.media.wait_while(move |media| {
        let asked = ask(&proxy, None, |reply| {
            UserEvent::Showing(media.clone(), reply)
        });
        let shown = runtime.block_on(asked).map_or(true, |showing| {
            let mut live = Uses::default();
            if let Live::Cue { cue, .. } = &showing.live {
                live.cue(cue);
            }
            live.media.contains(media)
                || showing.background
                || showing.layout.is_some()
                || showing.prop
        });
        shown || player.runs(media) || walls.runs(media) || audio.status().media.contains(media)
    });
}

/// Reads a turned item again wherever else the screens show it: behind the live words, in a box
/// of the live layout, or as a prop. A video behind the words takes its turn as it starts again.
async fn show_turned(shared: &Shared, media: &MediaId) {
    let Ok(showing) = ask(&shared.proxy, None, |reply| {
        UserEvent::Showing(media.clone(), reply)
    })
    .await
    else {
        return;
    };
    let behind = showing.background && !shared.player.behind(media);
    if !behind && !showing.prop && showing.layout.is_none() {
        return;
    }
    let library = Arc::clone(&shared.media);
    let id = media.clone();
    let layout = showing.layout;
    let prop = showing.prop;
    let read = tokio::task::spawn_blocking(move || {
        let still = (behind || prop)
            .then(|| {
                library.page(&id, 0).inspect_err(|error| {
                    tracing::warn!(error = format!("{error:#}"), media = %id, "couldn't read a turned picture again");
                })
            })
            .and_then(Result::ok);
        let placed = layout.map(|items| Placed::new(items, |boxed| library.page(boxed, 0)));
        (still, placed)
    })
    .await;
    let Ok((still, placed)) = read else {
        tracing::warn!(%media, "reading a turned picture again stopped");
        return;
    };
    let (background, prop) = match (behind, prop) {
        (true, true) => {
            let copy = still.as_ref().map(|picture| Picture {
                width: picture.width,
                height: picture.height,
                rgba: picture.rgba.clone(),
            });
            (still, copy)
        }
        (true, false) => (still, None),
        (false, _) => (None, still),
    };
    let _ = shared.proxy.send_event(UserEvent::Turned(Box::new(Turned {
        media: media.clone(),
        live: showing.live,
        background,
        placed,
        prop,
    })));
}

/// The page a turned or rescaled item shows live now: a page of it, or the first frame of a video
/// of it that isn't playing.
async fn live_page(shared: &Shared, media: &MediaId) -> Option<Picture> {
    let state = ask(&shared.proxy, None, UserEvent::State).await.ok()?;
    let page = match &state.live {
        Live::Cue {
            slide: Slide::Page {
                media: live, page, ..
            },
            ..
        } if live == media => *page,
        Live::Cue {
            slide: Slide::Video { media: live },
            ..
        } if live == media && !shared.player.runs(media) => 0,
        _ => return None,
    };
    let library = Arc::clone(&shared.media);
    let media = media.clone();
    tokio::task::spawn_blocking(move || library.page(&media, page))
        .await
        .ok()?
        .inspect_err(|error| {
            tracing::warn!(error = format!("{error:#}"), "couldn't turn a live page");
        })
        .ok()
}
