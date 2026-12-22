//! The operator's settings' routes.

use axum::extract::rejection::JsonRejection;
use axum::extract::{Extension, State};
use axum::response::{IntoResponse, Response};
use axum::routing::get;
use axum::{Json, Router};
use livepresenter_api::lower_thirds::PEOPLE_MAX;
use livepresenter_api::screens::{OutputName, Wall};
use livepresenter_api::settings::{Settings, clear_groups_fault};
use livepresenter_api::{ArmedScope, ProblemCode, Scope, routes};

use super::touches::{InUse, Item, Touches};
use super::{
    Access, Shared, guarded, json_refused, merged, object_body, problem, trusted, unarmed_agent,
};
use crate::app::UserEvent;
use crate::home::unsaved;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(
        routes::SETTINGS,
        guarded(Access::Scope(Scope::LibraryRead), get(show)).merge(guarded(
            Access::Library(Touches::Body),
            axum::routing::put(set).patch(change),
        )),
    )
}

async fn show(State(shared): State<Shared>) -> Json<Settings> {
    Json(shared.settings.get())
}

/// Replaces every setting, as the operator app does with the ones it read.
async fn set(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match object_body::<Settings>(body) {
        Ok(settings) => keep(&shared, &caller, |_| Ok(settings)).await,
        Err(response) => *response,
    }
}

/// Changes the settings the body names and keeps the rest.
async fn change(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match object_body(body) {
        Ok(change) => keep(&shared, &caller, |kept| merged(kept, change)).await,
        Err(response) => *response,
    }
}

async fn keep(
    shared: &Shared,
    caller: &Caller,
    next: impl FnOnce(&Settings) -> Result<Settings, serde_json::Error>,
) -> Response {
    let used = if trusted(shared, caller, ArmedScope::LiveControl) {
        None
    } else {
        match InUse::now(shared).await {
            Ok(used) => Some(used),
            Err(response) => return response,
        }
    };
    let mut outputs_changed = false;
    let saved = shared.settings.change(|kept| {
        let settings = next(kept).map_err(|error| Box::new(json_refused(&error)))?;
        if let Some(refusal) = beyond(shared, caller, used.as_ref(), (kept, &settings))
            .or_else(|| fault(shared, kept, &settings))
        {
            return Err(Box::new(refusal));
        }
        outputs_changed = kept.outputs != settings.outputs;
        Ok(settings)
    });
    match saved {
        Ok(Ok(settings)) => {
            tracing::info!(by = caller.id, ?settings, "changed the settings");
            // This also puts up an edit to the theme the stream already uses.
            if trusted(shared, caller, ArmedScope::LiveControl) {
                send_stream_theme(shared);
            }
            if outputs_changed {
                send_outputs(shared).await;
            }
            Json(settings).into_response()
        }
        Ok(Err(error)) => {
            tracing::error!(error = format!("{error:#}"), "couldn't save the settings");
            problem(ProblemCode::SettingsStoreFailed, unsaved(&error))
        }
        Err(refusal) => *refusal,
    }
}

/// Refuses an agent the settings that change the live screens, unless it may run them now.
fn beyond(
    shared: &Shared,
    caller: &Caller,
    used: Option<&InUse<'_>>,
    (kept, next): (&Settings, &Settings),
) -> Option<Response> {
    let song_theme = (kept.song_theme != next.song_theme).then_some(Item::SongTheme);
    let lower_third =
        (kept.lower_third_theme != next.lower_third_theme).then_some(Item::LowerThirdTheme);
    [
        (kept.outputs != next.outputs, ArmedScope::OutputsAdmin),
        // Next finds the logo that is up by this setting, and the logo button shows what it names.
        (kept.logo != next.logo, ArmedScope::LiveControl),
        (
            kept.stream_theme != next.stream_theme,
            ArmedScope::LiveControl,
        ),
    ]
    .into_iter()
    .filter_map(|(changes, scope)| changes.then_some(scope))
    .find_map(|scope| unarmed_agent(shared, caller, scope))
    .or_else(|| {
        let mut themes = song_theme.iter().chain(&lower_third);
        themes.find_map(|item| used?.refuses(caller, item))
    })
}

/// Why the settings can't be kept, if they can't. A theme or picture deleted since it was chosen
/// stands in the way only of choosing it again, never of another change.
fn fault(shared: &Shared, kept: &Settings, settings: &Settings) -> Option<Response> {
    if settings.people.len() > PEOPLE_MAX {
        return Some(problem(
            ProblemCode::InvalidRequest,
            &format!("the quick list keeps at most {PEOPLE_MAX} people"),
        ));
    }
    if let Some(fault) = clear_groups_fault(&settings.clear_groups) {
        return Some(problem(ProblemCode::InvalidRequest, &fault));
    }
    if let Some(theme) = [
        (&kept.stream_theme, &settings.stream_theme),
        (&kept.song_theme, &settings.song_theme),
        (&kept.lower_third_theme, &settings.lower_third_theme),
    ]
    .into_iter()
    .filter_map(|(kept, next)| next.as_ref().filter(|_| kept != next))
    .find(|theme| shared.themes.find(theme).is_none())
    {
        return Some(problem(
            ProblemCode::ThemeNotFound,
            &format!(
                "no theme is called {}; see livepresenter theme list",
                theme.as_str()
            ),
        ));
    }
    if let Some(logo) = &settings.logo
        && kept.logo != settings.logo
        && !shared.media.holds(logo)
    {
        return Some(problem(
            ProblemCode::MediaNotFound,
            &format!("{logo} isn't in the media library; see livepresenter media list"),
        ));
    }
    if let Some(fault) = OutputName::ALL
        .into_iter()
        .find_map(|output| settings.outputs.of(output).fault())
    {
        return Some(problem(ProblemCode::InvalidRequest, &fault));
    }
    if let Some(media) = OutputName::ALL
        .into_iter()
        .filter(|output| kept.outputs.of(*output).wall != settings.outputs.of(*output).wall)
        .filter_map(|output| match &settings.outputs.of(output).wall {
            Some(Wall::Media { media }) => Some(media),
            _ => None,
        })
        .find(|media| !shared.media.holds(media))
    {
        return Some(problem(
            ProblemCode::MediaNotFound,
            &format!("{media} isn't in the media library; see livepresenter media list"),
        ));
    }
    None
}

/// Tells the screens where each output's picture sits and its back wall, as stored now.
pub(super) async fn send_outputs(shared: &Shared) {
    let outputs = shared.settings.get().outputs;
    let media = std::sync::Arc::clone(&shared.media);
    let kept = outputs.clone();
    let fits = tokio::task::spawn_blocking(move || {
        let outputs = kept;
        OutputName::ALL.map(|output| {
            let fit = outputs.of(output).clone();
            let wall = match &fit.wall {
                Some(Wall::Media { media: id }) => media
                    .backdrop(id)
                    .inspect_err(|error| {
                        tracing::warn!(error = format!("{error:#}"), "couldn't read a back wall");
                    })
                    .ok(),
                _ => None,
            };
            (output, fit, wall)
        })
    })
    .await;
    match fits {
        Ok(fits) => {
            let _ = shared.proxy.send_event(UserEvent::Outputs(Box::new(fits)));
        }
        Err(error) => tracing::warn!(%error, "couldn't read the back walls"),
    }
    for output in OutputName::ALL {
        let player = shared.walls.player(output);
        match &outputs.of(output).wall {
            Some(Wall::Media { media }) if shared.media.is_video(media) => {
                if player.behind(media) {
                    continue;
                }
                let start = super::starter(shared, media, false);
                let walls = std::sync::Arc::clone(&shared.walls);
                let media = media.clone();
                let started = tokio::task::spawn_blocking(move || {
                    walls.player(output).play_backdrop(&media, start)
                })
                .await;
                if !matches!(started, Ok(Ok(_))) {
                    tracing::warn!(
                        ?output,
                        "the back wall's video didn't start; it shows its still"
                    );
                }
            }
            _ => player.stop(),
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
