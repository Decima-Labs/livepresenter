//! Splits a passage into slides that fit a theme, each labelled with the verses it shows.

use std::num::NonZeroU8;

use livepresenter_api::SlideText;
use livepresenter_api::library::{BibleId, Passage, Slide};
use livepresenter_api::theme::{CANVAS_HEIGHT, CANVAS_WIDTH, LINE_SPACING, Theme};

use super::books;

pub const THEME: &str = "bible-verse";
/// An average English character's width as a share of the font size, set wide enough that a
/// line of wide letters still fits: 72-pixel Source Serif across 1520 pixels holds 36.
const CHAR_WIDTH: f32 = 0.59;
/// The label and the blank line above it.
const LABEL_LINES: usize = 2;

/// How much of a passage one slide in a theme holds.
#[derive(Debug, Clone, Copy)]
struct Fit {
    line_chars: usize,
    lines: usize,
}

impl Fit {
    #[allow(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        clippy::cast_precision_loss
    )]
    fn of(theme: &Theme) -> Self {
        let size = f32::from(theme.text.size.get());
        let margin = 2.0 * f32::from(theme.text.margin.get());
        let width = CANVAS_WIDTH as f32 - margin;
        let height = CANVAS_HEIGHT as f32 - margin;
        Self {
            line_chars: ((width / (size * CHAR_WIDTH)) as usize).max(1),
            lines: ((height / (size * LINE_SPACING)) as usize)
                .saturating_sub(LABEL_LINES)
                .max(1),
        }
    }
}

#[derive(Debug, Clone, Default)]
struct Page {
    words: String,
    lines: usize,
    line_chars: usize,
    first: u16,
    last: u16,
    verses: u8,
}

impl Page {
    fn is_empty(&self) -> bool {
        self.words.is_empty()
    }

    /// The page with `word` added, if it still fits.
    fn with(&self, fit: Fit, word: &str, verse: u16) -> Option<Self> {
        let chars = word.chars().count();
        let mut next = self.clone();
        if next.is_empty() {
            next.lines = 1 + (chars.saturating_sub(1)) / fit.line_chars;
            next.line_chars = chars;
            next.first = verse;
            next.verses = 1;
            next.words.push_str(word);
        } else {
            if verse != next.last {
                next.verses = next.verses.saturating_add(1);
            }
            if next.line_chars + 1 + chars <= fit.line_chars {
                next.line_chars += 1 + chars;
            } else {
                next.lines += 1 + (chars.saturating_sub(1)) / fit.line_chars;
                next.line_chars = chars;
            }
            next.words.push(' ');
            next.words.push_str(word);
        }
        next.last = verse;
        (next.lines <= fit.lines).then_some(next)
    }

    fn with_all(&self, fit: Fit, words: &[&str], verse: u16) -> Option<Self> {
        words
            .iter()
            .try_fold(self.clone(), |page, word| page.with(fit, word, verse))
    }
}

/// The slides a passage opens as, or None when the chapter lacks the verses it names.
pub fn slides(
    bible: &BibleId,
    passage: &Passage,
    per_slide: Option<NonZeroU8>,
    theme: &Theme,
    chapter: &[Box<str>],
) -> Option<Vec<Slide>> {
    let fit = Fit::of(theme);
    let (first, last) = match passage.verses {
        Some(verses) => (verses.first.get(), verses.last.get()),
        None => (1, u16::try_from(chapter.len()).ok()?),
    };
    if usize::from(last) > chapter.len() {
        return None;
    }
    let verses: Vec<(u16, &str)> = (first..=last)
        .filter_map(|n| {
            let text = chapter.get(usize::from(n) - 1)?;
            (!text.is_empty()).then_some((n, &**text))
        })
        .collect();
    if verses.is_empty() {
        return None;
    }
    // A slide of one verse is labelled with it, so its number would say the same twice.
    let numbered = verses.len() > 1 && per_slide.is_none_or(|n| n.get() > 1);
    let mut pages = Vec::new();
    let mut page = Page::default();
    for (n, text) in verses {
        if per_slide.is_some_and(|max| page.verses >= max.get()) {
            pages.push(std::mem::take(&mut page));
        }
        let number = n.to_string();
        let words: Vec<&str> = numbered
            .then_some(number.as_str())
            .into_iter()
            .chain(text.split(' '))
            .collect();
        if let Some(next) = page.with_all(fit, &words, n) {
            page = next;
            continue;
        }
        if !page.is_empty() {
            pages.push(std::mem::take(&mut page));
        }
        for word in words {
            if let Some(next) = page.with(fit, word, n) {
                page = next;
            } else {
                pages.push(std::mem::take(&mut page));
                page = page.with(fit, word, n)?;
            }
        }
    }
    pages.push(page);
    pages
        .into_iter()
        .map(|page| {
            let text = format!(
                "{}\n\n{}",
                page.words,
                label(bible, passage, page.first, page.last)
            );
            Some(Slide::Text {
                text: SlideText::try_from(text).ok()?,
                theme: theme.id.clone(),
                background: None,
                chords: None,
                copyright: None,
            })
        })
        .collect()
}

/// Names the verses a slide shows, such as "John 3:16-17 KJV".
fn label(bible: &BibleId, passage: &Passage, first: u16, last: u16) -> String {
    let verses = if first == last {
        first.to_string()
    } else {
        format!("{first}-{last}")
    };
    format!(
        "{} {}:{verses} {}",
        books::name(passage.book),
        passage.chapter.get(),
        bible.to_string().to_uppercase()
    )
}
