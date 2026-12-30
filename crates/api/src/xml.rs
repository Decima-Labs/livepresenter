//! The one way the engine and its clients build an XML tree: no DTD, limits on nodes, attributes
//! and depth, and every external entity refused, so a file can never make them read another file
//! or a URL. The engine's Bible import streams its XML through `quick_xml` instead, and refuses
//! any DOCTYPE there.

use roxmltree::{Document, ParsingOptions};

/// More attributes than this on one element is refused before parsing, since the parser checks
/// each for a repeat of the others.
const ATTRIBUTES_MAX: usize = 256;
/// The parser recurses once per level of nesting, so a few hundred bytes nested deeper than this
/// would overflow its thread's stack and take the engine down; real files stay under 40.
const DEPTH_MAX: usize = 100;

#[derive(Debug, thiserror::Error)]
pub enum XmlError {
    #[error("has an element with more than {ATTRIBUTES_MAX} attributes")]
    Attributes,
    #[error("nests elements more than {DEPTH_MAX} deep")]
    Deep,
    #[error("isn't XML LivePresenter reads")]
    Unread,
}

/// # Errors
/// The text isn't well-formed XML, holds a DTD, or is past a limit.
pub fn parse(text: &str, nodes_limit: u32) -> Result<Document<'_>, XmlError> {
    let (attributes, depth) = shape(text);
    if attributes > ATTRIBUTES_MAX {
        return Err(XmlError::Attributes);
    }
    if depth > DEPTH_MAX {
        return Err(XmlError::Deep);
    }
    Document::parse_with_options(
        text,
        ParsingOptions {
            allow_dtd: false,
            nodes_limit,
            entity_resolver: Some(&refuse_every_entity),
        },
    )
    .map_err(|_| XmlError::Unread)
}

fn refuse_every_entity<'input>(_: Option<&str>, _: &str) -> Result<Option<&'input str>, String> {
    Err("external entities are never read".to_owned())
}

/// Upper bounds, found without parsing, on the attributes of any one tag (its `=` signs outside
/// quotes) and on how deep elements nest. Comments, CDATA and instructions are passed over whole,
/// as the parser does, so a quote mark in one can't hide the tags after it.
fn shape(text: &str) -> (usize, usize) {
    let (mut most, mut depth, mut deepest) = (0, 0_usize, 0);
    let mut rest = text;
    while let Some((_, markup)) = rest.split_once('<') {
        let passed = [("!--", "-->"), ("![CDATA[", "]]>"), ("?", "?>")];
        let passed = passed.into_iter().find_map(|(open, close)| {
            let inside = markup.strip_prefix(open)?;
            Some(inside.split_once(close).map_or("", |(_, after)| after))
        });
        if let Some(after) = passed {
            rest = after;
            continue;
        }
        let (mut quote, mut count, mut last) = (None, 0, '<');
        let end = markup.find(|c| {
            match (quote, c) {
                (Some(open), _) if c == open => quote = None,
                (None, '"' | '\'') => quote = Some(c),
                (None, '=') => count += 1,
                (None, '>') => return true,
                _ => {}
            }
            last = c;
            false
        });
        most = most.max(count);
        if markup.starts_with('/') {
            depth = depth.saturating_sub(1);
        } else if !markup.starts_with('!') {
            deepest = deepest.max(depth + 1);
            depth += usize::from(last != '/');
        }
        rest = end.and_then(|end| markup.get(end..)).unwrap_or_default();
    }
    (most, deepest)
}
