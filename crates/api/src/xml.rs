//! The one way the engine and its clients build an XML tree: no DTD, a node limit, no element
//! with more than `ATTRIBUTES_MAX` attributes, and every external entity refused, so a file can
//! never make them read another file or a URL, or keep a core busy for minutes. The engine's
//! Bible import streams its XML through `quick_xml` instead, and refuses any DOCTYPE there.

use roxmltree::{Document, ParsingOptions};

pub const ATTRIBUTES_MAX: usize = 256;

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum Error {
    #[error("an element has more than {ATTRIBUTES_MAX} attributes")]
    TooManyAttributes,
    #[error("it isn't XML LivePresenter reads")]
    Malformed,
}

/// # Errors
/// More than `ATTRIBUTES_MAX` equals signs sit between two `<`, which an element's attributes
/// must all do, or the text isn't well-formed XML, holds a DTD, or has more than `nodes_limit`
/// nodes.
pub fn parse(text: &str, nodes_limit: u32) -> Result<Document<'_>, Error> {
    if may_flood(text) {
        return Err(Error::TooManyAttributes);
    }
    Document::parse_with_options(
        text,
        ParsingOptions {
            allow_dtd: false,
            nodes_limit,
            entity_resolver: Some(&refuse_every_entity),
        },
    )
    .map_err(|_| Error::Malformed)
}

fn may_flood(text: &str) -> bool {
    let mut equals = 0_usize;
    for byte in text.bytes() {
        match byte {
            b'<' => equals = 0,
            b'=' => {
                equals += 1;
                if equals > ATTRIBUTES_MAX {
                    return true;
                }
            }
            _ => {}
        }
    }
    false
}

fn refuse_every_entity<'input>(_: Option<&str>, _: &str) -> Result<Option<&'input str>, String> {
    Err("external entities are never read".to_owned())
}
