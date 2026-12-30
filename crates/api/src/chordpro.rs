//! Reads a `ChordPro` song: `{title: …}` and the other directives, words with chords in square
//! brackets, and parts marked by `{start_of_verse}` and the like or named by a `{comment: …}`.
//! The words become the song's slides, and the chords are kept beside them for the stage screen.

use crate::songselect::{Draft, ImportError};

/// True when a line is a directive only `ChordPro` writes, so a `SongSelect` lyrics file never
/// reads as one.
pub(crate) fn is_chordpro(text: &str) -> bool {
    text.lines().filter_map(directive).any(|(name, _)| {
        matches!(name.as_str(), "title" | "t" | "soc" | "sov" | "sob")
            || name.starts_with("start_of_")
    })
}

/// Splits `{name: value}` or `{name value}` into its lowercase name and its value.
fn directive(line: &str) -> Option<(String, &str)> {
    let inner = line.trim().strip_prefix('{')?.strip_suffix('}')?.trim();
    let (name, value) = inner
        .split_once(':')
        .or_else(|| inner.split_once(char::is_whitespace))
        .unwrap_or((inner, ""));
    Some((name.trim().to_lowercase(), value.trim()))
}

pub(crate) fn chordpro(text: &str) -> Result<Draft, ImportError> {
    let mut draft = Draft {
        chorded: true,
        ..Draft::default()
    };
    let mut authors: Vec<&str> = Vec::new();
    let mut parts = Parts::default();
    for line in text.lines() {
        if line.trim_start().starts_with('#') {
            continue;
        }
        let Some((name, value)) = directive(line) else {
            parts.line(line);
            continue;
        };
        match name.as_str() {
            "title" | "t" if draft.title.is_empty() => value.clone_into(&mut draft.title),
            "artist" | "composer" | "lyricist"
                if !value.is_empty() && !authors.contains(&value) =>
            {
                authors.push(value);
            }
            "copyright" => {
                draft.copyright.get_or_insert_with(|| value.to_owned());
            }
            "ccli" => {
                draft.ccli.get_or_insert_with(|| value.to_owned());
            }
            "comment" | "c" | "comment_italic" | "ci" | "comment_box" | "cb" | "highlight" => {
                parts.name_next(value);
            }
            "chorus" => parts.repeat_chorus(),
            "soc" => parts.open("chorus", value),
            "sov" => parts.open("verse", value),
            "sob" => parts.open("bridge", value),
            "sot" | "sog" => parts.open("tab", value),
            "eoc" | "eov" | "eob" | "eot" | "eog" => parts.close(),
            _ => {
                if let Some(kind) = name.strip_prefix("start_of_") {
                    parts.open(kind, value);
                } else if name.starts_with("end_of_") {
                    parts.close();
                }
            }
        }
    }
    parts.finish();
    if draft.title.trim().is_empty() || parts.done.is_empty() {
        return Err(ImportError::NotChordPro);
    }
    if !authors.is_empty() {
        draft.author = Some(authors.join(", "));
    }
    draft.sections = parts.done;
    Ok(draft)
}

/// The song's parts as they are read: the one being filled, and those already finished.
#[derive(Default)]
struct Parts {
    done: Vec<(String, Vec<String>)>,
    current: Option<(String, Vec<String>)>,
    next_name: Option<String>,
    inside: bool,
    skipping: bool,
    verses: usize,
}

impl Parts {
    /// Words inside a `{start_of_…}` keep their blank lines as slide breaks; outside one, a blank
    /// line ends the part.
    fn line(&mut self, line: &str) {
        if self.skipping {
            return;
        }
        if line.trim().is_empty() {
            match &mut self.current {
                Some((_, lines)) if self.inside => {
                    if lines.last().is_some_and(|last| !last.is_empty()) {
                        lines.push(String::new());
                    }
                }
                _ => self.finish(),
            }
            return;
        }
        if without_chords(line).is_empty() {
            return;
        }
        if self.current.is_none() {
            let name = self.next_name.take().unwrap_or_else(|| self.next_verse());
            self.current = Some((name, Vec::new()));
        }
        if let Some((_, lines)) = &mut self.current {
            lines.push(line.trim().to_owned());
        }
    }

    fn next_verse(&mut self) -> String {
        self.verses += 1;
        format!("Verse {}", self.verses)
    }

    fn name_next(&mut self, name: &str) {
        if self.inside || name.is_empty() {
            return;
        }
        self.finish();
        self.next_name = Some(name.to_owned());
    }

    fn open(&mut self, kind: &str, label: &str) {
        self.finish();
        self.inside = true;
        let name = match (kind, label_in(label)) {
            ("verse" | "chorus" | "bridge" | "part", label) if !label.is_empty() => {
                label.to_owned()
            }
            ("verse" | "part", _) => self.next_verse(),
            ("chorus", _) => "Chorus".to_owned(),
            ("bridge", _) => "Bridge".to_owned(),
            _ => {
                self.skipping = true;
                return;
            }
        };
        self.current = Some((name, Vec::new()));
    }

    fn close(&mut self) {
        self.finish();
        self.inside = false;
        self.skipping = false;
    }

    /// `{chorus}` sings the last chorus again.
    fn repeat_chorus(&mut self) {
        self.finish();
        if let Some(chorus) = self
            .done
            .iter()
            .rev()
            .find(|(name, _)| name.to_lowercase().starts_with("chorus"))
            .cloned()
        {
            self.done.push(chorus);
        }
    }

    fn finish(&mut self) {
        if let Some((name, mut lines)) = self.current.take() {
            while lines.last().is_some_and(String::is_empty) {
                lines.pop();
            }
            if !lines.is_empty() {
                self.done.push((name, lines));
            }
        }
    }
}

/// The name in a part's value: all of it, or the `label` when it's written `label="Verse 1"`.
fn label_in(value: &str) -> &str {
    match value.split_once("label=") {
        Some((_, label)) => match label.chars().next() {
            Some(quote @ ('"' | '\'')) => label.split(quote).nth(1).unwrap_or_default(),
            _ => label.split_whitespace().next().unwrap_or_default(),
        },
        None => value,
    }
}

/// A line's words with each `[chord]` taken out and the spaces left behind closed up.
#[must_use]
pub fn without_chords(line: &str) -> String {
    let mut words = String::new();
    let mut rest = line;
    while let Some(open) = rest.find('[') {
        words.push_str(&rest[..open]);
        rest = rest[open..]
            .find(']')
            .map_or("", |close| &rest[open + close + 1..]);
    }
    words.push_str(rest);
    words.split_whitespace().collect::<Vec<_>>().join(" ")
}
