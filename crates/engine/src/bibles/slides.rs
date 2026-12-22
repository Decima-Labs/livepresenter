//! Splits a passage into slides that fit a theme, each labelled with the verses it shows. A part
//! of a passage that doesn't run straight on from the one before starts a slide of its own.

use std::num::NonZeroU8;

use livepresenter_api::SlideText;
use livepresenter_api::library::{BibleId, ParallelLayout, Passage, Slide};

use super::Chapters;
use super::format::{self, printed};
use livepresenter_api::layouts::{Content, Items};
use livepresenter_api::theme::{CANVAS_HEIGHT, LineSpacing, Position, Theme};
use unicode_normalization::char::is_combining_mark;

pub const THEME: &str = "bible-verse";
/// An average English character's width in hundredths of the font size, set wide enough that a
/// line of wide letters still fits: 72-pixel Source Serif across 1520 pixels holds 36.
const CHAR_WIDTH: usize = 59;
/// A Chinese, Japanese or Korean character fills a square of the font's size.
const WIDE_WIDTH: usize = 100;
/// The label and the blank line above it.
const LABEL_LINES: usize = 2;
/// What can't start a line, besides marks that combine: closing marks, Thai and Lao vowels
/// written after their letter, and the Tibetan mark that ends a syllable.
const NEVER_FIRST: &str = "\u{f0b}、。，．・：；？！）］｝」』】〉》〕”’…々ー,.;:?!)]}»ะาำๅะາຳ";
/// What can't end one: opening marks, Thai and Lao vowels written before their letter, and the
/// Burmese and Khmer signs that stack the next letter under.
const NEVER_LAST: &str = "\u{1039}\u{17d2}（［｛「『【〈《〔“‘([{«เแโใไເແໂໃໄ";

/// How much of a passage one slide in a theme holds.
#[derive(Debug, Clone, Copy)]
struct Fit {
    /// A line's width in hundredths of the font size.
    line: usize,
    lines: usize,
    /// The theme sets the words in a box of its own, which columns share.
    boxed: bool,
}

impl Fit {
    #[allow(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        clippy::cast_precision_loss
    )]
    fn of(theme: &Theme) -> Self {
        let items = theme.items.as_ref().map_or(&[][..], Items::items);
        let boxed = items.iter().find_map(|item| match item.content {
            Content::Words { style } => Some((item.frame, style)),
            _ => None,
        });
        let mut size = theme.text.size;
        let mut spacing = theme.text.spacing();
        let (width, height) = if let Some((frame, style)) = boxed {
            size = style.size.unwrap_or(size);
            spacing = style.line_spacing.map_or(spacing, LineSpacing::factor);
            (f32::from(frame.width), f32::from(frame.height))
        } else {
            let margin = f32::from(theme.text.margin.get());
            // Words set at the bottom keep to the lower third, so a passage splits rather than climbing the screen.
            let height = match theme.text.position {
                Position::Bottom => CANVAS_HEIGHT as f32 / 3.0 - margin,
                Position::Top | Position::Middle => CANVAS_HEIGHT as f32 - 2.0 * margin,
            };
            (crate::render::canvas().0 as f32 - 2.0 * margin, height)
        };
        let size = f32::from(size.get());
        Self {
            line: ((width / size * 100.0) as usize).max(1),
            lines: ((height / (size * spacing)) as usize)
                .saturating_sub(LABEL_LINES)
                .max(1),
            boxed: boxed.is_some(),
        }
    }

    /// What each translation's share of a slide holds: half its width with a margin between the
    /// columns, or half its lines less the blank line between the two. In a box the second column
    /// goes under the first, each with its label.
    fn shared(self, theme: &Theme, layout: ParallelLayout) -> Self {
        let margin = usize::from(theme.text.margin.get());
        let gap = margin * self.line / (crate::render::canvas().0 as usize - 2 * margin).max(1);
        match layout {
            ParallelLayout::SideBySide if self.boxed => Self {
                lines: (self.lines.saturating_sub(1 + LABEL_LINES) / 2).max(1),
                ..self
            },
            ParallelLayout::SideBySide => Self {
                line: (self.line.saturating_sub(gap) / 2).max(1),
                ..self
            },
            ParallelLayout::Stacked => Self {
                lines: (self.lines.saturating_sub(1) / 2).max(1),
                ..self
            },
        }
    }
}

/// A verse's place: its chapter, then its number, then the last number joined with it.
type At = (u16, u16, u16);

/// A word, or a piece of one in a script without spaces that's wider than a line, which `glued`
/// pieces follow without a space.
#[derive(Debug, Clone)]
struct Word {
    text: String,
    glued: bool,
}

fn width(c: char) -> usize {
    match c {
        c if is_combining_mark(c) => 0,
        '\u{1100}'..='\u{115f}'
        | '\u{2e80}'..='\u{a4cf}'
        | '\u{ac00}'..='\u{d7a3}'
        | '\u{f900}'..='\u{faff}'
        | '\u{fe30}'..='\u{fe6f}'
        | '\u{ff00}'..='\u{ff60}'
        | '\u{ffe0}'..='\u{ffe6}'
        | '\u{20000}'..='\u{3fffd}' => WIDE_WIDTH,
        _ => CHAR_WIDTH,
    }
}

/// Whether a line may break beside this character with no space there: it's of a script written
/// without them, or the Tibetan mark between syllables.
fn unspaced(c: char) -> bool {
    matches!(
        c,
        '\u{e00}'..='\u{eff}'
            | '\u{f0b}'
            | '\u{1000}'..='\u{109f}'
            | '\u{1780}'..='\u{17ff}'
            | '\u{2e80}'..='\u{312f}'
            | '\u{31a0}'..='\u{a4cf}'
            | '\u{f900}'..='\u{faff}'
            | '\u{fe30}'..='\u{fe6f}'
            | '\u{ff00}'..='\u{ff9f}'
            | '\u{20000}'..='\u{3fffd}'
    )
}

/// Adds a word. One wider than a line is cut where its script lets a line break without a space;
/// a word of a script with spaces stays whole, since the renderer shrinks it to fit.
fn push_word(words: &mut Vec<Word>, line: usize, word: &str) {
    if word.chars().map(width).sum::<usize>() <= line {
        words.push(Word {
            text: word.to_owned(),
            glued: false,
        });
        return;
    }
    let mut before: Option<char> = None;
    for c in word.chars() {
        let kept = before.is_some_and(|before| {
            is_combining_mark(c)
                || NEVER_FIRST.contains(c)
                || NEVER_LAST.contains(before)
                || !(unspaced(before) || unspaced(c))
        });
        match words.last_mut() {
            Some(piece) if kept => piece.text.push(c),
            _ => words.push(Word {
                text: c.to_string(),
                glued: before.is_some(),
            }),
        }
        before = Some(c);
    }
}

#[derive(Debug, Clone, Default)]
struct Page {
    words: String,
    lines: usize,
    /// How much of the last line is taken.
    line: usize,
    first: At,
    last: At,
    verses: u8,
}

impl Page {
    fn is_empty(&self) -> bool {
        self.words.is_empty()
    }

    /// The page with `word` added, if it still fits; an empty page takes any.
    fn with(&self, fit: Fit, word: &Word, verse: At) -> Option<Self> {
        let wide: usize = word.text.chars().map(width).sum();
        // The renderer may still break one wider than a line at a dash.
        let tall = wide.div_ceil(fit.line).max(1);
        let mut next = self.clone();
        if next.is_empty() {
            next.lines = tall;
            next.line = wide;
            next.first = verse;
            next.verses = 1;
        } else {
            if verse != next.last {
                next.verses = next.verses.saturating_add(1);
            }
            let space = if word.glued { 0 } else { CHAR_WIDTH };
            if next.line + space + wide <= fit.line {
                next.line += space + wide;
            } else {
                next.lines += tall;
                next.line = wide;
            }
            if !word.glued {
                next.words.push(' ');
            }
        }
        next.words.push_str(&word.text);
        next.last = verse;
        (self.is_empty() || next.lines <= fit.lines).then_some(next)
    }

    fn with_all(&self, fit: Fit, words: &[Word], verse: At) -> Option<Self> {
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
            let text = format::words(verses, n)?;
            Some((run, (at, n, printed(verses, n).1), text))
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
fn words(fit: Fit, numbered: bool, at: At, turned: bool, text: &str) -> Vec<Word> {
    let mut words = Vec::new();
    if text.is_empty() {
        return words;
    }
    if numbered {
        let (chapter, first, last) = at;
        let mut number = if turned {
            format!("{chapter}:{first}")
        } else {
            first.to_string()
        };
        if last > first {
            number = format!("{number}-{last}");
        }
        words.push(Word {
            text: number,
            glued: false,
        });
    }
    for word in text.split(' ') {
        push_word(&mut words, fit.line, word);
    }
    words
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
    // Where only one translation joins a verse with the next, the slide's label takes both in.
    verses.sort_unstable();
    verses.reverse();
    verses.dedup_by_key(|(run, (chapter, n, _))| (*run, *chapter, *n));
    verses.reverse();
    if verses.is_empty() {
        return None;
    }
    let numbered =
        shares_a_slide(verses.iter().map(|(run, _)| *run)) && per_slide.is_none_or(|n| n.get() > 1);
    let mut pages: Vec<[Page; 2]> = Vec::new();
    let mut page = [Page::default(), Page::default()];
    let words_of = |list: &[Named<'_>], (chapter, n, _): At, turned| {
        list.iter()
            .find(|(_, at, _)| (at.0, at.1) == (chapter, n))
            .map_or_else(Vec::new, |(_, at, text)| {
                words(fit, numbered, *at, turned, text)
            })
    };
    let add = |page: &[Page; 2], parts: &[Vec<Word>; 2], n| -> Option<[Page; 2]> {
        let with = |page: &Page, part: &[Word]| {
            if part.is_empty() {
                let mut kept = page.clone();
                kept.first = if kept.is_empty() { n } else { kept.first };
                kept.last = n;
                return Some(kept);
            }
            page.with_all(fit, part, n)
        };
        Some([with(&page[0], &parts[0])?, with(&page[1], &parts[1])?])
    };
    let mut before: Option<(usize, At)> = None;
    for (run, n) in verses {
        let fresh = before.is_some_and(|(was, _)| was != run);
        let turned = before.is_some_and(|(was, (chapter, _, _))| was == run && chapter != n.0);
        before = Some((run, n));
        let started = !page[0].is_empty() || !page[1].is_empty();
        if started
            && (fresh
                || per_slide.is_some_and(|max| page[0].verses.max(page[1].verses) >= max.get()))
        {
            pages.push(std::mem::take(&mut page));
        }
        let whole = [words_of(&one, n, turned), words_of(&two, n, turned)];
        if let Some(next) = add(&page, &whole, n) {
            page = next;
            continue;
        }
        if !page[0].is_empty() || !page[1].is_empty() {
            pages.push(std::mem::take(&mut page));
        }
        let most = whole[0].len().max(whole[1].len());
        let cut = (1..=most).find_map(|count| {
            let parts: Vec<[Vec<Word>; 2]> = (0..count)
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
    verses_slide(text, theme, beside)
}

/// A slide of verses in `theme`, with `beside` in a column to their right; none when the words
/// are more than a slide holds.
fn verses_slide(text: String, theme: &Theme, beside: Option<SlideText>) -> Option<Slide> {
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
        notes: None,
    })
}

/// The `at`th of `count` nearly even runs of `words`.
fn even(words: &[Word], at: usize, count: usize) -> Vec<Word> {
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
        let turned = before.is_some_and(|(was, (chapter, _, _))| was == run && chapter != n.0);
        before = Some((run, n));
        if !page.is_empty() && (fresh || per_slide.is_some_and(|max| page.verses >= max.get())) {
            pages.push(std::mem::take(&mut page));
        }
        let words = words(fit, numbered, n, turned, text);
        if let Some(next) = page.with_all(fit, &words, n) {
            page = next;
            continue;
        }
        if !page.is_empty() {
            pages.push(std::mem::take(&mut page));
        }
        for word in &words {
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
            verses_slide(text, theme, None)
        })
        .collect()
}

/// Names the verses a slide shows, such as "John 3:16-17 KJV" or "John 3:36-4:2 KJV", by the
/// translation's own name for the book, so a Korean one reads "요한복음 3:16-17 KOR".
fn label(book: &str, bible: &BibleId, (chapter, first, _): At, (to, _, last): At) -> String {
    let verses = if (chapter, first) == (to, last) {
        format!("{chapter}:{first}")
    } else if chapter == to {
        format!("{chapter}:{first}-{last}")
    } else {
        format!("{chapter}:{first}-{to}:{last}")
    };
    format!("{book} {verses} {}", bible.to_string().to_uppercase())
}
