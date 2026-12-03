use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::network::NetworkOn;

#[derive(Debug, Subcommand)]
pub enum NetworkAction {
    /// Say whether other computers on this network can reach the API, and the address they use
    Status,
    /// Let Companion or a second Mac on this network reach the API, each with a token from `tokens new`
    On {
        /// 1026 when not given
        #[arg(long)]
        port: Option<u16>,
    },
    /// Close the API to other computers, so only apps on this Mac reach it
    Off,
}

pub fn run(action: &NetworkAction, client: &Client) -> Result<String> {
    Ok(match action {
        NetworkAction::Status => serde_json::to_string(&client.network()?)?,
        &NetworkAction::On { port } => {
            serde_json::to_string(&client.network_on(&NetworkOn { port })?)?
        }
        NetworkAction::Off => serde_json::to_string(&client.network_off()?)?,
    })
}
