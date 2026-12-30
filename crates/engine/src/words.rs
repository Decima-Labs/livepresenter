//! Words someone looks for: each matches a word that starts with it, ignoring case, punctuation
//! apostrophes and accents, so "lords" finds "LORD’S", "love" finds "loved" and "amo" finds "amó".
//! Chinese, Japanese, Thai and other writing without spaces between words matches anywhere.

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

    #[must_use]
    pub fn words(&self) -> &[String] {
        &self.0
    }

    /// Whether `text` has a word starting with each wanted word, or holding one written without
    /// spaces.
    pub fn in_text(&self, text: &str) -> bool {
        if text.is_ascii() {
            return self
                .0
                .iter()
                .all(|want| ascii_has(text.as_bytes(), want.as_bytes()));
        }
        self.0.iter().all(|want| {
            let unspaced = want.starts_with(unspaced_letter);
            split(text).any(|word| {
                starts_with(word, want) || unspaced && fold(word).collect::<String>().contains(want)
            })
        })
    }
}

/// `in_text` for one word in text that is all ASCII, read byte by byte in one pass: a search of
/// a 2,000-song library reads every slide, and splitting and folding each word took most of it.
fn ascii_has(text: &[u8], want: &[u8]) -> bool {
    text.split(|&b| !b.is_ascii_alphanumeric() && b != b'\'')
        .any(|word| {
            let mut folded = word
                .iter()
                .filter(|&&b| b != b'\'')
                .map(u8::to_ascii_lowercase);
            want.iter().all(|&c| folded.next() == Some(c))
        })
}

/// Each word of `text` as a search matches it: in lower case, without apostrophes or accents.
pub fn folded(text: &str) -> Vec<String> {
    if text.is_ascii() {
        return text
            .split(|c: char| !c.is_ascii_alphanumeric() && c != '\'')
            .filter(|word| word.bytes().any(|b| b.is_ascii_alphanumeric()))
            .map(|word| {
                word.bytes()
                    .filter(|&b| b != b'\'')
                    .map(|b| b.to_ascii_lowercase() as char)
                    .collect()
            })
            .collect();
    }
    split(text).map(|word| fold(word).collect()).collect()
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

/// Whether a letter is of a script that runs its words together: Thai, Lao, Burmese, Khmer, kana
/// or Han.
pub fn unspaced_letter(c: char) -> bool {
    matches!(c,
        '\u{E00}'..='\u{EFF}' | '\u{1000}'..='\u{109F}' | '\u{1780}'..='\u{17FF}'
        | '\u{3005}'..='\u{3007}' | '\u{3040}'..='\u{30FF}' | '\u{3400}'..='\u{4DBF}'
        | '\u{4E00}'..='\u{9FFF}' | '\u{F900}'..='\u{FAFF}' | '\u{20000}'..='\u{3FFFF}')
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
