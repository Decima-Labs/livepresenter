use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::command::{Operation, Scope};
use crate::library::Label;
use crate::routes;

pub const LOOKS_MAX: usize = 64;
pub const CHANNELS_MAX: u16 = 512;
pub const HOST_MAX_CHARS: usize = 253;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum DmxProtocol {
    Artnet,
    Sacn,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DmxChannel {
    #[schemars(range(min = 1, max = 512))]
    pub channel: u16,
    pub value: u8,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SendDmx {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub protocol: Option<DmxProtocol>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub host: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub port: Option<u16>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub universe: Option<u16>,
    pub channels: Vec<DmxChannel>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct RecallLook {
    pub look: Label,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DmxLook {
    pub id: Label,
    pub name: Label,
    pub channels: Vec<DmxChannel>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema, Default)]
#[serde(deny_unknown_fields)]
pub struct DmxSettings {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub protocol: Option<DmxProtocol>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub host: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub port: Option<u16>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub universe: Option<u16>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub looks: Vec<DmxLook>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SlideDmx {
    pub slide: u16,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub look: Option<Label>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub channels: Vec<DmxChannel>,
}

pub(crate) const SEND_DMX: Operation = Operation {
    id: "live_send_dmx",
    path: "/v1/live/send-dmx",
    scope: Scope::LiveControl,
    cli: "dmx send",
    summary: "Queue DMX channel values over Art-Net or sACN; the screens do not wait for the node",
};

pub(crate) const RECALL_LOOK: Operation = Operation {
    id: "live_recall_look",
    path: "/v1/live/recall-look",
    scope: Scope::LiveControl,
    cli: "dmx recall",
    summary: "Queue a named lighting look over Art-Net or sACN; the screens do not wait for the node",
};

impl DmxSettings {
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        if self.looks.len() > LOOKS_MAX {
            return Some(format!("at most {LOOKS_MAX} lighting looks"));
        }
        if self
            .host
            .as_ref()
            .is_some_and(|host| host.is_empty() || host.chars().count() > HOST_MAX_CHARS)
        {
            return Some(format!("a DMX host is 1 to {HOST_MAX_CHARS} characters"));
        }
        for look in &self.looks {
            if let Some(fault) = channels_fault(&look.channels) {
                return Some(fault);
            }
        }
        None
    }
}

impl SendDmx {
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        channels_fault(&self.channels)
    }
}

#[must_use]
pub fn channels_ok(channels: &[DmxChannel]) -> bool {
    channels_fault(channels).is_none()
}

fn channels_fault(channels: &[DmxChannel]) -> Option<String> {
    if channels.is_empty() {
        return Some("a DMX send names at least one channel".into());
    }
    if channels
        .iter()
        .any(|channel| !(1..=CHANNELS_MAX).contains(&channel.channel))
    {
        return Some("a DMX channel is 1 to 512".into());
    }
    None
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let stored = generator.subschema_for::<DmxSettings>().to_value();
    let ok = json!({
        "200": { "description": "The DMX output and lighting looks", "content": { "application/json": { "schema": stored } } },
        "default": problems,
    });
    paths.insert(
        routes::DMX.into(),
        json!({
            "get": {
                "operationId": "dmx_status",
                "summary": "Read the DMX output and the named lighting looks",
                "x-scope": "library:read",
                "x-cli": "dmx status",
                "responses": ok.clone(),
            },
            "put": {
                "operationId": "dmx_set",
                "summary": "Replace the DMX output and the named lighting looks; they are kept across restarts",
                "x-scope": "library:write",
                "x-cli": "dmx set",
                "requestBody": { "required": true, "content": { "application/json": { "schema": stored } } },
                "responses": ok,
            },
        }),
    );
}
