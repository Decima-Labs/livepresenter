//! The Mac's displays and which one each screen goes to, kept in the home's displays.json. A
//! display is kept by macOS's number for it and by its name, size and place, so it's found again
//! when it's plugged back in under a new number. While it's gone the screen goes nowhere: macOS
//! would otherwise move it onto the operator's own display.

use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use livepresenter_api::displays::{
    Chosen, Display, DisplayChoice, DisplayScreen, Placement, ScreenDisplay,
};
#[cfg(target_os = "macos")]
use objc2::rc::Retained;
#[cfg(target_os = "macos")]
use objc2_app_kit::NSScreen;
use serde::{Deserialize, Serialize};
use winit::event_loop::ActiveEventLoop;
use winit::monitor::MonitorHandle;

/// A JSON file listing displays, read in place of asking the Mac, which is how the loops plug
/// displays in and out without any on the machine they run on.
pub const DISPLAYS_ENV: &str = "LIVEPRESENTER_DISPLAYS";
const FAKE_MAX_BYTES: u64 = 64 << 10;

/// Where each screen goes. The audience screen not chosen yet fills the first display that isn't
/// the Mac's own or another screen's, as a projector plugged in for the first service is where it
/// belongs, and goes in a window while there is none; each stage screen and the stream screen go
/// nowhere until given a display, as most rooms show the stage on DeckLink or NDI and the stream
/// only when a lobby or back-wall display is set.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kept {
    #[serde(default)]
    pub audience: KeptPlacement,
    #[serde(default = "off")]
    pub stage: KeptPlacement,
    #[serde(default = "off")]
    pub stage_two: KeptPlacement,
    #[serde(default = "off")]
    pub stream: KeptPlacement,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub audience_screens: Vec<ExtraKept>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct ExtraKept {
    pub id: livepresenter_api::library::ScreenId,
    pub name: livepresenter_api::library::Label,
    #[serde(default = "off")]
    pub placement: KeptPlacement,
}

impl Default for Kept {
    fn default() -> Self {
        Self {
            audience: KeptPlacement::Unchosen,
            stage: off(),
            stage_two: off(),
            stream: off(),
            audience_screens: Vec::new(),
        }
    }
}

fn off() -> KeptPlacement {
    KeptPlacement::Off
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "to", rename_all = "snake_case", deny_unknown_fields)]
pub enum KeptPlacement {
    #[default]
    Unchosen,
    Window,
    Display {
        display: KeptDisplay,
        full_screen: bool,
    },
    Off,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct KeptDisplay {
    pub id: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub x: i32,
    pub y: i32,
    /// The displays with its name seen plugged in beside it.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub beside: Vec<Beside>,
}

/// Where a display with a kept one's name was last seen. macOS gives a number to another display
/// after a restart, so a number is only known to be this one still in the same place.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Beside {
    pub id: String,
    pub x: i32,
    pub y: i32,
}

impl Beside {
    fn is(&self, display: &Display) -> bool {
        self.id == display.id && (self.x, self.y) == (display.x, display.y)
    }
}

impl KeptDisplay {
    /// Whether both are one display: the same number, or the same place where no two were seen
    /// at once, as when it was chosen for a second screen under a new number.
    fn is(&self, other: &Self) -> bool {
        self.name == other.name
            && (self.id == other.id
                || ((self.x, self.y) == (other.x, other.y)
                    && !self.saw(&other.id)
                    && !other.saw(&self.id)))
    }

    fn saw(&self, id: &str) -> bool {
        self.beside.iter().any(|seen| seen.id == id)
    }

    fn in_place(&self, display: &Display) -> bool {
        (self.x, self.y) == (display.x, display.y)
    }

    /// Whether it could have come back as this display. The operator's own is only ever one kept
    /// in the main display's place.
    fn could_be(&self, display: &Display) -> bool {
        self.name == display.name
            && (!display.main || self.in_place(display))
            && !self.beside.iter().any(|seen| seen.is(display))
    }

    /// Keeps up with the noted displays that moved since the last look and never left, as macOS
    /// moves the others when one is unplugged. While `on`, the display this was, is still plugged
    /// in too, one that takes the kept place isn't noted there: the two may have been told apart
    /// before macOS put them back in their places.
    fn follow(&mut self, on: Option<&Display>, before: &[Display], displays: &[Display]) {
        let now = |id: &str| {
            displays
                .iter()
                .find(|display| display.id == id && display.name == self.name)
        };
        let gone = on.is_none_or(|on| now(&on.id).is_none());
        let place = (self.x, self.y);
        for seen in &mut self.beside {
            let stayed = before
                .iter()
                .any(|last| last.name == self.name && seen.is(last));
            if let Some(now) = now(&seen.id)
                && stayed
                && (gone || place != (now.x, now.y))
            {
                (seen.x, seen.y) = (now.x, now.y);
            }
        }
    }

    /// This, being the display `on`, with the others of its name plugged in now noted.
    fn note(&mut self, on: &str, displays: &[Display]) {
        for display in displays.iter().filter(|now| now.name == self.name) {
            self.beside.retain(|seen| seen.id != display.id);
            if display.id != on {
                self.beside.push(Beside {
                    id: display.id.clone(),
                    x: display.x,
                    y: display.y,
                });
            }
        }
    }
}

impl From<&Display> for KeptDisplay {
    fn from(display: &Display) -> Self {
        Self {
            id: display.id.clone(),
            name: display.name.clone(),
            width: display.width,
            height: display.height,
            x: display.x,
            y: display.y,
            beside: Vec::new(),
        }
    }
}

/// The display the audience screen fills while none is chosen for it, and the others seen plugged
/// in beside it or while it was out.
#[derive(Debug)]
pub struct Filled {
    display: KeptDisplay,
    beside: Vec<Display>,
}

impl Kept {
    #[must_use]
    pub fn of(&self, screen: DisplayScreen) -> &KeptPlacement {
        match screen {
            DisplayScreen::Audience => &self.audience,
            DisplayScreen::Stage => &self.stage,
            DisplayScreen::StageTwo => &self.stage_two,
            DisplayScreen::Stream => &self.stream,
        }
    }

    fn of_mut(&mut self, screen: DisplayScreen) -> &mut KeptPlacement {
        match screen {
            DisplayScreen::Audience => &mut self.audience,
            DisplayScreen::Stage => &mut self.stage,
            DisplayScreen::StageTwo => &mut self.stage_two,
            DisplayScreen::Stream => &mut self.stream,
        }
    }

    fn display(&self, screen: DisplayScreen) -> Option<&KeptDisplay> {
        match self.of(screen) {
            KeptPlacement::Display { display, .. } => Some(display),
            KeptPlacement::Unchosen | KeptPlacement::Window | KeptPlacement::Off => None,
        }
    }

    /// The choice applied, or None when it names a display that isn't connected. Another screen
    /// already on that display is kept in the place it has now, so both are known to be on the
    /// same one.
    #[must_use]
    pub fn with(&self, choice: &DisplayChoice, displays: &[Display]) -> Option<Self> {
        let placement = match &choice.placement {
            Placement::Window => KeptPlacement::Window,
            Placement::Off => KeptPlacement::Off,
            Placement::Display {
                display,
                full_screen,
            } => KeptPlacement::Display {
                display: displays.iter().find(|d| d.id == *display)?.into(),
                full_screen: *full_screen,
            },
        };
        let mut kept = self.clone();
        for screen in DisplayScreen::ALL {
            if let Some(on) = self.found(screen, displays)
                && let Placement::Display { display, .. } = &choice.placement
                && on.id == *display
                && let KeptPlacement::Display { display, .. } = kept.of_mut(screen)
            {
                (display.x, display.y) = (on.x, on.y);
            }
        }
        *kept.of_mut(choice.screen) = placement;
        Some(kept.noted(displays, displays))
    }

    /// This with the displays now plugged in beside each screen's own noted, so none of them is
    /// taken for it once it's unplugged. `before` is the displays at the last look. The kept
    /// display itself stays as it was chosen, so it's known again even after another was taken
    /// for it.
    #[must_use]
    pub fn noted(mut self, before: &[Display], displays: &[Display]) -> Self {
        let last = self.clone();
        for screen in DisplayScreen::ALL {
            let on = last.found(screen, before);
            if let KeptPlacement::Display { display, .. } = self.of_mut(screen) {
                display.follow(on, before, displays);
            }
        }
        let followed = self.clone();
        for screen in DisplayScreen::ALL {
            if let Some(on) = followed.found(screen, displays)
                && let KeptPlacement::Display { display, .. } = self.of_mut(screen)
            {
                display.note(&on.id, displays);
            }
        }
        self
    }

    /// This with the audience screen, while it isn't chosen, on the display it fills. `filled`
    /// remembers that display, so once it's unplugged the screen waits for it or for a different
    /// projector, rather than moving to the operator's display or another screen's.
    #[must_use]
    pub fn filling(
        mut self,
        filled: &mut Option<Filled>,
        before: &[Display],
        displays: &[Display],
    ) -> Self {
        if self.audience != KeptPlacement::Unchosen {
            *filled = None;
            return self;
        }
        let on = |display| KeptPlacement::Display {
            display,
            full_screen: true,
        };
        let kept = filled.take().filter(|filled| {
            !DisplayScreen::ALL
                .into_iter()
                .filter_map(|screen| self.display(screen))
                .any(|other| other.is(&filled.display))
        });
        let mut beside = Vec::new();
        if let Some(filled) = kept {
            beside = filled.beside;
            self.audience = on(filled.display);
            self = self.noted(before, displays);
            if self.found(DisplayScreen::Audience, displays).is_none()
                && let Some(new) = self.plugged_in(&beside, displays)
            {
                self.audience = on(new.into());
            }
        } else {
            let taken: Vec<&str> = DisplayScreen::ALL
                .into_iter()
                .filter_map(|screen| Some(self.found(screen, displays)?.id.as_str()))
                .collect();
            self.audience = displays
                .iter()
                .find(|display| !display.main && !taken.contains(&display.id.as_str()))
                .map_or(KeptPlacement::Window, |display| on(display.into()));
        }
        self = self.noted(displays, displays);
        let fills = self.found(DisplayScreen::Audience, displays);
        for display in displays {
            // With the projector out, a new one can be the main display for a while, as when
            // the Mac's lid is closed.
            if fills != Some(display)
                && (fills.is_some() || !display.main)
                && !beside.contains(display)
            {
                beside.push(display.clone());
            }
        }
        *filled = self
            .display(DisplayScreen::Audience)
            .cloned()
            .map(|display| Filled { display, beside });
        self
    }

    /// A display plugged in since the audience screen's own went: not the operator's, not one in
    /// `beside` or that could be one of those back under a new number, and not one that is or
    /// could be another screen's.
    fn plugged_in<'a>(&self, beside: &[Display], displays: &'a [Display]) -> Option<&'a Display> {
        let connected = |seen: &Display| {
            displays
                .iter()
                .any(|display| display.id == seen.id && display.name == seen.name)
        };
        let seen = |display: &Display| {
            beside.iter().any(|seen| {
                seen.name == display.name && (seen.id == display.id || !connected(seen))
            })
        };
        let another_screens = |display: &Display| {
            DisplayScreen::ALL
                .into_iter()
                .filter(|screen| *screen != DisplayScreen::Audience)
                .any(|screen| match self.found(screen, displays) {
                    Some(on) => on == display,
                    None => self
                        .display(screen)
                        .is_some_and(|kept| kept.could_be(display)),
                })
        };
        displays
            .iter()
            .find(|display| !display.main && !seen(display) && !another_screens(display))
    }

    /// The connected display a screen's kept one is now, or None while it's unplugged: the one
    /// with its number and name, else of those it could have come back as the one in its place,
    /// the only one its size, the only one left. Displays are matched for every screen at once, so
    /// one is never taken for two, and one that could be either screen's is taken for neither. Nor
    /// is one out of its place with a number seen beside it, as it could be either display. Two
    /// screens put on one display under two numbers both stay on it.
    fn found<'a>(&self, screen: DisplayScreen, displays: &'a [Display]) -> Option<&'a Display> {
        let wanted = self.display(screen)?;
        let kept: Vec<&KeptDisplay> = DisplayScreen::ALL
            .into_iter()
            .filter_map(|screen| self.display(screen))
            .collect();
        let same = |kept: &KeptDisplay| {
            displays
                .iter()
                .find(|display| kept.id == display.id && kept.name == display.name)
        };
        let shared = |one: &KeptDisplay| {
            kept.iter()
                .filter(|other| other.is(one))
                .find_map(|other| same(other))
                .filter(|display| one.could_be(display) && one.in_place(display))
        };
        if let Some(on) = same(wanted).or_else(|| shared(wanted)) {
            return Some(on);
        }
        let mut lost: Vec<&KeptDisplay> = kept
            .iter()
            .copied()
            .filter(|kept| same(kept).is_none() && shared(kept).is_none())
            .collect();
        let mut free: Vec<&Display> = displays
            .iter()
            .filter(|display| !kept.iter().any(|kept| same(kept) == Some(*display)))
            .collect();
        let signs: [fn(&KeptDisplay, &Display) -> bool; 3] = [
            KeptDisplay::in_place,
            |kept, display| (kept.width, kept.height) == (display.width, display.height),
            |_, _| true,
        ];
        for sign in signs {
            let fits = |kept: &KeptDisplay, display: &Display| {
                kept.could_be(display) && sign(kept, display)
            };
            let pairs: Vec<(&KeptDisplay, &Display)> = lost
                .iter()
                .filter_map(|kept| {
                    let display = only(free.iter().filter(|display| fits(kept, display)))?;
                    let known = kept.in_place(display) || !kept.saw(&display.id);
                    let mut others = lost.iter().filter(|other| fits(other, display));
                    (known && others.all(|other| other.is(kept))).then_some((*kept, *display))
                })
                .collect();
            if let Some((_, display)) = pairs.iter().find(|(kept, _)| *kept == wanted) {
                return Some(display);
            }
            lost.retain(|kept| !pairs.iter().any(|(found, _)| found == kept));
            free.retain(|display| !pairs.iter().any(|(_, taken)| taken.id == display.id));
        }
        None
    }

    /// This with each display kept under the model number older versions called it by,
    /// `Monitor #1234`, given its name once it's seen again, wherever it is and whatever its size.
    #[must_use]
    pub fn named(mut self, listed: &[Listed]) -> Self {
        for screen in DisplayScreen::ALL {
            if let KeptPlacement::Display { display: kept, .. } = self.of_mut(screen)
                && let Some(now) = listed
                    .iter()
                    .find(|now| now.was.as_ref() == Some(&kept.name))
            {
                kept.name.clone_from(&now.display.name);
            }
        }
        self
    }

    #[must_use]
    pub fn plan(&self, screen: DisplayScreen, displays: &[Display]) -> Plan {
        match self.of(screen) {
            KeptPlacement::Unchosen | KeptPlacement::Window => Plan::Window,
            KeptPlacement::Off => Plan::Hidden,
            KeptPlacement::Display { full_screen, .. } => {
                self.found(screen, displays)
                    .map_or(Plan::Hidden, |found| Plan::On {
                        display: found.id.clone(),
                        full_screen: *full_screen,
                    })
            }
        }
    }

    #[must_use]
    pub fn report(&self, screen: DisplayScreen, displays: &[Display]) -> ScreenDisplay {
        let chosen = match self.of(screen) {
            KeptPlacement::Unchosen | KeptPlacement::Window => Chosen::Window,
            KeptPlacement::Off => Chosen::Off,
            KeptPlacement::Display {
                display,
                full_screen,
            } => {
                let found = self.found(screen, displays);
                Chosen::Display {
                    display: found.map_or_else(|| display.id.clone(), |d| d.id.clone()),
                    name: display.name.clone(),
                    full_screen: *full_screen,
                    connected: found.is_some(),
                }
            }
        };
        let (shown, on, full_screen) = match self.plan(screen, displays) {
            Plan::Hidden => (false, None, false),
            Plan::Window => (true, None, false),
            Plan::On {
                display,
                full_screen,
            } => (true, Some(display), full_screen),
        };
        ScreenDisplay {
            screen,
            chosen,
            shown,
            on,
            full_screen,
        }
    }

    #[must_use]
    pub fn extra_plan(&self, extra: &ExtraKept, displays: &[Display]) -> Plan {
        match &extra.placement {
            KeptPlacement::Unchosen | KeptPlacement::Window => Plan::Window,
            KeptPlacement::Off => Plan::Hidden,
            KeptPlacement::Display {
                display,
                full_screen,
            } => displays
                .iter()
                .find(|now| now.id == display.id)
                .map_or(Plan::Hidden, |found| Plan::On {
                    display: found.id.clone(),
                    full_screen: *full_screen,
                }),
        }
    }

    #[must_use]
    pub fn extra_report(
        &self,
        extra: &ExtraKept,
        displays: &[Display],
    ) -> livepresenter_api::displays::AudienceScreenDisplay {
        let chosen = match &extra.placement {
            KeptPlacement::Unchosen | KeptPlacement::Window => {
                livepresenter_api::displays::Chosen::Window
            }
            KeptPlacement::Off => livepresenter_api::displays::Chosen::Off,
            KeptPlacement::Display {
                display,
                full_screen,
            } => {
                let found = displays.iter().find(|now| now.id == display.id);
                livepresenter_api::displays::Chosen::Display {
                    display: found.map_or_else(|| display.id.clone(), |d| d.id.clone()),
                    name: display.name.clone(),
                    full_screen: *full_screen,
                    connected: found.is_some(),
                }
            }
        };
        let (shown, on, full_screen) = match self.extra_plan(extra, displays) {
            Plan::Hidden => (false, None, false),
            Plan::Window => (true, None, false),
            Plan::On {
                display,
                full_screen,
            } => (true, Some(display), full_screen),
        };
        livepresenter_api::displays::AudienceScreenDisplay {
            id: extra.id.clone(),
            name: extra.name.clone(),
            chosen,
            shown,
            on,
            full_screen,
        }
    }
}

/// The one item there is, or None when there are none or several.
fn only<T>(mut items: impl Iterator<Item = T>) -> Option<T> {
    let first = items.next()?;
    items.next().is_none().then_some(first)
}

/// Where a screen goes now, given the displays connected.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Plan {
    Hidden,
    Window,
    On { display: String, full_screen: bool },
}

/// A display the Mac has now.
#[derive(Debug, Clone)]
pub struct Listed {
    pub display: Display,
    /// The monitor a window is put on, which a made-up list lacks.
    pub monitor: Option<MonitorHandle>,
    /// The model number older versions called it by, `Monitor #1234`, which a made-up list gives
    /// as `was`.
    pub was: Option<String>,
    /// Where the pointer is while it's on this display, which a made-up list gives as `pointer`.
    pub pointer: Option<(f64, f64)>,
}

/// The Mac's displays.
///
/// # Errors
/// The made-up list named by `LIVEPRESENTER_DISPLAYS` couldn't be read.
pub fn list(event_loop: &ActiveEventLoop) -> Result<Vec<Listed>> {
    if let Some(file) = std::env::var_os(DISPLAYS_ENV) {
        return fake(&PathBuf::from(file));
    }
    let main = event_loop.primary_monitor();
    #[cfg(target_os = "macos")]
    let screens = screens();
    Ok(event_loop
        .available_monitors()
        .enumerate()
        .map(|(n, monitor)| {
            let size = monitor.size();
            let place = monitor.position();
            let display = Display {
                id: id(&monitor, n),
                #[cfg(target_os = "macos")]
                name: name(&monitor, &screens),
                #[cfg(not(target_os = "macos"))]
                name: monitor
                    .name()
                    .unwrap_or_else(|| format!("Display {}", n + 1)),
                width: size.width,
                height: size.height,
                x: place.x,
                y: place.y,
                main: main.as_ref() == Some(&monitor),
                mirrored: mirrored(&monitor),
            };
            Listed {
                display,
                was: monitor.name(),
                #[cfg(target_os = "macos")]
                pointer: crate::pointer::on(&monitor),
                #[cfg(not(target_os = "macos"))]
                pointer: None,
                monitor: Some(monitor),
            }
        })
        .collect())
}

#[cfg(target_os = "macos")]
fn id(monitor: &MonitorHandle, _: usize) -> String {
    use winit::platform::macos::MonitorHandleExtMacOS;
    monitor.native_id().to_string()
}

/// Each screen `AppKit` knows, by the number winit knows its monitor by.
#[cfg(target_os = "macos")]
pub fn screens() -> Vec<(u32, Retained<NSScreen>)> {
    let Some(main_thread) = objc2::MainThreadMarker::new() else {
        return Vec::new();
    };
    NSScreen::screens(main_thread)
        .into_iter()
        .filter_map(|screen| {
            let number = screen
                .deviceDescription()
                .objectForKey(objc2_foundation::ns_string!("NSScreenNumber"))?
                .downcast::<objc2_foundation::NSNumber>()
                .ok()?;
            Some((number.as_u32(), screen))
        })
        .collect()
}

/// The name macOS shows for a display. It numbers two of a kind while both are plugged in, which
/// would rename one when the other goes, so the number is left off.
#[cfg(target_os = "macos")]
fn name(monitor: &MonitorHandle, screens: &[(u32, Retained<NSScreen>)]) -> String {
    use winit::platform::macos::MonitorHandleExtMacOS;
    let number = monitor.native_id();
    let Some((_, screen)) = screens.iter().find(|(id, _)| *id == number) else {
        return format!("Display {number}");
    };
    let name = screen.localizedName().to_string();
    name.strip_suffix(')')
        .and_then(|name| name.rsplit_once(" ("))
        .filter(|(_, number)| number.parse::<u32>().is_ok())
        .map_or(name.clone(), |(name, _)| name.to_owned())
}

#[cfg(target_os = "macos")]
fn mirrored(monitor: &MonitorHandle) -> bool {
    use winit::platform::macos::MonitorHandleExtMacOS;
    objc2_core_graphics::CGDisplayIsInMirrorSet(monitor.native_id())
}

#[cfg(not(target_os = "macos"))]
fn mirrored(_: &MonitorHandle) -> bool {
    false
}

#[cfg(not(target_os = "macos"))]
fn id(_: &MonitorHandle, n: usize) -> String {
    (n + 1).to_string()
}

fn fake(file: &Path) -> Result<Vec<Listed>> {
    if !file.is_absolute() {
        bail!("{DISPLAYS_ENV} is {}, not a full path", file.display());
    }
    let bytes = std::fs::read(file).with_context(|| format!("reading {}", file.display()))?;
    if bytes.len() as u64 > FAKE_MAX_BYTES {
        bail!("{} is over 64 KiB", file.display());
    }
    let read = |mut fields: serde_json::Map<String, serde_json::Value>| {
        let was = fields.remove("was").map(serde_json::from_value);
        let pointer = fields.remove("pointer").map(serde_json::from_value);
        Ok(Listed {
            was: was.transpose()?,
            pointer: pointer.transpose()?,
            display: serde_json::from_value(fields.into())?,
            monitor: None,
        })
    };
    serde_json::from_slice(&bytes)
        .and_then(|list: Vec<_>| list.into_iter().map(read).collect())
        .with_context(|| format!("{} isn't a display list", file.display()))
}
