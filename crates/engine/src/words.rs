//! Words someone looks for: each matches a word that starts with it, ignoring case, punctuation
//! and apostrophes, so "lords" finds "LORD’S" and "love" finds "loved".

use livepresenter_api::bible::SEARCH_WORDS_MAX;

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
        self.0
            .iter()
            .all(|want| split(text).any(|word| starts_with(word, want)))
    }
}

/// Splits words at anything but a letter, digit or apostrophe, so "Lord's" stays one word.
fn split(words: &str) -> impl Iterator<Item = &str> {
    words
        .split(|c: char| !c.is_alphanumeric() && !is_apostrophe(c))
        .filter(|word| word.chars().any(char::is_alphanumeric))
}

/// A word in lower case without its apostrophes, so "Lord's", "LORD’S" and "lords" match.
fn fold(word: &str) -> impl Iterator<Item = char> {
    word.chars()
        .filter(|&c| !is_apostrophe(c))
        .flat_map(char::to_lowercase)
}

fn is_apostrophe(c: char) -> bool {
    matches!(c, '\'' | '\u{2019}')
}

/// Whether `word`, folded, starts with `want`, which already is.
fn starts_with(word: &str, want: &str) -> bool {
    let mut folded = fold(word);
    want.chars().all(|c| folded.next() == Some(c))
}
