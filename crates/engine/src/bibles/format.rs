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
//! A book's stream holds UTF-8 lines: maybe `=` and the translation's names for the book separated
//! by tabs, then its chapters' verse counts separated by spaces, then one line per verse in order.
//! A verse the translation leaves out is an empty line, and one it prints joined to the verse
//! before, such as the 5 of "4-5", is a line of `↑` alone.

use std::io::Read;

use livepresenter_api::SlideText;
use livepresenter_api::library::{
    BibleSummary, Book, Label, Number, Passage, PassagePart, VERSE_NUMBER_MAX, Verses,
};

use super::books::{self, CANON};

const MAGIC: &[u8; 8] = b"LPBIBLE1";
const HEADER_MAX_BYTES: usize = 4 * 1024;
/// Far more than the longest book, Psalms, at about 250 KB in any English translation.
pub const BOOK_MAX_BYTES: usize = 2 * 1024 * 1024;
/// Far longer than the longest verse in the canon, Esther 8:9, in any translation.
pub const VERSE_MAX_CHARS: usize = 1500;
/// The most verses, counting the ones a translation leaves out, that one translation holds: a
/// whole canon is about 31,100, and every verse is kept in memory.
pub const VERSES_MAX: usize = 40_000;
/// The most one translation's file holds, compressed.
pub const TRANSLATION_MAX_BYTES: u64 = 4 * 1024 * 1024;
/// Stands in the place of a verse whose words are joined to those of the verse before.
const JOINED: &str = "\u{2191}";
/// The most names a translation keeps for one book, such as its `\h` and `\toc` names in USFM.
pub const NAMES_MAX: usize = 4;
/// Longer than any book's full title, such as "El Santo Evangelio Según San Juan".
pub const NAME_MAX_CHARS: usize = 60;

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
    #[error("a book's verse counts are missing or out of range, or add up to over {VERSES_MAX}")]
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
    #[error(
        "a book has over {NAMES_MAX} names, or one isn't a name of at most {NAME_MAX_CHARS} characters"
    )]
    Names,
    #[error(
        "a book is over {BOOK_MAX_BYTES} bytes of text, or the whole translation over 4 MiB compressed"
    )]
    TooLarge,
}

/// One translation's words: for each book of the canon it holds, its chapters, each a list of
/// verses in order. An empty verse is one the translation leaves out.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Text {
    books: Vec<Option<Vec<Vec<Box<str>>>>>,
    names: Vec<Vec<Box<str>>>,
    slots: usize,
}

/// The words at a verse's own number: none for one left out, or joined to the verse before.
pub fn words(verses: &[Box<str>], verse: u16) -> Option<&str> {
    let words = &**verses.get(usize::from(verse).checked_sub(1)?)?;
    (!words.is_empty() && words != JOINED).then_some(words)
}

/// The first and last verse numbers printed as one with this verse: its own twice, unless the
/// translation joins it with others.
pub fn printed(verses: &[Box<str>], verse: u16) -> (u16, u16) {
    let joined = |n: &u16| {
        usize::from(*n)
            .checked_sub(1)
            .and_then(|at| verses.get(at))
            .is_some_and(|words| **words == *JOINED)
    };
    let first = (1..=verse).rev().find(|n| !joined(n)).unwrap_or(verse);
    let last = (verse.saturating_add(1)..=VERSE_NUMBER_MAX)
        .take_while(joined)
        .last();
    (first, last.unwrap_or(verse))
}

impl Text {
    /// The passage with each part taking in the whole of any joined verses it starts or ends in.
    pub fn widened(&self, passage: &Passage) -> Passage {
        let wide = |chapter: Number, verses: Option<Verses>| {
            let (Some(all), Some(Verses { first, last })) =
                (self.chapter(passage.book, chapter.get()), verses)
            else {
                return verses;
            };
            let number = |n: u16, or: Number| Number::try_from(n).unwrap_or(or);
            Some(Verses {
                first: number(printed(all, first.get()).0, first),
                last: number(printed(all, last.get()).1, last),
            })
        };
        let mut widened = passage.clone();
        widened.verses = wide(passage.chapter, passage.verses);
        for part in &mut widened.more {
            part.verses = wide(part.chapter, part.verses);
        }
        if widened != *passage {
            // "John 1:4, 5" names one joined verse twice.
            let mut before = PassagePart {
                chapter: widened.chapter,
                verses: widened.verses,
            };
            widened.more.retain(|part| {
                let again = *part == before;
                before = *part;
                !again
            });
        }
        widened
    }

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
                    (1..)
                        .zip(verses)
                        .filter_map(|(verse, _)| Some((verse, words(verses, verse)?)))
                        .map(move |(verse, text)| (info.book, chapter, verse, text))
                })
        })
    }

    pub fn verse_count(&self) -> usize {
        self.verses().count()
    }

    pub fn book_count(&self) -> usize {
        self.books.iter().flatten().count()
    }

    /// Keeps a name the translation gives a book, such as "Juan" or "요한복음"; the first one kept
    /// is how its references show the book. One that isn't a name is left out, and so is one of the
    /// book's English names, so an English translation's "Psalms" keeps the label "Psalm".
    pub fn add_name(&mut self, book: Book, name: &str) {
        let name = name.split_whitespace().collect::<Vec<_>>().join(" ");
        if !name_ok(&name) || books::is_english(book, &name) {
            return;
        }
        if self.names.len() < CANON.len() {
            self.names.resize(CANON.len(), Vec::new());
        }
        if let Some(names) = self.names.get_mut(books::index(book))
            && names.len() < NAMES_MAX
            && !names.iter().any(|kept| **kept == *name)
        {
            names.push(name.into());
        }
    }

    /// The names the translation gives each book, in canon order.
    pub fn names(&self) -> Vec<&[Box<str>]> {
        (0..CANON.len())
            .map(|at| self.names.get(at).map_or(&[][..], Vec::as_slice))
            .collect()
    }

    /// How references show the book: the translation's own name for it, else the English one.
    pub fn book_name(&self, book: Book) -> &str {
        self.names
            .get(books::index(book))
            .and_then(|names| names.first())
            .map_or(books::name(book), |name| &**name)
    }

    /// Adds one verse, or several joined as one, by its first and last numbers. Its words are
    /// cleaned of runs of spaces; a verse given twice is an error, except a later part of one, such
    /// as 3b, which `part` adds after the words it has.
    pub fn insert(
        &mut self,
        book: Book,
        chapter: u16,
        (verse, last): (u16, u16),
        words: &str,
        part: bool,
    ) -> Result<(), InsertError> {
        if !(1..=VERSE_NUMBER_MAX).contains(&chapter) || !(1..=VERSE_NUMBER_MAX).contains(&verse) {
            return Err(InsertError::Number);
        }
        let mut joined = String::new();
        for word in words.split_whitespace() {
            if !joined.is_empty() {
                joined.push(' ');
            }
            joined.push_str(word);
            if joined.len() > 4 * VERSE_MAX_CHARS {
                return Err(InsertError::Verse);
            }
        }
        let words = joined;
        if words.is_empty() {
            return Ok(());
        }
        if !verse_ok(&words) {
            return Err(InsertError::Verse);
        }
        if self.books.len() < CANON.len() {
            self.books.resize(CANON.len(), None);
        }
        let Some(chapters) = self.books.get_mut(books::index(book)) else {
            return Err(InsertError::Number);
        };
        let chapters = chapters.get_or_insert_with(Vec::new);
        let (chapter, verse) = (usize::from(chapter), usize::from(verse));
        let last = usize::from(last.min(VERSE_NUMBER_MAX)).max(verse);
        // A chapter without verses is stored as one empty verse, so it counts as one.
        if chapters.len() < chapter {
            self.slots += chapter - chapters.len();
            if self.slots > VERSES_MAX {
                return Err(InsertError::TooMany);
            }
            chapters.resize(chapter, Vec::new());
        }
        let Some(verses) = chapters.get_mut(chapter - 1) else {
            return Err(InsertError::Number);
        };
        if verses.len() < last {
            self.slots += last - verses.len().max(1);
            if self.slots > VERSES_MAX {
                return Err(InsertError::TooMany);
            }
            verses.resize(last, Box::from(""));
        }
        for slot in verses.get_mut(verse..last).unwrap_or_default() {
            if slot.is_empty() {
                *slot = JOINED.into();
            }
        }
        match verses.get_mut(verse - 1) {
            Some(slot) if slot.is_empty() || **slot == *JOINED => {
                *slot = words.into();
                Ok(())
            }
            Some(slot) if part => {
                let joined = format!("{slot} {words}");
                if !verse_ok(&joined) {
                    return Err(InsertError::Verse);
                }
                *slot = joined.into();
                Ok(())
            }
            _ => Err(InsertError::Repeated),
        }
    }
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum InsertError {
    #[error("a chapter or verse number is outside 1 to {VERSE_NUMBER_MAX}")]
    Number,
    #[error(
        "a verse is over {VERSE_MAX_CHARS} characters or holds a control or invisible character"
    )]
    Verse,
    #[error("a verse appears twice")]
    Repeated,
    #[error("the translation is over {VERSES_MAX} verses")]
    TooMany,
}

fn name_ok(name: &str) -> bool {
    (1..=NAME_MAX_CHARS).contains(&name.chars().count())
        && name.trim() == name
        && name.chars().any(char::is_alphabetic)
        && !name.contains(['\t', '\n', '\r', '='])
        && Label::try_from(name.to_owned()).is_ok()
}

fn verse_ok(words: &str) -> bool {
    words.chars().count() <= VERSE_MAX_CHARS
        && !words.contains(['\n', '\t', '\r'])
        && SlideText::try_from(words.to_owned()).is_ok()
}

pub fn encode(summary: &BibleSummary, text: &Text) -> Result<Vec<u8>, FormatError> {
    let header = serde_json::to_vec(summary).map_err(|_| FormatError::Header)?;
    let present: Vec<_> = text
        .books
        .iter()
        .enumerate()
        .filter_map(|(at, chapters)| chapters.as_ref().map(|c| (at, c)))
        .collect();
    if present.is_empty() {
        return Err(FormatError::Empty);
    }
    let mut out = MAGIC.to_vec();
    out.extend_from_slice(
        &u32::try_from(header.len())
            .map_err(|_| FormatError::Header)?
            .to_le_bytes(),
    );
    out.extend_from_slice(&header);
    out.push(u8::try_from(present.len()).map_err(|_| FormatError::UnknownBook)?);
    let mut streams = Vec::new();
    for (at, chapters) in present {
        let counts: Vec<String> = chapters
            .iter()
            .map(|v| v.len().max(1).to_string())
            .collect();
        let mut plain = String::new();
        if let Some(names) = text.names.get(at).filter(|names| !names.is_empty()) {
            plain.push('=');
            plain.push_str(&names.join("\t"));
            plain.push('\n');
        }
        plain.push_str(&counts.join(" "));
        for verses in chapters {
            if verses.is_empty() {
                plain.push('\n');
            }
            for verse in verses {
                plain.push('\n');
                plain.push_str(verse);
            }
        }
        if plain.len() > BOOK_MAX_BYTES {
            return Err(FormatError::TooLarge);
        }
        let stream = miniz_oxide::deflate::compress_to_vec_zlib(plain.as_bytes(), 9);
        out.push(u8::try_from(at).map_err(|_| FormatError::UnknownBook)?);
        out.extend_from_slice(
            &u32::try_from(stream.len())
                .map_err(|_| FormatError::Stream)?
                .to_le_bytes(),
        );
        streams.push(stream);
    }
    for stream in streams {
        out.extend_from_slice(&stream);
    }
    if out.len() as u64 > TRANSLATION_MAX_BYTES {
        return Err(FormatError::TooLarge);
    }
    Ok(out)
}

/// The summary at the head of a file, read without opening the books.
pub fn summary(bytes: &[u8]) -> Result<BibleSummary, FormatError> {
    header(bytes).map(|(summary, _)| summary)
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
        names: vec![Vec::new(); CANON.len()],
        slots: 0,
    };
    for (at, length) in table {
        let stream = reader.get(..length).ok_or(FormatError::Truncated)?;
        reader = reader.get(length..).ok_or(FormatError::Truncated)?;
        let plain = miniz_oxide::inflate::decompress_to_vec_zlib_with_limit(stream, BOOK_MAX_BYTES)
            .map_err(|_| FormatError::Stream)?;
        let plain = String::from_utf8(plain).map_err(|_| FormatError::Encoding)?;
        let (names, chapters) = book(&plain)?;
        if let Some(slot) = text.names.get_mut(at) {
            *slot = names;
        }
        text.slots += chapters.iter().map(Vec::len).sum::<usize>();
        if text.slots > VERSES_MAX {
            return Err(FormatError::Counts);
        }
        if let Some(slot) = text.books.get_mut(at) {
            *slot = Some(chapters);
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

/// A book's names and its chapters' verses.
type BookText = (Vec<Box<str>>, Vec<Vec<Box<str>>>);

fn book(plain: &str) -> Result<BookText, FormatError> {
    let mut lines = plain.split('\n');
    let mut first = lines.next().ok_or(FormatError::Counts)?;
    let mut names: Vec<Box<str>> = Vec::new();
    if let Some(written) = first.strip_prefix('=') {
        for name in written.split('\t') {
            if names.len() >= NAMES_MAX || !name_ok(name) {
                return Err(FormatError::Names);
            }
            names.push(name.into());
        }
        first = lines.next().ok_or(FormatError::Counts)?;
    }
    let counts = first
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
    Ok((names, chapters))
}

fn read_u32(reader: &mut &[u8]) -> Result<u32, FormatError> {
    let mut bytes = [0_u8; 4];
    reader
        .read_exact(&mut bytes)
        .map_err(|_| FormatError::Truncated)?;
    Ok(u32::from_le_bytes(bytes))
}
