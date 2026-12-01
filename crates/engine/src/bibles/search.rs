//! Finds the verses that have every one of some words.

use livepresenter_api::bible::SEARCH_WORDS_MAX;
use livepresenter_api::library::Book;

use super::format::Text;

#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum SearchError {
    #[error("there are no words to look for: give one or more, such as love one another")]
    NoWords,
    #[error("a search looks for at most {SEARCH_WORDS_MAX} words")]
    TooManyWords,
}

pub struct Hit<'a> {
    pub book: Book,
    pub chapter: u16,
    pub verse: u16,
    pub text: &'a str,
}

/// The first `limit` verses, in canon order, with a word starting with each of `words`, ignoring
/// case and punctuation, and whether more have them.
///
/// # Errors
/// There are no words, or too many.
pub fn search<'a>(
    text: &'a Text,
    words: &str,
    limit: usize,
) -> Result<(Vec<Hit<'a>>, bool), SearchError> {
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
    let mut found = text
        .verses()
        .filter(|(_, _, _, words)| {
            wanted
                .iter()
                .all(|want| split(words).any(|word| starts_with(word, want)))
        })
        .map(|(book, chapter, verse, text)| Hit {
            book,
            chapter,
            verse,
            text,
        });
    let hits: Vec<Hit<'a>> = found.by_ref().take(limit).collect();
    let more = found.next().is_some();
    Ok((hits, more))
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
