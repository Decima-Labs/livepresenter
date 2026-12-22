//! Cameras and capture cards, read through FFmpeg's `AVFoundation` input, and NDI sources on the
//! network, shown live on the media layer. macOS's unique id names each camera, and `ndi:` and its
//! name each NDI source, so a cue finds the same one again after a restart.

use std::collections::BTreeMap;
use std::io::{Read, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdin};
use std::sync::{Arc, Mutex, PoisonError, mpsc};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow, bail};
use livepresenter_api::inputs::{InputId, VideoInput};
use livepresenter_api::theme::{CANVAS_HEIGHT, CANVAS_WIDTH};
use livepresenter_decklink_sys::ndi::{Picture, Receiver};

use crate::ffmpeg::{Tools, VIDEO_DEVICES};
use crate::ndi::Ndi;
use crate::video::{Decoder, Stream};

/// A folder holding `ffmpeg.txt`, read in place of asking the Mac, and `<index>.mp4` for each
/// input listed there, played in place of opening it: the loops never open a real camera.
pub const INPUTS_ENV: &str = "LIVEPRESENTER_VIDEO_INPUTS";
/// A camera offers only some rates and FFmpeg won't start on any other, so the common ones are
/// tried in turn.
const RATES: [&str; 6] = ["30", "29.97", "60", "59.94", "25", "50"];
/// The rate each camera last started at, tried first, as each it refuses holds up a cut to it.
static WORKED: Mutex<BTreeMap<String, &str>> = Mutex::new(BTreeMap::new());
/// Long enough for a capture card to lock onto its signal.
const FIRST_FRAME_WITHIN: Duration = Duration::from_secs(10);
/// An NDI source sends as soon as it is connected, and a cue waiting longer outlasts the 10
/// seconds the CLI and the app wait for an answer.
const NDI_FIRST_FRAME_WITHIN: Duration = Duration::from_secs(5);
/// How often a start that is waiting checks it is still wanted.
const WANTED_EVERY: Duration = Duration::from_millis(100);
const NDI: &str = "ndi:";
const REPLACED: &str = "something else was shown before it started";

/// Whether a start, or an NDI source being passed on, is still wanted.
pub type Wanted = Arc<dyn Fn() -> bool + Send + Sync>;

/// An input and its place in FFmpeg's list.
struct Listed {
    index: u32,
    input: VideoInput,
}

/// The cameras and capture cards connected now, screens left out, then the NDI sources found.
///
/// # Errors
/// FFmpeg couldn't list the cameras.
pub fn list(tools: &Tools, ndi: &Ndi) -> Result<Vec<VideoInput>> {
    let cameras = listed(tools)?.into_iter().map(|l| l.input);
    Ok(cameras.chain(ndi_sources(ndi)).collect())
}

fn ndi_sources(ndi: &Ndi) -> impl Iterator<Item = VideoInput> {
    ndi.sources().into_iter().filter_map(|name| {
        Some(VideoInput {
            input: InputId::try_from(format!("{NDI}{name}")).ok()?,
            name,
        })
    })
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

/// Whether `input` arrives over the network rather than from a camera macOS guards.
pub fn is_ndi(input: &InputId) -> bool {
    input.as_str().starts_with(NDI)
}

/// Whether `input` is connected now, or found on the network.
///
/// # Errors
/// FFmpeg couldn't list the cameras.
pub fn connected(tools: &Tools, ndi: &Ndi, input: &InputId) -> Result<bool> {
    if let Some(name) = input.as_str().strip_prefix(NDI) {
        return Ok(ndi.sources().iter().any(|found| found == name));
    }
    Ok(listed(tools)?.iter().any(|l| l.input.input == *input))
}

/// Starts `input`, waiting for its first frame so a camera that refuses every rate, or never
/// sends, is reported rather than shown as black. It gives up as soon as `wanted` turns false.
///
/// # Errors
/// It isn't connected, it didn't start, or it was no longer wanted.
pub fn start(tools: &Tools, ndi: &Ndi, input: &InputId, wanted: &Wanted) -> Result<Stream> {
    if let Some(name) = input.as_str().strip_prefix(NDI) {
        return start_ndi(tools, ndi, name, wanted);
    }
    let wanted = &**wanted;
    let found = listed(tools)?
        .into_iter()
        .find(|l| l.input.input == *input)
        .ok_or_else(|| anyhow!("{input} isn't connected"))?;
    let (width, height) = (CANVAS_WIDTH, CANVAS_HEIGHT);
    if let Some(dir) = seam()? {
        let child = tools.feed(&dir.join(format!("{}.mp4", found.index)), width, height)?;
        return first_frame(child, width, height, wanted);
    }
    let worked = |rates: &BTreeMap<_, _>| rates.get(input.as_str()).copied();
    let known = worked(&WORKED.lock().unwrap_or_else(PoisonError::into_inner));
    let others = RATES.into_iter().filter(|rate| Some(*rate) != known);
    let mut why = None;
    for rate in known.into_iter().chain(others) {
        if !wanted() {
            bail!(REPLACED);
        }
        let child = tools.camera(input.as_str(), rate, width, height)?;
        match first_frame(child, width, height, wanted) {
            Ok(stream) => {
                tracing::info!(name = %found.input.name, rate, "the input is live");
                let mut rates = WORKED.lock().unwrap_or_else(PoisonError::into_inner);
                rates.insert(input.as_str().to_owned(), rate);
                return Ok(stream);
            }
            Err(error) => {
                tracing::debug!(rate, "the input didn't start: {error:#}");
                // A camera refuses most rates only for lacking them, which says nothing of why
                // the one it has didn't start.
                why = why
                    .filter(|kept: &String| !kept.contains("framerate"))
                    .or_else(|| Some(format!("{error:#}")));
            }
        }
    }
    bail!(
        "{} didn't start at any of {} frames a second: {}",
        found.input.name,
        RATES.join(", "),
        why.unwrap_or_default()
    )
}

/// An NDI source arrives as frames in the engine, so FFmpeg is handed them on its standard input
/// and fits them to the canvas as it does a camera. The source ending, changing size or no longer
/// being wanted closes that input, which ends FFmpeg and takes the source off the screens.
fn start_ndi(tools: &Tools, ndi: &Ndi, name: &str, wanted: &Wanted) -> Result<Stream> {
    let mut receiver = ndi.receiver(name)?;
    let until = Instant::now() + NDI_FIRST_FRAME_WITHIN;
    let picture = loop {
        if !wanted() {
            bail!(REPLACED);
        }
        if let Some(picture) = receiver.capture(wanted_ms())? {
            break picture;
        }
        if Instant::now() >= until {
            bail!("{name} sent no picture");
        }
    };
    let (num, den) = picture.rate;
    let rate = Some(f64::from(num) / f64::from(den.max(1)))
        .filter(|rate| (1.0..=240.0).contains(rate))
        .unwrap_or(30.0);
    let (width, height) = (CANVAS_WIDTH, CANVAS_HEIGHT);
    let mut child = tools.raw_feed((picture.width, picture.height), rate, width, height)?;
    let stdin = child
        .stdin
        .take()
        .ok_or_else(|| anyhow!("FFmpeg has no input to write to"))?;
    let passing = Arc::clone(wanted);
    let source = name.to_owned();
    let passed = std::thread::Builder::new()
        .name("ndi input".to_owned())
        .spawn(move || pass_on(receiver, stdin, &picture, &*passing, &source));
    if let Err(error) = passed {
        let _ = child.kill();
        let _ = child.wait();
        return Err(error).context("starting the NDI input");
    }
    let stream = first_frame(child, width, height, &**wanted)?;
    tracing::info!(name, rate, "the NDI source is live");
    Ok(stream)
}

fn pass_on(
    mut receiver: Receiver,
    mut feed: ChildStdin,
    first: &Picture,
    wanted: &dyn Fn() -> bool,
    name: &str,
) {
    let size = (first.width, first.height);
    if feed.write_all(&first.bgra).is_err() {
        return;
    }
    while wanted() {
        match receiver.capture(wanted_ms()) {
            Ok(None) => {}
            Ok(Some(picture)) if (picture.width, picture.height) == size => {
                if feed.write_all(&picture.bgra).is_err() {
                    return;
                }
            }
            Ok(Some(_)) => {
                tracing::warn!(
                    name,
                    "the NDI source changed size, so it's taken off the screens"
                );
                return;
            }
            Err(error) => {
                tracing::warn!(name, %error, "the NDI source stopped");
                return;
            }
        }
    }
}

fn wanted_ms() -> u32 {
    u32::try_from(WANTED_EVERY.as_millis()).unwrap_or(u32::MAX)
}

fn first_frame(
    mut child: Child,
    width: u32,
    height: u32,
    wanted: &dyn Fn() -> bool,
) -> Result<Stream> {
    let mut stdout = child
        .stdout
        .take()
        .ok_or_else(|| anyhow!("FFmpeg has no output to read"))?;
    let complaint = child.stderr.take().map(crate::ffmpeg::complaint);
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
            match complaint.and_then(|said| said.join().ok().flatten()) {
                Some(said) => bail!("it sent no picture: {said}"),
                None => bail!("it sent no picture"),
            }
        }
    };
    child.stdout = Some(stdout);
    Ok(Stream {
        child: Decoder(child),
        width,
        height,
        from: Duration::ZERO,
        start: Duration::ZERO,
        end: None,
        sound: None,
        first: Some(frame),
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
    if id.starts_with(NDI) {
        return None;
    }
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
