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
    Cue, MediaFolder, MediaId, MediaName, MediaRelink, MediaRelinked, MediaSettings, MediaUse,
    MediaVolume, MissingMedia, MissingMediaList, Slide,
};
use livepresenter_api::macros::MacroSteps;
use livepresenter_api::{ProblemCode, Scope, routes};

use super::song_routes::refused;
use super::{Access, Shared, ask, guarded, media_id, object_body, problem, unarmed_agent};
use crate::app::UserEvent;
use crate::media::{SettingsError, VolumeError};
use crate::render::Picture;
use crate::shelf::StoreError;
use crate::tokens::Caller;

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
            guarded(Access::Scope(Scope::LibraryWrite), post(settings)),
        )
}

async fn settings(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    body: Body,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, Scope::LibraryWrite) {
        return refusal;
    }
    let id = match media_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let settings: MediaSettings = match object_body(body) {
        Ok(request) => request,
        Err(response) => return *response,
    };
    match shared.media.set_settings(&id, settings) {
        Ok(item) => {
            tracing::info!(by = caller.id, media = %id, ?settings, "set a media item's settings");
            let page = live_page(&shared, &id).await;
            let _ = shared
                .proxy
                .send_event(UserEvent::Rescale(id, settings.scaling, page));
            Json(item).into_response()
        }
        Err(error @ SettingsError::Unknown(_)) => {
            problem(ProblemCode::MediaNotFound, &error.to_string())
        }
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

async fn file(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Result<Path<String>, PathRejection>,
    body: Body,
) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, Scope::LibraryWrite) {
        return refusal;
    }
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
    if let Some(refusal) = unarmed_agent(&shared, &caller, Scope::LibraryWrite) {
        return refusal;
    }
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

/// Every place a playlist, layout or macro names media, with the id it names.
fn uses(shared: &Shared) -> Vec<(MediaId, MediaUse)> {
    let mut found = Vec::new();
    for playlist in shared.songs.playlists().playlists {
        for (at, cue) in playlist.items.iter().enumerate() {
            if let Cue::Media { media, .. } = cue {
                let at = count(at);
                found.push((
                    media.clone(),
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
            if let Command::Live(LiveCmd::ShowCue(show)) = command
                && let Cue::Media { media, .. } = &show.cue
            {
                let step = count(step);
                found.push((
                    media.clone(),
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
    let mut missing: BTreeMap<MediaId, Vec<MediaUse>> = BTreeMap::new();
    for (media, place) in uses(&shared) {
        if !held.contains(&media) {
            missing.entry(media).or_default().push(place);
        }
    }
    Json(MissingMediaList {
        missing: missing
            .into_iter()
            .map(|(media, uses)| MissingMedia { media, uses })
            .collect(),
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
    let places: Vec<MediaUse> = uses(&shared)
        .into_iter()
        .filter_map(|(media, place)| (media == from).then_some(place))
        .collect();
    if places.is_empty() {
        return problem(
            ProblemCode::MediaNotFound,
            &format!("nothing names {from}; see livepresenter media missing"),
        );
    }
    if slides.is_empty() {
        return problem(
            ProblemCode::InvalidRequest,
            &format!("{to} is sound, which plays as walk-in music rather than on a slide"),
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
                    if let Cue::Media { media, .. } = cue {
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
                    if let Command::Live(LiveCmd::ShowCue(show)) = command
                        && let Cue::Media { media, .. } = &mut show.cue
                    {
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
    if let Some(refusal) = unarmed_agent(&shared, &caller, Scope::LiveControl) {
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
async fn live_page(shared: &Shared, media: &MediaId) -> Option<Picture> {
    let state = ask(&shared.proxy, None, UserEvent::State).await.ok()?;
    let page = match &state.live {
        Live::Cue {
            slide: Slide::Page {
                media: live, page, ..
            },
            ..
        } if live == media => *page,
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
