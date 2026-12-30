use super::design::{self, Canvas};
use super::{Field, PRO_FILE_MAX_BYTES, ProError, each, path, text};
use crate::library::{Label, StageLayoutId};
use crate::stage_layouts::{StageBox, StageBoxes, StageLayout, StagePart};
use crate::theme::{CANVAS_HEIGHT, CANVAS_WIDTH};

#[derive(Debug)]
pub struct StageRead {
    pub layout: StageLayout,
    pub left_out: Vec<String>,
}

pub fn read_document(bytes: &[u8]) -> Result<Vec<StageRead>, ProError> {
    if bytes.len() > PRO_FILE_MAX_BYTES {
        return Err(ProError::TooBig);
    }
    let mut found = Vec::new();
    each(bytes, |field, value| {
        if let (2, Field::Bytes(layout)) = (field, value) {
            found.push(read_layout(layout)?);
        }
        Ok(())
    })?;
    if found.is_empty() {
        return Err(ProError::Malformed);
    }
    Ok(found)
}

pub fn read_layout(bytes: &[u8]) -> Result<StageRead, ProError> {
    let mut name = String::new();
    let mut slide = None;
    each(bytes, |field, value| {
        match (field, value) {
            (2, Field::Bytes(value)) => name = text(value)?,
            (3, Field::Bytes(value)) => slide = Some(value),
            _ => {}
        }
        Ok(())
    })?;
    let Some(slide) = slide else {
        return Err(ProError::Malformed);
    };
    layout_of(&name, slide)
}

fn layout_of(name: &str, slide: &[u8]) -> Result<StageRead, ProError> {
    let mut size = (f64::from(CANVAS_WIDTH), f64::from(CANVAS_HEIGHT));
    each(slide, |field, value| {
        if let (6, Field::Bytes(value)) = (field, value) {
            let (width, height) = pair(value)?;
            if width >= 1.0 && height >= 1.0 {
                size = (width, height);
            }
        }
        Ok(())
    })?;
    let canvas = design::canvas_of(size.0, size.1);
    let mut boxes = Vec::new();
    let mut left = Vec::new();
    for wrapped in path(slide, &[1])? {
        for element in path(wrapped, &[1])? {
            place_element(element, wrapped, &canvas, &mut boxes, &mut left)?;
        }
    }
    let title = if name.trim().is_empty() {
        "Stage layout"
    } else {
        name.trim()
    };
    let id = StageLayoutId::try_from(crate::songselect::slug(
        title,
        crate::library::LIBRARY_ID_MAX_CHARS,
    ))
    .or_else(|_| StageLayoutId::try_from(crate::songselect::hashed("stage", title)))
    .map_err(|_| ProError::Malformed)?;
    let name = Label::try_from(title.to_owned()).map_err(|_| ProError::Malformed)?;
    let boxes = StageBoxes::try_from(boxes).map_err(|_| ProError::Malformed)?;
    Ok(StageRead {
        layout: StageLayout {
            id,
            name,
            boxes,
            timer: None,
        },
        left_out: left,
    })
}

fn place_element(
    element: &[u8],
    wrapped: &[u8],
    canvas: &Canvas,
    boxes: &mut Vec<StageBox>,
    left: &mut Vec<String>,
) -> Result<(), ProError> {
    let mut bounds = None;
    let mut hidden = false;
    each(element, |field, value| {
        match (field, value) {
            (3, Field::Bytes(value)) => bounds = Some(rect(value)?),
            (16, Field::Varint(value)) => hidden = value != 0,
            _ => {}
        }
        Ok(())
    })?;
    if hidden {
        return Ok(());
    }
    let Some(frame) = bounds.and_then(|bounds| design::frame(bounds, canvas)) else {
        return Ok(());
    };
    let Some(part) = part_of(wrapped)? else {
        left.push("a stage box LivePresenter has no part for".to_owned());
        return Ok(());
    };
    if boxes.iter().any(|placed| placed.part == part) {
        left.push(format!("a second {} box", part_name(part)));
        return Ok(());
    }
    if boxes.len() >= 8 {
        left.push("a stage box past the 8 a layout holds".to_owned());
        return Ok(());
    }
    boxes.push(StageBox { part, frame });
    Ok(())
}

fn part_of(wrapped: &[u8]) -> Result<Option<StagePart>, ProError> {
    let mut part = None;
    for link in path(wrapped, &[6])? {
        each(link, |field, value| {
            part = match (field, value) {
                (3, Field::Bytes(_)) => Some(StagePart::Timer),
                (4, Field::Bytes(_)) => Some(StagePart::Clock),
                (10, Field::Bytes(text)) => Some(slide_text(text)?),
                (11, Field::Bytes(_)) => Some(StagePart::Message),
                (12, Field::Bytes(_)) => Some(StagePart::VideoLeft),
                (18, Field::Bytes(item)) => playlist_part(item)?,
                _ => part,
            };
            Ok(())
        })?;
    }
    Ok(part)
}

fn slide_text(bytes: &[u8]) -> Result<StagePart, ProError> {
    let (mut source, mut option) = (0_u64, 0_u64);
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Varint(value)) => source = value,
            (2, Field::Varint(value)) => option = value,
            _ => {}
        }
        Ok(())
    })?;
    Ok(if option == 1 {
        StagePart::Notes
    } else if source == 1 {
        StagePart::Next
    } else {
        StagePart::Current
    })
}

fn playlist_part(bytes: &[u8]) -> Result<Option<StagePart>, ProError> {
    let mut source = 0_u64;
    each(bytes, |field, value| {
        if let (1, Field::Varint(value)) = (field, value) {
            source = value;
        }
        Ok(())
    })?;
    Ok((source == 1).then_some(StagePart::UpNext))
}

fn part_name(part: StagePart) -> &'static str {
    match part {
        StagePart::Current => "current slide",
        StagePart::Next => "next slide",
        StagePart::Clock => "clock",
        StagePart::Timer => "timer",
        StagePart::Notes => "notes",
        StagePart::Message => "message",
        StagePart::UpNext => "up next",
        StagePart::VideoLeft => "video time left",
    }
}

fn rect(bytes: &[u8]) -> Result<(f64, f64, f64, f64), ProError> {
    let mut origin = (0.0, 0.0);
    let mut size = (0.0, 0.0);
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(value)) => origin = pair(value)?,
            (2, Field::Bytes(value)) => size = pair(value)?,
            _ => {}
        }
        Ok(())
    })?;
    Ok((origin.0, origin.1, size.0, size.1))
}

fn pair(bytes: &[u8]) -> Result<(f64, f64), ProError> {
    let mut values = (0.0, 0.0);
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Fixed64(bits)) => values.0 = f64::from_bits(bits),
            (2, Field::Fixed64(bits)) => values.1 = f64::from_bits(bits),
            _ => {}
        }
        Ok(())
    })?;
    Ok(values)
}
