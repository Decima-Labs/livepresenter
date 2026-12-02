use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::routes;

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
    /// The ways the card can split into outputs; empty when it has only one.
    pub profiles: Vec<DeckLinkProfile>,
    pub outputs: Vec<DeckLinkOutput>,
}

/// A way a card can split into outputs, and whether it is the one in use.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkProfile {
    pub profile: Profile,
    /// How many outputs the card has under it.
    pub outputs: u32,
    pub duplex: Duplex,
    pub active: bool,
}

/// How many outputs a card splits into, and whether each is full duplex or half (sharing its
/// connector with an input).
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Profile {
    OneFullDuplex,
    OneHalfDuplex,
    TwoFullDuplex,
    TwoHalfDuplex,
    FourHalfDuplex,
}

/// A card, by its device group id, and the profile to make active on it. Refused while the
/// audience screen or the Words Overlay goes out on that card.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkProfileChoice {
    /// The card's group id, in hex, as `output decklink list` gives it.
    pub card: String,
    pub profile: Profile,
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
    /// How it can key the Words Overlay; empty when it can't.
    pub keying: Vec<Keying>,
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

/// How a card keys the Words Overlay: `internal` lays it over the card's own video input, and
/// `external` sends the fill and the key on two connectors for a switcher downstream.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Keying {
    Internal,
    External,
}

/// Where the audience screen goes out: an output, one of its connections, one of its modes, and
/// a pixel format that mode offers there. With no format, the engine picks the best one offered.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkAudienceChoice {
    /// The output's persistent id, in hex, as `output decklink list` gives it.
    pub output: String,
    pub connection: VideoConnection,
    /// The mode's four-letter code, such as `Hp59`.
    pub mode: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub format: Option<PixelFormat>,
}

/// Where the Words Overlay goes out: the live words in the stream lower-third look over a clear
/// background, as 8-bit BGRA whose alpha the card keys. It needs an output other than the audience
/// screen's that offers the keying asked for.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkOverlayChoice {
    /// The output's persistent id, in hex, as `output decklink list` gives it.
    pub output: String,
    pub connection: VideoConnection,
    /// The mode's four-letter code, such as `Hp59`.
    pub mode: String,
    pub keying: Keying,
}

/// The DeckLink outputs the audience screen and the Words Overlay go to, where chosen; every
/// DeckLink route answers with it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkStatus {
    pub audience: Option<DeckLinkAudience>,
    pub overlay: Option<DeckLinkOverlay>,
    /// How many times the Blackmagic driver has crashed or hung since the engine started. The
    /// engine keeps running through each, and waits longer before each restart of the driver.
    #[serde(default)]
    pub driver_crashes: u32,
}

/// The chosen audience output, and whether frames are going out on it now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkAudience {
    pub output: String,
    pub connection: VideoConnection,
    pub mode: String,
    pub format: PixelFormat,
    pub running: bool,
    /// Why it isn't running, when it isn't; the engine tries again every few seconds.
    pub problem: Option<String>,
    /// How it is doing since it started, while it runs and the card can say.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub health: Option<DeckLinkHealth>,
}

/// The chosen Words Overlay output, and whether frames are going out on it now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkOverlay {
    pub output: String,
    pub connection: VideoConnection,
    pub mode: String,
    pub keying: Keying,
    pub running: bool,
    /// Why it isn't running, when it isn't; the engine tries again every few seconds.
    pub problem: Option<String>,
    /// How it is doing since it started, while it runs and the card can say.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub health: Option<DeckLinkHealth>,
}

/// A running output's reference and frame counts since it started.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct DeckLinkHealth {
    pub reference: Reference,
    /// The four-letter display mode of the reference signal, when locked and the card says.
    pub reference_mode: Option<String>,
    /// Frames shown on time.
    pub frames_completed: u64,
    /// Frames shown, but late; null when the card can't say, which is never the same as none.
    pub frames_late: Option<u64>,
    /// Frames the card never showed; null when the card can't say, which is never the same as none.
    pub frames_dropped: Option<u64>,
}

/// Whether the card's reference input (genlock) has a signal and the output is locked to it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Reference {
    /// The card has no reference input.
    Unsupported,
    /// No signal on the reference input; the output free-runs.
    None,
    /// A signal the output isn't locked to.
    Unlocked,
    Locked,
}

/// NDI output: whether the NDI runtime is installed, and what NDI's licence asks an app to show
/// wherever NDI is offered.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct NdiStatus {
    pub runtime: NdiRuntime,
    /// The feeds going out, in the order audience, stream, overlay.
    pub senders: Vec<NdiSender>,
    /// NDI's trademark notice, for the About box.
    pub notice: String,
    /// NDI's page, to link to beside wherever NDI is chosen.
    pub about_url: String,
}

/// LivePresenter doesn't ship NDI: it uses the runtime the operator installs from NDI.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct NdiRuntime {
    pub available: bool,
    /// The runtime's own description of its version, when it is loaded.
    pub version: Option<String>,
    /// Why NDI can't be used, when it can't.
    pub problem: Option<String>,
    /// Where to get the runtime.
    pub install_url: String,
}

/// A screen LivePresenter can send over NDI. The overlay is the live words alone over a clear
/// background, with an alpha channel to key it over a stream.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum NdiFeed {
    Audience,
    Stream,
    Overlay,
}

impl NdiFeed {
    pub const ALL: [Self; 3] = [Self::Audience, Self::Stream, Self::Overlay];

    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Audience => "audience",
            Self::Stream => "stream",
            Self::Overlay => "overlay",
        }
    }
}

/// Which screens go out over NDI and the source name each has on the network; a screen left out
/// isn't sent.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct NdiChoice {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audience: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub overlay: Option<String>,
}

impl NdiChoice {
    #[must_use]
    pub const fn get(&self, feed: NdiFeed) -> Option<&String> {
        match feed {
            NdiFeed::Audience => self.audience.as_ref(),
            NdiFeed::Stream => self.stream.as_ref(),
            NdiFeed::Overlay => self.overlay.as_ref(),
        }
    }
}

/// A screen going out over NDI.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct NdiSender {
    pub feed: NdiFeed,
    pub name: String,
    /// How many receivers are watching it.
    pub receivers: u32,
    /// Why it isn't going out, when it isn't.
    pub problem: Option<String>,
}

pub const NDI_NAME_MAX_CHARS: usize = 64;
/// NDI's own limit, which a name of wide characters reaches before 64 of them.
pub const NDI_NAME_MAX_BYTES: usize = 253;
pub const NDI_NAME_RULE: &str = "an NDI source name is 1 to 64 characters and at most 253 bytes on one line, with no control or invisible characters and no space at either end";

/// What is wrong with `name` as an NDI source name, if anything.
#[must_use]
pub fn ndi_name_fault(name: &str) -> Option<&'static str> {
    if name.trim().is_empty() {
        return Some("is empty");
    }
    if name.trim() != name {
        return Some("starts or ends with a space");
    }
    if name.chars().count() > NDI_NAME_MAX_CHARS || name.len() > NDI_NAME_MAX_BYTES {
        return Some("is longer than 64 characters or 253 bytes");
    }
    if name
        .chars()
        .any(|c| c.is_control() || crate::hides_or_reorders(c))
    {
        return Some("holds a control or invisible character");
    }
    None
}

/// `name` as a receiver's list shows it, so two names that read alike count as one.
#[must_use]
pub fn ndi_name_key(name: &str) -> String {
    name.chars()
        .filter(|&c| c != '\u{200d}' && !('\u{fe00}'..='\u{fe0f}').contains(&c))
        .flat_map(char::to_lowercase)
        .collect()
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    paths.insert(
        routes::DECKLINK.into(),
        json!({ "get": {
            "operationId": "decklink_devices",
            "summary": "List the DeckLink cards and their outputs, or say why none can be used",
            "x-scope": "live:view",
            "x-cli": "output decklink list",
            "responses": {
                "200": { "description": "The cards", "content": { "application/json": { "schema": generator.subschema_for::<DeckLinkReport>().to_value() } } },
                "default": problems,
            },
        }}),
    );
    let status = json!({
        "200": { "description": "The audience and Words Overlay outputs", "content": { "application/json": { "schema": generator.subschema_for::<DeckLinkStatus>().to_value() } } },
        "default": problems,
    });
    paths.insert(
        routes::DECKLINK_AUDIENCE.into(),
        json!({
            "get": {
                "operationId": "decklink_status",
                "summary": "Say which DeckLink outputs the audience screen and the Words Overlay go to and whether each is running",
                "x-scope": "live:view",
                "x-cli": "output decklink audience show",
                "responses": status,
            },
            "post": {
                "operationId": "decklink_audience",
                "summary": "Send the audience screen to a DeckLink output, on a connection and in a mode and format the card offers there; the choice is kept across restarts",
                "x-scope": "outputs:admin",
                "x-cli": "output decklink audience set",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<DeckLinkAudienceChoice>().to_value() } } },
                "responses": status,
            },
            "delete": {
                "operationId": "decklink_audience_off",
                "summary": "Stop sending the audience screen to a DeckLink output",
                "x-scope": "outputs:admin",
                "x-cli": "output decklink audience off",
                "responses": status,
            },
        }),
    );
    add_ndi_path(paths, generator, problems);
    paths.insert(
        routes::DECKLINK_PROFILE.into(),
        json!({ "post": {
            "operationId": "decklink_profile",
            "summary": "Change how a DeckLink card splits into outputs, while nothing goes out on it; outputs it keeps keep their persistent ids",
            "x-scope": "outputs:admin",
            "x-cli": "output decklink profile",
            "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<DeckLinkProfileChoice>().to_value() } } },
            "responses": {
                "200": { "description": "The cards, as changed", "content": { "application/json": { "schema": generator.subschema_for::<DeckLinkReport>().to_value() } } },
                "default": problems,
            },
        }}),
    );
    paths.insert(
        routes::DECKLINK_OVERLAY.into(),
        json!({
            "post": {
                "operationId": "decklink_overlay",
                "summary": "Send the Words Overlay, the live words over a clear background with the alpha as the key, to a DeckLink output that can key; the choice is kept across restarts",
                "x-scope": "outputs:admin",
                "x-cli": "output decklink overlay set",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<DeckLinkOverlayChoice>().to_value() } } },
                "responses": status,
            },
            "delete": {
                "operationId": "decklink_overlay_off",
                "summary": "Stop sending the Words Overlay to a DeckLink output",
                "x-scope": "outputs:admin",
                "x-cli": "output decklink overlay off",
                "responses": status,
            },
        }),
    );
}

fn add_ndi_path(paths: &mut Map<String, Value>, generator: &mut SchemaGenerator, problems: &Value) {
    paths.insert(
        routes::NDI.into(),
        json!({
            "get": {
                "operationId": "ndi_status",
                "summary": "Say whether the NDI runtime is installed, which screens go out over NDI, and what NDI asks to be shown wherever it is offered",
                "x-scope": "live:view",
                "x-cli": "output ndi show",
                "responses": {
                    "200": { "description": "NDI output", "content": { "application/json": { "schema": generator.subschema_for::<NdiStatus>().to_value() } } },
                    "default": problems,
                },
            },
            "put": {
                "operationId": "ndi_choose",
                "summary": "Send the audience screen, the stream screen and the keyed Words Overlay over NDI under the names given, and stop sending any left out; the choice is kept across restarts",
                "x-scope": "outputs:admin",
                "x-cli": "output ndi set",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<NdiChoice>().to_value() } } },
                "responses": {
                    "200": { "description": "NDI output, as changed", "content": { "application/json": { "schema": generator.subschema_for::<NdiStatus>().to_value() } } },
                    "default": problems,
                },
            },
        }),
    );
}
