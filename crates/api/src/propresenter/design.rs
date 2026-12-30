//! A `ProPresenter` 7 slide's look: its background colour, its shapes and its text box's frame,
//! font, size, colour, alignment, shadow and outline, placed on the 1920 by 1080 canvas as the
//! slide's own boxes. What a song can't hold, the pictures and media a slide uses, slide labels
//! ours can't hold, fonts we draw in our nearest family and sizes past ours, is counted for the left-out report.
//!
//! The design is read leniently: a field of an unexpected wire type is passed over, since a look
//! drawn without it beats refusing a song whose words read fine.

use std::iter::Peekable;
use std::path::PathBuf;

use super::playlists::url_path;
use super::{Control, Field, HIDDEN, ProError, RTF_DEPTH_MAX, control, each, path, plain, text};
use crate::layouts::{BoxStyle, Content, Frame, Item, LAYOUT_ITEMS_MAX, Opacity, ShapeKind};
use crate::library::{Label, MediaId};
use crate::theme::{
    Align, CANVAS_HEIGHT, CANVAS_WIDTH, EffectOffset, EffectSize, FONT_SIZE_MAX, FONT_SIZE_MIN,
    FontFamily, FontSize, Outline, Position, Rgb, Shadow, TextEffects,
};

/// Our own fonts, as a file might name them, which need no line in the report.
pub(super) const OURS: [&str; 6] = [
    "monasans",
    "sourceserif4",
    "dmmono",
    "sans",
    "serif",
    "monospace",
];
const MONO: [&str; 7] = [
    "mono",
    "menlo",
    "courier",
    "consol",
    "monaco",
    "inconsolata",
    "code",
];
const SERIF: [&str; 18] = [
    "serif",
    "georgia",
    "times",
    "garamond",
    "baskerville",
    "palatino",
    "cambria",
    "didot",
    "bodoni",
    "minion",
    "caslon",
    "hoefler",
    "antiqua",
    "constantia",
    "merriweather",
    "playfair",
    "lora",
    "charter",
];

/// One cue's look and what it holds that the song can't.
#[derive(Debug, Default)]
pub(super) struct Look {
    /// Whether the cue is switched on, when it says.
    pub on: Option<bool>,
    /// The slide's own background colour, when it draws one.
    pub background: Option<Rgb>,
    /// Its shapes and its words box, in the file's order, without the background.
    pub items: Vec<Item>,
    pub has_words: bool,
    /// The slide's label, such as "Bridge ×2", when it fits a song slide's label.
    pub label: Option<Label>,
    /// Each picture or video the slide shows or cues.
    pub media: Vec<Media>,
    /// How many seconds the slide holds before the next, when it has a time of its own.
    pub follows: Option<f64>,
    /// Where a timed slide goes.
    pub onto: Onto,
    pub left: Left,
}

#[derive(Debug, Default, Clone, Copy)]
pub(super) enum Onto {
    #[default]
    Next,
    /// Back to the presentation's first slide, as a loop's last one does.
    First,
    Another,
}

#[derive(Debug)]
pub(super) struct Media {
    /// Its file's name, for the report.
    pub name: String,
    /// Where `ProPresenter` saved it, as far as the file says.
    pub path: PathBuf,
    pub place: Place,
    /// What it is in the media library, once found there.
    pub id: Option<MediaId>,
}

#[derive(Debug, Clone, Copy)]
pub(super) enum Place {
    /// Behind this slide and the ones after it, until the next.
    Behind,
    /// In a box of its own, over the look's first `over` items.
    Boxed { over: usize, frame: Frame },
    /// Off the canvas, or past the boxes a slide holds.
    Nowhere,
}

impl Media {
    fn ends_in(&self, extensions: &[&str]) -> bool {
        let extension = self.path.extension().and_then(|ending| ending.to_str());
        extension.is_some_and(|ending| extensions.contains(&ending.to_lowercase().as_str()))
    }

    pub fn is_video(&self) -> bool {
        self.ends_in(&["mp4", "mov", "m4v"])
    }

    /// Whether a song can show it, as it can't a sound or a document.
    pub fn is_seen(&self) -> bool {
        self.is_video()
            || self.ends_in(&["png", "jpg", "jpeg", "gif", "heic", "heif", "tif", "tiff"])
    }
}

#[derive(Debug, Default)]
pub(super) struct Left {
    pub labels: Vec<String>,
    /// Fonts drawn in our nearest family.
    pub fonts: Vec<String>,
    /// Text sizes past our smallest or largest, drawn at it.
    pub sizes: usize,
    /// Text boxes past the slide's first, whose words go in the first.
    pub boxes: usize,
    /// Shapes other than rectangles and ellipses, drawn as rectangles.
    pub shapes: usize,
    /// Boxes past what a slide holds.
    pub crowded: usize,
    /// Text boxes placed off the canvas, whose words are shown in the theme's layout.
    pub unplaced: usize,
    /// Text boxes switched off, whose words the slide doesn't show.
    pub hidden: usize,
}

impl Left {
    pub fn add(&mut self, other: &Self) {
        self.labels.extend(other.labels.iter().cloned());
        self.fonts.extend(other.fonts.iter().cloned());
        self.sizes += other.sizes;
        self.boxes += other.boxes;
        self.shapes += other.shapes;
        self.crowded += other.crowded;
        self.unplaced += other.unplaced;
        self.hidden += other.hidden;
    }
}

/// Reads one of a cue's actions into `look`: a slide's design, a media cue's file or a label.
pub(super) fn action(bytes: &[u8], look: &mut Look) -> Result<(), ProError> {
    each(bytes, |field, value| {
        match (field, value) {
            (3, Field::Bytes(label)) => each(label, |field, value| {
                if let (2, Field::Bytes(words)) = (field, value) {
                    let words = text(words)?;
                    let words = words.trim();
                    if !words.is_empty() {
                        match Label::try_from(words.to_owned()) {
                            Ok(label) if look.label.is_none() => look.label = Some(label),
                            _ => look.left.labels.push(words.to_owned()),
                        }
                    }
                }
                Ok(())
            })?,
            (20, Field::Bytes(media)) => each(media, |field, value| {
                if let (5, Field::Bytes(element)) = (field, value) {
                    look.media.push(media_of(element, Place::Behind)?);
                }
                Ok(())
            })?,
            (23, Field::Bytes(kind)) => each(kind, |field, value| {
                if let (2, Field::Bytes(presentation)) = (field, value) {
                    each(presentation, |field, value| {
                        if let (1, Field::Bytes(slide_bytes)) = (field, value) {
                            slide(slide_bytes, look)?;
                        }
                        Ok(())
                    })?;
                }
                Ok(())
            })?,
            _ => {}
        }
        Ok(())
    })
}

/// A `rv.data.Background`'s colour, when it is turned on.
pub(super) fn background(bytes: &[u8]) -> Result<Option<Rgb>, ProError> {
    let mut colour = None;
    let mut on = false;
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(value)) => colour = rgb(value)?,
            (3, Field::Varint(value)) => on = value != 0,
            _ => {}
        }
        Ok(())
    })?;
    Ok(colour.filter(|_| on))
}

/// A `rv.data.Color`, left out when it is fully transparent.
pub(super) fn rgb(bytes: &[u8]) -> Result<Option<Rgb>, ProError> {
    let mut parts = [0_f64; 4];
    each(bytes, |field, value| {
        if let (1..=4, Field::Fixed32(bits)) = (field, value)
            && let Some(part) = usize::try_from(field - 1)
                .ok()
                .and_then(|at| parts.get_mut(at))
        {
            *part = f64::from(f32::from_bits(bits));
        }
        Ok(())
    })?;
    let [red, green, blue, alpha] = parts;
    Ok((alpha > 0.0).then(|| Rgb([byte(red), byte(green), byte(blue)])))
}

/// The pieces of a `rv.data.Slide` read before its elements are placed.
pub(super) struct Canvas {
    pub sx: f64,
    pub sy: f64,
}

pub(super) fn canvas_of(width: f64, height: f64) -> Canvas {
    Canvas {
        sx: f64::from(CANVAS_WIDTH) / width.max(1.0),
        sy: f64::from(CANVAS_HEIGHT) / height.max(1.0),
    }
}

pub(super) fn look_of_slide(bytes: &[u8]) -> Result<Look, ProError> {
    let mut look = Look::default();
    slide(bytes, &mut look)?;
    Ok(look)
}

fn slide(bytes: &[u8], look: &mut Look) -> Result<(), ProError> {
    let mut size = (f64::from(CANVAS_WIDTH), f64::from(CANVAS_HEIGHT));
    let mut draws = false;
    let mut colour = None;
    each(bytes, |field, value| {
        match (field, value) {
            (4, Field::Varint(value)) => draws = value != 0,
            (5, Field::Bytes(value)) => colour = rgb(value)?,
            (6, Field::Bytes(value)) => {
                let (width, height) = pair(value)?;
                if width >= 1.0 && height >= 1.0 {
                    size = (width, height);
                }
            }
            _ => {}
        }
        Ok(())
    })?;
    if draws {
        look.background = colour;
    }
    let canvas = canvas_of(size.0, size.1);
    each(bytes, |field, value| {
        if let (1, Field::Bytes(wrapped)) = (field, value) {
            each(wrapped, |field, value| {
                if let (1, Field::Bytes(element_bytes)) = (field, value) {
                    element(element_bytes, &canvas, look)?;
                }
                Ok(())
            })?;
        }
        Ok(())
    })
}

/// The parts of a `rv.data.Graphics.Element` the look needs.
#[derive(Default)]
struct Element<'a> {
    bounds: Option<(f64, f64, f64, f64)>,
    opacity: Option<f64>,
    shape: Option<u64>,
    fill: Option<Rgb>,
    media: Option<&'a [u8]>,
    shadow: Option<&'a [u8]>,
    text: Option<&'a [u8]>,
    hidden: bool,
}

fn element(bytes: &[u8], canvas: &Canvas, look: &mut Look) -> Result<(), ProError> {
    let mut found = Element::default();
    each(bytes, |field, value| {
        match (field, value) {
            (3, Field::Bytes(value)) => found.bounds = Some(rect(value)?),
            (5, Field::Fixed64(bits)) => found.opacity = Some(f64::from_bits(bits)),
            (8, Field::Bytes(path)) => each(path, |field, value| {
                if let (3, Field::Bytes(shape)) = (field, value) {
                    each(shape, |field, value| {
                        if let (1, Field::Varint(kind)) = (field, value) {
                            found.shape = Some(kind);
                        }
                        Ok(())
                    })?;
                }
                Ok(())
            })?,
            (9, Field::Bytes(fill)) => {
                let mut on = false;
                let mut colour = None;
                let mut media = None;
                each(fill, |field, value| {
                    match (field, value) {
                        (1, Field::Bytes(value)) => colour = rgb(value)?,
                        (3, Field::Bytes(value)) => media = Some(value),
                        (4, Field::Varint(value)) => on = value != 0,
                        _ => {}
                    }
                    Ok(())
                })?;
                if on {
                    found.fill = colour;
                    found.media = media;
                }
            }
            (11, Field::Bytes(value)) => found.shadow = Some(value),
            (13, Field::Bytes(value)) => found.text = Some(value),
            (16, Field::Varint(value)) => found.hidden = value != 0,
            _ => {}
        }
        Ok(())
    })?;
    if found.hidden {
        return Ok(());
    }
    let frame = found.bounds.and_then(|bounds| frame(bounds, canvas));
    if let Some(media) = found.media {
        filled(look, media, frame)?;
    }
    let Some(frame) = frame else {
        if found.bounds.is_some()
            && let Some(text_bytes) = found.text
            && shows_words(text_bytes)?
        {
            look.left.unplaced += 1;
        }
        return Ok(());
    };
    if let Some(fill) = found.fill {
        if !matches!(found.shape, None | Some(0..=2 | 11)) {
            look.left.shapes += 1;
        }
        let shape = if found.shape == Some(2) {
            ShapeKind::Ellipse
        } else {
            ShapeKind::Rectangle
        };
        let opacity = found.opacity.unwrap_or(1.0);
        let percent = u8::try_from(whole(opacity * 100.0, 100)).unwrap_or(100);
        let opacity = Opacity::try_from(percent).map_err(|_| ProError::Malformed)?;
        place(
            look,
            Item {
                frame,
                content: Content::Shape {
                    shape,
                    fill,
                    opacity,
                },
            },
        );
    }
    let Some(text_bytes) = found.text else {
        return Ok(());
    };
    let Some(style) = words_style(text_bytes, found.shadow, canvas, &mut look.left)? else {
        return Ok(());
    };
    if look.has_words {
        look.left.boxes += 1;
        return Ok(());
    }
    look.has_words = true;
    place(
        look,
        Item {
            frame,
            content: Content::Words { style },
        },
    );
    Ok(())
}

/// Adds the picture or video filling an element. A song's boxes hold only pictures, so a video
/// over the whole slide goes behind it.
fn filled(look: &mut Look, media: &[u8], frame: Option<Frame>) -> Result<(), ProError> {
    let over = look.items.len();
    let room = over + look.media.len() + 1 < LAYOUT_ITEMS_MAX;
    let place = frame.filter(|_| room);
    let place = place.map_or(Place::Nowhere, |frame| Place::Boxed { over, frame });
    let mut media = media_of(media, place)?;
    let covers = |frame: Frame| {
        (u32::from(frame.width), u32::from(frame.height)) == (CANVAS_WIDTH, CANVAS_HEIGHT)
    };
    if media.is_video() && frame.is_some_and(covers) {
        media.place = Place::Behind;
    }
    look.media.push(media);
    Ok(())
}

/// Whether a `rv.data.Graphics.Text` shows any words.
fn shows_words(bytes: &[u8]) -> Result<bool, ProError> {
    let mut shows = false;
    each(bytes, |field, value| {
        if let (5, Field::Bytes(rtf)) = (field, value) {
            shows |= !plain(rtf)?.is_empty();
        }
        Ok(())
    })?;
    Ok(shows)
}

/// Adds an item, keeping a place for the background under the slide's boxes.
pub(super) fn place(look: &mut Look, item: Item) {
    if look.items.len() + look.media.len() + 1 >= LAYOUT_ITEMS_MAX {
        look.left.crowded += 1;
    } else {
        look.items.push(item);
    }
}

/// The style of a text element that shows words: its RTF's first run, falling back to the
/// element's text attributes, with its shadow and outline.
fn words_style(
    bytes: &[u8],
    element_shadow: Option<&[u8]>,
    canvas: &Canvas,
    left: &mut Left,
) -> Result<Option<BoxStyle>, ProError> {
    let mut rtf_bytes = None;
    let mut attributes = Attributes::default();
    let mut shadow = None;
    let mut vertical = 0;
    each(bytes, |field, value| {
        match (field, value) {
            (3, Field::Bytes(value)) => attributes = attributes_of(value)?,
            (4, Field::Bytes(value)) => shadow = Some(value),
            (5, Field::Bytes(value)) => rtf_bytes = Some(value),
            (6, Field::Varint(value)) => vertical = value,
            _ => {}
        }
        Ok(())
    })?;
    let Some(rtf_bytes) = rtf_bytes else {
        return Ok(None);
    };
    if plain(rtf_bytes)?.is_empty() {
        return Ok(None);
    }
    let run = first_run(rtf_bytes)?;
    let scale = canvas.sx.min(canvas.sy);
    let shadow = match shadow_of(shadow, scale)? {
        Some(shadow) => Some(shadow),
        None => shadow_of(element_shadow, scale)?,
    };
    let outline = match (attributes.stroke_width, attributes.stroke_color) {
        (Some(width), Some(color)) if width.abs() * scale >= 0.5 => Some(Outline {
            color,
            width: EffectSize::try_from(whole(width.abs() * scale, 40).max(1))
                .map_err(|_| ProError::Malformed)?,
        }),
        _ => None,
    };
    Ok(Some(style_from_run(
        &run,
        &StyleFallbacks {
            font: attributes.font.as_deref(),
            size: attributes.size,
            color: attributes.color,
            align: attributes.align,
            bold: attributes.bold,
            italic: attributes.italic,
            all_caps: attributes.all_caps,
            position: match vertical {
                1 => Position::Middle,
                2 => Position::Bottom,
                _ => Position::Top,
            },
            shadow,
            outline,
        },
        canvas,
        left,
    )?))
}

pub(super) struct StyleFallbacks<'a> {
    pub font: Option<&'a str>,
    pub size: Option<f64>,
    pub color: Option<Rgb>,
    pub align: Option<Align>,
    pub bold: Option<bool>,
    pub italic: Option<bool>,
    pub all_caps: bool,
    pub position: Position,
    pub shadow: Option<Shadow>,
    pub outline: Option<Outline>,
}

pub(super) fn style_from_run(
    run: &Run,
    fallback: &StyleFallbacks<'_>,
    canvas: &Canvas,
    left: &mut Left,
) -> Result<BoxStyle, ProError> {
    let font = run.font.as_deref().or(fallback.font);
    let (family, bold_named, italic_named) =
        font.map_or((FontFamily::Sans, false, false), |name| {
            let (family, plain_name, bold, italic) = nearest(name);
            let squashed: String = plain_name
                .chars()
                .filter(|c| !c.is_whitespace())
                .collect::<String>()
                .to_lowercase();
            if !OURS.contains(&squashed.as_str()) && !left.fonts.contains(&plain_name) {
                left.fonts.push(plain_name);
            }
            (family, bold, italic)
        });
    let points = run
        .half_points
        .map(|half| f64::from(half) / 2.0)
        .or(fallback.size)
        .unwrap_or(72.0);
    let pixels = whole(points * canvas.sy, u16::MAX);
    if !(FONT_SIZE_MIN..=FONT_SIZE_MAX).contains(&pixels) {
        left.sizes += 1;
    }
    let size = FontSize::try_from(pixels.clamp(FONT_SIZE_MIN, FONT_SIZE_MAX))
        .map_err(|_| ProError::Malformed)?;
    Ok(BoxStyle {
        color: Some(run.color.or(fallback.color).unwrap_or(Rgb([255, 255, 255]))),
        font: Some(family),
        size: Some(size),
        align: Some(run.align.or(fallback.align).unwrap_or(Align::Left)),
        position: Some(fallback.position),
        bold: Some(run.bold.or(fallback.bold).unwrap_or(false) || bold_named),
        italic: Some(run.italic.or(fallback.italic).unwrap_or(false) || italic_named),
        all_caps: fallback.all_caps.then_some(true),
        line_spacing: None,
        effects: Some(TextEffects {
            shadow: fallback.shadow,
            outline: fallback.outline,
            glow: None,
        }),
    })
}

/// `Graphics.Text.Attributes.Capitalization`'s value for capitals throughout.
const ALL_CAPS: u64 = 1;

#[derive(Default)]
struct Attributes {
    font: Option<String>,
    size: Option<f64>,
    bold: Option<bool>,
    italic: Option<bool>,
    all_caps: bool,
    color: Option<Rgb>,
    align: Option<Align>,
    stroke_width: Option<f64>,
    stroke_color: Option<Rgb>,
}

fn attributes_of(bytes: &[u8]) -> Result<Attributes, ProError> {
    let mut found = Attributes::default();
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(font)) => each(font, |field, value| {
                match (field, value) {
                    (1, Field::Bytes(name)) => {
                        found.font = Some(text(name)?).filter(|name| !name.trim().is_empty());
                    }
                    (2, Field::Fixed64(bits)) => {
                        found.size = Some(f64::from_bits(bits)).filter(|size| *size > 0.0);
                    }
                    (4, Field::Varint(value)) => found.italic = Some(value != 0),
                    (8, Field::Varint(value)) => found.bold = Some(value != 0),
                    _ => {}
                }
                Ok(())
            })?,
            (2, Field::Varint(value)) => found.all_caps = value == ALL_CAPS,
            (3, Field::Bytes(value)) => found.color = rgb(value)?,
            (6, Field::Bytes(paragraph)) => each(paragraph, |field, value| {
                if let (1, Field::Varint(value)) = (field, value) {
                    found.align = Some(match value {
                        1 => Align::Right,
                        2 => Align::Center,
                        _ => Align::Left,
                    });
                }
                Ok(())
            })?,
            (11, Field::Fixed64(bits)) => found.stroke_width = Some(f64::from_bits(bits)),
            (12, Field::Bytes(value)) => found.stroke_color = rgb(value)?,
            _ => {}
        }
        Ok(())
    })?;
    Ok(found)
}

/// A turned-on `rv.data.Graphics.Shadow` as our shadow, moved `offset` along `angle` degrees
/// counted anticlockwise from the right, scaled to the canvas.
fn shadow_of(bytes: Option<&[u8]>, scale: f64) -> Result<Option<Shadow>, ProError> {
    let Some(bytes) = bytes else {
        return Ok(None);
    };
    let (mut angle, mut offset, mut color, mut on) = (0.0_f64, 0.0_f64, None, false);
    each(bytes, |field, value| {
        match (field, value) {
            (2, Field::Fixed64(bits)) => angle = f64::from_bits(bits),
            (3, Field::Fixed64(bits)) => offset = f64::from_bits(bits),
            (5, Field::Bytes(value)) => color = rgb(value)?,
            (7, Field::Varint(value)) => on = value != 0,
            _ => {}
        }
        Ok(())
    })?;
    let Some(color) = color.filter(|_| on && angle.is_finite() && offset.is_finite()) else {
        return Ok(None);
    };
    let x = offset * scale * angle.to_radians().cos();
    let y = -offset * scale * angle.to_radians().sin();
    let (x, y) = (signed(x), signed(y));
    if x == 0 && y == 0 {
        return Ok(None);
    }
    Ok(Some(Shadow {
        color,
        x: EffectOffset::try_from(x).map_err(|_| ProError::Malformed)?,
        y: EffectOffset::try_from(y).map_err(|_| ProError::Malformed)?,
    }))
}

/// Our family nearest a font, the font's name without its PostScript face, and whether that
/// face is bold or italic.
pub(super) fn nearest(name: &str) -> (FontFamily, String, bool, bool) {
    let (family_name, face) = name.split_once('-').unwrap_or((name, ""));
    let lower = family_name.to_lowercase();
    let family = if MONO.iter().any(|word| lower.contains(word)) {
        FontFamily::Monospace
    } else if lower.contains("sans") || !SERIF.iter().any(|word| lower.contains(word)) {
        FontFamily::Sans
    } else {
        FontFamily::Serif
    };
    let face = face.to_lowercase();
    (
        family,
        family_name.trim().to_owned(),
        face.contains("bold") || face.contains("black") || face.contains("heavy"),
        face.contains("italic") || face.contains("oblique"),
    )
}

/// The style in force at the first character an RTF shows.
#[derive(Default, Clone)]
pub(super) struct Run {
    pub font: Option<String>,
    pub half_points: Option<u16>,
    pub color: Option<Rgb>,
    pub bold: Option<bool>,
    pub italic: Option<bool>,
    pub align: Option<Align>,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum Destination {
    Shown,
    Fonts,
    Colours,
    Hidden,
}

#[derive(Clone, Copy)]
struct State {
    destination: Destination,
    font: Option<i64>,
    half_points: Option<i64>,
    color: Option<i64>,
    bold: Option<bool>,
    italic: Option<bool>,
    align: Option<Align>,
}

pub(super) fn first_run(rtf: &[u8]) -> Result<Run, ProError> {
    let mut stack = vec![State {
        destination: Destination::Shown,
        font: None,
        half_points: None,
        color: None,
        bold: None,
        italic: None,
        align: None,
    }];
    let mut fonts: Vec<(i64, String)> = Vec::new();
    let mut colours: Vec<Option<Rgb>> = Vec::new();
    let mut font_at = 0_i64;
    let mut name = String::new();
    let mut parts: [Option<u8>; 3] = [None; 3];
    let mut bytes = rtf.iter().copied().peekable();
    while let Some(byte) = bytes.next() {
        let depth = stack.len();
        let Some(state) = stack.last_mut() else {
            break;
        };
        let shown = match byte {
            b'{' => {
                if depth >= RTF_DEPTH_MAX {
                    return Err(ProError::Nested);
                }
                let inner = *state;
                stack.push(inner);
                continue;
            }
            b'}' => {
                stack.pop();
                continue;
            }
            b'\r' | b'\n' => continue,
            b'\\' => match word(&mut bytes, state, &mut font_at, &mut parts)? {
                Some(c) => c,
                None => continue,
            },
            byte => char::from(byte),
        };
        match state.destination {
            Destination::Fonts if shown == ';' => {
                fonts.push((font_at, name.trim().to_owned()));
                name.clear();
            }
            Destination::Fonts => {
                if name.len() < 128 {
                    name.push(shown);
                }
            }
            Destination::Colours if shown == ';' => {
                colours.push(match parts {
                    [Some(r), Some(g), Some(b)] => Some(Rgb([r, g, b])),
                    _ => None,
                });
                parts = [None; 3];
            }
            Destination::Shown if !shown.is_whitespace() => {
                let state = *state;
                let pick = |index: Option<i64>| index.and_then(|i| usize::try_from(i).ok());
                return Ok(Run {
                    font: state.font.and_then(|f| {
                        fonts
                            .iter()
                            .find(|(at, _)| *at == f)
                            .map(|(_, name)| name.clone())
                            .filter(|name| !name.is_empty())
                    }),
                    half_points: state.half_points.and_then(|h| u16::try_from(h).ok()),
                    color: pick(state.color).and_then(|i| colours.get(i).copied().flatten()),
                    bold: state.bold,
                    italic: state.italic,
                    align: state.align,
                });
            }
            _ => {}
        }
    }
    Ok(Run::default())
}

/// Reads one control after a backslash into `state`, returning the character it shows, if any.
fn word(
    bytes: &mut Peekable<impl Iterator<Item = u8>>,
    state: &mut State,
    font_at: &mut i64,
    parts: &mut [Option<u8>; 3],
) -> Result<Option<char>, ProError> {
    Ok(match control(bytes)? {
        Control::Byte(byte) => Some(crate::songselect::windows_1252(byte)),
        Control::Shown(c) => Some(c),
        Control::Hide => {
            state.destination = Destination::Hidden;
            None
        }
        Control::Ignored => None,
        Control::Word(word, number) => {
            let on = number != Some(0);
            let component = number.and_then(|n| u8::try_from(n).ok());
            match (state.destination, word.as_str()) {
                (_, "fonttbl") => state.destination = Destination::Fonts,
                (_, "colortbl") => state.destination = Destination::Colours,
                (_, word) if HIDDEN.contains(&word) => state.destination = Destination::Hidden,
                (Destination::Fonts, "f") => *font_at = number.unwrap_or(0),
                (Destination::Colours, "red") => parts[0] = component,
                (Destination::Colours, "green") => parts[1] = component,
                (Destination::Colours, "blue") => parts[2] = component,
                (Destination::Shown, "f") => state.font = number,
                (Destination::Shown, "fs") => state.half_points = number,
                (Destination::Shown, "cf") => state.color = number,
                (Destination::Shown, "b") => state.bold = Some(on),
                (Destination::Shown, "i") => state.italic = Some(on),
                (Destination::Shown, "ql" | "qj") => state.align = Some(Align::Left),
                (Destination::Shown, "qc") => state.align = Some(Align::Center),
                (Destination::Shown, "qr") => state.align = Some(Align::Right),
                (Destination::Shown, "pard") => state.align = None,
                (Destination::Shown, "plain") => {
                    state.bold = None;
                    state.italic = None;
                    state.half_points = None;
                }
                (Destination::Shown, "u") => return Ok(Some('?')),
                _ => {}
            }
            None
        }
    })
}

/// A `rv.data.Media`, by the first path its URL saves.
fn media_of(bytes: &[u8], place: Place) -> Result<Media, ProError> {
    let mut paths = Vec::new();
    for url in path(bytes, &[2]).unwrap_or_default() {
        for fields in [&[1][..], &[2], &[4, 2]] {
            paths.extend(path(url, fields).unwrap_or_default());
        }
    }
    let mut saved = PathBuf::new();
    for written in paths {
        let written = text(written)?;
        if saved.file_name().is_none() {
            saved = url_path(written.as_bytes())
                .unwrap_or_else(|| written.trim().replace('\\', "/").into());
        }
    }
    let name = saved.file_name().and_then(|name| name.to_str());
    let name = name.unwrap_or("a picture or video").to_owned();
    Ok(Media {
        name,
        path: saved,
        place,
        id: None,
    })
}

/// A `rv.data.Graphics.Rect` as its left, top, width and height.
fn rect(bytes: &[u8]) -> Result<(f64, f64, f64, f64), ProError> {
    let mut origin = (0.0, 0.0);
    let mut size = (0.0, 0.0);
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(value)) => origin = pair(value)?,
            (2, Field::Bytes(value)) => size = pair(value)?,
            _ => {}
        }
        Ok(())
    })?;
    Ok((origin.0, origin.1, size.0, size.1))
}

/// A point's x and y, or a size's width and height.
fn pair(bytes: &[u8]) -> Result<(f64, f64), ProError> {
    let mut values = (0.0, 0.0);
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Fixed64(bits)) => values.0 = f64::from_bits(bits),
            (2, Field::Fixed64(bits)) => values.1 = f64::from_bits(bits),
            _ => {}
        }
        Ok(())
    })?;
    Ok(values)
}

/// An element's bounds on the canvas, cut at its edges; none when nothing of it is on it.
pub(super) fn frame((x, y, width, height): (f64, f64, f64, f64), canvas: &Canvas) -> Option<Frame> {
    let wide = u16::try_from(CANVAS_WIDTH).ok()?;
    let high = u16::try_from(CANVAS_HEIGHT).ok()?;
    let left = whole(x * canvas.sx, wide);
    let top = whole(y * canvas.sy, high);
    let right = whole((x + width) * canvas.sx, wide);
    let bottom = whole((y + height) * canvas.sy, high);
    (right > left && bottom > top).then_some(Frame {
        x: left,
        y: top,
        width: right - left,
        height: bottom - top,
    })
}

/// `value` rounded into 0 to `max`, with anything not a number as 0.
#[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
pub(super) fn whole(value: f64, max: u16) -> u16 {
    if value.is_finite() {
        value.round().clamp(0.0, f64::from(max)) as u16
    } else {
        0
    }
}

/// `value` rounded into a shadow's reach.
#[allow(clippy::cast_possible_truncation)]
pub(super) fn signed(value: f64) -> i16 {
    let reach = f64::from(crate::theme::EFFECT_OFFSET_MAX);
    if value.is_finite() {
        value.round().clamp(-reach, reach) as i16
    } else {
        0
    }
}

/// A colour part from 0 to 1 as a byte.
pub(super) fn byte(part: f64) -> u8 {
    u8::try_from(whole(part * 255.0, 255)).unwrap_or(u8::MAX)
}
