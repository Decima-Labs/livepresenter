//! A zip of pictures, as the CLI and app pack a folder, turned into one page per picture in name
//! order. The zip is read by `crate::zip`, which refuses zip bombs and names outside the file;
//! each picture is decoded by the LGPL FFmpeg as a still only, or by the photo reader when it's an
//! iPhone's HEIC, fitted inside the canvas and
//! centred on black, so every page is the canvas's size.

use std::path::Path;
use std::time::{Duration, Instant};

use anyhow::{Result, anyhow, ensure};
use livepresenter_api::library::{Label, MEDIA_PAGES_MAX};
use livepresenter_api::theme::{CANVAS_HEIGHT, CANVAS_WIDTH};

use crate::ffmpeg::{IMAGE_CODECS, Probe, Tools};
use crate::zip::Zip;

const PICTURE_MAX_BYTES: u64 = 64 << 20;
const IMPORT_WITHIN: Duration = Duration::from_secs(300);

/// Whether the zip is a set of pictures rather than an Office file, which always names its parts.
pub fn is_picture_set(zip: &Zip) -> bool {
    !zip.contains("[Content_Types].xml")
}

/// Draws each picture in the zip at `source` as a canvas-sized page, handing each to `page` in
/// name order with its title. Pictures pass through `scratch` to be decoded. Gives up once `stop`
/// says so. The page count and size.
pub fn render(
    source: &Path,
    tools: &Tools,
    scratch: &Path,
    stop: &dyn Fn() -> bool,
    mut page: impl FnMut(u32, &[u8], u32, u32, Option<Label>) -> Result<()>,
) -> Result<(u32, u32, u32)> {
    let deadline = Instant::now() + IMPORT_WITHIN;
    let mut zip = Zip::open(source)?;
    let names: Vec<String> = zip.names().map(str::to_owned).collect();
    ensure!(!names.is_empty(), "it holds no pictures");
    ensure!(
        u32::try_from(names.len()).is_ok_and(|count| count <= MEDIA_PAGES_MAX),
        "it holds more than {MEDIA_PAGES_MAX} pictures"
    );
    let (width, height) = (CANVAS_WIDTH, CANVAS_HEIGHT);
    for (number, name) in (0_u32..).zip(&names) {
        ensure!(!stop(), "the import was stopped");
        ensure!(
            Instant::now() < deadline,
            "it took longer than {} minutes to read",
            IMPORT_WITHIN.as_secs() / 60
        );
        let picture = |zip: &mut Zip| -> Result<Vec<u8>> {
            crate::home::write_private(scratch, &zip.read(name, PICTURE_MAX_BYTES)?)?;
            let still = |probe: &Probe| {
                probe.format.ends_with("_pipe") && IMAGE_CODECS.contains(&probe.codec.as_str())
            };
            let mut probed = tools.probe(scratch);
            if !probed.as_ref().is_ok_and(still)
                && crate::photo::is_photo(scratch)
                && let Some((rgba, w, h)) = crate::photo::picture(scratch, stop)?
            {
                crate::home::write_private(scratch, &crate::render::encode_png(&rgba, w, h)?)?;
                probed = tools.probe(scratch);
            }
            let probe = probed?;
            ensure!(still(&probe), "it isn't a picture LivePresenter reads");
            let (w, h) = fitted(probe.width, probe.height, width, height)
                .ok_or_else(|| anyhow!("it has no size"))?;
            let rgba = tools.picture(scratch, w, h)?;
            Ok(centred(&rgba, w, h, width, height))
        };
        let rgba = picture(&mut zip).map_err(|error| {
            anyhow!(
                "picture {} ({}): {error:#}",
                number + 1,
                name.rsplit('/').next().unwrap_or(name)
            )
        })?;
        page(number, &rgba, width, height, title(name))?;
    }
    Ok((u32::try_from(names.len())?, width, height))
}

/// A picture's title: its file name without folders, extension or the order number the app and
/// CLI put before it, so "0003 Welcome.png" is titled "Welcome".
fn title(name: &str) -> Option<Label> {
    let file = name.rsplit('/').next().unwrap_or(name);
    let stem = file.rsplit_once('.').map_or(file, |(stem, _)| stem);
    let stem = match stem.split_once(' ') {
        Some((order, rest)) if order.len() == 4 && order.bytes().all(|b| b.is_ascii_digit()) => {
            rest
        }
        _ => stem,
    };
    Label::try_from(stem.trim().to_owned()).ok()
}

/// The size inside `most_width` x `most_height` with the picture's shape, grown or shrunk to touch
/// two sides, as a slide fills the screen.
fn fitted(width: u32, height: u32, most_width: u32, most_height: u32) -> Option<(u32, u32)> {
    let (w, h) = (u64::from(width), u64::from(height));
    let (most_w, most_h) = (u64::from(most_width), u64::from(most_height));
    if w == 0 || h == 0 {
        return None;
    }
    let (w, h) = if w * most_h >= h * most_w {
        (most_w, (h * most_w / w).max(1))
    } else {
        ((w * most_h / h).max(1), most_h)
    };
    Some((u32::try_from(w).ok()?, u32::try_from(h).ok()?))
}

/// A black `width` x `height` page with the `w` x `h` picture in its middle, its clear parts black.
pub(crate) fn centred(rgba: &[u8], w: u32, h: u32, width: u32, height: u32) -> Vec<u8> {
    let index = |n: u32| usize::try_from(n).unwrap_or(0);
    let mut out = [0, 0, 0, 255].repeat(index(width) * index(height));
    let (left, top) = (index((width - w) / 2), index((height - h) / 2));
    let row = index(w) * 4;
    for (down, line) in rgba.chunks_exact(row).take(index(h)).enumerate() {
        let at = ((top + down) * index(width) + left) * 4;
        let Some(target) = out.get_mut(at..at + row) else {
            continue;
        };
        for (to, from) in target
            .as_chunks_mut::<4>()
            .0
            .iter_mut()
            .zip(line.as_chunks::<4>().0)
        {
            let &[red, green, blue, alpha] = from;
            let over = |c: u8| u8::try_from(u16::from(c) * u16::from(alpha) / 255).unwrap_or(c);
            *to = [over(red), over(green), over(blue), 255];
        }
    }
    out
}
