//! A `ProPresenter` 7 slide's look: its background colour, its shapes and where its text box
//! sits, placed on the 1920 by 1080 canvas as the slide's own boxes. The words keep the theme's
//! style for now.
//!
//! The design is read leniently: a field of an unexpected wire type is passed over, since a look
//! drawn without it beats refusing a song whose words read fine.

use super::{Field, ProError, each, plain};
use crate::layouts::{BoxStyle, Content, Frame, Item, LAYOUT_ITEMS_MAX, Opacity, ShapeKind};
use crate::theme::{CANVAS_HEIGHT, CANVAS_WIDTH, Rgb};

/// One cue's look.
#[derive(Debug, Default)]
pub(super) struct Look {
    /// The slide's own background colour, when it draws one.
    pub background: Option<Rgb>,
    /// Its shapes and its words box, in the file's order, without the background.
    pub items: Vec<Item>,
    pub has_words: bool,
}

/// Reads one of a cue's actions into `look` when it is a slide.
pub(super) fn action(bytes: &[u8], look: &mut Look) -> Result<(), ProError> {
    each(bytes, |field, value| {
        if let (23, Field::Bytes(kind)) = (field, value) {
            each(kind, |field, value| {
                if let (2, Field::Bytes(presentation)) = (field, value) {
                    each(presentation, |field, value| {
                        if let (1, Field::Bytes(slide_bytes)) = (field, value) {
                            slide(slide_bytes, look)?;
                        }
                        Ok(())
                    })?;
                }
                Ok(())
            })?;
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
struct Canvas {
    sx: f64,
    sy: f64,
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
    let canvas = Canvas {
        sx: f64::from(CANVAS_WIDTH) / size.0,
        sy: f64::from(CANVAS_HEIGHT) / size.1,
    };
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
                each(fill, |field, value| {
                    match (field, value) {
                        (1, Field::Bytes(value)) => colour = rgb(value)?,
                        (4, Field::Varint(value)) => on = value != 0,
                        _ => {}
                    }
                    Ok(())
                })?;
                if on {
                    found.fill = colour;
                }
            }
            (13, Field::Bytes(value)) => found.text = Some(value),
            (16, Field::Varint(value)) => found.hidden = value != 0,
            _ => {}
        }
        Ok(())
    })?;
    if found.hidden {
        return Ok(());
    }
    let Some(frame) = found.bounds.and_then(|bounds| frame(bounds, canvas)) else {
        return Ok(());
    };
    if let Some(fill) = found.fill {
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
    if look.has_words || !shows_words(text_bytes)? {
        return Ok(());
    }
    look.has_words = true;
    place(
        look,
        Item {
            frame,
            content: Content::Words {
                style: BoxStyle::default(),
            },
        },
    );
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
fn place(look: &mut Look, item: Item) {
    if look.items.len() + 1 < LAYOUT_ITEMS_MAX {
        look.items.push(item);
    }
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
fn frame((x, y, width, height): (f64, f64, f64, f64), canvas: &Canvas) -> Option<Frame> {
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
fn whole(value: f64, max: u16) -> u16 {
    if value.is_finite() {
        value.round().clamp(0.0, f64::from(max)) as u16
    } else {
        0
    }
}

/// A colour part from 0 to 1 as a byte.
fn byte(part: f64) -> u8 {
    u8::try_from(whole(part * 255.0, 255)).unwrap_or(u8::MAX)
}
