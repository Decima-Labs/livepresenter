//! Whether a slide drawn by `super` lost any of its design, found by comparing what the drawing
//! used with what the slide, its layout, master and theme ask for. Fonts aren't compared, since
//! every deck is drawn in the bundled sans.

use std::collections::HashMap;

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

pub(super) struct Page<'a, 'i> {
    slide: Node<'a, 'i>,
    /// The layout, then the master.
    above: Vec<Node<'a, 'i>>,
    /// The placeholders of each of `above`, by index (`#1`) and by kind.
    kin: Vec<HashMap<String, Node<'a, 'i>>>,
    master: Option<Node<'a, 'i>>,
    colours: Option<Node<'a, 'i>>,
}

impl<'a, 'i> Page<'a, 'i> {
    pub(super) fn new(
        slide: &'a Document<'i>,
        layout: Option<&'a Document<'i>>,
        master: Option<&'a Document<'i>>,
        theme: Option<&'a Document<'i>>,
    ) -> Self {
        let master = master.map(Document::root_element);
        let above: Vec<_> = layout
            .map(Document::root_element)
            .into_iter()
            .chain(master)
            .collect();
        Self {
            slide: slide.root_element(),
            kin: above.iter().map(|root| placeholders(*root)).collect(),
            above,
            master,
            colours: theme
                .and_then(|doc| child(doc.root_element(), "themeElements"))
                .and_then(|elements| child(elements, "clrScheme")),
        }
    }

    pub(super) fn lost(&self) -> bool {
        self.background_lost()
            || self.art_lost()
            || tree(self.slide).is_some_and(|shapes| shapes.children().any(|s| self.shape_lost(s)))
    }

    fn background_lost(&self) -> bool {
        let pages = || std::iter::once(self.slide).chain(self.above.iter().copied());
        let drawn = pages().find_map(super::background).unwrap_or(WHITE);
        let Some(asked) = pages().find_map(|root| child(child(root, "cSld")?, "bg")) else {
            return false;
        };
        let asked = match child(asked, "bgPr") {
            Some(props) => paint(props).and_then(|fill| self.solid(fill)),
            // 1001 is the theme's first background, which is the plain colour.
            None => child(asked, "bgRef")
                .filter(|plain| plain.attribute("idx") == Some("1001"))
                .and_then(|plain| self.colour(plain.first_element_child()?)),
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

    fn shape_lost(&self, shape: Node<'a, 'i>) -> bool {
        if !is_drawn(shape) || is_hidden(shape) {
            return false;
        }
        match shape.tag_name().name() {
            "sp" => self.box_lost(shape),
            "pic" => picture_lost(shape),
            "grpSp" => {
                child(shape, "grpSpPr").is_some_and(|props| turned(props) || has_effects(props))
                    || shape.children().any(|inner| self.shape_lost(inner))
            }
            _ => true,
        }
    }

    fn box_lost(&self, shape: Node<'a, 'i>) -> bool {
        let kin = self.kin(shape);
        let words = child(shape, "txBody").filter(|body| has_words(*body));
        let own = child(shape, "spPr");
        let own_fill = own.and_then(paint);
        if words.is_none() && own_fill.is_none() && placeholder_of(shape).is_some() {
            return false;
        }
        let props = || {
            own.into_iter()
                .chain(kin.iter().filter_map(|k| child(*k, "spPr")))
        };
        let styled = |name| {
            child(shape, "style")
                .and_then(|style| child(style, name))
                .is_some_and(|style| style.attribute("idx").is_some_and(|idx| idx != "0"))
        };
        let filled = props()
            .find_map(paint)
            .map_or_else(|| styled("fillRef"), is_paint);
        let lined = props()
            .find_map(|p| child(p, "ln").and_then(paint))
            .map_or_else(|| styled("lnRef"), is_paint);
        if !filled && !lined && words.is_none() {
            return false;
        }
        let asked = own_fill.and_then(|fill| self.solid(fill));
        lined
            || (filled && (asked.is_none() || asked != own.and_then(solid_fill)))
            || (filled && props().find_map(is_rectangle) == Some(false))
            || props().any(has_effects)
            || props()
                .find(|p| child(*p, "xfrm").is_some())
                .is_none_or(turned)
            || words.is_some_and(|body| self.words_lost(shape, body, &kin))
    }

    fn words_lost(&self, shape: Node<'a, 'i>, body: Node<'a, 'i>, kin: &[Node<'a, 'i>]) -> bool {
        let bodies = || std::iter::once(body).chain(kin.iter().filter_map(|k| child(*k, "txBody")));
        let props = |name| bodies().find_map(|b| child(b, "bodyPr")?.attribute(name));
        let own_anchor = child(body, "bodyPr").and_then(|own| own.attribute("anchor"));
        if props("vert").is_some_and(|way| way != "horz")
            || props("rot").is_some_and(|turn| turn != "0")
            || props("anchor").unwrap_or("t") != own_anchor.unwrap_or("t")
        {
            return true;
        }
        let master = placeholder_of(shape).and_then(|(_, kind)| {
            let style = match kind.as_str() {
                "title" | "ctrTitle" => "titleStyle",
                "dt" | "ftr" | "sldNum" => "otherStyle",
                _ => "bodyStyle",
            };
            child(child(self.master?, "txStyles")?, style)
        });
        let lists: Vec<_> = bodies()
            .filter_map(|b| child(b, "lstStyle"))
            .chain(master)
            .collect();
        let font = child(shape, "style")
            .and_then(|style| child(style, "fontRef"))
            .and_then(|font| font.first_element_child());
        body.children()
            .filter(|p| p.has_tag_name("p") && has_words(*p))
            .any(|paragraph| self.paragraph_lost(paragraph, &lists, font))
    }

    fn paragraph_lost(
        &self,
        paragraph: Node<'a, 'i>,
        lists: &[Node<'a, 'i>],
        font: Option<Node<'a, 'i>>,
    ) -> bool {
        let own = child(paragraph, "pPr");
        let level = own
            .and_then(|p| p.attribute("lvl")?.parse::<u32>().ok())
            .map_or(1, |level| level.min(8) + 1);
        let level = format!("lvl{level}pPr");
        let styles: Vec<_> = lists
            .iter()
            .filter_map(|list| child(*list, &level))
            .collect();
        let props = || own.into_iter().chain(styles.iter().copied());
        let own_align = own.and_then(|p| p.attribute("algn"));
        let bullet = props().find_map(|p| {
            p.children().find(|n| {
                ["buNone", "buChar", "buAutoNum", "buBlip"].contains(&n.tag_name().name())
            })
        });
        props()
            .find_map(|p| p.attribute("algn"))
            .is_some_and(|align| align != own_align.unwrap_or("l"))
            || bullet.is_some_and(|bullet| !bullet.has_tag_name("buNone"))
            || paragraph.children().filter(Node::is_element).any(|run| {
                match run.tag_name().name() {
                    "pPr" | "br" | "endParaRPr" => false,
                    "r" | "fld" => has_words(run) && self.run_lost(run, &styles, font),
                    _ => true,
                }
            })
    }

    /// Whether a run's words are drawn in another size, weight or colour than they ask for, or
    /// without a mark or effect they have.
    fn run_lost(
        &self,
        run: Node<'a, 'i>,
        styles: &[Node<'a, 'i>],
        font: Option<Node<'a, 'i>>,
    ) -> bool {
        let own = child(run, "rPr");
        let props = || {
            own.into_iter()
                .chain(styles.iter().filter_map(|style| child(*style, "defRPr")))
        };
        let asked = |name| props().find_map(|p| p.attribute(name));
        let drawn = |name| own.and_then(|p| p.attribute(name));
        let marked = ["i", "u", "strike", "cap", "baseline"]
            .into_iter()
            .filter_map(asked)
            .any(|mark| !["0", "0%", "false", "none", "noStrike"].contains(&mark));
        let colour = match (props().find_map(paint), font) {
            (Some(fill), _) => self.solid(fill),
            (None, Some(font)) => self.colour(font),
            (None, None) => self.named("tx1").or(Some(BLACK)),
        };
        marked
            || asked("sz").unwrap_or("1800") != drawn("sz").unwrap_or("1800")
            || matches!(asked("b"), Some("1" | "true")) != (drawn("b") == Some("1"))
            || colour != Some(own.and_then(solid_fill).unwrap_or(BLACK))
            || props().any(|p| {
                has_effects(p)
                    || child(p, "highlight").is_some()
                    || child(p, "hlinkClick").is_some()
                    || is_outlined(p)
            })
    }

    /// The layout's and master's placeholders that `shape` takes what it doesn't say from.
    fn kin(&self, shape: Node<'_, '_>) -> Vec<Node<'a, 'i>> {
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
                kind = placeholder_of(*place).map_or(kind, |(_, kind)| kind);
                found.push(*place);
            }
        }
        found
    }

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

    /// A theme colour by the name slides use, through the slide's, layout's or master's map.
    fn named(&self, name: &str) -> Option<[u8; 3]> {
        let changed = std::iter::once(self.slide)
            .chain(self.above.iter().copied())
            .find_map(|root| child(child(root, "clrMapOvr")?, "overrideClrMapping"));
        let map = changed.or_else(|| child(self.master?, "clrMap"));
        let name = map.and_then(|map| map.attribute(name)).unwrap_or(name);
        fixed(child(self.colours?, name)?.first_element_child()?)
    }
}

fn fixed(colour: Node<'_, '_>) -> Option<[u8; 3]> {
    match colour.tag_name().name() {
        "srgbClr" => hex(colour.attribute("val")?),
        "sysClr" => hex(colour.attribute("lastClr")?),
        _ => None,
    }
}

fn placeholders<'a, 'i>(root: Node<'a, 'i>) -> HashMap<String, Node<'a, 'i>> {
    let mut found = HashMap::new();
    for shape in tree(root).into_iter().flat_map(|tree| tree.children()) {
        if let Some((index, kind)) = placeholder_of(shape) {
            if let Some(index) = index {
                found.entry(format!("#{index}")).or_insert(shape);
            }
            found.entry(kind).or_insert(shape);
        }
    }
    found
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
