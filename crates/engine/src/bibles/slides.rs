//! Splits a passage into slides that fit the bible-verse theme, each labelled with the verses it
//! shows.

use std::num::NonZeroU8;

use livepresenter_api::library::{BibleId, Passage, Slide};
use livepresenter_api::{SlideText, ThemeId};

use super::books;

pub const THEME: &str = "bible-verse";
/// What one line of the bible-verse theme holds: 72-pixel Source Serif across 1520 pixels sets
/// about 40 characters of English, fewer for a line of wide letters.
const LINE_CHARS: usize = 36;
/// It has room for seven lines; the label and the blank line above it take two.
const TEXT_LINES: usize = 5;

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
    fn with(&self, word: &str, verse: u16) -> Option<Self> {
        let chars = word.chars().count();
        let mut next = self.clone();
        if next.is_empty() {
            next.lines = 1 + (chars.saturating_sub(1)) / LINE_CHARS;
            next.line_chars = chars;
            next.first = verse;
            next.verses = 1;
            next.words.push_str(word);
        } else {
            if verse != next.last {
                next.verses = next.verses.saturating_add(1);
            }
            if next.line_chars + 1 + chars <= LINE_CHARS {
                next.line_chars += 1 + chars;
            } else {
                next.lines += 1 + (chars.saturating_sub(1)) / LINE_CHARS;
                next.line_chars = chars;
            }
            next.words.push(' ');
            next.words.push_str(word);
        }
        next.last = verse;
        (next.lines <= TEXT_LINES).then_some(next)
    }

    fn with_all(&self, words: &[&str], verse: u16) -> Option<Self> {
        words
            .iter()
            .try_fold(self.clone(), |page, word| page.with(word, verse))
    }
}

/// The slides a passage opens as, or None when the chapter lacks the verses it names.
pub fn slides(
    bible: &BibleId,
    passage: &Passage,
    per_slide: Option<NonZeroU8>,
    chapter: &[Box<str>],
) -> Option<Vec<Slide>> {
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
        if let Some(next) = page.with_all(&words, n) {
            page = next;
            continue;
        }
        if !page.is_empty() {
            pages.push(std::mem::take(&mut page));
        }
        for word in words {
            if let Some(next) = page.with(word, n) {
                page = next;
            } else {
                pages.push(std::mem::take(&mut page));
                page = page.with(word, n)?;
            }
        }
    }
    pages.push(page);
    let theme = ThemeId::try_from(THEME.to_owned()).ok()?;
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
                theme: theme.clone(),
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
