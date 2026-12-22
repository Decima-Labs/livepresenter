//! Whether a slide drawn by `super` lost any of its design, found by comparing what the drawing
//! used with what the slide, its layout, master and theme ask for. Fonts aren't compared, since
//! every deck is drawn in the bundled sans.

use std::collections::HashMap;
use std::rc::Rc;

use anyhow::Result;
use roxmltree::{Document, Node};

use super::{child, frame, hex, num, placeholder_of, solid_fill, tree};

const FILLS: [&str; 6] = [
    "noFill",
    "solidFill",
    "gradFill",
    "blipFill",
    "pattFill",
    "grpFill",
];
const BLACK: [u8; 3] = [0, 0, 0];
const WHITE: [u8; 3] = [255, 255, 255];

/// What the layout, master and theme ask for is read once a slide: thousands of its paragraphs may
/// share one list of styles as long as the file's limits let it be.
pub(super) struct Page<'a, 'i> {
    slide: Node<'a, 'i>,
    /// The layout, then the master.
    above: Vec<Node<'a, 'i>>,
    /// The placeholders of each of `above`, by index (`#1`) and by kind.
    kin: Vec<HashMap<String, Rc<Placeholder<'a, 'i>>>>,
    /// The master's styles for titles, bodies and other words.
    texts: HashMap<&'a str, Levels<'a, 'i>>,
    palette: Palette<'a, 'i>,
    go_on: &'a dyn Fn() -> Result<()>,
}

struct Placeholder<'a, 'i> {
    kind: String,
    look: Option<Look>,
    body: Option<Node<'a, 'i>>,
    levels: Option<Levels<'a, 'i>>,
}

/// What a shape's own properties say, each none when they don't.
struct Look {
    filled: Option<bool>,
    lined: Option<bool>,
    rectangle: Option<bool>,
    turned: Option<bool>,
    effects: bool,
}

/// A list's paragraph styles, by name.
type Levels<'a, 'i> = HashMap<&'a str, Level<'a, 'i>>;

struct Level<'a, 'i> {
    props: Node<'a, 'i>,
    bulleted: Option<bool>,
    run: Option<Run<'a, 'i>>,
}

struct Run<'a, 'i> {
    props: Node<'a, 'i>,
    ink: Option<Ink>,
    /// Whether it asks for something no run is drawn with.
    undrawn: bool,
}

#[derive(Clone, Copy, PartialEq)]
enum Ink {
    Plain([u8; 3]),
    /// A gradient, a picture, or a colour that can't be told.
    Other,
}

impl From<Option<[u8; 3]>> for Ink {
    fn from(colour: Option<[u8; 3]>) -> Self {
        colour.map_or(Self::Other, Self::Plain)
    }
}

impl<'a, 'i> Page<'a, 'i> {
    pub(super) fn new(
        slide: &'a Document<'i>,
        layout: Option<&'a Document<'i>>,
        master: Option<&'a Document<'i>>,
        theme: Option<&'a Document<'i>>,
        go_on: &'a dyn Fn() -> Result<()>,
    ) -> Self {
        let slide = slide.root_element();
        let master = master.map(Document::root_element);
        let above: Vec<_> = layout
            .map(Document::root_element)
            .into_iter()
            .chain(master)
            .collect();
        let changed = std::iter::once(slide)
            .chain(above.iter().copied())
            .find_map(|root| child(child(root, "clrMapOvr")?, "overrideClrMapping"));
        let palette = Palette {
            map: changed.or_else(|| child(master?, "clrMap")),
            colours: first_of_each(
                theme
                    .and_then(|doc| child(doc.root_element(), "themeElements"))
                    .and_then(|elements| child(elements, "clrScheme")),
                |colour| colour.first_element_child().and_then(fixed),
            ),
        };
        Self {
            slide,
            kin: above
                .iter()
                .map(|root| palette.placeholders(*root))
                .collect(),
            above,
            texts: first_of_each(master.and_then(|root| child(root, "txStyles")), |list| {
                palette.levels(list)
            }),
            palette,
            go_on,
        }
    }

    pub(super) fn lost(&self) -> Result<bool> {
        if self.background_lost() || self.art_lost() {
            return Ok(true);
        }
        let shapes = tree(self.slide)
            .into_iter()
            .flat_map(|tree| tree.children());
        self.any_lost(shapes, |shape| self.shape_lost(shape))
    }

    /// Whether any of `items` lost something, giving up between them once the import is stopped.
    fn any_lost<T>(
        &self,
        items: impl Iterator<Item = T>,
        lost: impl Fn(T) -> Result<bool>,
    ) -> Result<bool> {
        for item in items {
            (self.go_on)()?;
            if lost(item)? {
                return Ok(true);
            }
        }
        Ok(false)
    }

    fn background_lost(&self) -> bool {
        let pages = || std::iter::once(self.slide).chain(self.above.iter().copied());
        let drawn = pages().find_map(super::background).unwrap_or(WHITE);
        let Some(asked) = pages().find_map(|root| child(child(root, "cSld")?, "bg")) else {
            return false;
        };
        let asked = match child(asked, "bgPr") {
            Some(props) => paint(props).and_then(|fill| self.palette.solid(fill)),
            // 1001 is the theme's first background, which is the plain colour.
            None => child(asked, "bgRef")
                .filter(|plain| plain.attribute("idx") == Some("1001"))
                .and_then(|plain| self.palette.colour(plain.first_element_child()?)),
        };
        asked != Some(drawn)
    }

    /// Whether the layout or master puts anything of its own on the slide, such as a logo; only
    /// the slide's own shapes are drawn.
    fn art_lost(&self) -> bool {
        let mut shown = shows_art(self.slide);
        self.above.iter().any(|root| {
            let here = shown;
            shown = shown && shows_art(*root);
            here && tree(*root).is_some_and(|shapes| {
                shapes
                    .children()
                    .any(|shape| is_drawn(shape) && !is_placeholder(shape) && !is_hidden(shape))
            })
        })
    }

    fn shape_lost(&self, shape: Node<'a, 'i>) -> Result<bool> {
        if !is_drawn(shape) || is_hidden(shape) {
            return Ok(false);
        }
        match shape.tag_name().name() {
            "sp" => self.box_lost(shape),
            "pic" => Ok(picture_lost(shape)),
            "grpSp" => {
                if child(shape, "grpSpPr").is_some_and(|props| turned(props) || has_effects(props))
                {
                    return Ok(true);
                }
                self.any_lost(shape.children(), |inner| self.shape_lost(inner))
            }
            _ => Ok(true),
        }
    }

    fn box_lost(&self, shape: Node<'a, 'i>) -> Result<bool> {
        let kin = self.kin(shape);
        let words = child(shape, "txBody").filter(|body| has_words(*body));
        let own = child(shape, "spPr");
        let own_fill = own.and_then(paint);
        if words.is_none() && own_fill.is_none() && placeholder_of(shape).is_some() {
            return Ok(false);
        }
        let own_look = own.map(Look::of);
        let looks = || {
            own_look
                .iter()
                .chain(kin.iter().filter_map(|k| k.look.as_ref()))
        };
        let styled = |name| {
            child(shape, "style")
                .and_then(|style| child(style, name))
                .is_some_and(|style| style.attribute("idx").is_some_and(|idx| idx != "0"))
        };
        let filled = looks()
            .find_map(|look| look.filled)
            .unwrap_or_else(|| styled("fillRef"));
        let lined = looks()
            .find_map(|look| look.lined)
            .unwrap_or_else(|| styled("lnRef"));
        if !filled && !lined && words.is_none() {
            return Ok(false);
        }
        let asked = own_fill.and_then(|fill| self.palette.solid(fill));
        if lined
            || (filled && (asked.is_none() || asked != own.and_then(solid_fill)))
            || (filled && looks().find_map(|look| look.rectangle) == Some(false))
            || looks().any(|look| look.effects)
            || looks().find_map(|look| look.turned).unwrap_or(true)
        {
            return Ok(true);
        }
        words.map_or(Ok(false), |body| self.words_lost(shape, body, &kin))
    }

    fn words_lost(
        &self,
        shape: Node<'a, 'i>,
        body: Node<'a, 'i>,
        kin: &[&Placeholder<'a, 'i>],
    ) -> Result<bool> {
        let own = child(body, "bodyPr");
        let props = |name| {
            own.into_iter()
                .chain(kin.iter().filter_map(|k| k.body))
                .find_map(|props| props.attribute(name))
        };
        let own_anchor = own.and_then(|own| own.attribute("anchor"));
        if props("vert").is_some_and(|way| way != "horz")
            || props("rot").is_some_and(|turn| turn != "0")
            || props("anchor").unwrap_or("t") != own_anchor.unwrap_or("t")
        {
            return Ok(true);
        }
        let master = placeholder_of(shape).and_then(|(_, kind)| {
            self.texts.get(match kind.as_str() {
                "title" | "ctrTitle" => "titleStyle",
                "dt" | "ftr" | "sldNum" => "otherStyle",
                _ => "bodyStyle",
            })
        });
        let own = child(body, "lstStyle").map(|list| self.palette.levels(list));
        let lists: Vec<_> = own
            .iter()
            .chain(kin.iter().filter_map(|k| k.levels.as_ref()))
            .chain(master)
            .collect();
        let plain = child(shape, "style")
            .and_then(|style| child(style, "fontRef"))
            .and_then(|font| font.first_element_child())
            .map_or_else(
                || self.palette.named("tx1").or(Some(BLACK)),
                |font| self.palette.colour(font),
            );
        self.any_lost(
            body.children()
                .filter(|p| p.has_tag_name("p") && has_words(*p)),
            |paragraph| self.paragraph_lost(paragraph, &lists, plain.into()),
        )
    }

    /// `plain` is the colour of words that ask for none.
    fn paragraph_lost(
        &self,
        paragraph: Node<'a, 'i>,
        lists: &[&Levels<'a, 'i>],
        plain: Ink,
    ) -> Result<bool> {
        let own = child(paragraph, "pPr").map(|props| self.palette.level(props));
        let own_attribute = |name| own.as_ref().and_then(|own| own.props.attribute(name));
        let level = own_attribute("lvl")
            .and_then(|level| level.parse::<u32>().ok())
            .map_or(1, |level| level.min(8) + 1);
        let level = format!("lvl{level}pPr");
        let styles: Vec<_> = lists
            .iter()
            .filter_map(|list| list.get(level.as_str()))
            .collect();
        let props = || own.iter().chain(styles.iter().copied());
        if props()
            .find_map(|p| p.props.attribute("algn"))
            .is_some_and(|align| align != own_attribute("algn").unwrap_or("l"))
            || props().find_map(|p| p.bulleted) == Some(true)
        {
            return Ok(true);
        }
        self.any_lost(paragraph.children().filter(Node::is_element), |run| {
            Ok(match run.tag_name().name() {
                "pPr" | "br" | "endParaRPr" => false,
                "r" | "fld" => has_words(run) && self.run_lost(run, &styles, plain),
                _ => true,
            })
        })
    }

    /// Whether a run's words are drawn in another size, weight or colour than they ask for, or
    /// without a mark or effect they have.
    fn run_lost(&self, run: Node<'a, 'i>, styles: &[&Level<'a, 'i>], plain: Ink) -> bool {
        let own = child(run, "rPr").map(|props| self.palette.run(props));
        let props = || {
            own.iter()
                .chain(styles.iter().filter_map(|s| s.run.as_ref()))
        };
        let asked = |name| props().find_map(|p| p.props.attribute(name));
        let drawn = |name| own.as_ref().and_then(|p| p.props.attribute(name));
        let marked = ["i", "u", "strike", "cap", "baseline"]
            .into_iter()
            .filter_map(asked)
            .any(|mark| !["0", "0%", "false", "none", "noStrike"].contains(&mark));
        let colour = own.as_ref().and_then(|p| solid_fill(p.props));
        marked
            || asked("sz").unwrap_or("1800") != drawn("sz").unwrap_or("1800")
            || matches!(asked("b"), Some("1" | "true")) != (drawn("b") == Some("1"))
            || props().find_map(|p| p.ink).unwrap_or(plain) != Ink::Plain(colour.unwrap_or(BLACK))
            || props().any(|p| p.undrawn)
    }

    /// The layout's and master's placeholders that `shape` takes what it doesn't say from.
    fn kin(&self, shape: Node<'_, '_>) -> Vec<&Placeholder<'a, 'i>> {
        let Some((index, mut kind)) = placeholder_of(shape) else {
            return Vec::new();
        };
        let mut index = index.map(|index| format!("#{index}"));
        let mut found = Vec::new();
        for places in &self.kin {
            let broader = match kind.as_str() {
                "ctrTitle" => "title",
                "subTitle" | "obj" => "body",
                same => same,
            };
            // Only the layout is matched by index; a master numbers its own.
            let place = index
                .take()
                .and_then(|index| places.get(&index))
                .or_else(|| places.get(&kind))
                .or_else(|| places.get(broader));
            if let Some(place) = place {
                kind.clone_from(&place.kind);
                found.push(&**place);
            }
        }
        found
    }
}

/// The theme's colours, and the slide's, layout's or master's map of the names slides use to them.
struct Palette<'a, 'i> {
    map: Option<Node<'a, 'i>>,
    colours: HashMap<&'a str, Option<[u8; 3]>>,
}

impl<'a, 'i> Palette<'a, 'i> {
    /// The one plain colour a fill asks for; none for a gradient, picture or see-through fill.
    fn solid(&self, fill: Node<'_, '_>) -> Option<[u8; 3]> {
        fill.has_tag_name("solidFill")
            .then(|| fill.first_element_child())
            .flatten()
            .and_then(|colour| self.colour(colour))
    }

    fn colour(&self, colour: Node<'_, '_>) -> Option<[u8; 3]> {
        if colour.first_element_child().is_some() {
            return None;
        }
        match colour.tag_name().name() {
            "schemeClr" => self.named(colour.attribute("val")?),
            _ => fixed(colour),
        }
    }

    fn named(&self, name: &str) -> Option<[u8; 3]> {
        let name = self.map.and_then(|map| map.attribute(name)).unwrap_or(name);
        self.colours.get(name).copied().flatten()
    }

    fn placeholders(&self, root: Node<'a, 'i>) -> HashMap<String, Rc<Placeholder<'a, 'i>>> {
        let mut found = HashMap::new();
        for shape in tree(root).into_iter().flat_map(|tree| tree.children()) {
            let Some((index, kind)) = placeholder_of(shape) else {
                continue;
            };
            let body = child(shape, "txBody");
            let place = Rc::new(Placeholder {
                kind: kind.clone(),
                look: child(shape, "spPr").map(Look::of),
                body: body.and_then(|body| child(body, "bodyPr")),
                levels: body
                    .and_then(|body| child(body, "lstStyle"))
                    .map(|list| self.levels(list)),
            });
            if let Some(index) = index {
                found
                    .entry(format!("#{index}"))
                    .or_insert_with(|| Rc::clone(&place));
            }
            found.entry(kind).or_insert(place);
        }
        found
    }

    fn levels(&self, list: Node<'a, 'i>) -> Levels<'a, 'i> {
        first_of_each(Some(list), |props| self.level(props))
    }

    fn level(&self, props: Node<'a, 'i>) -> Level<'a, 'i> {
        Level {
            props,
            bulleted: props
                .children()
                .map(|n| n.tag_name().name())
                .find(|name| ["buNone", "buChar", "buAutoNum", "buBlip"].contains(name))
                .map(|bullet| bullet != "buNone"),
            run: child(props, "defRPr").map(|props| self.run(props)),
        }
    }

    fn run(&self, props: Node<'a, 'i>) -> Run<'a, 'i> {
        Run {
            props,
            ink: paint(props).map(|fill| self.solid(fill).into()),
            undrawn: has_effects(props)
                || child(props, "highlight").is_some()
                || child(props, "hlinkClick").is_some()
                || is_outlined(props),
        }
    }
}

impl Look {
    fn of(props: Node<'_, '_>) -> Self {
        Self {
            filled: paint(props).map(is_paint),
            lined: child(props, "ln").and_then(paint).map(is_paint),
            rectangle: is_rectangle(props),
            turned: child(props, "xfrm").map(|_| turned(props)),
            effects: has_effects(props),
        }
    }
}

/// What `read` makes of the first element of each name in `list`, by that name.
fn first_of_each<'a, 'i, T>(
    list: Option<Node<'a, 'i>>,
    read: impl Fn(Node<'a, 'i>) -> T,
) -> HashMap<&'a str, T> {
    let mut found = HashMap::new();
    for item in list.into_iter().flat_map(|list| list.children()) {
        if item.is_element() {
            found
                .entry(item.tag_name().name())
                .or_insert_with(|| read(item));
        }
    }
    found
}

fn fixed(colour: Node<'_, '_>) -> Option<[u8; 3]> {
    match colour.tag_name().name() {
        "srgbClr" => hex(colour.attribute("val")?),
        "sysClr" => hex(colour.attribute("lastClr")?),
        _ => None,
    }
}

fn picture_lost(shape: Node<'_, '_>) -> bool {
    let fill = child(shape, "blipFill");
    let within = |name| fill.and_then(|fill| child(fill, name));
    let cropped = within("srcRect").is_some_and(|crop| {
        ["l", "t", "r", "b"]
            .iter()
            .any(|side| num(crop, side) != 0.0)
    });
    let recoloured = within("blip").is_some_and(|blip| {
        blip.children()
            .any(|n| n.is_element() && !n.has_tag_name("extLst"))
    });
    let moving = shape
        .descendants()
        .any(|n| matches!(n.tag_name().name(), "videoFile" | "audioFile"));
    frame(shape).is_none()
        || cropped
        || recoloured
        || moving
        || within("tile").is_some()
        || child(shape, "spPr").is_some_and(|props| {
            turned(props)
                || has_effects(props)
                || is_outlined(props)
                || is_rectangle(props) == Some(false)
        })
}

fn paint<'a, 'i>(props: Node<'a, 'i>) -> Option<Node<'a, 'i>> {
    props
        .children()
        .find(|n| FILLS.contains(&n.tag_name().name()))
}

fn is_paint(fill: Node<'_, '_>) -> bool {
    !fill.has_tag_name("noFill")
}

fn is_outlined(props: Node<'_, '_>) -> bool {
    child(props, "ln").and_then(paint).is_some_and(is_paint)
}

fn has_words(node: Node<'_, '_>) -> bool {
    node.descendants()
        .any(|n| n.has_tag_name("t") && n.text().is_some_and(|text| !text.trim().is_empty()))
}

fn has_effects(props: Node<'_, '_>) -> bool {
    child(props, "effectLst").is_some_and(|effects| effects.has_children())
        || ["effectDag", "scene3d", "sp3d"]
            .iter()
            .any(|name| child(props, name).is_some())
}

/// Whether the shape is a plain rectangle, when it says what it is.
fn is_rectangle(props: Node<'_, '_>) -> Option<bool> {
    child(props, "prstGeom")
        .map(|shape| shape.attribute("prst") == Some("rect"))
        .or_else(|| child(props, "custGeom").map(|_| false))
}

fn turned(props: Node<'_, '_>) -> bool {
    child(props, "xfrm").is_some_and(|xfrm| {
        num(xfrm, "rot") != 0.0
            || ["flipH", "flipV"]
                .iter()
                .any(|flip| matches!(xfrm.attribute(*flip), Some("1" | "true")))
    })
}

fn shows_art(root: Node<'_, '_>) -> bool {
    !matches!(root.attribute("showMasterSp"), Some("0" | "false"))
}

fn is_drawn(shape: Node<'_, '_>) -> bool {
    let name = shape.tag_name().name();
    shape.is_element() && !matches!(name, "nvGrpSpPr" | "grpSpPr" | "extLst")
}

/// What a shape, picture, table or group says about itself, in its first child whatever its kind.
fn about<'a, 'i>(shape: Node<'a, 'i>, name: &str) -> Option<Node<'a, 'i>> {
    shape.first_element_child().and_then(|nv| child(nv, name))
}

fn is_placeholder(shape: Node<'_, '_>) -> bool {
    about(shape, "nvPr").is_some_and(|nv| child(nv, "ph").is_some())
}

fn is_hidden(shape: Node<'_, '_>) -> bool {
    about(shape, "cNvPr").is_some_and(|nv| matches!(nv.attribute("hidden"), Some("1" | "true")))
}
