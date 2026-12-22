//! Reads the references people type, such as "John 3:16-18", "jn 3 16", "1 Cor 13", "Ps 23.1", "Jude 3",
//! "John 3:16-4:2", "Rom 5:8; 6:23" or "요 3장 16절", into a passage. A fault never quotes the reference.

use livepresenter_api::library::{Book, Number, Passage, PassagePart, Verses};
use unicode_normalization::UnicodeNormalization;

use super::books;

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum ReferenceError {
    #[error(
        "a reference is a book, a chapter and maybe verses, such as John 3, John 3:16, John 3:16-18, John 3:16-4:2 or Romans 5:8; 6:23"
    )]
    Shape,
    #[error(
        "no book of the 66-book canon goes by that name; write it out, such as 1 Corinthians, or shorten it, such as 1 Cor"
    )]
    Book,
    #[error("a chapter or verse is a number from 1 to 200")]
    Number,
    #[error(
        "a passage has at most {} parts, such as Romans 5:8; 6:23",
        Passage::MOST_PARTS
    )]
    Parts,
    #[error("the last verse comes before the first")]
    Order,
    /// A passage runs on past a chapter the translation doesn't have.
    #[error("the translation lacks a chapter the passage runs through")]
    Chapter(Book, u16),
}

/// Reads a reference into a passage, knowing books by the names `local` holds for each, in canon
/// order, as well as by their English ones. `verses_in` says how many verses a chapter has, for a
/// passage that runs on from one chapter into the next.
///
/// Parts are split by semicolons, after which a lone number is a chapter, and by commas, after
/// which it's a verse in the chapter before: "Rom 5:8; 6" ends with Romans 6, and "Rom 5:8, 10"
/// with verse 10 of Romans 5.
///
/// # Errors
/// It isn't a book and chapters with maybe verses, it has too many parts, or it runs through a
/// chapter `verses_in` doesn't know.
pub fn parse(
    reference: &str,
    local: &[&[Box<str>]],
    verses_in: impl Fn(Book, u16) -> Option<u16>,
) -> Result<Passage, ReferenceError> {
    let reference = verses_marked(&plain(reference));
    let reference = untagged(&reference).trim_end_matches(['.', ';', ',', ' ']);
    let numbers_at = reference
        .char_indices()
        .rev()
        .take_while(|&(_, c)| c.is_ascii_digit() || " :.-;,\u{2013}\u{2014}".contains(c))
        .last()
        .map_or(reference.len(), |(at, _)| at);
    let (name, numbers) = reference.split_at(numbers_at);
    // "1 John" leaves its digit to the book, and "2 John 1" keeps its chapter.
    let (name, numbers) = match (name.trim().is_empty(), numbers.trim().split_once(' ')) {
        (true, Some((digit, rest))) => (digit, rest),
        (true, None) => return Err(ReferenceError::Shape),
        (false, _) => (name, numbers),
    };
    let book = books::by_name(name.trim(), local).ok_or(ReferenceError::Book)?;
    let mut read = Reading {
        book,
        one_chapter: books::has_one_chapter(book),
        verses_in,
        parts: Vec::new(),
    };
    if numbers.trim().is_empty() {
        if !read.one_chapter {
            return Err(ReferenceError::Shape);
        }
        read.push(Number::MIN, None)?;
        return read.passage();
    }
    for group in numbers.split(';') {
        for (at, item) in group.split(',').enumerate() {
            let after_verses =
                at > 0 && read.parts.last().is_some_and(|part| part.verses.is_some());
            read.item(&closed_up(item)?, after_verses)?;
        }
    }
    read.passage()
}

/// The reference with its Korean counters and full-width marks written as "3:16-18" is, and
/// without the letter that names part of a verse, as in "3:16a".
fn plain(reference: &str) -> String {
    let mut written = String::new();
    let mut chars = reference.trim().nfc().peekable();
    while let Some(c) = chars.next() {
        let counts = written.trim_end().ends_with(|p: char| p.is_ascii_digit());
        match c {
            '장' | '편' if counts => {
                while chars.next_if(|c| c.is_whitespace()).is_some() {}
                if chars.peek().is_some_and(char::is_ascii_digit) {
                    written.push(':');
                }
            }
            '절' if counts => {}
            'a'..='d'
                if written.ends_with(|p: char| p.is_ascii_digit())
                    && !chars.peek().is_some_and(|next| next.is_alphanumeric()) => {}
            '：' => written.push(':'),
            '；' => written.push(';'),
            '，' => written.push(','),
            '~' | '～' => written.push('-'),
            c => written.push(c),
        }
    }
    written
}

/// The reference with a verse written after its chapter as "V16", "vv. 16-18" or "verse 16" is
/// written ":16".
fn verses_marked(reference: &str) -> String {
    let mut written = String::new();
    let mut rest = reference;
    while let Some(c) = rest.chars().next() {
        if written.trim_end().ends_with(|p: char| p.is_ascii_digit())
            && let Some(verse) = after_verse_mark(rest)
        {
            written.push(':');
            rest = verse;
        } else {
            written.push(c);
            rest = rest.strip_prefix(c).unwrap_or_default();
        }
    }
    written
}

/// What follows the letters that say a verse comes next, from its number on.
fn after_verse_mark(text: &str) -> Option<&str> {
    let (mark, _) = text.split_once(|c: char| !c.is_ascii_alphabetic())?;
    let after = text.strip_prefix(mark)?;
    let after = after.strip_prefix('.').unwrap_or(after).trim_start();
    (["v", "vv", "vs", "vss", "verse", "verses"]
        .iter()
        .any(|known| mark.eq_ignore_ascii_case(known))
        && after.starts_with(|c: char| c.is_ascii_digit()))
    .then_some(after)
}

/// The reference without the translation people write after its numbers, as in "John 3:16 NIV" or
/// "John 3:16 (NIV)". What names verses stays, so it's refused rather than lost: a "V18" that
/// [`verses_marked`] couldn't place, and the "FF" that means the verses after.
fn untagged(reference: &str) -> &str {
    let Some((before, last)) = reference.trim_end().rsplit_once(char::is_whitespace) else {
        return reference;
    };
    let tag = [('(', ')'), ('[', ']')]
        .into_iter()
        .find_map(|(open, close)| last.strip_prefix(open)?.strip_suffix(close))
        .unwrap_or(last);
    let tagged = (2..=10).contains(&tag.len())
        && tag.starts_with(|c: char| c.is_ascii_uppercase())
        && tag
            .bytes()
            .all(|b| b.is_ascii_uppercase() || b.is_ascii_digit() || b == b'-')
        && tag != "FF"
        && after_verse_mark(tag).is_none();
    let before = before.trim_end_matches([' ', ',', ';', '.']);
    // "1 JOHN" has only its book's digit before the capitals.
    if tagged
        && before.ends_with(|c: char| c.is_ascii_digit())
        && before.contains(char::is_alphabetic)
    {
        before
    } else {
        reference
    }
}

/// One item between commas or semicolons without its spaces. ProPresenter reads "jn 3 16" as John
/// 3:16, so a space between two numbers stands for the colon when their side of a range has none.
fn closed_up(item: &str) -> Result<String, ReferenceError> {
    let mut written = String::new();
    let mut gap = false;
    for c in item.trim().chars() {
        if c.is_whitespace() {
            gap = true;
            continue;
        }
        if gap && c.is_ascii_digit() && written.ends_with(|p: char| p.is_ascii_digit()) {
            if written.rsplit('-').next().unwrap_or_default().contains(':') {
                return Err(ReferenceError::Shape);
            }
            written.push(':');
        }
        gap = false;
        written.push(match c {
            '.' => ':',
            '\u{2013}' | '\u{2014}' => '-',
            c => c,
        });
    }
    Ok(written)
}

/// The parts read so far, and what reading the next needs.
struct Reading<F> {
    book: Book,
    one_chapter: bool,
    verses_in: F,
    parts: Vec<PassagePart>,
}

impl<F: Fn(Book, u16) -> Option<u16>> Reading<F> {
    fn push(
        &mut self,
        chapter: Number,
        verses: Option<(Number, Number)>,
    ) -> Result<(), ReferenceError> {
        if self.parts.len() >= Passage::MOST_PARTS {
            return Err(ReferenceError::Parts);
        }
        let verses = match verses {
            Some((first, last)) if last < first => return Err(ReferenceError::Order),
            Some((first, last)) => Some(Verses { first, last }),
            None => None,
        };
        self.parts.push(PassagePart { chapter, verses });
        Ok(())
    }

    /// One item between commas or semicolons, such as "3:16-4:2", "16-18", "6" or "3-4". A lone
    /// number is a verse after a comma that follows verses, or in a book of one chapter, and a
    /// chapter otherwise.
    fn item(&mut self, item: &str, after_verses: bool) -> Result<(), ReferenceError> {
        let (start, end) = match item.split_once('-') {
            Some((start, end)) => (start, Some(end)),
            None => (item, None),
        };
        let (chapter, first) = match start.split_once(':') {
            Some((chapter, verse)) => (number(chapter)?, Some(number(verse)?)),
            None if after_verses => (
                self.parts
                    .last()
                    .map(|part| part.chapter)
                    .ok_or(ReferenceError::Shape)?,
                Some(number(start)?),
            ),
            None if self.one_chapter => (Number::MIN, Some(number(start)?)),
            None => (number(start)?, None),
        };
        let Some(end) = end else {
            return self.push(chapter, first.map(|first| (first, first)));
        };
        // Where it ends: a verse in the same chapter, a chapter and verse, or a whole chapter.
        let (to, last) = match (end.split_once(':'), first) {
            (Some((to, verse)), _) => (number(to)?, Some(number(verse)?)),
            (None, Some(_)) => (chapter, Some(number(end)?)),
            (None, None) => (number(end)?, None),
        };
        if to < chapter {
            return Err(ReferenceError::Order);
        }
        if to == chapter {
            return match last {
                Some(last) => self.push(chapter, Some((first.unwrap_or(Number::MIN), last))),
                None => self.push(chapter, None),
            };
        }
        // It runs on into a later chapter: the rest of the first, every chapter between, then the
        // start of the last.
        match first {
            Some(first) => {
                let all = (self.verses_in)(self.book, chapter.get())
                    .and_then(|all| Number::try_from(all).ok())
                    .ok_or(ReferenceError::Chapter(self.book, chapter.get()))?;
                self.push(chapter, Some((first, all.max(first))))?;
            }
            None => self.push(chapter, None)?,
        }
        for between in chapter.get() + 1..to.get() {
            let between = Number::try_from(between).map_err(|_| ReferenceError::Number)?;
            self.push(between, None)?;
        }
        self.push(to, last.map(|last| (Number::MIN, last)))
    }

    fn passage(self) -> Result<Passage, ReferenceError> {
        let mut parts = self.parts.into_iter();
        let first = parts.next().ok_or(ReferenceError::Shape)?;
        Ok(Passage {
            book: self.book,
            chapter: first.chapter,
            verses: first.verses,
            more: parts.collect(),
        })
    }
}

fn number(digits: &str) -> Result<Number, ReferenceError> {
    if digits.is_empty() || digits.len() > 3 || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return Err(
            if digits.is_empty() || digits.contains([':', '-', ';', ',']) {
                ReferenceError::Shape
            } else {
                ReferenceError::Number
            },
        );
    }
    digits
        .parse::<u16>()
        .ok()
        .and_then(|n| Number::try_from(n).ok())
        .ok_or(ReferenceError::Number)
}

/// Writes a passage out in full under the book's name, such as "John 3:16-18", "Psalm 23" or
/// "Romans 5:8; 6:23", each part after the first after a semicolon.
pub fn write(passage: &Passage, book: &str) -> String {
    let parts: Vec<String> = passage
        .parts()
        .map(|part| {
            let chapter = part.chapter.get();
            match part.verses {
                None => chapter.to_string(),
                Some(Verses { first, last }) if first == last => {
                    format!("{chapter}:{}", first.get())
                }
                Some(Verses { first, last }) => {
                    format!("{chapter}:{}-{}", first.get(), last.get())
                }
            }
        })
        .collect();
    format!("{book} {}", parts.join("; "))
}
