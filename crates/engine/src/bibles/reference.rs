//! Reads the references people type, such as "John 3:16-18", "jn 3 16", "1 Cor 13", "Ps 23.1" or "Jude 3",
//! into a passage. A fault never quotes the reference.

use livepresenter_api::library::{Number, Passage, Verses};

use super::books;

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum ReferenceError {
    #[error(
        "a reference is a book, a chapter and maybe verses, such as John 3, John 3:16 or John 3:16-18"
    )]
    Shape,
    #[error(
        "no book of the 66-book canon goes by that name; write it out, such as 1 Corinthians, or shorten it, such as 1 Cor"
    )]
    Book,
    #[error("a chapter or verse is a number from 1 to 200")]
    Number,
    #[error("a passage is verses within one chapter, such as John 3:16-18")]
    Chapters,
    #[error("the last verse comes before the first")]
    Order,
}

/// Reads a reference into a passage, knowing books by the names `local` holds for each, in canon
/// order, as well as by their English ones.
///
/// # Errors
/// It isn't a book, a chapter and maybe verses in one chapter.
pub fn parse(reference: &str, local: &[&[Box<str>]]) -> Result<Passage, ReferenceError> {
    let reference = reference.trim().trim_end_matches('.');
    let numbers_at = reference
        .char_indices()
        .rev()
        .take_while(|&(_, c)| c.is_ascii_digit() || " :.-\u{2013}\u{2014}".contains(c))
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
    // ProPresenter reads "jn 3 16" as John 3:16, so a space between two numbers stands for the
    // colon when none is written.
    let spaced = !numbers.contains([':', '.']);
    let mut gap = false;
    let mut written = String::new();
    for c in numbers.trim().chars() {
        if c.is_whitespace() {
            gap = true;
            continue;
        }
        if gap
            && spaced
            && c.is_ascii_digit()
            && written.ends_with(|p: char| p.is_ascii_digit())
            && !written.contains([':', '-'])
        {
            written.push(':');
        }
        gap = false;
        written.push(match c {
            '.' => ':',
            '\u{2013}' | '\u{2014}' => '-',
            c => c,
        });
    }
    let numbers = written;
    let one_chapter = books::has_one_chapter(book);
    let (start, end) = match numbers.split_once('-') {
        Some((start, end)) => (start, Some(end)),
        None => (numbers.as_str(), None),
    };
    let (chapter, first) = match start.split_once(':') {
        Some((chapter, verse)) => (number(chapter)?, Some(number(verse)?)),
        None if start.is_empty() && end.is_none() && one_chapter => (number("1")?, None),
        None if one_chapter => (number("1")?, Some(number(start)?)),
        None => (number(start)?, None),
    };
    let last = match (end, first) {
        (None, _) => first,
        (Some(end), Some(_)) => Some(match end.split_once(':') {
            Some((to_chapter, verse)) if number(to_chapter)? == chapter => number(verse)?,
            Some(_) => return Err(ReferenceError::Chapters),
            None => number(end)?,
        }),
        (Some(_), None) => return Err(ReferenceError::Chapters),
    };
    let verses = match (first, last) {
        (Some(first), Some(last)) if last < first => return Err(ReferenceError::Order),
        (Some(first), Some(last)) => Some(Verses { first, last }),
        _ => None,
    };
    Ok(Passage {
        book,
        chapter,
        verses,
    })
}

fn number(digits: &str) -> Result<Number, ReferenceError> {
    if digits.is_empty() || digits.len() > 3 || !digits.bytes().all(|b| b.is_ascii_digit()) {
        return Err(if digits.is_empty() || digits.contains([':', '-']) {
            ReferenceError::Shape
        } else {
            ReferenceError::Number
        });
    }
    digits
        .parse::<u16>()
        .ok()
        .and_then(|n| Number::try_from(n).ok())
        .ok_or(ReferenceError::Number)
}

/// Writes a passage out in full under the book's name, such as "John 3:16-18" or "Psalm 23".
pub fn write(passage: &Passage, book: &str) -> String {
    let chapter = passage.chapter.get();
    match passage.verses {
        None => format!("{book} {chapter}"),
        Some(Verses { first, last }) if first == last => {
            format!("{book} {chapter}:{}", first.get())
        }
        Some(Verses { first, last }) => {
            format!("{book} {chapter}:{}-{}", first.get(), last.get())
        }
    }
}
