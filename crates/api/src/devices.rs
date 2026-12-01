use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

/// The DeckLink cards this engine can see. `unavailable` says why none can be used, when so.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkReport {
    pub unavailable: Option<String>,
    pub cards: Vec<DeckLinkCard>,
}

/// One physical card: every output that shares a device group.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkCard {
    /// The device group, in hex, so it survives JSON readers that round 64-bit integers.
    pub group_id: String,
    pub model: String,
    pub outputs: Vec<DeckLinkOutput>,
}

/// One sub-device a card's profile exposes; each drives one feed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkOutput {
    /// The persistent id, in hex; stays the same across restarts and slot moves.
    pub persistent_id: String,
    pub display_name: String,
    pub sub_device: u32,
    pub connections: Vec<VideoConnection>,
    pub duplex: Duplex,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum VideoConnection {
    Sdi,
    Hdmi,
    OpticalSdi,
    Component,
    Composite,
    SVideo,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Duplex {
    Inactive,
    Half,
    Full,
    Simplex,
}
