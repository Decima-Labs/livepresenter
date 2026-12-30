//! Named looks: what the audience, stream and stage screens each show, kept under a name a
//! church picks, such as "Band out" or "Baptism", and switched to with one command. Four are
//! built in and can't be changed; a church's own sit after them in the order it gives.

use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use schemars::{JsonSchema, SchemaGenerator};

use crate::command::{Operation, Scope};
use crate::library::{Label, LookId, StageLayoutId};
use crate::routes;
use crate::screens::{Layers, SetLook, StageShows};

pub const SCREEN_LOOKS_MAX: usize = 50;

/// A church's own look: the layers each screen draws, and the stage layout each stage screen uses.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ScreenLook {
    /// Not one of the built-in looks' ids: everything, words, room or stream.
    pub id: LookId,
    pub name: Label,
    /// Where it sits among the church's own looks, lowest first; looks at the same place go by id.
    #[serde(default)]
    pub place: u16,
    pub audience: Layers,
    pub stream: Layers,
    pub stage: StageShows,
    /// The stage layout the stage screen uses; left out, its own arrangement.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stage_layout: Option<StageLayoutId>,
    /// The stage layout the second stage screen uses; left out, its own arrangement.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stage_two_layout: Option<StageLayoutId>,
    /// Extra audience screens this look sets; left out, those screens keep what they show.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub audience_screens: Vec<crate::screens::AudienceScreen>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience_theme: Option<crate::theme::ThemeId>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream_theme: Option<crate::theme::ThemeId>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ScreenLookList {
    /// In the order they sit, after the four built in.
    pub looks: Vec<ScreenLook>,
}

/// Switches the screens to a look: one of the four built in, or a church's own.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct UseLook {
    /// everything, words, room, stream, or the id of a look from `GET /v1/library/looks`.
    pub look: LookId,
}

/// A look that comes with the app: the layers the audience and stream screens draw. It leaves
/// the stage as it is.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct BuiltInLook {
    pub id: &'static str,
    pub name: &'static str,
    pub audience: Layers,
    pub stream: Layers,
}

const EVERY: Layers = Layers {
    slide: true,
    media: true,
    message: true,
    props: true,
    lower_third: true,
    announcements: false,
};
const WORDS: Layers = Layers {
    slide: true,
    media: false,
    message: true,
    props: false,
    lower_third: true,
    announcements: false,
};
const NONE: Layers = Layers {
    slide: false,
    media: false,
    message: false,
    props: false,
    lower_third: false,
    announcements: false,
};

pub const BUILT_IN_LOOKS: [BuiltInLook; 4] = [
    BuiltInLook {
        id: "everything",
        name: "Everything",
        audience: EVERY,
        stream: EVERY,
    },
    BuiltInLook {
        id: "words",
        name: "Words only",
        audience: WORDS,
        stream: WORDS,
    },
    BuiltInLook {
        id: "room",
        name: "Room only",
        audience: EVERY,
        stream: NONE,
    },
    BuiltInLook {
        id: "stream",
        name: "Stream only",
        audience: NONE,
        stream: EVERY,
    },
];

impl BuiltInLook {
    #[must_use]
    pub fn find(id: &str) -> Option<Self> {
        BUILT_IN_LOOKS.into_iter().find(|look| look.id == id)
    }

    #[must_use]
    pub fn change(self) -> SetLook {
        SetLook {
            audience: Some(self.audience),
            stream: Some(self.stream),
            ..SetLook::default()
        }
    }
}

impl ScreenLook {
    #[must_use]
    pub fn change(&self) -> SetLook {
        SetLook {
            audience: Some(self.audience),
            stream: Some(self.stream),
            stage: Some(self.stage),
            audience_screens: (!self.audience_screens.is_empty())
                .then(|| self.audience_screens.clone()),
            audience_theme: self.audience_theme.clone(),
            stream_theme: self.stream_theme.clone(),
            ..SetLook::default()
        }
    }

    /// Why it can't be kept: its id is a built-in look's.
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        BuiltInLook::find(&self.id.to_string()).map(|built_in| {
            format!(
                "{} is the built-in look {}; pick another id",
                built_in.id, built_in.name
            )
        })
    }
}

pub(crate) const USE_LOOK: Operation = Operation {
    id: "live_use_look",
    path: "/v1/live/use-look",
    scope: Scope::LiveControl,
    cli: "look use",
    summary: "Switch the screens to a look: everything, words, room, stream, or one of the library's own",
};

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let stored = generator.subschema_for::<ScreenLook>().to_value();
    let ok = |description: &str, schema: &Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let body = json!({ "required": true, "content": { "application/json": { "schema": stored } } });
    let id = json!([{ "name": "id", "in": "path", "required": true, "schema": generator.subschema_for::<LookId>().to_value() }]);
    let write = |name: &str, leaf: &str, summary: &str, said: &str, extra: &[(&str, &Value)]| {
        let mut operation = json!({
            "operationId": name,
            "summary": summary,
            "x-scope": "library:write",
            "x-cli": format!("look {leaf}"),
            "responses": ok(said, &stored),
        });
        if let Value::Object(fields) = &mut operation {
            for (key, value) in extra {
                fields.insert((*key).into(), (*value).clone());
            }
        }
        operation
    };
    paths.insert(
        routes::LOOKS.into(),
        json!({
            "get": {
                "operationId": "looks",
                "summary": "List the library's own looks, in order; the four built in (everything, words, room, stream) come before them",
                "x-scope": "library:read",
                "x-cli": "look list",
                "responses": ok("The looks", &generator.subschema_for::<ScreenLookList>().to_value()),
            },
            "post": write("look_add", "add", "Add a look; one with the id of a look already there, or of a built-in one, is refused", "The look as stored", &[("requestBody", &body)]),
        }),
    );
    paths.insert(
        routes::LOOK.into(),
        json!({
            "put": write("look_update", "update", "Replace a look, to rename it, move it or change what each screen shows; the id in the body must be the one in the path", "The look as stored", &[("requestBody", &body), ("parameters", &id)]),
            "delete": write("look_delete", "delete", "Delete a look; the screens keep showing what it set", "The look that was deleted", &[("parameters", &id)]),
        }),
    );
}
