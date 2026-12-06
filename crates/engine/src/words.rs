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
        if text.is_ascii() {
            return self
                .0
                .iter()
                .all(|want| ascii_has(text.as_bytes(), want.as_bytes()));
        }
        self.0
            .iter()
            .all(|want| split(text).any(|word| starts_with(word, want)))
    }
}

/// `in_text` for one word in text that is all ASCII, read byte by byte in one pass: a search of
/// a 2,000-song library reads every slide, and splitting and folding each word took most of it.
fn ascii_has(text: &[u8], want: &[u8]) -> bool {
    let in_word = |b: u8| b.is_ascii_alphanumeric() || b == b'\'';
    let mut at = 0;
    while at < text.len() {
        let (mut matched, mut still) = (0, true);
        while at < text.len() && in_word(text[at]) {
            let b = text[at];
            at += 1;
            if b == b'\'' || !still || matched == want.len() {
                continue;
            }
            still = b.to_ascii_lowercase() == want[matched];
            matched += usize::from(still);
        }
        if still && matched == want.len() && matched > 0 {
            return true;
        }
        at += 1;
    }
    false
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
    if word.is_ascii() {
        let mut folded = word
            .bytes()
            .filter(|&b| b != b'\'')
            .map(|b| b.to_ascii_lowercase());
        return want.bytes().all(|c| folded.next() == Some(c));
    }
    let mut folded = fold(word);
    want.chars().all(|c| folded.next() == Some(c))
}
