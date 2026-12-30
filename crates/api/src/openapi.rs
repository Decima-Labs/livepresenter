use schemars::SchemaGenerator;
use schemars::generate::SchemaSettings;
use serde_json::{Map, Value, json};

use crate::auth::{AiArm, ArmRequest, Me, MintedToken, NewToken, TokenList};
use crate::command::Kind;
use crate::library::SongId;
use crate::library::{
    BibleList, Cue, MEDIA_FILE_MAX_BYTES, MediaList, MediaRelink, MediaRelinked, MediaSummary,
    MissingMediaList, PlaylistList, SlideList, SongList, UsedBy,
};
use crate::problem::Problem;
use crate::songs::Song;
use crate::{
    API_VERSION, Command, FontList, Health, PRODUCT_NAME, State, Theme, ThemeList, routes,
};

#[must_use]
pub fn document() -> Value {
    let mut generator = SchemaSettings::draft2020_12()
        .with(|settings| {
            settings.definitions_path = "/components/schemas".into();
            settings.meta_schema = None;
        })
        .into_generator();
    let problem = generator.subschema_for::<Problem>();
    let state = generator.subschema_for::<State>();
    let health = generator.subschema_for::<Health>();
    let command = generator.subschema_for::<Command>();

    let problems = json!({
        "description": "RFC 9457 problem details",
        "content": { Problem::CONTENT_TYPE: { "schema": problem } },
    });
    let ok = |description: &str, media: &str, schema: Value| {
        json!({
            "200": { "description": description, "content": { media: { "schema": schema } } },
            "default": problems,
        })
    };
    let state_ok = ok(
        "What is live after the command",
        "application/json",
        state.clone().to_value(),
    );

    let mut paths = Map::new();
    paths.insert(
        routes::HEALTH.into(),
        json!({ "get": {
            "operationId": "health",
            "summary": "Say whether the engine is up; needs no token",
            "security": [],
            "x-cli": "health",
            "responses": ok("The engine is up", "application/json", health.to_value()),
        }}),
    );
    paths.insert(
        routes::LIVE.into(),
        json!({ "get": {
            "operationId": "live",
            "summary": "Read what is live",
            "x-scope": "live:view",
            "x-cli": "live status",
            "responses": ok("What is live", "application/json", state.to_value()),
        }}),
    );
    paths.insert(
        routes::COMMANDS.into(),
        json!({ "post": {
            "operationId": "command",
            "summary": "Run any command; each one needs the scope its own route names",
            "x-cli": "run",
            "requestBody": { "required": true, "content": { "application/json": { "schema": command } } },
            "responses": state_ok,
        }}),
    );
    add_commands(&mut paths, &mut generator, &state_ok);
    add_auth(&mut paths, &mut generator, &problems);
    add_resources(&mut paths, &mut generator, &problems);
    paths.insert(
        routes::AUDIENCE_FRAME.into(),
        json!({ "get": {
            "operationId": "audience_frame",
            "summary": "Capture the audience screen as it looks now",
            "x-scope": "live:view",
            "x-cli": "frame",
            "parameters": crate::screens::frame_queries(),
            "responses": ok("The frame", "image/png", json!({ "type": "string", "contentMediaType": "image/png" })),
        }}),
    );
    paths.insert(
        routes::OPENAPI.into(),
        json!({ "get": {
            "operationId": "openapi",
            "summary": "This document",
            "x-cli": "openapi",
            "responses": ok("OpenAPI 3.1", "application/json", json!({ "type": "object" })),
        }}),
    );

    offer_anyway(&mut paths);
    json!({
        "openapi": "3.1.0",
        "info": {
            "title": format!("{PRODUCT_NAME} API"),
            "version": format!("{API_VERSION}.0.0"),
            "license": { "name": "Apache-2.0", "identifier": "Apache-2.0" },
        },
        "servers": [{ "url": "http://127.0.0.1:{port}", "variables": { "port": { "default": "1025" } } }],
        "security": [{ "bearer": [] }],
        "paths": paths,
        "components": {
            "securitySchemes": { "bearer": { "type": "http", "scheme": "bearer" } },
            "schemas": generator.take_definitions(true),
        },
    })
}

/// Every stored item's delete says what still uses the item, unless it is told to go on.
fn offer_anyway(paths: &mut Map<String, Value>) {
    for (_, path) in paths
        .iter_mut()
        .filter(|(path, _)| path.starts_with("/v1/library/") && path.ends_with("/{id}"))
    {
        if let Some(Value::Array(parameters)) = path.pointer_mut("/delete/parameters") {
            parameters.push(json!({
                "name": "anyway", "in": "query", "required": false,
                "description": "Delete it even while something stored uses it; without this, that is refused as in_use, naming what does",
                "schema": { "type": "boolean" },
            }));
        }
    }
}

fn add_commands(paths: &mut Map<String, Value>, generator: &mut SchemaGenerator, state_ok: &Value) {
    for kind in Kind::all() {
        let operation = kind.operation();
        paths.insert(
            operation.path.into(),
            json!({ "post": {
                "operationId": operation.id,
                "summary": operation.summary,
                "x-scope": operation.scope,
                "x-cli": operation.cli,
                "requestBody": { "required": true, "content": { "application/json": { "schema": kind.request_schema(generator) } } },
                "responses": state_ok,
            }}),
        );
    }
}

fn add_auth(paths: &mut Map<String, Value>, generator: &mut SchemaGenerator, problems: &Value) {
    let body = |schema: Value| json!({ "required": true, "content": { "application/json": { "schema": schema } } });
    let ok = |description: &str, schema: Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let arm = generator.subschema_for::<AiArm>().to_value();
    let people_only = "Only a human token may call this; an agent token gets people_only";
    paths.insert(
        routes::AI_ARM.into(),
        json!({
            "get": {
                "operationId": "ai_arm",
                "summary": "Say whether AI may run the screens, and for how long",
                "x-scope": "live:view",
                "x-cli": "mcp arm-status",
                "responses": ok("The AI window", arm.clone()),
            },
            "post": {
                "operationId": "ai_arm_open",
                "summary": "Let AI run the screens for a while",
                "description": people_only,
                "x-scope": "live:control",
                "x-people-only": true,
                "x-cli": "mcp arm",
                "requestBody": body(generator.subschema_for::<ArmRequest>().to_value()),
                "responses": ok("The AI window", arm.clone()),
            },
            "delete": {
                "operationId": "ai_arm_close",
                "summary": "Stop AI running the screens now",
                "description": people_only,
                "x-scope": "live:control",
                "x-people-only": true,
                "x-cli": "mcp disarm",
                "responses": ok("The AI window", arm),
            },
        }),
    );
    paths.insert(
        routes::ME.into(),
        json!({ "get": {
            "operationId": "me",
            "summary": "Say which token made this call, its kind and its scopes",
            "x-cli": "tokens me",
            "responses": ok("The calling token", generator.subschema_for::<Me>().to_value()),
        }}),
    );
    paths.insert(
        routes::TOKENS.into(),
        json!({
            "get": {
                "operationId": "tokens",
                "summary": "List the tokens this engine accepts, without their secrets",
                "x-scope": "admin",
                "x-cli": "tokens list",
                "responses": ok("The tokens", generator.subschema_for::<TokenList>().to_value()),
            },
            "post": {
                "operationId": "token_new",
                "summary": "Mint a token; its secret is shown only in this response",
                "x-scope": "admin",
                "x-cli": "tokens new",
                "requestBody": body(generator.subschema_for::<NewToken>().to_value()),
                "responses": ok("The new token", generator.subschema_for::<MintedToken>().to_value()),
            },
        }),
    );
    paths.insert(
        routes::TOKEN.into(),
        json!({ "delete": {
            "operationId": "token_revoke",
            "summary": "Revoke a token at once",
            "x-scope": "admin",
            "x-cli": "tokens revoke",
            "parameters": [{ "name": "id", "in": "path", "required": true, "schema": { "type": "string" } }],
            "responses": ok("The tokens left", generator.subschema_for::<TokenList>().to_value()),
        }}),
    );
}

fn add_resources(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let ok = |description: &str, schema: Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    paths.insert(
        routes::FONTS.into(),
        json!({
            "get": {
                "operationId": "fonts",
                "summary": "List the fonts installed on the engine's computer that a theme can name",
                "x-scope": "library:read",
                "x-cli": "theme fonts",
                "responses": ok("The installed fonts' family names", generator.subschema_for::<FontList>().to_value()),
            },
        }),
    );
    paths.insert(
        routes::THEMES.into(),
        json!({
            "get": {
                "operationId": "themes",
                "summary": "List the themes words can be shown in: the starter pack, then the imported ones",
                "x-scope": "library:read",
                "x-cli": "theme list",
                "responses": ok("The themes", generator.subschema_for::<ThemeList>().to_value()),
            },
            "post": {
                "operationId": "theme_import",
                "summary": "Add a theme to the library; one with the id of a theme already there is refused",
                "x-scope": "library:write",
                "x-cli": "theme import",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<Theme>().to_value() } } },
                "responses": ok("The theme as stored", generator.subschema_for::<Theme>().to_value()),
            },
        }),
    );
    paths.insert(
        routes::THEME.into(),
        json!({
            "get": {
                "operationId": "theme",
                "summary": "Read one theme",
                "x-scope": "library:read",
                "x-cli": "theme show",
                "parameters": [{ "name": "id", "in": "path", "required": true, "schema": { "type": "string" } }],
                "responses": ok("The theme", generator.subschema_for::<Theme>().to_value()),
            },
            "put": {
                "operationId": "theme_update",
                "summary": "Replace an imported theme; the id in the body must be the one in the path, and the starter themes can't be replaced",
                "x-scope": "library:write",
                "x-cli": "theme update",
                "parameters": [{ "name": "id", "in": "path", "required": true, "schema": { "type": "string" } }],
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<Theme>().to_value() } } },
                "responses": ok("The theme as stored", generator.subschema_for::<Theme>().to_value()),
            },
            "delete": {
                "operationId": "theme_delete",
                "summary": "Delete an imported theme; the starter themes can't be deleted",
                "x-scope": "library:write",
                "x-cli": "theme delete",
                "parameters": [{ "name": "id", "in": "path", "required": true, "schema": { "type": "string" } }],
                "responses": ok("The theme that was deleted", generator.subschema_for::<Theme>().to_value()),
            },
        }),
    );
    add_library(paths, generator, problems);
    add_songs(paths, generator, problems);
    crate::playlists::add_paths(paths, generator, problems);
    crate::playlist_templates::add_paths(paths, generator, problems);
    crate::planning_center::add_paths(paths, generator, problems);
    crate::bible::add_paths(paths, generator, problems);
    crate::songselect::add_paths(paths, generator, problems);
    crate::propresenter::add_paths(paths, generator, problems);
    crate::usage::add_paths(paths, generator, problems);
    crate::song_find::add_paths(paths, generator, problems);
    crate::duplicates::add_paths(paths, generator, problems);
    crate::messages::add_paths(paths, generator, problems);
    crate::timers::add_paths(paths, generator, problems);
    crate::macros::add_paths(paths, generator, problems);
    crate::layouts::add_paths(paths, generator, problems);
    crate::stage::add_paths(paths, generator, problems);
    crate::stage_layouts::add_paths(paths, generator, problems);
    crate::screen_looks::add_paths(paths, generator, problems);
    crate::screens::add_paths(paths, generator, problems);
    crate::displays::add_paths(paths, generator, problems);
    crate::audio::add_paths(paths, generator, problems);
    crate::devices::add_paths(paths, generator, problems);
    crate::record::add_paths(paths, generator, problems);
    crate::inputs::add_paths(paths, generator, problems);
    crate::sync::add_paths(paths, generator, problems);
    crate::settings::add_paths(paths, generator, problems);
    crate::remote::add_paths(paths, generator, problems);
    crate::network::add_paths(paths, generator, problems);
    crate::midi::add_paths(paths, generator, problems);
    crate::singer::add_paths(paths, generator, problems);
    crate::follow::add_paths(paths, generator, problems);
    crate::backups::add_paths(paths, generator, problems);
    crate::bundles::add_paths(paths, generator, problems);
}

fn add_library(paths: &mut Map<String, Value>, generator: &mut SchemaGenerator, problems: &Value) {
    let ok = |description: &str, schema: Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let lists = [
        (
            routes::SONGS,
            "songs",
            "List the songs in the library",
            "song list",
            generator.subschema_for::<SongList>(),
        ),
        (
            routes::PLAYLISTS,
            "playlists",
            "List the playlists, each a service's running order",
            "playlist list",
            generator.subschema_for::<PlaylistList>(),
        ),
        (
            routes::PLAYLIST_TEMPLATES,
            "playlist_templates",
            "List the playlist templates a new service can start from",
            "playlist template list",
            generator.subschema_for::<crate::playlist_templates::PlaylistTemplateList>(),
        ),
        (
            routes::BIBLES,
            "bibles",
            "List the Bible translations",
            "bible list",
            generator.subschema_for::<BibleList>(),
        ),
        (
            routes::MEDIA,
            "media",
            "List the videos, images and presentations",
            "media list",
            generator.subschema_for::<MediaList>(),
        ),
    ];
    for (path, id, summary, cli, schema) in lists {
        paths.insert(
            path.into(),
            json!({ "get": {
                "operationId": id,
                "summary": summary,
                "x-scope": "library:read",
                "x-cli": cli,
                "responses": ok(summary.trim_start_matches("List "), schema.to_value()),
            }}),
        );
    }
    let item = generator.subschema_for::<MediaSummary>().to_value();
    let id = json!({ "name": "id", "in": "path", "required": true, "schema": { "type": "string", "pattern": "^[a-z0-9][a-z0-9-]{0,63}$" } });
    paths.insert(
        routes::MEDIA_ITEM.into(),
        json!({
            "post": {
                "operationId": "media_import",
                "summary": "Add a video or image to the media library, sent as the body; the engine decides which it is from the file itself",
                "x-scope": "library:write",
                "x-cli": "media import",
                "parameters": [id, { "name": "name", "in": "query", "required": true, "schema": generator.subschema_for::<crate::library::Label>().to_value() }],
                "requestBody": { "required": true, "content": { "application/octet-stream": { "schema": { "type": "string", "contentMediaType": "application/octet-stream", "maxLength": MEDIA_FILE_MAX_BYTES } } } },
                "responses": ok("The item as stored", item.clone()),
            },
            "delete": {
                "operationId": "media_delete",
                "summary": "Delete a media item and its files. An assistant deletes an item that is on a screen only with live:control and while a person lets AI run the screens",
                "x-scope": "library:write",
                "x-cli": "media delete",
                "parameters": [id],
                "responses": ok("The item that was deleted", item),
            },
        }),
    );
    add_media_item(paths, generator, problems, &id);
    add_missing_media(paths, generator, problems);
    paths.insert(
        routes::MEDIA_THUMBNAIL.into(),
        json!({ "get": {
            "operationId": "media_thumbnail",
            "summary": "A picture's or presentation's first page, or a video's picture about a second in, fitted inside 640 by 360 with its shape kept",
            "x-scope": "library:read",
            "x-cli": "media thumbnail",
            "parameters": [id],
            "responses": {
                "200": { "description": "The thumbnail", "content": { "image/png": { "schema": { "type": "string", "contentMediaType": "image/png" } } } },
                "default": problems,
            },
        }}),
    );
    paths.insert(
        routes::SLIDES.into(),
        json!({ "post": {
            "operationId": "slides",
            "summary": "Say what slides a song, Bible passage or media item opens as, in order",
            "x-scope": "library:read",
            "x-cli": "library slides",
            "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<Cue>().to_value() } } },
            "responses": ok("The slides", generator.subschema_for::<SlideList>().to_value()),
        }}),
    );
}

fn add_media_volume(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
    id: &Value,
) {
    let item = generator.subschema_for::<MediaSummary>().to_value();
    paths.insert(
        routes::MEDIA_VOLUME.into(),
        json!({ "post": {
            "operationId": "media_volume",
            "summary": "Set how loud a video or sound item plays, kept with the item; anything playing it now takes it at once",
            "x-scope": "live:control",
            "x-cli": "media volume",
            "parameters": [id],
            "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<crate::library::MediaVolume>().to_value() } } },
            "responses": {
                "200": { "description": "The item with its volume", "content": { "application/json": { "schema": item } } },
                "default": problems,
            },
        }}),
    );
}

/// The routes that change one media item: its volume, folder and settings.
fn add_media_item(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
    id: &Value,
) {
    add_media_volume(paths, generator, problems, id);
    add_media_folder(paths, generator, problems, id);
    add_media_settings(paths, generator, problems, id);
}

fn add_media_settings(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
    id: &Value,
) {
    let item = generator.subschema_for::<MediaSummary>().to_value();
    let settings = generator
        .subschema_for::<crate::library::MediaSettings>()
        .to_value();
    paths.insert(
        routes::MEDIA_SETTINGS.into(),
        json!({ "post": {
            "operationId": "media_settings",
            "summary": "Set how a picture or video fills the screen, and where a video starts and ends and whether it loops",
            "x-scope": "library:write",
            "x-cli": "media settings",
            "parameters": [id],
            "requestBody": { "required": true, "content": { "application/json": { "schema": settings } } },
            "responses": {
                "200": { "description": "The item with its settings", "content": { "application/json": { "schema": item } } },
                "default": problems,
            },
        }, "patch": {
            "operationId": "media_settings_change",
            "summary": "Change the settings of a picture or video the body names and keep the rest: how it fills the screen, its turn and flip, and where a video starts and ends and whether it loops; null clears one. An assistant changes an item that is on a screen only with live:control and while a person lets AI run the screens",
            "x-scope": "library:write",
            "x-cli": "media settings",
            "parameters": [id],
            "requestBody": { "required": true, "content": { "application/json": { "schema": settings } } },
            "responses": {
                "200": { "description": "The item with its settings", "content": { "application/json": { "schema": item } } },
                "default": problems,
            },
        }}),
    );
}

fn add_media_folder(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
    id: &Value,
) {
    let item = generator.subschema_for::<MediaSummary>().to_value();
    paths.insert(
        routes::MEDIA_FOLDER.into(),
        json!({ "post": {
            "operationId": "media_folder",
            "summary": "Put a media item in a folder on its shelf, or take it out of one",
            "x-scope": "library:write",
            "x-cli": "media folder",
            "parameters": [id],
            "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<crate::library::MediaFolder>().to_value() } } },
            "responses": {
                "200": { "description": "The item in its folder", "content": { "application/json": { "schema": item } } },
                "default": problems,
            },
        }}),
    );
    add_media_name(paths, generator, problems, id);
}

fn add_media_name(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
    id: &Value,
) {
    let item = generator.subschema_for::<MediaSummary>().to_value();
    paths.insert(
        routes::MEDIA_NAME.into(),
        json!({ "post": {
            "operationId": "media_rename",
            "summary": "Give a media item a new name",
            "x-scope": "library:write",
            "x-cli": "media rename",
            "parameters": [id],
            "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<crate::library::MediaName>().to_value() } } },
            "responses": {
                "200": { "description": "The item under its new name", "content": { "application/json": { "schema": item } } },
                "default": problems,
            },
        }}),
    );
    paths.insert(
        routes::MEDIA_SWAP.into(),
        json!({ "post": {
            "operationId": "media_swap",
            "summary": "Swap a media item's file with another item's of the same kind. An assistant swaps an item that is on a screen only with live:control and while a person lets AI run the screens",
            "x-scope": "library:write",
            "x-cli": "media swap",
            "parameters": [id],
            "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<crate::library::MediaSwap>().to_value() } } },
            "responses": {
                "200": { "description": "The item with the other's file", "content": { "application/json": { "schema": item } } },
                "default": problems,
            },
        }}),
    );
}

fn add_missing_media(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let ok = |description: &str, schema: Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    paths.insert(
        routes::USES.into(),
        json!({ "get": {
            "operationId": "library_uses",
            "summary": "List what uses a stored item, such as the playlists a song is in, which deleting it would leave a gap in",
            "x-scope": "library:read",
            "x-cli": "uses",
            "parameters": [
                { "name": "shelf", "in": "path", "required": true, "schema": { "type": "string", "enum": ["songs", "playlists", "themes", "media", "layouts", "stage-layouts", "looks", "messages", "timers", "macros", "bibles"] } },
                { "name": "id", "in": "path", "required": true, "schema": { "type": "string" } },
            ],
            "responses": ok("What uses the item", generator.subschema_for::<UsedBy>().to_value()),
        }}),
    );
    paths.insert(
        routes::MISSING_MEDIA.into(),
        json!({ "get": {
            "operationId": "missing_media",
            "summary": "List the media ids that playlists, layouts and macros name but the library doesn't hold, with each place that names them",
            "x-scope": "library:read",
            "x-cli": "media missing",
            "responses": ok("The missing media", generator.subschema_for::<MissingMediaList>().to_value()),
        }}),
    );
    paths.insert(
        routes::MEDIA_RELINK.into(),
        json!({ "post": {
            "operationId": "media_relink",
            "summary": "Point every playlist cue, layout picture and macro step naming a missing media id at an item the library holds",
            "x-scope": "library:write",
            "x-cli": "media relink",
            "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<MediaRelink>().to_value() } } },
            "responses": ok("What now names the item", generator.subschema_for::<MediaRelinked>().to_value()),
        }}),
    );
}

fn add_songs(paths: &mut Map<String, Value>, generator: &mut SchemaGenerator, problems: &Value) {
    let song = generator.subschema_for::<Song>().to_value();
    let ok = |description: &str| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": song } } },
            "default": problems,
        })
    };
    let body = json!({ "required": true, "content": { "application/json": { "schema": song } } });
    let named = json!({ "name": "id", "in": "path", "required": true, "schema": generator.subschema_for::<SongId>().to_value() });
    let id = json!([named]);
    let anyway = json!({
        "name": "anyway", "in": "query", "required": false,
        "description": "Store it even with a video in a slide's box that doesn't fill the screen behind the words, where it never plays, as when putting back a song that held one",
        "schema": { "type": "boolean" },
    });
    if let Some(Value::Object(songs)) = paths.get_mut(routes::SONGS) {
        songs.insert(
            "post".into(),
            json!({
                "operationId": "song_add",
                "summary": "Add a song to the library; one with the id of a song already there is refused",
                "x-scope": "library:write",
                "x-cli": "song add",
                "parameters": [anyway],
                "requestBody": body,
                "responses": ok("The song as stored"),
            }),
        );
    }
    paths.insert(
        routes::SONG.into(),
        json!({
            "get": {
                "operationId": "song",
                "summary": "Read one song: its details, sections and arrangement",
                "x-scope": "library:read",
                "x-cli": "song show",
                "parameters": id,
                "responses": ok("The song"),
            },
            "put": {
                "operationId": "song_update",
                "summary": "Replace a song; the id in the body must be the one in the path",
                "x-scope": "library:write",
                "x-cli": "song update",
                "parameters": [named, anyway, { "name": "was", "in": "query", "description": "The SHA-256, as lowercase hex, of the song as it was read, written as JSON with sorted keys and no spaces; the change is refused with song_changed when the library holds another", "schema": { "type": "string" } }],
                "requestBody": body,
                "responses": ok("The song as stored"),
            },
            "delete": {
                "operationId": "song_delete",
                "summary": "Delete a song",
                "x-scope": "library:write",
                "x-cli": "song delete",
                "parameters": id,
                "responses": ok("The song that was deleted"),
            },
        }),
    );
}
