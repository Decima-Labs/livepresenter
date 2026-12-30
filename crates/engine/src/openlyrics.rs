//! Reads an `OpenLyrics` song: its title, authors, copyright, CCLI number and verse order, and
//! each verse's words, with every `<chord>` kept as `[chord]` before the syllable it falls on so
//! the song keeps its chords beside the words. A verse given again in a second language is the
//! first one's translation.

use livepresenter_api::library::SongId;
use livepresenter_api::songs::Song;
use livepresenter_api::songselect::{
    Draft, ImportError, OPENLYRICS_NODES_MAX, SONGSELECT_MAX_BYTES, without_chords,
};
use livepresenter_api::{SLIDE_TEXT_MAX_CHARS, SlideText, SlideTextError};
use roxmltree::Node;

/// The song an `OpenLyrics` file holds, under `id` or one made from its title.
///
/// # Errors
/// It isn't an `OpenLyrics` song within the limits, or what it holds breaks a rule every song
/// keeps.
pub fn parse(text: &str, id: Option<SongId>) -> Result<Song, ImportError> {
    if text.chars().count() > SONGSELECT_MAX_BYTES {
        return Err(ImportError::TooBig);
    }
    let text = text.trim_start_matches('\u{FEFF}');
    let document = crate::xml::parse(text, OPENLYRICS_NODES_MAX).map_err(|error| match error {
        crate::xml::Error::Malformed => ImportError::NotOpenLyrics,
        error => ImportError::Xml(error),
    })?;
    let song = document.root_element();
    if song.tag_name().name() != "song" {
        return Err(ImportError::NotOpenLyrics);
    }
    let properties = child(song, "properties");
    let words = |path: &[&str]| -> Vec<String> {
        let mut found = Vec::new();
        if let Some(properties) = properties {
            let mut nodes = vec![properties];
            for name in path {
                nodes = nodes.into_iter().flat_map(|n| children(n, name)).collect();
            }
            for node in nodes {
                let text = flat(node);
                if !text.is_empty() && !found.contains(&text) {
                    found.push(text);
                }
            }
        }
        found
    };
    let mut draft = Draft {
        title: words(&["titles", "title"])
            .into_iter()
            .next()
            .unwrap_or_default(),
        ccli: words(&["ccliNo"]).into_iter().next(),
        copyright: words(&["copyright"]).into_iter().next(),
        ..Draft::default()
    };
    let authors = words(&["authors", "author"]);
    if !authors.is_empty() {
        draft.author = Some(authors.join(", "));
    }

    let mut verses: Vec<Verse> = Vec::new();
    let mut second = None;
    let mut dropped: Vec<String> = Vec::new();
    for verse in child(song, "lyrics")
        .into_iter()
        .flat_map(|l| children(l, "verse"))
    {
        let said = |name: &str| {
            let value = verse.attribute(name).unwrap_or_default();
            value.trim().to_lowercase()
        };
        let (name, language) = (said("name"), (said("lang"), said("translit")));
        let slides = children(verse, "lines").into_iter();
        let slides = slides.map(|slide| slide_lines(slide, &mut draft.chorded));
        let slides: Vec<_> = slides.collect();
        let Some(first) = verses.iter_mut().find(|seen| seen.name == name) else {
            verses.push(Verse {
                name,
                language,
                slides,
                translation: Vec::new(),
            });
            continue;
        };
        if first.language == language {
            continue;
        }
        if *second.get_or_insert_with(|| language.clone()) != language {
            if !dropped.contains(&language.0) {
                dropped.push(language.0);
            }
        } else if first.translation.is_empty() {
            first.translation = slides;
        }
    }
    let order: Vec<String> = words(&["verseOrder"])
        .first()
        .map_or_default(|order| order.split_whitespace().map(str::to_lowercase).collect());
    let ordered: Vec<&Verse> = order
        .iter()
        .filter_map(|name| verses.iter().find(|verse| verse.name == *name))
        .collect();
    let in_order = if ordered.is_empty() {
        verses.iter().collect()
    } else {
        ordered
    };
    for verse in in_order {
        verse.add_to(&mut draft);
    }
    if draft.title.is_empty() || draft.sections.is_empty() {
        return Err(ImportError::NotOpenLyrics);
    }
    let mut song = draft.into_song(id)?;
    song.notes = left_out(&dropped, &verses);
    Ok(song)
}

/// A note of the languages `dropped`, and of the verses whose second one breaks a text rule.
fn left_out(dropped: &[String], verses: &[Verse]) -> Option<SlideText> {
    let mut left = Vec::new();
    if !dropped.is_empty() {
        let dropped = dropped.join(", ");
        left.push(format!(
            "Left out: the words in {dropped}. A song keeps one second language."
        ));
    }
    let unkept = verses.iter().filter(|verse| verse.translated().is_err());
    let unkept: Vec<_> = unkept.map(|verse| heading(&verse.name)).collect();
    if !unkept.is_empty() {
        let unkept = unkept.join(", ");
        left.push(format!(
            "Left out: the second language of {unkept}. It holds a control or invisible character, or runs past {SLIDE_TEXT_MAX_CHARS} characters."
        ));
    }
    if left.is_empty() {
        return None;
    }
    SlideText::try_from(left.join("\n")).ok()
}

struct Verse {
    name: String,
    /// Its `lang` and `translit`.
    language: (String, String),
    /// The lines of each `<lines>`.
    slides: Vec<Vec<String>>,
    translation: Vec<Vec<String>>,
}

impl Verse {
    fn add_to(&self, draft: &mut Draft) {
        let slides = self.slides.iter().filter(|lines| !lines.is_empty());
        let slides: Vec<_> = slides.map(|lines| lines.join("\n")).collect();
        if !slides.is_empty() {
            let words = slides.join("\n\n");
            let lines = words.split('\n').map(str::to_owned).collect();
            draft.sections.push((heading(&self.name), lines));
            draft.translations.push(self.translated().ok().flatten());
        }
    }

    /// The translation's words, a part to each slide of the verse and any left over on the last.
    fn translated(&self) -> Result<Option<SlideText>, SlideTextError> {
        let words = |lines: &Vec<String>| {
            let words: Vec<_> = lines.iter().map(|line| without_chords(line)).collect();
            words.join("\n")
        };
        let mut translation = self.translation.iter().map(words);
        let mut parts = Vec::new();
        for slide in &self.slides {
            let part = translation.next().unwrap_or_default();
            if !slide.is_empty() {
                parts.push(part);
            }
        }
        if let Some(last) = parts.last_mut() {
            for part in translation.filter(|part| !part.is_empty()) {
                last.push('\n');
                last.push_str(&part);
            }
        }
        let text = parts.join("\n\n");
        let text = (!text.trim().is_empty()).then_some(text);
        text.map(SlideText::try_from).transpose()
    }
}

fn children<'a, 'input>(node: Node<'a, 'input>, name: &str) -> Vec<Node<'a, 'input>> {
    node.children()
        .filter(|n| n.is_element() && n.tag_name().name() == name)
        .collect()
}

fn child<'a, 'input>(node: Node<'a, 'input>, name: &str) -> Option<Node<'a, 'input>> {
    children(node, name).into_iter().next()
}

/// An element's text on one line, its whitespace closed up.
fn flat(node: Node<'_, '_>) -> String {
    node.descendants()
        .filter(Node::is_text)
        .filter_map(|n| n.text())
        .collect::<String>()
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
}

/// One `<lines>` as the lines of a slide. A `<br/>` or a `<line>` starts a line, a `<chord>`
/// becomes `[chord]` where it stands, and a `<comment>` is the band's, so it is left out. It
/// walks the elements in order rather than by recursion, so deep nesting can't overflow the stack.
fn slide_lines(slide: Node<'_, '_>, chorded: &mut bool) -> Vec<String> {
    let mut lines = vec![String::new()];
    let mut skip_to = 0;
    for node in slide.descendants().skip(1) {
        if node.range().start < skip_to {
            continue;
        }
        let Some(last) = lines.last_mut() else {
            continue;
        };
        if let Some(text) = node.text().filter(|_| node.is_text()) {
            last.push_str(&text.replace(['[', ']'], ""));
            continue;
        }
        match node.tag_name().name() {
            "comment" => skip_to = node.range().end,
            "br" | "line" => lines.push(String::new()),
            "chord" => {
                if let Some(chord) = chord_name(node) {
                    last.push('[');
                    last.push_str(&chord);
                    last.push(']');
                    *chorded = true;
                }
            }
            _ => {}
        }
    }
    lines
        .iter()
        .map(|line| closed_up(line))
        .filter(|line| !without_chords(line).is_empty())
        .collect()
}

/// A line with its whitespace closed up, and a chord at the start of a word set against it.
fn closed_up(line: &str) -> String {
    let mut out = String::with_capacity(line.len());
    let (mut in_chord, mut between_words) = (false, true);
    let words: Vec<_> = line.split_whitespace().collect();
    for c in words.join(" ").chars() {
        match c {
            '[' => in_chord = true,
            ']' => in_chord = false,
            ' ' if between_words => continue,
            _ if !in_chord => between_words = c == ' ',
            _ => {}
        }
        out.push(c);
    }
    out
}

/// `name` in `OpenLyrics` 0.8, or the root, structure and bass 0.9 splits it into.
fn chord_name(chord: Node<'_, '_>) -> Option<String> {
    let name = if let Some(name) = chord.attribute("name") {
        name.trim().to_owned()
    } else {
        let root = chord.attribute("root")?.trim();
        let structure = match chord.attribute("structure").unwrap_or_default().trim() {
            "min" => "m",
            "dom7" => "7",
            "maj7" => "maj7",
            "min7" => "m7",
            "dim" => "dim",
            "aug" => "aug",
            "sus2" => "sus2",
            "sus4" => "sus4",
            _ => "",
        };
        if let Some(bass) = chord
            .attribute("bass")
            .map(str::trim)
            .filter(|b| !b.is_empty())
        {
            format!("{root}{structure}/{bass}")
        } else {
            format!("{root}{structure}")
        }
    };
    (!name.is_empty() && !name.contains(['[', ']']) && !name.chars().any(char::is_whitespace))
        .then_some(name)
}

/// `v1` as Verse 1, `c` as Chorus, and the other part letters `OpenLyrics` uses likewise.
fn heading(name: &str) -> String {
    let split = name
        .find(|c: char| !c.is_ascii_alphabetic())
        .unwrap_or(name.len());
    let (kind, number) = name.split_at(split);
    let word = match kind {
        "v" => "Verse",
        "c" => "Chorus",
        "p" => "Pre-Chorus",
        "b" => "Bridge",
        "e" => "Ending",
        "i" => "Intro",
        "o" => "Other",
        _ => return name.to_owned(),
    };
    if number.is_empty() {
        word.to_owned()
    } else {
        format!("{word} {number}")
    }
}
