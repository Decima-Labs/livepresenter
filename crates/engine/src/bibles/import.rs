//! Reads a translation from a file other Bible software writes. Every fault names where it is
//! and what is wrong, and never quotes the file.

use std::borrow::Cow;

use super::format::{InsertError, Text, VERSE_MAX_CHARS};
use super::{usfm, xml};

#[derive(Debug, Default)]
pub struct Parsed {
    pub text: Text,
    pub skipped_books: u32,
}

#[derive(Debug, thiserror::Error)]
pub enum ImportError {
    #[error("it isn't UTF-8 text")]
    Encoding,
    #[error(
        "it isn't a USFM, OSIS or Zefania file: USFM starts with a marker such as \\id, OSIS with <osis> and Zefania with <XMLBIBLE>"
    )]
    Format,
    #[error("it holds no verses of the 66-book canon")]
    Empty,
    #[error("line {line}: {fault}")]
    At { line: usize, fault: Fault },
}

#[derive(Debug, thiserror::Error)]
pub enum Fault {
    #[error("a backslash starts no marker")]
    Marker,
    #[error("a chapter or verse number is missing or outside 1 to 200")]
    Number,
    #[error("a footnote, cross reference or figure never closes")]
    Unclosed,
    #[error("a chapter starts before any \\id names its book")]
    NoBook,
    #[error("a verse starts before its chapter does")]
    NoChapter,
    #[error("it isn't well-formed XML")]
    Xml,
    #[error("a DOCTYPE isn't read, as one can declare entities")]
    Doctype,
    #[error("an entity other than XML's own five, or a character reference to no character")]
    Entity,
    #[error("elements nest more than {} deep", xml::DEPTH_MAX)]
    Deep,
    #[error(
        "a second root element, or words after the first: an OSIS or Zefania file is imported on its own"
    )]
    SecondRoot,
    #[error("a book, chapter or verse reference isn't one it reads")]
    Reference,
    #[error(transparent)]
    Verse(InsertError),
}

pub fn read(bytes: &[u8]) -> Result<Parsed, ImportError> {
    let source = std::str::from_utf8(bytes).map_err(|_| ImportError::Encoding)?;
    let source = normalise(source);
    let body = source.trim_start();
    let parsed = if body.starts_with('\\') {
        usfm::parse(&source)?
    } else if body.starts_with('<') {
        xml::parse(&source)?
    } else {
        return Err(ImportError::Format);
    };
    if parsed.text.verse_count() == 0 {
        return Err(ImportError::Empty);
    }
    Ok(parsed)
}

/// Turns CR and CRLF line ends into LF and drops byte-order marks before the first marker,
/// keeping the blank lines there so a fault names the line an editor shows. A file with
/// neither is borrowed, not copied, since it can be 32 MiB.
fn normalise(source: &str) -> Cow<'_, str> {
    let body = source.trim_start_matches(|c: char| c.is_whitespace() || c == '\u{FEFF}');
    let lead = source.len() - body.len();
    if !source.contains('\r') && !source.get(..lead).unwrap_or_default().contains('\u{FEFF}') {
        return Cow::Borrowed(source);
    }
    let mut out = String::with_capacity(source.len());
    let mut chars = source.char_indices().peekable();
    while let Some((at, c)) = chars.next() {
        match c {
            '\r' => {
                out.push('\n');
                chars.next_if(|&(_, next)| next == '\n');
            }
            '\u{FEFF}' if at < lead => {}
            c => out.push(c),
        }
    }
    Cow::Owned(out)
}

/// Adds a run of a verse's words, turning line breaks and other control characters into spaces
/// and dropping the invisible characters a slide refuses. Runs of spaces keep one, and a verse
/// stops growing once it is past what a verse may hold, so a file of one huge verse costs no
/// more memory than its size while the verse is still refused as too long.
pub fn clean_into(verse: &mut String, words: &str) {
    for c in words.chars() {
        if verse.len() > 4 * VERSE_MAX_CHARS + 8 {
            return;
        }
        match c {
            ' ' | '~' if verse.ends_with(' ') => {}
            '~' => verse.push(' '),
            '¶' => {}
            '/' if verse.ends_with('/') => {
                verse.pop();
                verse.push(' ');
            }
            c if c.is_whitespace() || c.is_control() => {
                if !verse.ends_with(' ') {
                    verse.push(' ');
                }
            }
            c if livepresenter_api::hides_or_reorders(c) => {}
            c => verse.push(c),
        }
    }
}
