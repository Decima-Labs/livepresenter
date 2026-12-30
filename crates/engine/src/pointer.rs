//! Sends a pointer left on an output back to the main display. macOS lets only the app in front
//! hide the pointer, and the engine never is, so one that strayed there would stay over the words.

use std::time::{Duration, Instant};

use crate::displays::Listed;

/// Long enough to cross an output to a display beyond it.
const LEFT: Duration = Duration::from_secs(2);
/// How far a mouse nobody holds may drift, in points.
const DRIFT: f64 = 4.0;

#[derive(Debug, Default)]
pub struct Pointer {
    /// Where it stopped on an output, and when.
    stopped: Option<((f64, f64), Instant)>,
}

impl Pointer {
    /// Sends the pointer to the middle of the main display once it's left on one of `covered`, the
    /// displays an output fills. A made-up list has no pointer to move, so it's only logged.
    pub fn look(&mut self, covered: &[&str], listed: &[Listed]) {
        let on = listed.iter().find_map(|on| {
            covered
                .contains(&on.display.id.as_str())
                .then_some((on.pointer?, on))
        });
        let Some((at, on)) = on else {
            self.stopped = None;
            return;
        };
        let stopped = self
            .stopped
            .filter(|(was, _)| (at.0 - was.0).hypot(at.1 - was.1) < DRIFT);
        let (_, since) = *self.stopped.insert(stopped.unwrap_or((at, Instant::now())));
        if since.elapsed() < LEFT {
            return;
        }
        self.stopped = None;
        let Some(main) = listed.iter().find(|listed| listed.display.main) else {
            return;
        };
        tracing::info!(
            from = on.display.id,
            to = main.display.id,
            "the pointer left on an output is sent back"
        );
        #[cfg(target_os = "macos")]
        if let Some(monitor) = &main.monitor {
            mac::send_to(monitor);
        }
    }
}

#[cfg(target_os = "macos")]
pub use mac::on;

#[cfg(target_os = "macos")]
mod mac {
    use objc2_core_graphics::{CGDisplayBounds, CGError, CGEvent, CGWarpMouseCursorPosition};
    use winit::monitor::MonitorHandle;
    use winit::platform::macos::MonitorHandleExtMacOS;

    /// Where the pointer is, while it's on this monitor.
    pub fn on(monitor: &MonitorHandle) -> Option<(f64, f64)> {
        let event = CGEvent::new(None)?;
        let at = CGEvent::location(Some(&event));
        let bounds = CGDisplayBounds(monitor.native_id());
        let (x, y) = (at.x - bounds.origin.x, at.y - bounds.origin.y);
        ((0.0..bounds.size.width).contains(&x) && (0.0..bounds.size.height).contains(&y))
            .then_some((at.x, at.y))
    }

    pub fn send_to(monitor: &MonitorHandle) {
        let bounds = CGDisplayBounds(monitor.native_id());
        let mut to = bounds.origin;
        to.x += bounds.size.width / 2.0;
        to.y += bounds.size.height / 2.0;
        let sent = CGWarpMouseCursorPosition(to);
        if sent != CGError::Success {
            tracing::warn!(error = sent.0, "the pointer couldn't be sent back");
        }
    }
}
