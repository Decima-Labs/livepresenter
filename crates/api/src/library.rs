//! What the operator can put on the screens besides typed words: songs, Bible passages and
//! media. Each area owns its store and routes; this module is the contract between them, the
//! engine's live path and the operator app.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};

use crate::SlideText;
use crate::songs::SectionId;
use crate::theme::ThemeId;

pub const LIBRARY_ID_MAX_CHARS: usize = 64;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum LibraryError {
    #[error(
        "an id is 1 to {LIBRARY_ID_MAX_CHARS} lowercase letters, digits and dashes, starting with a letter or digit"
    )]
    Id,
    #[error("a chapter or verse number is 1 to 200")]
    Number,
    #[error("a passage's last verse can't come before its first")]
    VerseOrder,
    #[error(
        "a passage has at most {} parts, such as Romans 5:8; 6:23",
        Passage::MOST_PARTS
    )]
    PassageParts,
}

macro_rules! library_id {
    ($name:ident, $what:literal, $example:literal) => {
        #[doc = concat!("The id of ", $what, ", such as ", $example)]
        #[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
        #[serde(try_from = "String", into = "String")]
        pub struct $name(String);

        impl TryFrom<String> for $name {
            type Error = LibraryError;

            fn try_from(id: String) -> Result<Self, LibraryError> {
                if is_library_id(&id) {
                    Ok(Self(id))
                } else {
                    Err(LibraryError::Id)
                }
            }
        }

        impl std::fmt::Display for $name {
            fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
                f.write_str(&self.0)
            }
        }

        impl From<$name> for String {
            fn from(id: $name) -> Self {
                id.0
            }
        }

        impl JsonSchema for $name {
            fn schema_name() -> Cow<'static, str> {
                stringify!($name).into()
            }

            fn json_schema(_: &mut SchemaGenerator) -> Schema {
                json_schema!({
                    "type": "string",
                    "pattern": "^[a-z0-9][a-z0-9-]{0,63}$",
                    "description": concat!("The id of ", $what, ", such as ", $example),
                })
            }
        }
    };
}

library_id!(SongId, "a song in the library", "amazing-grace");
library_id!(PlaylistId, "a playlist", "sunday-0900");
library_id!(BibleId, "a Bible translation", "kjv");
library_id!(MediaId, "a video, image or presentation", "welcome-loop");
library_id!(MessageId, "a message shown over the screens", "child-page");
library_id!(TimerId, "a timer shown on the stage", "main");
library_id!(MacroId, "a macro", "sermon");
library_id!(LayoutId, "a layout", "welcome-card");
library_id!(StageLayoutId, "a stage layout", "worship-band");
library_id!(LookId, "a look", "band-out");
library_id!(ScreenId, "an audience screen", "lobby");

impl ScreenId {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}
library_id!(BackupId, "a backup of the library", "20261202-093000");
library_id!(
    MergeId,
    "a merge of songs that can be undone",
    "merge-0000000001"
);

fn is_library_id(id: &str) -> bool {
    let mut chars = id.chars();
    chars
        .next()
        .is_some_and(|c| c.is_ascii_lowercase() || c.is_ascii_digit())
        && chars.all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
        && id.len() <= LIBRARY_ID_MAX_CHARS
}

/// The 66 books of the Protestant canon, by their OSIS ids.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, JsonSchema)]
pub enum Book {
    Gen,
    Exod,
    Lev,
    Num,
    Deut,
    Josh,
    Judg,
    Ruth,
    #[serde(rename = "1Sam")]
    Sam1,
    #[serde(rename = "2Sam")]
    Sam2,
    #[serde(rename = "1Kgs")]
    Kgs1,
    #[serde(rename = "2Kgs")]
    Kgs2,
    #[serde(rename = "1Chr")]
    Chr1,
    #[serde(rename = "2Chr")]
    Chr2,
    Ezra,
    Neh,
    Esth,
    Job,
    Ps,
    Prov,
    Eccl,
    Song,
    Isa,
    Jer,
    Lam,
    Ezek,
    Dan,
    Hos,
    Joel,
    Amos,
    Obad,
    Jonah,
    Mic,
    Nah,
    Hab,
    Zeph,
    Hag,
    Zech,
    Mal,
    Matt,
    Mark,
    Luke,
    John,
    Acts,
    Rom,
    #[serde(rename = "1Cor")]
    Cor1,
    #[serde(rename = "2Cor")]
    Cor2,
    Gal,
    Eph,
    Phil,
    Col,
    #[serde(rename = "1Thess")]
    Thess1,
    #[serde(rename = "2Thess")]
    Thess2,
    #[serde(rename = "1Tim")]
    Tim1,
    #[serde(rename = "2Tim")]
    Tim2,
    Titus,
    Phlm,
    Heb,
    Jas,
    #[serde(rename = "1Pet")]
    Pet1,
    #[serde(rename = "2Pet")]
    Pet2,
    #[serde(rename = "1John")]
    John1,
    #[serde(rename = "2John")]
    John2,
    #[serde(rename = "3John")]
    John3,
    Jude,
    Rev,
}

pub const VERSE_NUMBER_MAX: u16 = 200;

/// A chapter or verse number: 1 to 200, which covers every chapter and verse in the canon.
#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct Number(u16);

impl Number {
    /// The first chapter or verse.
    pub const MIN: Self = Self(1);

    #[must_use]
    pub fn get(self) -> u16 {
        self.0
    }
}

impl TryFrom<u16> for Number {
    type Error = LibraryError;

    fn try_from(n: u16) -> Result<Self, LibraryError> {
        if (1..=VERSE_NUMBER_MAX).contains(&n) {
            Ok(Self(n))
        } else {
            Err(LibraryError::Number)
        }
    }
}

impl From<Number> for u16 {
    fn from(n: Number) -> Self {
        n.0
    }
}

impl JsonSchema for Number {
    fn schema_name() -> Cow<'static, str> {
        "Number".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({ "type": "integer", "minimum": 1, "maximum": VERSE_NUMBER_MAX })
    }
}

/// Verses of one book, such as John 3:16-18, John 3:16-4:2 or Romans 5:8; 6:23. Its first part is
/// `chapter` and `verses`, and `more` holds each part after it, one chapter each, in the order
/// they're read. A whole chapter leaves its verses out.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields, try_from = "PassageFields")]
pub struct Passage {
    pub book: Book,
    pub chapter: Number,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub verses: Option<Verses>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub more: Vec<PassagePart>,
}

/// Verses in one chapter, or the whole chapter when they're left out.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PassagePart {
    pub chapter: Number,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub verses: Option<Verses>,
}

impl Passage {
    /// The most parts a passage has, its first included.
    pub const MOST_PARTS: usize = 32;

    /// Each part in the order it's read, the first first.
    pub fn parts(&self) -> impl Iterator<Item = PassagePart> + '_ {
        std::iter::once(PassagePart {
            chapter: self.chapter,
            verses: self.verses,
        })
        .chain(self.more.iter().copied())
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Verses {
    pub first: Number,
    pub last: Number,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(rename = "Passage")]
struct PassageFields {
    book: Book,
    chapter: Number,
    #[serde(default)]
    verses: Option<Verses>,
    #[serde(default)]
    more: Vec<PassagePart>,
}

impl TryFrom<PassageFields> for Passage {
    type Error = LibraryError;

    fn try_from(fields: PassageFields) -> Result<Self, LibraryError> {
        if fields.more.len() >= Self::MOST_PARTS {
            return Err(LibraryError::PassageParts);
        }
        if std::iter::once(&fields.verses)
            .chain(fields.more.iter().map(|part| &part.verses))
            .flatten()
            .any(|v| v.last < v.first)
        {
            return Err(LibraryError::VerseOrder);
        }
        Ok(Self {
            book: fields.book,
            chapter: fields.chapter,
            verses: fields.verses,
            more: fields.more,
        })
    }
}

/// Something the operator can cue: it opens as one or more slides.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Cue {
    Song {
        song: SongId,
        /// The theme for this playlist item only, in place of the song's own.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        theme: Option<ThemeId>,
        /// The background for this playlist item only, in place of the song's own.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        background: Option<MediaId>,
        /// The song's named arrangement this item is sung in; the song's own order when left out
        /// or when the song has no arrangement of that name.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        arrangement: Option<Label>,
        /// How the screens go to this item's slides and between them, in place of each screen's
        /// own transition; left out, each screen's own.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        transition: Option<crate::screens::Transition>,
        /// A stored macro that runs as this item goes up from another, such as starting a timer.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        r#macro: Option<MacroId>,
        /// Seconds each slide holds before the next goes up on its own, on to the playlist's next
        /// item after the last and round to its first after its last, as an announcement loop runs.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        advance_s: Option<AdvanceSeconds>,
        /// A sound item the slides follow: it starts as the first slide goes up.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        track: Option<Box<BackingTrack>>,
    },
    Scripture {
        bible: BibleId,
        passage: Passage,
        /// At most this many verses on a slide; without it, as many as fit.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        verses_per_slide: Option<std::num::NonZeroU8>,
        /// The theme the slides are set in, and fitted to; bible-verse unless given.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        theme: Option<ThemeId>,
        /// A second translation of the same verses on each slide.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        parallel: Option<Parallel>,
        /// The picture or video behind every slide of the item.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        background: Option<MediaId>,
        /// How the screens go to this item's slides and between them, in place of each screen's
        /// own transition; left out, each screen's own.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        transition: Option<crate::screens::Transition>,
        /// A stored macro that runs as this item goes up from another, such as starting a timer.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        r#macro: Option<MacroId>,
        /// Seconds each slide holds before the next goes up on its own, on to the playlist's next
        /// item after the last and round to its first after its last, as an announcement loop runs.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        advance_s: Option<AdvanceSeconds>,
    },
    Media {
        media: MediaId,
        /// How the screens go to this item's slides and between them, in place of each screen's
        /// own transition; left out, each screen's own.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        transition: Option<crate::screens::Transition>,
        /// A stored macro that runs as this item goes up from another, such as starting a timer.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        r#macro: Option<MacroId>,
        /// Seconds each slide holds before the next goes up on its own, on to the playlist's next
        /// item after the last and round to its first after its last, as an announcement loop runs.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        advance_s: Option<AdvanceSeconds>,
        /// A video plays as soon as it goes up, rather than holding its first frame for Play.
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        play: bool,
        /// When a video put up from a playlist plays to its end, the playlist's next item goes up.
        #[serde(default, skip_serializing_if = "std::ops::Not::not")]
        then_next: bool,
    },
    /// A camera or capture card, shown live from the moment its slide is.
    Input {
        input: crate::inputs::InputId,
        /// How the screens go to this item's slides and between them, in place of each screen's
        /// own transition; left out, each screen's own.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        transition: Option<crate::screens::Transition>,
        /// A stored macro that runs as this item goes up from another, such as starting a timer.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        r#macro: Option<MacroId>,
        /// Seconds each slide holds before the next goes up on its own, on to the playlist's next
        /// item after the last and round to its first after its last, as an announcement loop runs.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        advance_s: Option<AdvanceSeconds>,
    },
    /// An item pulled from a Planning Center plan with nothing in the library to show; it keeps
    /// its place in the playlist and opens no slides until its song is added and the plan pulled again.
    Placeholder { title: Label },
    /// A heading that divides a playlist into parts, such as Worship or Message. It opens no
    /// slides, and Next and an advancing item step over it to the item after.
    Header {
        title: Label,
        /// The colour its row is marked with in the playlist.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        color: Option<crate::theme::Rgb>,
    },
    /// A stored timer as one slide that counts, such as a countdown before the service: it starts
    /// as the item goes up, unless it runs already, and its words follow it as it counts.
    Timer {
        timer: TimerId,
        /// A picture or video from the media library behind the countdown.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        background: Option<MediaId>,
        /// How the screens go to this item's slide, in place of each screen's own transition;
        /// left out, each screen's own.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        transition: Option<crate::screens::Transition>,
        /// A stored macro that runs as this item goes up from another, such as starting a timer.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        r#macro: Option<MacroId>,
    },
    /// A stored layout's pictures, shapes and text, such as an announcement, as one slide.
    Layout {
        layout: LayoutId,
        /// How the screens go to this item's slides and between them, in place of each screen's
        /// own transition; left out, each screen's own.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        transition: Option<crate::screens::Transition>,
        /// A stored macro that runs as this item goes up from another, such as starting a timer.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        r#macro: Option<MacroId>,
        /// Seconds each slide holds before the next goes up on its own, on to the playlist's next
        /// item after the last and round to its first after its last, as an announcement loop runs.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        advance_s: Option<AdvanceSeconds>,
    },
}

impl Cue {
    /// A song item sung in `arrangement`, with nothing else of its own.
    #[must_use]
    pub const fn song(song: SongId, arrangement: Option<Label>) -> Self {
        Self::Song {
            song,
            theme: None,
            background: None,
            arrangement,
            transition: None,
            r#macro: None,
            advance_s: None,
            track: None,
        }
    }

    /// How long each of this item's slides holds before the next goes up on its own, if it does.
    #[must_use]
    pub fn advance(&self) -> Option<AdvanceSeconds> {
        match self {
            Self::Song { advance_s, .. }
            | Self::Scripture { advance_s, .. }
            | Self::Media { advance_s, .. }
            | Self::Input { advance_s, .. }
            | Self::Layout { advance_s, .. } => *advance_s,
            Self::Placeholder { .. } | Self::Header { .. } | Self::Timer { .. } => None,
        }
    }

    /// The transition this item asks for in place of each screen's own, if any.
    #[must_use]
    pub fn transition(&self) -> Option<crate::screens::Transition> {
        match self {
            Self::Song { transition, .. }
            | Self::Scripture { transition, .. }
            | Self::Media { transition, .. }
            | Self::Input { transition, .. }
            | Self::Layout { transition, .. }
            | Self::Timer { transition, .. } => *transition,
            Self::Placeholder { .. } | Self::Header { .. } => None,
        }
    }

    /// The macro this item runs as it goes up from another, if any.
    #[must_use]
    pub fn cue_macro(&self) -> Option<&MacroId> {
        match self {
            Self::Song { r#macro, .. }
            | Self::Scripture { r#macro, .. }
            | Self::Media { r#macro, .. }
            | Self::Input { r#macro, .. }
            | Self::Layout { r#macro, .. }
            | Self::Timer { r#macro, .. } => r#macro.as_ref(),
            Self::Placeholder { .. } | Self::Header { .. } => None,
        }
    }

    /// Whether it is a header, which divides a playlist and is stepped over.
    #[must_use]
    pub const fn is_header(&self) -> bool {
        matches!(self, Self::Header { .. })
    }

    /// Whether the two are the same item, whatever transition, slide times, advance, way of
    /// playing or macro each asks for.
    #[must_use]
    pub fn same_item(&self, other: &Self) -> bool {
        self.bare() == other.bare()
    }

    /// The item without what [`Self::same_item`] looks past.
    #[must_use]
    pub fn bare(&self) -> Self {
        let mut cue = self.clone();
        match &mut cue {
            Self::Song { track, .. } => *track = None,
            Self::Media {
                play, then_next, ..
            } => (*play, *then_next) = (false, false),
            _ => {}
        }
        match &mut cue {
            Self::Song {
                transition,
                advance_s,
                ..
            }
            | Self::Scripture {
                transition,
                advance_s,
                ..
            }
            | Self::Media {
                transition,
                advance_s,
                ..
            }
            | Self::Input {
                transition,
                advance_s,
                ..
            }
            | Self::Layout {
                transition,
                advance_s,
                ..
            } => (*transition, *advance_s) = (None, None),
            Self::Timer { transition, .. } => *transition = None,
            Self::Placeholder { .. } | Self::Header { .. } => {}
        }
        match &mut cue {
            Self::Song { r#macro, .. }
            | Self::Scripture { r#macro, .. }
            | Self::Media { r#macro, .. }
            | Self::Input { r#macro, .. }
            | Self::Layout { r#macro, .. }
            | Self::Timer { r#macro, .. } => *r#macro = None,
            Self::Placeholder { .. } | Self::Header { .. } => {}
        }
        cue
    }

    /// Whether the two show the same song, passage or timer, or are the same item, whatever
    /// arrangement, translation, theme or background each asks for.
    #[must_use]
    pub fn same_subject(&self, other: &Self) -> bool {
        match (self, other) {
            (Self::Song { song, .. }, Self::Song { song: other, .. }) => song == other,
            (Self::Scripture { passage, .. }, Self::Scripture { passage: other, .. }) => {
                passage == other
            }
            (Self::Timer { timer, .. }, Self::Timer { timer: other, .. }) => timer == other,
            _ => self.same_item(other),
        }
    }
}

/// How long an announcement slide holds: 1 second to an hour.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u16", into = "u16")]
pub struct AdvanceSeconds(u16);

impl JsonSchema for AdvanceSeconds {
    fn schema_name() -> Cow<'static, str> {
        "AdvanceSeconds".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": 1,
            "maximum": 3600,
            "description": "Seconds each slide holds before the next goes up on its own",
        })
    }
}

impl AdvanceSeconds {
    #[must_use]
    pub fn duration(self) -> std::time::Duration {
        std::time::Duration::from_secs(u64::from(self.0))
    }
}

impl TryFrom<u16> for AdvanceSeconds {
    type Error = &'static str;

    fn try_from(seconds: u16) -> Result<Self, Self::Error> {
        if (1..=3600).contains(&seconds) {
            Ok(Self(seconds))
        } else {
            Err("a slide holds 1 to 3600 seconds before the next goes up")
        }
    }
}

impl From<AdvanceSeconds> for u16 {
    fn from(seconds: AdvanceSeconds) -> Self {
        seconds.0
    }
}

/// A backing track a song's slides follow, as a band's recording leads the congregation.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BackingTrack {
    /// The sound item, which starts as the song's first slide goes up.
    pub media: MediaId,
    /// When each slide after the first goes up, in milliseconds into the track, earliest first;
    /// slides past the last time wait for Next.
    #[schemars(length(max = 1000))]
    pub slides_ms: Vec<u32>,
}

/// A second translation shown with the first, and how the two share a slide.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Parallel {
    pub bible: BibleId,
    #[serde(default)]
    pub layout: ParallelLayout,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum ParallelLayout {
    /// The first translation on the left and the second on the right.
    #[default]
    SideBySide,
    /// The first translation above the second.
    Stacked,
}

/// One slide of a cue, as the audience screens show it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Slide {
    Text {
        text: SlideText,
        theme: ThemeId,
        /// A picture from the media library behind the words, over the theme's colour.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        background: Option<MediaId>,
        /// The same words with each chord in square brackets before the syllable it falls on,
        /// for the stage screen. Left out when the song has no chords.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        chords: Option<SlideText>,
        /// Words set in a column to the right of `text`'s, such as a second translation.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        beside: Option<SlideText>,
        /// The same words in a song's second language, for a theme that shows both.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        translation: Option<SlideText>,
        /// The song's copyright line, along the bottom of the slide, when its theme shows one here.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        copyright: Option<SlideText>,
        /// The slide's own boxes, drawn in place of its theme's.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        items: Option<crate::layouts::Items>,
        /// How the slide comes up, in place of its item's or the screens' transition.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        transition: Option<crate::screens::Transition>,
        /// The song slide's own notes, for the stage screen's Notes box and the remote.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        notes: Option<crate::screens::NoteText>,
    },
    /// A still page of media, such as one slide of an imported presentation.
    Page {
        media: MediaId,
        page: u32,
        /// The picture's file name, without its extension, for a page imported from a folder of
        /// pictures; a PDF or presentation page has none and is called by its number.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        title: Option<Label>,
        /// The speaker notes that came with the page, shown on the stage screen under it.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        notes: Option<crate::screens::NoteText>,
    },
    Video {
        media: MediaId,
    },
    Input {
        input: crate::inputs::InputId,
    },
    /// A stored layout shown as it is, with no slide words in its words box.
    Layout {
        layout: LayoutId,
    },
}

pub const LABEL_MAX_CHARS: usize = 200;

/// A one-line name shown to the operator, such as a song's title or a translation's name.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct Label(String);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error(
    "a name is 1 to {LABEL_MAX_CHARS} characters on one line, with no control or invisible characters"
)]
pub struct LabelError;

impl TryFrom<String> for Label {
    type Error = LabelError;

    fn try_from(label: String) -> Result<Self, LabelError> {
        let count = label.chars().count();
        let one_line = !label.contains(['\n', '\t']);
        if (1..=LABEL_MAX_CHARS).contains(&count)
            && one_line
            && crate::shows_something(&label)
            && SlideText::try_from(label.clone()).is_ok()
        {
            Ok(Self(label))
        } else {
            Err(LabelError)
        }
    }
}

impl Label {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl From<Label> for String {
    fn from(label: Label) -> Self {
        label.0
    }
}

impl JsonSchema for Label {
    fn schema_name() -> Cow<'static, str> {
        "Label".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "minLength": 1,
            "maxLength": LABEL_MAX_CHARS,
            "description": "A one-line name, with no control characters, bidi overrides or marks, zero-width spaces or other invisible characters",
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SongSummary {
    pub id: SongId,
    pub title: Label,
    /// The song's CCLI number, which the usage report names it by.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ccli: Option<u32>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SongList {
    pub songs: Vec<SongSummary>,
}

/// A service's running order.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Playlist {
    pub id: PlaylistId,
    pub name: Label,
    pub items: Vec<Cue>,
    /// The folder the Playlists shelf groups it under; left out, it stands on its own.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder: Option<Label>,
}

/// Where in a playlist the live item went up from, so Next past its last slide goes on to the
/// playlist's next item, and Back before its first to the one before.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlaylistPlace {
    pub playlist: PlaylistId,
    /// The item's position in the playlist, counting from 0.
    pub at: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlaylistList {
    pub playlists: Vec<Playlist>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BibleSummary {
    pub id: BibleId,
    pub name: Label,
    /// Who may copy it, such as "Public domain".
    pub license: Label,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BibleList {
    pub bibles: Vec<BibleSummary>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum MediaKind {
    Video,
    Image,
    Presentation,
    /// Sound alone, played as walk-in music.
    Audio,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MediaSummary {
    pub id: MediaId,
    pub name: Label,
    pub kind: MediaKind,
    /// How long a video or sound item runs, in milliseconds, when its file said.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_ms: Option<u64>,
    /// How loud a video or sound item plays; absent for pictures and presentations.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub volume: Option<Volume>,
    /// The folder the item sits in on the Media or Audio shelf; absent when it's in none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder: Option<Label>,
    /// How a picture or video fills a screen of another shape; absent for sound and presentations.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub scaling: Option<Scaling>,
    /// How a picture or video is turned on the screens; absent for sound and presentations.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rotation: Option<Rotation>,
    /// Whether a picture or video is mirrored left to right before it's turned; absent for sound
    /// and presentations.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub flip: Option<bool>,
    /// Where a video starts playing, in milliseconds from its start, when it skips some.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start_ms: Option<u64>,
    /// Where a video stops playing, in milliseconds from its start, when it stops early.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub end_ms: Option<u64>,
    /// Whether a video starts again when it ends, rather than stopping; absent for anything else.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub loops: Option<bool>,
    /// Whether a looping video dissolves from its last frame into its first; absent for anything
    /// else.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub soft_loop: Option<bool>,
    /// The slides of a .pptx deck, counted from 1, that came in without parts of their design, such
    /// as theme colours or tables. Only the import itself answers this; it isn't kept.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub lossy_slides: Vec<u32>,
}

/// How a picture or video fills a screen of another shape.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Scaling {
    /// All of it shows, with black at the sides or the top and bottom.
    #[default]
    Fit,
    /// It covers the screen, its edges cut off.
    Fill,
    /// It covers the screen, pulled out of shape.
    Stretch,
}

impl Scaling {
    #[must_use]
    pub fn is_fit(&self) -> bool {
        *self == Self::Fit
    }
}

/// How far a picture or video is turned clockwise on the screens.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Rotation {
    #[default]
    None,
    /// A quarter turn clockwise.
    Right,
    Half,
    /// A quarter turn anticlockwise.
    Left,
}

impl Rotation {
    #[must_use]
    pub fn is_none(&self) -> bool {
        *self == Self::None
    }

    /// Whether it stands the picture on its side, so its width and height swap.
    #[must_use]
    pub fn sideways(self) -> bool {
        matches!(self, Self::Right | Self::Left)
    }
}

/// A picture or video's settings, all set at once: how it fills the screen and is turned and,
/// for a video, the part of it that plays and whether it loops. A start or end left out plays from
/// the start or to the end, and a video left without `loops` stops at its end. `soft` dissolves
/// across the loop point and is ignored when the video doesn't loop.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MediaSettings {
    #[serde(default)]
    pub scaling: Scaling,
    /// Turns the picture or video on the screens, after any flip.
    #[serde(default, skip_serializing_if = "Rotation::is_none")]
    pub rotation: Rotation,
    /// Mirrors the picture or video left to right.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub flip: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub start_ms: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub end_ms: Option<u64>,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub loops: bool,
    /// Dissolves from the last frame into the first when the video loops.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub soft: bool,
}

/// The shortest part of a video that start and end can leave playing.
pub const MEDIA_PLAYS_MIN_MS: u64 = 500;

/// How loud a video or sound item plays, from 0 for silent to 100 for as it was recorded.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u8", into = "u8")]
pub struct Volume(u8);

pub const VOLUME_FULL: u8 = 100;

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("a volume is 0 to 100")]
pub struct VolumeError;

impl Volume {
    pub const FULL: Self = Self(VOLUME_FULL);

    #[must_use]
    pub fn is_full(&self) -> bool {
        *self == Self::FULL
    }

    /// What the sound is multiplied by. Squared, so each step sounds about as big as the last.
    #[must_use]
    pub fn gain(self) -> f32 {
        let share = f32::from(self.0) / f32::from(VOLUME_FULL);
        share * share
    }
}

impl Default for Volume {
    fn default() -> Self {
        Self::FULL
    }
}

impl TryFrom<u8> for Volume {
    type Error = VolumeError;

    fn try_from(volume: u8) -> Result<Self, VolumeError> {
        if volume > VOLUME_FULL {
            return Err(VolumeError);
        }
        Ok(Self(volume))
    }
}

impl From<Volume> for u8 {
    fn from(volume: Volume) -> Self {
        volume.0
    }
}

impl JsonSchema for Volume {
    fn schema_name() -> Cow<'static, str> {
        "Volume".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({ "type": "integer", "minimum": 0, "maximum": VOLUME_FULL })
    }
}

/// A video or sound item's new volume, which anything playing it takes at once.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MediaVolume {
    pub volume: Volume,
}

/// Gives a media item a new name; its id, and so every playlist, layout and macro that names it,
/// stays as it was.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MediaName {
    pub name: Label,
}

/// Puts another item's file in a media item's place and its file in the other's, each keeping its
/// own name, folder and volume; a turn or flip and a trimmed video's start and end go with its
/// file, so a new file comes in as it came. Swapping
/// the same two again puts both back, so a replace brings the new file in under its own id first
/// and can be taken back until that id is deleted.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MediaSwap {
    pub with: MediaId,
}

/// Puts a media item in a folder on its shelf, or takes it out of the one it's in when `folder`
/// is left out. A folder holds whatever is put in it and goes when its last item leaves.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MediaFolder {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub folder: Option<Label>,
}

/// The largest file the media library takes.
pub const MEDIA_FILE_MAX_BYTES: u64 = 4 << 30;
/// The largest PDF the media library takes; the whole file is read to draw it.
pub const MEDIA_PDF_MAX_BYTES: u64 = 256 << 20;
/// The most items the media library holds.
pub const MEDIA_ITEMS_MAX: usize = 1000;
/// The most pages one media item, such as a presentation, holds.
pub const MEDIA_PAGES_MAX: u32 = 1000;
/// The box a media thumbnail fits in, keeping its shape: twice the app's largest slide thumbnail,
/// so it stays sharp on a Retina screen.
pub const MEDIA_THUMBNAIL_WIDTH: u32 = 640;
pub const MEDIA_THUMBNAIL_HEIGHT: u32 = 360;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MediaImport {
    pub name: Label,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MediaList {
    pub media: Vec<MediaSummary>,
}

/// Where a playlist, song, layout or macro names a media item.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum MediaUse {
    /// A playlist's cue, counting from 0.
    Playlist { playlist: PlaylistId, at: u32 },
    /// The background behind a song's words.
    Song { song: SongId },
    /// A picture on one of a song's slides, counting its section's slides from 0.
    Slide {
        song: SongId,
        section: SectionId,
        slide: u16,
    },
    /// A picture a layout places, counting its items from 0.
    Layout { layout: LayoutId, item: u32 },
    /// A macro's step that shows it, counting from 0.
    Macro { r#macro: MacroId, step: u32 },
}

/// What a stored item is called, and everything that names it, such as "the playlist Sunday".
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct UsedBy {
    pub name: String,
    pub used_by: Vec<String>,
}

/// A media id the library doesn't hold, and everything that still names it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MissingMedia {
    pub media: MediaId,
    /// The kinds of file that can fill every place naming it: a background is never sound, and a
    /// backing track always is.
    pub kinds: Vec<MediaKind>,
    /// The kind it was while the library held it; absent when the library doesn't know.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub was: Option<MediaKind>,
    pub uses: Vec<MediaUse>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MissingMediaList {
    pub missing: Vec<MissingMedia>,
}

/// Points everything naming the missing `from` at `to`, an item the library holds.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MediaRelink {
    pub from: MediaId,
    pub to: MediaId,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MediaRelinked {
    pub from: MediaId,
    pub to: MediaId,
    /// What now names `to` in its place.
    pub uses: Vec<MediaUse>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SlideList {
    pub slides: Vec<Slide>,
    /// The places of the slides switched off in their song, counted from 0, which Next, Back and
    /// an advancing item step over.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub off: Vec<u32>,
}
