//! Reads a translation from a file other Bible software writes. Every fault names where it is
//! and what is wrong, and never quotes the file.

use super::format::{InsertError, Text};
use super::usfm;

#[derive(Debug, Default)]
pub struct Parsed {
    pub text: Text,
    pub skipped_books: u32,
}

#[derive(Debug, thiserror::Error)]
pub enum ImportError {
    #[error("it isn't UTF-8 text")]
    Encoding,
    #[error("it isn't a USFM file: one starts with a marker such as \\id")]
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
    #[error("a verse starts before any \\c names its chapter")]
    NoChapter,
    #[error(transparent)]
    Verse(InsertError),
}

pub fn read(bytes: &[u8]) -> Result<Parsed, ImportError> {
    let source = std::str::from_utf8(bytes).map_err(|_| ImportError::Encoding)?;
    let source = source.replace("\r\n", "\n").replace('\r', "\n");
    let source = source.trim_start_matches('\u{FEFF}').trim_start();
    if !source.starts_with('\\') {
        return Err(ImportError::Format);
    }
    let parsed = usfm::parse(source)?;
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
            '\u{180B}'..='\u{180F}'
            | '\u{2800}'
            | '\u{FE00}'..='\u{FE0F}'
            | '\u{FFFE}'
            | '\u{FFFF}'
            | '\u{E0100}'..='\u{E01EF}' => {}
            c => verse.push(c),
        }
    }
}
