//! The DeckLink tools that change a card: projections of the DeckLink routes. The engine refuses
//! each one from an assistant until a person in the booth lets AI run the screens.

use livepresenter_api::client::Client;
use livepresenter_api::{DeckLinkAudienceChoice, DeckLinkOverlayChoice, DeckLinkProfileChoice};
use serde::de::DeserializeOwned;
use serde_json::{Value, json};

use super::{as_text, refused, schema_generator};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum DeckLinkTool {
    Profile,
    Audience,
    AudienceOff,
    Overlay,
    OverlayOff,
}

impl DeckLinkTool {
    pub(crate) const ALL: [Self; 5] = [
        Self::Profile,
        Self::Audience,
        Self::AudienceOff,
        Self::Overlay,
        Self::OverlayOff,
    ];

    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::Profile => "decklink_profile",
            Self::Audience => "decklink_audience",
            Self::AudienceOff => "decklink_audience_off",
            Self::Overlay => "decklink_overlay",
            Self::OverlayOff => "decklink_overlay_off",
        }
    }

    pub(crate) fn describe(self) -> Value {
        let mut generator = schema_generator();
        let none = json!({ "type": "object", "properties": {}, "additionalProperties": false });
        let (description, schema) = match self {
            Self::Profile => (
                "Switch a DeckLink card to another of the profiles decklink_devices lists for it. The card refuses while the audience screen or the Words Overlay goes out on it",
                generator
                    .root_schema_for::<DeckLinkProfileChoice>()
                    .to_value(),
            ),
            Self::Audience => (
                "Send the audience screen to a DeckLink output, on one of the connections and modes decklink_devices lists for it",
                generator
                    .root_schema_for::<DeckLinkAudienceChoice>()
                    .to_value(),
            ),
            Self::AudienceOff => (
                "Stop sending the audience screen to its DeckLink output",
                none,
            ),
            Self::Overlay => (
                "Send the Words Overlay, the live words over a clear background for the card to key, to a DeckLink output other than the audience screen's",
                generator
                    .root_schema_for::<DeckLinkOverlayChoice>()
                    .to_value(),
            ),
            Self::OverlayOff => (
                "Stop sending the Words Overlay to its DeckLink output",
                none,
            ),
        };
        json!({
            "name": self.name(),
            "description": format!("{description}. It works only while a person in the booth has let AI run the screens"),
            "inputSchema": schema,
            "annotations": {
                "readOnlyHint": false,
                "destructiveHint": matches!(self, Self::AudienceOff | Self::OverlayOff),
                "openWorldHint": false,
            },
        })
    }

    pub(crate) fn call(self, client: &Client, arguments: Value) -> Value {
        match self {
            Self::Profile => self.with(arguments, |choice| {
                as_text(client.decklink_profile(&choice))
            }),
            Self::Audience => self.with(arguments, |choice| {
                as_text(client.decklink_audience(&choice))
            }),
            Self::Overlay => self.with(arguments, |choice| {
                as_text(client.decklink_overlay(&choice))
            }),
            Self::AudienceOff | Self::OverlayOff => {
                if arguments.as_object().is_some_and(|given| !given.is_empty()) {
                    return refused(&format!("{} takes no arguments", self.name()));
                }
                if self == Self::AudienceOff {
                    as_text(client.decklink_audience_off())
                } else {
                    as_text(client.decklink_overlay_off())
                }
            }
        }
    }

    fn with<T: DeserializeOwned>(self, arguments: Value, send: impl FnOnce(T) -> Value) -> Value {
        match serde_json::from_value::<T>(arguments) {
            Ok(choice) => send(choice),
            Err(failure) => refused(&format!(
                "those aren't {}'s arguments: {}",
                self.name(),
                livepresenter_api::problem::json_fault(&failure)
            )),
        }
    }
}
