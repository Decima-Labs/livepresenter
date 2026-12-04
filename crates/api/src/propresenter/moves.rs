//! A `ProPresenter` 7 slide's or presentation's transition, `rv.data.Transition`, as one of
//! ours. An effect we can't draw, such as a cube, or a fade through a colour other than black,
//! is kept by name for the left-out report, and its slides move as the screens do.
//!
//! Read leniently, like the design: a field of an unexpected wire type is passed over.

use super::{Field, ProError, design, each, text};
use crate::screens::{TRANSITION_MAX_MS, Transition, TransitionKind, TransitionMs};
use crate::theme::Rgb;

/// The darkest a fade's colour may be in each channel and still be drawn as black.
const BLACK_MAX: u8 = 16;

#[derive(Debug, Clone, PartialEq, Eq)]
pub(super) enum Move {
    Drawn {
        transition: Transition,
        /// Whether the file's was longer than ours can be, and was cut to it.
        shortened: bool,
    },
    Undrawn(String),
}

impl Move {
    pub(super) fn drawn(&self) -> Option<Transition> {
        match self {
            Self::Drawn { transition, .. } => Some(*transition),
            Self::Undrawn(_) => None,
        }
    }
}

/// Reads a `rv.data.Transition`: its duration in seconds and its effect.
pub(super) fn transition(bytes: &[u8]) -> Result<Move, ProError> {
    let mut seconds = 0_f64;
    let mut effect = None;
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Fixed64(bits)) => seconds = f64::from_bits(bits),
            (3, Field::Bytes(value)) => effect = Some(effect_of(value)?),
            _ => {}
        }
        Ok(())
    })?;
    let ms = (seconds * 1000.0).round();
    let shortened = ms > f64::from(TRANSITION_MAX_MS);
    let kind = match effect {
        None => TransitionKind::Cut,
        Some((name, colour)) => match kind_of(&name, colour) {
            Some(kind) => kind,
            None => return Ok(Move::Undrawn(name)),
        },
    };
    let kind = if ms.is_nan() || ms < 1.0 {
        TransitionKind::Cut
    } else {
        kind
    };
    Ok(Move::Drawn {
        transition: Transition {
            kind,
            ms: TransitionMs::try_from(whole_ms(ms)).unwrap_or_default(),
        },
        shortened,
    })
}

#[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
fn whole_ms(ms: f64) -> u16 {
    if ms.is_nan() {
        return 0;
    }
    ms.clamp(0.0, f64::from(TRANSITION_MAX_MS)) as u16
}

/// An effect's name and the colour it fades through, when it names one.
fn effect_of(bytes: &[u8]) -> Result<(String, Option<Rgb>), ProError> {
    let mut name = String::new();
    let mut colour = None;
    each(bytes, |field, value| {
        match (field, value) {
            (3, Field::Bytes(value)) => name = text(value)?,
            // Effect.variables, EffectVariable.color, EffectColor.color.
            (7, Field::Bytes(variable)) => each(variable, |field, value| {
                if let (5, Field::Bytes(value)) = (field, value) {
                    each(value, |field, value| {
                        if let (1, Field::Bytes(value)) = (field, value) {
                            colour = design::rgb(value)?;
                        }
                        Ok(())
                    })?;
                }
                Ok(())
            })?,
            _ => {}
        }
        Ok(())
    })?;
    Ok((name, colour))
}

fn kind_of(name: &str, colour: Option<Rgb>) -> Option<TransitionKind> {
    let name = name.trim().to_lowercase();
    let black = colour.is_none_or(|Rgb(parts)| parts.iter().all(|&part| part <= BLACK_MAX));
    if name.is_empty() || name == "cut" || name == "none" {
        Some(TransitionKind::Cut)
    } else if name.contains("through") || name.contains("black") || name.contains("colo") {
        black.then_some(TransitionKind::FadeThroughBlack)
    } else if name.contains("dissolve") || name == "fade" || name == "cross fade" {
        Some(TransitionKind::Dissolve)
    } else if name.contains("push") {
        Some(TransitionKind::Push)
    } else if name.contains("wipe") {
        Some(TransitionKind::Wipe)
    } else {
        None
    }
}
