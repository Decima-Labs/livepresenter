//! Presentations in .pptx files, turned into one picture per slide without trusting the file. The
//! zip is read by `crate::zip`, which refuses zip bombs and names outside the file; here links
//! that climb out of the file or point at anything outside it are refused, and XML is parsed by
//! `crate::xml`, with no DTD, no external entity and a node limit. Slides are drawn on the CPU
//! from their own shapes: fills, words, groups and pictures, with pictures decoded one at a time
//! by the LGPL FFmpeg as stills only.

use std::collections::HashMap;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow, bail, ensure};
use glyphon::cosmic_text::Align;
use glyphon::{Attrs, Buffer, Color, Family, FontSystem, Metrics, Shaping, SwashCache, Weight};
use livepresenter_api::library::MEDIA_PAGES_MAX;
use livepresenter_api::theme::{CANVAS_HEIGHT, CANVAS_WIDTH};
use roxmltree::{Document, Node};

use crate::ffmpeg::{IMAGE_CODECS, Tools};
use crate::render::SANS;
use crate::zip::Zip;

mod loss;

const XML_MAX_BYTES: u64 = 8 << 20;
const XML_NODES_MAX: u32 = 200_000;
const SLIDE_TEXT_MAX_CHARS: usize = 20_000;
const PICTURE_MAX_BYTES: u64 = 64 << 20;
const PICTURES_MAX: usize = 500;
const GROUP_DEPTH_MAX: u32 = 8;
const SHAPES_MAX: usize = 10_000;
/// How many times over a slide's shapes may cover it, so a few kilobytes can't ask for hours of
/// filling.
const COVER_MAX: u64 = 64;
/// More attributes than this on one element is refused before parsing, since the parser checks
/// each for a repeat of the others.
const ATTRIBUTES_MAX: usize = 256;
/// The parser recurses once per level of nesting, so a few hundred bytes nested deeper than this
/// would overflow its thread's stack and take the engine down; real decks stay under 40.
const XML_DEPTH_MAX: usize = 100;
const IMPORT_WITHIN: Duration = Duration::from_secs(300);
const EMU_PER_POINT: f32 = 12_700.0;
/// The smallest and largest slide sides the .pptx format allows, in EMU.
const SIDE_EMU: std::ops::RangeInclusive<u64> = 914_400..=51_206_400;
const NS_R: &str = "http://schemas.openxmlformats.org/officeDocument/2006/relationships";

/// Draws each slide of the presentation at `source` as RGBA no larger than the canvas, handing
/// each page to `page` in order with its speaker notes. Pictures are decoded through `tools`, using `scratch` as the
/// one file they pass through, and left out without them. Gives up once `stop` says so. The
/// page count and size, and the slides, counted from 1, that lost parts of their design.
pub fn render(
    source: &Path,
    tools: Option<&Tools>,
    scratch: &Path,
    stop: &dyn Fn() -> bool,
    mut page: impl FnMut(u32, &[u8], u32, u32, Option<String>) -> Result<()>,
) -> Result<((u32, u32, u32), Vec<u32>)> {
    let started = Instant::now();
    let mut zip = Zip::open(source)?;
    let root = rels(&mut zip, "")?;
    let main = root
        .values()
        .find(|rel| rel.kind == "officeDocument")
        .ok_or_else(|| anyhow!("it isn't a PowerPoint presentation"))?
        .target
        .clone();
    let text = zip.text(&main, XML_MAX_BYTES)?;
    let presentation = parse(&text)?;
    let top = presentation.root_element();
    ensure!(
        top.tag_name().name() == "presentation",
        "it isn't a PowerPoint presentation"
    );
    let size = child(top, "sldSz").ok_or_else(|| anyhow!("it doesn't say its slide size"))?;
    let (deck_wide, deck_high) = (emu(size, "cx"), emu(size, "cy"));
    ensure!(
        SIDE_EMU.contains(&deck_wide) && SIDE_EMU.contains(&deck_high),
        "its slides aren't a size PowerPoint makes"
    );
    let (deck_wide, deck_high) = (real(deck_wide), real(deck_high));
    let scale = (real(CANVAS_WIDTH.into()) / deck_wide).min(real(CANVAS_HEIGHT.into()) / deck_high);
    let pixels = |emu: f32, most: u32| {
        u32::try_from(whole(emu * scale)).map_or(most, |px| px.clamp(1, most))
    };
    let (width, height) = (
        pixels(deck_wide, CANVAS_WIDTH),
        pixels(deck_high, CANVAS_HEIGHT),
    );
    let links = rels(&mut zip, &main)?;
    let slides = child(top, "sldIdLst")
        .into_iter()
        .flat_map(|list| list.children().filter(|n| n.has_tag_name("sldId")))
        .map(|id| {
            id.attribute((NS_R, "id"))
                .and_then(|id| links.get(id))
                .filter(|rel| rel.kind == "slide")
                .map(|rel| rel.target.clone())
                .ok_or_else(|| anyhow!("a slide in its list is missing"))
        })
        .collect::<Result<Vec<_>>>()?;
    ensure!(!slides.is_empty(), "it has no slides");
    ensure!(
        u32::try_from(slides.len()).is_ok_and(|count| count <= MEDIA_PAGES_MAX),
        "it has more than {MEDIA_PAGES_MAX} slides"
    );
    let mut drawing = Drawing {
        zip,
        fonts: crate::render::bundled_fonts(),
        glyphs: SwashCache::new(),
        tools,
        picture_file: scratch.to_owned(),
        pictures: 0,
        deadline: started + IMPORT_WITHIN,
        stop,
        shapes: 0,
        covered: 0,
    };
    let mut lossy = Vec::new();
    (0_u32..).zip(&slides).try_for_each(|(number, slide)| {
        drawing.go_on()?;
        let mut canvas = Canvas::new(width, height);
        let complete = drawing
            .slide(slide, &mut canvas, scale)
            .with_context(|| format!("slide {}", number + 1))?;
        if !complete {
            lossy.push(number + 1);
        }
        let notes = drawing
            .notes(slide)
            .with_context(|| format!("slide {}'s notes", number + 1))?;
        page(number, &canvas.rgba, width, height, notes)
    })?;
    let pages = u32::try_from(slides.len())?;
    Ok(((pages, width, height), lossy))
}

struct Drawing<'t> {
    zip: Zip,
    fonts: FontSystem,
    glyphs: SwashCache,
    tools: Option<&'t Tools>,
    picture_file: PathBuf,
    pictures: usize,
    deadline: Instant,
    stop: &'t dyn Fn() -> bool,
    /// The shapes drawn on this slide, and the pixels they've covered.
    shapes: usize,
    covered: u64,
}

/// Where a shape's EMU land on the page: `x * scale + left`.
#[derive(Clone, Copy)]
struct Place {
    scale: f32,
    left: f32,
    top: f32,
}

impl Place {
    fn rect(self, (x, y, w, h): (f32, f32, f32, f32)) -> Rect {
        Rect {
            x: self.left + x * self.scale,
            y: self.top + y * self.scale,
            w: w * self.scale,
            h: h * self.scale,
        }
    }

    /// The place of a group's shapes, which use the group's own child coordinates.
    fn group(self, xfrm: Node<'_, '_>) -> Self {
        let pair = |name, a, b| child(xfrm, name).map_or((0.0, 0.0), |n| (num(n, a), num(n, b)));
        let (offset_left, offset_top) = pair("off", "x", "y");
        let (wide, _) = pair("ext", "cx", "cy");
        let (inner_left, inner_top) = pair("chOff", "x", "y");
        let (inner_wide, _) = pair("chExt", "cx", "cy");
        let ratio = if inner_wide > 0.0 {
            wide / inner_wide
        } else {
            1.0
        };
        let scale = self.scale * ratio;
        Self {
            scale,
            left: self.left + self.scale * offset_left - scale * inner_left,
            top: self.top + self.scale * offset_top - scale * inner_top,
        }
    }
}

#[derive(Clone, Copy)]
struct Rect {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
}

impl Drawing<'_> {
    /// The words in the body of the slide's notes page, where speaker notes are kept, Keynote's
    /// exported presenter notes too; the notes page's slide picture and number aren't words.
    fn notes(&mut self, slide: &str) -> Result<Option<String>> {
        let Some(part) = rels(&mut self.zip, slide)?
            .into_values()
            .find(|rel| rel.kind == "notesSlide")
            .map(|rel| rel.target)
        else {
            return Ok(None);
        };
        let text = self.zip.text(&part, XML_MAX_BYTES)?;
        let notes = parse(&text)?;
        let Some(shapes) = tree(notes.root_element()) else {
            return Ok(None);
        };
        let words = shapes
            .children()
            .filter(|shape| shape.has_tag_name("sp"))
            .filter(|shape| placeholder_of(*shape).is_some_and(|(_, kind)| kind == "body"))
            .filter_map(|shape| child(shape, "txBody"))
            .flat_map(|body| body.children().filter(|n| n.has_tag_name("p")))
            .map(|paragraph| {
                paragraph
                    .descendants()
                    .filter_map(|n| match n.tag_name().name() {
                        "t" => n.text(),
                        "br" => Some("\n"),
                        _ => None,
                    })
                    .collect::<String>()
            })
            .collect::<Vec<_>>()
            .join("\n");
        let words = words.trim();
        Ok((!words.is_empty()).then(|| words.chars().take(SLIDE_TEXT_MAX_CHARS).collect()))
    }

    fn go_on(&self) -> Result<()> {
        ensure!(!(self.stop)(), "the import was stopped");
        ensure!(
            Instant::now() < self.deadline,
            "it took longer than {} minutes to draw",
            IMPORT_WITHIN.as_secs() / 60
        );
        Ok(())
    }

    /// Counts `rect`'s pixels on the page against the slide's budget.
    fn cover(&mut self, rect: Rect, canvas: &Canvas) -> Result<()> {
        let across = span(whole(rect.x), whole(rect.w), canvas.width).len();
        let down = span(whole(rect.y), whole(rect.h), canvas.height).len();
        let area = u64::from(canvas.width) * u64::from(canvas.height);
        self.covered = self
            .covered
            .saturating_add(u64::try_from(across.saturating_mul(down)).unwrap_or(u64::MAX));
        ensure!(
            self.covered <= COVER_MAX * area,
            "its shapes cover a slide more than {COVER_MAX} times over"
        );
        Ok(())
    }

    /// Draws a slide, and says whether all of its design was drawn.
    fn slide(&mut self, part: &str, canvas: &mut Canvas, scale: f32) -> Result<bool> {
        self.shapes = 0;
        self.covered = 0;
        let text = self.zip.text(part, XML_MAX_BYTES)?;
        let slide = parse(&text)?;
        let links = rels(&mut self.zip, part)?;
        let layout_part = links
            .values()
            .find(|rel| rel.kind == "slideLayout")
            .map(|rel| rel.target.clone());
        let (layout_text, master_part) = match &layout_part {
            Some(layout) => {
                let master = rels(&mut self.zip, layout)?
                    .into_values()
                    .find(|rel| rel.kind == "slideMaster")
                    .map(|rel| rel.target);
                (Some(self.zip.text(layout, XML_MAX_BYTES)?), master)
            }
            None => (None, None),
        };
        let theme_text = master_part.as_deref().and_then(|m| self.theme(m));
        let master_text = master_part
            .map(|m| self.zip.text(&m, XML_MAX_BYTES))
            .transpose()?;
        let layout = layout_text.as_deref().map(parse).transpose()?;
        let master = master_text.as_deref().map(parse).transpose()?;
        let theme = theme_text.as_deref().and_then(|text| parse(text).ok());
        let inherited = [&layout, &master];
        let background = std::iter::once(Some(&slide))
            .chain(inherited.iter().map(|doc| doc.as_ref()))
            .flatten()
            .find_map(|doc| background(doc.root_element()))
            .unwrap_or([255, 255, 255]);
        canvas.fill(
            Rect {
                x: 0.0,
                y: 0.0,
                w: real(canvas.width.into()),
                h: real(canvas.height.into()),
            },
            background,
        );
        let places = Places::new(
            inherited
                .iter()
                .filter_map(|doc| doc.as_ref())
                .filter_map(|doc| tree(doc.root_element()))
                .flat_map(|tree| tree.children().filter(|n| n.has_tag_name("sp"))),
        );
        let chars: usize = slide
            .descendants()
            .filter(|n| n.has_tag_name("t"))
            .filter_map(|n| n.text())
            .map(|t| t.chars().count())
            .sum();
        ensure!(
            chars <= SLIDE_TEXT_MAX_CHARS,
            "it holds more than {SLIDE_TEXT_MAX_CHARS} characters of words"
        );
        let place = Place {
            scale,
            left: 0.0,
            top: 0.0,
        };
        let complete = match tree(slide.root_element()) {
            Some(shapes) => self.shapes(shapes, &links, &places, canvas, place, 0)?,
            None => true,
        };
        let go_on = || self.go_on();
        let page = loss::Page::new(
            &slide,
            layout.as_ref(),
            master.as_ref(),
            theme.as_ref(),
            &go_on,
        );
        Ok(complete && !page.lost()?)
    }

    /// A master's theme, used only to tell what drawing without it loses, so one that can't be
    /// read refuses nothing.
    fn theme(&mut self, master: &str) -> Option<String> {
        let links = rels(&mut self.zip, master).ok()?;
        let theme = links.into_values().find(|rel| rel.kind == "theme")?;
        self.zip.text(&theme.target, XML_MAX_BYTES).ok()
    }

    /// Draws the shapes of a slide or group, and says whether every picture came out.
    fn shapes(
        &mut self,
        tree: Node<'_, '_>,
        links: &HashMap<String, Rel>,
        places: &Places<'_, '_>,
        canvas: &mut Canvas,
        place: Place,
        depth: u32,
    ) -> Result<bool> {
        let mut complete = true;
        ensure!(
            depth <= GROUP_DEPTH_MAX,
            "its groups nest more than {GROUP_DEPTH_MAX} deep"
        );
        for shape in tree.children().filter(Node::is_element) {
            self.go_on()?;
            self.shapes += 1;
            ensure!(
                self.shapes <= SHAPES_MAX,
                "a slide of it has more than {SHAPES_MAX} shapes"
            );
            match shape.tag_name().name() {
                "sp" => {
                    let frame = frame(shape).or_else(|| places.of(shape).and_then(frame));
                    let Some(rect) = frame.map(|f| place.rect(f)) else {
                        continue;
                    };
                    if let Some(fill) = child(shape, "spPr").and_then(solid_fill) {
                        self.cover(rect, canvas)?;
                        canvas.fill(rect, fill);
                    }
                    if let Some(body) = child(shape, "txBody") {
                        self.words(body, rect, place.scale, canvas);
                    }
                }
                "pic" => {
                    let Some(rect) = frame(shape).map(|f| place.rect(f)) else {
                        continue;
                    };
                    let target = shape
                        .descendants()
                        .find(|n| n.has_tag_name("blip"))
                        .and_then(|blip| blip.attribute((NS_R, "embed")))
                        .and_then(|id| links.get(id))
                        .map(|rel| rel.target.clone());
                    complete &= match target {
                        Some(target) => self.picture(&target, rect, canvas)?,
                        None => false,
                    };
                }
                "grpSp" => {
                    let inner = child(shape, "grpSpPr")
                        .and_then(|p| child(p, "xfrm"))
                        .map_or(place, |xfrm| place.group(xfrm));
                    complete &= self.shapes(shape, links, places, canvas, inner, depth + 1)?;
                }
                _ => {}
            }
        }
        Ok(complete)
    }

    /// Draws a picture part stretched into `rect`. One FFmpeg can't read as a still, such as a
    /// drawing kept as a vector, is left out rather than refusing the slide; the answer says
    /// whether it was drawn.
    fn picture(&mut self, part: &str, rect: Rect, canvas: &mut Canvas) -> Result<bool> {
        let Some(tools) = self.tools else {
            return Ok(false);
        };
        self.pictures += 1;
        ensure!(
            self.pictures <= PICTURES_MAX,
            "it holds more than {PICTURES_MAX} pictures"
        );
        let most = |side: u32| 2 * i64::from(side);
        let (w, h) = (whole(rect.w), whole(rect.h));
        let (Ok(w), Ok(h)) = (u32::try_from(w), u32::try_from(h)) else {
            return Ok(false);
        };
        if w == 0
            || h == 0
            || i64::from(w) > most(canvas.width)
            || i64::from(h) > most(canvas.height)
        {
            return Ok(false);
        }
        self.cover(rect, canvas)?;
        let bytes = self.zip.read(part, PICTURE_MAX_BYTES)?;
        crate::home::write_private(&self.picture_file, &bytes)?;
        let decoded = tools.probe(&self.picture_file).and_then(|probe| {
            ensure!(
                probe.format.ends_with("_pipe") && IMAGE_CODECS.contains(&probe.codec.as_str()),
                "not a still picture"
            );
            tools.picture(&self.picture_file, w, h)
        });
        match &decoded {
            Ok(rgba) => canvas.blit((whole(rect.x), whole(rect.y)), (w, h), rgba),
            Err(error) => tracing::warn!(%error, "left out a picture FFmpeg couldn't read"),
        }
        Ok(decoded.is_ok())
    }

    /// Lays out a shape's paragraphs in the bundled sans, keeping each run's size, colour and
    /// weight and each paragraph's alignment; the deck's own fonts aren't loaded.
    fn words(&mut self, body: Node<'_, '_>, rect: Rect, scale: f32, canvas: &mut Canvas) {
        let props = child(body, "bodyPr");
        let inset = |name, default: f32| {
            props
                .and_then(|p| p.attribute(name))
                .and_then(|v| v.parse::<f32>().ok())
                .filter(|v| v.is_finite())
                .unwrap_or(default)
                * scale
        };
        let (left, top) = (inset("lIns", 91_440.0), inset("tIns", 45_720.0));
        let (right, bottom) = (inset("rIns", 91_440.0), inset("bIns", 45_720.0));
        let shrink = props
            .and_then(|p| child(p, "normAutofit"))
            .map_or(100_000.0, |fit| num(fit, "fontScale").max(1.0))
            / 100_000.0;
        let largest = real(canvas.height.into());
        let mut spans: Vec<(String, Attrs<'static>)> = Vec::new();
        let mut aligns = Vec::new();
        for paragraph in body.children().filter(|n| n.has_tag_name("p")) {
            let align = match child(paragraph, "pPr").and_then(|p| p.attribute("algn")) {
                Some("ctr") => Align::Center,
                Some("r") => Align::Right,
                Some("just" | "dist") => Align::Justified,
                _ => Align::Left,
            };
            if !aligns.is_empty() {
                spans.push(("\n".into(), Attrs::new()));
            }
            aligns.push(align);
            for run in paragraph.children().filter(Node::is_element) {
                let props = child(run, "rPr");
                let points = props.map_or(0.0, |p| num(p, "sz")) / 100.0;
                let points = if points > 0.0 { points } else { 18.0 };
                let size = (points * EMU_PER_POINT * scale * shrink.min(1.0)).clamp(1.0, largest);
                let [red, green, blue] = props.and_then(solid_fill).unwrap_or([0, 0, 0]);
                let bold = props.and_then(|p| p.attribute("b")) == Some("1");
                let attrs = Attrs::new()
                    .family(Family::Name(SANS))
                    .color(Color::rgb(red, green, blue))
                    .weight(if bold { Weight::BOLD } else { Weight::NORMAL })
                    .metrics(Metrics::new(size, size * 1.2));
                match run.tag_name().name() {
                    "r" | "fld" => {
                        let text = child(run, "t")
                            .and_then(|t| t.text())
                            .unwrap_or_default()
                            .chars()
                            .map(|c| if c.is_control() { ' ' } else { c })
                            .collect();
                        spans.push((text, attrs));
                    }
                    "br" => {
                        spans.push(("\n".into(), attrs));
                        aligns.push(align);
                    }
                    _ => {}
                }
            }
        }
        let first = spans
            .iter()
            .find_map(|(_, attrs)| attrs.metrics_opt.map(Into::into))
            .unwrap_or(Metrics::new(18.0, 21.6));
        let mut buffer = Buffer::new(&mut self.fonts, first);
        buffer.set_size(Some((rect.w - left - right).max(1.0)), None);
        buffer.set_rich_text(
            spans
                .iter()
                .map(|(text, attrs)| (text.as_str(), attrs.clone())),
            &Attrs::new().family(Family::Name(SANS)),
            Shaping::Advanced,
            None,
        );
        for (line, align) in buffer.lines.iter_mut().zip(&aligns) {
            line.set_align(Some(*align));
        }
        buffer.shape_until_scroll(&mut self.fonts, false);
        let tall = buffer
            .layout_runs()
            .last()
            .map_or(0.0, |run| run.line_top + run.line_height);
        let room = rect.h - top - bottom;
        let down = match props.and_then(|p| p.attribute("anchor")) {
            Some("ctr") => (room - tall) / 2.0,
            Some("b") => room - tall,
            _ => 0.0,
        };
        let (left, top) = (whole(rect.x + left), whole(rect.y + top + down));
        buffer.draw(
            &mut self.fonts,
            &mut self.glyphs,
            Color::rgb(0, 0, 0),
            |x, y, w, h, color| {
                let at = (left + i64::from(x), top + i64::from(y));
                canvas.cover(at, (w, h), color.as_rgba());
            },
        );
    }
}

struct Canvas {
    width: u32,
    height: u32,
    rgba: Vec<u8>,
}

impl Canvas {
    fn new(width: u32, height: u32) -> Self {
        Self {
            width,
            height,
            rgba: vec![255; pixel_index(width) * pixel_index(height) * 4],
        }
    }

    fn fill(&mut self, rect: Rect, [red, green, blue]: [u8; 3]) {
        let columns = span(whole(rect.x), whole(rect.w), self.width);
        let stride = pixel_index(self.width) * 4;
        for row in span(whole(rect.y), whole(rect.h), self.height) {
            let line = row * stride;
            let Some(pixels) = self
                .rgba
                .get_mut(line + columns.start * 4..line + columns.end * 4)
            else {
                continue;
            };
            for pixel in pixels.as_chunks_mut::<4>().0 {
                pixel.copy_from_slice(&[red, green, blue, 255]);
            }
        }
    }

    fn cover(&mut self, (x, y): (i64, i64), (w, h): (u32, u32), color: [u8; 4]) {
        let columns = span(x, w.into(), self.width);
        for row in span(y, h.into(), self.height) {
            for column in columns.clone() {
                self.blend(column, row, color);
            }
        }
    }

    /// Lays `rgba`, a `w` x `h` picture, over the page with its top left at `x`, `y`.
    fn blit(&mut self, (x, y): (i64, i64), (w, h): (u32, u32), rgba: &[u8]) {
        let columns = span(x, w.into(), self.width);
        for row in span(y, h.into(), self.height) {
            for column in columns.clone() {
                let inside =
                    |at: usize, from: i64| usize::try_from(i64::try_from(at).unwrap_or(0) - from);
                let (Ok(across), Ok(down)) = (inside(column, x), inside(row, y)) else {
                    continue;
                };
                let at = (down * pixel_index(w) + across) * 4;
                if let Some(&[red, green, blue, alpha]) = rgba.get(at..at + 4) {
                    self.blend(column, row, [red, green, blue, alpha]);
                }
            }
        }
    }

    fn blend(&mut self, column: usize, row: usize, [red, green, blue, alpha]: [u8; 4]) {
        let at = (row * pixel_index(self.width) + column) * 4;
        let Some(pixel) = self.rgba.get_mut(at..at + 3) else {
            return;
        };
        let alpha = u32::from(alpha);
        for (channel, value) in pixel.iter_mut().zip([red, green, blue]) {
            let mixed = (u32::from(value) * alpha + u32::from(*channel) * (255 - alpha)) / 255;
            *channel = u8::try_from(mixed).unwrap_or(u8::MAX);
        }
    }
}

/// The pixels of `start..start + len` that are on the page, along a side `side` long.
fn span(start: i64, len: i64, side: u32) -> std::ops::Range<usize> {
    let on_page = |at: i64| usize::try_from(at.clamp(0, i64::from(side))).unwrap_or(0);
    on_page(start)..on_page(start.saturating_add(len.max(0)))
}

fn pixel_index(pixels: u32) -> usize {
    usize::try_from(pixels).unwrap_or(usize::MAX)
}

#[allow(
    clippy::cast_precision_loss,
    reason = "slide sides in EMU and pixels are far inside the range f32 holds closely enough"
)]
fn real(value: u64) -> f32 {
    value as f32
}

#[allow(
    clippy::cast_possible_truncation,
    reason = "a float to integer cast saturates, and NaN becomes 0"
)]
fn whole(value: f32) -> i64 {
    value.round() as i64
}

#[derive(Debug, Clone)]
struct Rel {
    kind: String,
    target: String,
}

/// The relationships of `part` ("" for the package), with each target resolved to a part name.
/// Refuses one that leaves the file, except a hyperlink, which is never followed.
fn rels(zip: &mut Zip, part: &str) -> Result<HashMap<String, Rel>> {
    let (dir, file) = part.rsplit_once('/').unwrap_or(("", part));
    let name = if dir.is_empty() {
        format!("_rels/{file}.rels")
    } else {
        format!("{dir}/_rels/{file}.rels")
    };
    if !zip.contains(&name) {
        return Ok(HashMap::new());
    }
    let text = zip.text(&name, XML_MAX_BYTES)?;
    let doc = parse(&text)?;
    let mut links = HashMap::new();
    for rel in doc
        .root_element()
        .children()
        .filter(|n| n.has_tag_name("Relationship"))
    {
        let kind = rel
            .attribute("Type")
            .and_then(|t| t.rsplit('/').next())
            .unwrap_or_default();
        let (Some(id), Some(target)) = (rel.attribute("Id"), rel.attribute("Target")) else {
            bail!("a link in it is incomplete");
        };
        if rel.attribute("TargetMode") == Some("External") {
            ensure!(
                kind == "hyperlink",
                "it links to a file outside itself, which LivePresenter never opens"
            );
            continue;
        }
        let target = resolve(dir, target)?;
        links.insert(
            id.to_owned(),
            Rel {
                kind: kind.to_owned(),
                target,
            },
        );
    }
    Ok(links)
}

/// `target` as a part name, taken from the folder `dir`, with each segment percent-decoded as
/// Office does; refused if it climbs out of the file.
fn resolve(dir: &str, target: &str) -> Result<String> {
    let outside = || anyhow!("a link in it points outside the file");
    ensure!(!target.contains(['\\', '\0', ':', '?', '#']), outside());
    let (mut parts, target) = match target.strip_prefix('/') {
        Some(rooted) => (Vec::new(), rooted),
        None => (
            dir.split('/')
                .filter(|s| !s.is_empty())
                .map(str::to_owned)
                .collect(),
            target,
        ),
    };
    for segment in target.split('/') {
        match decode(segment).ok_or_else(outside)?.as_str() {
            "" | "." => {}
            ".." => {
                parts.pop().ok_or_else(outside)?;
            }
            name => parts.push(name.to_owned()),
        }
    }
    Ok(parts.join("/"))
}

/// One segment of a link with its `%XX` escapes decoded; none if an escape is malformed or
/// decodes to text that isn't UTF-8 or to a character no part name holds.
fn decode(segment: &str) -> Option<String> {
    let mut bytes = Vec::with_capacity(segment.len());
    let mut rest = segment.bytes();
    while let Some(byte) = rest.next() {
        if byte == b'%' {
            let high = char::from(rest.next()?).to_digit(16)?;
            let low = char::from(rest.next()?).to_digit(16)?;
            bytes.push(u8::try_from(high * 16 + low).ok()?);
        } else {
            bytes.push(byte);
        }
    }
    let text = String::from_utf8(bytes).ok()?;
    (!text.contains(['/', '\\', '\0', ':'])).then_some(text)
}

fn parse(text: &str) -> Result<Document<'_>> {
    let (attributes, depth) = shape(text);
    ensure!(
        attributes <= ATTRIBUTES_MAX,
        "a part of it has an element with more than {ATTRIBUTES_MAX} attributes"
    );
    ensure!(
        depth <= XML_DEPTH_MAX,
        "a part of it nests elements more than {XML_DEPTH_MAX} deep"
    );
    crate::xml::parse(text, XML_NODES_MAX)
        .map_err(|_| anyhow!("a part of it isn't XML LivePresenter reads"))
}

/// Upper bounds, found without parsing, on the attributes of any one tag (its `=` signs outside
/// quotes) and on how deep elements nest (comments and CDATA are counted as markup, so only ever
/// over).
fn shape(text: &str) -> (usize, usize) {
    let (mut most, mut count, mut quote) = (0, 0, None);
    let (mut depth, mut deepest) = (0_usize, 0);
    let mut tag: Option<bool> = None;
    let mut last = 0;
    let mut bytes = text.bytes().peekable();
    while let Some(byte) = bytes.next() {
        match (tag, quote, byte) {
            (_, Some(open), _) if byte == open => quote = None,
            (None, None, b'<') => {
                count = 0;
                let opens = !matches!(bytes.peek(), Some(b'/' | b'?' | b'!'));
                if opens {
                    depth += 1;
                    deepest = deepest.max(depth);
                } else if bytes.peek() == Some(&b'/') {
                    depth = depth.saturating_sub(1);
                }
                tag = Some(opens);
            }
            (Some(_), None, b'"' | b'\'') => quote = Some(byte),
            (Some(_), None, b'=') => count += 1,
            (Some(opens), None, b'>') => {
                if opens && last == b'/' {
                    depth = depth.saturating_sub(1);
                }
                (tag, most) = (None, most.max(count));
            }
            _ => {}
        }
        last = byte;
    }
    (most.max(count), deepest)
}

fn child<'a, 'i>(node: Node<'a, 'i>, name: &str) -> Option<Node<'a, 'i>> {
    node.children().find(|n| n.tag_name().name() == name)
}

fn tree<'a, 'i>(root: Node<'a, 'i>) -> Option<Node<'a, 'i>> {
    child(root, "cSld").and_then(|c| child(c, "spTree"))
}

fn num(node: Node<'_, '_>, name: &str) -> f32 {
    node.attribute(name)
        .and_then(|v| v.parse::<f32>().ok())
        .filter(|v| v.is_finite())
        .unwrap_or(0.0)
}

fn emu(node: Node<'_, '_>, name: &str) -> u64 {
    node.attribute(name)
        .and_then(|v| v.parse().ok())
        .unwrap_or(0)
}

/// A shape's offset and size in EMU, from its own properties.
fn frame(shape: Node<'_, '_>) -> Option<(f32, f32, f32, f32)> {
    let props = child(shape, "spPr")?;
    let xfrm = child(props, "xfrm")?;
    let (off, ext) = (child(xfrm, "off")?, child(xfrm, "ext")?);
    Some((num(off, "x"), num(off, "y"), num(ext, "cx"), num(ext, "cy")))
}

/// The layout and master shapes that have a frame, by placeholder index and kind, the layout's
/// first; looked up once per shape rather than searched.
struct Places<'a, 'i> {
    by_index: HashMap<String, Node<'a, 'i>>,
    by_kind: HashMap<String, Node<'a, 'i>>,
}

impl<'a, 'i> Places<'a, 'i> {
    fn new(shapes: impl Iterator<Item = Node<'a, 'i>>) -> Self {
        let mut places = Self {
            by_index: HashMap::new(),
            by_kind: HashMap::new(),
        };
        for shape in shapes.filter(|n| frame(*n).is_some()) {
            if let Some((index, kind)) = placeholder_of(shape) {
                if let Some(index) = index {
                    places.by_index.entry(index).or_insert(shape);
                }
                places.by_kind.entry(kind).or_insert(shape);
            }
        }
        places
    }

    /// The shape a placeholder takes its place from: the same index, else the same kind.
    fn of(&self, shape: Node<'_, '_>) -> Option<Node<'a, 'i>> {
        let (index, kind) = placeholder_of(shape)?;
        index
            .and_then(|index| self.by_index.get(&index))
            .or_else(|| self.by_kind.get(&kind))
            .copied()
    }
}

/// A placeholder's index, if it has one, and kind.
fn placeholder_of(shape: Node<'_, '_>) -> Option<(Option<String>, String)> {
    child(shape, "nvSpPr")
        .and_then(|nv| child(nv, "nvPr"))
        .and_then(|nv| child(nv, "ph"))
        .map(|ph| {
            (
                ph.attribute("idx").map(str::to_owned),
                ph.attribute("type").unwrap_or("body").to_owned(),
            )
        })
}

fn background(root: Node<'_, '_>) -> Option<[u8; 3]> {
    let bg = child(root, "cSld").and_then(|c| child(c, "bg"))?;
    child(bg, "bgPr").and_then(solid_fill)
}

/// The colour of a plain `srgbClr` fill; theme colours and gradients aren't drawn.
fn solid_fill(props: Node<'_, '_>) -> Option<[u8; 3]> {
    child(props, "solidFill")
        .and_then(|fill| child(fill, "srgbClr"))?
        .attribute("val")
        .and_then(hex)
}

fn hex(value: &str) -> Option<[u8; 3]> {
    if value.len() != 6 || !value.is_ascii() {
        return None;
    }
    let channel = |at: usize| u8::from_str_radix(value.get(at..at + 2)?, 16).ok();
    Some([channel(0)?, channel(2)?, channel(4)?])
}
