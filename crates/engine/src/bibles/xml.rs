//! Reads OSIS (`<verse osisID="Gen.1.1">`, as `CrossWire` publishes) and Zefania
//! (`<BIBLEBOOK bnumber="1"><CHAPTER cnumber="1"><VERS vnumber="1">`). It streams the file
//! rather than building a tree, so the work is bounded by the file's size. It refuses a DOCTYPE,
//! as one can declare entities that expand without limit, and any entity but XML's own five.

use std::collections::HashSet;

use livepresenter_api::library::{Book, VERSE_NUMBER_MAX};
use quick_xml::escape::resolve_predefined_entity;
use quick_xml::events::{BytesStart, Event};
use quick_xml::{Reader, XmlVersion};

use super::books;
use super::import::{Fault, ImportError, Parsed, clean_into};

pub const DEPTH_MAX: usize = 64;
/// More distinct books outside the canon than any real file holds.
const SKIPPED_MAX: usize = 200;

/// OSIS elements whose words are not the verse's: notes, headings and the like.
const OSIS_ASIDE: &[&str] = &[
    "note", "title", "figure", "index", "header", "rdg", "speaker",
];
/// OSIS elements that break the words either side of them.
const OSIS_BREAKS: &[&str] = &["lb", "l", "lg", "p", "cell", "item"];
const ZEFANIA_ASIDE: &[&str] = &[
    "note",
    "div",
    "caption",
    "xref",
    "prolog",
    "remark",
    "information",
    "media",
];

#[derive(Clone, Copy, PartialEq, Eq)]
enum Dialect {
    Osis,
    Zefania,
}

struct Verse {
    book: Book,
    chapter: u16,
    number: u16,
    /// The last of the verses joined as one, or the same number.
    last: u16,
    /// A part of a verse split as `!a`, `!b`, which adds to any words the verse has.
    part: bool,
    at: u64,
}

struct Read<'s> {
    source: &'s str,
    dialect: Option<Dialect>,
    parsed: Parsed,
    depth: usize,
    done: bool,
    /// The depth of the note or heading whose words are left out.
    aside: Option<usize>,
    /// The depth of the element that holds the verse, when the verse is one element.
    holder: Option<usize>,
    /// Zefania's book, or `None` inside a book outside the canon.
    book: Option<Book>,
    in_book: bool,
    chapter: u16,
    verse: Option<Verse>,
    words: String,
    skipped: HashSet<Box<str>>,
}

pub fn parse(source: &str) -> Result<Parsed, ImportError> {
    let mut reader = Reader::from_str(source);
    let mut read = Read {
        source,
        dialect: None,
        parsed: Parsed::default(),
        depth: 0,
        done: false,
        aside: None,
        holder: None,
        book: None,
        in_book: false,
        chapter: 0,
        verse: None,
        words: String::new(),
        skipped: HashSet::new(),
    };
    loop {
        let event = reader
            .read_event()
            .map_err(|_| read.fault(reader.error_position(), Fault::Xml))?;
        let at = reader.buffer_position();
        match event {
            Event::Eof => break,
            Event::DocType(_) => return Err(read.fault(at, Fault::Doctype)),
            Event::Start(tag) => read.open(&tag, at, false)?,
            Event::Empty(tag) => read.open(&tag, at, true)?,
            Event::End(tag) => read.close(tag.local_name().into_inner())?,
            Event::Text(text) => read.text(&text.xml10_content(), at)?,
            Event::CData(text) => read.text(&text.xml10_content(), at)?,
            Event::GeneralRef(_) if read.done => return Err(read.fault(at, Fault::SecondRoot)),
            Event::GeneralRef(entity) => {
                let resolved = if entity.is_char_ref() {
                    entity.resolve_char_ref().ok().flatten()
                } else {
                    resolve_predefined_entity(&entity).and_then(|s| s.chars().next())
                };
                let Some(c) = resolved else {
                    return Err(read.fault(at, Fault::Entity));
                };
                read.add(c.encode_utf8(&mut [0; 4]));
            }
            Event::Comment(_) | Event::Decl(_) | Event::PI(_) => {}
        }
    }
    if read.depth != 0 {
        return Err(read.fault(reader.buffer_position(), Fault::Xml));
    }
    if read.dialect.is_none() {
        return Err(ImportError::Format);
    }
    read.parsed.skipped_books = u32::try_from(read.skipped.len()).unwrap_or(u32::MAX);
    Ok(read.parsed)
}

impl Read<'_> {
    fn open(&mut self, tag: &BytesStart<'_>, at: u64, empty: bool) -> Result<(), ImportError> {
        let name = tag.local_name().into_inner();
        if self.depth == 0 {
            if self.done {
                return Err(self.fault(at, Fault::SecondRoot));
            }
            self.dialect = Some(match name {
                "osis" => Dialect::Osis,
                _ if name.eq_ignore_ascii_case("xmlbible") => Dialect::Zefania,
                _ => return Err(ImportError::Format),
            });
            self.done = empty;
        }
        let depth = self.depth + usize::from(!empty);
        if depth > DEPTH_MAX {
            return Err(self.fault(at, Fault::Deep));
        }
        self.depth = depth;
        if self.aside.is_some() {
            if empty && name == "verse" && self.dialect == Some(Dialect::Osis) {
                self.osis(tag, name, at, empty)?;
            }
            return Ok(());
        }
        let aside = match self.dialect {
            Some(Dialect::Osis) => self.osis(tag, name, at, empty)?,
            Some(Dialect::Zefania) => self.zefania(tag, &name.to_ascii_lowercase(), at, empty)?,
            None => false,
        };
        if aside && !empty {
            self.aside = Some(depth);
        }
        Ok(())
    }

    fn close(&mut self, name: &str) -> Result<(), ImportError> {
        if self.aside == Some(self.depth) {
            self.aside = None;
        } else if self.aside.is_none() {
            if self.holder == Some(self.depth) {
                self.holder = None;
                self.flush()?;
            }
            match self.dialect {
                Some(Dialect::Osis) if name == "chapter" => self.flush()?,
                Some(Dialect::Osis) if OSIS_BREAKS.contains(&name) => self.add(" "),
                Some(Dialect::Zefania) if name.eq_ignore_ascii_case("chapter") => {
                    self.flush()?;
                    self.chapter = 0;
                }
                Some(Dialect::Zefania) if name.eq_ignore_ascii_case("biblebook") => {
                    self.flush()?;
                    self.in_book = false;
                    self.chapter = 0;
                }
                _ => {}
            }
        }
        self.depth = self.depth.saturating_sub(1);
        if self.depth == 0 {
            self.flush()?;
            self.done = true;
        }
        Ok(())
    }

    /// Handles an OSIS element, and says whether its words are left out.
    fn osis(
        &mut self,
        tag: &BytesStart<'_>,
        name: &str,
        at: u64,
        empty: bool,
    ) -> Result<bool, ImportError> {
        match name {
            "verse" => {
                if self.attribute(tag, "eID", at)?.is_some() {
                    self.flush()?;
                    return Ok(false);
                }
                let milestone = self.attribute(tag, "sID", at)?;
                let Some(id) = self.attribute(tag, "osisID", at)?.or(milestone.clone()) else {
                    return Ok(false);
                };
                self.flush()?;
                self.verse = self.osis_verse(&id, at)?;
                if milestone.is_none() && !empty {
                    self.holder = Some(self.depth);
                }
                Ok(false)
            }
            "chapter" => {
                self.flush()?;
                Ok(false)
            }
            _ if OSIS_BREAKS.contains(&name) => {
                self.add(" ");
                Ok(false)
            }
            _ => Ok(OSIS_ASIDE.contains(&name)),
        }
    }

    /// Reads `Gen.1.1`, or `KJV:Gen.1.1!a`; of several ids for one verse, the first names it and
    /// the last of the same chapter ends it.
    fn osis_verse(&mut self, id: &str, at: u64) -> Result<Option<Verse>, ImportError> {
        let first = id.split_whitespace().next().unwrap_or_default();
        let first = first.rsplit_once(':').map_or(first, |(_, id)| id);
        let (first, part) = first
            .split_once('!')
            .map_or((first, false), |(id, _)| (id, true));
        let mut parts = first.split('.');
        let (Some(code), Some(chapter), Some(verse), None) =
            (parts.next(), parts.next(), parts.next(), parts.next())
        else {
            return Err(self.fault(at, Fault::Reference));
        };
        let chapter = self.number(chapter, at)?;
        let number = self.number(verse, at)?;
        let Some(book) = books::by_osis(code) else {
            self.skip_book(code, at)?;
            return Ok(None);
        };
        let last = id
            .split_whitespace()
            .next_back()
            .and_then(|last| {
                let last = last.rsplit_once(':').map_or(last, |(_, id)| id);
                let last = last.split_once('!').map_or(last, |(id, _)| id);
                let (at, verse) = last.rsplit_once('.')?;
                let same = first.rsplit_once('.')?.0 == at;
                same.then(|| self.number(verse, 0).ok()).flatten()
            })
            .map_or(number, |last| last.max(number));
        Ok(Some(Verse {
            book,
            chapter,
            number,
            last,
            part,
            at,
        }))
    }

    /// Handles a Zefania element, named in lower case, and says whether its words are left out.
    fn zefania(
        &mut self,
        tag: &BytesStart<'_>,
        name: &str,
        at: u64,
        empty: bool,
    ) -> Result<bool, ImportError> {
        match name {
            "biblebook" => {
                self.flush()?;
                let number = self.attribute(tag, "bnumber", at)?.unwrap_or_default();
                let number = number
                    .parse::<u16>()
                    .map_err(|_| self.fault(at, Fault::Reference))?;
                self.book = books::by_number(number);
                self.in_book = true;
                self.chapter = 0;
                if self.book.is_none() {
                    self.skip_book(&number.to_string(), at)?;
                }
            }
            "chapter" => {
                self.flush()?;
                let number = self.attribute(tag, "cnumber", at)?.unwrap_or_default();
                self.chapter = self.number(&number, at)?;
            }
            "vers" => {
                self.flush()?;
                let number = self.attribute(tag, "vnumber", at)?.unwrap_or_default();
                let number = self.number(&number, at)?;
                if self.chapter == 0 || !self.in_book {
                    return Err(self.fault(at, Fault::NoChapter));
                }
                self.verse = self.book.map(|book| Verse {
                    book,
                    chapter: self.chapter,
                    number,
                    last: number,
                    part: false,
                    at,
                });
                if !empty {
                    self.holder = Some(self.depth);
                }
            }
            "br" => self.add(" "),
            _ => return Ok(ZEFANIA_ASIDE.contains(&name)),
        }
        Ok(false)
    }

    fn attribute(
        &self,
        tag: &BytesStart<'_>,
        key: &str,
        at: u64,
    ) -> Result<Option<String>, ImportError> {
        let attribute = tag
            .try_get_attribute(key)
            .map_err(|_| self.fault(at, Fault::Xml))?;
        attribute
            .map(|a| {
                a.normalized_value(XmlVersion::Implicit1_0)
                    .map(|value| value.trim().to_owned())
                    .map_err(|_| self.fault(at, Fault::Entity))
            })
            .transpose()
    }

    fn number(&self, text: &str, at: u64) -> Result<u16, ImportError> {
        text.parse::<u16>()
            .ok()
            .filter(|n| text.len() <= 3 && (1..=VERSE_NUMBER_MAX).contains(n))
            .ok_or_else(|| self.fault(at, Fault::Number))
    }

    fn skip_book(&mut self, code: &str, at: u64) -> Result<(), ImportError> {
        if !self.skipped.contains(code) {
            if self.skipped.len() >= SKIPPED_MAX || code.len() > 16 {
                return Err(self.fault(at, Fault::Reference));
            }
            self.skipped.insert(code.into());
        }
        Ok(())
    }

    /// Adds text, which after the root element ends must be only white space.
    fn text(&mut self, text: &str, at: u64) -> Result<(), ImportError> {
        if self.done && !text.trim().is_empty() {
            return Err(self.fault(at, Fault::SecondRoot));
        }
        self.add(text);
        Ok(())
    }

    fn add(&mut self, words: &str) {
        if self.aside.is_none() && self.verse.is_some() {
            clean_into(&mut self.words, words);
        }
    }

    fn flush(&mut self) -> Result<(), ImportError> {
        let words = std::mem::take(&mut self.words);
        let Some(verse) = self.verse.take() else {
            return Ok(());
        };
        self.parsed
            .text
            .insert(
                verse.book,
                verse.chapter,
                (verse.number, verse.last),
                &words,
                verse.part,
            )
            .map_err(|error| self.fault(verse.at, Fault::Verse(error)))
    }

    fn fault(&self, at: u64, fault: Fault) -> ImportError {
        let end = usize::try_from(at)
            .unwrap_or(usize::MAX)
            .min(self.source.len());
        let line = self
            .source
            .get(..end)
            .unwrap_or_default()
            .matches('\n')
            .count();
        ImportError::At {
            line: line + 1,
            fault,
        }
    }
}
