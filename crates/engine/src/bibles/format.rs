//! The engine's own Bible file: a small header naming the translation, then each book as its
//! own zlib stream, so a translation of the whole canon stays near a megabyte.
//!
//! ```text
//! "LPBIBLE1"
//! u32 LE  length of the header, then the header: a BibleSummary as JSON
//! u8      how many books
//! per book: u8 its place in the canon (0 = Genesis), u32 LE length of its stream
//! the streams, in that order
//! ```
//!
//! A book's stream holds UTF-8 lines: first its chapters' verse counts separated by spaces, then
//! one line per verse in order. A verse the translation leaves out is an empty line.

use std::io::Read;

use livepresenter_api::SlideText;
use livepresenter_api::library::{BibleSummary, Book, VERSE_NUMBER_MAX};

use super::books::{self, CANON};

const MAGIC: &[u8; 8] = b"LPBIBLE1";
const HEADER_MAX_BYTES: usize = 4 * 1024;
/// Far more than the longest book, Psalms, at about 250 KB in any English translation.
pub const BOOK_MAX_BYTES: usize = 2 * 1024 * 1024;
/// Far longer than the longest verse in the canon, Esther 8:9, in any translation.
pub const VERSE_MAX_CHARS: usize = 1500;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum FormatError {
    #[error("it isn't a LivePresenter Bible file")]
    Magic,
    #[error("it ends early")]
    Truncated,
    #[error("its header isn't a translation's id, name and licence")]
    Header,
    #[error("it holds a book outside the 66-book canon")]
    UnknownBook,
    #[error("it holds a book twice")]
    RepeatedBook,
    #[error("a book's text doesn't decompress, or is over {BOOK_MAX_BYTES} bytes")]
    Stream,
    #[error("a book's text isn't UTF-8")]
    Encoding,
    #[error("a book's verse counts are missing or out of range")]
    Counts,
    #[error("a book has more or fewer verses than its counts say")]
    VerseCount,
    #[error(
        "a verse is over {VERSE_MAX_CHARS} characters or holds a control or invisible character"
    )]
    Verse,
    #[error("it has bytes after its last book")]
    Trailing,
    #[error("it holds no verses")]
    Empty,
}

/// One translation's words: for each book of the canon it holds, its chapters, each a list of
/// verses in order. An empty verse is one the translation leaves out.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Text {
    books: Vec<Option<Vec<Vec<Box<str>>>>>,
}

impl Text {
    /// The verses of one chapter, counting chapters from 1.
    pub fn chapter(&self, book: Book, chapter: u16) -> Option<&[Box<str>]> {
        let chapters = self.books.get(books::index(book))?.as_ref()?;
        chapters
            .get(usize::from(chapter).checked_sub(1)?)
            .map(Vec::as_slice)
    }

    /// Every verse that has words, as (book, chapter, verse, words), in canon order.
    pub fn verses(&self) -> impl Iterator<Item = (Book, u16, u16, &str)> {
        self.books.iter().zip(CANON).flat_map(|(chapters, info)| {
            chapters
                .iter()
                .flatten()
                .zip(1_u16..)
                .flat_map(move |(verses, chapter)| {
                    verses
                        .iter()
                        .zip(1_u16..)
                        .filter(|(text, _)| !text.is_empty())
                        .map(move |(text, verse)| (info.book, chapter, verse, &**text))
                })
        })
    }

    pub fn verse_count(&self) -> usize {
        self.verses().count()
    }
}

fn verse_ok(words: &str) -> bool {
    words.chars().count() <= VERSE_MAX_CHARS
        && !words.contains(['\n', '\t', '\r'])
        && SlideText::try_from(words.to_owned()).is_ok()
}

fn header(bytes: &[u8]) -> Result<(BibleSummary, &[u8]), FormatError> {
    let mut reader = bytes;
    let mut magic = [0_u8; 8];
    reader
        .read_exact(&mut magic)
        .map_err(|_| FormatError::Magic)?;
    if &magic != MAGIC {
        return Err(FormatError::Magic);
    }
    let length = usize::try_from(read_u32(&mut reader)?).map_err(|_| FormatError::Header)?;
    if length > HEADER_MAX_BYTES {
        return Err(FormatError::Header);
    }
    let header = reader.get(..length).ok_or(FormatError::Truncated)?;
    let rest = reader.get(length..).ok_or(FormatError::Truncated)?;
    let summary = serde_json::from_slice(header).map_err(|_| FormatError::Header)?;
    Ok((summary, rest))
}

pub fn decode(bytes: &[u8]) -> Result<(BibleSummary, Text), FormatError> {
    let (summary, mut reader) = header(bytes)?;
    let mut count = [0_u8; 1];
    reader
        .read_exact(&mut count)
        .map_err(|_| FormatError::Truncated)?;
    let mut table = Vec::new();
    for _ in 0..count[0] {
        let mut at = [0_u8; 1];
        reader
            .read_exact(&mut at)
            .map_err(|_| FormatError::Truncated)?;
        let at = usize::from(at[0]);
        if at >= CANON.len() {
            return Err(FormatError::UnknownBook);
        }
        if table.iter().any(|&(seen, _)| seen == at) {
            return Err(FormatError::RepeatedBook);
        }
        let length = usize::try_from(read_u32(&mut reader)?).map_err(|_| FormatError::Stream)?;
        table.push((at, length));
    }
    let mut text = Text {
        books: vec![None; CANON.len()],
    };
    for (at, length) in table {
        let stream = reader.get(..length).ok_or(FormatError::Truncated)?;
        reader = reader.get(length..).ok_or(FormatError::Truncated)?;
        let plain = miniz_oxide::inflate::decompress_to_vec_zlib_with_limit(stream, BOOK_MAX_BYTES)
            .map_err(|_| FormatError::Stream)?;
        let plain = String::from_utf8(plain).map_err(|_| FormatError::Encoding)?;
        if let Some(slot) = text.books.get_mut(at) {
            *slot = Some(book(&plain)?);
        }
    }
    if !reader.is_empty() {
        return Err(FormatError::Trailing);
    }
    if text.verse_count() == 0 {
        return Err(FormatError::Empty);
    }
    Ok((summary, text))
}

fn book(plain: &str) -> Result<Vec<Vec<Box<str>>>, FormatError> {
    let mut lines = plain.split('\n');
    let counts = lines
        .next()
        .ok_or(FormatError::Counts)?
        .split(' ')
        .map(|n| {
            n.parse::<u16>()
                .ok()
                .filter(|n| (1..=VERSE_NUMBER_MAX).contains(n))
        })
        .collect::<Option<Vec<_>>>()
        .ok_or(FormatError::Counts)?;
    if counts.is_empty() || counts.len() > usize::from(VERSE_NUMBER_MAX) {
        return Err(FormatError::Counts);
    }
    let mut chapters = Vec::with_capacity(counts.len());
    for count in counts {
        let mut verses = Vec::with_capacity(usize::from(count));
        for _ in 0..count {
            let line = lines.next().ok_or(FormatError::VerseCount)?;
            if !line.is_empty() && !verse_ok(line) {
                return Err(FormatError::Verse);
            }
            verses.push(Box::from(line));
        }
        chapters.push(verses);
    }
    if lines.next().is_some() {
        return Err(FormatError::VerseCount);
    }
    Ok(chapters)
}

fn read_u32(reader: &mut &[u8]) -> Result<u32, FormatError> {
    let mut bytes = [0_u8; 4];
    reader
        .read_exact(&mut bytes)
        .map_err(|_| FormatError::Truncated)?;
    Ok(u32::from_le_bytes(bytes))
}
