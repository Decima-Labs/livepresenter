//! A song as the library keeps it: its words in sections, the order they are sung in, and the
//! details the church's CCLI report names it by.

use std::borrow::Cow;
use std::collections::BTreeSet;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};

use crate::SlideText;
use crate::library::{Label, MediaId, SongId, SongSummary};
use crate::theme::ThemeId;

pub const SONGS_MAX: usize = 2000;
pub const SECTIONS_MAX: usize = 40;
pub const ARRANGEMENT_MAX: usize = 100;
pub const SECTION_ID_MAX_CHARS: usize = 24;
pub const CCLI_MAX: u32 = 99_999_999;
pub const CHORD_MAX_CHARS: usize = 16;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum SongError {
    #[error(
        "a section id is 1 to {SECTION_ID_MAX_CHARS} lowercase letters, digits and dashes, such as verse-1 or chorus"
    )]
    SectionId,
    #[error("a song has 1 to {SECTIONS_MAX} sections")]
    Sections,
    #[error("two sections of a song share an id")]
    SectionTwice,
    #[error("a section's words can't be empty")]
    EmptySection,
    #[error("an arrangement names at most {ARRANGEMENT_MAX} sections")]
    Arrangement,
    #[error("the arrangement names a section the song doesn't have")]
    UnknownSection,
    #[error("a CCLI song number is 1 to {CCLI_MAX}")]
    Ccli,
    #[error(
        "a section's chords hold its words line for line, each chord in square brackets of at most {CHORD_MAX_CHARS} characters"
    )]
    Chords,
}

impl SongError {
    /// The fixed messages, which quote nothing from the input they refused.
    pub fn rules() -> impl Iterator<Item = String> {
        [
            Self::SectionId,
            Self::Sections,
            Self::SectionTwice,
            Self::EmptySection,
            Self::Arrangement,
            Self::UnknownSection,
            Self::Ccli,
            Self::Chords,
        ]
        .iter()
        .map(ToString::to_string)
    }
}

/// A part of a song, such as verse-1, chorus or bridge.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct SectionId(String);

impl SectionId {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl TryFrom<String> for SectionId {
    type Error = SongError;

    fn try_from(id: String) -> Result<Self, SongError> {
        let mut chars = id.chars();
        let first = chars
            .next()
            .is_some_and(|c| c.is_ascii_lowercase() || c.is_ascii_digit());
        let rest = chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-');
        if first && rest && id.len() <= SECTION_ID_MAX_CHARS {
            Ok(Self(id))
        } else {
            Err(SongError::SectionId)
        }
    }
}

impl From<SectionId> for String {
    fn from(id: SectionId) -> Self {
        id.0
    }
}

impl JsonSchema for SectionId {
    fn schema_name() -> Cow<'static, str> {
        "SectionId".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "pattern": "^[a-z0-9][a-z0-9-]{0,23}$",
            "description": "A part of a song, such as verse-1, chorus or bridge",
        })
    }
}

/// One part of a song. A blank line in its words starts a new slide.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Section {
    pub id: SectionId,
    pub text: SlideText,
    /// The same words with each chord in square brackets before the syllable it falls on, as in
    /// `[G]Amazing [C]grace`, for the stage screen. Left out when the song has no chords.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub chords: Option<SlideText>,
}

impl Section {
    /// The section's slides: its words split at each blank line.
    pub fn slides(&self) -> impl Iterator<Item = &str> {
        self.text
            .as_str()
            .split("\n\n")
            .map(|chunk| chunk.trim_matches(['\n', ' ', '\t']))
            .filter(|chunk| !chunk.is_empty())
    }

    /// Each slide's words beside the same lines with their chords, or without them when the
    /// section has none or they don't split into the same slides.
    pub fn chorded_slides(&self) -> Vec<(&str, Option<&str>)> {
        let words: Vec<&str> = self.slides().collect();
        let chords: Vec<&str> = self.chords.as_ref().map_or_else(Vec::new, |chords| {
            chords
                .as_str()
                .split("\n\n")
                .map(|chunk| chunk.trim_matches(['\n', ' ', '\t']))
                .filter(|chunk| !chunk.is_empty())
                .collect()
        });
        if chords.len() == words.len() {
            words
                .into_iter()
                .zip(chords.into_iter().map(Some))
                .collect()
        } else {
            words.into_iter().map(|words| (words, None)).collect()
        }
    }

    /// True when the chords, taken out, leave the section's words line for line.
    #[must_use]
    pub fn chords_fit(&self) -> bool {
        let Some(chords) = &self.chords else {
            return true;
        };
        let words: Vec<&str> = self.text.as_str().split('\n').collect();
        let chorded: Vec<&str> = chords.as_str().split('\n').collect();
        words.len() == chorded.len()
            && words
                .iter()
                .zip(chorded)
                .all(|(words, line)| chord_words(line).is_some_and(|left| left == spaced(words)))
    }
}

/// A line's words with its `[chord]`s taken out, or `None` when a chord is empty, too long or
/// never closed.
fn chord_words(line: &str) -> Option<String> {
    let mut words = String::new();
    let mut rest = line;
    while let Some(open) = rest.find('[') {
        words.push_str(&rest[..open]);
        let after = &rest[open + 1..];
        let close = after.find(']')?;
        let chord = &after[..close];
        if chord.trim().is_empty() || chord.chars().count() > CHORD_MAX_CHARS || chord.contains('[')
        {
            return None;
        }
        rest = &after[close + 1..];
    }
    words.push_str(rest);
    Some(spaced(&words))
}

fn spaced(words: &str) -> String {
    words.split_whitespace().collect::<Vec<_>>().join(" ")
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields, try_from = "SongFields")]
pub struct Song {
    pub id: SongId,
    pub title: Label,
    /// The song's CCLI number, which the usage report names it by.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ccli: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub author: Option<Label>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub copyright: Option<Label>,
    /// The theme its words are shown in; the lyrics theme when left out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub theme: Option<ThemeId>,
    /// A picture from the media library shown behind the words; the theme's colour when left out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub background: Option<MediaId>,
    pub sections: Vec<Section>,
    /// The section ids in the order they are sung, repeats and all; the sections in their own
    /// order when left out.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub arrangement: Vec<SectionId>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(rename = "Song")]
pub(crate) struct SongFields {
    pub(crate) id: SongId,
    pub(crate) title: Label,
    #[serde(default)]
    pub(crate) ccli: Option<u32>,
    #[serde(default)]
    pub(crate) author: Option<Label>,
    #[serde(default)]
    pub(crate) copyright: Option<Label>,
    #[serde(default)]
    pub(crate) theme: Option<ThemeId>,
    #[serde(default)]
    pub(crate) background: Option<MediaId>,
    pub(crate) sections: Vec<Section>,
    #[serde(default)]
    pub(crate) arrangement: Vec<SectionId>,
}

impl TryFrom<SongFields> for Song {
    type Error = SongError;

    fn try_from(fields: SongFields) -> Result<Self, SongError> {
        if fields.ccli.is_some_and(|n| !(1..=CCLI_MAX).contains(&n)) {
            return Err(SongError::Ccli);
        }
        if !(1..=SECTIONS_MAX).contains(&fields.sections.len()) {
            return Err(SongError::Sections);
        }
        let mut ids = BTreeSet::new();
        for section in &fields.sections {
            if !ids.insert(&section.id) {
                return Err(SongError::SectionTwice);
            }
            if section.slides().next().is_none() {
                return Err(SongError::EmptySection);
            }
            if !section.chords_fit() {
                return Err(SongError::Chords);
            }
        }
        if fields.arrangement.len() > ARRANGEMENT_MAX {
            return Err(SongError::Arrangement);
        }
        if fields.arrangement.iter().any(|id| !ids.contains(id)) {
            return Err(SongError::UnknownSection);
        }
        Ok(Self {
            id: fields.id,
            title: fields.title,
            ccli: fields.ccli,
            author: fields.author,
            copyright: fields.copyright,
            theme: fields.theme,
            background: fields.background,
            sections: fields.sections,
            arrangement: fields.arrangement,
        })
    }
}

impl Song {
    #[must_use]
    pub fn summary(&self) -> SongSummary {
        SongSummary {
            id: self.id.clone(),
            title: self.title.clone(),
            ccli: self.ccli,
        }
    }

    /// The sections in the order they are sung.
    pub fn sung(&self) -> impl Iterator<Item = &Section> {
        let order: Vec<&Section> = if self.arrangement.is_empty() {
            self.sections.iter().collect()
        } else {
            self.arrangement
                .iter()
                .filter_map(|id| self.sections.iter().find(|section| &section.id == id))
                .collect()
        };
        order.into_iter()
    }
}

/// Says what's wrong with a song file without quoting it, as `theme::file_fault` does.
#[must_use]
pub fn file_fault(error: &serde_json::Error) -> String {
    let message = error.to_string();
    let message = message
        .rsplit_once(" at line ")
        .map_or(message.as_str(), |(head, _)| head);
    let fixed = [
        crate::library::LibraryError::Id.to_string(),
        crate::library::LabelError.to_string(),
        crate::SlideTextError::TooLong.to_string(),
        crate::SlideTextError::ControlCharacter.to_string(),
        "slide text holds an invisible character".to_owned(),
        "missing field `".to_owned(),
        "duplicate field `".to_owned(),
    ];
    let ours = SongError::rules()
        .chain(crate::theme::ThemeError::rules())
        .chain(fixed)
        .any(|rule| message.starts_with(&rule));
    match error.classify() {
        serde_json::error::Category::Data if ours => message.to_owned(),
        serde_json::error::Category::Data => {
            "a field or value isn't one a song can hold".to_owned()
        }
        serde_json::error::Category::Syntax | serde_json::error::Category::Eof => {
            "it isn't valid JSON".to_owned()
        }
        serde_json::error::Category::Io => "it couldn't be read".to_owned(),
    }
}
