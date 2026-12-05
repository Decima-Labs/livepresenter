//! An output's picture sized, moved and cut at its edges on the output, over its back wall.

use livepresenter_api::screens::{ColourAdjust, OutputFit, OutputName, Wall};
use livepresenter_api::theme::Rgb;

use super::{Page, canvas_height, canvas_width, f32_from};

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
/// texture's left, top, right and bottom.
pub(super) fn placed(fit: &OutputFit) -> ([f32; 4], [f32; 4]) {
    let scale = f32::from(fit.scale) / 100.0;
    let shift_x = 2.0 * f32::from(fit.x) / canvas_width();
    let shift_y = 2.0 * f32::from(fit.y) / canvas_height();
    let left = f32::from(fit.crop.left) / canvas_width();
    let right = f32::from(fit.crop.right) / canvas_width();
    let top = f32::from(fit.crop.top) / canvas_height();
    let bottom = f32::from(fit.crop.bottom) / canvas_height();
    let place = [
        shift_x - scale + 2.0 * scale * left,
        -shift_y + scale - 2.0 * scale * top,
        shift_x + scale - 2.0 * scale * right,
        -shift_y - scale + 2.0 * scale * bottom,
    ];
    (place, [left, top, 1.0 - right, 1.0 - bottom])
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
