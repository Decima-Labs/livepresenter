//! Words someone looks for: each matches a word that starts with it, ignoring case, punctuation
//! apostrophes and accents, so "lords" finds "LORD’S", "love" finds "loved" and "amo" finds "amó".

use livepresenter_api::bible::SEARCH_WORDS_MAX;
use unicode_normalization::UnicodeNormalization;
use unicode_normalization::char::is_combining_mark;

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum SearchError {
    #[error("there are no words to look for: give one or more, such as love one another")]
    NoWords,
    #[error("a search looks for at most {SEARCH_WORDS_MAX} words")]
    TooManyWords,
}

pub struct Wanted {
    words: Vec<String>,
    /// Every wanted word is ASCII, so a plain lyric can be scanned in bytes.
    ascii: bool,
}

impl Wanted {
    /// # Errors
    /// There are no words, or too many.
    pub fn parse(words: &str) -> Result<Self, SearchError> {
        let mut wanted: Vec<String> = Vec::new();
        for word in split(words) {
            let word: String = fold(word).collect();
            if !wanted.contains(&word) {
                wanted.push(word);
            }
        }
        if wanted.is_empty() {
            return Err(SearchError::NoWords);
        }
        if wanted.len() > SEARCH_WORDS_MAX {
            return Err(SearchError::TooManyWords);
        }
        let ascii = wanted.iter().all(|word| word.is_ascii());
        Ok(Self {
            words: wanted,
            ascii,
        })
    }

    /// Whether `text` has a word starting with each wanted word.
    ///
    /// ASCII text is scanned once, in bytes. Anything else is split and folded, which matches
    /// the same words, accents and apostrophes included.
    pub fn in_text(&self, text: &str) -> bool {
        if self.ascii
            && let Some(found) = ascii_holds(&self.words, text.as_bytes())
        {
            return found;
        }
        self.words
            .iter()
            .all(|want| split(text).any(|word| starts_with(word, want)))
    }
}

/// Splits words at anything but a letter, digit, accent or apostrophe, so "Lord's" stays one word
/// and so does an "Ezechîas" whose accent is a mark of its own.
fn split(words: &str) -> impl Iterator<Item = &str> {
    words
        .split(|c: char| !c.is_alphanumeric() && !is_apostrophe(c) && !is_combining_mark(c))
        .filter(|word| word.chars().any(char::is_alphanumeric))
}

/// A word in lower case without its apostrophes or accents, so "Lord's", "LORD’S" and "lords"
/// match, and so do "Así", "ASÍ" and "asi" however the accent is written. Hangul comes apart into
/// its letters both sides alike, so a word still matches the start of a longer one.
fn fold(word: &str) -> impl Iterator<Item = char> {
    word.chars()
        .filter(|&c| !is_apostrophe(c))
        .flat_map(char::to_lowercase)
        .nfd()
        .filter(|&c| !is_combining_mark(c))
}

fn is_apostrophe(c: char) -> bool {
    matches!(c, '\'' | '\u{2019}')
}

/// Whether `word`, folded, starts with `want`, which already is.
fn starts_with(word: &str, want: &str) -> bool {
    let mut folded = fold(word);
    want.chars().all(|c| folded.next() == Some(c))
}

/// A letter, digit or straight apostrophe. A curly apostrophe or an accent is not ASCII, so that
/// text takes the slow path and folds the same way.
const fn is_ascii_word_byte(byte: u8) -> bool {
    byte.is_ascii_alphanumeric() || byte == b'\''
}

/// `Some` when `text` is ASCII: whether each wanted word is a prefix of one of its words.
/// `None` when a byte is not ASCII, so the caller folds the text instead.
fn ascii_holds(wants: &[String], text: &[u8]) -> Option<bool> {
    let mut found = [false; SEARCH_WORDS_MAX];
    let mut left = wants.len();
    if left == 0 {
        return Some(true);
    }
    if left > SEARCH_WORDS_MAX {
        return None;
    }
    let mut matched = [0; SEARCH_WORDS_MAX];
    let mut open = [true; SEARCH_WORDS_MAX];
    let mut in_word = false;
    for &byte in text {
        if !byte.is_ascii() {
            return None;
        }
        if !is_ascii_word_byte(byte) {
            in_word = false;
            continue;
        }
        if !in_word {
            matched = [0; SEARCH_WORDS_MAX];
            open = [true; SEARCH_WORDS_MAX];
            in_word = true;
        }
        if byte == b'\'' {
            continue;
        }
        let lower = byte.to_ascii_lowercase();
        for (n, want) in wants.iter().enumerate() {
            if advance(
                n,
                lower,
                want.as_bytes(),
                &mut matched,
                &mut open,
                &mut found,
            ) {
                left = left.saturating_sub(1);
                if left == 0 {
                    return Some(true);
                }
            }
        }
    }
    Some(false)
}

/// Moves one wanted word forward by `lower`. True when that byte completes it.
fn advance(
    n: usize,
    lower: u8,
    want: &[u8],
    matched: &mut [usize; SEARCH_WORDS_MAX],
    open: &mut [bool; SEARCH_WORDS_MAX],
    found: &mut [bool; SEARCH_WORDS_MAX],
) -> bool {
    if found.get(n).copied() != Some(false) || open.get(n).copied() != Some(true) {
        return false;
    }
    if want.is_empty() {
        mark_found(found, open, n);
        return true;
    }
    let Some(at) = matched.get(n).copied() else {
        return false;
    };
    match want.get(at) {
        Some(&expected) if expected == lower => {
            let next = at.saturating_add(1);
            if let Some(slot) = matched.get_mut(n) {
                *slot = next;
            }
            if next == want.len() {
                mark_found(found, open, n);
                true
            } else {
                false
            }
        }
        _ => {
            if let Some(slot) = open.get_mut(n) {
                *slot = false;
            }
            false
        }
    }
}

fn mark_found(found: &mut [bool; SEARCH_WORDS_MAX], open: &mut [bool; SEARCH_WORDS_MAX], n: usize) {
    if let Some(slot) = found.get_mut(n) {
        *slot = true;
    }
    if let Some(slot) = open.get_mut(n) {
        *slot = false;
    }
}
