//! Reads an `OpenLyrics` song: its title, authors, copyright, CCLI number and verse order, and
//! each verse's words, with every `<chord>` kept as `[chord]` before the syllable it falls on so
//! the song keeps its chords beside the words.

use livepresenter_api::library::SongId;
use livepresenter_api::songs::Song;
use livepresenter_api::songselect::{
    Draft, ImportError, OPENLYRICS_NODES_MAX, SONGSELECT_MAX_BYTES, without_chords,
};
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

    let mut verses: Vec<(String, Vec<String>)> = Vec::new();
    for verse in child(song, "lyrics")
        .into_iter()
        .flat_map(|l| children(l, "verse"))
    {
        let name = verse
            .attribute("name")
            .unwrap_or_default()
            .trim()
            .to_lowercase();
        if verses.iter().any(|(seen, _)| *seen == name) {
            continue;
        }
        let mut lines = Vec::new();
        for slide in children(verse, "lines") {
            let read = slide_lines(slide, &mut draft.chorded);
            if read.is_empty() {
                continue;
            }
            if !lines.is_empty() {
                lines.push(String::new());
            }
            lines.extend(read);
        }
        verses.push((name, lines));
    }
    let order: Vec<String> = words(&["verseOrder"])
        .first()
        .map_or_default(|order| order.split_whitespace().map(str::to_lowercase).collect());
    let ordered: Vec<&(String, Vec<String>)> = order
        .iter()
        .filter_map(|name| verses.iter().find(|(seen, _)| seen == name))
        .collect();
    let in_order = if ordered.is_empty() {
        verses.iter().collect()
    } else {
        ordered
    };
    draft.sections = in_order
        .into_iter()
        .filter(|(_, lines)| !lines.is_empty())
        .map(|(name, lines)| (heading(name), lines.clone()))
        .collect();
    if draft.title.is_empty() || draft.sections.is_empty() {
        return Err(ImportError::NotOpenLyrics);
    }
    draft.into_song(id)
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
        .map(|line| {
            line.split_whitespace()
                .collect::<Vec<_>>()
                .join(" ")
                .replace("] ", "]")
        })
        .filter(|line| !without_chords(line).is_empty())
        .collect()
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
