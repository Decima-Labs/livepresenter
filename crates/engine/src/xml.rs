//! The one way the engine builds an XML tree: no DTD, a node limit, and every external entity
//! refused, so a file can never make the engine read another file or a URL. The Bible import
//! streams its XML through `quick_xml` instead, and refuses any DOCTYPE there.

use roxmltree::{Document, Error, ParsingOptions};

pub fn parse(text: &str, nodes_limit: u32) -> Result<Document<'_>, Error> {
    Document::parse_with_options(
        text,
        ParsingOptions {
            allow_dtd: false,
            nodes_limit,
            entity_resolver: Some(&refuse_every_entity),
        },
    )
}

fn refuse_every_entity<'input>(_: Option<&str>, _: &str) -> Result<Option<&'input str>, String> {
    Err("external entities are never read".to_owned())
}
