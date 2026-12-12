//! The phone remote: a page on the church's network that a phone pairs with using a short PIN
//! shown on this computer. A paired phone that runs the screens steps the live cue on and back and
//! clears them; one that only watches sees what is live.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::routes;

pub const DEFAULT_PORT: u16 = 1025;
pub const PIN_DIGITS: usize = 6;
/// How long a PIN can pair a phone once it is shown.
pub const PIN_LASTS_S: u32 = 300;
/// Wrong PINs, from every phone together, after which the PIN stops working.
pub const PIN_TRIES: u32 = 5;
/// How long a phone stays paired before it pairs again.
pub const PAIRED_FOR_DAYS: u32 = 30;
pub const LABEL_MAX_CHARS: usize = 64;

/// What a paired phone may do.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum PhoneRole {
    /// Steps the live cue on and back and clears the screens.
    Control,
    /// Sees what is live, the next slide and the clock, and can't change the screens.
    View,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PairedPhone {
    /// Names the phone to revoke it.
    pub id: String,
    /// Who the phone is for, such as "Pastor's phone".
    pub label: String,
    pub role: PhoneRole,
    /// When it paired, in seconds since 1970.
    pub paired_at: u64,
    /// Seconds since it last asked the engine anything, when it has since the engine started.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub seen_s_ago: Option<u64>,
}

/// A PIN waiting for a phone; the PIN itself is shown only to whoever asked for it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PairingOpen {
    pub label: String,
    pub role: PhoneRole,
    pub expires_in_s: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "state", rename_all = "snake_case", deny_unknown_fields)]
pub enum RemoteStatus {
    /// No phone can reach this engine.
    Off,
    On {
        /// The port phones reach the page on.
        port: u16,
        /// The address to open on a phone on the same network, such as `http://booth-computer.local:1025`.
        address: String,
        /// The phones paired now.
        phones: Vec<PairedPhone>,
        /// The PIN waiting for a phone, when there is one.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        pairing: Option<PairingOpen>,
    },
}

/// Turns the phone remote on, or moves it to another port; phones paired before stay paired.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct RemoteOn {
    /// 1025 when not given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub port: Option<u16>,
}

/// Asks for a PIN that pairs one phone.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PairPhone {
    /// Who the phone is for, up to 64 characters; "Phone" when not given.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    pub role: PhoneRole,
}

/// The PIN to type on the phone. It pairs one phone, lasts five minutes and stops working after
/// five wrong tries; asking again replaces it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PairingPin {
    pub pin: String,
    pub label: String,
    pub role: PhoneRole,
    pub expires_in_s: u32,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let status = generator.subschema_for::<RemoteStatus>().to_value();
    let ok = json!({
        "200": { "description": "Whether phones can reach it, and the phones paired", "content": { "application/json": { "schema": status } } },
        "default": problems,
    });
    let people_only = "Only a person's admin token may call this";
    paths.insert(
        routes::REMOTE.into(),
        json!({
            "get": {
                "operationId": "remote_status",
                "summary": "Say whether phones on this network can reach the screens, where they open them, and which phones are paired",
                "x-scope": "admin",
                "x-cli": "remote status",
                "responses": ok.clone(),
            },
            "post": {
                "operationId": "remote_on",
                "summary": "Open the phone remote's page to this network; phones pair with a PIN asked for at /v1/remote/pair",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "remote on",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<RemoteOn>().to_value() } } },
                "responses": ok.clone(),
            },
            "delete": {
                "operationId": "remote_off",
                "summary": "Stop phones reaching the screens and unpair every one",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "remote off",
                "responses": ok.clone(),
            },
        }),
    );
    paths.insert(
        routes::REMOTE_PAIR.into(),
        json!({ "post": {
            "operationId": "remote_pair",
            "summary": "Show a six-digit PIN that pairs one phone, for five minutes and five tries",
            "description": people_only,
            "x-scope": "admin",
            "x-people-only": true,
            "x-cli": "remote pair",
            "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<PairPhone>().to_value() } } },
            "responses": {
                "200": { "description": "The PIN to type on the phone", "content": { "application/json": { "schema": generator.subschema_for::<PairingPin>().to_value() } } },
                "default": problems,
            },
        }}),
    );
    paths.insert(
        routes::REMOTE_PHONE.into(),
        json!({ "delete": {
            "operationId": "remote_revoke",
            "summary": "Unpair a phone at once",
            "description": people_only,
            "x-scope": "admin",
            "x-people-only": true,
            "x-cli": "remote revoke",
            "parameters": [{ "name": "id", "in": "path", "required": true, "schema": { "type": "string" } }],
            "responses": ok,
        }}),
    );
}
