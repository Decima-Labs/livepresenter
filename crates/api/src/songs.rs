//! A song as the library keeps it: its words in sections, the order they are sung in, and the
//! details the church's CCLI report names it by.

use std::borrow::Cow;
use std::collections::BTreeSet;
use std::fmt::Write as _;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::SlideText;
use crate::dmx::SlideDmx;
use crate::layouts::Items;
use crate::library::{Label, MacroId, MediaId, SongId, SongSummary};
use crate::midi_send::{SLIDE_SENDS_MAX, SlideMidi};
use crate::screens::{NoteText, Transition};
use crate::theme::{Rgb, ThemeId};

pub const SONGS_MAX: usize = 10_000;
pub const SECTIONS_MAX: usize = 40;
pub const ARRANGEMENT_MAX: usize = 100;
pub const ARRANGEMENTS_MAX: usize = 20;
pub const SECTION_ID_MAX_CHARS: usize = 24;
pub const CCLI_MAX: u32 = 99_999_999;
pub const CHORD_MAX_CHARS: usize = 16;
pub const TRANSPOSE_MAX: i8 = 11;

/// The same everywhere for the same item, so what was read can be told from what is held now.
pub fn digest_of<T: Serialize>(item: &T) -> Result<String, serde_json::Error> {
    let text = serde_json::to_value(item)?.to_string();
    Ok(Sha256::digest(text.as_bytes())
        .iter()
        .fold(String::new(), |mut out, byte| {
            let _ = write!(out, "{byte:02x}");
            out
        }))
}

/// What replacing a song can ask for beside the new one.
#[derive(Debug, Clone, PartialEq, Eq, Default, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct SongReplace {
    pub was: Option<String>,
    #[serde(default)]
    pub anyway: bool,
}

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
    #[error(
        "a song has at most {ARRANGEMENTS_MAX} named arrangements, each named once and naming 1 to {ARRANGEMENT_MAX} sections"
    )]
    Arrangements,
    #[error("a CCLI song number is 1 to {CCLI_MAX}")]
    Ccli,
    #[error(
        "a section's chords hold its words line for line, each chord in square brackets of at most {CHORD_MAX_CHARS} characters"
    )]
    Chords,
    #[error("a song's chords move by -{TRANSPOSE_MAX} to {TRANSPOSE_MAX} semitones")]
    Transpose,
    #[error("a slide's own boxes name one of its section's slides, counted from 0, once")]
    Looks,
    #[error("a slide's own transition names one of its section's slides, counted from 0, once")]
    Transitions,
    #[error("a slide's own label names one of its section's slides, counted from 0, once")]
    Labels,
    #[error("a slide's notes name one of its section's slides, counted from 0, once")]
    Notes,
    #[error("a slide's macro names one of its section's slides, counted from 0, once")]
    Macros,
    #[error("a slide's MIDI send names one of its section's slides, counted from 0")]
    Midi,
    #[error("a slide's DMX send names one of its section's slides, counted from 0")]
    Dmx,
    #[error("a switched-off slide names one of its section's slides, counted from 0, once")]
    Off,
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
            Self::Arrangements,
            Self::Ccli,
            Self::Chords,
            Self::Transpose,
            Self::Looks,
            Self::Transitions,
            Self::Labels,
            Self::Notes,
            Self::Macros,
            Self::Midi,
            Self::Dmx,
            Self::Off,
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
    /// The same words in a second language, split at blank lines like `text`, so that its nth
    /// part goes with the nth slide. An empty part leaves its slide without one.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub translation: Option<SlideText>,
    /// The theme this section's slides are shown in, in place of the playlist item's or the
    /// song's; theirs when left out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub theme: Option<ThemeId>,
    /// How this section's slides come up when a slide has no transition of its own, in place of
    /// the playlist item's or the screens'; slides added to the section later take it too.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub transition: Option<Transition>,
    /// The colour of the group's label in the editor and on the operator's slides.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color: Option<Rgb>,
    /// Slides with boxes of their own, drawn in place of their theme's.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub looks: Vec<SlideLook>,
    /// Slides that come up with a transition of their own, in place of the playlist item's or
    /// the screens'.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub transitions: Vec<SlideTransition>,
    /// Slides with a label of their own, such as "Bridge ×2" or "Key change", shown on the
    /// operator's slide and never on a screen.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub labels: Vec<SlideLabel>,
    /// Slides with notes of their own, such as "Band drops out" or "Pastor prays", shown on the
    /// stage screen's Notes box and the remote while the slide is live, never to the audience.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub notes: Vec<SlideNote>,
    /// Slides that run a stored macro each time they go live, such as starting the sermon timer.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub macros: Vec<SlideMacro>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub midi: Vec<SlideMidi>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub dmx: Vec<SlideDmx>,
    /// Slides switched off, counted from 0: kept in the song, stepped over by Next, Back and an
    /// advancing item, and not put live from the app.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub off: Vec<u16>,
}

/// One slide's own label, for the operator.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SlideLabel {
    /// Which of its section's slides, counted from 0.
    pub slide: u16,
    pub label: Label,
}

/// One slide's notes, for the stage.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SlideNote {
    /// Which of its section's slides, counted from 0.
    pub slide: u16,
    pub note: NoteText,
}

/// The macro one slide runs as it goes live.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SlideMacro {
    /// Which of its section's slides, counted from 0.
    pub slide: u16,
    pub r#macro: MacroId,
}

/// One slide's own boxes of words, text, shapes and pictures.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SlideLook {
    /// Which of its section's slides, counted from 0.
    pub slide: u16,
    pub items: Items,
}

/// How one slide comes up, in place of the playlist item's or the screens' transition.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SlideTransition {
    /// Which of its section's slides, counted from 0.
    pub slide: u16,
    pub transition: Transition,
}

/// Whether each of `slides` is one of a section's `count` slides, named once.
fn once(mut slides: impl Iterator<Item = u16>, count: usize) -> bool {
    let mut seen = BTreeSet::new();
    slides.all(|slide| usize::from(slide) < count && seen.insert(slide))
}

impl Section {
    /// A section of words and their chords alone, with nothing of its own besides.
    #[must_use]
    pub fn plain(id: SectionId, text: SlideText, chords: Option<SlideText>) -> Self {
        Self {
            id,
            text,
            chords,
            translation: None,
            theme: None,
            transition: None,
            color: None,
            looks: Vec::new(),
            transitions: Vec::new(),
            labels: Vec::new(),
            notes: Vec::new(),
            macros: Vec::new(),
            midi: Vec::new(),
            dmx: Vec::new(),
            off: Vec::new(),
        }
    }

    /// How the section's `slide`th slide comes up: its own transition, else the section's.
    #[must_use]
    pub fn slide_transition(&self, slide: usize) -> Option<Transition> {
        self.transitions
            .iter()
            .find(|own| usize::from(own.slide) == slide)
            .map(|own| own.transition)
            .or(self.transition)
    }

    /// A section from before sections had a transition of their own, whose every slide was given
    /// the same one, keeps it as the section's, so slides added to it later take it too. A lone
    /// slide's own transition stays its own, since nothing says it was meant for the group.
    fn fold_transitions(&mut self) {
        let count = self.slides().count();
        let Some(first) = self.transitions.first().map(|own| own.transition) else {
            return;
        };
        if self.transition.is_none()
            && count > 1
            && self.transitions.len() == count
            && self.transitions.iter().all(|own| own.transition == first)
        {
            self.transition = Some(first);
            self.transitions.clear();
        }
    }

    /// The notes on the section's `slide`th slide, when it has some.
    #[must_use]
    pub fn note(&self, slide: usize) -> Option<&NoteText> {
        self.notes
            .iter()
            .find(|own| usize::from(own.slide) == slide)
            .map(|own| &own.note)
    }

    /// The macro the section's `slide`th slide runs as it goes live, when it has one.
    #[must_use]
    pub fn slide_macro(&self, slide: usize) -> Option<&MacroId> {
        self.macros
            .iter()
            .find(|own| usize::from(own.slide) == slide)
            .map(|own| &own.r#macro)
    }

    pub fn slide_midi(&self, slide: usize) -> impl Iterator<Item = &SlideMidi> {
        self.midi
            .iter()
            .filter(move |own| usize::from(own.slide) == slide)
    }

    pub fn slide_dmx(&self, slide: usize) -> impl Iterator<Item = &SlideDmx> {
        self.dmx
            .iter()
            .filter(move |own| usize::from(own.slide) == slide)
    }

    fn fault(&self) -> Option<SongError> {
        let count = self.slides().count();
        let checks = [
            (
                once(self.looks.iter().map(|own| own.slide), count),
                SongError::Looks,
            ),
            (
                once(self.transitions.iter().map(|own| own.slide), count),
                SongError::Transitions,
            ),
            (
                once(self.labels.iter().map(|own| own.slide), count),
                SongError::Labels,
            ),
            (
                once(self.notes.iter().map(|own| own.slide), count),
                SongError::Notes,
            ),
            (
                once(self.macros.iter().map(|own| own.slide), count),
                SongError::Macros,
            ),
            (
                self.midi.len() <= count.saturating_mul(SLIDE_SENDS_MAX)
                    && self
                        .midi
                        .iter()
                        .all(|own| usize::from(own.slide) < count && own.send.fault().is_none()),
                SongError::Midi,
            ),
            (
                self.dmx.iter().all(|own| {
                    usize::from(own.slide) < count
                        && (own.look.is_some() || crate::dmx::channels_ok(&own.channels))
                }),
                SongError::Dmx,
            ),
            (once(self.off.iter().copied(), count), SongError::Off),
        ];
        checks
            .into_iter()
            .find(|(fine, _)| !fine)
            .map(|(_, error)| error)
    }

    /// Whether the section's `slide`th slide is switched off.
    #[must_use]
    pub fn is_off(&self, slide: usize) -> bool {
        self.off.iter().any(|off| usize::from(*off) == slide)
    }

    /// The boxes of the section's `slide`th slide, when it has its own.
    #[must_use]
    pub fn look(&self, slide: usize) -> Option<&Items> {
        self.looks
            .iter()
            .find(|look| usize::from(look.slide) == slide)
            .map(|look| &look.items)
    }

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

    /// Each slide's words in the second language, if it has them.
    #[must_use]
    pub fn translated_slides(&self) -> Vec<Option<&str>> {
        let mut parts = self.translation.as_ref().map(|translation| {
            translation
                .as_str()
                .split("\n\n")
                .map(|chunk| chunk.trim_matches(['\n', ' ', '\t']))
        });
        self.slides()
            .map(|_| {
                parts
                    .as_mut()
                    .and_then(Iterator::next)
                    .filter(|part| !part.is_empty())
            })
            .collect()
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

/// A chorded line with each chord's root and bass moved by `steps` semitones. A sharp stays a
/// sharp and a flat a flat; a chord that doesn't start with a note, such as N.C., is left as it is.
#[must_use]
pub fn transposed(line: &str, steps: i8) -> String {
    if steps == 0 {
        return line.to_owned();
    }
    let mut out = String::with_capacity(line.len() + 8);
    let mut rest = line;
    while let Some(open) = rest.find('[') {
        let after = &rest[open + 1..];
        let Some(close) = after.find(']') else {
            break;
        };
        out.push_str(&rest[..=open]);
        let chord = &after[..close];
        match chord.split_once('/') {
            Some((head, bass)) => {
                let head = moved(head, steps, None);
                let key = bass_names(&head, &moved(bass, steps, None));
                out.push_str(&head);
                out.push('/');
                out.push_str(&moved(bass, steps, Some(key)));
            }
            None => out.push_str(&moved(chord, steps, None)),
        }
        out.push(']');
        rest = &after[close + 1..];
    }
    out.push_str(rest);
    out
}

const SHARPS: [&str; 12] = [
    "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#", "A", "A#", "B",
];
const FLATS: [&str; 12] = [
    "C", "Db", "D", "Eb", "E", "F", "Gb", "G", "Ab", "A", "Bb", "B",
];

/// The names a slash chord's bass is spelled from: its root's sharps or flats, or for a root with
/// neither, flats when the bass is a minor second, third, sixth or seventh above it, as the Bb of
/// C/Bb and the Eb of Cm/Eb are.
fn bass_names(root: &str, bass: &str) -> &'static [&'static str; 12] {
    let up = pitch(root).zip(pitch(bass));
    let up = up.map(|(root, bass)| (bass - root).rem_euclid(12));
    match root.get(1..2) {
        Some("#") => &SHARPS,
        Some("b") => &FLATS,
        _ if root.starts_with('F') || matches!(up, Some(1 | 3 | 8 | 10)) => &FLATS,
        _ => &SHARPS,
    }
}

/// The semitones from C up to the note a chord starts with.
fn pitch(chord: &str) -> Option<i16> {
    let note = chord.get(..1).filter(|note| *note != " ")?;
    let base = i16::try_from("C D EF G A B".find(note)?).ok()?;
    Some(match chord.get(1..2) {
        Some("#") => base + 1,
        Some("b") => base - 1,
        _ => base,
    })
}

/// One note name and what follows it, with the note moved and spelled in `key` when given, as a
/// slash chord's bass is spelled in its root's key.
fn moved(chord: &str, steps: i8, key: Option<&[&str; 12]>) -> String {
    // Chord charts spell major and minor keys this way when the written note had no sharp or flat.
    const MAJOR: [&str; 12] = [
        "C", "Db", "D", "Eb", "E", "F", "F#", "G", "Ab", "A", "Bb", "B",
    ];
    const MINOR: [&str; 12] = [
        "C", "C#", "D", "Eb", "E", "F", "F#", "G", "G#", "A", "Bb", "B",
    ];
    let Some(pitch) = pitch(chord) else {
        return chord.to_owned();
    };
    let after = chord.get(1..).unwrap_or_default();
    let (names, tail) = if let Some(tail) = after.strip_prefix('#') {
        (&SHARPS, tail)
    } else if let Some(tail) = after.strip_prefix('b') {
        (&FLATS, tail)
    } else if after.starts_with('m') && !after.starts_with("maj") {
        (&MINOR, after)
    } else {
        (&MAJOR, after)
    };
    let names = key.unwrap_or(names);
    let note = usize::try_from((pitch + i16::from(steps)).rem_euclid(12)).unwrap_or(0);
    format!("{}{tail}", names.get(note).copied().unwrap_or_default())
}

fn spaced(words: &str) -> String {
    words.split_whitespace().collect::<Vec<_>>().join(" ")
}

/// Another order the song can be sung in, such as V1 C V2 C B C, which a playlist item picks by name.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct NamedArrangement {
    pub name: Label,
    /// The section ids in the order they are sung, repeats and all.
    pub order: Vec<SectionId>,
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
    /// Notes for whoever runs the song, never shown on a screen.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notes: Option<SlideText>,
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
    /// Other orders it can be sung in, each picked by its name on a playlist item.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub arrangements: Vec<NamedArrangement>,
    /// Semitones every chord moves by on the stage screen, keeping the chords as written; 0 when
    /// left out.
    #[serde(default, skip_serializing_if = "is_zero")]
    #[schemars(range(min = -11, max = 11))]
    pub transpose: i8,
    /// Set when the singer is never to move this song's slides, such as for a song sung too
    /// freely to follow; the singer follows it when left out.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub unfollowed: bool,
}

#[allow(clippy::trivially_copy_pass_by_ref)]
fn is_zero(steps: &i8) -> bool {
    *steps == 0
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
    pub(crate) notes: Option<SlideText>,
    #[serde(default)]
    pub(crate) theme: Option<ThemeId>,
    #[serde(default)]
    pub(crate) background: Option<MediaId>,
    pub(crate) sections: Vec<Section>,
    #[serde(default)]
    pub(crate) arrangement: Vec<SectionId>,
    #[serde(default)]
    pub(crate) arrangements: Vec<NamedArrangement>,
    #[serde(default)]
    #[schemars(range(min = -11, max = 11))]
    pub(crate) transpose: i8,
    #[serde(default)]
    pub(crate) unfollowed: bool,
}

impl TryFrom<SongFields> for Song {
    type Error = SongError;

    fn try_from(mut fields: SongFields) -> Result<Self, SongError> {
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
            if let Some(error) = section.fault() {
                return Err(error);
            }
        }
        if !(-TRANSPOSE_MAX..=TRANSPOSE_MAX).contains(&fields.transpose) {
            return Err(SongError::Transpose);
        }
        if fields.arrangement.len() > ARRANGEMENT_MAX {
            return Err(SongError::Arrangement);
        }
        if fields.arrangement.iter().any(|id| !ids.contains(id)) {
            return Err(SongError::UnknownSection);
        }
        let mut names = BTreeSet::new();
        if fields.arrangements.len() > ARRANGEMENTS_MAX
            || fields.arrangements.iter().any(|named| {
                !names.insert(named.name.as_str().to_lowercase())
                    || !(1..=ARRANGEMENT_MAX).contains(&named.order.len())
            })
        {
            return Err(SongError::Arrangements);
        }
        if fields
            .arrangements
            .iter()
            .flat_map(|named| &named.order)
            .any(|id| !ids.contains(id))
        {
            return Err(SongError::UnknownSection);
        }
        fields
            .sections
            .iter_mut()
            .for_each(Section::fold_transitions);
        Ok(Self {
            id: fields.id,
            title: fields.title,
            ccli: fields.ccli,
            author: fields.author,
            copyright: fields.copyright,
            notes: fields.notes,
            theme: fields.theme,
            background: fields.background,
            sections: fields.sections,
            arrangement: fields.arrangement,
            arrangements: fields.arrangements,
            transpose: fields.transpose,
            unfollowed: fields.unfollowed,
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
        self.sung_in(None)
    }

    /// The sections in the order of the named arrangement, or the song's own order when it has
    /// none of that name, so an item naming one since deleted still shows the song.
    pub fn sung_in(&self, name: Option<&Label>) -> impl Iterator<Item = &Section> {
        let order = name
            .and_then(|name| self.arrangements.iter().find(|named| &named.name == name))
            .map_or(&self.arrangement, |named| &named.order);
        let order: Vec<&Section> = if order.is_empty() {
            self.sections.iter().collect()
        } else {
            order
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
