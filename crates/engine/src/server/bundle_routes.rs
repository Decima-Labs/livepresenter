//! A playlist's bundle, sent as it's written so a bundle of large videos is never held whole, and
//! taken in as a file staged beside the media library before any of it is added.

use std::collections::BTreeSet;
use std::sync::Arc;

use axum::Extension;
use axum::Json;
use axum::Router;
use axum::body::{Body, Bytes};
use axum::extract::rejection::PathRejection;
use axum::extract::{Path, State};
use axum::http::{HeaderName, header};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use http_body_util::channel::Channel;
use livepresenter_api::bundles::{LEFT_OUT_HEADER, LeftOut, LeftOutKind};
use livepresenter_api::library::Label;
use livepresenter_api::{ProblemCode, Scope, routes};

use super::playlist_routes::playlist_id;
use super::touches::{Item, Touches, goes_on, refusal};
use super::{
    Access, CHUNKS_AHEAD, Caller, Shared, UPLOAD_WITHIN, UPLOADS_AT_ONCE, guarded, import_refused,
    problem, receive,
};
use crate::bundles::{self, GatherError, ImportError};
use crate::uses::Uses;

pub(super) fn routes() -> Router<Shared> {
    Router::new()
        .route(
            routes::PLAYLIST_BUNDLE,
            guarded(Access::Scope(Scope::LibraryRead), get(export)),
        )
        .route(
            routes::BUNDLES,
            guarded(Access::Library(Touches::Body), post(import)),
        )
}

/// The timers, layouts, macros and imported Bibles in `uses`, which stay on the Mac that made them.
pub(super) fn left_out(shared: &Shared, uses: &Uses) -> Vec<LeftOut> {
    let item = |kind, id: String, name: Option<Label>| LeftOut {
        kind,
        here: name.is_some(),
        name: name.map_or(id, String::from),
    };
    let timers = uses.timers.iter().map(|id| {
        let found = shared.timers.find(id).map(|timer| timer.name);
        item(LeftOutKind::Timer, id.to_string(), found)
    });
    let layouts = uses.layouts.iter().map(|id| {
        let found = shared.layouts.find(id).map(|layout| layout.name);
        item(LeftOutKind::Layout, id.to_string(), found)
    });
    let macros = uses.macros.iter().map(|id| {
        let found = shared.macros.find(id).map(|stored| stored.name);
        item(LeftOutKind::Macro, id.to_string(), found)
    });
    let held = shared.bibles.list().bibles;
    let imported = uses
        .bibles
        .iter()
        .filter(|id| !shared.bibles.is_bundled(id));
    let bibles = imported.map(|id| {
        let found = held.iter().find(|bible| bible.id == *id);
        let found = found.map(|bible| bible.name.clone());
        item(LeftOutKind::Bible, id.to_string(), found)
    });
    timers.chain(layouts).chain(macros).chain(bibles).collect()
}

async fn export(State(shared): State<Shared>, id: Result<Path<String>, PathRejection>) -> Response {
    let id = match playlist_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let library = shared.clone();
    let gathered = tokio::task::spawn_blocking(move || {
        let (songs, themes) = (&library.songs, &library.themes);
        bundles::gather(songs, themes, &library.layouts, &library.media, &id)
    })
    .await;
    let parts = match gathered {
        Ok(Ok(parts)) => Arc::new(parts),
        Ok(Err(error @ GatherError::NotFound(_))) => {
            return problem(ProblemCode::PlaylistNotFound, &error.to_string());
        }
        Ok(Err(error @ GatherError::Incomplete(_))) => {
            return problem(ProblemCode::BundleIncomplete, &error.to_string());
        }
        Ok(Err(error @ GatherError::TooLarge(_))) => {
            return problem(ProblemCode::BundleTooLarge, &error.to_string());
        }
        Ok(Err(GatherError::Failed(error))) => {
            tracing::error!(error = format!("{error:#}"), "couldn't gather a bundle");
            return problem(ProblemCode::MediaStoreFailed, "see the engine log");
        }
        Err(error) => {
            tracing::error!(error = %error, "gathering a bundle stopped");
            return problem(ProblemCode::MediaStoreFailed, "see the engine log");
        }
    };
    let size = parts.size();
    let left_out = serde_json::to_string(&left_out(&shared, &parts.uses)).unwrap_or_default();
    let (mut sender, body) = Channel::<Bytes, std::io::Error>::new(CHUNKS_AHEAD);
    let handle = tokio::runtime::Handle::current();
    tokio::task::spawn_blocking(move || {
        let written = parts.write(|chunk| {
            handle
                .block_on(sender.send_data(Bytes::from(chunk)))
                .map_err(|_| anyhow::anyhow!("the bundle's reader went away"))
        });
        if let Err(error) = written {
            tracing::warn!(
                error = format!("{error:#}"),
                "a bundle stopped before its end"
            );
            sender.abort(std::io::Error::other(format!("{error:#}")));
        }
    });
    (
        [
            (header::CONTENT_TYPE, "application/zip".to_owned()),
            (header::CONTENT_LENGTH, size.to_string()),
            (HeaderName::from_static(LEFT_OUT_HEADER), left_out),
        ],
        Body::new(body),
    )
        .into_response()
}

async fn import(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let Ok(arriving) = Arc::clone(&shared.uploads).try_acquire_owned() else {
        return problem(
            ProblemCode::MediaBusy,
            &format!("{UPLOADS_AT_ONCE} files are already arriving; try again once one finishes"),
        );
    };
    let mut staging = match shared.media.stage() {
        Ok(staging) => staging,
        Err(error) => return import_refused(error),
    };
    match tokio::time::timeout(UPLOAD_WITHIN, receive(body, &mut staging.file)).await {
        Ok(Ok(())) => {}
        Ok(Err(response)) => return *response,
        Err(_) => {
            return problem(
                ProblemCode::InvalidRequest,
                "the bundle didn't arrive within 10 minutes",
            );
        }
    }
    let Ok(alone) = Arc::clone(&shared.importing)
        .acquire_many_owned(super::imports_at_once())
        .await
    else {
        return problem(ProblemCode::MediaStoreFailed, "the engine is stopping");
    };
    let (library, by) = (shared.clone(), caller.clone());
    let handle = tokio::runtime::Handle::current();
    let imported = tokio::task::spawn_blocking(move || {
        let _held = (alone, arriving);
        bundles::import(
            &staging.path(),
            &library.songs,
            &library.themes,
            &library.layouts,
            &library.media,
            |playlist, uses, lacked, songs| {
                let id = &playlist.id;
                let goes = playlist.items.iter().any(goes_on);
                let items = [Item::Playlist(id.clone())]
                    .into_iter()
                    .chain(goes.then(|| Item::LivePlaylist(id.clone())))
                    .chain(lacked.songs.into_iter().map(Item::Song))
                    .chain(lacked.themes.into_iter().map(Item::Theme))
                    .chain(lacked.layouts.into_iter().map(Item::Layout))
                    .chain(lacked.media.into_iter().map(Item::Media));
                super::macro_routes::unpointable(&library, &by, &uses.macros, &BTreeSet::new())
                    .or_else(|| {
                        songs.iter().find_map(|song| {
                            song.timeline.as_ref()?.cues.iter().find_map(|cue| {
                                cue.action
                                    .as_ref()
                                    .and_then(|command| {
                                        super::timeline_action_forbidden(&library, &by, command)
                                    })
                            })
                        })
                    })
                    .or_else(|| handle.block_on(refusal(&library, &by, items)))
                    .map_or(Ok(()), |response| Err(Box::new(response)))
            },
        )
    })
    .await;
    match imported {
        Ok(Ok((mut imported, uses))) => {
            imported.lacks = left_out(&shared, &uses);
            imported.lacks.retain(|item| !item.here);
            tracing::info!(by = caller.id, playlist = %imported.playlist.id, "imported a bundle");
            Json(imported).into_response()
        }
        Ok(Err(error @ ImportError::Invalid(_))) => {
            problem(ProblemCode::BundleInvalid, &error.to_string())
        }
        Ok(Err(error @ ImportError::PlaylistExists(_))) => {
            problem(ProblemCode::PlaylistExists, &error.to_string())
        }
        Ok(Err(ImportError::Media(error))) => import_refused(error),
        Ok(Err(ImportError::Refused(response))) => *response,
        Ok(Err(ImportError::Failed(error))) => {
            tracing::error!(error = format!("{error:#}"), "couldn't import a bundle");
            problem(ProblemCode::MediaStoreFailed, "see the engine log")
        }
        Err(error) => {
            tracing::error!(error = %error, "importing a bundle stopped");
            problem(ProblemCode::MediaStoreFailed, "see the engine log")
        }
    }
}
