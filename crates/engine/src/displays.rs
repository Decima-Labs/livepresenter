//! The computer's displays and which one each screen goes to, kept in the home's displays.json. A
//! display is kept by the system's number for it and by its name, size and place, so it's found again
//! when it's plugged back in under a new number. While it's gone the screen goes nowhere: the system
//! would otherwise move it onto the operator's own display.

use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use livepresenter_api::displays::{
    Chosen, Display, DisplayChoice, DisplayScreen, Placement, ScreenDisplay,
};
use serde::{Deserialize, Serialize};
use winit::event_loop::ActiveEventLoop;
use winit::monitor::MonitorHandle;

/// A JSON file listing displays, read in place of asking the computer, which is how the loops plug
/// displays in and out without any on the machine they run on.
pub const DISPLAYS_ENV: &str = "LIVEPRESENTER_DISPLAYS";
const FAKE_MAX_BYTES: u64 = 64 << 10;

/// Where each screen goes. The audience screen not chosen yet fills the first display that isn't
/// the computer's own, as a projector plugged in for the first service is where it belongs, and goes in
/// a window while there is none; each stage screen and the stream screen go nowhere until given a
/// display, as most rooms show the stage on DeckLink or NDI and the stream only when a lobby or
/// back-wall display is set.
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

    /// The choice applied, or None when it names a display that isn't connected.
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
        match choice.screen {
            DisplayScreen::Audience => kept.audience = placement,
            DisplayScreen::Stage => kept.stage = placement,
            DisplayScreen::StageTwo => kept.stage_two = placement,
            DisplayScreen::Stream => kept.stream = placement,
        }
        Some(kept)
    }
}

/// Where a screen goes now, given the displays connected.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Plan {
    Hidden,
    Window,
    On { display: String, full_screen: bool },
}

impl KeptPlacement {
    #[must_use]
    pub fn plan(&self, displays: &[Display]) -> Plan {
        match self {
            Self::Unchosen => {
                displays
                    .iter()
                    .find(|d| !d.main)
                    .map_or(Plan::Window, |d| Plan::On {
                        display: d.id.clone(),
                        full_screen: true,
                    })
            }
            Self::Window => Plan::Window,
            Self::Off => Plan::Hidden,
            Self::Display {
                display,
                full_screen,
            } => find(display, displays).map_or(Plan::Hidden, |found| Plan::On {
                display: found.id.clone(),
                full_screen: *full_screen,
            }),
        }
    }

    #[must_use]
    pub fn report(&self, screen: DisplayScreen, displays: &[Display]) -> ScreenDisplay {
        let chosen = match self {
            Self::Unchosen => displays
                .iter()
                .find(|d| !d.main)
                .map_or(Chosen::Window, |d| Chosen::Display {
                    display: d.id.clone(),
                    name: d.name.clone(),
                    full_screen: true,
                    connected: true,
                }),
            Self::Window => Chosen::Window,
            Self::Off => Chosen::Off,
            Self::Display {
                display,
                full_screen,
            } => {
                let found = find(display, displays);
                Chosen::Display {
                    display: found.map_or_else(|| display.id.clone(), |d| d.id.clone()),
                    name: display.name.clone(),
                    full_screen: *full_screen,
                    connected: found.is_some(),
                }
            }
        };
        let (shown, on, full_screen) = match self.plan(displays) {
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

/// The connected display that is the kept one: the same number and name, else the only one
/// with its name, else of several with its name the one in its place or the only one its size.
#[must_use]
pub fn find<'a>(kept: &KeptDisplay, displays: &'a [Display]) -> Option<&'a Display> {
    if let Some(same) = displays
        .iter()
        .find(|d| d.id == kept.id && d.name == kept.name)
    {
        return Some(same);
    }
    let named: Vec<&Display> = displays.iter().filter(|d| d.name == kept.name).collect();
    if let [only] = named.as_slice() {
        return Some(only);
    }
    if let Some(placed) = named.iter().find(|d| d.x == kept.x && d.y == kept.y) {
        return Some(placed);
    }
    let sized: Vec<&&Display> = named
        .iter()
        .filter(|d| d.width == kept.width && d.height == kept.height)
        .collect();
    match sized.as_slice() {
        [only] => Some(only),
        _ => None,
    }
}

/// The computer's displays, each with the monitor a window is put on, which a made-up list lacks.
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
