use livepresenter_api::builds::{self, SetBuild};
use livepresenter_api::layouts::Items;
use livepresenter_api::library::Slide;
use livepresenter_api::{Live, State};

use crate::server::Shared;

pub fn items_of(shared: &Shared, live: &Live) -> Option<Items> {
    match live {
        Live::Nothing => None,
        Live::Text { theme, layout, .. } => layout
            .as_ref()
            .and_then(|id| shared.layouts.find(id).map(|layout| layout.items))
            .or_else(|| {
                shared
                    .themes
                    .find(theme)
                    .and_then(|theme| theme.items.clone())
            }),
        Live::Cue { slide, .. } => match slide {
            Slide::Text { theme, items, .. } => items.clone().or_else(|| {
                shared
                    .themes
                    .find(theme)
                    .and_then(|theme| theme.items.clone())
            }),
            Slide::Layout { layout } => shared.layouts.find(layout).map(|layout| layout.items),
            Slide::Page { .. } | Slide::Video { .. } | Slide::Input { .. } => None,
        },
    }
}

pub fn last_of(shared: &Shared, live: &Live) -> u16 {
    items_of(shared, live).map_or(0, |items| builds::last_step(&items))
}

pub fn last_of_slide(shared: &Shared, cue: &livepresenter_api::library::Cue, index: u32) -> u16 {
    let Ok(slides) = crate::server::cue_slides(shared, cue) else {
        return 0;
    };
    let Some(slide) = usize::try_from(index).ok().and_then(|at| slides.get(at)) else {
        return 0;
    };
    last_of(
        shared,
        &Live::Cue {
            cue: cue.clone(),
            index,
            slide: slide.clone(),
            from: None,
        },
    )
}

pub fn next_step(state: &State, items: Option<&Items>) -> Option<u16> {
    let items = items?;
    if !builds::has_builds(items) {
        return None;
    }
    let last = builds::last_step(items);
    (state.build < last).then_some(state.build.saturating_add(1))
}

pub fn back_step(state: &State, items: Option<&Items>) -> Option<u16> {
    let items = items?;
    if !builds::has_builds(items) || state.build == 0 {
        return None;
    }
    Some(state.build.saturating_sub(1))
}

pub fn set(step: u16) -> livepresenter_api::LiveCmd {
    livepresenter_api::LiveCmd::SetBuild(SetBuild { step })
}
