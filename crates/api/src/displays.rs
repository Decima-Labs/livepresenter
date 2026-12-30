//! The Mac's displays, and which one each screen goes to: like a projector set up once in the
//! booth, the choice is kept by the display, found again when it's plugged back in, and while
//! it's gone the screen goes nowhere rather than onto the operator's own display.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::routes;

/// The longest display id the engine takes.
pub const DISPLAY_ID_MAX: usize = 64;

/// A display connected to this Mac.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Display {
    /// macOS's number for the display while it stays connected.
    pub id: String,
    pub name: String,
    /// Its size in pixels.
    pub width: u32,
    pub height: u32,
    /// Where its top left corner sits in the arrangement of displays, in pixels.
    pub x: i32,
    pub y: i32,
    /// Whether it is the Mac's main display, with the menu bar: the operator's own screen.
    pub main: bool,
    /// Whether macOS shows the same picture on it and another display, which isn't listed.
    #[serde(default)]
    pub mirrored: bool,
}

/// A screen that can go to one of the Mac's displays.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum DisplayScreen {
    Audience,
    /// The stage screen: the words, what's next, notes and the clock, for those up front.
    Stage,
    /// A second stage screen, such as a confidence monitor at the back of the room, with its
    /// own stage layout.
    StageTwo,
    /// The stream screen: the same look sent to NDI and recording, for a lobby or back-wall
    /// display.
    Stream,
}

impl DisplayScreen {
    pub const ALL: [Self; 4] = [Self::Audience, Self::Stage, Self::StageTwo, Self::Stream];

    /// The stage screen this is, or None for the audience or stream screen.
    #[must_use]
    pub const fn stage(self) -> Option<crate::stage::StageScreen> {
        match self {
            Self::Audience | Self::Stream => None,
            Self::Stage => Some(crate::stage::StageScreen::Stage),
            Self::StageTwo => Some(crate::stage::StageScreen::StageTwo),
        }
    }
}

/// Where a screen goes.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "to", rename_all = "snake_case", deny_unknown_fields)]
pub enum Placement {
    /// A window the operator can move, wherever macOS puts it.
    Window,
    /// The display with this id, filling it unless `full_screen` is false.
    Display { display: String, full_screen: bool },
    /// No display.
    Off,
}

/// A screen's display, kept across launches.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DisplayChoice {
    pub screen: DisplayScreen,
    pub placement: Placement,
}

/// Where a screen is set to go.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "to", rename_all = "snake_case", deny_unknown_fields)]
pub enum Chosen {
    Window,
    Display {
        /// The id it had when chosen, or has now when it's found again under another.
        display: String,
        name: String,
        full_screen: bool,
        /// False while it isn't plugged in; the screen then goes nowhere until it's back.
        connected: bool,
    },
    Off,
}

/// Where a screen is set to go, and where it is now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ScreenDisplay {
    pub screen: DisplayScreen,
    pub chosen: Chosen,
    /// Whether the screen is put anywhere now: false while it's off or its display is unplugged.
    pub shown: bool,
    /// The display it fills or sits on now; null in a window macOS places, or when not shown.
    pub on: Option<String>,
    pub full_screen: bool,
}

/// The Mac's displays and where each screen goes.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Displays {
    pub displays: Vec<Display>,
    pub screens: Vec<ScreenDisplay>,
    /// Whether this engine opens windows at all; one started headless or without
    /// `--audience-window` only works out where they would go.
    pub windows: bool,
    /// The size every audience slide is drawn at: 1080 high, and as wide as the shape of the
    /// display the audience screen fills, or 1920 in a window.
    pub canvas: Canvas,
    /// Extra audience screens and where each goes; empty when there are none.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub audience_screens: Vec<AudienceScreenDisplay>,
}

/// An extra audience screen's name and where it goes.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AudienceScreenDisplay {
    pub id: crate::library::ScreenId,
    pub name: crate::library::Label,
    pub chosen: Chosen,
    pub shown: bool,
    pub on: Option<String>,
    pub full_screen: bool,
}

/// Puts an extra audience screen on a display, in a window, or nowhere.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AudienceScreenChoice {
    pub id: crate::library::ScreenId,
    pub placement: Placement,
}

/// A canvas's size in pixels.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Canvas {
    pub width: u32,
    pub height: u32,
}

/// The reason `id` can't be a display's id, if it can't.
#[must_use]
pub fn display_id_fault(id: &str) -> Option<&'static str> {
    if id.is_empty() || id.len() > DISPLAY_ID_MAX {
        return Some("a display id is 1 to 64 bytes");
    }
    id.chars()
        .any(char::is_control)
        .then_some("a display id has no control characters")
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let displays = generator.subschema_for::<Displays>().to_value();
    let listed = |description: &str| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": displays } } },
            "default": problems,
        })
    };
    paths.insert(
        routes::SCREEN_DISPLAYS.into(),
        json!({
            "get": {
                "operationId": "screen_displays",
                "summary": "List the Mac's displays and where each screen goes",
                "x-scope": "live:view",
                "x-cli": "screens displays",
                "responses": listed("The displays"),
            },
            "put": {
                "operationId": "screen_display_choose",
                "summary": "Put a screen full screen on a display, in a window, or nowhere; kept across launches and found again when the display is plugged back in",
                "x-scope": "outputs:admin",
                "x-cli": "screens display",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<DisplayChoice>().to_value() } } },
                "responses": listed("The displays, with the choice kept"),
            },
        }),
    );
}
