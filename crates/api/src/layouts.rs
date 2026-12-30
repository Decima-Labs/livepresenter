//! Layouts: where things sit on a slide. A layout places the slide's words, fixed text, shapes and
//! pictures on the canvas, 1080 high and as wide as the audience display's shape; the theme a slide is shown in still says how words look
//! wherever a box doesn't say otherwise.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::SlideText;
use crate::library::{Label, LayoutId, MediaId};
use crate::routes;
use crate::theme::{
    Align, CANVAS_HEIGHT, CANVAS_WIDTH_MAX, FontFamily, FontSize, LineSpacing, Position, Rgb,
    TextEffects, ThemeId,
};

pub const LAYOUTS_MAX: usize = 100;
pub const LAYOUT_ITEMS_MAX: usize = 32;

/// Things placed on a slide over the theme's background. Shapes and pictures are drawn in order,
/// so a later one covers an earlier one, and words and text are drawn over all of them.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Layout {
    pub id: LayoutId,
    pub name: Label,
    pub items: Items,
}

/// A layout drawn as the audience would see it, without saving it or changing what is live.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct LayoutPreview {
    pub layout: Layout,
    /// The theme the words are shown in; left out, the plain theme.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub theme: Option<ThemeId>,
    /// The words to put in the layout's words box; left out, a sample line.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text: Option<SlideText>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct LayoutList {
    pub layouts: Vec<Layout>,
}

/// One thing on the slide and the box it fills.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Item {
    pub frame: Frame,
    pub content: Content,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub build: Option<crate::builds::Build>,
}

impl Item {
    #[must_use]
    pub fn plain(frame: Frame, content: Content) -> Self {
        Self {
            frame,
            content,
            build: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Content {
    /// Where the words of the slide shown in this layout go; a layout has at most one.
    Words {
        #[serde(default, skip_serializing_if = "BoxStyle::is_theirs")]
        style: BoxStyle,
    },
    /// Words that stay the same on every slide, such as a heading.
    Text {
        text: SlideText,
        #[serde(default, skip_serializing_if = "BoxStyle::is_theirs")]
        style: BoxStyle,
    },
    Shape {
        shape: ShapeKind,
        fill: Rgb,
        opacity: Opacity,
    },
    /// A still from the media library: an image, or a presentation's first page.
    Media { media: MediaId, fit: Fit },
}

/// How words in a box differ from the theme's; whatever is left out is the theme's.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct BoxStyle {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color: Option<Rgb>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub font: Option<FontFamily>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size: Option<FontSize>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub align: Option<Align>,
    /// Where the words sit in the box's height.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub position: Option<Position>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bold: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub italic: Option<bool>,
    /// Drawn in capitals however the words are typed.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub all_caps: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub line_spacing: Option<LineSpacing>,
    /// The box's own shadow, outline and glow, in place of the theme's.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub effects: Option<TextEffects>,
}

impl BoxStyle {
    #[must_use]
    pub fn is_theirs(&self) -> bool {
        *self == Self::default()
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum ShapeKind {
    Rectangle,
    Ellipse,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Fit {
    /// The whole picture, inside the box.
    Fit,
    /// The box covered, cropping what spills over.
    Fill,
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum LayoutError {
    #[error("a layout places 1 to {LAYOUT_ITEMS_MAX} items")]
    Count,
    #[error("a layout has at most one words box")]
    Words,
    #[error(
        "a frame is at least 1 pixel wide and high and lies inside a canvas {CANVAS_HEIGHT} high and at most {CANVAS_WIDTH_MAX} wide"
    )]
    Frame,
    #[error("an opacity is 0 to 100 percent")]
    Opacity,
    #[error("{0}")]
    Build(#[from] crate::builds::BuildError),
}

/// A layout's items: 1 to 32, at most one of them the slide's words.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "Vec<Item>", into = "Vec<Item>")]
pub struct Items(Vec<Item>);

impl Items {
    #[must_use]
    pub fn items(&self) -> &[Item] {
        &self.0
    }
}

impl TryFrom<Vec<Item>> for Items {
    type Error = LayoutError;

    fn try_from(items: Vec<Item>) -> Result<Self, LayoutError> {
        if !(1..=LAYOUT_ITEMS_MAX).contains(&items.len()) {
            return Err(LayoutError::Count);
        }
        let words = items
            .iter()
            .filter(|item| matches!(item.content, Content::Words { .. }))
            .count();
        if words > 1 {
            return Err(LayoutError::Words);
        }
        for item in &items {
            if let Some(build) = item.build {
                build.check()?;
            }
        }
        Ok(Self(items))
    }
}

impl From<Items> for Vec<Item> {
    fn from(items: Items) -> Self {
        items.0
    }
}

impl JsonSchema for Items {
    fn schema_name() -> Cow<'static, str> {
        "LayoutItems".into()
    }

    fn json_schema(generator: &mut SchemaGenerator) -> Schema {
        let item = generator.subschema_for::<Item>().to_value();
        json_schema!({
            "type": "array",
            "items": item,
            "minItems": 1,
            "maxItems": LAYOUT_ITEMS_MAX,
            "description": "Drawn in order, each over the ones before; at most one is the words",
        })
    }
}

/// A box on the canvas, in pixels from its top left corner, scaled with the screen. Past the edge of
/// a canvas narrower than the widest it is cut off.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(try_from = "FrameFields")]
pub struct Frame {
    pub x: u16,
    pub y: u16,
    pub width: u16,
    pub height: u16,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
#[schemars(rename = "Frame")]
struct FrameFields {
    x: u16,
    y: u16,
    width: u16,
    height: u16,
}

impl TryFrom<FrameFields> for Frame {
    type Error = LayoutError;

    fn try_from(fields: FrameFields) -> Result<Self, LayoutError> {
        let fits = |at: u16, length: u16, canvas: u32| {
            length > 0 && u32::from(at) + u32::from(length) <= canvas
        };
        if fits(fields.x, fields.width, CANVAS_WIDTH_MAX)
            && fits(fields.y, fields.height, CANVAS_HEIGHT)
        {
            Ok(Self {
                x: fields.x,
                y: fields.y,
                width: fields.width,
                height: fields.height,
            })
        } else {
            Err(LayoutError::Frame)
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u8", into = "u8")]
pub struct Opacity(u8);

impl Opacity {
    #[must_use]
    pub fn percent(self) -> u8 {
        self.0
    }
}

impl TryFrom<u8> for Opacity {
    type Error = LayoutError;

    fn try_from(percent: u8) -> Result<Self, LayoutError> {
        if percent <= 100 {
            Ok(Self(percent))
        } else {
            Err(LayoutError::Opacity)
        }
    }
}

impl From<Opacity> for u8 {
    fn from(opacity: Opacity) -> Self {
        opacity.0
    }
}

impl JsonSchema for Opacity {
    fn schema_name() -> Cow<'static, str> {
        "Opacity".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({ "type": "integer", "minimum": 0, "maximum": 100, "description": "Percent: 0 is clear, 100 solid" })
    }
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let stored = generator.subschema_for::<Layout>().to_value();
    let ok = |description: &str, schema: &Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let body = json!({ "required": true, "content": { "application/json": { "schema": stored } } });
    let id = json!([{ "name": "id", "in": "path", "required": true, "schema": generator.subschema_for::<LayoutId>().to_value() }]);
    let operation = |name: &str, scope: &str, leaf: &str, summary: &str, said: &str| {
        json!({
            "operationId": name,
            "summary": summary,
            "x-scope": scope,
            "x-cli": format!("layout {leaf}"),
            "responses": ok(said, &stored),
        })
    };
    let with = |mut operation: Value, extra: &[(&str, &Value)]| {
        if let Value::Object(fields) = &mut operation {
            for (key, value) in extra {
                fields.insert((*key).into(), (*value).clone());
            }
        }
        operation
    };
    paths.insert(
        routes::LAYOUTS.into(),
        json!({
            "get": {
                "operationId": "layouts",
                "summary": "List the layouts: where words, text, shapes and pictures sit on a slide",
                "x-scope": "library:read",
                "x-cli": "layout list",
                "responses": ok("The layouts", &generator.subschema_for::<LayoutList>().to_value()),
            },
            "post": with(operation("layout_add", "library:write", "add", "Add a layout; one with the id of a layout already there is refused", "The layout as stored"), &[("requestBody", &body)]),
        }),
    );
    paths.insert(
        routes::LAYOUT.into(),
        json!({
            "get": with(operation("layout", "library:read", "show", "Read one layout", "The layout"), &[("parameters", &id)]),
            "put": with(operation("layout_update", "library:write", "update", "Replace a layout; the id in the body must be the one in the path", "The layout as stored"), &[("requestBody", &body), ("parameters", &id)]),
            "delete": with(operation("layout_delete", "library:write", "delete", "Delete a layout", "The layout that was deleted"), &[("parameters", &id)]),
        }),
    );
    let preview = generator.subschema_for::<LayoutPreview>().to_value();
    paths.insert(
        routes::LAYOUT_PREVIEW.into(),
        json!({ "post": {
            "operationId": "layout_preview",
            "summary": "Draw a layout as the audience would see it, without saving it or changing what is live",
            "x-scope": "library:read",
            "x-cli": "layout preview",
            "requestBody": { "required": true, "content": { "application/json": { "schema": preview } } },
            "responses": {
                "200": { "description": "The drawn slide", "content": { "image/png": { "schema": { "type": "string", "contentMediaType": "image/png" } } } },
                "default": problems,
            },
        }}),
    );
}
