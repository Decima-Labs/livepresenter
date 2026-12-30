//! A PDF drawn as one canvas-sized page per PDF page. A PDF is untrusted, so the pure-Rust
//! hayro renderer reads it in a child process, the engine's own program started with [`FLAG`]:
//! the file arrives on its stdin, it writes nothing to disk, and it answers with raw pages on its
//! stdout, each followed by the words of the comments left on it, kept as the page's notes. The
//! engine kills it once it overruns its time or memory, checks every count and size it sends, and
//! words every refusal itself, so nothing the file says reaches the operator but those notes.

use std::fs::File;
use std::io::{Read, Write};
use std::path::Path;
use std::process::{Child, Command, ExitCode, Stdio};
use std::sync::mpsc;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail, ensure};
use hayro::hayro_interpret::InterpreterSettings;
use hayro::hayro_syntax::object::dict::keys::{ANNOTS, CONTENTS, SUBTYPE};
use hayro::hayro_syntax::object::{Array, Dict, Name};
use hayro::hayro_syntax::page::Page;
use hayro::hayro_syntax::{LoadPdfError, Pdf};
use hayro::vello_cpu::color::palette::css::WHITE;
use hayro::{PixmapSettings, RenderCache, RenderSettings};
use livepresenter_api::library::{MEDIA_PAGES_MAX, MEDIA_PDF_MAX_BYTES};
use livepresenter_api::theme::{CANVAS_HEIGHT, CANVAS_WIDTH};

pub const FLAG: &str = "--draw-pdf";
const IMPORT_WITHIN: Duration = Duration::from_secs(300);
const MEMORY_MAX_BYTES: u64 = 2 << 30;
const MEMORY_EVERY: Duration = Duration::from_millis(250);
const HEADER_WITHIN: usize = 1024;
const PAGE_BYTES: usize = CANVAS_WIDTH as usize * CANVAS_HEIGHT as usize * 4;
/// The most of a page's notes the child sends; the rest is cut.
pub const NOTES_MAX_BYTES: usize = 16 << 10;

/// Why the child gave up, as its exit code.
#[derive(Debug, Clone, Copy)]
enum Refusal {
    Unreadable = 10,
    Locked = 11,
    NoPages = 12,
    TooMany = 13,
    NoSize = 14,
    TooBig = 15,
    Gone = 16,
}

impl Refusal {
    fn from_code(code: i32) -> Option<Self> {
        [
            Self::Unreadable,
            Self::Locked,
            Self::NoPages,
            Self::TooMany,
            Self::NoSize,
            Self::TooBig,
            Self::Gone,
        ]
        .into_iter()
        .find(|refusal| *refusal as i32 == code)
    }

    fn reason(self) -> String {
        match self {
            Self::Unreadable | Self::Gone => "it isn't a PDF LivePresenter can read".into(),
            Self::Locked => {
                "it's locked with a password; save a copy without one and import that".into()
            }
            Self::NoPages => "it has no pages".into(),
            Self::TooMany => format!("it has more than {MEDIA_PAGES_MAX} pages"),
            Self::NoSize => "a page in it has no size".into(),
            Self::TooBig => too_big(),
        }
    }
}

fn too_big() -> String {
    format!("it's bigger than {} MB", MEDIA_PDF_MAX_BYTES >> 20)
}

/// Whether the file has a PDF's header within its first kilobyte, where readers look for it.
pub fn is_pdf(file: &Path) -> bool {
    let mut start = Vec::with_capacity(HEADER_WITHIN);
    File::open(file).is_ok_and(|file| {
        file.take(HEADER_WITHIN as u64)
            .read_to_end(&mut start)
            .is_ok()
    }) && start.windows(5).any(|window| window == b"%PDF-")
}

/// Whether this process was started to draw a PDF for the engine.
pub fn requested() -> bool {
    let mut args = std::env::args_os().skip(1);
    matches!((args.next(), args.next()), (Some(flag), None) if flag == FLAG)
}

/// Draws the PDF on stdin to stdout as the engine asked, for this process to end with.
pub fn serve() -> ExitCode {
    if livepresenter_decklink_sys::close_inherited().is_err() {
        return ExitCode::from(Refusal::Gone as u8);
    }
    if livepresenter_decklink_sys::end_with_parent(MEMORY_EVERY).is_err() {
        return ExitCode::from(Refusal::Gone as u8);
    }
    confine(IMPORT_WITHIN);
    match draw(std::io::stdin().lock(), std::io::stdout().lock()) {
        Ok(()) => ExitCode::SUCCESS,
        Err(refusal) => ExitCode::from(refusal as u8),
    }
}

/// Takes away what reading an untrusted file never needs: writing files, starting programs,
/// opening more files, more than `within` of CPU time, and a core dump of what the file held.
pub(crate) fn confine(within: Duration) {
    use rustix::process::{Resource, Rlimit, setrlimit};
    let at_most = |most: u64| Rlimit {
        current: Some(most),
        maximum: Some(most),
    };
    for (resource, most) in [
        (Resource::Fsize, 0),
        (Resource::Core, 0),
        (Resource::Nproc, 0),
        (Resource::Nofile, 3),
        (Resource::Cpu, within.as_secs()),
    ] {
        let _ = setrlimit(resource, at_most(most));
    }
}

fn draw(input: impl Read, mut out: impl Write) -> Result<(), Refusal> {
    let mut bytes = Vec::new();
    input
        .take(MEDIA_PDF_MAX_BYTES + 1)
        .read_to_end(&mut bytes)
        .map_err(|_| Refusal::Unreadable)?;
    if bytes.len() as u64 > MEDIA_PDF_MAX_BYTES {
        return Err(Refusal::TooBig);
    }
    let pdf = Pdf::new(bytes).map_err(|error| match error {
        LoadPdfError::Decryption(_) => Refusal::Locked,
        LoadPdfError::Invalid => Refusal::Unreadable,
    })?;
    let pages = pdf.pages();
    let count = u32::try_from(pages.len()).map_err(|_| Refusal::TooMany)?;
    if count == 0 {
        return Err(Refusal::NoPages);
    }
    if count > MEDIA_PAGES_MAX {
        return Err(Refusal::TooMany);
    }
    out.write_all(&count.to_le_bytes())
        .map_err(|_| Refusal::Gone)?;
    let cache = RenderCache::new();
    let settings = InterpreterSettings::default();
    #[allow(clippy::cast_precision_loss)]
    let (width, height) = (CANVAS_WIDTH as f32, CANVAS_HEIGHT as f32);
    for page in pages.iter() {
        let (w, h) = page.render_dimensions();
        let scale = (width / w).min(height / h);
        #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
        let (drawn_w, drawn_h) = ((w * scale) as u32, (h * scale) as u32);
        if !(scale.is_finite() && scale > 0.0) || drawn_w == 0 || drawn_h == 0 {
            return Err(Refusal::NoSize);
        }
        let pixmap = hayro::render(
            page,
            &cache,
            &settings,
            &RenderSettings::default(),
            &PixmapSettings {
                x_scale: scale,
                y_scale: scale,
                bg_color: WHITE,
            },
        );
        let (drawn_w, drawn_h) = (u32::from(pixmap.width()), u32::from(pixmap.height()));
        if drawn_w == 0 || drawn_h == 0 || drawn_w > CANVAS_WIDTH || drawn_h > CANVAS_HEIGHT {
            return Err(Refusal::NoSize);
        }
        let rgba = crate::pictures::centred(
            pixmap.data_as_u8_slice(),
            drawn_w,
            drawn_h,
            CANVAS_WIDTH,
            CANVAS_HEIGHT,
        );
        out.write_all(&rgba).map_err(|_| Refusal::Gone)?;
        let notes = notes(page);
        let notes = cut(&notes, NOTES_MAX_BYTES).as_bytes();
        out.write_all(&u32::try_from(notes.len()).unwrap_or(0).to_le_bytes())
            .and_then(|()| out.write_all(notes))
            .map_err(|_| Refusal::Gone)?;
    }
    out.flush().map_err(|_| Refusal::Gone)
}

/// The words of the comments left on the page, the sticky notes Preview and Acrobat add, one
/// after another; a PDF has no other place for a slide's speaker notes.
fn notes(page: &Page<'_>) -> String {
    let Some(annotations) = page.raw().get::<Array<'_>>(ANNOTS) else {
        return String::new();
    };
    annotations
        .iter::<Dict<'_>>()
        .filter(|annotation| {
            annotation
                .get::<Name<'_>>(SUBTYPE)
                .is_some_and(|kind| kind.as_ref() == b"Text")
        })
        .filter_map(|annotation| {
            annotation.get::<hayro::hayro_syntax::object::String<'_>>(CONTENTS)
        })
        .map(|words| text_string(words.as_bytes()))
        .filter(|words| !words.trim().is_empty())
        .collect::<Vec<_>>()
        .join("\n\n")
}

/// A PDF text string as text: UTF-16 or UTF-8 after its byte order mark, else one character a
/// byte, as `PDFDocEncoding` is for the letters people type.
fn text_string(bytes: &[u8]) -> String {
    let text = if let Some(utf16) = bytes.strip_prefix(&[0xFE, 0xFF]) {
        char::decode_utf16(
            utf16
                .as_chunks::<2>()
                .0
                .iter()
                .map(|pair| u16::from_be_bytes(*pair)),
        )
        .map(|c| c.unwrap_or(char::REPLACEMENT_CHARACTER))
        .collect()
    } else if let Some(utf8) = bytes.strip_prefix(&[0xEF, 0xBB, 0xBF]) {
        String::from_utf8_lossy(utf8).into_owned()
    } else {
        bytes.iter().copied().map(char::from).collect()
    };
    text.replace("\r\n", "\n").replace('\r', "\n")
}

/// The longest start of `text` within `most` bytes that ends on a character.
fn cut(text: &str, most: usize) -> &str {
    let mut end = text.len().min(most);
    while !text.is_char_boundary(end) {
        end -= 1;
    }
    &text[..end]
}

/// What the child sends, read off its stdout on a thread of its own.
enum Sent {
    Count(u32),
    Page(Vec<u8>, Option<String>),
    Ended,
}

/// Draws each page of the PDF at `source` as a canvas-sized page, handing each to `page` in
/// order with its notes. Gives up once `stop` says so. The page count and size.
pub fn render(
    source: &Path,
    stop: &dyn Fn() -> bool,
    mut page: impl FnMut(u32, &[u8], u32, u32, Option<String>) -> Result<()>,
) -> Result<(u32, u32, u32)> {
    let size = std::fs::metadata(source)
        .context("reading the PDF's size")?
        .len();
    ensure!(size <= MEDIA_PDF_MAX_BYTES, "{}", too_big());
    let program = std::env::current_exe().context("finding the engine's program")?;
    let mut child = Command::new(program)
        .arg(FLAG)
        .env_clear()
        .stdin(File::open(source).context("opening the PDF")?)
        .stdout(Stdio::piped())
        .stderr(Stdio::null())
        .spawn()
        .context("starting the PDF reader")?;
    let stdout = child.stdout.take();
    let (sender, sent) = mpsc::sync_channel(1);
    let reader = std::thread::spawn(move || {
        let Some(mut stdout) = stdout else {
            let _ = sender.send(Sent::Ended);
            return;
        };
        let mut count = [0_u8; 4];
        if stdout.read_exact(&mut count).is_ok()
            && sender.send(Sent::Count(u32::from_le_bytes(count))).is_ok()
        {
            loop {
                let mut rgba = vec![0_u8; PAGE_BYTES];
                let mut length = [0_u8; 4];
                if stdout.read_exact(&mut rgba).is_err() || stdout.read_exact(&mut length).is_err()
                {
                    break;
                }
                let length = u32::from_le_bytes(length) as usize;
                if length > NOTES_MAX_BYTES {
                    break;
                }
                let mut notes = vec![0_u8; length];
                if stdout.read_exact(&mut notes).is_err() {
                    break;
                }
                let notes = String::from_utf8(notes)
                    .ok()
                    .filter(|notes| !notes.is_empty());
                if sender.send(Sent::Page(rgba, notes)).is_err() {
                    break;
                }
            }
        }
        let _ = sender.send(Sent::Ended);
    });
    let drawn = receive(&mut child, &sent, stop, &mut page);
    if drawn.is_err() {
        let _ = child.kill();
    }
    drop(sent);
    let status = child.wait();
    let _ = reader.join();
    let pages = drawn?;
    let status = status.context("waiting for the PDF reader")?;
    if !status.success() {
        bail!("{}", ended(status.code()));
    }
    Ok((pages, CANVAS_WIDTH, CANVAS_HEIGHT))
}

/// Hands on each page the child sends until it has sent them all, checking between them that it
/// is still in time and within its memory.
fn receive(
    child: &mut Child,
    sent: &mpsc::Receiver<Sent>,
    stop: &dyn Fn() -> bool,
    page: &mut impl FnMut(u32, &[u8], u32, u32, Option<String>) -> Result<()>,
) -> Result<u32> {
    let deadline = Instant::now() + IMPORT_WITHIN;
    let mut expected = None;
    let mut done = 0_u32;
    loop {
        ensure!(!stop(), "the import was stopped");
        ensure!(
            Instant::now() < deadline,
            "it took longer than {} minutes to draw",
            IMPORT_WITHIN.as_secs() / 60
        );
        ensure!(
            memory(child.id()).is_none_or(|bytes| bytes <= MEMORY_MAX_BYTES),
            "it needed more than {} GB of memory to draw",
            MEMORY_MAX_BYTES >> 30
        );
        match sent.recv_timeout(MEMORY_EVERY) {
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) | Ok(Sent::Ended) => {
                let code = child.wait().ok().and_then(|status| status.code());
                bail!("{}", ended(code));
            }
            Ok(Sent::Count(count)) => {
                ensure!(
                    expected.is_none() && (1..=MEDIA_PAGES_MAX).contains(&count),
                    "the PDF reader went wrong"
                );
                expected = Some(count);
            }
            Ok(Sent::Page(rgba, notes)) => {
                let Some(count) = expected else {
                    bail!("the PDF reader went wrong");
                };
                page(done, &rgba, CANVAS_WIDTH, CANVAS_HEIGHT, notes)?;
                done += 1;
                if done == count {
                    return Ok(done);
                }
            }
        }
    }
}

/// What the child's exit code says went wrong.
fn ended(code: Option<i32>) -> String {
    code.and_then(Refusal::from_code)
        .map_or_else(|| "it couldn't be drawn".into(), Refusal::reason)
}

/// How much memory the child holds, by `ps`, since nothing on macOS caps it.
pub(crate) fn memory(pid: u32) -> Option<u64> {
    let out = Command::new("/bin/ps")
        .args(["-o", "rss=", "-p", &pid.to_string()])
        .env_clear()
        .stdin(Stdio::null())
        .stderr(Stdio::null())
        .output()
        .ok()?;
    let kilobytes: u64 = String::from_utf8_lossy(&out.stdout).trim().parse().ok()?;
    Some(kilobytes << 10)
}
