//! Identify: each output shows its own name for a few seconds, so the booth can tell which
//! screen, DeckLink output and NDI sender is which.

use std::sync::atomic::{AtomicU64, Ordering};
use std::time::Duration;

use axum::extract::{Extension, State};
use axum::http::StatusCode;
use axum::response::{IntoResponse, Response};
use axum::routing::post;
use axum::{Json, Router};
use livepresenter_api::screens::{IDENTIFY_MS, Identified};
use livepresenter_api::{ArmedScope, Scope, routes};

use super::{Access, Shared, ask, guarded, unarmed_agent};
use crate::app::{Names, UserEvent};
use crate::tokens::Caller;

/// Each identify's number, so the end of an earlier one doesn't take down a later one's names.
static IDENTIFIES: AtomicU64 = AtomicU64::new(0);

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::SCREENS_IDENTIFY,
        guarded(Access::Scope(Scope::LiveControl), post(identify)),
    )
}

async fn identify(State(shared): State<Shared>, Extension(caller): Extension<Caller>) -> Response {
    if let Some(refusal) = unarmed_agent(&shared, &caller, ArmedScope::LiveControl) {
        return refusal;
    }
    let mut names = Names::default();
    if let Ok(status) = shared.decklink.status().await
        && (status.audience.is_some() || status.overlay.is_some())
    {
        let report = shared.decklink.report().await;
        let display_name = |id: String| {
            report
                .cards
                .iter()
                .flat_map(|card| &card.outputs)
                .find(|output| output.persistent_id == id)
                .map_or(id, |output| output.display_name.clone())
        };
        names.decklink_audience = status.audience.map(|chosen| display_name(chosen.output));
        names.decklink_overlay = status.overlay.map(|chosen| display_name(chosen.output));
    }
    names.ndi = shared
        .ndi
        .status()
        .senders
        .into_iter()
        .map(|sender| (sender.feed, sender.name))
        .collect();
    let outputs = names.all();
    let number = IDENTIFIES.fetch_add(1, Ordering::AcqRel) + 1;
    if let Err(response) = ask(&shared.proxy, None, |reply| {
        UserEvent::Identify(Some(names), number, reply)
    })
    .await
    {
        return response;
    }
    tracing::info!(by = caller.id, "the outputs show their names");
    let proxy = shared.proxy.clone();
    tokio::spawn(async move {
        tokio::time::sleep(Duration::from_millis(IDENTIFY_MS)).await;
        let (reply, _) = tokio::sync::oneshot::channel();
        let _ = proxy.send_event(UserEvent::Identify(None, number, reply));
    });
    let until = u64::try_from(jiff::Timestamp::now().as_millisecond())
        .unwrap_or(0)
        .saturating_add(IDENTIFY_MS);
    (StatusCode::ACCEPTED, Json(Identified { until, outputs })).into_response()
}
