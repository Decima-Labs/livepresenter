//! The stage screen's routes: what it shows, as JSON or as a captured frame.

use axum::extract::rejection::{JsonRejection, QueryRejection};
use axum::extract::{Query, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::{Json, Router};
use livepresenter_api::library::{Cue, Slide, TimerId};
use livepresenter_api::screens::Languages;
use livepresenter_api::stage::{PerStage, StagePreview, StageQuery, StageScreen, StageView};
use livepresenter_api::{Live, Playback, ProblemCode, Scope, SlideText, routes};

use super::{Access, Shared, ask, guarded, object_body, problem};

/// How often the stage screen's view is looked at again while it's in a window, for its clock, timer
/// and video time left; a change to what is live has it looked at again at once.
const STAGE_LOOK: std::time::Duration = std::time::Duration::from_millis(500);
use crate::app::{Shot, UserEvent};

/// Previews are drawn one at a time on the thread that drives the screens, so a flood of them
/// can't hold up what goes live. Another is refused rather than queued.
static PREVIEWS: tokio::sync::Semaphore = tokio::sync::Semaphore::const_new(1);

type Asked = Result<Query<StageQuery>, QueryRejection>;
type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
/// The words to draw in place of the live ones: the slide's, the next slide's, then the slide's
/// with its chords.
type Words = (Option<SlideText>, Option<SlideText>, Option<SlideText>);

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    router
        .route(
            routes::STAGE,
            guarded(Access::Scope(Scope::LiveView), get(show)),
        )
        .route(
            routes::STAGE_FRAME,
            guarded(Access::Scope(Scope::LiveView), get(frame)),
        )
        .route(
            routes::STAGE_PREVIEW,
            guarded(Access::Scope(Scope::LiveView), post(preview)),
        )
}

async fn show(State(shared): State<Shared>, asked: Asked) -> Response {
    let (timer, screen) = match timer(asked) {
        Ok(asked) => asked,
        Err(response) => return *response,
    };
    match view(&shared, screen, timer, None).await {
        Ok(view) => Json(view).into_response(),
        Err(response) => response,
    }
}

async fn frame(State(shared): State<Shared>, asked: Asked) -> Response {
    let (timer, screen) = match timer(asked) {
        Ok(asked) => asked,
        Err(response) => return *response,
    };
    match view(&shared, screen, timer, None).await {
        Ok(view) => super::frame(&shared, Shot::Stage(Box::new(view))).await,
        Err(response) => response,
    }
}

async fn preview(State(shared): State<Shared>, body: Body) -> Response {
    let preview = match object_body::<StagePreview>(body) {
        Ok(preview) => preview,
        Err(response) => return *response,
    };
    let Ok(_turn) = PREVIEWS.try_acquire() else {
        return problem(
            ProblemCode::PreviewBusy,
            "one stage preview is drawn at a time; try again once the other finishes",
        );
    };
    let words = (preview.current, preview.next, preview.chords);
    match view(&shared, StageScreen::Stage, preview.timer, Some(words)).await {
        Ok(view) => super::frame(&shared, Shot::Stage(Box::new(view))).await,
        Err(response) => response,
    }
}

/// The timer and stage screen asked for, the first stage screen when none is named.
fn timer(asked: Asked) -> Result<(Option<TimerId>, StageScreen), Box<Response>> {
    let Ok(Query(StageQuery { timer, screen })) = asked else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "name the timer with ?timer=, a timer id (see livepresenter timer list), and the screen with ?screen=, stage or stage_two",
        )));
    };
    Ok((timer, screen.unwrap_or_default()))
}

/// What stage screen `screen` shows now, with `instead` in place of the live slide's when given.
pub(super) async fn view(
    shared: &Shared,
    screen: StageScreen,
    timer: Option<TimerId>,
    instead: Option<Words>,
) -> Result<StageView, Response> {
    if let Some(id) = &timer
        && shared.timers.find(id).is_none()
    {
        return Err(problem(
            ProblemCode::TimerNotFound,
            &format!("no timer is called {id}; see livepresenter timer list"),
        ));
    }
    let state = ask(&shared.proxy, None, UserEvent::State).await?;
    let notes = match (&instead, &state.live) {
        (
            None,
            Live::Cue {
                slide: Slide::Page { notes, .. } | Slide::Text { notes, .. },
                ..
            },
        ) => notes.clone(),
        _ => None,
    };
    let languages = state.screens.look.stage_languages;
    let (current, next, chords) = match (instead, &state.live) {
        (Some(given), _) => given,
        (None, Live::Text { text, .. }) => (Some(text.clone()), None, None),
        (
            None,
            Live::Cue {
                cue, index, slide, ..
            },
        ) => {
            let next =
                super::next_within(shared, cue, *index).and_then(|slide| words(&slide, languages));
            let chords = match slide {
                Slide::Text {
                    translation: Some(_),
                    ..
                } if languages == Languages::Second => None,
                Slide::Text { chords, .. } => chords.clone(),
                Slide::Page { .. }
                | Slide::Video { .. }
                | Slide::Input { .. }
                | Slide::Layout { .. } => None,
            };
            (words(slide, languages), next, chords)
        }
        (None, Live::Nothing) => (None, None, None),
    };
    let layout = state
        .screens
        .stage_layout_of(screen)
        .and_then(|id| shared.stage_layouts.find(id));
    let timer = timer.or_else(|| layout.as_ref().and_then(|layout| layout.timer.clone()));
    let timers = state.timers.clone();
    let timer = timers
        .iter()
        .find(|reading| timer.as_ref().is_none_or(|id| *id == reading.timer))
        .cloned();
    let clock = jiff::ZonedDateTime::now().strftime("%-I:%M %p").to_string();
    let up_next = up_next(shared, &state.live);
    let video_left = video_left(shared, &state.live, state.video.as_ref());
    let group = group_name(shared, &state.live);
    let slides_left = slides_left(shared, &state.live);
    let (pco_timer, pco_seconds) = pco_timer(shared, &state.live);
    Ok(StageView {
        current,
        next,
        chords,
        timer,
        clock,
        shows: state.screens.look.stage,
        note: state.screens.note,
        notes,
        up_next,
        video_left,
        group,
        slides_left,
        timers,
        pco_timer,
        pco_seconds,
        boxes: layout.map(|layout| layout.boxes),
    })
}

fn group_name(shared: &Shared, live: &Live) -> Option<String> {
    let Live::Cue { cue, index, .. } = live else {
        return None;
    };
    match cue {
        Cue::Song {
            song, arrangement, ..
        } => shared
            .songs
            .section_at(song, arrangement.as_ref(), *index)
            .map(|section| {
                let mut name = section.as_str().replace('-', " ");
                if let Some(first) = name.get_mut(..1) {
                    first.make_ascii_uppercase();
                }
                name
            }),
        Cue::Scripture { passage, .. } => Some(crate::bibles::write_passage(passage)),
        Cue::Media { .. }
        | Cue::Layout { .. }
        | Cue::Input { .. }
        | Cue::Timer { .. }
        | Cue::Placeholder { .. }
        | Cue::Header { .. } => None,
    }
}

fn slides_left(shared: &Shared, live: &Live) -> Option<u32> {
    let Live::Cue { cue, index, .. } = live else {
        return None;
    };
    let count = u32::try_from(super::cue_slides(shared, cue).ok()?.len()).ok()?;
    Some(count.saturating_sub(index.saturating_add(1)))
}

fn pco_timer(shared: &Shared, live: &Live) -> (Option<String>, Option<i64>) {
    let Live::Cue {
        from: Some(from), ..
    } = live
    else {
        return (None, None);
    };
    let Some(ends) = shared
        .planning_center
        .link_of(&from.playlist)
        .and_then(|linked| linked.ends)
    else {
        return (None, None);
    };
    let Ok(ends) = ends.parse::<jiff::Timestamp>() else {
        return (None, None);
    };
    let seconds = ends.as_second() - jiff::Timestamp::now().as_second();
    (
        Some(livepresenter_api::timers::clock_text(seconds)),
        Some(seconds),
    )
}

/// The name of the playlist's item after the live one, stepping over headers.
fn up_next(shared: &Shared, live: &Live) -> Option<String> {
    let Live::Cue {
        cue,
        from: Some(from),
        ..
    } = live
    else {
        return None;
    };
    let place = super::placed(shared, (**from).clone(), cue)?;
    let items = shared.songs.playlist(&place.playlist)?.items;
    let at = super::shown_after(&items, place.at, super::Step::Next)?;
    let item = items.get(usize::try_from(at).ok()?)?;
    Some(super::remote_routes::titled(shared, item))
}

/// How long the live video has left, as 1:05 or 1:02:05, rounded up to the second.
fn video_left(shared: &Shared, live: &Live, playback: Option<&Playback>) -> Option<String> {
    let (
        Live::Cue {
            cue: Cue::Media { media, .. },
            ..
        },
        Some(playback),
    ) = (live, playback)
    else {
        return None;
    };
    let length = shared
        .media
        .list()
        .media
        .into_iter()
        .find(|found| found.id == *media)?
        .duration_ms?;
    let seconds = length.saturating_sub(playback.position_ms).div_ceil(1000);
    let (hours, minutes, seconds) = (seconds / 3600, seconds / 60 % 60, seconds % 60);
    Some(if hours > 0 {
        format!("{hours}:{minutes:02}:{seconds:02}")
    } else {
        format!("{minutes}:{seconds:02}")
    })
}

/// The slide's words as the stage shows them in `languages`: a second column or a translation
/// follows the words after a blank line.
fn words(slide: &Slide, languages: Languages) -> Option<SlideText> {
    let joined = |text: &SlideText, after: &SlideText| {
        SlideText::try_from(format!("{}\n\n{}", text.as_str(), after.as_str()))
            .ok()
            .or_else(|| Some(text.clone()))
    };
    match slide {
        Slide::Text {
            text,
            beside: Some(beside),
            ..
        } => joined(text, beside),
        Slide::Text {
            translation: Some(second),
            ..
        } if languages == Languages::Second => Some(second.clone()),
        Slide::Text {
            text,
            translation: Some(second),
            ..
        } if languages == Languages::Both => joined(text, second),
        Slide::Text { text, .. } => Some(text.clone()),
        Slide::Page { .. } | Slide::Video { .. } | Slide::Input { .. } | Slide::Layout { .. } => {
            None
        }
    }
}

/// Sends each stage screen's view to be drawn each time it changes, while it's in a window.
pub(super) async fn every_view(shared: Shared) {
    let mut tick = tokio::time::interval(STAGE_LOOK);
    tick.set_missed_tick_behavior(tokio::time::MissedTickBehavior::Skip);
    let mut sent: PerStage<Option<StageView>> = PerStage::default();
    loop {
        tokio::select! {
            _ = tick.tick() => {}
            () = shared.staging.changed.notified() => {}
        }
        for screen in StageScreen::ALL {
            if !shared
                .staging
                .up
                .of(screen)
                .load(std::sync::atomic::Ordering::Relaxed)
            {
                *sent.of_mut(screen) = None;
                continue;
            }
            let Ok(view) = view(&shared, screen, None, None).await else {
                continue;
            };
            if sent.of(screen).as_ref() != Some(&view) {
                if shared
                    .proxy
                    .send_event(UserEvent::StageView(screen, Box::new(view.clone())))
                    .is_err()
                {
                    return;
                }
                *sent.of_mut(screen) = Some(view);
            }
        }
    }
}
