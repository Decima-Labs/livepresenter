//! An output's picture sized, moved and cut at its edges on the output, over its back wall.

use livepresenter_api::screens::{ColourAdjust, OutputFit, OutputName, Wall};
use livepresenter_api::theme::Rgb;

use super::{Page, f32_from};

/// The whole texture, as the page shader samples it.
pub(super) const WHOLE: [f32; 4] = [0.0, 0.0, 1.0, 1.0];
/// The whole output, in clip space.
pub(super) const WHOLE_OUTPUT: [f32; 4] = [-1.0, 1.0, 1.0, -1.0];

/// One output's fit, with its back wall's picture uploaded when it has one.
pub(super) struct Fitting {
    pub(super) output: OutputName,
    pub(super) fit: OutputFit,
    pub(super) picture: Option<Page>,
    /// The mask as last drawn, at the output's size then.
    pub(super) mask: Option<Page>,
}

impl Fitting {
    /// The colour around the picture: the wall's own, or black under a picture wall.
    pub(super) fn colour(&self) -> Rgb {
        match &self.fit.wall {
            Some(Wall::Colour { colour }) => *colour,
            _ => Rgb([0, 0, 0]),
        }
    }
}

/// Where the picture goes on the output, in clip space, and the part of it that shows, as the
/// texture's left, top, right and bottom. The picture is `picture` pixels large at full size, and
/// the fit's lengths are in pixels of the screen it shows, which is `shape`.
pub(super) fn placed(
    fit: &OutputFit,
    shape: (u32, u32),
    picture: (u32, u32),
    output: (u32, u32),
) -> ([f32; 4], [f32; 4]) {
    let scale = f32::from(fit.scale) / 100.0;
    let (across, down) = (1.0 / f32_from(shape.0), 1.0 / f32_from(shape.1));
    let left = f32::from(fit.crop.left) * across;
    let right = 1.0 - f32::from(fit.crop.right) * across;
    let top = f32::from(fit.crop.top) * down;
    let bottom = 1.0 - f32::from(fit.crop.bottom) * down;
    let shift_x = f32::from(fit.x) * across;
    let shift_y = f32::from(fit.y) * down;
    let edge_x = |at: f32| on_output(shift_x + scale * (at - 0.5), picture.0, output.0);
    let edge_y = |at: f32| -on_output(shift_y + scale * (at - 0.5), picture.1, output.1);
    (
        [edge_x(left), edge_y(top), edge_x(right), edge_y(bottom)],
        [left, top, right, bottom],
    )
}

/// A point `from_middle` of the picture's length from its middle, in the output's clip space. The
/// picture at full size starts on a whole pixel, so it stays sharp.
fn on_output(from_middle: f32, picture: u32, output: u32) -> f32 {
    let start = f32_from((output - picture) / 2);
    2.0 * (start + f32_from(picture) * (0.5 + from_middle)) / f32_from(output) - 1.0
}

/// The output's brightness, contrast and saturation as the page shader takes them: each change as
/// a fraction, 0 for none.
pub(super) fn adjust(colour: ColourAdjust) -> [f32; 3] {
    [colour.brightness, colour.contrast, colour.saturation].map(|change| f32::from(change) / 100.0)
}

/// A wall picture `width` by `height` covering an output `wide` by `high`, its shape kept and
/// its overflow cut.
pub(super) fn covering(width: u32, height: u32, wide: u32, high: u32) -> [f32; 4] {
    let scale = (f32_from(wide) / f32_from(width)).max(f32_from(high) / f32_from(height));
    let across = f32_from(width) * scale / f32_from(wide);
    let down = f32_from(height) * scale / f32_from(high);
    [-across, down, across, -down]
}
