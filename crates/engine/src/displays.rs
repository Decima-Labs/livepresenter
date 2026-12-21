//! The Mac's displays and which one each screen goes to, kept in the home's displays.json. A
//! display is kept by macOS's number for it and by its name, size and place, so it's found again
//! when it's plugged back in under a new number. While it's gone the screen goes nowhere: macOS
//! would otherwise move it onto the operator's own display.

use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use livepresenter_api::displays::{
    Chosen, Display, DisplayChoice, DisplayScreen, Placement, ScreenDisplay,
};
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
}

impl Default for Kept {
    fn default() -> Self {
        Self {
            audience: KeptPlacement::Unchosen,
            stage: off(),
            stage_two: off(),
            stream: off(),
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
}

impl KeptDisplay {
    fn is(&self, other: &Self) -> bool {
        self.id == other.id && self.name == other.name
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
        }
    }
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

    /// The choice applied, or None when it names a display that isn't connected. The other
    /// screens' displays are kept as they are now, so one chosen for two screens is known as the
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
            if let Some(found) = self.found(screen, displays)
                && let KeptPlacement::Display { display, .. } = kept.of_mut(screen)
            {
                *display = found.into();
            }
        }
        *kept.of_mut(choice.screen) = placement;
        Some(kept)
    }

    /// This with the audience screen, while it isn't chosen, on the display it fills. `filled`
    /// remembers that display, so once it's unplugged the screen waits for it, as for a chosen
    /// one, rather than moving to the operator's display or another screen's.
    #[must_use]
    pub fn filling(mut self, filled: &mut Option<KeptDisplay>, displays: &[Display]) -> Self {
        if self.audience != KeptPlacement::Unchosen {
            *filled = None;
            return self;
        }
        let on = |display| KeptPlacement::Display {
            display,
            full_screen: true,
        };
        if let Some(kept) = filled.take()
            && !DisplayScreen::ALL.into_iter().any(|screen| {
                matches!(self.of(screen), KeptPlacement::Display { display, .. } if display.is(&kept))
            })
        {
            self.audience = on(kept.clone());
            let found = self.found(DisplayScreen::Audience, displays);
            *filled = Some(found.map_or(kept, KeptDisplay::from));
            return self;
        }
        let taken: Vec<&str> = DisplayScreen::ALL
            .into_iter()
            .filter_map(|screen| Some(self.found(screen, displays)?.id.as_str()))
            .collect();
        *filled = displays
            .iter()
            .find(|display| !display.main && !taken.contains(&display.id.as_str()))
            .map(KeptDisplay::from);
        self.audience = filled.clone().map_or(KeptPlacement::Window, on);
        self
    }

    /// The connected display a screen's kept one is now, or None while it's unplugged. Displays
    /// are matched for every screen at once, the surest first: the same number and name, then of
    /// those with its name the one in its place, the only one its size, the only one left. So one
    /// display is never taken for two, and one that could be either screen's is taken for neither.
    fn found<'a>(&self, screen: DisplayScreen, displays: &'a [Display]) -> Option<&'a Display> {
        let KeptPlacement::Display {
            display: wanted, ..
        } = self.of(screen)
        else {
            return None;
        };
        let mut lost: Vec<&KeptDisplay> = Vec::new();
        for screen in DisplayScreen::ALL {
            if let KeptPlacement::Display { display, .. } = self.of(screen)
                && !lost.iter().any(|other| other.is(display))
            {
                lost.push(display);
            }
        }
        let mut free: Vec<&Display> = displays.iter().collect();
        let signs: [fn(&KeptDisplay, &Display) -> bool; 4] = [
            |kept, display| kept.id == display.id,
            |kept, display| (kept.x, kept.y) == (display.x, display.y),
            |kept, display| (kept.width, kept.height) == (display.width, display.height),
            |_, _| true,
        ];
        for sign in signs {
            let fits = |kept: &KeptDisplay, display: &Display| {
                kept.name == display.name && sign(kept, display)
            };
            let pairs: Vec<(&KeptDisplay, &Display)> = lost
                .iter()
                .filter_map(|kept| {
                    let display = only(free.iter().filter(|display| fits(kept, display)))?;
                    only(lost.iter().filter(|kept| fits(kept, display)))?;
                    Some((*kept, *display))
                })
                .collect();
            if let Some((_, display)) = pairs.iter().find(|(kept, _)| kept.is(wanted)) {
                return Some(display);
            }
            lost.retain(|kept| !pairs.iter().any(|(found, _)| found.is(kept)));
            free.retain(|display| !pairs.iter().any(|(_, taken)| taken.id == display.id));
        }
        None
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

/// The Mac's displays, each with the monitor a window is put on, which a made-up list lacks.
///
/// # Errors
/// The made-up list named by `LIVEPRESENTER_DISPLAYS` couldn't be read.
pub fn list(event_loop: &ActiveEventLoop) -> Result<Vec<(Display, Option<MonitorHandle>)>> {
    if let Some(file) = std::env::var_os(DISPLAYS_ENV) {
        return Ok(fake(&PathBuf::from(file))?
            .into_iter()
            .map(|display| (display, None))
            .collect());
    }
    let main = event_loop.primary_monitor();
    Ok(event_loop
        .available_monitors()
        .enumerate()
        .map(|(n, monitor)| {
            let size = monitor.size();
            let place = monitor.position();
            let display = Display {
                id: id(&monitor, n),
                name: monitor
                    .name()
                    .unwrap_or_else(|| format!("Display {}", n + 1)),
                width: size.width,
                height: size.height,
                x: place.x,
                y: place.y,
                main: main.as_ref() == Some(&monitor),
            };
            (display, Some(monitor))
        })
        .collect())
}

#[cfg(target_os = "macos")]
fn id(monitor: &MonitorHandle, _: usize) -> String {
    use winit::platform::macos::MonitorHandleExtMacOS;
    monitor.native_id().to_string()
}

#[cfg(not(target_os = "macos"))]
fn id(_: &MonitorHandle, n: usize) -> String {
    (n + 1).to_string()
}

fn fake(file: &Path) -> Result<Vec<Display>> {
    if !file.is_absolute() {
        bail!("{DISPLAYS_ENV} is {}, not a full path", file.display());
    }
    let bytes = std::fs::read(file).with_context(|| format!("reading {}", file.display()))?;
    if bytes.len() as u64 > FAKE_MAX_BYTES {
        bail!("{} is over 64 KiB", file.display());
    }
    serde_json::from_slice(&bytes)
        .with_context(|| format!("{} isn't a display list", file.display()))
}
