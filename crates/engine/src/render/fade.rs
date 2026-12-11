//! A screen moving from the last slide to the next: the last is kept as a picture and drawn
//! over or beside the next until the transition's time is up.

use std::time::{Duration, Instant};

use livepresenter_api::screens::{MovingScreen, Transition, TransitionKind};

use super::Page;

/// The whole screen, in clip space.
pub(super) const FULL: [f32; 4] = [-1.0, 1.0, 1.0, -1.0];

pub(super) struct Fade {
    pub(super) screen: MovingScreen,
    pub(super) from: Page,
    started: Instant,
    transition: Transition,
    /// Whether `from` holds the message and prop too, as when one of them goes up or comes
    /// down, so the whole screen dissolves rather than only the slide under them.
    pub(super) whole: bool,
}

/// Where the last and next slides go at one moment of a transition.
pub(super) struct Step {
    pub(super) from: [f32; 4],
    pub(super) from_opacity: f32,
    pub(super) next: [f32; 4],
    pub(super) next_opacity: f32,
    /// The share of the screen's width, from its left edge, where the last no longer covers the
    /// next.
    pub(super) uncovered: f32,
}

impl Fade {
    pub(super) fn new(
        screen: MovingScreen,
        from: Page,
        started: Instant,
        transition: Transition,
        whole: bool,
    ) -> Self {
        Self {
            screen,
            from,
            started,
            transition,
            whole,
        }
    }

    /// How far along the transition is, above 0 and below 1; None once it is over.
    pub(super) fn progress(&self, now: Instant) -> Option<f32> {
        let length = Duration::from_millis(u64::from(self.transition.ms.get()));
        let gone = now.saturating_duration_since(self.started);
        (gone < length).then(|| gone.as_secs_f32() / length.as_secs_f32())
    }

    /// Whether this fade lerps both slides (premultiplied add) rather than source-over.
    pub(super) fn dissolves(&self) -> bool {
        self.transition.kind == TransitionKind::Dissolve
    }

    pub(super) fn step(&self, progress: f32) -> Step {
        match self.transition.kind {
            // Cut never builds a Fade (leaving() skips it); if one is asked for, show only the next.
            TransitionKind::Cut => Step {
                from: FULL,
                from_opacity: 0.0,
                next: FULL,
                next_opacity: 1.0,
                uncovered: 0.0,
            },
            // Crossfade both ways. The transition pass adds these premultiplied so the mix is
            // from*(1-p)+next*p (opaque slides stay bright; keyed words don't both sit at full).
            TransitionKind::Dissolve => Step {
                from: FULL,
                from_opacity: 1.0 - progress,
                next: FULL,
                next_opacity: progress,
                uncovered: 0.0,
            },
            TransitionKind::Push => {
                let shift = 2.0 * progress;
                Step {
                    from: [-1.0 - shift, 1.0, 1.0 - shift, -1.0],
                    from_opacity: 1.0,
                    next: [1.0 - shift, 1.0, 3.0 - shift, -1.0],
                    next_opacity: 1.0,
                    uncovered: 0.0,
                }
            }
            TransitionKind::FadeThroughBlack => Step {
                from: FULL,
                from_opacity: (1.0 - 2.0 * progress).max(0.0),
                next: FULL,
                next_opacity: (2.0 * progress - 1.0).max(0.0),
                uncovered: 0.0,
            },
            TransitionKind::Wipe => Step {
                from: FULL,
                from_opacity: 1.0,
                next: FULL,
                next_opacity: 1.0,
                uncovered: progress,
            },
        }
    }
}
