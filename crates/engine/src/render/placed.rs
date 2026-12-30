//! A layout's boxes made ready to draw: its shapes and pictures as pictures placed on the canvas,
//! and boxes of words in the theme's style unless a box says otherwise.

use anyhow::Result;
use glyphon::cosmic_text::Wrap;
use glyphon::{
    Attrs, Buffer, Color, Family, FontSystem, Metrics, Shaping, Style, TextArea, TextBounds, Weight,
};
use livepresenter_api::FontName;
use livepresenter_api::layouts::{BoxStyle, Content, Fit, Frame, Items, ShapeKind};
use livepresenter_api::library::MediaId;
use livepresenter_api::theme::{
    Align, FontFamily, LineSpacing, Position, Rgb, TextEffects, TextStyle, TranslationStyle,
};

use super::{
    MONOSPACE, Picture, SANS, SERIF, bold, canvas_height, canvas_width, f32_from, text_height,
};

/// An ellipse is drawn from a mask at most this many pixels across, smoothed as it is scaled up.
const MASK_MOST: u32 = 512;
/// A picture is kept at no more than twice its box's size on the canvas, so a 4K output stays
/// sharp while 32 boxes of 4K stills don't each hold a full-size copy.
const PICTURE_SCALE_MOST: f32 = 2.0;

/// Boxes of a layout, a theme or one slide, with each shape and picture ready to draw, in order.
#[derive(Debug)]
pub struct Placed {
    pub items: Items,
    /// Each shape and picture with its left, top, width and height on the canvas, put in clip
    /// space only when drawn, as the canvas may change shape while it shows.
    pub(super) drawn: Vec<(Picture, [f32; 4])>,
}

impl Placed {
    /// Reads each picture the layout places with `read`. One that can't be read leaves its box
    /// empty, as when its media was deleted after the layout was saved.
    pub fn new(items: Items, mut read: impl FnMut(&MediaId) -> Result<Picture>) -> Self {
        let drawn = items
            .items()
            .iter()
            .filter_map(|item| match &item.content {
                Content::Words { .. } | Content::Text { .. } => None,
                Content::Shape {
                    shape,
                    fill,
                    opacity,
                } => Some(shaped(*shape, *fill, opacity.percent(), item.frame)),
                Content::Media { media, fit } => match read(media) {
                    Ok(picture) => Some(fitted_in(picture, *fit, item.frame)),
                    Err(error) => {
                        tracing::warn!(
                            %media,
                            error = format!("{error:#}"),
                            "a layout's picture couldn't be read, so its box is empty"
                        );
                        None
                    }
                },
            })
            .collect();
        Self { items, drawn }
    }
}

/// Words laid out in a box on the canvas: its left, top, width and height.
pub(super) struct TextBox {
    buffer: Buffer,
    rect: [f32; 4],
    color: Rgb,
    position: Position,
    effects: TextEffects,
}

/// Directions round a letter that the outline and glow copies sit in, enough that their edges look round.
const AROUND: u16 = 16;
/// How much of the box a shrunk word fills, so rounding in shaping can't push it back over the edge.
const FIT_MARGIN: f32 = 0.98;
/// The smallest share of its size that words too many for their box shrink to; the app's editor
/// warns about a slide that needs smaller (`FIT_FLOOR` in app.js).
const FIT_FLOOR: f32 = 0.5;
/// Shrinking re-wraps the words, so a size is tried a few times until the lines fit.
const FIT_TRIES: u8 = 4;
/// Rings of copies a glow fades out over, and how strongly each copy lights the background.
const GLOW_RINGS: u16 = 3;
const GLOW_ALPHA: u8 = 40;
/// The space between the words and their translation under them, as a share of the translation's size.
const TRANSLATION_GAP: f32 = 0.5;

impl std::fmt::Debug for TextBox {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("TextBox")
            .field("rect", &self.rect)
            .finish_non_exhaustive()
    }
}

impl TextBox {
    pub(super) fn new(fs: &mut FontSystem) -> Self {
        Self {
            buffer: Buffer::new(fs, Metrics::new(16.0, 20.0)),
            rect: [0.0; 4],
            color: Rgb([0, 0, 0]),
            position: Position::Middle,
            effects: TextEffects::default(),
        }
    }

    pub(super) fn clear(&mut self) {
        self.buffer
            .set_text("", &Attrs::new(), Shaping::Advanced, None);
    }

    /// Lays out `text` in `theme`'s style on the canvas inside the theme's margin.
    pub(super) fn fill(&mut self, fs: &mut FontSystem, text: &str, theme: &TextStyle) {
        self.lay_out(fs, text, theme, &BoxStyle::default(), margins(theme));
    }

    /// Lays out `left` here in the left column of `rect` and returns `right` laid out in its right
    /// column, a margin between them.
    pub(super) fn beside(
        &mut self,
        fs: &mut FontSystem,
        (left, right): (&str, &str),
        theme: &TextStyle,
        [x, y, width, height]: [f32; 4],
    ) -> Self {
        let margin = f32::from(theme.margin.get());
        let column = (width - margin) / 2.0;
        let over = BoxStyle::default();
        self.lay_out(fs, left, theme, &over, [x, y, column, height]);
        let mut other = Self::new(fs);
        let at = [x + column + margin, y, column, height];
        other.lay_out(fs, right, theme, &over, at);
        other
    }

    pub(super) fn lay_out(
        &mut self,
        fs: &mut FontSystem,
        text: &str,
        theme: &TextStyle,
        over: &BoxStyle,
        rect: [f32; 4],
    ) {
        let [_, _, width, height] = rect;
        let size = f32::from(over.size.unwrap_or(theme.size).get());
        let spacing = over
            .line_spacing
            .map_or_else(|| theme.spacing(), LineSpacing::factor);
        self.rect = rect;
        self.color = over.color.unwrap_or(theme.color);
        self.position = over.position.unwrap_or(theme.position);
        self.effects = over.effects.unwrap_or(theme.effects);
        self.buffer.set_metrics(Metrics::new(size, size * spacing));
        // Measured with no bottom, so lines past the box are laid out and counted, not dropped.
        self.buffer.set_size(Some(width.max(size)), None);
        let name = family_of(fs, theme, over.font);
        let family = Family::Name(name);
        let align = match over.align.unwrap_or(theme.align) {
            Align::Left => glyphon::cosmic_text::Align::Left,
            Align::Center => glyphon::cosmic_text::Align::Center,
            Align::Right => glyphon::cosmic_text::Align::Right,
        };
        let weight = if over.bold.unwrap_or(theme.bold) {
            bold(fs, name)
        } else {
            Weight::NORMAL
        };
        let style = if over.italic.unwrap_or(theme.italic) {
            Style::Italic
        } else {
            Style::Normal
        };
        let capitals;
        let text = if over.all_caps.unwrap_or(theme.all_caps) {
            capitals = text.to_uppercase();
            capitals.as_str()
        } else {
            text
        };
        self.buffer.set_text(
            text,
            &Attrs::new().family(family).weight(weight).style(style),
            Shaping::Advanced,
            Some(align),
        );
        // A word wider than the box (a long German compound) would be broken mid-word, so the size shrinks until
        // the widest word fits, down to a third; only below that does a word break.
        self.buffer.set_wrap(Wrap::Word);
        self.buffer.shape_until_scroll(fs, false);
        let widest = self
            .buffer
            .layout_runs()
            .map(|run| run.line_w)
            .fold(0.0_f32, f32::max);
        let mut fitted = size;
        if widest > width {
            fitted = (size * width / widest * FIT_MARGIN).max(size / 3.0);
            self.buffer
                .set_metrics(Metrics::new(fitted, fitted * spacing));
        }
        self.buffer.set_wrap(Wrap::WordOrGlyph);
        self.buffer.shape_until_scroll(fs, false);
        // Scale to fit: more lines than the box holds shrink together until they all fit, down to half
        // the size, so the last line is never cut off the screen. Below that the editor warns instead.
        let floor = (size * FIT_FLOOR).min(fitted);
        for _ in 0..FIT_TRIES {
            let tall = text_height(&self.buffer);
            if tall <= height || fitted <= floor {
                break;
            }
            fitted = (fitted * height / tall * FIT_MARGIN).max(floor);
            self.buffer
                .set_metrics(Metrics::new(fitted, fitted * spacing));
            self.buffer.shape_until_scroll(fs, false);
        }
        self.buffer
            .set_size(Some(width.max(fitted)), Some(height.max(fitted * spacing)));
        self.buffer.shape_until_scroll(fs, false);
    }

    /// Lays out `first` here and returns `second` laid out under it in the translation's size and
    /// colour, the pair sitting where the words alone would in `rect`. Each shrinks to fit its
    /// widest word as a single box does.
    pub(super) fn stack(
        &mut self,
        fs: &mut FontSystem,
        (first, second): (&str, &str),
        theme: &TextStyle,
        (over, translation): (&BoxStyle, TranslationStyle),
        rect: [f32; 4],
    ) -> Self {
        let position = over.position.unwrap_or(theme.position);
        let top = BoxStyle {
            position: Some(Position::Top),
            ..*over
        };
        self.lay_out(fs, first, theme, &top, rect);
        let mut under = Self::new(fs);
        let small = BoxStyle {
            size: Some(translation.size),
            color: Some(translation.color),
            ..top
        };
        under.lay_out(fs, second, theme, &small, rect);
        let gap = f32::from(translation.size.get()) * TRANSLATION_GAP;
        let (mut above, mut below) = (text_height(&self.buffer), text_height(&under.buffer));
        let [left, y, width, room] = rect;
        // Together too tall for the box, each shrinks to fit its share of it.
        if above + gap + below > room && above + below > 0.0 {
            let share = (room - gap).max(0.0) / (above + below);
            self.lay_out(fs, first, theme, &top, [left, y, width, above * share]);
            under.lay_out(fs, second, theme, &small, [left, y, width, below * share]);
            (above, below) = (text_height(&self.buffer), text_height(&under.buffer));
        }
        let shown = above + gap + below;
        let start = match position {
            Position::Top => y,
            Position::Middle => y + (room - shown) / 2.0,
            Position::Bottom => y + room - shown,
        };
        self.rect = [left, start, width, above];
        under.rect = [left, start + above + gap, width, below];
        under
    }

    /// The words, with the theme's glow, shadow and outline drawn behind them as copies of the words.
    pub(super) fn areas(&self, scale: f32, width: u32, height: u32) -> Vec<TextArea<'_>> {
        let mut copies = Vec::new();
        let rgba = |Rgb([red, green, blue]): Rgb, alpha| Color::rgba(red, green, blue, alpha);
        let ring = |radius: f32, color: Color, copies: &mut Vec<_>| {
            for step in 0..AROUND {
                let angle = std::f32::consts::TAU * f32::from(step) / f32::from(AROUND);
                let at = [radius * angle.cos(), radius * angle.sin()];
                copies.push(self.area_at(scale, width, height, at, color));
            }
        };
        if let Some(glow) = self.effects.glow {
            for ring_at in 1..=GLOW_RINGS {
                let radius =
                    f32::from(glow.radius.get()) * f32::from(ring_at) / f32::from(GLOW_RINGS);
                ring(radius, rgba(glow.color, GLOW_ALPHA), &mut copies);
            }
        }
        if let Some(shadow) = self.effects.shadow {
            let at = [f32::from(shadow.x.get()), f32::from(shadow.y.get())];
            copies.push(self.area_at(scale, width, height, at, rgba(shadow.color, 255)));
        }
        if let Some(outline) = self.effects.outline {
            let width_px = outline.width.get();
            for radius in (1..=width_px).rev().step_by(2) {
                ring(f32::from(radius), rgba(outline.color, 255), &mut copies);
            }
        }
        copies.push(self.area_at(scale, width, height, [0.0, 0.0], rgba(self.color, 255)));
        copies
    }

    fn area_at(
        &self,
        scale: f32,
        width: u32,
        height: u32,
        [dx, dy]: [f32; 2],
        color: Color,
    ) -> TextArea<'_> {
        let [left, top, _, room] = self.rect;
        let shown = text_height(&self.buffer);
        let top = match self.position {
            Position::Top => top,
            Position::Middle => top + (room - shown) / 2.0,
            Position::Bottom => top + room - shown,
        };
        TextArea {
            buffer: &self.buffer,
            left: (left + dx) * scale,
            top: (top + dy) * scale,
            scale,
            bounds: TextBounds {
                left: 0,
                top: 0,
                right: i32::try_from(width).unwrap_or(i32::MAX),
                bottom: i32::try_from(height).unwrap_or(i32::MAX),
            },
            default_color: color,
            custom_glyphs: &[],
        }
    }
}

/// The canvas inside the theme's margin, as left, top, width and height.
pub(super) fn margins(theme: &TextStyle) -> [f32; 4] {
    let margin = f32::from(theme.margin.get());
    [
        margin,
        margin,
        canvas_width() - 2.0 * margin,
        canvas_height() - 2.0 * margin,
    ]
}

/// A frame's left, top, width and height on the canvas.
pub(super) fn rect(frame: Frame) -> [f32; 4] {
    [
        f32::from(frame.x),
        f32::from(frame.y),
        f32::from(frame.width),
        f32::from(frame.height),
    ]
}

/// A box on the canvas as left, top, right and bottom edges in clip space.
pub(super) fn clip([left, top, width, height]: [f32; 4]) -> [f32; 4] {
    let across = |x: f32| x / canvas_width() * 2.0 - 1.0;
    let down = |y: f32| 1.0 - y / canvas_height() * 2.0;
    [
        across(left),
        down(top),
        across(left + width),
        down(top + height),
    ]
}

/// Whether a drawn shape or picture hides all that is behind it on the canvas.
pub(super) fn hides_all((picture, [left, top, width, height]): &(Picture, [f32; 4])) -> bool {
    *left <= 0.0
        && *top <= 0.0
        && left + width >= canvas_width()
        && top + height >= canvas_height()
        && picture.rgba.get(3) == Some(&u8::MAX)
}

fn shaped(
    shape: ShapeKind,
    Rgb([red, green, blue]): Rgb,
    percent: u8,
    frame: Frame,
) -> (Picture, [f32; 4]) {
    let alpha = f32::from(percent) * 255.0 / 100.0;
    let picture = match shape {
        ShapeKind::Rectangle => Picture {
            width: 1,
            height: 1,
            rgba: vec![red, green, blue, channel(alpha)],
        },
        ShapeKind::Ellipse => {
            let long = u32::from(frame.width.max(frame.height));
            let side = |length: u16| (u32::from(length) * MASK_MOST.min(long) / long.max(1)).max(1);
            let (width, height) = (side(frame.width), side(frame.height));
            let soft = f32_from(width.min(height)) / 2.0;
            let mut rgba = Vec::new();
            for y in 0..height {
                let down = (f32_from(y) + 0.5) / f32_from(height) * 2.0 - 1.0;
                for x in 0..width {
                    let across = (f32_from(x) + 0.5) / f32_from(width) * 2.0 - 1.0;
                    let inside = 1.0 - across.hypot(down);
                    let cover = (inside * soft + 0.5).clamp(0.0, 1.0);
                    rgba.extend([red, green, blue, channel(cover * alpha)]);
                }
            }
            Picture {
                width,
                height,
                rgba,
            }
        }
    };
    (picture, rect(frame))
}

/// A picture placed in its box: the whole of it inside the box, or cropped to fill it.
fn fitted_in(picture: Picture, fit: Fit, frame: Frame) -> (Picture, [f32; 4]) {
    let [left, top, width, height] = rect(frame);
    match fit {
        Fit::Fit => {
            let scale = (width / f32_from(picture.width)).min(height / f32_from(picture.height));
            let (shown_width, shown_height) = (
                f32_from(picture.width) * scale,
                f32_from(picture.height) * scale,
            );
            let place = [
                left + (width - shown_width) / 2.0,
                top + (height - shown_height) / 2.0,
                shown_width,
                shown_height,
            ];
            (shrunk(picture, shown_width, shown_height), place)
        }
        Fit::Fill => (shrunk(cropped(&picture, frame), width, height), rect(frame)),
    }
}

/// The middle of `picture` with the frame's shape.
fn cropped(picture: &Picture, frame: Frame) -> Picture {
    let (picture_width, picture_height) = (u64::from(picture.width), u64::from(picture.height));
    let (frame_width, frame_height) = (u64::from(frame.width), u64::from(frame.height));
    let (width, height) = if picture_width * frame_height > picture_height * frame_width {
        (
            (picture_height * frame_width / frame_height).max(1),
            picture_height,
        )
    } else {
        (
            picture_width,
            (picture_width * frame_height / frame_width).max(1),
        )
    };
    let (from_x, from_y) = ((picture_width - width) / 2, (picture_height - height) / 2);
    let mut rgba = Vec::new();
    for row in from_y..from_y + height {
        let start = usize::try_from((row * picture_width + from_x) * 4).unwrap_or(usize::MAX);
        let length = usize::try_from(width * 4).unwrap_or(0);
        rgba.extend_from_slice(
            picture
                .rgba
                .get(start..start.saturating_add(length))
                .unwrap_or_default(),
        );
    }
    Picture {
        width: u32::try_from(width).unwrap_or(1),
        height: u32::try_from(height).unwrap_or(1),
        rgba,
    }
}

/// `picture` averaged down by a whole step to no more than twice `width` by `height`.
fn shrunk(picture: Picture, width: f32, height: f32) -> Picture {
    let step = (f32_from(picture.width) / (width * PICTURE_SCALE_MOST))
        .min(f32_from(picture.height) / (height * PICTURE_SCALE_MOST))
        .floor();
    // A long thin picture in a one-pixel frame would otherwise step past its short side, and a
    // texture with a zero side makes wgpu abort the engine.
    let step = whole(step).min(picture.width).min(picture.height);
    if step < 2 {
        return picture;
    }
    averaged(&picture, step)
}

/// `picture` with each `step` by `step` pixels averaged into one, each counting for its colour as
/// much as it shows.
pub(super) fn averaged(picture: &Picture, step: u32) -> Picture {
    let (to_width, to_height) = (picture.width / step, picture.height / step);
    let row = usize::try_from(picture.width).unwrap_or(0) * 4;
    let block = usize::try_from(step).unwrap_or(1);
    let mut rgba = Vec::new();
    for y in 0..usize::try_from(to_height).unwrap_or(0) {
        for x in 0..usize::try_from(to_width).unwrap_or(0) {
            let mut sum = [0_u64; 4];
            for below in 0..block {
                let start = (y * block + below) * row + x * block * 4;
                let pixels = picture
                    .rgba
                    .get(start..start + block * 4)
                    .unwrap_or_default();
                for [red, green, blue, alpha] in pixels.as_chunks::<4>().0 {
                    for (total, value) in sum.iter_mut().zip([red, green, blue, &1]) {
                        *total += u64::from(*value) * u64::from(*alpha);
                    }
                }
            }
            let [_, _, _, shows] = sum;
            let counts = [shows, shows, shows, u64::from(step) * u64::from(step)];
            rgba.extend(
                sum.iter()
                    .zip(counts)
                    .map(|(total, count)| u8::try_from(total / count.max(1)).unwrap_or(u8::MAX)),
            );
        }
    }
    Picture {
        width: to_width,
        height: to_height,
        rgba,
    }
}

#[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
fn channel(value: f32) -> u8 {
    value.round().clamp(0.0, 255.0) as u8
}

#[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
fn whole(value: f32) -> u32 {
    value.clamp(0.0, 65_536.0) as u32
}

/// The family `theme`'s words are drawn in, unless a box has its `own` font.
pub(super) fn family_of<'a>(
    fs: &FontSystem,
    theme: &'a TextStyle,
    own: Option<FontFamily>,
) -> &'a str {
    let installed = theme.font_name.as_ref().map(FontName::as_str);
    installed
        .filter(|name| own.is_none() && has_family(fs, name))
        .unwrap_or(match own.unwrap_or(theme.font) {
            FontFamily::Sans => SANS,
            FontFamily::Serif => SERIF,
            FontFamily::Monospace => MONOSPACE,
        })
}

/// Whether a font by this family name is loaded; a theme's installed font another computer lacks
/// falls back to its bundled one rather than whatever the system picks.
fn has_family(fs: &FontSystem, name: &str) -> bool {
    fs.db()
        .faces()
        .any(|face| face.families.iter().any(|(family, _)| family == name))
}
