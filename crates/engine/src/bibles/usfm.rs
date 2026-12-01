//! Reads USFM, the plain-text format Bible societies and eBible.org publish translations in:
//! `\id GEN`, `\c 1`, `\v 1 In the beginning...`, with headings, notes and introductions left out.

use livepresenter_api::library::{Book, VERSE_NUMBER_MAX};

use super::books;
use super::import::{Fault, ImportError, Parsed, clean_into};

/// Markers whose whole line is a heading, title, introduction or note to the reader, not verse
/// text. Numbered forms (`\s1`, `\mt2`) match by their stem.
const LINE_MARKERS: &[&str] = &[
    "ide", "h", "toc", "toca", "rem", "sts", "usfm", "mt", "mte", "ms", "mr", "s", "sr", "r", "d",
    "sp", "sd", "cl", "cd", "cp", "qa", "periph", "lit", "restore",
];
/// Paragraph and poetry markers, which break the words they stand between.
const BREAK_MARKERS: &[&str] = &[
    "p", "m", "pi", "mi", "nb", "b", "q", "qr", "qc", "qm", "li", "pc", "pr", "ph", "pm", "pmo",
    "pmc", "pmr", "cls", "tr", "th", "thr", "tc", "tcr",
];
/// Markers whose text, up to their closing marker, is a note or an alternative number.
const SPAN_MARKERS: &[&str] = &[
    "f", "fe", "ef", "x", "ex", "fig", "rq", "va", "vp", "ca", "cat",
];
/// `\id` codes of front and back matter, which are not books at all.
const PERIPHERALS: &[&str] = &[
    "FRT", "BAK", "OTH", "INT", "CNC", "GLO", "TDX", "NDX", "XXA", "XXB", "XXC", "XXD", "XXE",
    "XXF", "XXG",
];

struct Reader<'a> {
    rest: &'a str,
    line: usize,
}

impl<'a> Reader<'a> {
    fn take(&mut self, length: usize) -> &'a str {
        let (taken, rest) = self.rest.split_at(length.min(self.rest.len()));
        self.line += taken.matches('\n').count();
        self.rest = rest;
        taken
    }

    fn rest_of_line(&mut self) -> &'a str {
        let end = self.rest.find('\n').unwrap_or(self.rest.len());
        self.take(end)
    }

    /// Skips a heading's line, stopping early where a chapter or verse starts on it.
    fn skip_heading(&mut self) {
        let line = self.rest.find('\n').unwrap_or(self.rest.len());
        let on_line = self.rest.get(..line).unwrap_or_default();
        let end = [on_line.find("\\c "), on_line.find("\\v ")]
            .into_iter()
            .flatten()
            .min()
            .unwrap_or(line);
        self.take(end);
    }

    /// A marker's name after its backslash, and whether it closes a span (`\f*`).
    fn marker(&mut self) -> Result<(&'a str, bool), ImportError> {
        self.take(1);
        let length = self
            .rest
            .find(|c: char| !(c.is_ascii_alphanumeric() || c == '+' || c == '-'))
            .unwrap_or(self.rest.len());
        let name = self.take(length).trim_start_matches('+');
        if self.rest.starts_with('*') {
            self.take(1);
            return Ok((name, true));
        }
        if name.is_empty() {
            return Err(self.fault(Fault::Marker));
        }
        if self.rest.starts_with(|c: char| c.is_whitespace()) {
            self.take(self.rest.chars().next().map_or(0, char::len_utf8));
        }
        Ok((name, false))
    }

    /// The number after `\c` or `\v`; a range such as `1-2` or a part such as `3a` counts as its
    /// first verse.
    fn number(&mut self) -> Result<u16, ImportError> {
        let word = self.rest.trim_start();
        self.take(self.rest.len() - word.len());
        let length = word.find(char::is_whitespace).unwrap_or(word.len());
        let word = self.take(length);
        let digits = word
            .find(|c: char| !c.is_ascii_digit())
            .map_or(word, |end| word.get(..end).unwrap_or_default());
        if digits.is_empty() {
            return Err(self.fault(Fault::Number));
        }
        digits
            .parse::<u16>()
            .ok()
            .filter(|n| (1..=VERSE_NUMBER_MAX).contains(n))
            .ok_or_else(|| self.fault(Fault::Number))
    }

    fn skip_span(&mut self, name: &str) -> Result<(), ImportError> {
        let close = format!("\\{name}*");
        let plus = format!("\\+{name}*");
        let closed = self.rest.find(&close).map(|at| at + close.len());
        let searched = self
            .rest
            .get(..closed.unwrap_or(self.rest.len()))
            .unwrap_or_default();
        let end = searched
            .find(&plus)
            .map(|at| at + plus.len())
            .or(closed)
            .ok_or_else(|| self.fault(Fault::Unclosed))?;
        self.take(end);
        Ok(())
    }

    fn fault(&self, fault: Fault) -> ImportError {
        ImportError::At {
            line: self.line + 1,
            fault,
        }
    }
}

#[derive(Default)]
struct Verse {
    book: Option<Book>,
    chapter: u16,
    number: Option<(u16, usize)>,
    words: String,
}

pub fn parse(source: &str) -> Result<Parsed, ImportError> {
    let mut reader = Reader {
        rest: source,
        line: 0,
    };
    let mut parsed = Parsed::default();
    let mut verse = Verse::default();
    let mut in_book = false;
    while !reader.rest.is_empty() {
        if !reader.rest.starts_with('\\') {
            let end = reader.rest.find('\\').unwrap_or(reader.rest.len());
            let text = reader.take(end);
            if verse.number.is_some() {
                let words = text.split_once('|').map_or(text, |(words, _)| words);
                clean_into(&mut verse.words, words);
            }
            continue;
        }
        let (name, closing) = reader.marker()?;
        if closing {
            continue;
        }
        let stem = name.trim_end_matches(|c: char| c.is_ascii_digit());
        match name {
            "id" => {
                flush(&mut parsed, &mut verse)?;
                let code: String = reader.rest_of_line().trim().chars().take(3).collect();
                verse = Verse {
                    book: books::by_usfm(&code),
                    ..Verse::default()
                };
                in_book = true;
                if verse.book.is_none()
                    && !PERIPHERALS.contains(&code.to_ascii_uppercase().as_str())
                {
                    parsed.skipped_books += 1;
                }
            }
            "c" => {
                flush(&mut parsed, &mut verse)?;
                if !in_book {
                    return Err(reader.fault(Fault::NoBook));
                }
                verse.chapter = reader.number()?;
            }
            "v" => {
                flush(&mut parsed, &mut verse)?;
                if verse.chapter == 0 {
                    return Err(reader.fault(Fault::NoChapter));
                }
                verse.number = Some((reader.number()?, reader.line + 1));
            }
            _ if SPAN_MARKERS.contains(&name) => reader.skip_span(name)?,
            _ if LINE_MARKERS.contains(&stem) || (name.starts_with('i') && name != "it") => {
                reader.skip_heading();
            }
            _ if BREAK_MARKERS.contains(&stem) => verse.words.push(' '),
            _ => {}
        }
    }
    flush(&mut parsed, &mut verse)?;
    Ok(parsed)
}

fn flush(parsed: &mut Parsed, verse: &mut Verse) -> Result<(), ImportError> {
    let words = std::mem::take(&mut verse.words);
    let (Some(book), Some((number, line))) = (verse.book, verse.number.take()) else {
        return Ok(());
    };
    parsed
        .text
        .insert(book, verse.chapter, number, &words)
        .map_err(|error| ImportError::At {
            line,
            fault: Fault::Verse(error),
        })
}
