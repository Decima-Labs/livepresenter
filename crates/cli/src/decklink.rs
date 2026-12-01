use anyhow::{Context, Result};
use clap::Subcommand;
use livepresenter_api::DeckLinkAudienceChoice;
use livepresenter_api::client::Client;

#[derive(Debug, Subcommand)]
pub enum OutputAction {
    /// Blackmagic DeckLink cards
    #[command(subcommand)]
    Decklink(DeckLinkAction),
}

#[derive(Debug, Subcommand)]
pub enum DeckLinkAction {
    /// List the cards and their outputs, or say why none can be used
    List,
    /// The DeckLink output the audience screen goes to
    #[command(subcommand)]
    Audience(AudienceAction),
}

#[derive(Debug, Subcommand)]
pub enum AudienceAction {
    /// Say which output the audience screen goes to and whether it's running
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

pub fn run(action: OutputAction, client: &Client) -> Result<String> {
    let OutputAction::Decklink(action) = action;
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
    })
}
