use super::design::{self, Look};
use super::{Field, PRO_FILE_MAX_BYTES, ProError, each, text};
use crate::layouts::{Content, Items};
use crate::theme::{
    Align, FontFamily, FontSize, MARGIN_MAX, Margin, Position, Rgb, TextStyle, Theme, ThemeId,
    ThemeName,
};

#[derive(Debug)]
pub struct ThemeRead {
    pub theme: Theme,
    pub left_out: Vec<String>,
}

pub fn read(bytes: &[u8], name: &str) -> Result<ThemeRead, ProError> {
    if bytes.len() > PRO_FILE_MAX_BYTES {
        return Err(ProError::TooBig);
    }
    let mut slides = Vec::new();
    each(bytes, |field, value| {
        if let (3, Field::Bytes(slide)) = (field, value) {
            slides.push(slide_of(slide)?);
        }
        Ok(())
    })?;
    if slides.is_empty() {
        return Err(ProError::Malformed);
    }
    let (slide_name, look) = slides.remove(0);
    let title = if name.trim().is_empty() {
        slide_name
    } else {
        name.trim().to_owned()
    };
    theme_of(
        &title,
        &look,
        &slides.into_iter().map(|(name, _)| name).collect::<Vec<_>>(),
    )
}

fn slide_of(bytes: &[u8]) -> Result<(String, Look), ProError> {
    let mut name = String::new();
    let mut look = Look::default();
    each(bytes, |field, value| {
        match (field, value) {
            (1, Field::Bytes(slide)) => look = design::look_of_slide(slide)?,
            (2, Field::Bytes(value)) => name = text(value)?,
            _ => {}
        }
        Ok(())
    })?;
    Ok((name, look))
}

fn theme_of(name: &str, look: &Look, extra: &[String]) -> Result<ThemeRead, ProError> {
    let id = ThemeId::try_from(crate::songselect::slug(
        name,
        crate::theme::THEME_ID_MAX_CHARS,
    ))
    .or_else(|_| ThemeId::try_from(crate::songselect::hashed("theme", name)))
    .map_err(|_| ProError::Malformed)?;
    let theme_name = ThemeName::try_from(name.to_owned()).map_err(|_| ProError::Malformed)?;
    let fallback = crate::layouts::BoxStyle::default();
    let words = look.items.iter().find_map(|item| match &item.content {
        Content::Words { style } => Some((item.frame, style)),
        _ => None,
    });
    let (frame, style) = words.unwrap_or((
        crate::layouts::Frame {
            x: 160,
            y: 160,
            width: 1600,
            height: 760,
        },
        &fallback,
    ));
    let size = style
        .size
        .unwrap_or(FontSize::try_from(88).map_err(|_| ProError::Malformed)?);
    let margin = margin_of(frame, size.get())?;
    let text = TextStyle {
        color: style.color.unwrap_or(Rgb([255, 255, 255])),
        font: style.font.unwrap_or(FontFamily::Sans),
        font_name: None,
        size,
        align: style.align.unwrap_or(Align::Center),
        position: style.position.unwrap_or(Position::Middle),
        margin,
        effects: style.effects.unwrap_or_default(),
        bold: style.bold.unwrap_or(false),
        italic: style.italic.unwrap_or(false),
        all_caps: style.all_caps.unwrap_or(false),
        line_spacing: style.line_spacing,
    };
    let items = Items::try_from(look.items.clone()).ok();
    let mut left_out = Vec::new();
    if !extra.is_empty() {
        left_out.push(super::counted(
            extra.len(),
            "theme slide",
            " besides the first",
            &extra.iter().map(String::as_str).collect::<Vec<_>>(),
        ));
    }
    if !look.left.fonts.is_empty() {
        left_out.push(super::counted(
            look.left.fonts.len(),
            "font",
            " shown in the nearest of ours",
            &look
                .left
                .fonts
                .iter()
                .map(String::as_str)
                .collect::<Vec<_>>(),
        ));
    }
    Ok(ThemeRead {
        theme: Theme {
            id,
            name: theme_name,
            background: look.background.unwrap_or(Rgb([0, 0, 0])),
            text,
            copyright: None,
            translation: None,
            items,
        },
        left_out,
    })
}

fn margin_of(frame: crate::layouts::Frame, size: u16) -> Result<Margin, ProError> {
    let right =
        crate::theme::CANVAS_WIDTH.saturating_sub(u32::from(frame.x) + u32::from(frame.width));
    let bottom =
        crate::theme::CANVAS_HEIGHT.saturating_sub(u32::from(frame.y) + u32::from(frame.height));
    let mut margin = u16::try_from(
        u32::from(frame.x)
            .min(u32::from(frame.y))
            .min(right)
            .min(bottom)
            .min(u32::from(MARGIN_MAX)),
    )
    .unwrap_or(MARGIN_MAX);
    while margin > 0
        && 2.0 * f64::from(margin) + f64::from(size) * f64::from(crate::theme::LINE_SPACING)
            > f64::from(crate::theme::CANVAS_HEIGHT)
    {
        margin -= 1;
    }
    Margin::try_from(margin).map_err(|_| ProError::Malformed)
}
