//! The operator's settings' routes.

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::lower_thirds::PEOPLE_MAX;
use livepresenter_api::settings::Settings;
use livepresenter_api::{ProblemCode, Scope, routes};

use super::{Access, Shared, guarded, object_body, problem};
use crate::app::UserEvent;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::SETTINGS,
        guarded(Access::Scope(Scope::LibraryRead), get(show)).merge(guarded(
            Access::Scope(Scope::LibraryWrite),
            axum::routing::put(set),
        )),
    )
}

async fn show(State(shared): State<Shared>) -> Json<Settings> {
    Json(shared.settings.get())
}

async fn set(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let settings = match object_body::<Settings>(body) {
        Ok(settings) => settings,
        Err(response) => return *response,
    };
    if settings.people.len() > PEOPLE_MAX {
        return problem(
            ProblemCode::InvalidRequest,
            &format!("the quick list keeps at most {PEOPLE_MAX} people"),
        );
    }
    if let Some(theme) = [
        &settings.stream_theme,
        &settings.song_theme,
        &settings.lower_third_theme,
    ]
    .into_iter()
    .flatten()
    .find(|theme| shared.themes.find(theme).is_none())
    {
        return problem(
            ProblemCode::ThemeNotFound,
            &format!(
                "no theme is called {}; see livepresenter theme list",
                theme.as_str()
            ),
        );
    }
    if let Some(logo) = &settings.logo
        && !shared.media.holds(logo)
    {
        return problem(
            ProblemCode::MediaNotFound,
            &format!("{logo} isn't in the media library; see livepresenter media list"),
        );
    }
    match shared.settings.set(settings) {
        Ok(settings) => {
            tracing::info!(by = caller.id, ?settings, "changed the settings");
            send_stream_theme(&shared);
            Json(settings).into_response()
        }
        Err(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't save the settings");
            problem(ProblemCode::SettingsStoreFailed, "see the engine log")
        }
    }
}

/// Tells the screens the chosen stream theme, as it is stored now.
pub(super) fn send_stream_theme(shared: &Shared) {
    let theme = shared
        .settings
        .get()
        .stream_theme
        .and_then(|theme| shared.themes.find(&theme))
        .map(Box::new);
    let _ = shared.proxy.send_event(UserEvent::StreamTheme(theme));
}
