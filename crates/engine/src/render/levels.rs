//! A picture kept at every halving of its size, so one drawn far smaller than it is, such as a
//! logo in a corner, is blended from all of its pixels rather than a few of them.

use super::Picture;
use super::placed::averaged;

/// The picture, then each halving of it.
#[derive(Debug)]
pub struct Levels(pub(super) Vec<Picture>);

impl Levels {
    #[must_use]
    pub fn of(picture: Picture) -> Self {
        let mut next = Some(picture);
        let mut finer = Vec::new();
        while let Some(level) = next {
            next = (level.width > 1 && level.height > 1).then(|| averaged(&level, 2));
            finer.push(level);
        }
        let mut levels: Vec<Picture> = Vec::new();
        for mut level in finer.into_iter().rev() {
            if let Some(coarser) = levels.last() {
                colour_clear(&mut level, coarser);
            }
            levels.push(level);
        }
        levels.reverse();
        Self(levels)
    }
}

/// Gives clear pixels the colour around them, from the halving below. The GPU blends a picture's
/// edge with the clear pixels beside it, and most are stored black, which would show as a grey rim.
fn colour_clear(level: &mut Picture, coarser: &Picture) {
    let bytes = |width: u32| usize::try_from(width).unwrap_or(1) * 4;
    let (row, below) = (bytes(level.width), bytes(coarser.width));
    for (y, pixels) in level.rgba.chunks_exact_mut(row).enumerate() {
        let from = (y / 2 * below).min(coarser.rgba.len().saturating_sub(below));
        let around = coarser.rgba.get(from..from + below).unwrap_or_default();
        let around = around.as_chunks::<4>().0;
        for (x, pixel) in pixels.as_chunks_mut::<4>().0.iter_mut().enumerate() {
            if let ([.., 0], Some([red, green, blue, _])) =
                (*pixel, around.get(x / 2).or(around.last()))
            {
                *pixel = [*red, *green, *blue, 0];
            }
        }
    }
}
