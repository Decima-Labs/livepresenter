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

    /// Skips a heading's line, stopping early where a chapter or verse starts on it. It reads
    /// only what it skips, so a line of a thousand headings costs no more than one.
    fn skip_heading(&mut self) {
        let mut end = 0;
        while let Some(at) = self.rest.get(end..).and_then(|r| r.find(['\n', '\\'])) {
            end += at;
            if self
                .rest
                .get(end..)
                .is_some_and(|r| r.starts_with('\n') || starts_verse(r))
            {
                break;
            }
            end += 1;
        }
        if !self
            .rest
            .get(end..)
            .is_some_and(|r| r.starts_with(['\n', '\\']))
        {
            end = self.rest.len();
        }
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

    /// The number after `\c` or `\v`, the last one of a range such as `1-2`, and whether it is a
    /// later part of a verse such as `3b`. Anything else glued to the number is refused rather than
    /// dropped.
    fn number(&mut self) -> Result<((u16, u16), bool), ImportError> {
        let word = self.rest.trim_start();
        self.take(self.rest.len() - word.len());
        let length = word
            .find(|c: char| c.is_whitespace() || c == '\\')
            .unwrap_or(word.len());
        let word = self.take(length);
        let digits = word.len() - word.trim_start_matches(|c: char| c.is_ascii_digit()).len();
        let (number, rest) = word.split_at(digits);
        let part = rest.chars().next().filter(char::is_ascii_lowercase);
        let range = if part.is_some() {
            rest.get(1..).unwrap_or_default()
        } else {
            rest
        };
        let end = range
            .strip_prefix('-')
            .map(|end| end.trim_end_matches(|c: char| c.is_ascii_lowercase()));
        let suffix_ok =
            range.is_empty() || end.is_some_and(|end| end.bytes().all(|b| b.is_ascii_digit()));
        number
            .parse::<u16>()
            .ok()
            .filter(|n| (1..=VERSE_NUMBER_MAX).contains(n) && suffix_ok)
            .map(|n| {
                let last = end
                    .and_then(|end| end.parse::<u16>().ok())
                    .filter(|last| (n..=VERSE_NUMBER_MAX).contains(last));
                ((n, last.unwrap_or(n)), part.is_some_and(|p| p != 'a'))
            })
            .ok_or_else(|| self.fault(Fault::Number))
    }

    /// Skips a note up to its closer, which must come before the next chapter or verse. It reads
    /// only what it skips.
    fn skip_span(&mut self, close: &str) -> Result<(), ImportError> {
        let mut end = 0;
        loop {
            let at = self
                .rest
                .get(end..)
                .and_then(|r| r.find('\\'))
                .ok_or_else(|| self.fault(Fault::Unclosed))?;
            end += at;
            let marker = self.rest.get(end + 1..).unwrap_or_default();
            let marker = marker.strip_prefix('+').unwrap_or(marker);
            if let Some(after) = marker.strip_prefix(close)
                && (close.ends_with('*') || !after.starts_with(|c: char| c.is_ascii_alphanumeric()))
            {
                end = self.rest.len() - after.len();
                break;
            }
            if starts_verse(self.rest.get(end..).unwrap_or_default()) {
                return Err(self.fault(Fault::Unclosed));
            }
            end += 1;
        }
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

/// Whether a chapter, verse or book starts here.
fn starts_verse(rest: &str) -> bool {
    ["\\c", "\\v", "\\id"].iter().any(|marker| {
        rest.strip_prefix(marker)
            .is_some_and(|after| after.starts_with(char::is_whitespace))
    })
}

#[derive(Default)]
struct Verse {
    book: Option<Book>,
    chapter: u16,
    number: Option<((u16, u16), bool, usize)>,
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
                let closes = reader.rest.strip_prefix('\\').is_some_and(|marker| {
                    marker
                        .trim_start_matches('+')
                        .trim_start_matches(|c: char| c.is_ascii_alphanumeric())
                        .starts_with('*')
                });
                let words = match text.rsplit_once('|') {
                    Some((words, _)) if closes => words,
                    _ => text,
                };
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
                verse.chapter = reader.number()?.0.0;
            }
            "v" => {
                flush(&mut parsed, &mut verse)?;
                if verse.chapter == 0 {
                    return Err(reader.fault(Fault::NoChapter));
                }
                let (number, part) = reader.number()?;
                verse.number = Some((number, part, reader.line + 1));
            }
            // The translation's own short names for the book, as "Juan" or "요한복음", which its
            // references are read and shown by; \toc1 is a long title and \toc3 an abbreviation
            // that a start of the short name already finds.
            "h" | "toc2" if verse.chapter == 0 => {
                let line = reader.rest_of_line();
                let name = line.split('\\').next().unwrap_or_default();
                if let Some(book) = verse.book {
                    parsed.text.add_name(book, name);
                }
            }
            "esb" => reader.skip_span("esbe")?,
            _ if SPAN_MARKERS.contains(&name) => reader.skip_span(&format!("{name}*"))?,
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
    let (Some(book), Some((number, part, line))) = (verse.book, verse.number.take()) else {
        return Ok(());
    };
    parsed
        .text
        .insert(book, verse.chapter, number, &words, part)
        .map_err(|error| ImportError::At {
            line,
            fault: Fault::Verse(error),
        })
}
