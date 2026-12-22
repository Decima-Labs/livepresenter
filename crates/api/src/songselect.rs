//! Reads the song files CCLI `SongSelect` gives a church to download: the lyrics `.txt` and the
//! older `.usr`. Only the file is read; no CCLI account or credential is involved.
//!
//! Every refusal is one of `ImportError`'s fixed messages, so nothing from a hostile file is
//! echoed back to whoever sent it.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};
use unicode_normalization::UnicodeNormalization;

use crate::chordpro;
use crate::library::{Label, SongId};
use crate::songs::{
    ARRANGEMENT_MAX, CCLI_MAX, SECTION_ID_MAX_CHARS, SECTIONS_MAX, Section, SectionId, Song,
    SongError, SongFields,
};
use crate::{SlideText, routes};

/// A `SongSelect` file is a few kilobytes; anything past this isn't one.
pub const SONGSELECT_MAX_BYTES: usize = 32 * 1024;
const LINES_MAX: usize = 2000;
/// The XML nodes an `OpenLyrics` song may hold, which a long song with chords stays well under.
pub const OPENLYRICS_NODES_MAX: u32 = 20_000;

/// A `SongSelect` file to add to the library as a song.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SongImport {
    /// The file's words, as text.
    pub file: String,
    /// The id to keep it under; made from its title when left out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<SongId>,
    /// Read the file and give back the song it would add, storing nothing.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub preview: bool,
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum ImportError {
    #[error("a SongSelect file is at most {SONGSELECT_MAX_BYTES} bytes and {LINES_MAX} lines")]
    TooBig,
    #[error("it isn't UTF-8, UTF-16 or Windows-1252 text")]
    NotText,
    #[error("it isn't a SongSelect lyrics file: it has no title, or no section such as Verse 1")]
    NotSongSelect,
    #[error("its title makes no id; give one with --id")]
    NoId,
    #[error("its title, author or copyright holds a control or invisible character")]
    Label,
    #[error("a section's words hold a control or invisible character, or run past 2000 characters")]
    Words,
    #[error("its CCLI song number isn't 1 to {CCLI_MAX}")]
    Ccli,
    #[error("a section has a heading SongSelect doesn't use; each starts like Verse 1 or Chorus")]
    Heading,
    #[error("its Fields and Words list a different number of sections")]
    Mismatch,
    #[error("it reads as ChordPro but has no {{title}} directive, or no words")]
    NotChordPro,
    #[error(
        "it reads as OpenLyrics but isn't well-formed XML of at most {OPENLYRICS_NODES_MAX} nodes with a title and a verse"
    )]
    NotOpenLyrics,
    #[error("{0}")]
    Song(#[from] SongError),
}

impl ImportError {
    /// The fixed messages, which quote nothing from the file they refused.
    pub fn rules() -> impl Iterator<Item = String> {
        [
            Self::TooBig,
            Self::NotText,
            Self::NotSongSelect,
            Self::NoId,
            Self::Label,
            Self::Words,
            Self::Ccli,
            Self::Heading,
            Self::Mismatch,
            Self::NotChordPro,
            Self::NotOpenLyrics,
        ]
        .iter()
        .map(ToString::to_string)
        .chain(SongError::rules())
    }
}

/// Turns a file's bytes into text: UTF-8, or UTF-16 with its byte-order mark, or else
/// Windows-1252, which older `.usr` files are written in.
///
/// # Errors
/// The file is too big, or holds a NUL, which no text file does.
pub fn decode(bytes: &[u8]) -> Result<String, ImportError> {
    if bytes.len() > SONGSELECT_MAX_BYTES {
        return Err(ImportError::TooBig);
    }
    let text = if let Some(rest) = bytes.strip_prefix(b"\xEF\xBB\xBF") {
        String::from_utf8(rest.to_vec()).map_err(|_| ImportError::NotText)?
    } else if let Some(rest) = bytes.strip_prefix(b"\xFF\xFE") {
        utf16(rest, u16::from_le_bytes)?
    } else if let Some(rest) = bytes.strip_prefix(b"\xFE\xFF") {
        utf16(rest, u16::from_be_bytes)?
    } else if let Ok(text) = std::str::from_utf8(bytes) {
        text.to_owned()
    } else {
        bytes.iter().map(|&byte| windows_1252(byte)).collect()
    };
    if text.contains('\0') {
        return Err(ImportError::NotText);
    }
    Ok(text)
}

fn utf16(bytes: &[u8], unit: fn([u8; 2]) -> u16) -> Result<String, ImportError> {
    let (pairs, []) = bytes.as_chunks::<2>() else {
        return Err(ImportError::NotText);
    };
    String::from_utf16(&pairs.iter().map(|&pair| unit(pair)).collect::<Vec<_>>())
        .map_err(|_| ImportError::NotText)
}

pub(crate) fn windows_1252(byte: u8) -> char {
    const HIGH: [char; 32] = [
        '€', '\u{81}', '‚', 'ƒ', '„', '…', '†', '‡', 'ˆ', '‰', 'Š', '‹', 'Œ', '\u{8D}', 'Ž',
        '\u{8F}', '\u{90}', '‘', '’', '“', '”', '•', '–', '—', '˜', '™', 'š', '›', 'œ', '\u{9D}',
        'ž', 'Ÿ',
    ];
    match byte {
        0x80..=0x9F => HIGH
            .get(usize::from(byte - 0x80))
            .copied()
            .unwrap_or('\u{FFFD}'),
        _ => char::from(byte),
    }
}

pub use crate::chordpro::without_chords;

/// True when the text is XML, which only an `OpenLyrics` song among the files this reads is; the
/// engine reads those, since only it builds XML trees.
#[must_use]
pub fn is_openlyrics(text: &str) -> bool {
    text.trim_start_matches('\u{FEFF}')
        .trim_start()
        .starts_with('<')
}

/// Reads a `SongSelect` `.usr` or lyrics `.txt` file, or a `ChordPro` song, telling them apart by
/// what they hold.
///
/// # Errors
/// The file isn't one, or what it holds breaks a rule every song keeps.
pub fn parse(text: &str, id: Option<SongId>) -> Result<Song, ImportError> {
    if text.chars().count() > SONGSELECT_MAX_BYTES {
        return Err(ImportError::TooBig);
    }
    let text = text.replace("\r\n", "\n").replace('\r', "\n");
    if text.lines().count() > LINES_MAX {
        return Err(ImportError::TooBig);
    }
    let text = text.strip_prefix('\u{FEFF}').unwrap_or(&text);
    let draft = if text.trim_start().starts_with("[File]") {
        usr(text)
    } else if chordpro::is_chordpro(text) {
        chordpro::chordpro(text)
    } else {
        lyrics(text)
    };
    draft?.into_song(id)
}

/// A song as an import file holds it, before it is checked against the rules every song keeps.
#[derive(Debug, Default)]
pub struct Draft {
    pub title: String,
    pub ccli: Option<String>,
    pub author: Option<String>,
    pub copyright: Option<String>,
    /// Each section's heading and lines, in the order they are sung.
    pub sections: Vec<(String, Vec<String>)>,
    /// Each of `sections` in a second language, a part to a slide; one past the end has none.
    pub translations: Vec<Option<String>>,
    /// The slides switched off in each of `sections`, counted from 0; one past the end has none.
    pub off: Vec<Vec<u16>>,
    /// The lines hold `[chord]`s, which the words leave out and the section's chords keep.
    pub chorded: bool,
}

impl Draft {
    /// The song the draft makes, under `id` or one made from its title.
    ///
    /// # Errors
    /// What it holds breaks a rule every song keeps.
    pub fn into_song(self, id: Option<SongId>) -> Result<Song, ImportError> {
        let title = label(&self.title)?.ok_or(ImportError::NotSongSelect)?;
        let ccli = match self.ccli.as_deref().map(str::trim) {
            None | Some("") => None,
            Some(number) => Some(
                number
                    .parse::<u32>()
                    .ok()
                    .filter(|n| (1..=CCLI_MAX).contains(n))
                    .ok_or(ImportError::Ccli)?,
            ),
        };
        let id = match id {
            Some(id) => id,
            None => SongId::try_from(slug(&self.title, 64))
                .or_else(|_| SongId::try_from(unspelled_id(title.as_str(), ccli)))
                .map_err(|_| ImportError::NoId)?,
        };
        if self.sections.len() > ARRANGEMENT_MAX {
            return Err(SongError::Arrangement.into());
        }
        let mut sections: Vec<Section> = Vec::new();
        let mut arrangement = Vec::new();
        for (place, (name, lines)) in self.sections.into_iter().enumerate() {
            let chords = (self.chorded && lines.iter().any(|line| line.contains('[')))
                .then(|| SlideText::try_from(lines.join("\n")).ok())
                .flatten();
            let words = if self.chorded {
                lines
                    .iter()
                    .map(|line| without_chords(line))
                    .collect::<Vec<_>>()
                    .join("\n")
            } else {
                lines.join("\n")
            };
            if words.trim().is_empty() {
                continue;
            }
            let text = SlideText::try_from(words).map_err(|_| ImportError::Words)?;
            let wanted = SectionId::try_from(slug(&name, SECTION_ID_MAX_CHARS))
                .or_else(|_| SectionId::try_from(format!("part-{}", place + 1)))?;
            let candidate = Section::plain(wanted.clone(), text.clone(), chords);
            let slides = candidate.slides().count();
            let translation = self.translations.get(place).cloned().flatten();
            let translation = translation.map(SlideText::try_from).transpose();
            let translation = translation.map_err(|_| ImportError::Words)?;
            let mut off = self.off.get(place).cloned().unwrap_or_default();
            off.retain(|slide| usize::from(*slide) < slides);
            let chords = candidate.chords_fit().then_some(candidate.chords).flatten();
            if let Some(same) = sections.iter().find(|s| {
                (&s.id, &s.text, &s.chords, &s.translation, &s.off)
                    == (&wanted, &text, &chords, &translation, &off)
            }) {
                arrangement.push(same.id.clone());
                continue;
            }
            let stem = slug(wanted.as_str(), SECTION_ID_MAX_CHARS - 4);
            let id = std::iter::once(Ok(wanted))
                .chain((2..=SECTIONS_MAX + 1).map(|n| SectionId::try_from(format!("{stem}-{n}"))))
                .filter_map(Result::ok)
                .find(|candidate| sections.iter().all(|s| &s.id != candidate))
                .ok_or(SongError::Sections)?;
            arrangement.push(id.clone());
            sections.push(Section {
                translation,
                off,
                ..Section::plain(id, text, chords)
            });
        }
        if sections.is_empty() {
            return Err(ImportError::NotSongSelect);
        }
        let in_order = arrangement.len() == sections.len();
        Ok(Song::try_from(SongFields {
            id,
            title,
            ccli,
            author: label(self.author.as_deref().unwrap_or_default())?,
            copyright: label(self.copyright.as_deref().unwrap_or_default())?,
            notes: None,
            theme: None,
            background: None,
            sections,
            arrangement: if in_order { Vec::new() } else { arrangement },
            arrangements: Vec::new(),
            transpose: 0,
            unfollowed: false,
        })?)
    }
}

/// A one-line name cut to the length a label keeps; None when blank.
fn label(text: &str) -> Result<Option<Label>, ImportError> {
    let text: String = text
        .trim()
        .chars()
        .take(crate::library::LABEL_MAX_CHARS)
        .collect();
    let text = text.trim_end();
    if text.is_empty() {
        return Ok(None);
    }
    Label::try_from(text.to_owned())
        .map(Some)
        .map_err(|_| ImportError::Label)
}

/// The id of a song whose title has no Latin letters or digits to spell one, as a Korean or Arabic
/// title: its CCLI number, or else a hash of the title, so importing it again finds the same song.
fn unspelled_id(title: &str, ccli: Option<u32>) -> String {
    if let Some(number) = ccli {
        return format!("song-{number}");
    }
    hashed("song", title)
}

/// An id made from a hash of `text`.
pub(crate) fn hashed(kind: &str, text: &str) -> String {
    let hash = text
        .nfc()
        .collect::<String>()
        .bytes()
        .fold(0xcbf2_9ce4_8422_2325_u64, |hash, byte| {
            (hash ^ u64::from(byte)).wrapping_mul(0x0100_0000_01b3)
        });
    format!("{kind}-{:08x}", hash >> 32)
}

/// Lowercase letters, digits and single dashes, at most `max` long, with accents dropped, so
/// "Canción" is "cancion".
pub(crate) fn slug(text: &str, max: usize) -> String {
    let mut slug = String::new();
    let bare = text
        .nfkd()
        .filter(|&c| !unicode_normalization::char::is_combining_mark(c));
    for c in bare.flat_map(char::to_lowercase) {
        if c.is_ascii_lowercase() || c.is_ascii_digit() {
            slug.push(c);
        } else if !slug.is_empty() && !slug.ends_with('-') {
            slug.push('-');
        }
        if slug.len() >= max {
            break;
        }
    }
    slug.trim_end_matches('-').to_owned()
}

/// The words `SongSelect` starts a section's heading with.
const SECTION_WORDS: [&str; 24] = [
    "verse",
    "chorus",
    "pre-chorus",
    "prechorus",
    "post-chorus",
    "postchorus",
    "bridge",
    "tag",
    "ending",
    "intro",
    "outro",
    "interlude",
    "instrumental",
    "vamp",
    "refrain",
    "misc",
    "coda",
    "turnaround",
    "channel",
    "rap",
    "spoken",
    "breakdown",
    "hook",
    "descant",
];

/// The same words in the languages `SongSelect` and churches' own files write them in, each with
/// the English one, so a section's id reads the same in any language.
const LOCAL_SECTION_WORDS: [(&str, &str); 40] = [
    ("verso", "verse"),
    ("estrofa", "verse"),
    ("coro", "chorus"),
    ("estribillo", "chorus"),
    ("precoro", "pre-chorus"),
    ("pre-coro", "pre-chorus"),
    ("postcoro", "post-chorus"),
    ("post-coro", "post-chorus"),
    ("puente", "bridge"),
    ("final", "ending"),
    ("introducción", "intro"),
    ("interludio", "interlude"),
    ("refrão", "chorus"),
    ("pré-refrão", "pre-chorus"),
    ("ponte", "bridge"),
    ("estrofe", "verse"),
    ("strophe", "verse"),
    ("vers", "verse"),
    ("brücke", "bridge"),
    ("schluss", "ending"),
    ("zwischenspiel", "interlude"),
    ("couplet", "verse"),
    ("pont", "bridge"),
    ("pré-refrain", "pre-chorus"),
    ("fin", "ending"),
    ("strofa", "verse"),
    ("ritornello", "chorus"),
    ("벌스", "verse"),
    ("후렴", "chorus"),
    ("코러스", "chorus"),
    ("프리코러스", "pre-chorus"),
    ("브릿지", "bridge"),
    ("브리지", "bridge"),
    ("전주", "intro"),
    ("간주", "interlude"),
    ("후주", "outro"),
    ("엔딩", "ending"),
    ("태그", "tag"),
    ("절", "verse"),
    ("반복", "refrain"),
];

/// The words that number or repeat a heading, as in "Verse Two" or "Coro bis".
const NUMBER_WORDS: [&str; 30] = [
    "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "uno", "dos",
    "tres", "cuatro", "um", "dois", "três", "quatro", "due", "tre", "quattro", "un", "deux",
    "trois", "quatre", "eins", "zwei", "drei", "vier", "bis",
];

/// A section's heading in English, such as "verse 1" for "Verso 1" or the Korean "1절"; None for
/// a line that isn't one.
fn heading(line: &str) -> Option<String> {
    let lower = line.trim().to_lowercase();
    let mut words = lower.split_whitespace();
    let first = words.next()?;
    let rest: Vec<&str> = words.collect();
    let short = |word: &str| {
        let word = word.trim_start_matches('(').trim_end_matches(')');
        NUMBER_WORDS.contains(&word)
            || word.len() <= 3 && word.chars().all(|c| c.is_ascii_alphanumeric())
    };
    if !rest.iter().all(|word| short(word)) {
        return None;
    }
    let numbered_verse = first
        .strip_suffix('절')
        .filter(|number| !number.is_empty() && short(number));
    let english = if numbered_verse.is_some() {
        "verse"
    } else if SECTION_WORDS.contains(&first) {
        first
    } else {
        LOCAL_SECTION_WORDS
            .iter()
            .find(|(local, _)| *local == first)?
            .1
    };
    Some(
        std::iter::once(english)
            .chain(numbered_verse)
            .chain(rest)
            .collect::<Vec<_>>()
            .join(" "),
    )
}

/// Whether what follows a heading's first word only numbers or repeats it, as in "Verse 2",
/// "Verse Two", "Verse 2nd", "Chorus B" or "Chorus x2", so a lyric such as "Bridge the gap" stays a line of the song.
fn only_numbered(line: &str) -> bool {
    line.to_lowercase().split_whitespace().skip(1).all(|word| {
        let word = word.trim_start_matches('(').trim_end_matches(')');
        let after = word
            .trim_start_matches('x')
            .trim_start_matches(|c: char| c.is_ascii_digit());
        after.chars().count() <= 1
            || word.chars().all(|c| matches!(c, 'i' | 'v' | 'x'))
            || after.len() < word.len() && matches!(after, "st" | "nd" | "rd" | "th")
            || NUMBER_WORDS.contains(&word)
    })
}

/// A song from words typed or pasted into New song: a line like "Verse 1", "[Chorus]" or
/// "Bridge:" starts a section and isn't sung, a blank line starts a slide, and words before any
/// heading are the first verse.
///
/// # Errors
/// It runs past the size a `SongSelect` file may have, or breaks a rule every song keeps.
pub fn typed(id: SongId, title: &str, words: &str) -> Result<Song, ImportError> {
    if words.chars().count() > SONGSELECT_MAX_BYTES {
        return Err(ImportError::TooBig);
    }
    let words = words.replace("\r\n", "\n").replace('\r', "\n");
    if words.lines().count() > LINES_MAX {
        return Err(ImportError::TooBig);
    }
    let mut sections: Vec<(String, Vec<String>)> = Vec::new();
    for line in words.lines().map(str::trim_end) {
        let whole = line.trim();
        let bare = whole.trim_start_matches('[').trim_end_matches([']', ':']);
        let marked = bare.len() < whole.len();
        if let Some(name) = heading(bare).filter(|_| marked || only_numbered(bare)) {
            sections.push((name, Vec::new()));
            continue;
        }
        if sections.is_empty() {
            sections.push(("verse 1".to_owned(), Vec::new()));
        }
        if let Some((_, lines)) = sections.last_mut() {
            lines.push(line.replace('\t', " "));
        }
    }
    for (_, lines) in &mut sections {
        while lines.first().is_some_and(|line| line.trim().is_empty()) {
            lines.remove(0);
        }
        while lines.last().is_some_and(|line| line.trim().is_empty()) {
            lines.pop();
        }
    }
    Draft {
        title: title.to_owned(),
        sections,
        ..Draft::default()
    }
    .into_song(Some(id))
}

/// The lyrics `.txt`: the title, then blocks each headed like "Verse 1", then the CCLI details,
/// which start at the first block naming the CCLI number, the copyright or the licence.
fn lyrics(text: &str) -> Result<Draft, ImportError> {
    let lines: Vec<&str> = text.lines().map(str::trim_end).collect();
    let mut blocks = lines
        .split(|line| line.trim().is_empty())
        .filter(|block| !block.is_empty());
    let title = blocks
        .next()
        .and_then(|block| block.first())
        .ok_or(ImportError::NotSongSelect)?;
    let mut draft = Draft {
        title: (*title).to_owned(),
        ..Draft::default()
    };
    let mut details = Vec::new();
    for block in blocks {
        if details.is_empty() && !block.iter().any(|line| detail(line).is_some()) {
            let (heading, words) = block.split_first().ok_or(ImportError::NotSongSelect)?;
            let heading = self::heading(heading).ok_or(ImportError::Heading)?;
            draft
                .sections
                .push((heading, words.iter().map(|w| (*w).to_owned()).collect()));
        } else {
            details.extend_from_slice(block);
        }
    }
    for line in details.iter().map(|line| line.trim()) {
        let lower = line.to_lowercase();
        if let Some(rest) = lower.strip_prefix("ccli song") {
            draft.ccli = Some(
                rest.chars()
                    .skip_while(|c| !c.is_ascii_digit())
                    .take_while(char::is_ascii_digit)
                    .collect(),
            );
        } else if detail(line) == Some(Detail::Copyright) {
            draft.copyright.get_or_insert_with(|| line.to_owned());
        } else if detail(line).is_none() {
            draft
                .author
                .get_or_insert_with(|| line.replace(" | ", ", "));
        }
    }
    Ok(draft)
}

#[derive(PartialEq, Eq)]
enum Detail {
    Number,
    Copyright,
    Licence,
}

fn detail(line: &str) -> Option<Detail> {
    let line = line.trim();
    let lower = line.to_lowercase();
    if lower.starts_with("ccli song") {
        Some(Detail::Number)
    } else if line.starts_with('©') || lower.starts_with("copyright") || lower.starts_with("(c)") {
        Some(Detail::Copyright)
    } else if [
        "ccli licen",
        "for use solely",
        "note:",
        "all rights reserved",
    ]
    .iter()
    .any(|start| lower.starts_with(start))
        || lower.contains("www.ccli.com")
    {
        Some(Detail::Licence)
    } else {
        None
    }
}

/// The older `.usr`: an INI file whose `Fields` and `Words` list the sections, split by `/t`.
fn usr(text: &str) -> Result<Draft, ImportError> {
    let mut draft = Draft::default();
    let mut fields = None;
    let mut words = None;
    for line in text.lines().map(str::trim) {
        if let Some(number) = line
            .strip_prefix("[S A")
            .and_then(|rest| rest.strip_suffix(']'))
        {
            draft.ccli.get_or_insert_with(|| number.to_owned());
            continue;
        }
        let Some((key, value)) = line.split_once('=') else {
            continue;
        };
        let value = value.trim().to_owned();
        match key.trim().to_lowercase().as_str() {
            "title" if draft.title.is_empty() => draft.title = value,
            "author" => {
                draft
                    .author
                    .get_or_insert_with(|| value.replace(" | ", ", ").replace('|', ", "));
            }
            "copyright" => {
                draft.copyright.get_or_insert(value);
            }
            "fields" => {
                fields.get_or_insert(value);
            }
            "words" => {
                words.get_or_insert(value);
            }
            _ => {}
        }
    }
    let (Some(fields), Some(words)) = (fields, words) else {
        return Err(ImportError::NotSongSelect);
    };
    let (fields, words) = (parts(&fields), parts(&words));
    if fields.len() != words.len() {
        return Err(ImportError::Mismatch);
    }
    draft.sections = fields
        .into_iter()
        .zip(words)
        .map(|(name, words)| {
            (
                name.trim().to_owned(),
                words
                    .split("/n")
                    .map(|line| line.trim_end().to_owned())
                    .collect(),
            )
        })
        .collect();
    Ok(draft)
}

/// A `.usr` list split on `/t`, without the empty pieces `SongSelect` leaves at its end.
fn parts(list: &str) -> Vec<&str> {
    let mut parts: Vec<&str> = list.split("/t").collect();
    while parts.last().is_some_and(|part| part.trim().is_empty()) {
        parts.pop();
    }
    parts
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    paths.insert(
        routes::SONGSELECT_IMPORT.into(),
        json!({ "post": {
            "operationId": "song_import",
            "summary": "Add a song from a SongSelect .txt or .usr file, a ChordPro song or an OpenLyrics song, or with preview read it and store nothing; one with the id of a song already there is refused",
            "x-scope": "library:write",
            "x-cli": "song import",
            "requestBody": { "required": true, "content": { "application/json": {
                "schema": generator.subschema_for::<SongImport>().to_value(),
            } } },
            "responses": {
                "200": { "description": "The song as stored", "content": { "application/json": {
                    "schema": generator.subschema_for::<Song>().to_value(),
                } } },
                "default": problems,
            },
        } }),
    );
}
