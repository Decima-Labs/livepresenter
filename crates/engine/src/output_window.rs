//! Puts an output's window where its plan says. Filling a display is a borderless window over all
//! of it rather than macOS's own full screen, which animates into a Space of its own, can be left
//! with a click on the display, and with separate Spaces off blacks out the operator's display.

use winit::dpi::{LogicalSize, PhysicalPosition};
use winit::monitor::MonitorHandle;
use winit::window::{Fullscreen, Window};

use crate::displays::{Listed, Plan};

pub const SIZE: LogicalSize<f64> = LogicalSize::new(1280.0, 720.0);

/// Puts a window where `plan` says: hidden, in a window macOS places, or on a display. A display
/// with no monitor to put it on, as in a made-up list, hides it.
pub fn put(window: &Window, plan: &Plan, listed: &[Listed]) {
    let (monitor, main, full_screen) = match (plan, on(plan, listed)) {
        (Plan::On { full_screen, .. }, Some((monitor, main))) => (monitor, main, *full_screen),
        (Plan::Window, _) => {
            window.set_fullscreen(None);
            if cover::undo(window)
                && let Some(main) = listed.iter().find(|listed| listed.display.main)
                && let Some(main) = &main.monitor
            {
                place_on(window, main);
            }
            window.set_visible(true);
            return;
        }
        (Plan::Hidden | Plan::On { .. }, _) => {
            window.set_fullscreen(None);
            window.set_visible(false);
            return;
        }
    };
    if full_screen && !main {
        cover::fill(window, monitor);
        return;
    }
    cover::undo(window);
    if full_screen {
        window.set_visible(true);
        // The operator has to be able to swipe away from an output over their own controls.
        window.set_fullscreen(Some(Fullscreen::Borderless(Some(monitor.clone()))));
    } else {
        window.set_fullscreen(None);
        place_on(window, monitor);
        window.set_visible(true);
    }
}

/// Puts back a window that isn't where `plan` last put it, as when macOS moves it to another
/// display while they change, or it was still leaving full screen.
pub fn settle(window: &Window, plan: &Plan, listed: &[Listed]) {
    match (plan, on(plan, listed)) {
        (Plan::Window, _) => {}
        (Plan::On { full_screen, .. }, Some((monitor, main))) => {
            if *full_screen && (!main || cover::up(window)) && !cover::fills(window, monitor) {
                tracing::info!(
                    title = window.title(),
                    "an output is put back over its display"
                );
                cover::fill(window, monitor);
            }
        }
        (Plan::Hidden | Plan::On { .. }, _) => {
            if window.is_visible() == Some(true) {
                window.set_visible(false);
            }
        }
    }
}

/// The display `plan` fills, once the window covers it, unless it's the operator's own. A made-up
/// list has no window to cover one with, so there the plan is enough.
pub fn covers<'a>(window: Option<&Window>, plan: &Plan, listed: &'a [Listed]) -> Option<&'a str> {
    let Plan::On {
        display: id,
        full_screen: true,
    } = plan
    else {
        return None;
    };
    let on = listed.iter().find(|listed| listed.display.id == *id)?;
    let covered = match (&on.monitor, window) {
        (None, _) => true,
        (Some(monitor), Some(window)) => cover::up(window) && cover::fills(window, monitor),
        (Some(_), None) => false,
    };
    (covered && !on.display.main).then_some(on.display.id.as_str())
}

fn on<'a>(plan: &Plan, listed: &'a [Listed]) -> Option<(&'a MonitorHandle, bool)> {
    let Plan::On { display: id, .. } = plan else {
        return None;
    };
    let on = listed.iter().find(|listed| listed.display.id == *id)?;
    Some((on.monitor.as_ref()?, on.display.main))
}

fn place_on(window: &Window, monitor: &MonitorHandle) {
    let at = monitor.position();
    window.set_outer_position(PhysicalPosition::new(at.x + 40, at.y + 40));
}

#[cfg(target_os = "macos")]
mod cover {
    use objc2::MainThreadMarker;
    use objc2::rc::Retained;
    use objc2_app_kit::{
        NSApplication, NSNormalWindowLevel, NSScreen, NSStatusWindowLevel, NSWindow,
        NSWindowCollectionBehavior, NSWindowStyleMask,
    };
    use winit::monitor::MonitorHandle;
    use winit::platform::macos::MonitorHandleExtMacOS;
    use winit::window::Window;

    fn of(window: &Window) -> Option<Retained<NSWindow>> {
        let id = u64::from(window.id());
        NSApplication::sharedApplication(MainThreadMarker::new()?)
            .windows()
            .into_iter()
            .find(|on| u64::try_from(Retained::as_ptr(on).addr()) == Ok(id))
    }

    fn screen(monitor: &MonitorHandle) -> Option<Retained<NSScreen>> {
        let number = monitor.native_id();
        crate::displays::screens()
            .into_iter()
            .find_map(|(id, screen)| (id == number).then_some(screen))
    }

    pub fn fill(window: &Window, monitor: &MonitorHandle) {
        window.set_fullscreen(None);
        let (Some(on), Some(screen)) = (of(window), screen(monitor)) else {
            return;
        };
        // One still leaving macOS's full screen is filled at the next look.
        if on.styleMask().contains(NSWindowStyleMask::FullScreen) {
            return;
        }
        window.set_resizable(false);
        window.set_decorations(false);
        // The menu bar is at 24 and the Dock at 20.
        on.setLevel(NSStatusWindowLevel);
        on.setCollectionBehavior(
            NSWindowCollectionBehavior::CanJoinAllSpaces
                | NSWindowCollectionBehavior::Stationary
                | NSWindowCollectionBehavior::FullScreenAuxiliary
                | NSWindowCollectionBehavior::IgnoresCycle,
        );
        on.setCanHide(false);
        on.setFrame_display(screen.frame(), true);
        on.orderFrontRegardless();
    }

    pub fn up(window: &Window) -> bool {
        of(window).is_some_and(|on| on.level() == NSStatusWindowLevel)
    }

    pub fn fills(window: &Window, monitor: &MonitorHandle) -> bool {
        let (Some(on), Some(screen)) = (of(window), screen(monitor)) else {
            return true;
        };
        on.isVisible() && on.level() == NSStatusWindowLevel && on.frame() == screen.frame()
    }

    /// Makes a window that fills a display an ordinary one again, saying whether it was one.
    pub fn undo(window: &Window) -> bool {
        let Some(on) = of(window).filter(|on| on.level() == NSStatusWindowLevel) else {
            return false;
        };
        on.setLevel(NSNormalWindowLevel);
        on.setCollectionBehavior(NSWindowCollectionBehavior::Default);
        on.setCanHide(true);
        window.set_decorations(true);
        window.set_resizable(true);
        let _ = window.request_inner_size(super::SIZE);
        true
    }
}

#[cfg(not(target_os = "macos"))]
mod cover {
    use winit::monitor::MonitorHandle;
    use winit::window::{Fullscreen, Window};

    pub fn fill(window: &Window, monitor: &MonitorHandle) {
        window.set_visible(true);
        window.set_fullscreen(Some(Fullscreen::Borderless(Some(monitor.clone()))));
    }

    pub fn up(window: &Window) -> bool {
        window.fullscreen().is_some()
    }

    pub fn fills(window: &Window, monitor: &MonitorHandle) -> bool {
        window.fullscreen() == Some(Fullscreen::Borderless(Some(monitor.clone())))
    }

    pub fn undo(_: &Window) -> bool {
        false
    }
}
