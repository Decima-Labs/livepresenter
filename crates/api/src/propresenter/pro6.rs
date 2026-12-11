//! `ProPresenter` 6's `.pro6`: one XML document holding the song's groups with their slides
//! inline, its arrangements as lists of group ids, and its CCLI fields as attributes. It is read
//! into the same presentation a `.pro` becomes, so both keep one set of song rules.

use base64::Engine as _;
use roxmltree::Node;

use super::{
    ARRANGEMENTS_MAX, Arrangement, BOXES_MAX, CUES_MAX, Ccli, GROUPS_MAX, Group, ID_MAX_BYTES,
    Presentation, ProError, plain,
};
use crate::SLIDE_TEXT_MAX_CHARS;
use crate::songs::ARRANGEMENT_MAX;
use crate::songselect::ImportError;

/// Past every cap below together, so a document can't make the tree outgrow what is read.
const NODES_MAX: u32 = 400_000;

pub(super) fn presentation(bytes: &[u8]) -> Result<Presentation, ProError> {
    let text = std::str::from_utf8(bytes).map_err(|_| ProError::Pro6)?;
    let document = crate::xml::parse(text, NODES_MAX).map_err(|error| match error {
        crate::xml::Error::TooManyAttributes => ProError::TooManyAttributes,
        crate::xml::Error::Malformed => ProError::Pro6,
    })?;
    let root = document.root_element();
    if !root.has_tag_name("RVPresentationDocument") {
        return Err(ProError::Pro6);
    }
    let mut file = Presentation {
        notes: attribute(root, "notes"),
        selected: Some(id(root, "selectedArrangementID")?).filter(|id| !id.is_empty()),
        ccli: Ccli {
            author: Some(attribute(root, "CCLIAuthor")),
            title: Some(attribute(root, "CCLISongTitle")),
            publisher: Some(attribute(root, "CCLIPublisher")),
            year: number(root, "CCLICopyrightYear"),
            number: number(root, "CCLISongNumber"),
        },
        ..Presentation::default()
    };
    for grouping in listed(root, "groups", "RVSlideGrouping") {
        if file.groups.len() >= GROUPS_MAX {
            return Err(ProError::TooMany);
        }
        let mut group = Group {
            id: id(grouping, "uuid")?,
            name: attribute(grouping, "name"),
            cues: Vec::new(),
            color: None,
        };
        for slide in listed(grouping, "slides", "RVDisplaySlide") {
            if file.cues.len() >= CUES_MAX {
                return Err(ProError::TooMany);
            }
            let cue = id(slide, "UUID")?;
            if cue.is_empty() || file.cues.iter().any(|(id, _)| id == &cue) {
                return Err(ProError::Pro6);
            }
            let notes = attribute(slide, "notes");
            if !notes.trim().is_empty() {
                file.slide_notes
                    .push((cue.clone(), notes.trim().to_owned()));
            }
            group.cues.push(cue.clone());
            file.cues.push((cue, words(slide)?));
        }
        file.groups.push(group);
    }
    for order in listed(root, "arrangements", "RVSongArrangement") {
        if file.arrangements.len() >= ARRANGEMENTS_MAX {
            return Err(ProError::TooMany);
        }
        let mut arrangement = Arrangement {
            id: id(order, "uuid")?,
            name: attribute(order, "name"),
            groups: Vec::new(),
        };
        for group in ivar(order, "groupIDs")
            .into_iter()
            .flat_map(|list| list.children().filter(Node::is_element))
        {
            if arrangement.groups.len() >= ARRANGEMENT_MAX {
                return Err(ProError::TooMany);
            }
            let group = group.text().unwrap_or_default().trim();
            if group.len() > ID_MAX_BYTES {
                return Err(ProError::Pro6);
            }
            arrangement.groups.push(group.to_owned());
        }
        file.arrangements.push(arrangement);
    }
    Ok(file)
}

/// A slide's words, each text box on a line of its own: its plain text when the file keeps
/// one, which `ProPresenter` 6 does, else the words in its RTF, as `ProPresenter` 5 kept them.
fn words(slide: Node<'_, '_>) -> Result<String, ProError> {
    let mut boxes = Vec::new();
    for element in ivar(slide, "displayElements").into_iter().flat_map(|list| {
        list.children()
            .filter(|node| node.has_tag_name("RVTextElement"))
    }) {
        if boxes.len() >= BOXES_MAX {
            return Err(ProError::TooMany);
        }
        let words = match ivar(element, "PlainText").and_then(|node| node.text()) {
            Some(encoded) => {
                let text = String::from_utf8(decoded(encoded)?).map_err(|_| ProError::Pro6)?;
                text.replace("\r\n", "\n").replace('\r', "\n")
            }
            None => match ivar(element, "RTFData")
                .and_then(|node| node.text())
                .or_else(|| element.attribute("RTFData"))
            {
                Some(encoded) => plain(&decoded(encoded)?)?,
                None => String::new(),
            },
        };
        let words = words.trim();
        if !words.is_empty() {
            boxes.push(words.to_owned());
        }
    }
    let words = boxes.join("\n");
    if words.chars().count() > SLIDE_TEXT_MAX_CHARS {
        return Err(ProError::Song(ImportError::Words));
    }
    Ok(words)
}

fn decoded(encoded: &str) -> Result<Vec<u8>, ProError> {
    let packed: String = encoded.split_ascii_whitespace().collect();
    base64::engine::general_purpose::STANDARD
        .decode(packed)
        .map_err(|_| ProError::Pro6)
}

/// The children named `tag` of the `array` a node keeps under `name`.
fn listed<'a, 'input>(
    node: Node<'a, 'input>,
    name: &'static str,
    tag: &'static str,
) -> impl Iterator<Item = Node<'a, 'input>> {
    ivar(node, name)
        .into_iter()
        .flat_map(move |list| list.children().filter(move |child| child.has_tag_name(tag)))
}

/// The child a node keeps under the `rvXMLIvarName` `name`.
fn ivar<'a, 'input>(node: Node<'a, 'input>, name: &str) -> Option<Node<'a, 'input>> {
    node.children()
        .find(|child| child.attribute("rvXMLIvarName") == Some(name))
}

fn attribute(node: Node<'_, '_>, name: &str) -> String {
    node.attribute(name).unwrap_or_default().to_owned()
}

fn id(node: Node<'_, '_>, name: &str) -> Result<String, ProError> {
    let id = node.attribute(name).unwrap_or_default();
    if id.len() > ID_MAX_BYTES {
        return Err(ProError::Pro6);
    }
    Ok(id.to_owned())
}

/// A CCLI number or year, left out when the field is empty or isn't a number.
fn number(node: Node<'_, '_>, name: &str) -> Option<u64> {
    node.attribute(name)?.trim().parse().ok()
}
