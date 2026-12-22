use anyhow::{Context, Result};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::{DeckLinkAudienceChoice, DeckLinkOverlayChoice, DeckLinkProfileChoice};
use serde_json::{Value, json};

#[derive(Debug, Subcommand)]
pub enum OutputAction {
    /// Blackmagic DeckLink cards
    #[command(subcommand)]
    Decklink(DeckLinkAction),
    /// NDI, sent over the network with the NDI runtime the operator installs
    #[command(subcommand)]
    Ndi(NdiAction),
    /// Change how an output's picture sits on what shows it
    Fit {
        #[arg(value_parser = ["audience", "stage", "ndi", "decklink"])]
        output: String,
        /// JSON naming only what changes among scale, x, y, crop, colour, wall, mask and blend,
        /// such as {"scale": 90, "crop": {"left": 20}}; null fills the output again
        #[arg(value_parser = |given: &str| serde_json::from_str::<Value>(given))]
        change: Value,
    },
}

#[derive(Debug, Subcommand)]
pub enum NdiAction {
    /// Say whether the NDI runtime is installed and which screens go out over NDI
    Show,
    /// Send screens over NDI under the names given; a screen left out stops going out
    Set {
        /// The source name receivers see for the audience screen
        #[arg(long)]
        audience: Option<String>,
        /// The source name receivers see for the stream screen
        #[arg(long)]
        stream: Option<String>,
        /// The source name receivers see for the Words Overlay, keyed with alpha
        #[arg(long)]
        overlay: Option<String>,
    },
}

#[derive(Debug, Subcommand)]
pub enum DeckLinkAction {
    /// List the cards and their outputs, or say why none can be used
    List,
    /// The DeckLink output the audience screen goes to
    #[command(subcommand)]
    Audience(AudienceAction),
    /// The DeckLink output the Words Overlay goes to, keyed for a stream
    #[command(subcommand)]
    Overlay(OverlayAction),
    /// Change how a card splits into outputs, while nothing goes out on it
    Profile {
        /// The card's group id, from `output decklink list`
        #[arg(long)]
        card: String,
        /// `one_full_duplex`, `one_half_duplex`, `two_full_duplex`, `two_half_duplex` or
        /// `four_half_duplex`, as the card lists
        #[arg(long)]
        profile: String,
    },
}

#[derive(Debug, Subcommand)]
pub enum AudienceAction {
    /// Say which outputs the audience screen and the Words Overlay go to and whether each runs
    Show,
    /// Send the audience screen to an output, in a mode and format its card offers
    Set {
        /// The output's persistent id, from `output decklink list`
        #[arg(long)]
        output: String,
        /// `sdi`, `hdmi`, `optical_sdi`, `component`, `composite` or `s_video`
        #[arg(long)]
        connection: String,
        /// The mode's four-letter code, such as `Hp59`
        #[arg(long)]
        mode: String,
        /// `yuv_8bit`, `yuv_10bit`, `bgra_8bit` or `rgb_10bit`; the best the mode offers when left out
        #[arg(long)]
        format: Option<String>,
    },
    /// Stop sending the audience screen to DeckLink
    Off,
}

#[derive(Debug, Subcommand)]
pub enum OverlayAction {
    /// Send the Words Overlay to an output whose card can key it
    Set {
        /// The output's persistent id, from `output decklink list`
        #[arg(long)]
        output: String,
        /// `sdi`, `hdmi`, `optical_sdi`, `component`, `composite` or `s_video`
        #[arg(long)]
        connection: String,
        /// The mode's four-letter code, such as `Hp59`
        #[arg(long)]
        mode: String,
        /// `external` for a fill and a key, or `internal` to lay it over the card's input
        #[arg(long)]
        keying: String,
    },
    /// Stop sending the Words Overlay to DeckLink
    Off,
}

pub fn run(action: OutputAction, client: &Client) -> Result<String> {
    let action = match action {
        OutputAction::Decklink(action) => action,
        OutputAction::Fit { output, change } => {
            let settings = [("outputs".to_owned(), json!({ output: change }))];
            let settings = client.settings_change(&settings.into_iter().collect())?;
            return Ok(serde_json::to_string(&settings.outputs)?);
        }
        OutputAction::Ndi(NdiAction::Show) => return Ok(serde_json::to_string(&client.ndi()?)?),
        OutputAction::Ndi(NdiAction::Set {
            audience,
            stream,
            overlay,
        }) => {
            let choice = livepresenter_api::NdiChoice {
                audience,
                stream,
                overlay,
            };
            return Ok(serde_json::to_string(&client.ndi_choose(&choice)?)?);
        }
    };
    Ok(match action {
        DeckLinkAction::List => serde_json::to_string(&client.decklink()?)?,
        DeckLinkAction::Audience(AudienceAction::Show) => {
            serde_json::to_string(&client.decklink_status()?)?
        }
        DeckLinkAction::Audience(AudienceAction::Set {
            output,
            connection,
            mode,
            format,
        }) => {
            let choice: DeckLinkAudienceChoice = serde_json::from_value(serde_json::json!({
                "output": output,
                "connection": connection,
                "mode": mode,
                "format": format,
            }))
            .context("--connection or --format isn't one the engine knows; see --help")?;
            serde_json::to_string(&client.decklink_audience(&choice)?)?
        }
        DeckLinkAction::Audience(AudienceAction::Off) => {
            serde_json::to_string(&client.decklink_audience_off()?)?
        }
        DeckLinkAction::Overlay(OverlayAction::Set {
            output,
            connection,
            mode,
            keying,
        }) => {
            let choice: DeckLinkOverlayChoice = serde_json::from_value(serde_json::json!({
                "output": output,
                "connection": connection,
                "mode": mode,
                "keying": keying,
            }))
            .context("--connection or --keying isn't one the engine knows; see --help")?;
            serde_json::to_string(&client.decklink_overlay(&choice)?)?
        }
        DeckLinkAction::Profile { card, profile } => {
            let choice: DeckLinkProfileChoice = serde_json::from_value(serde_json::json!({
                "card": card,
                "profile": profile,
            }))
            .context("--profile isn't one the engine knows; see --help")?;
            serde_json::to_string(&client.decklink_profile(&choice)?)?
        }
        DeckLinkAction::Overlay(OverlayAction::Off) => {
            serde_json::to_string(&client.decklink_overlay_off()?)?
        }
    })
}
