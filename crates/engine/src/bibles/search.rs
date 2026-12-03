//! Finds the verses that have every one of some words.

use livepresenter_api::library::Book;

use super::format::Text;
use crate::words::{SearchError, Wanted};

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
    let wanted = Wanted::parse(words)?;
    let mut found = text
        .verses()
        .filter(|(_, _, _, words)| wanted.in_text(words))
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
