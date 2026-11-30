use schemars::SchemaGenerator;
use schemars::generate::SchemaSettings;
use serde_json::{Map, Value, json};

use crate::command::Kind;
use crate::problem::Problem;
use crate::{API_VERSION, Command, Health, PRODUCT_NAME, State, routes};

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
            "requestBody": { "required": true, "content": { "application/json": { "schema": command } } },
            "responses": state_ok,
        }}),
    );
    add_commands(&mut paths, &mut generator, &state_ok);
    paths.insert(
        routes::AUDIENCE_FRAME.into(),
        json!({ "get": {
            "operationId": "audience_frame",
            "summary": "Capture the audience screen as it looks now",
            "x-scope": "live:view",
            "x-cli": "frame",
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
