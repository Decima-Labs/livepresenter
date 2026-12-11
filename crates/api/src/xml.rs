//! The one way the engine and its clients build an XML tree: no DTD, a node limit, no element
//! with more than `ATTRIBUTES_MAX` attributes, nesting no deeper than `DEPTH_MAX`, no more than
//! `NAMESPACES_MAX` namespace declarations on the way down to any element, and every external
//! entity refused, so a file can never make them read another file or a URL, or keep a core busy
//! for minutes. The engine's Bible import streams its XML through `quick_xml` instead, and
//! refuses any DOCTYPE there.

use roxmltree::{Document, ParsingOptions};

pub const ATTRIBUTES_MAX: usize = 256;
pub const DEPTH_MAX: usize = 100;
pub const NAMESPACES_MAX: usize = 256;

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum Error {
    #[error("an element has more than {ATTRIBUTES_MAX} attributes")]
    TooManyAttributes,
    #[error("elements nest more than {DEPTH_MAX} deep")]
    TooDeep,
    #[error("more than {NAMESPACES_MAX} namespaces are declared on the way down to one element")]
    TooManyNamespaces,
    #[error("it isn't XML LivePresenter reads")]
    Malformed,
}

/// # Errors
/// An element has too many attributes, elements nest too deep, too many namespaces are declared
/// on the way down to one element, or the text isn't well-formed XML, holds a DTD, or has more
/// than `nodes_limit` nodes.
pub fn parse(text: &str, nodes_limit: u32) -> Result<Document<'_>, Error> {
    check(text.as_bytes())?;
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

fn check(bytes: &[u8]) -> Result<(), Error> {
    let mut declared: Vec<usize> = Vec::new();
    let mut in_scope = 0_usize;
    let mut at = 0_usize;
    while let Some(open) = find(bytes, at, b'<') {
        let rest = bytes.get(open + 1..).unwrap_or_default();
        at = if rest.starts_with(b"!--") {
            after(bytes, open + 4, b"-->")
        } else if rest.starts_with(b"![CDATA[") {
            after(bytes, open + 9, b"]]>")
        } else if rest.starts_with(b"?") {
            after(bytes, open + 2, b"?>")
        } else if rest.starts_with(b"/") {
            in_scope -= declared.pop().unwrap_or(0).min(in_scope);
            find(bytes, open + 2, b'>').map_or(bytes.len(), |end| end + 1)
        } else if rest.starts_with(b"!") {
            find(bytes, open + 2, b'>').map_or(bytes.len(), |end| end + 1)
        } else {
            let tag = start_tag(bytes, open + 1);
            if tag.attributes > ATTRIBUTES_MAX {
                return Err(Error::TooManyAttributes);
            }
            if declared.len() >= DEPTH_MAX {
                return Err(Error::TooDeep);
            }
            if in_scope + tag.namespaces > NAMESPACES_MAX {
                return Err(Error::TooManyNamespaces);
            }
            if !tag.empty {
                declared.push(tag.namespaces);
                in_scope += tag.namespaces;
            }
            tag.end
        };
    }
    Ok(())
}

struct StartTag {
    attributes: usize,
    namespaces: usize,
    empty: bool,
    end: usize,
}

fn start_tag(bytes: &[u8], from: usize) -> StartTag {
    let mut tag = StartTag {
        attributes: 0,
        namespaces: 0,
        empty: false,
        end: bytes.len(),
    };
    let mut at = skip_while(bytes, from, |byte| !is_break(byte));
    while let Some(&byte) = bytes.get(at) {
        match byte {
            b'>' => {
                tag.end = at + 1;
                return tag;
            }
            b'/' => {
                tag.empty = bytes.get(at + 1) == Some(&b'>');
                at += 1;
            }
            b'=' => {
                tag.attributes += 1;
                at = skip_value(bytes, at + 1);
            }
            _ if byte.is_ascii_whitespace() || byte == b'"' || byte == b'\'' => at += 1,
            _ => {
                let end = skip_while(bytes, at, |byte| !is_break(byte));
                let name = bytes.get(at..end).unwrap_or_default();
                let equals = skip_while(bytes, end, |byte| byte.is_ascii_whitespace());
                if bytes.get(equals) == Some(&b'=')
                    && (name == b"xmlns" || name.starts_with(b"xmlns:"))
                {
                    tag.namespaces += 1;
                }
                at = end;
            }
        }
    }
    tag
}

fn is_break(byte: u8) -> bool {
    byte.is_ascii_whitespace() || matches!(byte, b'=' | b'/' | b'>' | b'"' | b'\'')
}

fn skip_value(bytes: &[u8], from: usize) -> usize {
    let at = skip_while(bytes, from, |byte| byte.is_ascii_whitespace());
    match bytes.get(at) {
        Some(&quote @ (b'"' | b'\'')) => {
            find(bytes, at + 1, quote).map_or(bytes.len(), |end| end + 1)
        }
        _ => at,
    }
}

fn skip_while(bytes: &[u8], from: usize, keep: impl Fn(u8) -> bool) -> usize {
    let tail = bytes.get(from..).unwrap_or_default();
    from + tail.iter().take_while(|&&byte| keep(byte)).count()
}

fn find(bytes: &[u8], from: usize, needle: u8) -> Option<usize> {
    let tail = bytes.get(from..)?;
    tail.iter()
        .position(|&byte| byte == needle)
        .map(|at| from + at)
}

fn after(bytes: &[u8], from: usize, closing: &[u8]) -> usize {
    bytes
        .get(from..)
        .and_then(|tail| {
            tail.windows(closing.len())
                .position(|window| window == closing)
        })
        .map_or(bytes.len(), |at| from + at + closing.len())
}

fn refuse_every_entity<'input>(_: Option<&str>, _: &str) -> Result<Option<&'input str>, String> {
    Err("external entities are never read".to_owned())
}
