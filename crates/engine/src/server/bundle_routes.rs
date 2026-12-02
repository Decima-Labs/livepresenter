//! A playlist's bundle, sent as it's written so a bundle of large videos is never held whole.

use std::sync::Arc;

use axum::Router;
use axum::body::{Body, Bytes};
use axum::extract::rejection::PathRejection;
use axum::extract::{Path, State};
use axum::http::header;
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use http_body_util::channel::Channel;
use livepresenter_api::{ProblemCode, Scope, routes};

use super::playlist_routes::playlist_id;
use super::{Access, Shared, guarded, problem};
use crate::bundles::{self, GatherError};

const CHUNKS_AHEAD: usize = 4;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::PLAYLIST_BUNDLE,
        guarded(Access::Scope(Scope::LibraryRead), get(export)),
    )
}

async fn export(State(shared): State<Shared>, id: Result<Path<String>, PathRejection>) -> Response {
    let id = match playlist_id(id.map(|Path(id)| id)) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    let library = shared.clone();
    let gathered = tokio::task::spawn_blocking(move || {
        bundles::gather(&library.songs, &library.themes, &library.media, &id)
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
        ],
        Body::new(body),
    )
        .into_response()
}
