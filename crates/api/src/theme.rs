use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::error::Category;

pub const THEME_ID_MAX_CHARS: usize = 40;
pub const THEME_NAME_MAX_CHARS: usize = 80;
pub const THEME_NAME_MAX_MARKS: usize = 2;
pub const FONT_SIZE_MIN: u16 = 16;
pub const FONT_SIZE_MAX: u16 = 240;
pub const LINE_SPACING_MIN: u16 = 80;
pub const LINE_SPACING_MAX: u16 = 300;
pub const MARGIN_MAX: u16 = 480;
pub const EFFECT_SIZE_MAX: u16 = 40;
pub const EFFECT_OFFSET_MAX: i16 = 40;
pub const THEME_FILE_MAX_BYTES: u64 = 64 * 1024;
pub const USER_THEMES_MAX: usize = 200;

/// How words look on the audience screens: the background, and the font, size, colour and place
/// of the text. Sizes are pixels on a 1920 by 1080 canvas and scale with the screen.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Theme {
    pub id: ThemeId,
    pub name: ThemeName,
    pub background: Rgb,
    pub text: TextStyle,
    /// Which slides of a song show its copyright line along the bottom: title, author,
    /// copyright, CCLI song number and the church's licence number. Left out, none do.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub copyright: Option<CopyrightOn>,
    /// Shows a song's second language under its words, in this size and colour. Left out, the
    /// words show alone.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub translation: Option<TranslationStyle>,
    /// The theme's own boxes of words, text, shapes and pictures, drawn on every slide shown in it
    /// that has no boxes of its own. Left out, the words fill the theme's margin.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub items: Option<crate::layouts::Items>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum CopyrightOn {
    First,
    Last,
    Every,
}

/// How a song's second language looks under its words: usually smaller, or in another colour.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TranslationStyle {
    pub size: FontSize,
    pub color: Rgb,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(try_from = "TextStyleFields")]
pub struct TextStyle {
    pub color: Rgb,
    pub font: FontFamily,
    /// A font installed on the engine's computer, by family name, used in place of `font`; where
    /// that computer lacks it, the words show in `font`.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub font_name: Option<FontName>,
    pub size: FontSize,
    pub align: Align,
    pub position: Position,
    pub margin: Margin,
    #[serde(skip_serializing_if = "TextEffects::is_none")]
    pub effects: TextEffects,
    #[serde(default, skip_serializing_if = "is_false")]
    pub bold: bool,
    #[serde(default, skip_serializing_if = "is_false")]
    pub italic: bool,
    /// Shows the words in capitals, however they were typed.
    #[serde(default, skip_serializing_if = "is_false")]
    pub all_caps: bool,
    /// Left out, each line is 125% of the font size high.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub line_spacing: Option<LineSpacing>,
}

#[allow(clippy::trivially_copy_pass_by_ref)]
fn is_false(on: &bool) -> bool {
    !*on
}

impl TextStyle {
    /// Each line's height as a multiple of the font size.
    #[must_use]
    pub fn spacing(&self) -> f32 {
        self.line_spacing.map_or(LINE_SPACING, LineSpacing::factor)
    }
}

/// What sets the words apart from a busy background, such as a moving video: a drop shadow, an
/// outline round each letter and a soft glow behind them. Each is optional, and a theme without
/// any leaves `effects` out.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TextEffects {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shadow: Option<Shadow>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub outline: Option<Outline>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub glow: Option<Glow>,
}

impl TextEffects {
    #[must_use]
    pub fn is_none(&self) -> bool {
        *self == Self::default()
    }
}

/// A copy of the words in `color`, moved `x` pixels right and `y` pixels down, behind them.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Shadow {
    pub color: Rgb,
    pub x: EffectOffset,
    pub y: EffectOffset,
}

/// A line `width` pixels wide in `color` round each letter.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Outline {
    pub color: Rgb,
    pub width: EffectSize,
}

/// A soft light in `color` behind the words, fading out over `radius` pixels.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Glow {
    pub color: Rgb,
    pub radius: EffectSize,
}

/// The canvas's width with no display to follow, and the stage screen's always.
pub const CANVAS_WIDTH: u32 = 1920;
pub const CANVAS_HEIGHT: u32 = 1080;
/// The audience canvas is square at its narrowest, for a portrait display.
pub const CANVAS_WIDTH_MIN: u32 = CANVAS_HEIGHT;
/// The audience canvas is four times as wide as it is high at its widest, for an LED wall.
pub const CANVAS_WIDTH_MAX: u32 = 4 * CANVAS_HEIGHT;

/// The audience canvas's width for a `width` by `height` display: 1080 high with the display's
/// shape, an even number of pixels from square to four times as wide as high.
#[must_use]
pub fn canvas_width_for(width: u32, height: u32) -> u32 {
    if width == 0 || height == 0 {
        return CANVAS_WIDTH;
    }
    let wide =
        (u64::from(CANVAS_HEIGHT) * u64::from(width) + u64::from(height) / 2) / u64::from(height);
    let even = u32::try_from(wide / 2 * 2).unwrap_or(CANVAS_WIDTH_MAX);
    even.clamp(CANVAS_WIDTH_MIN, CANVAS_WIDTH_MAX)
}
pub const LINE_SPACING: f32 = 1.25;

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(rename = "TextStyle")]
struct TextStyleFields {
    color: Rgb,
    font: FontFamily,
    #[serde(default)]
    font_name: Option<FontName>,
    size: FontSize,
    align: Align,
    position: Position,
    margin: Margin,
    #[serde(default)]
    effects: TextEffects,
    #[serde(default)]
    bold: bool,
    #[serde(default)]
    italic: bool,
    #[serde(default)]
    all_caps: bool,
    #[serde(default)]
    line_spacing: Option<LineSpacing>,
}

impl TryFrom<TextStyleFields> for TextStyle {
    type Error = ThemeError;

    fn try_from(fields: TextStyleFields) -> Result<Self, ThemeError> {
        let size = fields.size.get();
        let margin = fields.margin.get();
        let spacing = fields
            .line_spacing
            .map_or(LINE_SPACING, LineSpacing::factor);
        let needed = 2.0 * f64::from(margin) + f64::from(size) * f64::from(spacing);
        if needed > f64::from(CANVAS_HEIGHT) {
            return Err(ThemeError::NoRoom { size, margin });
        }
        Ok(Self {
            color: fields.color,
            font: fields.font,
            font_name: fields.font_name,
            size: fields.size,
            align: fields.align,
            position: fields.position,
            margin: fields.margin,
            effects: fields.effects,
            bold: fields.bold,
            italic: fields.italic,
            all_caps: fields.all_caps,
            line_spacing: fields.line_spacing,
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ThemeList {
    pub themes: Vec<Theme>,
}

/// The fonts a theme can use, each bundled with the engine under the SIL Open Font License, so
/// a theme looks the same on every computer and never names a font someone has to buy.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum FontFamily {
    /// Mona Sans
    Sans,
    /// Source Serif 4
    Serif,
    /// DM Mono
    Monospace,
}

/// One theme in a file of its own, to carry between engines: `livepresenter theme export` writes
/// it and `livepresenter theme import` reads it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ThemeFile {
    pub format: ThemeFileFormat,
    pub theme: Theme,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub enum ThemeFileFormat {
    #[serde(rename = "livepresenter-theme/1")]
    V1,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Align {
    Left,
    Center,
    Right,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Position {
    Top,
    Middle,
    Bottom,
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum ThemeError {
    #[error(
        "a theme id is 1 to {THEME_ID_MAX_CHARS} lowercase letters, digits and dashes, starting with a letter or digit"
    )]
    Id,
    #[error(
        "a theme name is 1 to {THEME_NAME_MAX_CHARS} letters, digits, spaces and punctuation, with no space at either end"
    )]
    Name,
    #[error("a theme name has at most {THEME_NAME_MAX_MARKS} accents or other marks on one letter")]
    Marks,
    #[error(
        "a font name is 1 to {FONT_NAME_MAX_CHARS} letters, digits, spaces and - _ . & ' ( ) + ,, with no space at either end"
    )]
    FontName,
    #[error("a colour is written #rrggbb, such as #0b1d3a")]
    Color,
    #[error("a font size is {FONT_SIZE_MIN} to {FONT_SIZE_MAX} pixels")]
    FontSize,
    #[error("a margin is 0 to {MARGIN_MAX} pixels")]
    Margin,
    #[error("an outline's width or a glow's radius is 1 to {EFFECT_SIZE_MAX} pixels")]
    EffectSize,
    #[error("a shadow moves the words at most {EFFECT_OFFSET_MAX} pixels each way")]
    EffectOffset,
    #[error("a line spacing is {LINE_SPACING_MIN} to {LINE_SPACING_MAX} percent of the font size")]
    LineSpacing,
    #[error(
        "a margin of {margin} leaves no room for one line of size {size}: twice the margin plus {LINE_SPACING} times the size must fit in {CANVAS_HEIGHT} pixels"
    )]
    NoRoom { size: u16, margin: u16 },
}

impl ThemeError {
    /// The fixed messages, which quote nothing from the input they refused.
    pub fn rules() -> impl Iterator<Item = String> {
        [
            Self::Id,
            Self::Name,
            Self::Marks,
            Self::Color,
            Self::FontSize,
            Self::Margin,
            Self::EffectSize,
            Self::EffectOffset,
            Self::LineSpacing,
        ]
        .iter()
        .map(ToString::to_string)
    }
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct ThemeId(String);

impl ThemeId {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }

    /// The theme words use when a command names none.
    #[must_use]
    pub fn plain() -> Self {
        Self(DEFAULT_THEME.to_owned())
    }
}

impl TryFrom<String> for ThemeId {
    type Error = ThemeError;

    fn try_from(id: String) -> Result<Self, Self::Error> {
        let mut chars = id.chars();
        let first_ok = chars
            .next()
            .is_some_and(|c| c.is_ascii_lowercase() || c.is_ascii_digit());
        let rest_ok = chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-');
        if first_ok && rest_ok && id.len() <= THEME_ID_MAX_CHARS {
            Ok(Self(id))
        } else {
            Err(ThemeError::Id)
        }
    }
}

impl From<ThemeId> for String {
    fn from(id: ThemeId) -> Self {
        id.0
    }
}

impl JsonSchema for ThemeId {
    fn schema_name() -> Cow<'static, str> {
        "ThemeId".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "pattern": "^[a-z0-9][a-z0-9-]{0,39}$",
            "description": "A theme's id, such as lyrics",
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct ThemeName(String);

const NAME_PUNCTUATION: [char; 7] = ['‘', '’', '“', '”', '–', '—', '…'];

impl ThemeName {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl TryFrom<String> for ThemeName {
    type Error = ThemeError;

    fn try_from(name: String) -> Result<Self, Self::Error> {
        let count = name.chars().count();
        let readable = name.chars().all(|c| {
            (c.is_alphanumeric() && !crate::auth::INVISIBLE_LETTERS.contains(&c))
                || c == ' '
                || c.is_ascii_punctuation()
                || NAME_PUNCTUATION.contains(&c)
        });
        if !(1..=THEME_NAME_MAX_CHARS).contains(&count) || !readable || name.trim() != name {
            return Err(ThemeError::Name);
        }
        let mut marks = 0;
        for c in name.chars() {
            marks = if unicode_normalization::char::is_combining_mark(c) {
                marks + 1
            } else {
                0
            };
            if marks > THEME_NAME_MAX_MARKS {
                return Err(ThemeError::Marks);
            }
        }
        Ok(Self(name))
    }
}

/// An installed font's family name, such as Avenir Next.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct FontName(String);

pub const FONT_NAME_MAX_CHARS: usize = 80;
const FONT_NAME_PUNCTUATION: [char; 9] = [' ', '-', '_', '.', '&', '\'', '(', ')', '+'];

impl FontName {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl TryFrom<String> for FontName {
    type Error = ThemeError;

    fn try_from(name: String) -> Result<Self, Self::Error> {
        let count = name.chars().count();
        let readable = name.chars().all(|c| {
            (c.is_alphanumeric() && !crate::auth::INVISIBLE_LETTERS.contains(&c))
                || FONT_NAME_PUNCTUATION.contains(&c)
                || c == ','
        });
        if !(1..=FONT_NAME_MAX_CHARS).contains(&count) || !readable || name.trim() != name {
            return Err(ThemeError::FontName);
        }
        Ok(Self(name))
    }
}

impl From<FontName> for String {
    fn from(name: FontName) -> Self {
        name.0
    }
}

impl JsonSchema for FontName {
    fn schema_name() -> Cow<'static, str> {
        "FontName".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "minLength": 1,
            "maxLength": FONT_NAME_MAX_CHARS,
            "pattern": "^(?! )(?!.*[\\u115F\\u1160\\u3164\\uFFA0])[\\p{Alphabetic}\\p{N} _.&'()+,-]+(?<! )$",
            "description": "An installed font's family name, such as Avenir Next",
        })
    }
}

/// The fonts installed on the engine's computer, by family name, that a theme can use.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct FontList {
    pub fonts: Vec<FontName>,
}

impl From<ThemeName> for String {
    fn from(name: ThemeName) -> Self {
        name.0
    }
}

impl JsonSchema for ThemeName {
    fn schema_name() -> Cow<'static, str> {
        "ThemeName".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "minLength": 1,
            "maxLength": THEME_NAME_MAX_CHARS,
            "pattern": "^(?! )(?!.*[\\u115F\\u1160\\u3164\\uFFA0])(?!.*\\p{M}{3})[\\p{Alphabetic}\\p{N} !-/:-@\\[-`{-~‘’“”–—…]+(?<! )$",
            "description": "A theme's name as people see it: letters, digits, spaces and punctuation, with at most 2 marks on one letter",
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct Rgb(pub [u8; 3]);

impl TryFrom<String> for Rgb {
    type Error = ThemeError;

    fn try_from(text: String) -> Result<Self, Self::Error> {
        let hex = text.strip_prefix('#').ok_or(ThemeError::Color)?;
        if hex.len() != 6 || !hex.chars().all(|c| c.is_ascii_hexdigit()) {
            return Err(ThemeError::Color);
        }
        let channel = |at: usize| {
            hex.get(at..at + 2)
                .and_then(|pair| u8::from_str_radix(pair, 16).ok())
                .ok_or(ThemeError::Color)
        };
        Ok(Self([channel(0)?, channel(2)?, channel(4)?]))
    }
}

impl From<Rgb> for String {
    fn from(Rgb([r, g, b]): Rgb) -> Self {
        format!("#{r:02x}{g:02x}{b:02x}")
    }
}

impl JsonSchema for Rgb {
    fn schema_name() -> Cow<'static, str> {
        "Rgb".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "pattern": "^#[0-9a-fA-F]{6}$",
            "description": "An sRGB colour written #rrggbb",
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct FontSize(u16);

impl FontSize {
    #[must_use]
    pub fn get(self) -> u16 {
        self.0
    }
}

impl TryFrom<u16> for FontSize {
    type Error = ThemeError;

    fn try_from(size: u16) -> Result<Self, Self::Error> {
        if (FONT_SIZE_MIN..=FONT_SIZE_MAX).contains(&size) {
            Ok(Self(size))
        } else {
            Err(ThemeError::FontSize)
        }
    }
}

impl From<FontSize> for u16 {
    fn from(size: FontSize) -> Self {
        size.0
    }
}

impl JsonSchema for FontSize {
    fn schema_name() -> Cow<'static, str> {
        "FontSize".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": FONT_SIZE_MIN,
            "maximum": FONT_SIZE_MAX,
            "description": "Pixels on a 1920 by 1080 canvas",
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct Margin(u16);

impl Margin {
    #[must_use]
    pub fn get(self) -> u16 {
        self.0
    }
}

impl TryFrom<u16> for Margin {
    type Error = ThemeError;

    fn try_from(margin: u16) -> Result<Self, Self::Error> {
        if margin <= MARGIN_MAX {
            Ok(Self(margin))
        } else {
            Err(ThemeError::Margin)
        }
    }
}

impl From<Margin> for u16 {
    fn from(margin: Margin) -> Self {
        margin.0
    }
}

impl JsonSchema for Margin {
    fn schema_name() -> Cow<'static, str> {
        "Margin".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": 0,
            "maximum": MARGIN_MAX,
            "description": "Pixels kept clear at each edge of a 1920 by 1080 canvas",
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct EffectSize(u16);

impl EffectSize {
    #[must_use]
    pub fn get(self) -> u16 {
        self.0
    }
}

impl TryFrom<u16> for EffectSize {
    type Error = ThemeError;

    fn try_from(size: u16) -> Result<Self, Self::Error> {
        if (1..=EFFECT_SIZE_MAX).contains(&size) {
            Ok(Self(size))
        } else {
            Err(ThemeError::EffectSize)
        }
    }
}

impl From<EffectSize> for u16 {
    fn from(size: EffectSize) -> Self {
        size.0
    }
}

impl JsonSchema for EffectSize {
    fn schema_name() -> Cow<'static, str> {
        "EffectSize".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": 1,
            "maximum": EFFECT_SIZE_MAX,
            "description": "Pixels on a 1920 by 1080 canvas",
        })
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "i16", into = "i16")]
pub struct EffectOffset(i16);

impl EffectOffset {
    #[must_use]
    pub fn get(self) -> i16 {
        self.0
    }
}

impl TryFrom<i16> for EffectOffset {
    type Error = ThemeError;

    fn try_from(offset: i16) -> Result<Self, Self::Error> {
        if (-EFFECT_OFFSET_MAX..=EFFECT_OFFSET_MAX).contains(&offset) {
            Ok(Self(offset))
        } else {
            Err(ThemeError::EffectOffset)
        }
    }
}

impl From<EffectOffset> for i16 {
    fn from(offset: EffectOffset) -> Self {
        offset.0
    }
}

impl JsonSchema for EffectOffset {
    fn schema_name() -> Cow<'static, str> {
        "EffectOffset".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": -EFFECT_OFFSET_MAX,
            "maximum": EFFECT_OFFSET_MAX,
            "description": "Pixels on a 1920 by 1080 canvas: right or down when positive",
        })
    }
}

/// Each line's height as a percent of the font size.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct LineSpacing(u16);

impl LineSpacing {
    #[must_use]
    pub fn get(self) -> u16 {
        self.0
    }

    #[must_use]
    pub fn factor(self) -> f32 {
        f32::from(self.0) / 100.0
    }
}

impl TryFrom<u16> for LineSpacing {
    type Error = ThemeError;

    fn try_from(percent: u16) -> Result<Self, Self::Error> {
        if (LINE_SPACING_MIN..=LINE_SPACING_MAX).contains(&percent) {
            Ok(Self(percent))
        } else {
            Err(ThemeError::LineSpacing)
        }
    }
}

impl From<LineSpacing> for u16 {
    fn from(spacing: LineSpacing) -> Self {
        spacing.0
    }
}

impl JsonSchema for LineSpacing {
    fn schema_name() -> Cow<'static, str> {
        "LineSpacing".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": LINE_SPACING_MIN,
            "maximum": LINE_SPACING_MAX,
            "description": "Each line's height as a percent of the font size",
        })
    }
}

/// Says what's wrong with a theme, themes or token file without quoting it: serde's messages repeat
/// the file's text, which may be a secret or a terminal escape when the path was a mistake.
#[must_use]
pub fn file_fault(error: &serde_json::Error) -> String {
    let message = error.to_string();
    let message = message
        .rsplit_once(" at line ")
        .map_or(message.as_str(), |(head, _)| head);
    let ours = ThemeError::rules().any(|rule| message.starts_with(&rule))
        || ["missing field `", "duplicate field `", "a margin of "]
            .iter()
            .any(|prefix| message.starts_with(prefix));
    match error.classify() {
        Category::Data if ours => message.to_owned(),
        Category::Data => "a field or value isn't one the file can hold".to_owned(),
        Category::Syntax | Category::Eof => "it isn't valid JSON".to_owned(),
        Category::Io => "it couldn't be read".to_owned(),
    }
}

const DEFAULT_THEME: &str = "plain";

/// The themes every engine ships with. They can't be changed or removed, so a show file that
/// names one always renders.
#[must_use]
pub fn starter_pack() -> Vec<Theme> {
    STARTER
        .into_iter()
        .map(
            |(id, name, [background, color], font, size, align, position, margin)| Theme {
                id: ThemeId(id.to_owned()),
                name: ThemeName(name.to_owned()),
                background: Rgb(background),
                text: TextStyle {
                    color: Rgb(color),
                    font,
                    font_name: None,
                    size: FontSize(size),
                    align,
                    position,
                    margin: Margin(margin),
                    effects: TextEffects::default(),
                    bold: false,
                    italic: false,
                    all_caps: false,
                    line_spacing: None,
                },
                copyright: None,
                translation: None,
                items: None,
            },
        )
        .collect()
}

type StarterRow = (
    &'static str,
    &'static str,
    [[u8; 3]; 2],
    FontFamily,
    u16,
    Align,
    Position,
    u16,
);

const STARTER: [StarterRow; 9] = [
    (
        DEFAULT_THEME,
        "Plain",
        [[0, 0, 0], [255, 255, 255]],
        FontFamily::Sans,
        88,
        Align::Center,
        Position::Middle,
        120,
    ),
    (
        "lyrics",
        "Lyrics",
        [[11, 29, 58], [255, 255, 255]],
        FontFamily::Sans,
        96,
        Align::Center,
        Position::Middle,
        160,
    ),
    (
        "bible-verse",
        "Bible verse",
        [[28, 25, 23], [245, 239, 230]],
        FontFamily::Serif,
        72,
        Align::Left,
        Position::Middle,
        200,
    ),
    (
        "bible-large",
        "Bible large",
        [[28, 25, 23], [245, 239, 230]],
        FontFamily::Serif,
        96,
        Align::Left,
        Position::Middle,
        160,
    ),
    (
        "scripture-lower",
        "Lower-screen scripture",
        [[28, 25, 23], [245, 239, 230]],
        FontFamily::Serif,
        48,
        Align::Center,
        Position::Bottom,
        60,
    ),
    (
        "scripture-full",
        "Full-screen scripture",
        [[28, 25, 23], [245, 239, 230]],
        FontFamily::Serif,
        84,
        Align::Center,
        Position::Middle,
        140,
    ),
    (
        "lower-third",
        "Stream lower third",
        [[0, 0, 0], [255, 255, 255]],
        FontFamily::Sans,
        64,
        Align::Center,
        Position::Bottom,
        80,
    ),
    (
        "announcements",
        "Announcements",
        [[235, 29, 36], [255, 255, 255]],
        FontFamily::Sans,
        80,
        Align::Center,
        Position::Middle,
        200,
    ),
    (
        "stage-display",
        "Stage display",
        [[0, 0, 0], [255, 214, 10]],
        FontFamily::Sans,
        120,
        Align::Left,
        Position::Top,
        60,
    ),
];
