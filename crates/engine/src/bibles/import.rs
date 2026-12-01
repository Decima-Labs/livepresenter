//! Reads a translation from a file other Bible software writes. Every fault names where it is
//! and what is wrong, and never quotes the file.

use super::format::{InsertError, Text};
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
    #[error("a second root element: an OSIS or Zefania file is imported on its own")]
    SecondRoot,
    #[error("a book, chapter or verse reference isn't one it reads")]
    Reference,
    #[error(transparent)]
    Verse(InsertError),
}

pub fn read(bytes: &[u8]) -> Result<Parsed, ImportError> {
    let source = std::str::from_utf8(bytes).map_err(|_| ImportError::Encoding)?;
    let source = source.replace("\r\n", "\n").replace('\r', "\n");
    let source = source.trim_start_matches('\u{FEFF}').trim_start();
    let parsed = if source.starts_with('\\') {
        usfm::parse(source)?
    } else if source.starts_with('<') {
        xml::parse(source)?
    } else {
        return Err(ImportError::Format);
    };
    if parsed.text.verse_count() == 0 {
        return Err(ImportError::Empty);
    }
    Ok(parsed)
}

/// Adds a run of a verse's words, turning line breaks and other control characters into spaces
/// and dropping the invisible characters a slide refuses.
pub fn clean_into(verse: &mut String, words: &str) {
    for c in words.chars() {
        match c {
            '~' => verse.push(' '),
            '¶' => {}
            '/' if verse.ends_with('/') => {
                verse.pop();
                verse.push(' ');
            }
            c if c.is_control() => verse.push(' '),
            c if livepresenter_api::hides_or_reorders(c) => {}
            c => verse.push(c),
        }
    }
}
