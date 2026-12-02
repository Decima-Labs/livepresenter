//! The themes' and layouts' tools: projections of their routes, so an assistant can style words
//! and place what sits on a slide as the slide editor does.

use livepresenter_api::client::Client;
use livepresenter_api::layouts::{Layout, LayoutPreview};
use livepresenter_api::library::LayoutId;
use livepresenter_api::{Theme, ThemeId};
use schemars::JsonSchema;
use serde::Deserialize;
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

use super::{as_image, as_text, refused, schema_generator};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum LookTool {
    Theme,
    ThemeAdd,
    ThemeUpdate,
    ThemeDelete,
    Layout,
    LayoutAdd,
    LayoutUpdate,
    LayoutDelete,
    LayoutPreview,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct ByTheme {
    id: ThemeId,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct WithTheme {
    theme: Theme,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct ByLayout {
    id: LayoutId,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct WithLayout {
    layout: Layout,
}

impl LookTool {
    pub(crate) const ALL: [Self; 9] = [
        Self::Theme,
        Self::ThemeAdd,
        Self::ThemeUpdate,
        Self::ThemeDelete,
        Self::Layout,
        Self::LayoutAdd,
        Self::LayoutUpdate,
        Self::LayoutDelete,
        Self::LayoutPreview,
    ];

    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::Theme => "theme",
            Self::ThemeAdd => "theme_add",
            Self::ThemeUpdate => "theme_update",
            Self::ThemeDelete => "theme_delete",
            Self::Layout => "layout",
            Self::LayoutAdd => "layout_add",
            Self::LayoutUpdate => "layout_update",
            Self::LayoutDelete => "layout_delete",
            Self::LayoutPreview => "layout_preview",
        }
    }

    pub(crate) fn describe(self) -> Value {
        let mut generator = schema_generator();
        let (description, schema) = match self {
            Self::Theme => (
                "Read one theme: its colours, font, size and where words sit",
                generator.root_schema_for::<ByTheme>(),
            ),
            Self::ThemeAdd => (
                "Add a theme words can be shown in. The starter themes' ids are taken",
                generator.root_schema_for::<WithTheme>(),
            ),
            Self::ThemeUpdate => (
                "Replace a theme, keeping its id; a starter theme can't be changed",
                generator.root_schema_for::<WithTheme>(),
            ),
            Self::ThemeDelete => (
                "Delete a theme; a starter theme can't be deleted",
                generator.root_schema_for::<ByTheme>(),
            ),
            Self::Layout => (
                "Read one layout: the words box, fixed text, shapes and pictures on its slides",
                generator.root_schema_for::<ByLayout>(),
            ),
            Self::LayoutAdd => (
                "Add a layout: where a slide's words, fixed text, shapes and pictures sit",
                generator.root_schema_for::<WithLayout>(),
            ),
            Self::LayoutUpdate => (
                "Replace a layout, keeping its id",
                generator.root_schema_for::<WithLayout>(),
            ),
            Self::LayoutDelete => ("Delete a layout", generator.root_schema_for::<ByLayout>()),
            Self::LayoutPreview => (
                "See a layout drawn as the audience would see it, as a PNG image, without saving it or changing what is live",
                generator.root_schema_for::<LayoutPreview>(),
            ),
        };
        let read_only = matches!(self, Self::Theme | Self::Layout | Self::LayoutPreview);
        json!({
            "name": self.name(),
            "description": description,
            "inputSchema": schema.to_value(),
            "annotations": {
                "readOnlyHint": read_only,
                "destructiveHint": matches!(self, Self::ThemeDelete | Self::LayoutDelete),
                "openWorldHint": false,
            },
        })
    }

    pub(crate) fn call(self, client: &Client, arguments: &Value) -> Value {
        let name = self.name();
        let text = arguments.to_string();
        match self {
            Self::Theme => given::<ByTheme>(name, &text, |by| as_text(client.theme(&by.id))),
            Self::ThemeDelete => {
                given::<ByTheme>(name, &text, |by| as_text(client.theme_delete(&by.id)))
            }
            Self::ThemeAdd => given::<WithTheme>(name, &text, |with| {
                as_text(client.theme_import(&with.theme))
            }),
            Self::ThemeUpdate => given::<WithTheme>(name, &text, |with| {
                as_text(client.theme_update(&with.theme))
            }),
            Self::Layout => given::<ByLayout>(name, &text, |by| as_text(client.layout(&by.id))),
            Self::LayoutDelete => {
                given::<ByLayout>(name, &text, |by| as_text(client.layout_delete(&by.id)))
            }
            Self::LayoutAdd => {
                given::<WithLayout>(name, &text, |with| as_text(client.layout_add(&with.layout)))
            }
            Self::LayoutUpdate => given::<WithLayout>(name, &text, |with| {
                as_text(client.layout_update(&with.layout))
            }),
            Self::LayoutPreview => given::<LayoutPreview>(name, &text, |preview| {
                as_image(client.layout_preview(&preview))
            }),
        }
    }
}

fn given<T: DeserializeOwned>(name: &str, text: &str, run: impl FnOnce(T) -> Value) -> Value {
    match serde_json::from_str::<T>(text) {
        Ok(arguments) => run(arguments),
        Err(failure) => refused(&format!(
            "those aren't {name}'s arguments: {}",
            livepresenter_api::problem::json_fault(&failure)
        )),
    }
}
