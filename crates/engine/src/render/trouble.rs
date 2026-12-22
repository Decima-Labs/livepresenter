//! What the GPU refuses while the screens run, which wgpu would otherwise end the engine for on
//! the spot, and whether it's bad enough that only a fresh start helps.

use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

/// One bad frame can bring many errors at once, so those this soon after the first count as it, and
/// the screens are drawn again once it passes.
const BURST: Duration = Duration::from_secs(1);
/// An error this soon after the first says the GPU goes on refusing what the engine draws.
const SOON: Duration = Duration::from_mins(1);

#[derive(Debug, Default)]
pub(super) struct Trouble(Mutex<Met>);

#[derive(Debug, Default)]
struct Met {
    refused: Option<Instant>,
    /// When to draw the screens again after a frame the GPU refused.
    again: Option<Instant>,
    broken: Option<String>,
}

impl Trouble {
    pub(super) fn watch(device: &wgpu::Device) -> Arc<Self> {
        let trouble = Arc::<Self>::default();
        let refused = Arc::clone(&trouble);
        device.on_uncaptured_error(Arc::new(move |error| refused.refused(&error)));
        let lost = Arc::clone(&trouble);
        device.set_device_lost_callback(move |reason, message| {
            lost.lock().broken = Some(format!("the GPU went away: {reason:?} {message}"));
        });
        trouble
    }

    fn refused(&self, error: &wgpu::Error) {
        let mut met = self.lock();
        let since = met.refused.map(|first| first.elapsed());
        if since.is_some_and(|since| since < BURST) {
            return;
        }
        if since.is_some_and(|since| since < SOON) {
            met.broken = Some(format!("the GPU keeps refusing frames: {error}"));
            return;
        }
        tracing::error!(%error, "the GPU refused a frame, so the screens are drawn again");
        let now = Instant::now();
        (met.refused, met.again) = (Some(now), Some(now + BURST));
    }

    /// Why this GPU can't draw any more, once it can't.
    pub(super) fn broken(&self) -> Option<String> {
        self.lock().broken.clone()
    }

    /// Whether to draw the screens again now, and otherwise when.
    pub(super) fn again(&self, now: Instant) -> (bool, Option<Instant>) {
        let mut met = self.lock();
        let due = met.again.take_if(|at| now >= *at).is_some();
        (due, met.again)
    }

    fn lock(&self) -> MutexGuard<'_, Met> {
        self.0.lock().unwrap_or_else(PoisonError::into_inner)
    }
}
