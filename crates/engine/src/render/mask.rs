//! An output's mask drawn as a picture: clear where the output shows and black where it doesn't,
//! its edges softened over a pixel so a slanted or curved edge doesn't step.

use livepresenter_api::screens::{CANVAS_HEIGHT, CANVAS_WIDTH, Mask, MaskArea};

use super::{Picture, f32_from};

/// Rows looked at inside each pixel, to soften edges that run across.
const ROWS_PER_PIXEL: u32 = 4;

/// The mask over an output `width` by `height`: black where it hides the output, clear where the
/// output shows.
pub(super) fn picture(mask: &Mask, width: u32, height: u32) -> Picture {
    let across = f32_from(width) / f32::from(CANVAS_WIDTH);
    let down = f32::from(CANVAS_HEIGHT) / f32_from(height);
    let share = 1.0 / f32_from(ROWS_PER_PIXEL);
    let mut rgba = vec![0_u8; width as usize * height as usize * 4];
    let mut shown = vec![0.0_f32; width as usize];
    for (row, pixels) in rgba.chunks_exact_mut(width as usize * 4).enumerate() {
        shown.fill(0.0);
        for part in 0..ROWS_PER_PIXEL {
            let y = (f32_from(u32::try_from(row).unwrap_or(u32::MAX))
                + (f32_from(part) + 0.5) * share)
                * down;
            for (left, right) in spans(mask, y) {
                add_span(&mut shown, left * across, right * across, share);
            }
        }
        for ([_, _, _, alpha], seen) in pixels.as_chunks_mut::<4>().0.iter_mut().zip(&shown) {
            *alpha = byte((1.0 - seen.clamp(0.0, 1.0)) * 255.0);
        }
    }
    Picture {
        width,
        height,
        rgba,
    }
}

#[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
fn byte(value: f32) -> u8 {
    value.round().clamp(0.0, 255.0) as u8
}

/// Adds `share` of each pixel `left` to `right` covers to what shows of it.
fn add_span(shown: &mut [f32], left: f32, right: f32, share: f32) {
    let left = left.max(0.0);
    let right = right.min(f32_from(u32::try_from(shown.len()).unwrap_or(u32::MAX)));
    if right <= left {
        return;
    }
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    let (first, last) = (left.floor() as usize, right.ceil() as usize);
    for (at, seen) in shown.iter_mut().enumerate().take(last).skip(first) {
        let start = f32_from(u32::try_from(at).unwrap_or(u32::MAX));
        let covered = right.min(start + 1.0) - left.max(start);
        *seen += covered.max(0.0) * share;
    }
}

/// Where the mask shows along the canvas row at `y`, as left and right canvas x pairs.
fn spans(mask: &Mask, y: f32) -> Vec<(f32, f32)> {
    match mask {
        Mask::Rectangle { area } => rounded(*area, 0.0, y),
        Mask::RoundedRectangle { area, radius } => rounded(*area, f32::from(*radius), y),
        Mask::Ellipse { area } => {
            let (left, top, width, height) = edges(*area);
            let (middle_x, middle_y) = (left + width / 2.0, top + height / 2.0);
            let from_middle = (y - middle_y) / (height / 2.0);
            if from_middle.abs() >= 1.0 {
                return Vec::new();
            }
            let half = width / 2.0 * (1.0 - from_middle * from_middle).sqrt();
            vec![(middle_x - half, middle_x + half)]
        }
        Mask::Polygon { points } => {
            let mut crossings: Vec<f32> = points
                .iter()
                .zip(points.iter().cycle().skip(1))
                .filter_map(|(a, b)| {
                    let (ax, ay, bx, by) = (
                        f32::from(a.x),
                        f32::from(a.y),
                        f32::from(b.x),
                        f32::from(b.y),
                    );
                    ((ay <= y) != (by <= y)).then(|| ax + (y - ay) / (by - ay) * (bx - ax))
                })
                .collect();
            crossings.sort_by(f32::total_cmp);
            crossings
                .as_chunks::<2>()
                .0
                .iter()
                .map(|&[left, right]| (left, right))
                .collect()
        }
    }
}

fn edges(area: MaskArea) -> (f32, f32, f32, f32) {
    (
        f32::from(area.left),
        f32::from(area.top),
        f32::from(area.width),
        f32::from(area.height),
    )
}

/// The row of a box whose corners are rounded by `radius`, square at 0.
fn rounded(area: MaskArea, radius: f32, y: f32) -> Vec<(f32, f32)> {
    let (left, top, width, height) = edges(area);
    if y < top || y >= top + height {
        return Vec::new();
    }
    let into_corner = (top + radius - y).max(y - (top + height - radius));
    let inset = if into_corner > 0.0 {
        radius
            - (radius * radius - into_corner * into_corner)
                .max(0.0)
                .sqrt()
    } else {
        0.0
    };
    vec![(left + inset, left + width - inset)]
}
