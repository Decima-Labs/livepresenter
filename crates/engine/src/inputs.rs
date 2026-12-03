//! Cameras and capture cards, read through FFmpeg's `AVFoundation` input and shown live on the
//! media layer. macOS's unique id names each, so a cue finds the same one again after a restart.

use std::io::Read;
use std::path::PathBuf;
use std::process::Child;
use std::sync::mpsc;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow, bail};
use livepresenter_api::inputs::{InputId, VideoInput};
use livepresenter_api::theme::{CANVAS_HEIGHT, CANVAS_WIDTH};

use crate::ffmpeg::{Tools, VIDEO_DEVICES};
use crate::video::Stream;

/// A folder holding `ffmpeg.txt`, read in place of asking the Mac, and `<index>.mp4` for each
/// input listed there, played in place of opening it: the loops never open a real camera.
pub const INPUTS_ENV: &str = "LIVEPRESENTER_VIDEO_INPUTS";
/// A camera offers only some rates and FFmpeg won't start on any other, so the common ones are
/// tried in turn.
const RATES: [&str; 6] = ["30", "29.97", "60", "59.94", "25", "50"];
/// Long enough for a capture card to lock onto its signal.
const FIRST_FRAME_WITHIN: Duration = Duration::from_secs(10);
/// How often a start that is waiting checks it is still wanted.
const WANTED_EVERY: Duration = Duration::from_millis(100);

/// An input and its place in FFmpeg's list.
struct Listed {
    index: u32,
    input: VideoInput,
}

/// The cameras and capture cards connected now, screens left out.
///
/// # Errors
/// FFmpeg couldn't list them.
pub fn list(tools: &Tools) -> Result<Vec<VideoInput>> {
    Ok(listed(tools)?.into_iter().map(|l| l.input).collect())
}

fn listed(tools: &Tools) -> Result<Vec<Listed>> {
    let log = match seam()? {
        Some(dir) => {
            let path = dir.join("ffmpeg.txt");
            std::fs::read_to_string(&path).with_context(|| format!("reading {}", path.display()))?
        }
        None => tools.video_devices()?,
    };
    Ok(log
        .lines()
        .skip_while(|line| !line.ends_with(VIDEO_DEVICES))
        .skip(1)
        .take_while(|line| !line.contains("AVFoundation audio devices:"))
        .filter_map(device_line)
        .collect())
}

/// Whether `input` is connected now.
///
/// # Errors
/// FFmpeg couldn't list the inputs.
pub fn connected(tools: &Tools, input: &InputId) -> Result<bool> {
    Ok(listed(tools)?.iter().any(|l| l.input.input == *input))
}

/// Starts `input`, waiting for its first frame so a camera that refuses every rate, or never
/// sends, is reported rather than shown as black. It gives up as soon as `wanted` turns false.
///
/// # Errors
/// It isn't connected, it didn't start, or it was no longer wanted.
pub fn start(tools: &Tools, input: &InputId, wanted: &dyn Fn() -> bool) -> Result<Stream> {
    let found = listed(tools)?
        .into_iter()
        .find(|l| l.input.input == *input)
        .ok_or_else(|| anyhow!("{input} isn't connected"))?;
    let (width, height) = (CANVAS_WIDTH, CANVAS_HEIGHT);
    if let Some(dir) = seam()? {
        let child = tools.feed(&dir.join(format!("{}.mp4", found.index)), width, height)?;
        return first_frame(child, 30.0, width, height, wanted);
    }
    for rate in RATES {
        if !wanted() {
            bail!("something else was shown before it started");
        }
        let child = tools.camera(input.as_str(), rate, width, height)?;
        match first_frame(child, rate.parse()?, width, height, wanted) {
            Ok(stream) => {
                tracing::info!(name = %found.input.name, rate, "the input is live");
                return Ok(stream);
            }
            Err(error) => tracing::debug!(rate, "the input didn't start: {error:#}"),
        }
    }
    bail!(
        "{} didn't start at any of {} frames a second",
        found.input.name,
        RATES.join(", ")
    )
}

fn first_frame(
    mut child: Child,
    rate: f64,
    width: u32,
    height: u32,
    wanted: &dyn Fn() -> bool,
) -> Result<Stream> {
    let mut stdout = child
        .stdout
        .take()
        .ok_or_else(|| anyhow!("FFmpeg has no output to read"))?;
    let bytes = usize::try_from(u64::from(width) * u64::from(height) * 4)?;
    let (tx, rx) = mpsc::channel();
    let reader = std::thread::spawn(move || {
        let mut frame = vec![0; bytes];
        let read = stdout.read_exact(&mut frame).map(|()| frame);
        let _ = tx.send(());
        (stdout, read)
    });
    let until = Instant::now() + FIRST_FRAME_WITHIN;
    let arrived = loop {
        match rx.recv_timeout(WANTED_EVERY) {
            Err(mpsc::RecvTimeoutError::Timeout) if wanted() && Instant::now() < until => {}
            got => break got.is_ok() && wanted(),
        }
    };
    if !arrived {
        let _ = child.kill();
    }
    let (stdout, read) = reader
        .join()
        .map_err(|_| anyhow!("the input's reader panicked"))?;
    let frame = match read {
        Ok(frame) if arrived => frame,
        _ => {
            let _ = child.kill();
            let _ = child.wait();
            bail!("it sent no picture");
        }
    };
    child.stdout = Some(stdout);
    Ok(Stream {
        child,
        width,
        height,
        period: Duration::from_secs_f64(1.0 / rate),
        sound: None,
        first: Some(frame),
        live: true,
    })
}

fn seam() -> Result<Option<PathBuf>> {
    let Some(dir) = std::env::var_os(INPUTS_ENV) else {
        return Ok(None);
    };
    let dir = PathBuf::from(dir);
    if !dir.is_absolute() {
        bail!("{INPUTS_ENV} is {}, not a full path", dir.display());
    }
    Ok(Some(dir))
}

/// `[AVFoundation indev @ 0x…] [0] FaceTime HD Camera  [uid:47B4B64B70674B9CAD2BAE273A71F4B5]`,
/// sometimes with ` [serial:…]` after. Screens have no id and are skipped. A device names itself
/// and a virtual camera picks its own id, so the id is the last one on the line, read whole.
fn device_line(line: &str) -> Option<Listed> {
    let rest = line.strip_prefix("[AVFoundation indev @ ")?;
    let rest = rest.split_once("] [")?.1;
    let (index, rest) = rest.split_once(']')?;
    let rest = rest.trim_end();
    let rest = rest
        .rsplit_once(" [serial:")
        .map_or(rest, |(before, _)| before);
    let (name, id) = rest.rsplit_once("  [uid:")?;
    let id = id.strip_suffix(']')?;
    let name = name.trim();
    if name.is_empty() {
        return None;
    }
    Some(Listed {
        index: index.parse().ok()?,
        input: VideoInput {
            input: InputId::try_from(id.to_owned()).ok()?,
            name: name.to_owned(),
        },
    })
}
