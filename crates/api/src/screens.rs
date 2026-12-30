//! The three screens, audience, stream and stage, and the look that says what each one shows.
//! Freezing holds the audience and stream screens on the frame they show while the operator
//! moves on; the stage keeps following, and messages still go up over the held frame.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::command::{Operation, Scope};
use crate::{SlideText, routes, shows_something};

/// Which parts of what is live a screen draws.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[allow(clippy::struct_excessive_bools)]
pub struct Layers {
    /// The words of a slide, on its theme's background.
    pub slide: bool,
    /// Pictures and video.
    pub media: bool,
    /// The message band.
    pub message: bool,
    /// The prop, above the slides and under the message; shown when left out, as before props.
    #[serde(default = "shown")]
    pub props: bool,
    /// The lower third, where it was put; shown when left out, as before lower thirds.
    #[serde(default = "shown")]
    pub lower_third: bool,
    /// The announcements layer; hidden when left out, as before announcements were a layer.
    #[serde(default)]
    pub announcements: bool,
}

fn shown() -> bool {
    true
}

impl Default for Layers {
    fn default() -> Self {
        Self {
            slide: true,
            media: true,
            message: true,
            props: true,
            lower_third: true,
            announcements: false,
        }
    }
}

/// What the stage screen shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum StageShows {
    /// The live words, the next slide's, a timer and the clock.
    #[default]
    Slides,
    /// The live words with each chord above the syllable it falls on, the next slide's words, a
    /// timer and the clock. A slide with no chords shows its words alone.
    Chords,
    /// The note for the stage, a timer and the clock.
    Notes,
    /// The same picture as the audience screen.
    Audience,
    /// Nothing.
    Blank,
}

/// Which of a song's two languages a screen shows. A slide without a translation shows its words
/// whichever is chosen.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Languages {
    /// The words with their translation: under them on the audience screen when the theme has a
    /// translation style, and after them on the stage.
    #[default]
    Both,
    /// The words alone.
    First,
    /// The translation alone, in the words' place and style.
    Second,
}

impl Languages {
    #[must_use]
    pub fn is_both(&self) -> bool {
        *self == Self::Both
    }
}

/// Which screens the live slide's words are cleared off.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct WordsCleared {
    pub audience: bool,
    pub stream: bool,
}

impl WordsCleared {
    #[must_use]
    pub fn is_none(&self) -> bool {
        *self == Self::default()
    }

    /// Cleared off each screen that either clears.
    #[must_use]
    pub fn or(self, other: Self) -> Self {
        Self {
            audience: self.audience || other.audience,
            stream: self.stream || other.stream,
        }
    }
}

/// What each screen shows.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Look {
    pub audience: Layers,
    pub stream: Layers,
    pub stage: StageShows,
    /// The languages the audience screen shows; the stream's words follow it.
    #[serde(default, skip_serializing_if = "Languages::is_both")]
    pub audience_languages: Languages,
    /// The languages the stage screen shows.
    #[serde(default, skip_serializing_if = "Languages::is_both")]
    pub stage_languages: Languages,
    /// The screens the live slide's words are cleared off. The next slide put up shows its words
    /// again.
    #[serde(default, skip_serializing_if = "WordsCleared::is_none")]
    pub words_cleared: WordsCleared,
}

/// Changes part of the look; a screen left out keeps what it shows.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetLook {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience: Option<Layers>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream: Option<Layers>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stage: Option<StageShows>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience_languages: Option<Languages>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stage_languages: Option<Languages>,
    /// Clears the live slide's words off the audience or stream screen until the next slide goes
    /// up, or puts them back. Left out, naming a screen's layers puts back that screen's words.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub words_cleared: Option<WordsCleared>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience_screens: Option<Vec<AudienceScreen>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience_theme: Option<crate::theme::ThemeId>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream_theme: Option<crate::theme::ThemeId>,
}

impl Look {
    #[must_use]
    pub fn with(self, change: SetLook) -> Self {
        Self {
            audience: change.audience.unwrap_or(self.audience),
            stream: change.stream.unwrap_or(self.stream),
            stage: change.stage.unwrap_or(self.stage),
            audience_languages: change.audience_languages.unwrap_or(self.audience_languages),
            stage_languages: change.stage_languages.unwrap_or(self.stage_languages),
            words_cleared: change.words_cleared.unwrap_or(WordsCleared {
                audience: self.words_cleared.audience && change.audience.is_none(),
                stream: self.words_cleared.stream && change.stream.is_none(),
            }),
        }
    }

    /// The look as the screens draw it, without the slide's words while they are cleared.
    #[must_use]
    pub fn drawn(self) -> Self {
        let words = |layers: Layers, cleared: bool| Layers {
            slide: layers.slide && !cleared,
            ..layers
        };
        Self {
            audience: words(self.audience, self.words_cleared.audience),
            stream: words(self.stream, self.words_cleared.stream),
            ..self
        }
    }
}

/// The longest a transition may take, so a slide never lingers half drawn.
pub const TRANSITION_MAX_MS: u16 = 5000;
/// A dissolve this long reads as a change of slide without slowing a song down.
const TRANSITION_DEFAULT_MS: u16 = 500;

/// How long a transition takes, in milliseconds, up to 5000.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct TransitionMs(u16);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("a transition takes at most 5000 ms")]
pub struct TransitionMsError;

impl TransitionMs {
    #[must_use]
    pub fn get(self) -> u16 {
        self.0
    }
}

impl Default for TransitionMs {
    fn default() -> Self {
        Self(TRANSITION_DEFAULT_MS)
    }
}

impl TryFrom<u16> for TransitionMs {
    type Error = TransitionMsError;

    fn try_from(ms: u16) -> Result<Self, TransitionMsError> {
        if ms > TRANSITION_MAX_MS {
            return Err(TransitionMsError);
        }
        Ok(Self(ms))
    }
}

impl From<TransitionMs> for u16 {
    fn from(ms: TransitionMs) -> Self {
        ms.0
    }
}

impl JsonSchema for TransitionMs {
    fn schema_name() -> Cow<'static, str> {
        "TransitionMs".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": 0,
            "maximum": TRANSITION_MAX_MS,
        })
    }
}

/// How a screen goes from one slide or picture to the next.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum TransitionKind {
    /// Straight to the next.
    Cut,
    /// The next fades in over the last.
    #[default]
    Dissolve,
    /// The next slides in from the right, pushing the last off to the left.
    Push,
    /// The last fades to black over the first half, then the next fades up from black.
    FadeThroughBlack,
    /// An edge sweeps from left to right, uncovering the next where it has passed.
    Wipe,
}

/// A screen's transition and how long it takes.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Transition {
    pub kind: TransitionKind,
    pub ms: TransitionMs,
}

impl Default for Transition {
    fn default() -> Self {
        Self {
            kind: TransitionKind::Dissolve,
            ms: TransitionMs::default(),
        }
    }
}

impl Transition {
    /// Whether the screen goes straight to the next slide.
    #[must_use]
    pub fn cuts(self) -> bool {
        self.kind == TransitionKind::Cut || self.ms.get() == 0
    }
}

/// The screens that move between slides; the stage always cuts, so the people on stage read
/// the next words at once.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum MovingScreen {
    Audience,
    Stream,
}

/// Each screen's transition.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Transitions {
    pub audience: Transition,
    pub stream: Transition,
    /// How Clear takes the audience and stream screens to nothing, in its own time.
    #[serde(default)]
    pub clear: Transition,
}

impl Transitions {
    /// Each that moves as a dissolve in its own time, for a change under words that stay put.
    #[must_use]
    pub fn dissolving(self) -> Self {
        let soft = |transition: Transition| Transition {
            kind: if transition.cuts() {
                TransitionKind::Cut
            } else {
                TransitionKind::Dissolve
            },
            ..transition
        };
        Self {
            audience: soft(self.audience),
            stream: soft(self.stream),
            ..self
        }
    }

    #[must_use]
    pub fn of(self, screen: MovingScreen) -> Transition {
        match screen {
            MovingScreen::Audience => self.audience,
            MovingScreen::Stream => self.stream,
        }
    }

    #[must_use]
    pub fn with(self, screen: TransitionScreen, transition: Transition) -> Self {
        match screen {
            TransitionScreen::Audience => Self {
                audience: transition,
                ..self
            },
            TransitionScreen::Stream => Self {
                stream: transition,
                ..self
            },
            TransitionScreen::Clear => Self {
                clear: transition,
                ..self
            },
        }
    }
}

/// Whose transition `set_transition` changes: a moving screen's, or Clear's own.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum TransitionScreen {
    Audience,
    Stream,
    /// How Clear takes both moving screens to nothing.
    Clear,
}

/// Sets how one screen goes from slide to slide.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetTransition {
    pub screen: TransitionScreen,
    pub kind: TransitionKind,
    /// How long it takes, in milliseconds; 500 when left out, and ignored by a cut.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ms: Option<TransitionMs>,
}

/// One more audience screen besides the room and the stream: its layers and, when set, its theme.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AudienceScreen {
    pub id: crate::library::ScreenId,
    pub name: crate::library::Label,
    pub layers: Layers,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub theme: Option<crate::theme::ThemeId>,
}

/// The most extra audience screens a church can add beside the room and the stream.
pub const AUDIENCE_SCREENS_MAX: usize = 6;

/// Adds an extra audience screen, which starts showing every layer the room shows.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AddAudienceScreen {
    pub id: crate::library::ScreenId,
    pub name: crate::library::Label,
}

/// How the screens stand now.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Screens {
    pub look: Look,
    /// Extra audience screens, each with its own layers and theme; empty when there are none.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub audience_screens: Vec<AudienceScreen>,
    /// The theme the audience screen's words use; the song's or the church's when left out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience_theme: Option<crate::theme::ThemeId>,
    /// The theme the stream screen's words use; the settings stream theme when left out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream_theme: Option<crate::theme::ThemeId>,
    /// How the audience and stream screens go from one slide to the next.
    #[serde(default)]
    pub transitions: Transitions,
    /// Whether the audience and stream screens are held on the frame they showed when frozen.
    #[serde(default)]
    pub frozen: bool,
    /// The note for the stage; absent when there is none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub note: Option<NoteText>,
    /// The stage layout the stage screen uses; absent when it keeps its own arrangement.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stage_layout: Option<crate::library::StageLayoutId>,
    /// The stage layout the second stage screen uses; absent when it keeps its own arrangement.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stage_two_layout: Option<crate::library::StageLayoutId>,
    /// The test pattern each screen shows in place of what it draws; absent when none does.
    #[serde(default, skip_serializing_if = "Patterns::is_none")]
    pub patterns: Patterns,
}

impl Screens {
    #[must_use]
    pub fn is_default(&self) -> bool {
        *self == Self::default()
    }

    /// The stage layout `screen` uses; None when it keeps its own arrangement.
    #[must_use]
    pub const fn stage_layout_of(
        &self,
        screen: crate::stage::StageScreen,
    ) -> Option<&crate::library::StageLayoutId> {
        match screen {
            crate::stage::StageScreen::Stage => self.stage_layout.as_ref(),
            crate::stage::StageScreen::StageTwo => self.stage_two_layout.as_ref(),
        }
    }
}

/// A picture for lining up a projector or checking a feed end to end.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Pattern {
    /// White lines on black every sixteenth of the width, a border and a circle in the middle,
    /// for focus, keystone and the edges of the picture.
    Grid,
    /// Colour bars at 75% over a grey ramp from black to white, for colour and levels.
    Bars,
    /// Full white, for brightness and an even picture.
    White,
}

/// A screen a test pattern can go on.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum ScreenName {
    Audience,
    Stream,
    Stage,
}

/// The test pattern on each screen.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Patterns {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience: Option<Pattern>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream: Option<Pattern>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stage: Option<Pattern>,
}

impl Patterns {
    #[must_use]
    pub fn is_none(&self) -> bool {
        *self == Self::default()
    }

    #[must_use]
    pub fn on(&self, screen: ScreenName) -> Option<Pattern> {
        match screen {
            ScreenName::Audience => self.audience,
            ScreenName::Stream => self.stream,
            ScreenName::Stage => self.stage,
        }
    }

    pub fn set(&mut self, screen: ScreenName, pattern: Option<Pattern>) {
        *match screen {
            ScreenName::Audience => &mut self.audience,
            ScreenName::Stream => &mut self.stream,
            ScreenName::Stage => &mut self.stage,
        } = pattern;
    }
}

/// Puts a test pattern on one screen in place of what it draws, until it is taken off.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShowPattern {
    pub pattern: Pattern,
}

/// Where each output's picture sits on what shows it, and what fills the rest: the audience and
/// stage windows, NDI and DeckLink.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Outputs {
    #[serde(default, skip_serializing_if = "OutputFit::is_plain")]
    pub audience: OutputFit,
    #[serde(default, skip_serializing_if = "OutputFit::is_plain")]
    pub stage: OutputFit,
    #[serde(default, skip_serializing_if = "OutputFit::is_plain")]
    pub ndi: OutputFit,
    #[serde(default, skip_serializing_if = "OutputFit::is_plain")]
    pub decklink: OutputFit,
}

impl Outputs {
    #[must_use]
    pub fn is_plain(&self) -> bool {
        *self == Self::default()
    }

    #[must_use]
    pub fn of(&self, output: OutputName) -> &OutputFit {
        match output {
            OutputName::Audience => &self.audience,
            OutputName::Stage => &self.stage,
            OutputName::Ndi => &self.ndi,
            OutputName::Decklink => &self.decklink,
        }
    }
}

/// An output a picture is sent to.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum OutputName {
    Audience,
    Stage,
    Ndi,
    Decklink,
}

impl OutputName {
    pub const ALL: [Self; 4] = [Self::Audience, Self::Stage, Self::Ndi, Self::Decklink];
}

/// The largest share of the picture's width or height cut off one edge, in canvas pixels.
pub const CROP_MAX: u16 = 480;
/// How far the picture's middle moves from the output's, in canvas pixels either way.
pub const SHIFT_MAX: i16 = 1920;
pub const SCALE_MIN: u16 = 10;
pub const SCALE_MAX: u16 = 200;
/// The most an output's brightness, contrast or saturation changes either way, in percent.
pub const ADJUST_MAX: i8 = 100;

/// One output's picture: its size, where its middle sits, how much is cut off each edge, and the
/// back wall shown around it. Lengths are in pixels of the 1920 by 1080 canvas.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct OutputFit {
    /// The picture's size as a percentage of the output's; 100 fills it.
    #[serde(default = "full_scale")]
    #[schemars(range(min = 10, max = 200))]
    pub scale: u16,
    /// How far right of the output's middle the picture's middle sits.
    #[serde(default)]
    #[schemars(range(min = -1920, max = 1920))]
    pub x: i16,
    /// How far below the output's middle the picture's middle sits.
    #[serde(default)]
    #[schemars(range(min = -1920, max = 1920))]
    pub y: i16,
    #[serde(default, skip_serializing_if = "Crop::is_none")]
    pub crop: Crop,
    #[serde(default, skip_serializing_if = "ColourAdjust::is_plain")]
    pub colour: ColourAdjust,
    /// What shows around the picture and where its edges are cut; black without one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub wall: Option<Wall>,
    /// The part of the output that shows, back wall and all; the whole output without one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mask: Option<Mask>,
    #[serde(default, skip_serializing_if = "EdgeBlend::is_none")]
    pub blend: EdgeBlend,
}

fn full_scale() -> u16 {
    100
}

impl Default for OutputFit {
    fn default() -> Self {
        Self {
            scale: full_scale(),
            x: 0,
            y: 0,
            crop: Crop::default(),
            colour: ColourAdjust::default(),
            wall: None,
            mask: None,
            blend: EdgeBlend::default(),
        }
    }
}

impl OutputFit {
    #[must_use]
    pub fn is_plain(&self) -> bool {
        *self == Self::default()
    }

    /// Why the fit can't be used, if it can't.
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        if !(SCALE_MIN..=SCALE_MAX).contains(&self.scale) {
            return Some(format!(
                "an output's scale is {SCALE_MIN} to {SCALE_MAX} percent"
            ));
        }
        if [self.x, self.y]
            .into_iter()
            .any(|shift| !(-SHIFT_MAX..=SHIFT_MAX).contains(&shift))
        {
            return Some(format!(
                "an output's picture moves at most {SHIFT_MAX} pixels each way"
            ));
        }
        let Crop {
            left,
            right,
            top,
            bottom,
        } = self.crop;
        if [left, right, top, bottom]
            .into_iter()
            .any(|edge| edge > CROP_MAX)
        {
            return Some(format!("at most {CROP_MAX} pixels come off one edge"));
        }
        let ColourAdjust {
            brightness,
            contrast,
            saturation,
        } = self.colour;
        if [brightness, contrast, saturation]
            .into_iter()
            .any(|change| !(-ADJUST_MAX..=ADJUST_MAX).contains(&change))
        {
            return Some(format!(
                "an output's brightness, contrast and saturation change by at most {ADJUST_MAX} percent"
            ));
        }
        self.mask
            .as_ref()
            .and_then(Mask::fault)
            .or_else(|| self.blend.fault())
    }
}

/// The canvas every output is drawn on, in pixels.
pub const CANVAS_WIDTH: u16 = 1920;
pub const CANVAS_HEIGHT: u16 = 1080;
/// The narrowest a mask's box is, in canvas pixels.
pub const MASK_SIDE_MIN: u16 = 8;
pub const MASK_POINTS_MAX: usize = 64;

/// The shape of an output that shows, in pixels of the 1920 by 1080 canvas; the rest of the
/// output is black, or clear on a keyed output.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "shape", rename_all = "snake_case", deny_unknown_fields)]
pub enum Mask {
    Rectangle {
        area: MaskArea,
    },
    RoundedRectangle {
        area: MaskArea,
        /// How far each corner is rounded; at most half the box's shorter side.
        radius: u16,
    },
    Ellipse {
        area: MaskArea,
    },
    /// A shape drawn corner by corner, 3 to 64 of them, in the order they join.
    Polygon {
        points: Vec<MaskPoint>,
    },
}

/// A mask's box: its left and top edges and its size.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MaskArea {
    #[schemars(range(max = 1920))]
    pub left: u16,
    #[schemars(range(max = 1080))]
    pub top: u16,
    #[schemars(range(min = 8, max = 1920))]
    pub width: u16,
    #[schemars(range(min = 8, max = 1080))]
    pub height: u16,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MaskPoint {
    #[schemars(range(max = 1920))]
    pub x: u16,
    #[schemars(range(max = 1080))]
    pub y: u16,
}

impl Mask {
    /// Why the mask can't be used, if it can't.
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        match self {
            Self::Rectangle { area } | Self::Ellipse { area } => area.fault(),
            Self::RoundedRectangle { area, radius } => area.fault().or_else(|| {
                (*radius > area.width.min(area.height) / 2).then(|| {
                    "a mask's corners are rounded by at most half its shorter side".to_owned()
                })
            }),
            Self::Polygon { points } => {
                if !(3..=MASK_POINTS_MAX).contains(&points.len()) {
                    return Some(format!("a drawn mask has 3 to {MASK_POINTS_MAX} corners"));
                }
                if points
                    .iter()
                    .any(|point| point.x > CANVAS_WIDTH || point.y > CANVAS_HEIGHT)
                {
                    return Some(format!(
                        "a mask's corners are inside the {CANVAS_WIDTH} by {CANVAS_HEIGHT} canvas"
                    ));
                }
                let twice_area: i64 = points
                    .iter()
                    .zip(points.iter().cycle().skip(1))
                    .map(|(a, b)| i64::from(a.x) * i64::from(b.y) - i64::from(b.x) * i64::from(a.y))
                    .sum();
                (twice_area == 0).then(|| "a drawn mask's corners enclose nothing".to_owned())
            }
        }
    }
}

impl MaskArea {
    fn fault(self) -> Option<String> {
        if self.width < MASK_SIDE_MIN || self.height < MASK_SIDE_MIN {
            return Some(format!(
                "a mask is at least {MASK_SIDE_MIN} pixels each way"
            ));
        }
        let right = u32::from(self.left) + u32::from(self.width);
        let bottom = u32::from(self.top) + u32::from(self.height);
        (right > u32::from(CANVAS_WIDTH) || bottom > u32::from(CANVAS_HEIGHT))
            .then(|| format!("a mask is inside the {CANVAS_WIDTH} by {CANVAS_HEIGHT} canvas"))
    }
}

/// Canvas pixels cut off each edge of an output's picture.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Crop {
    #[serde(default)]
    #[schemars(range(max = 480))]
    pub left: u16,
    #[serde(default)]
    #[schemars(range(max = 480))]
    pub right: u16,
    #[serde(default)]
    #[schemars(range(max = 480))]
    pub top: u16,
    #[serde(default)]
    #[schemars(range(max = 480))]
    pub bottom: u16,
}

impl Crop {
    #[must_use]
    pub fn is_none(&self) -> bool {
        *self == Self::default()
    }
}

/// The most an output fades over at its left or right edge, and at its top or bottom: half the
/// canvas each way.
pub const BLEND_ACROSS_MAX: u16 = 960;
pub const BLEND_DOWN_MAX: u16 = 540;
pub const BLEND_GAMMA_MIN: u8 = 10;
pub const BLEND_GAMMA_MAX: u8 = 30;

/// Canvas pixels an output fades to black over at each edge, so where two projectors overlap the
/// two pictures add up to one: each fades out across the overlap as the other fades in.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct EdgeBlend {
    #[serde(default)]
    #[schemars(range(max = 960))]
    pub left: u16,
    #[serde(default)]
    #[schemars(range(max = 960))]
    pub right: u16,
    #[serde(default)]
    #[schemars(range(max = 540))]
    pub top: u16,
    #[serde(default)]
    #[schemars(range(max = 540))]
    pub bottom: u16,
    /// The projectors' gamma in tenths, 22 for most. Raise it when the overlap looks dark and
    /// lower it when it looks bright.
    #[serde(default = "blend_gamma")]
    #[schemars(range(min = 10, max = 30))]
    pub gamma: u8,
}

fn blend_gamma() -> u8 {
    22
}

impl Default for EdgeBlend {
    fn default() -> Self {
        Self {
            left: 0,
            right: 0,
            top: 0,
            bottom: 0,
            gamma: blend_gamma(),
        }
    }
}

impl EdgeBlend {
    #[must_use]
    pub fn is_none(&self) -> bool {
        *self == Self::default()
    }

    /// Why the blend can't be used, if it can't.
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        if self.left.max(self.right) > BLEND_ACROSS_MAX
            || self.top.max(self.bottom) > BLEND_DOWN_MAX
        {
            return Some(format!(
                "an output fades over at most {BLEND_ACROSS_MAX} pixels at its left or right edge and {BLEND_DOWN_MAX} at its top or bottom"
            ));
        }
        (!(BLEND_GAMMA_MIN..=BLEND_GAMMA_MAX).contains(&self.gamma)).then(|| {
            format!("an edge blend's gamma is {BLEND_GAMMA_MIN} to {BLEND_GAMMA_MAX} tenths")
        })
    }
}

/// How an output's colour differs from the picture as drawn, each in percent, as a CSS filter
/// changes it: 0 leaves it alone.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ColourAdjust {
    /// -100 is black and 100 twice as bright.
    #[serde(default)]
    #[schemars(range(min = -100, max = 100))]
    pub brightness: i8,
    /// -100 is flat grey and 100 twice the contrast, about the middle grey.
    #[serde(default)]
    #[schemars(range(min = -100, max = 100))]
    pub contrast: i8,
    /// -100 is black and white and 100 twice as colourful.
    #[serde(default)]
    #[schemars(range(min = -100, max = 100))]
    pub saturation: i8,
}

impl ColourAdjust {
    #[must_use]
    pub fn is_plain(&self) -> bool {
        *self == Self::default()
    }
}

/// An output's back wall: a colour, or a picture from Media filling the output, a video showing
/// its poster frame.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Wall {
    Colour { colour: crate::theme::Rgb },
    Media { media: crate::library::MediaId },
}

pub(crate) const FREEZE: Operation = Operation {
    id: "live_freeze",
    path: "/v1/live/freeze",
    scope: Scope::LiveControl,
    cli: "live freeze",
    summary: "Hold the audience and stream screens on the frame they show, while the stage follows what goes live",
};
pub(crate) const UNFREEZE: Operation = Operation {
    id: "live_unfreeze",
    path: "/v1/live/unfreeze",
    scope: Scope::LiveControl,
    cli: "live unfreeze",
    summary: "Let the audience and stream screens show what is live again",
};
pub(crate) const SET_LOOK: Operation = Operation {
    id: "live_set_look",
    path: "/v1/live/set-look",
    scope: Scope::LiveControl,
    cli: "live look",
    summary: "Choose what the audience, stream and stage screens show; a screen left out keeps what it shows",
};
pub(crate) const SET_TRANSITION: Operation = Operation {
    id: "live_set_transition",
    path: "/v1/live/set-transition",
    scope: Scope::LiveControl,
    cli: "live transition",
    summary: "Choose how the audience or stream screen goes from one slide or picture to the next: cut, dissolve or push",
};
pub(crate) const STAGE_NOTE: Operation = Operation {
    id: "live_stage_note",
    path: "/v1/live/stage-note",
    scope: Scope::LiveControl,
    cli: "stage note",
    summary: "Put a message on the stage screen for the people on stage, over the words or, while its look is notes, in place of them",
};
pub(crate) const CLEAR_STAGE_NOTE: Operation = Operation {
    id: "live_clear_stage_note",
    path: "/v1/live/clear-stage-note",
    scope: Scope::LiveControl,
    cli: "stage clear-note",
    summary: "Take the note off the stage screen",
};

/// Holds the audience and stream screens on the frame they show now.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Freeze {}

/// Lets the audience and stream screens show what is live again.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Unfreeze {}

/// Puts a note on the stage screen for the people on stage, such as "wrap up in 5".
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StageNote {
    pub text: NoteText,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ClearStageNote {}

/// Slide words that draw something.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct NoteText(SlideText);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("a note is slide words that show something; take a note away with stage clear-note")]
pub struct NoteError;

impl NoteText {
    #[must_use]
    pub fn as_str(&self) -> &str {
        self.0.as_str()
    }
}

impl TryFrom<String> for NoteText {
    type Error = NoteError;

    fn try_from(text: String) -> Result<Self, NoteError> {
        if !shows_something(&text) {
            return Err(NoteError);
        }
        SlideText::try_from(text).map(Self).map_err(|_| NoteError)
    }
}

impl From<NoteText> for String {
    fn from(text: NoteText) -> Self {
        text.0.into()
    }
}

impl JsonSchema for NoteText {
    fn schema_name() -> Cow<'static, str> {
        "NoteText".into()
    }

    fn json_schema(generator: &mut SchemaGenerator) -> Schema {
        let mut schema = SlideText::json_schema(generator);
        schema.insert("minLength".into(), json!(1));
        schema
    }
}

/// How long each output shows its name after an identify.
pub const IDENTIFY_MS: u64 = 5000;

/// The outputs now showing their own names, and when the names come off.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Identified {
    /// When the names come off, in milliseconds since the Unix epoch on the engine's clock.
    pub until: u64,
    /// The name each output shows, such as Audience, Stage or Audience · NDI Sanctuary.
    pub outputs: Vec<String>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let state = generator.subschema_for::<crate::State>().to_value();
    let screen = json!([{ "name": "screen", "in": "path", "required": true, "schema": generator.subschema_for::<ScreenName>().to_value() }]);
    let ok = json!({
        "200": { "description": "How the screens stand now", "content": { "application/json": { "schema": state } } },
        "default": problems,
    });
    paths.insert(
        routes::SCREEN_PATTERN.into(),
        json!({
            "post": {
                "operationId": "screen_pattern",
                "summary": "Put a test pattern on one screen in place of what it draws: grid, bars or white; the other screens carry on",
                "x-scope": "live:control",
                "x-cli": "screens pattern",
                "parameters": screen,
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<ShowPattern>().to_value() } } },
                "responses": ok,
            },
            "delete": {
                "operationId": "screen_pattern_off",
                "summary": "Take the test pattern off one screen, so it draws what is live again",
                "x-scope": "live:control",
                "x-cli": "screens pattern",
                "parameters": screen,
                "responses": ok,
            },
        }),
    );
    let extra_id = json!([{ "name": "id", "in": "path", "required": true, "schema": generator.subschema_for::<crate::library::ScreenId>().to_value() }]);
    paths.insert(
        routes::AUDIENCE_SCREENS.into(),
        json!({
            "get": {
                "operationId": "audience_screens",
                "summary": "List the extra audience screens, each with the layers and theme it shows",
                "x-scope": "live:view",
                "x-cli": "screens audience list",
                "responses": ok,
            },
            "post": {
                "operationId": "audience_screen_add",
                "summary": "Add an audience screen that a look can send its own layers and theme to",
                "x-scope": "outputs:admin",
                "x-cli": "screens audience add",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<AddAudienceScreen>().to_value() } } },
                "responses": ok,
            },
        }),
    );
    paths.insert(
        routes::AUDIENCE_SCREEN.into(),
        json!({
            "put": {
                "operationId": "audience_screen_choose",
                "summary": "Put an extra audience screen on a display, in a window, or nowhere",
                "x-scope": "outputs:admin",
                "x-cli": "screens audience display",
                "parameters": extra_id,
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<crate::displays::AudienceScreenChoice>().to_value() } } },
                "responses": ok,
            },
            "delete": {
                "operationId": "audience_screen_delete",
                "summary": "Take an extra audience screen away; looks that named it keep their other screens",
                "x-scope": "outputs:admin",
                "x-cli": "screens audience delete",
                "parameters": extra_id,
                "responses": ok,
            },
        }),
    );
    paths.insert(
        routes::AUDIENCE_SCREEN_FRAME.into(),
        json!({ "get": {
            "operationId": "audience_screen_frame",
            "summary": "Capture an extra audience screen as it looks now",
            "x-scope": "live:view",
            "x-cli": "screens audience frame",
            "parameters": extra_id.as_array().cloned().into_iter().flatten().chain(frame_queries().as_array().cloned().into_iter().flatten()).collect::<Vec<_>>(),
            "responses": {
                "200": { "description": "The frame", "content": { "image/png": { "schema": { "type": "string", "contentMediaType": "image/png" } } } },
                "default": problems,
            },
        }}),
    );
    paths.insert(
        routes::SCREENS_IDENTIFY.into(),
        json!({ "post": {
            "operationId": "screens_identify",
            "summary": "Put each output's name on it for 5 seconds, so the booth can see which screen, DeckLink output and NDI sender is which",
            "x-scope": "live:control",
            "x-cli": "screens identify",
            "responses": {
                "202": {
                    "description": "The names are up",
                    "content": { "application/json": { "schema": generator.subschema_for::<Identified>().to_value() } },
                },
                "default": problems,
            },
        }}),
    );
    let png = json!({ "type": "string", "contentMediaType": "image/png" });
    paths.insert(
        routes::STREAM_FRAME.into(),
        json!({ "get": {
            "operationId": "stream_frame",
            "summary": "Capture the stream screen as it looks now",
            "x-scope": "live:view",
            "x-cli": "frame --screen stream",
            "parameters": frame_queries(),
            "responses": {
                "200": { "description": "The frame", "content": { "image/png": { "schema": png } } },
                "default": problems,
            },
        }}),
    );
}

/// What a frame route is asked for.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct FrameQuery {
    /// Only a screen that has finished moving to the live slide: while it still moves, the
    /// engine answers `still_moving` rather than a picture holding both slides.
    #[serde(default)]
    pub settled: bool,
    /// About how many pixels wide the picture will be shown, for one read again and again.
    #[serde(default)]
    pub width: Option<u32>,
}

/// The queries a frame route takes, as the API document lists them.
#[must_use]
pub fn frame_queries() -> Value {
    json!([{
        "name": "settled",
        "in": "query",
        "required": false,
        "description": "Only a screen that has finished moving to the live slide; while it still moves, the engine answers still_moving",
        "schema": { "type": "boolean", "default": false },
    }, {
        "name": "width",
        "in": "query",
        "required": false,
        "description": "About how many pixels wide the picture will be shown. The engine may send a wider one, up to the screen's own size",
        "schema": { "type": "integer", "format": "uint32", "minimum": 0 },
    }])
}
