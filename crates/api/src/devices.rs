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
    /// The 16:9 display modes it can send, which are the ones LivePresenter draws.
    pub modes: Vec<DeckLinkMode>,
}

/// A display mode an output can send, on some of its connections and in some pixel formats.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkMode {
    /// The card's four-letter code for the mode, such as `Hp59`.
    pub code: String,
    pub name: String,
    pub width: u32,
    pub height: u32,
    pub interlaced: bool,
    /// A frame lasts `frame_duration / time_scale` seconds.
    pub frame_duration: i64,
    pub time_scale: i64,
    pub connections: Vec<VideoConnection>,
    pub formats: Vec<PixelFormat>,
}

/// How a card encodes pixels on the wire; LivePresenter draws 8-bit RGB and the card converts.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub enum PixelFormat {
    #[serde(rename = "yuv_8bit")]
    Yuv8,
    #[serde(rename = "yuv_10bit")]
    Yuv10,
    #[serde(rename = "bgra_8bit")]
    Bgra8,
    #[serde(rename = "rgb_10bit")]
    Rgb10,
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
