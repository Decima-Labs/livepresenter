//! A phone photo, JPEG or HEIF, decoded by the Mac's own `ImageIO`, which reads a HEIF photo's
//! tiles and a photo's orientation itself and scales while it decodes. A photo is untrusted, so
//! it is decoded in a child process, the engine's own program started with [`FLAG`], as a PDF
//! is: the file arrives on its stdin, and it answers with the picture's size and raw pixels on
//! its stdout. The engine kills it once it overruns its time or memory and checks the size it
//! sends.

use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;
use std::process::{Command, ExitCode, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail, ensure};
use livepresenter_api::library::MEDIA_FILE_MAX_BYTES;
use livepresenter_decklink_sys::photo::Photo;

use crate::ffmpeg::MAX_SIDE;
use crate::media::{PAGE_MAX_HEIGHT, PAGE_MAX_WIDTH, fit};

pub const FLAG: &str = "--decode-photo";
const DECODE_WITHIN: Duration = Duration::from_secs(60);
const MEMORY_MAX_BYTES: u64 = 2 << 30;
const MEMORY_EVERY: Duration = Duration::from_millis(250);
/// The HEIF brands an iPhone or another camera writes after `ftyp`.
const HEIF_BRANDS: [&[u8; 4]; 8] = [
    b"heic", b"heix", b"hevc", b"hevx", b"heim", b"heis", b"mif1", b"msf1",
];

/// Why the child gave up, as its exit code.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Refusal {
    NotAPhoto = 10,
    Unreadable = 11,
    TooBig = 12,
    Gone = 13,
}

impl Refusal {
    fn from_code(code: i32) -> Option<Self> {
        [Self::NotAPhoto, Self::Unreadable, Self::TooBig, Self::Gone]
            .into_iter()
            .find(|refusal| *refusal as i32 == code)
    }

    fn reason(self) -> String {
        match self {
            Self::NotAPhoto | Self::Unreadable => "the photo couldn't be read".into(),
            Self::TooBig => format!("its picture isn't 1 to {MAX_SIDE} pixels on each side"),
            Self::Gone => "the photo reader stopped".into(),
        }
    }
}

/// Whether `file` starts as a JPEG or a HEIF photo does, whatever it is called.
pub fn is_photo(file: &Path) -> bool {
    let mut head = [0_u8; 12];
    let Ok(mut opened) = File::open(file) else {
        return false;
    };
    if opened.read_exact(&mut head).is_err() {
        return false;
    }
    head.starts_with(&[0xFF, 0xD8, 0xFF])
        || (head.get(4..8) == Some(b"ftyp")
            && HEIF_BRANDS
                .iter()
                .any(|brand| head.get(8..12) == Some(&brand[..])))
}

/// Whether this process was started to decode a photo for the engine.
pub fn requested() -> bool {
    let mut args = std::env::args_os().skip(1);
    matches!((args.next(), args.next()), (Some(flag), None) if flag == FLAG)
}

/// Decodes the photo on stdin to stdout as the engine asked, for this process to end with.
pub fn serve() -> ExitCode {
    if livepresenter_decklink_sys::close_inherited().is_err() {
        return ExitCode::from(Refusal::Gone as u8);
    }
    if livepresenter_decklink_sys::end_with_parent(MEMORY_EVERY).is_err() {
        return ExitCode::from(Refusal::Gone as u8);
    }
    livepresenter_decklink_sys::photo::load_heif_decoder();
    crate::pdf::confine(DECODE_WITHIN);
    match decode(std::io::stdin().lock(), std::io::stdout().lock()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(refusal) => ExitCode::from(refusal as u8),
    }
}

fn decode(input: impl Read, mut out: impl Write) -> Result<(), Refusal> {
    let mut bytes = Vec::new();
    input
        .take(MEDIA_FILE_MAX_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| Refusal::Gone)?;
    let photo = Photo::read(&bytes).ok_or(Refusal::NotAPhoto)?;
    if !(1..=MAX_SIDE).contains(&photo.width) || !(1..=MAX_SIDE).contains(&photo.height) {
        return Err(Refusal::TooBig);
    }
    let (width, height) = fit(photo.width, photo.height, PAGE_MAX_WIDTH, PAGE_MAX_HEIGHT);
    let rgba = photo.pixels(width, height).ok_or(Refusal::Unreadable)?;
    out.write_all(&width.to_le_bytes())
        .and_then(|()| out.write_all(&height.to_le_bytes()))
        .and_then(|()| out.write_all(&rgba))
        .and_then(|()| out.flush())
        .map_err(|_| Refusal::Gone)
}

/// The photo at `source`, fitted within a page and turned as it was taken, as 8-bit RGBA rows
/// with its width and height; None when `ImageIO` doesn't take it for a JPEG or HEIF photo after
/// all. Gives up once `stop` says so.
pub fn picture(source: &Path, stop: &dyn Fn() -> bool) -> Result<Option<(Vec<u8>, u32, u32)>> {
    let program = std::env::current_exe().context("finding the engine's program")?;
    let mut child = Command::new(program)
        .arg(FLAG)
        .env_clear()
        .stdin(File::open(source).context("opening the photo")?)
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .context("starting the photo reader")?;
    let stdout = child.stdout.take();
    let (sender, sent) = mpsc::sync_channel(1);
    let reader = std::thread::spawn(move || {
        let _ = sender.send(stdout.and_then(|mut stdout| read_picture(&mut stdout)));
    });
    let deadline = Instant::now() + DECODE_WITHIN;
    let read = loop {
        if stop() {
            break Err(anyhow::anyhow!("the import was stopped"));
        }
        if Instant::now() >= deadline {
            break Err(anyhow::anyhow!(
                "it took longer than {} seconds to read",
                DECODE_WITHIN.as_secs()
            ));
        }
        if crate::pdf::memory(child.id()).is_some_and(|bytes| bytes > MEMORY_MAX_BYTES) {
            break Err(anyhow::anyhow!(
                "it needed more than {} GB of memory to read",
                MEMORY_MAX_BYTES >> 30
            ));
        }
        match sent.recv_timeout(MEMORY_EVERY) {
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => break Ok(None),
            Ok(picture) => break Ok(picture),
        }
    };
    if read.is_err() {
        let _ = child.kill();
    }
    let status = child.wait();
    let _ = reader.join();
    let read = read?;
    let status = status.context("waiting for the photo reader")?;
    let refusal = status.code().and_then(Refusal::from_code);
    if refusal == Some(Refusal::NotAPhoto) {
        return Ok(None);
    }
    if !status.success() {
        bail!(
            "{}",
            refusal.map_or_else(|| "the photo couldn't be read".into(), Refusal::reason)
        );
    }
    let picture = read.context("the photo reader went wrong")?;
    ensure!(
        picture.0.len() == pixels(picture.1, picture.2),
        "the photo reader went wrong"
    );
    Ok(Some(picture))
}

/// The size and pixels the child sent, if they are a page's worth at most.
fn read_picture(stdout: &mut impl Read) -> Option<(Vec<u8>, u32, u32)> {
    let mut size = [0_u8; 8];
    stdout.read_exact(&mut size).ok()?;
    let (width, height) = size.split_at(4);
    let width = u32::from_le_bytes(width.try_into().ok()?);
    let height = u32::from_le_bytes(height.try_into().ok()?);
    if !(1..=PAGE_MAX_WIDTH).contains(&width) || !(1..=PAGE_MAX_HEIGHT).contains(&height) {
        return None;
    }
    let mut rgba = vec![0_u8; pixels(width, height)];
    stdout.read_exact(&mut rgba).ok()?;
    Some((rgba, width, height))
}

fn pixels(width: u32, height: u32) -> usize {
    width as usize * height as usize * 4
}
