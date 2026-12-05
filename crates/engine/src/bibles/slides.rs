//! Splits a passage into slides that fit a theme, each labelled with the verses it shows. A part
//! of a passage that doesn't run straight on from the one before starts a slide of its own.

use std::num::NonZeroU8;

use livepresenter_api::SlideText;
use livepresenter_api::library::{BibleId, ParallelLayout, Passage, Slide};

use super::Chapters;
use livepresenter_api::theme::{CANVAS_HEIGHT, LINE_SPACING, Position, Theme};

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
        let width = crate::render::canvas().0 as f32 - margin;
        // Words set at the bottom keep to the lower third, so a passage splits rather than climbing the screen.
        let height = match theme.text.position {
            Position::Bottom => CANVAS_HEIGHT as f32 / 3.0 - f32::from(theme.text.margin.get()),
            Position::Top | Position::Middle => CANVAS_HEIGHT as f32 - margin,
        };
        Self {
            line_chars: ((width / (size * CHAR_WIDTH)) as usize).max(1),
            lines: ((height / (size * LINE_SPACING)) as usize)
                .saturating_sub(LABEL_LINES)
                .max(1),
        }
    }

    /// What each translation's share of a slide holds: half its width with a margin between the
    /// columns, or half its lines less the blank line between the two.
    fn shared(self, theme: &Theme, layout: ParallelLayout) -> Self {
        let margin = usize::from(theme.text.margin.get());
        let gap =
            margin * self.line_chars / (crate::render::canvas().0 as usize - 2 * margin).max(1);
        match layout {
            ParallelLayout::SideBySide => Self {
                line_chars: (self.line_chars.saturating_sub(gap) / 2).max(1),
                ..self
            },
            ParallelLayout::Stacked => Self {
                lines: (self.lines.saturating_sub(1) / 2).max(1),
                ..self
            },
        }
    }
}

/// A verse's place: its chapter, then its number.
type At = (u16, u16);

#[derive(Debug, Clone, Default)]
struct Page {
    words: String,
    lines: usize,
    line_chars: usize,
    first: At,
    last: At,
    verses: u8,
}

impl Page {
    fn is_empty(&self) -> bool {
        self.words.is_empty()
    }

    /// The page with `word` added, if it still fits.
    fn with(&self, fit: Fit, word: &str, verse: At) -> Option<Self> {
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

    fn with_all(&self, fit: Fit, words: &[&str], verse: At) -> Option<Self> {
        words
            .iter()
            .try_fold(self.clone(), |page, word| page.with(fit, word, verse))
    }
}

/// A verse a passage names: the run of slides it's set in, its place and its words.
type Named<'a> = (usize, At, &'a str);

/// The verses a passage names that have words, in the order its parts are read, or None when the
/// translation lacks a chapter or verse it names. A part starts a new run of slides unless it
/// carries straight on from the end of the chapter before, as John 4:1-2 does after John
/// 3:16-36.
fn named<'a>(passage: &Passage, chapter: Chapters<'a>) -> Option<Vec<Named<'a>>> {
    let mut named = Vec::new();
    let mut run = 0;
    let mut before: Option<(u16, bool)> = None;
    for part in passage.parts() {
        let at = part.chapter.get();
        let verses = chapter(at)?;
        let (first, last) = match part.verses {
            Some(verses) => (verses.first.get(), verses.last.get()),
            None => (1, u16::try_from(verses.len()).ok()?),
        };
        if usize::from(last) > verses.len() {
            return None;
        }
        if let Some((chapter_before, ended)) = before
            && !(ended && first == 1 && at == chapter_before + 1)
        {
            run += 1;
        }
        before = Some((at, usize::from(last) >= verses.len()));
        named.extend((first..=last).filter_map(|n| {
            let text = verses.get(usize::from(n) - 1)?;
            (!text.is_empty()).then_some((run, (at, n), &**text))
        }));
    }
    Some(named)
}

/// Whether two verses could share a slide: they sit in the same run, which a passage such as
/// Romans 5:8; 6:23 never has.
fn shares_a_slide(runs: impl Iterator<Item = usize> + Clone) -> bool {
    runs.clone().zip(runs.skip(1)).any(|(one, two)| one == two)
}

/// A verse's words, led by its number when the slide numbers its verses: its chapter too when
/// it's the first of a chapter after another on the slide, such as "4:1".
fn words(numbered: bool, (chapter, n): At, turned: bool, text: &str) -> Vec<String> {
    if text.is_empty() {
        return Vec::new();
    }
    numbered
        .then(|| {
            if turned {
                format!("{chapter}:{n}")
            } else {
                n.to_string()
            }
        })
        .into_iter()
        .chain(text.split(' ').map(str::to_owned))
        .collect()
}

/// Two translations of a passage on each slide, kept verse for verse together: a verse too long
/// for one slide is cut into as many even parts in both as the longer one needs.
pub fn parallel(
    [
        (first, first_book, first_chapter),
        (second, second_book, second_chapter),
    ]: [(&BibleId, &str, Chapters<'_>); 2],
    passage: &Passage,
    per_slide: Option<NonZeroU8>,
    theme: &Theme,
    layout: ParallelLayout,
) -> Option<Vec<Slide>> {
    let fit = Fit::of(theme).shared(theme, layout);
    let one = named(passage, first_chapter)?;
    let two = named(passage, second_chapter)?;
    let mut verses: Vec<(usize, At)> = one
        .iter()
        .chain(&two)
        .map(|(run, at, _)| (*run, *at))
        .collect();
    verses.sort_unstable();
    verses.dedup();
    if verses.is_empty() {
        return None;
    }
    let text_of = |list: &[Named<'_>], n| {
        list.iter()
            .find_map(|(_, at, text)| (*at == n).then_some(*text))
            .unwrap_or_default()
            .to_owned()
    };
    let numbered =
        shares_a_slide(verses.iter().map(|(run, _)| *run)) && per_slide.is_none_or(|n| n.get() > 1);
    let mut pages: Vec<[Page; 2]> = Vec::new();
    let mut page = [Page::default(), Page::default()];
    let add = |page: &[Page; 2], parts: &[Vec<String>; 2], n| -> Option<[Page; 2]> {
        let with = |page: &Page, part: &[String]| {
            if part.is_empty() {
                let mut kept = page.clone();
                kept.first = if kept.is_empty() { n } else { kept.first };
                kept.last = n;
                return Some(kept);
            }
            let refs: Vec<&str> = part.iter().map(String::as_str).collect();
            page.with_all(fit, &refs, n)
        };
        Some([with(&page[0], &parts[0])?, with(&page[1], &parts[1])?])
    };
    let mut before: Option<(usize, At)> = None;
    for (run, n) in verses {
        let fresh = before.is_some_and(|(was, _)| was != run);
        let turned = before.is_some_and(|(was, (chapter, _))| was == run && chapter != n.0);
        before = Some((run, n));
        let started = !page[0].is_empty() || !page[1].is_empty();
        if started
            && (fresh
                || per_slide.is_some_and(|max| page[0].verses.max(page[1].verses) >= max.get()))
        {
            pages.push(std::mem::take(&mut page));
        }
        let whole = [
            words(numbered, n, turned, &text_of(&one, n)),
            words(numbered, n, turned, &text_of(&two, n)),
        ];
        if let Some(next) = add(&page, &whole, n) {
            page = next;
            continue;
        }
        if !page[0].is_empty() || !page[1].is_empty() {
            pages.push(std::mem::take(&mut page));
        }
        let most = whole[0].len().max(whole[1].len());
        let cut = (1..=most).find_map(|count| {
            let parts: Vec<[Vec<String>; 2]> = (0..count)
                .map(|at| whole.clone().map(|list| even(&list, at, count)))
                .collect();
            parts
                .iter()
                .map(|part| add(&[Page::default(), Page::default()], part, n))
                .collect::<Option<Vec<[Page; 2]>>>()
        })?;
        let (last, rest) = cut.split_last()?;
        pages.extend(rest.iter().cloned());
        page.clone_from(last);
    }
    pages.push(page);
    pages
        .iter()
        .map(|pages| {
            paired(
                pages,
                [(first, first_book), (second, second_book)],
                theme,
                layout,
            )
        })
        .collect()
}

/// The slide a page of two translations makes, labelled as the layout sets them.
fn paired(
    pages: &[Page; 2],
    [(first, first_book), (second, second_book)]: [(&BibleId, &str); 2],
    theme: &Theme,
    layout: ParallelLayout,
) -> Option<Slide> {
    let [one, two] = pages;
    let (from, to) = (one.first.min(two.first), one.last.max(two.last));
    let named = label(first_book, first, from, to);
    let (text, beside) = match layout {
        ParallelLayout::SideBySide => (
            format!("{}\n\n{named}", one.words),
            Some(
                SlideText::try_from(format!(
                    "{}\n\n{}",
                    two.words,
                    label(second_book, second, from, to)
                ))
                .ok()?,
            ),
        ),
        // One label under both, naming the translations in the order they're set.
        ParallelLayout::Stacked => (
            format!(
                "{}\n\n{}\n\n{named} · {}",
                one.words,
                two.words,
                second.to_string().to_uppercase()
            ),
            None,
        ),
    };
    Some(Slide::Text {
        text: SlideText::try_from(text).ok()?,
        theme: theme.id.clone(),
        background: None,
        chords: None,
        items: None,
        beside,
        translation: None,
        copyright: None,
        transition: None,
    })
}

/// The `at`th of `count` nearly even runs of `words`.
fn even(words: &[String], at: usize, count: usize) -> Vec<String> {
    let start = words.len() * at / count;
    let end = words.len() * (at + 1) / count;
    words.get(start..end).unwrap_or_default().to_vec()
}

/// The slides a passage opens as, or None when the translation lacks the verses it names.
pub fn slides(
    bible: &BibleId,
    book: &str,
    passage: &Passage,
    per_slide: Option<NonZeroU8>,
    theme: &Theme,
    chapter: Chapters<'_>,
) -> Option<Vec<Slide>> {
    let fit = Fit::of(theme);
    let verses = named(passage, chapter)?;
    if verses.is_empty() {
        return None;
    }
    // A slide of one verse is labelled with it, so its number would say the same twice.
    let numbered = shares_a_slide(verses.iter().map(|(run, _, _)| *run))
        && per_slide.is_none_or(|n| n.get() > 1);
    let mut pages = Vec::new();
    let mut page = Page::default();
    let mut before: Option<(usize, At)> = None;
    for (run, n, text) in verses {
        let fresh = before.is_some_and(|(was, _)| was != run);
        let turned = before.is_some_and(|(was, (chapter, _))| was == run && chapter != n.0);
        before = Some((run, n));
        if !page.is_empty() && (fresh || per_slide.is_some_and(|max| page.verses >= max.get())) {
            pages.push(std::mem::take(&mut page));
        }
        let owned = words(numbered, n, turned, text);
        let words: Vec<&str> = owned.iter().map(String::as_str).collect();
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
                label(book, bible, page.first, page.last)
            );
            Some(Slide::Text {
                text: SlideText::try_from(text).ok()?,
                theme: theme.id.clone(),
                background: None,
                chords: None,
                items: None,
                beside: None,
                translation: None,
                copyright: None,
                transition: None,
            })
        })
        .collect()
}

/// Names the verses a slide shows, such as "John 3:16-17 KJV" or "John 3:36-4:2 KJV", by the
/// translation's own name for the book, so a Korean one reads "요한복음 3:16-17 KOR".
fn label(book: &str, bible: &BibleId, (chapter, first): At, (to, last): At) -> String {
    let verses = if (chapter, first) == (to, last) {
        format!("{chapter}:{first}")
    } else if chapter == to {
        format!("{chapter}:{first}-{last}")
    } else {
        format!("{chapter}:{first}-{to}:{last}")
    };
    format!("{book} {verses} {}", bible.to_string().to_uppercase())
}
