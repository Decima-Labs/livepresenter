use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::dmx::DmxSettings;
use livepresenter_api::{ProblemCode, Scope, routes};

use super::touches::Touches;
use super::{Access, Shared, guarded, object_body, problem};
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::DMX,
        guarded(Access::Scope(Scope::LibraryRead), get(status)).merge(guarded(
            Access::Library(Touches::Body),
            axum::routing::put(set),
        )),
    )
}

async fn status(State(shared): State<Shared>) -> Json<DmxSettings> {
    Json(shared.dmx.get())
}

async fn set(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let settings = match object_body::<DmxSettings>(body) {
        Ok(settings) => settings,
        Err(response) => return *response,
    };
    if let Some(fault) = settings.fault() {
        return problem(ProblemCode::InvalidRequest, &fault);
    }
    match shared.dmx.set(settings) {
        Ok(kept) => {
            tracing::info!(by = caller.id, "changed the DMX output");
            Json(kept).into_response()
        }
        Err(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't save the DMX output");
            problem(ProblemCode::SettingsStoreFailed, "see the engine log")
        }
    }
}
