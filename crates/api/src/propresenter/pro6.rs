//! `ProPresenter` 6's `.pro6`: one XML document holding the song's groups with their slides
//! inline, its arrangements as lists of group ids, and its CCLI fields as attributes. It is read
//! into the same presentation a `.pro` becomes, so both keep one set of song rules.

use base64::Engine as _;
use roxmltree::Node;

use super::design::{self, Canvas, Look, Media, Place};
use super::{
    ARRANGEMENTS_MAX, Arrangement, BOXES_MAX, CUES_MAX, Ccli, GROUPS_MAX, Group, ID_MAX_BYTES,
    Presentation, ProError, plain,
};
use crate::SLIDE_TEXT_MAX_CHARS;
use crate::layouts::{Content, Item, Opacity, ShapeKind};
use crate::library::Label;
use crate::songs::ARRANGEMENT_MAX;
use crate::songselect::ImportError;
use crate::theme::{Align, EffectOffset, EffectSize, Outline, Position, Rgb, Shadow};
use std::path::PathBuf;

/// Past every cap below together, so a document can't make the tree outgrow what is read.
const NODES_MAX: u32 = 400_000;

pub(super) fn presentation(bytes: &[u8]) -> Result<Presentation, ProError> {
    let text = std::str::from_utf8(bytes).map_err(|_| ProError::Pro6)?;
    let document = crate::xml::parse(text, NODES_MAX).map_err(|_| ProError::Pro6)?;
    let root = document.root_element();
    if !root.has_tag_name("RVPresentationDocument") {
        return Err(ProError::Pro6);
    }
    let width = number_f(root, "width").unwrap_or(f64::from(crate::theme::CANVAS_WIDTH));
    let height = number_f(root, "height").unwrap_or(f64::from(crate::theme::CANVAS_HEIGHT));
    let canvas = design::canvas_of(width, height);
    let mut file = Presentation {
        notes: attribute(root, "notes"),
        selected: Some(id(root, "selectedArrangementID")?).filter(|id| !id.is_empty()),
        background: flag(root, "drawingBackgroundColor")
            .then(|| colour(root, "backgroundColor"))
            .flatten(),
        designed: true,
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
            color: colour(grouping, "color"),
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
            file.looks.insert(cue.clone(), look(slide, &canvas)?);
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
        let words = words_of(element)?;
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

fn flag(node: Node<'_, '_>, name: &str) -> bool {
    matches!(
        node.attribute(name).map(str::trim),
        Some("true" | "1" | "yes")
    )
}

fn colour(node: Node<'_, '_>, name: &str) -> Option<Rgb> {
    let mut parts = node.attribute(name)?.split_whitespace();
    let red: f64 = parts.next()?.parse().ok()?;
    let green: f64 = parts.next()?.parse().ok()?;
    let blue: f64 = parts.next()?.parse().ok()?;
    let alpha: f64 = parts
        .next()
        .and_then(|part| part.parse().ok())
        .unwrap_or(1.0);
    (alpha > 0.0).then(|| Rgb([design::byte(red), design::byte(green), design::byte(blue)]))
}

fn number_f(node: Node<'_, '_>, name: &str) -> Option<f64> {
    node.attribute(name)?
        .trim()
        .parse()
        .ok()
        .filter(|n| *n >= 1.0)
}

fn look(slide: Node<'_, '_>, canvas: &Canvas) -> Result<Look, ProError> {
    let mut look = Look {
        on: Some(slide.attribute("enabled") != Some("false")),
        background: flag(slide, "drawingBackgroundColor")
            .then(|| colour(slide, "backgroundColor"))
            .flatten(),
        ..Look::default()
    };
    let label = attribute(slide, "label");
    let label = label.trim();
    if !label.is_empty() {
        match Label::try_from(label.to_owned()) {
            Ok(kept) => look.label = Some(kept),
            Err(_) => look.left.labels.push(label.to_owned()),
        }
    }
    for element in ivar(slide, "displayElements")
        .into_iter()
        .flat_map(|list| list.children().filter(Node::is_element))
    {
        placed(element, canvas, &mut look)?;
    }
    for cue in ivar(slide, "cues")
        .into_iter()
        .flat_map(|list| list.children().filter(Node::is_element))
    {
        media_cue(cue, &mut look);
    }
    Ok(look)
}

fn placed(element: Node<'_, '_>, canvas: &Canvas, look: &mut Look) -> Result<(), ProError> {
    if flag(element, "hidden") {
        return Ok(());
    }
    let frame = position(element).and_then(|bounds| design::frame(bounds, canvas));
    let tag = element.tag_name().name();
    if matches!(tag, "RVImageElement" | "RVVideoElement" | "RVMediaElement") {
        media_element(element, frame, look);
        return Ok(());
    }
    let Some(frame) = frame else {
        if tag == "RVTextElement" && !words_of(element)?.is_empty() {
            look.left.unplaced += 1;
        }
        return Ok(());
    };
    if matches!(
        tag,
        "RVShapeElement" | "RVBezierPathElement" | "RVHTMLShapeElement"
    ) || (tag == "RVTextElement" && flag(element, "drawingFill"))
    {
        if tag != "RVShapeElement" && tag != "RVTextElement" {
            look.left.shapes += 1;
        }
        if let Some(fill) = colour(element, "fillColor") {
            let opacity = element
                .attribute("opacity")
                .and_then(|value| value.parse::<f64>().ok())
                .unwrap_or(1.0);
            let percent = u8::try_from(design::whole(opacity * 100.0, 100)).unwrap_or(100);
            let opacity = Opacity::try_from(percent).map_err(|_| ProError::Pro6)?;
            design::place(
                look,
                Item {
                    frame,
                    content: Content::Shape {
                        shape: ShapeKind::Rectangle,
                        fill,
                        opacity,
                    },
                },
            );
        }
        if tag != "RVTextElement" {
            return Ok(());
        }
    }
    if tag != "RVTextElement" {
        look.left.shapes += 1;
        return Ok(());
    }
    let words = words_of(element)?;
    if words.trim().is_empty() {
        return Ok(());
    }
    if look.has_words {
        look.left.boxes += 1;
        return Ok(());
    }
    let rtf = rtf_of(element)?;
    let run = match rtf.as_deref() {
        Some(rtf) => design::first_run(rtf)?,
        None => design::Run::default(),
    };
    let vertical = match element.attribute("verticalAlignment") {
        Some("1") => Position::Top,
        Some("2") => Position::Bottom,
        _ => Position::Middle,
    };
    let shadow = shadow_of(element, canvas);
    let outline = outline_of(element, canvas);
    let style = design::style_from_run(
        &run,
        &design::StyleFallbacks {
            font: None,
            size: None,
            color: None,
            align: Some(Align::Left),
            bold: None,
            italic: None,
            all_caps: false,
            position: vertical,
            shadow,
            outline,
        },
        canvas,
        &mut look.left,
    )?;
    look.has_words = true;
    design::place(
        look,
        Item {
            frame,
            content: Content::Words { style },
        },
    );
    Ok(())
}

fn words_of(element: Node<'_, '_>) -> Result<String, ProError> {
    match ivar(element, "PlainText").and_then(|node| node.text()) {
        Some(encoded) => {
            let text = String::from_utf8(decoded(encoded)?).map_err(|_| ProError::Pro6)?;
            Ok(text.replace("\r\n", "\n").replace('\r', "\n"))
        }
        None => match rtf_of(element)? {
            Some(rtf) => plain(&rtf),
            None => Ok(String::new()),
        },
    }
}

fn rtf_of(element: Node<'_, '_>) -> Result<Option<Vec<u8>>, ProError> {
    match ivar(element, "RTFData")
        .and_then(|node| node.text())
        .or_else(|| element.attribute("RTFData"))
    {
        Some(encoded) => Ok(Some(decoded(encoded)?)),
        None => Ok(None),
    }
}

fn position(element: Node<'_, '_>) -> Option<(f64, f64, f64, f64)> {
    let text = ivar(element, "position")?.text()?;
    let cleaned = text.trim().trim_start_matches('{').trim_end_matches('}');
    let mut parts = cleaned.split_whitespace();
    let x = parts.next()?.parse().ok()?;
    let y = parts.next()?.parse().ok()?;
    let _z = parts.next()?;
    let width = parts.next()?.parse().ok()?;
    let height = parts.next()?.parse().ok()?;
    Some((x, y, width, height))
}

fn shadow_of(element: Node<'_, '_>, canvas: &Canvas) -> Option<Shadow> {
    if !flag(element, "drawingShadow") {
        return None;
    }
    let text = ivar(element, "shadow")?.text()?;
    let mut parts = text.split('|');
    let _radius = parts.next()?;
    let colour = colour_text(parts.next()?)?;
    let offset = parts
        .next()?
        .trim()
        .trim_start_matches('{')
        .trim_end_matches('}');
    let mut xy = offset.split(',');
    let scale = canvas.sx.min(canvas.sy);
    let x = design::signed(xy.next()?.trim().parse::<f64>().ok()? * scale);
    let y = design::signed(xy.next()?.trim().parse::<f64>().ok()? * scale);
    if x == 0 && y == 0 {
        return None;
    }
    Some(Shadow {
        color: colour,
        x: EffectOffset::try_from(x).ok()?,
        y: EffectOffset::try_from(y).ok()?,
    })
}

fn outline_of(element: Node<'_, '_>, canvas: &Canvas) -> Option<Outline> {
    if !flag(element, "drawingStroke") {
        return None;
    }
    let dict = element
        .children()
        .find(|child| child.has_tag_name("dictionary"))?;
    let color = dict
        .children()
        .find(|child| child.attribute("rvXMLIvarName") == Some("RVShapeElementStrokeColorKey"))
        .and_then(|node| colour_text(node.text().unwrap_or_default()))?;
    let width = dict
        .children()
        .find(|child| child.attribute("rvXMLIvarName") == Some("RVShapeElementStrokeWidthKey"))
        .and_then(|node| node.text()?.trim().parse::<f64>().ok())
        .unwrap_or(0.0);
    let scale = canvas.sx.min(canvas.sy);
    (width.abs() * scale >= 0.5).then(|| {
        EffectSize::try_from(design::whole(width.abs() * scale, 40).max(1))
            .ok()
            .map(|width| Outline { color, width })
    })?
}

fn colour_text(text: &str) -> Option<Rgb> {
    let mut parts = text.split_whitespace();
    let red: f64 = parts.next()?.parse().ok()?;
    let green: f64 = parts.next()?.parse().ok()?;
    let blue: f64 = parts.next()?.parse().ok()?;
    let alpha: f64 = parts
        .next()
        .and_then(|part| part.parse().ok())
        .unwrap_or(1.0);
    (alpha > 0.0).then(|| Rgb([design::byte(red), design::byte(green), design::byte(blue)]))
}

fn media_element(element: Node<'_, '_>, frame: Option<crate::layouts::Frame>, look: &mut Look) {
    let source = attribute(element, "source");
    if source.trim().is_empty() {
        return;
    }
    let over = look.items.len();
    let place = frame.map_or(Place::Nowhere, |frame| Place::Boxed { over, frame });
    look.media.push(media_at(&source, place));
}

fn media_cue(cue: Node<'_, '_>, look: &mut Look) {
    let source = ["source", "mediaSource", "filePath"]
        .into_iter()
        .map(|name| attribute(cue, name))
        .find(|path| !path.trim().is_empty())
        .or_else(|| {
            cue.descendants()
                .filter_map(|node| node.attribute("source").map(str::to_owned))
                .find(|path| !path.trim().is_empty())
        });
    if let Some(source) = source {
        look.media.push(media_at(&source, Place::Behind));
    }
}

fn media_at(source: &str, place: Place) -> Media {
    let path = PathBuf::from(source.trim().replace('\\', "/"));
    let name = path
        .file_name()
        .and_then(|name| name.to_str())
        .unwrap_or("a picture or video")
        .to_owned();
    Media {
        name,
        path,
        place,
        id: None,
    }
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
