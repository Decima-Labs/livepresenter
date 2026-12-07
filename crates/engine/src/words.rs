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

pub struct Wanted(Vec<String>);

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
        Ok(Self(wanted))
    }

    /// Whether `text` has a word starting with each wanted word.
    pub fn in_text(&self, text: &str) -> bool {
        // A church's library is almost all ASCII English. Scanning those bytes once, without
        // splitting into strings or folding through NFD, keeps library search under the budget.
        if text.is_ascii() && self.0.iter().all(|want| want.is_ascii()) {
            return self
                .0
                .iter()
                .all(|want| ascii_has_prefix(text.as_bytes(), want.as_bytes()));
        }
        self.0
            .iter()
            .all(|want| split(text).any(|word| starts_with(word, want)))
    }
}

/// Whether an ASCII `text` has a word whose letters, lowercased and without apostrophes, start
/// with `want`, which is already folded that way.
fn ascii_has_prefix(text: &[u8], want: &[u8]) -> bool {
    let mut i = 0;
    while i < text.len() {
        while i < text.len() && !ascii_word_byte(text[i]) {
            i += 1;
        }
        if i >= text.len() {
            break;
        }
        let start = i;
        while i < text.len() && ascii_word_byte(text[i]) {
            i += 1;
        }
        if ascii_folded_starts_with(&text[start..i], want) {
            return true;
        }
    }
    false
}

fn ascii_word_byte(b: u8) -> bool {
    b.is_ascii_alphanumeric() || b == b'\''
}

fn ascii_folded_starts_with(word: &[u8], want: &[u8]) -> bool {
    let mut w = want.iter().copied();
    for &b in word {
        if b == b'\'' {
            continue;
        }
        let Some(need) = w.next() else {
            return true;
        };
        if b.to_ascii_lowercase() != need {
            return false;
        }
    }
    w.next().is_none()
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
