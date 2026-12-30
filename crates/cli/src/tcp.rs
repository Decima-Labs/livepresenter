use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::tcp::TcpOn;

#[derive(Debug, Subcommand)]
pub enum TcpAction {
    Status,
    On {
        #[arg(long)]
        port: Option<u16>,
    },
    Off,
}

pub fn run(action: &TcpAction, client: &Client) -> Result<String> {
    Ok(match action {
        TcpAction::Status => serde_json::to_string(&client.tcp()?)?,
        &TcpAction::On { port } => serde_json::to_string(&client.tcp_on(&TcpOn { port })?)?,
        TcpAction::Off => serde_json::to_string(&client.tcp_off()?)?,
    })
}
