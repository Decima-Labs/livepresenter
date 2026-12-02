//! Test patterns, drawn on the CPU at each output's own size so a line lands on whole pixels
//! there, rather than scaled from the canvas.

use livepresenter_api::screens::Pattern;

const WHITE: [u8; 4] = [255, 255, 255, 255];
const BLACK: [u8; 4] = [0, 0, 0, 255];
/// White, yellow, cyan, green, magenta, red and blue at 75%.
const BARS: [[u8; 4]; 7] = [
    [191, 191, 191, 255],
    [191, 191, 0, 255],
    [0, 191, 191, 255],
    [0, 191, 0, 255],
    [191, 0, 191, 255],
    [191, 0, 0, 255],
    [0, 0, 191, 255],
];
const GRID_COLUMNS: usize = 16;
const GRID_ROWS: usize = 9;

/// `pattern` as RGBA rows of `width` by `height` with no padding.
pub(crate) fn rgba(pattern: Pattern, width: u32, height: u32) -> Vec<u8> {
    let (w, h) = (width as usize, height as usize);
    let mut pixels = Vec::with_capacity(w * h * 4);
    match pattern {
        Pattern::White => pixels.resize(w * h * 4, u8::MAX),
        Pattern::Bars => {
            for y in 0..h {
                for x in 0..w {
                    pixels.extend_from_slice(&if y * 3 < h * 2 {
                        *BARS.get(x * BARS.len() / w.max(1)).unwrap_or(&WHITE)
                    } else {
                        let level = u8::try_from(x * 255 / w.saturating_sub(1).max(1))
                            .unwrap_or(u8::MAX);
                        [level, level, level, 255]
                    });
                }
            }
        }
        Pattern::Grid => {
            let thick = (w / 960).max(2);
            let columns = lines(w, GRID_COLUMNS, thick);
            let rows = lines(h, GRID_ROWS, thick);
            let radius = real(h) * 0.4;
            let (cx, cy) = (real(w) / 2.0, real(h) / 2.0);
            for (y, row) in rows.iter().enumerate() {
                for (x, column) in columns.iter().enumerate() {
                    let ring = ((real(x) - cx).hypot(real(y) - cy) - radius).abs();
                    let white = *row || *column || ring <= real(thick) / 2.0;
                    pixels.extend_from_slice(if white { &WHITE } else { &BLACK });
                }
            }
        }
    }
    pixels
}

/// Which of `size` pixels fall on one of `cells + 1` evenly spaced lines `thick` wide, the
/// first and last on the edges.
fn lines(size: usize, cells: usize, thick: usize) -> Vec<bool> {
    let mut on = vec![false; size];
    for k in 0..=cells {
        let start = (size * k / cells).min(size.saturating_sub(thick));
        for pixel in on.iter_mut().skip(start).take(thick) {
            *pixel = true;
        }
    }
    on
}

fn real(pixels: usize) -> f64 {
    u32::try_from(pixels).map_or(f64::MAX, f64::from)
}
