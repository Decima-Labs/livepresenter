//! Reads a `ProPresenter` 7 presentation, the protobuf `.pro` file, for its words, the order
//! they are sung in, its notes, its group colours and each slide's look, with the pictures and
//! video a bring finds. Everything else is left behind and named in the left-out report.
//! Field numbers follow the MIT-licensed schema at github.com/greyshirtguy/ProPresenter7-Proto.
//!
//! The reader walks only the fields that lead to words, checks every length against what is
//! left of the file, and refuses with one of `ProError`'s fixed messages, so nothing from a
//! hostile file is echoed back.

use std::collections::{HashMap, HashSet};
use std::iter::Peekable;
use std::path::Path;

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::layouts::{Content, Fit, Frame, Item, Items, LAYOUT_ITEMS_MAX, Opacity, ShapeKind};
use crate::library::{Label, MediaId, SongId};
use crate::screens::{NoteText, TRANSITION_MAX_MS};
use crate::songs::{
    ARRANGEMENT_MAX, NamedArrangement, SECTIONS_MAX, SectionId, SlideLabel, SlideLook, SlideNote,
    SlideTransition, Song,
};
use crate::songselect::{Draft, ImportError};
use crate::theme::{CANVAS_HEIGHT, CANVAS_WIDTH, FONT_SIZE_MAX, FONT_SIZE_MIN, Rgb};
use crate::{LIBRARY_BODY_MAX_BYTES, SLIDE_TEXT_MAX_CHARS, SlideText, routes};

#[cfg(feature = "bring")]
pub mod bring;
mod charset;
mod design;
mod moves;
pub mod playlists;
mod pro6;
mod stages;
mod themes;
#[cfg(feature = "bring")]
mod workspace;

pub use stages::{
    StageRead, read_document as read_stage_document, read_layout as read_stage_layout,
};
pub use themes::{ThemeRead, read as read_theme};

/// A song's `.pro` is tens of kilobytes; this leaves room for embedded album art.
pub const PRO_FILE_MAX_BYTES: usize = 4 * 1024 * 1024;
const CUES_MAX: usize = 1000;
const GROUPS_MAX: usize = 200;
const ARRANGEMENTS_MAX: usize = 100;
const BOXES_MAX: usize = 1000;
const ID_MAX_BYTES: usize = 64;
const RTF_DEPTH_MAX: usize = 64;
const RTF_WORD_MAX: usize = 32;

/// What to keep a `ProPresenter` file under, sent as the query of an import.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ProImport {
    /// The id to keep it under; made from its title when left out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<SongId>,
    /// The title to give it when the file names none, as a `ProPresenter` 6 file often doesn't.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum ProError {
    #[error("a ProPresenter file is at most {PRO_FILE_MAX_BYTES} bytes")]
    TooBig,
    #[error("it is a ProPresenter 6 file, but it is damaged")]
    Pro6,
    #[error("it isn't a ProPresenter 7 presentation, or it is damaged")]
    Malformed,
    #[error(
        "it holds more than {CUES_MAX} slides, {GROUPS_MAX} groups, {ARRANGEMENTS_MAX} arrangements or {BOXES_MAX} text boxes"
    )]
    TooMany,
    #[error("it holds more than {} playlists", crate::playlists::PLAYLISTS_MAX)]
    Playlists,
    #[error("a slide's text is nested deeper than {RTF_DEPTH_MAX} levels")]
    Nested,
    #[error("its arrangement names a group the file doesn't hold")]
    Arrangement,
    #[error("it has no title; give it one in ProPresenter")]
    NoTitle,
    #[error("it holds no slides with words")]
    NoWords,
    #[error(
        "with every slide's look, it is larger than a song can be ({LIBRARY_BODY_MAX_BYTES} bytes)"
    )]
    Looks,
    #[error("{0}")]
    Song(ImportError),
}

impl From<ImportError> for ProError {
    fn from(error: ImportError) -> Self {
        match error {
            ImportError::NotSongSelect => Self::NoWords,
            error => Self::Song(error),
        }
    }
}

/// A song read from a `.pro` file, with a line for each kind of thing in the file it left out.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProRead {
    pub song: Song,
    pub left_out: Vec<String>,
    /// The file's id for each arrangement the song keeps by name, so a `ProPresenter` playlist
    /// item naming one by id sings it.
    pub arrangements: Vec<(String, Label)>,
}

const NAMES_SHOWN: usize = 5;
const NAME_SHOWN_CHARS: usize = 40;

/// Reads a `ProPresenter` 7 `.pro` file into a song: each group becomes a section, in the
/// order of the presentation's chosen arrangement, or of its groups when it has none, and each
/// named arrangement becomes one of the song's named arrangements.
///
/// # Errors
/// The file isn't one, is too big or too deeply nested, or what it holds breaks a rule every
/// song keeps.
pub fn parse(bytes: &[u8], id: Option<SongId>) -> Result<Song, ProError> {
    read(bytes, id).map(|read| read.song)
}

/// Reads a `.pro` file as `parse` does, and says what it left behind.
///
/// # Errors
/// As `parse`.
pub fn read(bytes: &[u8], id: Option<SongId>) -> Result<ProRead, ProError> {
    read_with(bytes, &ProImport { id, title: None })
}

/// Reads a `ProPresenter` 7 `.pro` or a `ProPresenter` 6 `.pro6` as `read` does, titled by
/// `about.title` when the file names no title of its own.
///
/// # Errors
/// As `parse`.
pub fn read_with(bytes: &[u8], about: &ProImport) -> Result<ProRead, ProError> {
    read_finding(bytes, about, &mut |_| None)
}

/// Reads as `read_with` does, with each picture and video `find` knows by the path the file saves.
fn read_finding(
    bytes: &[u8],
    about: &ProImport,
    find: &mut dyn FnMut(&Path) -> Option<MediaId>,
) -> Result<ProRead, ProError> {
    if bytes.len() > PRO_FILE_MAX_BYTES {
        return Err(ProError::TooBig);
    }
    let mut file = Presentation::tidy(if bytes.trim_ascii_start().starts_with(b"<") {
        pro6::presentation(bytes)?
    } else {
        Presentation::read(bytes)?
    })?;
    let media = file.looks.values_mut().flat_map(|look| &mut look.media);
    for media in media.filter(|media| media.is_seen()) {
        media.id = find(&media.path);
    }
    let chosen = file
        .selected
        .as_ref()
        .and_then(|chosen| {
            file.arrangements
                .iter()
                .find(|arrangement| &arrangement.id == chosen)
        })
        .filter(|arrangement| !arrangement.groups.is_empty());
    let order: Vec<&Group> = match chosen {
        Some(arrangement) => arrangement
            .groups
            .iter()
            .map(|id| file.groups.iter().find(|group| &group.id == id))
            .collect::<Option<_>>()
            .ok_or(ProError::Arrangement)?,
        None => file.groups.iter().collect(),
    };
    let titles = [&file.ccli.title, &Some(file.name.clone()), &about.title];
    let mut titles = titles.into_iter().flatten();
    let title = titles.find(|title| !title.trim().is_empty());
    let title = title.cloned().ok_or(ProError::NoTitle)?;
    let year = file
        .ccli
        .year
        .filter(|&year| year != 0)
        .map(|year| year.to_string());
    let (kept, brought) = named(&file, &order);
    let mut words: Vec<String> = Vec::new();
    let sections = if order.is_empty() {
        file.cues
            .iter()
            .map(|(_, words)| (String::new(), vec![words.clone()]))
            .collect()
    } else {
        let cues = words_by_cue(&file);
        let mut sections = Vec::new();
        for group in &kept {
            let text = group_words(group, &cues)?;
            words.push(text.clone());
            sections.push((group.name.clone(), vec![text]));
        }
        sections
    };
    let draft = Draft {
        title,
        ccli: file
            .ccli
            .number
            .filter(|&number| number != 0)
            .map(|number| number.to_string()),
        author: file.ccli.author.as_deref().map(one_line),
        copyright: Some(format!(
            "{} {}",
            year.unwrap_or_default(),
            one_line(file.ccli.publisher.as_deref().unwrap_or_default())
        )),
        sections,
        off: slides_off(&file, &kept),
        ..Draft::default()
    };
    let mut song = draft.into_song(about.id.clone())?;
    let behind = backdrops(&file, &kept);
    song.background = behind.song.cloned();
    let (arrangements, placed) = if order.is_empty() {
        (Vec::new(), HashSet::new())
    } else {
        let placed = dress(&mut song, &file, &kept, &words, &behind);
        (arrange(&mut song, &kept, &words, &order, brought), placed)
    };
    let (notes, notes_cut) = notes(&file, &placed);
    song.notes = notes;
    // A larger song could never be sent back edited, or after a delete.
    if serde_json::to_vec(&song).is_ok_and(|song| song.len() > LIBRARY_BODY_MAX_BYTES) {
        return Err(ProError::Looks);
    }
    let left_out = left_out(
        &file,
        &song,
        chosen.map(|arrangement| arrangement.id.as_str()),
        &arrangements,
        &kept,
        notes_cut,
    );
    Ok(ProRead {
        song,
        left_out,
        arrangements,
    })
}

/// The pictures and video behind a song's slides.
struct Backdrops<'a> {
    /// Behind the whole song.
    song: Option<&'a MediaId>,
    /// Each cue's own picture, where it isn't the song's, by the cue's id.
    own: HashMap<&'a str, &'a MediaId>,
}

/// What `ProPresenter` leaves behind each slide with words, played in the order `kept` is sung:
/// what its cue puts up, or else what the last one did. The song's is its first video, or else
/// its first picture, of those up before any slide with neither a picture nor a colour of its
/// own, which would show it too early. Any other video stays out, since only a song's background
/// can be one.
fn backdrops<'a>(file: &'a Presentation, kept: &[&'a Group]) -> Backdrops<'a> {
    let on = file.switched_on();
    let words = words_by_cue(file);
    let mut last = None;
    let mut shown = Vec::new();
    for cue in file.played(kept.iter().copied()) {
        if !on(cue) {
            continue;
        }
        let look = file.looks.get(cue);
        let media = look.map_or(&[][..], |look| &look.media);
        let behind = |media: &&design::Media| {
            matches!(media.place, design::Place::Behind) && media.is_seen()
        };
        last = media.iter().rfind(behind).or(last);
        if words.get(cue).is_some_and(|words| !words.is_empty()) {
            let up = last.and_then(|media| Some((media.id.as_ref()?, media.is_video())));
            let covered = look.is_some_and(|look| look.has_words && look.background.is_some());
            shown.push((cue, up, covered));
        }
    }
    let early = shown
        .iter()
        .filter(|(_, up, covered)| up.is_some() || !covered);
    let mut early = early.map_while(|(_, up, _)| *up);
    let first = early.clone().next();
    let song = early.find(|(_, video)| *video).or(first);
    let song = song.map(|(id, _)| id);
    let own = shown.into_iter().filter_map(|(cue, up, _)| {
        let (id, video) = up?;
        (!video && Some(id) != song).then_some((cue, id))
    });
    Backdrops {
        song,
        own: own.collect(),
    }
}

/// Every picture and video a song shows.
fn media_in(song: &Song) -> HashSet<&MediaId> {
    let looks = song.sections.iter().flat_map(|section| &section.looks);
    let items = looks.flat_map(|look| look.items.items());
    let pictures = items.filter_map(|item| match &item.content {
        Content::Media { media, .. } => Some(media),
        _ => None,
    });
    pictures.chain(&song.background).collect()
}

/// Lays `song` out in the sung orders: its own from `order` and a named one for each of
/// `brought`, returning the file's id and name for each named one it keeps. The song made one
/// section per group with words, in `kept`'s order, merging only groups of the same name and
/// words, so the nth group with words is the nth id.
fn arrange(
    song: &mut Song,
    kept: &[&Group],
    words: &[String],
    order: &[&Group],
    brought: Brought<'_>,
) -> Vec<(String, Label)> {
    let mut ids = if song.arrangement.is_empty() {
        song.sections.iter().map(|s| s.id.clone()).collect()
    } else {
        std::mem::take(&mut song.arrangement)
    }
    .into_iter();
    let section_of: HashMap<&str, SectionId> = kept
        .iter()
        .zip(words)
        .filter(|(_, text)| !text.trim().is_empty())
        .filter_map(|(group, _)| Some((group.id.as_str(), ids.next()?)))
        .collect();
    let ids_of = |groups: &[&Group]| -> Vec<SectionId> {
        groups
            .iter()
            .filter_map(|group| section_of.get(group.id.as_str()).cloned())
            .collect()
    };
    let own = ids_of(order);
    let all: Vec<SectionId> = song.sections.iter().map(|s| s.id.clone()).collect();
    song.arrangement = if own == all { Vec::new() } else { own };
    let mut kept_names = Vec::new();
    for (arrangement, name, groups) in brought {
        let order = ids_of(&groups);
        if !order.is_empty() {
            kept_names.push((arrangement.id.clone(), name.clone()));
            song.arrangements.push(NamedArrangement { name, order });
        }
    }
    kept_names
}

/// Each group the song keeps, once, `order`'s first, and the arrangements it keeps by name, in
/// the file's order, each with its groups. One whose name is blank, unfit for a name or used
/// already, or that names a group the file lacks, stays behind, as does any past what a song
/// keeps. Groups only these sing are kept while a song has room for them.
fn named<'a>(file: &'a Presentation, order: &[&'a Group]) -> (Vec<&'a Group>, Brought<'a>) {
    let cues = words_by_cue(file);
    let sung = |group: &&&Group| {
        let mut words = group.cues.iter().filter_map(|cue| cues.get(cue.as_str()));
        words.any(|words| !words.is_empty())
    };
    let mut kept: Vec<&Group> = Vec::new();
    for group in order {
        if !kept.iter().any(|seen| seen.id == group.id) {
            kept.push(group);
        }
    }
    let mut brought = Vec::new();
    let mut names = HashSet::new();
    for arrangement in file.arrangements.iter().filter(|_| !order.is_empty()) {
        if brought.len() >= crate::songs::ARRANGEMENTS_MAX {
            break;
        }
        let Ok(name) = Label::try_from(arrangement.name.trim().to_owned()) else {
            continue;
        };
        let Some(groups) = arrangement
            .groups
            .iter()
            .map(|id| file.groups.iter().find(|group| &group.id == id))
            .collect::<Option<Vec<&Group>>>()
        else {
            continue;
        };
        let mut new: Vec<&Group> = Vec::new();
        for group in &groups {
            if !kept.iter().chain(&new).any(|seen| seen.id == group.id) {
                new.push(group);
            }
        }
        if groups.is_empty()
            || kept.iter().chain(&new).filter(sung).count() > SECTIONS_MAX
            || !names.insert(name.as_str().to_lowercase())
        {
            continue;
        }
        kept.extend(new);
        brought.push((arrangement, name, groups));
    }
    (kept, brought)
}

type Brought<'a> = Vec<(&'a Arrangement, Label, Vec<&'a Group>)>;

/// What the song doesn't carry over: the look always, then whatever the file holds that the
/// song's arrangements pass by.
fn left_out(
    file: &Presentation,
    song: &Song,
    chosen: Option<&str>,
    brought: &[(String, Label)],
    kept: &[&Group],
    notes_cut: bool,
) -> Vec<String> {
    let mut lines = if file.designed {
        designs_left(file, &media_in(song))
    } else {
        vec!["the slides' design: fonts, colours, backgrounds and layout".to_owned()]
    };
    let others: Vec<&str> = file
        .arrangements
        .iter()
        .filter(|arrangement| {
            Some(arrangement.id.as_str()) != chosen
                && !brought.iter().any(|(id, _)| id == &arrangement.id)
        })
        .map(|arrangement| arrangement.name.as_str())
        .collect();
    if !others.is_empty() {
        lines.push(counted(
            others.len(),
            "arrangement",
            " it couldn't bring in",
            &others,
        ));
    }
    if chosen.is_some() {
        let unused: Vec<&str> = file
            .groups
            .iter()
            .filter(|group| !kept.iter().any(|used| used.id == group.id))
            .map(|group| group.name.as_str())
            .collect();
        if !unused.is_empty() {
            lines.push(counted(
                unused.len(),
                "group",
                " no arrangement uses",
                &unused,
            ));
        }
    }
    if !file.groups.is_empty() {
        let loose = file
            .cues
            .iter()
            .filter(|(id, words)| {
                !words.is_empty() && !file.groups.iter().any(|group| group.cues.contains(id))
            })
            .count();
        if loose > 0 {
            lines.push(counted(loose, "slide", " in no group", &[]));
        }
    }
    let wordless = file
        .cues
        .iter()
        .filter(|(_, words)| words.is_empty())
        .count();
    if wordless > 0 {
        lines.push(counted(
            wordless,
            "slide",
            " with no words, such as a picture or video",
            &[],
        ));
    }
    lines.extend(moves_left(file));
    if notes_cut {
        lines.push(format!(
            "notes past the {SLIDE_TEXT_MAX_CHARS} characters a song's notes hold"
        ));
    }
    lines
}

/// The transitions the file's slides use that we can't draw, each name once, and how many were
/// longer than ours can be.
fn moves_left(file: &Presentation) -> Vec<String> {
    let mut undrawn: Vec<&str> = Vec::new();
    let mut shortened = 0;
    let used = file
        .cues
        .iter()
        .filter_map(|(cue, _)| file.moves.get(cue))
        .chain(&file.transition);
    for moved in used {
        match moved {
            moves::Move::Undrawn(name) if !undrawn.contains(&name.as_str()) => undrawn.push(name),
            moves::Move::Drawn {
                shortened: true, ..
            } => shortened += 1,
            _ => {}
        }
    }
    let mut lines = Vec::new();
    if !undrawn.is_empty() {
        lines.push(counted(
            undrawn.len(),
            "transition",
            " we can't draw, its slides moving as the screens do",
            &undrawn,
        ));
    }
    if shortened > 0 {
        let most = TRANSITION_MAX_MS / 1000;
        lines.push(counted(
            shortened,
            "transition",
            &format!(" longer than our {most} s, shown at {most} s"),
            &[],
        ));
    }
    lines
}

/// What the slides' looks hold that a song can't, in the file's order, each name once.
fn designs_left(file: &Presentation, shown: &HashSet<&MediaId>) -> Vec<String> {
    let mut left = design::Left::default();
    let mut unseen = Vec::new();
    for (cue, _) in &file.cues {
        if let Some(look) = file.looks.get(cue) {
            left.add(&look.left);
            let seen =
                |media: &design::Media| media.id.as_ref().is_some_and(|id| shown.contains(id));
            let media = look.media.iter().filter(|media| !seen(media));
            unseen.extend(media.map(|media| media.name.clone()));
        }
    }
    let once = |names: &[String]| -> Vec<String> {
        let mut seen: Vec<String> = Vec::new();
        for name in names {
            if !seen.contains(name) {
                seen.push(name.clone());
            }
        }
        seen
    };
    let mut lines = Vec::new();
    for (names, noun, rest) in [
        (once(&unseen), "picture or video", " the slides show or cue"),
        (once(&left.labels), "slide label", " too long to keep"),
        (once(&left.fonts), "font", " shown in the nearest of ours"),
    ] {
        if !names.is_empty() {
            let shown: Vec<&str> = names.iter().map(String::as_str).collect();
            let noun = if names.len() == 1 || noun != "picture or video" {
                noun
            } else {
                "pictures or video"
            };
            lines.push(counted(names.len(), noun, rest, &shown));
        }
    }
    let plural =
        |count: usize, one: &str, many: &str| if count == 1 { one } else { many }.to_owned();
    if left.sizes > 0 {
        lines.push(format!(
            "{} {} past our {FONT_SIZE_MIN} to {FONT_SIZE_MAX}, shown at the nearest",
            left.sizes,
            plural(left.sizes, "text size", "text sizes"),
        ));
    }
    if left.boxes > 0 {
        lines.push(format!(
            "{} more {} on a slide, its words shown in the slide's first",
            left.boxes,
            plural(left.boxes, "text box", "text boxes"),
        ));
    }
    if left.shapes > 0 {
        lines.push(counted(left.shapes, "shape", " drawn as a rectangle", &[]));
    }
    if left.unplaced > 0 {
        lines.push(format!(
            "{} {} with no place on the slide, {} words shown in the theme's layout",
            left.unplaced,
            plural(left.unplaced, "text box", "text boxes"),
            plural(left.unplaced, "its", "their"),
        ));
    }
    if left.hidden > 0 {
        let boxes = plural(left.hidden, "text box", "text boxes");
        lines.push(format!("{} hidden {boxes}", left.hidden));
    }
    if left.crowded > 0 {
        lines.push(format!(
            "{} {} past the {LAYOUT_ITEMS_MAX} a slide holds",
            left.crowded,
            plural(left.crowded, "box", "boxes"),
        ));
    }
    lines
}

/// Gives each section its group's label colour and each of its slides the look its cue had,
/// over the slide's own background, the picture behind it or else the presentation's, matching
/// sections to groups as `arrange` does. A slide whose words box couldn't be placed keeps its
/// theme's look. A cue's label and notes go on its first slide; the ids of the cues whose notes went on come back.
fn dress<'a>(
    song: &mut Song,
    file: &'a Presentation,
    kept: &[&Group],
    words: &[String],
    behind: &Backdrops<'_>,
) -> HashSet<&'a str> {
    let mut placed = HashSet::new();
    let mut ids = if song.arrangement.is_empty() {
        song.sections.iter().map(|s| s.id.clone()).collect()
    } else {
        song.arrangement.clone()
    }
    .into_iter();
    let cues = words_by_cue(file);
    for (group, text) in kept.iter().zip(words) {
        if text.trim().is_empty() {
            continue;
        }
        let Some(id) = ids.next() else {
            break;
        };
        let Some(section) = song.sections.iter_mut().find(|s| s.id == id) else {
            continue;
        };
        if section.color.is_none() {
            section.color = group.color;
        }
        let dressing = section.looks.is_empty();
        let moving = section.transitions.is_empty();
        let labelling = section.labels.is_empty();
        let noting = section.notes.is_empty();
        let mut slide = 0_usize;
        for cue in &group.cues {
            let Some(cue_words) = cues.get(cue.as_str()).filter(|w| !w.is_empty()) else {
                continue;
            };
            let parts = slides_in(cue_words);
            let items = file
                .looks
                .get(cue)
                .and_then(|look| {
                    let own = behind.own.get(cue.as_str()).copied();
                    let bare = own.or(behind.song).is_none();
                    items_of(look, own, file.background.filter(|_| bare))
                })
                .filter(|_| dressing);
            let own = match file.moves.get(cue) {
                Some(moved) => moved.drawn(),
                None => file.transition.as_ref().and_then(moves::Move::drawn),
            }
            .filter(|_| moving);
            let label = file
                .looks
                .get(cue)
                .and_then(|look| look.label.clone())
                .filter(|_| labelling);
            if let (Some(label), Ok(at)) = (label, u16::try_from(slide)) {
                section.labels.push(SlideLabel { slide: at, label });
            }
            let note = file
                .slide_notes
                .iter()
                .find(|(id, _)| id == cue)
                .filter(|_| noting)
                .and_then(|(id, note)| {
                    Some((id, NoteText::try_from(note.trim().to_owned()).ok()?))
                });
            if let (Some((id, note)), Ok(at)) = (note, u16::try_from(slide)) {
                section.notes.push(SlideNote { slide: at, note });
                placed.insert(id.as_str());
            }
            for at in slide..slide + parts {
                let Ok(at) = u16::try_from(at) else {
                    continue;
                };
                if let Some(items) = &items {
                    section.looks.push(SlideLook {
                        slide: at,
                        items: items.clone(),
                    });
                }
                if let Some(transition) = own {
                    section.transitions.push(SlideTransition {
                        slide: at,
                        transition,
                    });
                }
            }
            slide += parts;
        }
    }
    placed
}

/// The words on each cue's slide, by the cue's id.
fn words_by_cue(file: &Presentation) -> HashMap<&str, &str> {
    let cues = file.cues.iter();
    cues.map(|(id, words)| (&**id, &**words)).collect()
}

/// How many slides a cue's words make.
fn slides_in(words: &str) -> usize {
    words
        .split("\n\n")
        .filter(|part| !part.trim().is_empty())
        .count()
        .max(1)
}

/// Which slides are switched off in the section each of `kept`, or with no groups each cue, makes.
fn slides_off(file: &Presentation, kept: &[&Group]) -> Vec<Vec<u16>> {
    let cues = words_by_cue(file);
    let on = file.switched_on();
    let off = |ids: &[String]| {
        let shown = ids
            .iter()
            .filter_map(|id| Some((id, cues.get(id.as_str()).filter(|words| !words.is_empty())?)));
        let slides = shown.flat_map(|(id, words)| std::iter::repeat_n(on(id), slides_in(words)));
        let slides = slides.zip(0..);
        slides.filter_map(|(on, at)| (!on).then_some(at)).collect()
    };
    if kept.is_empty() {
        let ids = file.cues.iter().map(|(id, _)| std::slice::from_ref(id));
        ids.map(off).collect()
    } else {
        kept.iter().map(|group| off(&group.cues)).collect()
    }
}

/// A look's boxes over a background filling the canvas, when it places the slide's words: its own
/// colour, or else the picture `behind` it, or else `colour`.
fn items_of(look: &design::Look, behind: Option<&MediaId>, colour: Option<Rgb>) -> Option<Items> {
    if !look.has_words {
        return None;
    }
    let picture = |media: &MediaId| Content::Media {
        media: media.clone(),
        fit: Fit::Fill,
    };
    let drawn = |fill| {
        Some(Content::Shape {
            shape: ShapeKind::Rectangle,
            fill,
            opacity: Opacity::try_from(100).ok()?,
        })
    };
    let own = look.background.and_then(drawn);
    let full = own.or_else(|| behind.map(picture));
    let mut items = Vec::new();
    if let Some(content) = full.or_else(|| colour.and_then(drawn)) {
        items.push(Item {
            frame: Frame {
                x: 0,
                y: 0,
                width: u16::try_from(CANVAS_WIDTH).ok()?,
                height: u16::try_from(CANVAS_HEIGHT).ok()?,
            },
            content,
        });
    }
    let boxed = |at: usize| {
        let pictures = look.media.iter().filter(|media| !media.is_video());
        pictures.filter_map(move |media| match (media.place, &media.id) {
            (design::Place::Boxed { over, frame }, Some(id)) if over == at => Some(Item {
                frame,
                content: picture(id),
            }),
            _ => None,
        })
    };
    for (at, item) in look.items.iter().enumerate() {
        items.extend(boxed(at));
        items.push(item.clone());
    }
    items.extend(boxed(look.items.len()));
    Items::try_from(items).ok()
}

/// "2 groups no arrangement uses: Tag, Ending", naming a few, each cut short.
fn counted(count: usize, noun: &str, rest: &str, names: &[&str]) -> String {
    let plural = if count == 1 { "" } else { "s" };
    let mut line = format!("{count} {noun}{plural}{rest}");
    let shown: Vec<String> = names
        .iter()
        .map(|name| name.trim())
        .filter(|name| !name.is_empty())
        .take(NAMES_SHOWN)
        .map(|name| match name.char_indices().nth(NAME_SHOWN_CHARS) {
            Some((end, _)) => format!("{}…", &name[..end]),
            None => name.to_owned(),
        })
        .collect();
    if !shown.is_empty() {
        line.push_str(": ");
        line.push_str(&shown.join(", "));
        if names.len() > shown.len() {
            line.push_str(", …");
        }
    }
    line
}

/// The presentation's notes, then each slide's not `placed` on its slide under its group's name,
/// kept up to the last piece a song's notes have room for, and whether any piece didn't fit.
fn notes(file: &Presentation, placed: &HashSet<&str>) -> (Option<SlideText>, bool) {
    let slides = file
        .slide_notes
        .iter()
        .filter(|(cue, _)| !placed.contains(cue.as_str()))
        .map(|(cue, note)| {
            let group = file
                .groups
                .iter()
                .find(|group| group.cues.contains(cue))
                .map(|group| group.name.trim())
                .filter(|name| !name.is_empty());
            match group {
                Some(name) => format!("{name}: {note}"),
                None => note.clone(),
            }
        });
    let mut kept: Option<SlideText> = None;
    for part in std::iter::once(file.notes.trim().to_owned())
        .chain(slides)
        .filter(|part| !part.is_empty())
    {
        let joined = match &kept {
            Some(kept) => format!("{}\n\n{part}", kept.as_str()),
            None => part,
        };
        match SlideText::try_from(joined) {
            Ok(text) => kept = Some(text),
            Err(_) => return (kept, true),
        }
    }
    (kept, false)
}

/// A CCLI credit `ProPresenter` keeps a line per name in, on one line: "A Music, B Music".
fn one_line(text: &str) -> String {
    text.split(['\n', '\r'])
        .map(str::trim)
        .filter(|line| !line.is_empty())
        .collect::<Vec<_>>()
        .join(", ")
}

/// A group's slides, a blank line between each, refused as soon as it passes what one section
/// may hold so a file naming one slide many times can't grow it without bound.
fn group_words(group: &Group, cues: &HashMap<&str, &str>) -> Result<String, ProError> {
    let mut text = String::new();
    for words in group.cues.iter().filter_map(|cue| cues.get(cue.as_str())) {
        if words.is_empty() {
            continue;
        }
        if !text.is_empty() {
            text.push_str("\n\n");
        }
        text.push_str(words);
        if text.chars().count() > SLIDE_TEXT_MAX_CHARS {
            return Err(ProError::Song(ImportError::Words));
        }
    }
    Ok(text)
}

#[derive(Default)]
struct Presentation {
    name: String,
    selected: Option<String>,
    arrangements: Vec<Arrangement>,
    groups: Vec<Group>,
    /// Each cue's id and the words on its slide, in the file's order.
    cues: Vec<(String, String)>,
    notes: String,
    /// Each cue's id and the notes on its slide, for the slides that have some.
    slide_notes: Vec<(String, String)>,
    ccli: Ccli,
    /// The background behind every slide that draws none of its own.
    background: Option<Rgb>,
    /// Each cue's look, by its id; empty for a file whose design isn't read.
    looks: HashMap<String, design::Look>,
    /// Whether the file's design was read, which a ProPresenter 6 file's isn't.
    designed: bool,
    /// The transition of every slide that has none of its own.
    transition: Option<moves::Move>,
    /// Each cue's own transition, by its id, for the cues that have one.
    moves: HashMap<String, moves::Move>,
    /// How many seconds each cue with no time of its own holds before the next, 0 to wait.
    every: f64,
}

#[derive(Default)]
struct Arrangement {
    id: String,
    name: String,
    groups: Vec<String>,
}

#[derive(Default)]
struct Group {
    id: String,
    name: String,
    cues: Vec<String>,
    color: Option<Rgb>,
}

#[derive(Default)]
struct Ccli {
    author: Option<String>,
    title: Option<String>,
    publisher: Option<String>,
    year: Option<u64>,
    number: Option<u64>,
}

impl Presentation {
    /// Every cue in the order `groups` place them, then any they don't hold, each once.
    fn played<'a>(&'a self, groups: impl IntoIterator<Item = &'a Group>) -> Vec<&'a str> {
        let grouped = groups.into_iter().flat_map(|group| &group.cues);
        let every = grouped.chain(self.cues.iter().map(|(id, _)| id));
        let mut seen = HashSet::new();
        let every = every.map(String::as_str);
        every.filter(|id| seen.insert(*id)).collect()
    }

    /// Which cues are switched on. The format writes `isEnabled` only when it's true, so a slide
    /// without it is off, unless no slide has it, as in a file from something that never writes
    /// the field.
    fn switched_on(&self) -> impl Fn(&str) -> bool {
        let says = self.looks.values().any(|look| look.on.is_some());
        move |id| !says || self.looks.get(id).is_some_and(|look| look.on == Some(true))
    }

    /// Drops the zero-width spaces `ProPresenter` puts in its own words and the blank lines
    /// inside a slide, which would split it in two, then splits each group
    /// whose slides run past what one section holds into parts that fit, named "Chorus",
    /// "Chorus (2)" and on, each arrangement singing the parts in turn where it sang the group.
    /// More parts than a file may hold groups is refused; a slide past the limit alone fills a
    /// part of its own, which `group_words` refuses.
    fn tidy(mut self) -> Result<Self, ProError> {
        let drop = |text: &mut String| text.retain(|c| c != '\u{200B}');
        for (_, words) in &mut self.cues {
            drop(words);
            let lines = words.lines().filter(|line| !line.trim().is_empty());
            *words = lines.collect::<Vec<_>>().join("\n");
        }
        self.slide_notes.iter_mut().for_each(|(_, note)| drop(note));
        drop(&mut self.notes);
        let length: HashMap<&str, usize> = self
            .cues
            .iter()
            .map(|(id, words)| (id.as_str(), words.chars().count()))
            .collect();
        let mut groups = Vec::with_capacity(self.groups.len());
        let mut parts_of: HashMap<String, Vec<String>> = HashMap::new();
        for group in std::mem::take(&mut self.groups) {
            let mut parts: Vec<Vec<String>> = Vec::new();
            let mut part: Vec<String> = Vec::new();
            let mut held = 0_usize;
            for cue in group.cues {
                let count = length.get(cue.as_str()).copied().unwrap_or_default();
                if count > 0 && held > 0 && held + 2 + count > SLIDE_TEXT_MAX_CHARS {
                    parts.push(std::mem::take(&mut part));
                    held = 0;
                }
                if count > 0 {
                    held += if held > 0 { 2 + count } else { count };
                }
                part.push(cue);
            }
            parts.push(part);
            let ids: Vec<String> = (1..=parts.len())
                .map(|n| match n {
                    1 => group.id.clone(),
                    n => format!("{}#{n}", group.id),
                })
                .collect();
            for (n, (id, cues)) in ids.iter().zip(parts).enumerate() {
                if groups.len() >= GROUPS_MAX {
                    return Err(ProError::Song(ImportError::Words));
                }
                groups.push(Group {
                    id: id.clone(),
                    name: match n {
                        0 => group.name.clone(),
                        n => format!("{} ({})", group.name.trim(), n + 1),
                    },
                    cues,
                    color: group.color,
                });
            }
            if ids.len() > 1 {
                parts_of.insert(group.id, ids);
            }
        }
        self.groups = groups;
        if !parts_of.is_empty() {
            for arrangement in &mut self.arrangements {
                arrangement.groups = std::mem::take(&mut arrangement.groups)
                    .into_iter()
                    .flat_map(|id| parts_of.get(&id).cloned().unwrap_or_else(|| vec![id]))
                    .collect();
            }
        }
        Ok(self)
    }

    fn read(bytes: &[u8]) -> Result<Self, ProError> {
        let mut file = Self {
            designed: true,
            ..Self::default()
        };
        each(bytes, |field, value| {
            match (field, value) {
                (3, Field::Bytes(name)) => file.name = text(name)?,
                (8, Field::Bytes(background)) => file.background = design::background(background)?,
                (7, Field::Bytes(notes)) => file.notes = text(notes)?,
                (10, Field::Bytes(uuid)) => file.selected = Some(id(uuid)?),
                (11, Field::Bytes(arrangement)) => {
                    if file.arrangements.len() >= ARRANGEMENTS_MAX {
                        return Err(ProError::TooMany);
                    }
                    file.arrangements.push(arrangement_of(arrangement)?);
                }
                (12, Field::Bytes(group)) => {
                    if file.groups.len() >= GROUPS_MAX {
                        return Err(ProError::TooMany);
                    }
                    file.groups.push(group_of(group)?);
                }
                (13, Field::Bytes(cue)) => {
                    if file.cues.len() >= CUES_MAX {
                        return Err(ProError::TooMany);
                    }
                    let (uuid, words, notes, look, moved) = cue_of(cue)?;
                    if file.cues.iter().any(|(id, _)| id == &uuid) {
                        return Err(ProError::Malformed);
                    }
                    if !notes.is_empty() {
                        file.slide_notes.push((uuid.clone(), notes));
                    }
                    file.looks.insert(uuid.clone(), look);
                    if let Some(moved) = moved {
                        file.moves.insert(uuid.clone(), moved);
                    }
                    file.cues.push((uuid, words));
                }
                (14, Field::Bytes(ccli)) => file.ccli = ccli_of(ccli)?,
                (18, Field::Bytes(transition)) => {
                    file.transition = Some(moves::transition(transition)?);
                }
                (20, Field::Fixed64(seconds)) => file.every = f64::from_bits(seconds),
                (3 | 7 | 10..=14, _) => return Err(ProError::Malformed),
                _ => {}
            }
            Ok(())
        })?;
        Ok(file)
    }
}

fn arrangement_of(bytes: &[u8]) -> Result<Arrangement, ProError> {
    let mut arrangement = Arrangement::default();
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(value)) => arrangement.id = id(value)?,
            (2, Field::Bytes(value)) => arrangement.name = text(value)?,
            (3, Field::Bytes(value)) => {
                if arrangement.groups.len() >= ARRANGEMENT_MAX {
                    return Err(ProError::TooMany);
                }
                arrangement.groups.push(id(value)?);
            }
            (1..=3, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    Ok(arrangement)
}

fn group_of(bytes: &[u8]) -> Result<Group, ProError> {
    let mut group = Group::default();
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(inner)) => each(inner, |field, value| {
                match (field, value) {
                    (1, Field::Bytes(value)) => group.id = id(value)?,
                    (2, Field::Bytes(value)) => group.name = text(value)?,
                    (3, Field::Bytes(value)) => group.color = design::rgb(value)?,
                    (1 | 2, _) => return Err(ProError::Malformed),
                    _ => {}
                }
                Ok(())
            })?,
            (2, Field::Bytes(value)) => {
                if group.cues.len() >= CUES_MAX {
                    return Err(ProError::TooMany);
                }
                group.cues.push(id(value)?);
            }
            (1 | 2, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    Ok(group)
}

/// A cue's id, the words on its slide, each text box on a line of its own, its notes, its look
/// and its own transition.
type CueRead = (String, String, String, design::Look, Option<moves::Move>);

fn cue_of(bytes: &[u8]) -> Result<CueRead, ProError> {
    let mut uuid = String::new();
    let mut moved = None;
    let mut boxes = Vec::new();
    let mut notes = Vec::new();
    let mut look = design::Look::default();
    let (mut next, mut timed) = (false, false);
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(value)) => uuid = id(value)?,
            // Cue.completion_target_type but NONE, completion_action_type AFTER_TIME.
            (3, Field::Varint(value)) => {
                next = value != 0;
                look.onto = match value {
                    0 | 1 => design::Onto::Next,
                    4 => design::Onto::First,
                    _ => design::Onto::Another,
                };
            }
            (5, Field::Varint(value)) => timed = value == 3,
            (13, Field::Fixed64(seconds)) => look.follows = Some(f64::from_bits(seconds)),
            (10, Field::Bytes(action)) => {
                design::action(action, &mut look)?;
                // Action.slide, SlideType.presentation, PresentationSlide.base_slide,
                // Slide.elements, Slide.Element.element, Graphics.Element.
                for element in path(action, &[23, 2, 1, 1, 1])? {
                    let mut hidden = false;
                    each(element, |field, value| {
                        if let (16, Field::Varint(value)) = (field, value) {
                            hidden = value != 0;
                        }
                        Ok(())
                    })?;
                    // Graphics.Element.text, Text.rtf_data.
                    for rtf in path(element, &[13, 5])? {
                        if boxes.len() >= BOXES_MAX {
                            return Err(ProError::TooMany);
                        }
                        let words = plain(rtf)?;
                        if hidden && !words.is_empty() {
                            look.left.hidden += 1;
                        } else if !words.is_empty() {
                            boxes.push(words);
                        }
                    }
                }
                // Action.slide, SlideType.presentation, PresentationSlide.transition.
                if let Some(transition) = path(action, &[23, 2, 5])?.first() {
                    moved = Some(moves::transition(transition)?);
                }
                // Action.slide, SlideType.presentation, PresentationSlide.notes, Notes.rtf_data.
                for rtf in path(action, &[23, 2, 2, 1])? {
                    let words = plain(rtf)?;
                    if !words.trim().is_empty() {
                        notes.push(words.trim().to_owned());
                    }
                }
            }
            (12, Field::Varint(value)) => look.on = Some(value != 0),
            (1 | 10, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    look.follows = look.follows.filter(|time| next && timed && *time > 0.0);
    let words = boxes.join("\n");
    if words.chars().count() > SLIDE_TEXT_MAX_CHARS {
        return Err(ProError::Song(ImportError::Words));
    }
    Ok((uuid, words, notes.join("\n"), look, moved))
}

fn ccli_of(bytes: &[u8]) -> Result<Ccli, ProError> {
    let mut ccli = Ccli::default();
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(value)) => ccli.author = Some(text(value)?),
            (3, Field::Bytes(value)) => ccli.title = Some(text(value)?),
            (4, Field::Bytes(value)) => ccli.publisher = Some(text(value)?),
            (5, Field::Varint(value)) => ccli.year = Some(value),
            (6, Field::Varint(value)) => ccli.number = Some(value),
            (1 | 3..=6, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    Ok(ccli)
}

/// Every length-delimited value reached by following `fields` down from `bytes`.
fn path<'a>(bytes: &'a [u8], fields: &[u32]) -> Result<Vec<&'a [u8]>, ProError> {
    let Some((&first, rest)) = fields.split_first() else {
        return Ok(vec![bytes]);
    };
    let mut found = Vec::new();
    each(bytes, |field, value| {
        if field == first {
            let Field::Bytes(inner) = value else {
                return Err(ProError::Malformed);
            };
            found.extend(path(inner, rest)?);
        }
        Ok(())
    })?;
    Ok(found)
}

fn text(bytes: &[u8]) -> Result<String, ProError> {
    String::from_utf8(bytes.to_vec()).map_err(|_| ProError::Malformed)
}

/// A `rv.data.UUID`, whose one field is the id as text.
fn id(bytes: &[u8]) -> Result<String, ProError> {
    let mut uuid = String::new();
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(value)) if value.len() <= ID_MAX_BYTES => uuid = text(value)?,
            (1, _) => return Err(ProError::Malformed),
            _ => {}
        }
        Ok(())
    })?;
    Ok(uuid)
}

enum Field<'a> {
    Varint(u64),
    Bytes(&'a [u8]),
    Fixed64(u64),
    Fixed32(u32),
}

/// Calls `visit` with each field of a protobuf message, refusing a length past the end, a
/// varint longer than ten bytes, field 0 and the deprecated group wire types.
fn each<'a>(
    mut bytes: &'a [u8],
    mut visit: impl FnMut(u32, Field<'a>) -> Result<(), ProError>,
) -> Result<(), ProError> {
    while !bytes.is_empty() {
        let key = varint(&mut bytes)?;
        let field = u32::try_from(key >> 3).map_err(|_| ProError::Malformed)?;
        if field == 0 {
            return Err(ProError::Malformed);
        }
        let value = match key & 7 {
            0 => Field::Varint(varint(&mut bytes)?),
            1 => {
                let (value, rest) = bytes.split_first_chunk::<8>().ok_or(ProError::Malformed)?;
                bytes = rest;
                Field::Fixed64(u64::from_le_bytes(*value))
            }
            2 => {
                let len = usize::try_from(varint(&mut bytes)?).map_err(|_| ProError::Malformed)?;
                let inner = bytes.get(..len).ok_or(ProError::Malformed)?;
                bytes = bytes.get(len..).ok_or(ProError::Malformed)?;
                Field::Bytes(inner)
            }
            5 => {
                let (value, rest) = bytes.split_first_chunk::<4>().ok_or(ProError::Malformed)?;
                bytes = rest;
                Field::Fixed32(u32::from_le_bytes(*value))
            }
            _ => return Err(ProError::Malformed),
        };
        visit(field, value)?;
    }
    Ok(())
}

fn varint(bytes: &mut &[u8]) -> Result<u64, ProError> {
    let mut value = 0_u64;
    for (place, &byte) in bytes.iter().enumerate().take(10) {
        value |= u64::from(byte & 0x7F) << (7 * place);
        if byte & 0x80 == 0 {
            *bytes = bytes.get(place + 1..).unwrap_or_default();
            return Ok(value);
        }
    }
    Err(ProError::Malformed)
}

/// RTF destinations that hold no words shown on the slide.
const HIDDEN: [&str; 33] = [
    "fonttbl",
    "colortbl",
    "stylesheet",
    "info",
    "pict",
    "listtable",
    "listoverridetable",
    "generator",
    "fldinst",
    "header",
    "headerl",
    "headerr",
    "headerf",
    "footer",
    "footerl",
    "footerr",
    "footerf",
    "footnote",
    "annotation",
    "atnid",
    "atnauthor",
    "revtbl",
    "object",
    "objdata",
    "xe",
    "tc",
    "txe",
    "rxe",
    "bkmkstart",
    "bkmkend",
    "themedata",
    "datastore",
    "rsidtbl",
];

#[derive(Clone, Copy, Default)]
struct Scope {
    hidden: bool,
    /// Inside `\v` hidden text, which runs until `\v0`.
    concealed: bool,
    /// How many characters stand in for each `\u` character, for readers without Unicode.
    fallback: usize,
    font: Option<i64>,
}

enum Control {
    /// One byte of the words, in the character set of the font around it.
    Byte(u8),
    Shown(char),
    Word(String, Option<i64>),
    Hide,
    Ignored,
}

/// The words in a slide's RTF, a line for each paragraph, leaving out font tables, pictures and
/// every other destination that isn't shown.
fn plain(rtf: &[u8]) -> Result<String, ProError> {
    let mut stack = vec![Scope {
        fallback: 1,
        ..Scope::default()
    }];
    let mut words = charset::Words::default();
    let mut high: Option<u16> = None;
    let mut skip = 0_usize;
    let mut bytes = rtf.iter().copied().peekable();
    while let Some(byte) = bytes.next() {
        let depth = stack.len();
        let Some(scope) = stack.last_mut() else {
            break;
        };
        let shown = match byte {
            b'{' => {
                if depth >= RTF_DEPTH_MAX {
                    return Err(ProError::Nested);
                }
                let inner = *scope;
                stack.push(inner);
                skip = 0;
                continue;
            }
            b'}' => {
                stack.pop();
                skip = 0;
                continue;
            }
            b'\r' | b'\n' => continue,
            b'\\' => match control(&mut bytes)? {
                shown @ (Control::Byte(_) | Control::Shown(_)) => shown,
                Control::Hide => {
                    scope.hidden = true;
                    continue;
                }
                Control::Ignored => continue,
                Control::Word(word, number) => match word.as_str() {
                    "v" => {
                        scope.concealed = number != Some(0);
                        continue;
                    }
                    "bin" => {
                        let length = number.and_then(|n| usize::try_from(n).ok()).unwrap_or(0);
                        bytes.by_ref().take(length).for_each(drop);
                        continue;
                    }
                    "uc" => {
                        scope.fallback = number
                            .and_then(|n| usize::try_from(n).ok())
                            .unwrap_or(1)
                            .min(8);
                        continue;
                    }
                    "u" => {
                        skip = scope.fallback;
                        if let Some(c) = unicode(number, &mut high)
                            && !scope.hidden
                            && !scope.concealed
                        {
                            words.shown(c);
                        }
                        continue;
                    }
                    word if HIDDEN.contains(&word) => {
                        scope.hidden = true;
                        continue;
                    }
                    word => {
                        words.control(word, number, &mut scope.font);
                        match named_character(word) {
                            Some(c) => Control::Shown(c),
                            None => continue,
                        }
                    }
                },
            },
            byte => Control::Byte(byte),
        };
        if skip > 0 {
            skip -= 1;
        } else if !scope.hidden && !scope.concealed {
            match shown {
                Control::Byte(byte) => words.byte(scope.font, byte),
                Control::Shown(c) => words.shown(c),
                Control::Word(..) | Control::Hide | Control::Ignored => {}
            }
        }
        if words.len() > SLIDE_TEXT_MAX_CHARS * 4 {
            return Err(ProError::Song(ImportError::Words));
        }
    }
    Ok(words
        .finish()
        .lines()
        .map(str::trim)
        .collect::<Vec<_>>()
        .join("\n")
        .trim_matches('\n')
        .to_owned())
}

/// The character a control word names.
fn named_character(word: &str) -> Option<char> {
    Some(match word {
        "par" | "line" => '\n',
        "tab" | "emspace" | "enspace" | "qmspace" => ' ',
        "lquote" => '‘',
        "rquote" => '’',
        "ldblquote" => '“',
        "rdblquote" => '”',
        "emdash" => '—',
        "endash" => '–',
        "bullet" => '•',
        _ => return None,
    })
}

/// The character a `\u` escape stands for, holding a high surrogate until its low half comes.
fn unicode(number: Option<i64>, high: &mut Option<u16>) -> Option<char> {
    let unit = number
        .and_then(|n| u16::try_from(n.rem_euclid(0x1_0000)).ok())
        .unwrap_or(0xFFFD);
    match (high.take(), unit) {
        (_, 0xD800..=0xDBFF) => {
            *high = Some(unit);
            None
        }
        (Some(first), 0xDC00..=0xDFFF) => char::decode_utf16([first, unit]).next()?.ok(),
        (_, unit) => char::from_u32(u32::from(unit)),
    }
}

/// Reads what follows a backslash: a symbol, or a control word and its number.
fn control(bytes: &mut Peekable<impl Iterator<Item = u8>>) -> Result<Control, ProError> {
    let Some(next) = bytes.next() else {
        return Ok(Control::Ignored);
    };
    if !next.is_ascii_alphabetic() {
        return Ok(match next {
            b'\\' | b'{' | b'}' => Control::Byte(next),
            b'\'' => {
                let hex = [bytes.next(), bytes.next()];
                let [Some(high), Some(low)] = hex else {
                    return Err(ProError::Malformed);
                };
                let byte = std::str::from_utf8(&[high, low])
                    .ok()
                    .and_then(|hex| u8::from_str_radix(hex, 16).ok())
                    .ok_or(ProError::Malformed)?;
                Control::Byte(byte)
            }
            b'*' => Control::Hide,
            b'~' => Control::Shown(' '),
            b'_' => Control::Shown('-'),
            b'\r' | b'\n' => Control::Shown('\n'),
            _ => Control::Ignored,
        });
    }
    let mut word = String::from(char::from(next));
    while let Some(letter) = bytes.next_if(u8::is_ascii_alphabetic) {
        if word.len() >= RTF_WORD_MAX {
            return Err(ProError::Malformed);
        }
        word.push(char::from(letter));
    }
    let negative = bytes.next_if_eq(&b'-').is_some();
    let mut digits = 0;
    let mut number = 0_i64;
    while let Some(digit) = bytes.next_if(u8::is_ascii_digit) {
        digits += 1;
        if digits > 10 {
            return Err(ProError::Malformed);
        }
        number = number * 10 + i64::from(digit - b'0');
    }
    bytes.next_if_eq(&b' ');
    let number = (digits > 0).then_some(if negative { -number } else { number });
    Ok(Control::Word(word, number))
}

/// Adds a character shown on a slide, turning `ProPresenter`'s line separators into line breaks
/// and dropping the controls that RTF can encode but no slide shows.
fn push(out: &mut String, c: char) {
    match c {
        '\n' | '\u{2028}' | '\u{2029}' | '\u{0B}' => out.push('\n'),
        '\u{A0}' => out.push(' '),
        c if c.is_control() => {}
        c => out.push(c),
    }
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    paths.insert(
        routes::PROPRESENTER_IMPORT.into(),
        json!({ "post": {
            "operationId": "song_import_pro",
            "summary": "Add a song from a ProPresenter 7 .pro file, its words and arrangement only; one with the id of a song already there is refused",
            "x-scope": "library:write",
            "x-cli": "song import-pro",
            "parameters": [{
                "name": "id", "in": "query", "required": false,
                "schema": generator.subschema_for::<SongId>().to_value(),
                "description": "The id to keep it under; made from its title when left out",
            }],
            "requestBody": { "required": true, "content": { "application/octet-stream": {
                "schema": { "type": "string", "format": "binary", "maxLength": PRO_FILE_MAX_BYTES },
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
