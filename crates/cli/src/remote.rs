use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::remote::{PairPhone, PhoneRole, RemoteOn};

#[derive(Debug, Subcommand)]
pub enum RemoteAction {
    /// Say whether phones on this network can reach the screens, the address they open, and which phones are paired
    Status,
    /// Open the phone remote's page to this network; phones pair with `remote pair`
    On {
        /// 1025 when not given
        #[arg(long)]
        port: Option<u16>,
    },
    /// Show a six-digit PIN that pairs one phone, for five minutes and five tries
    Pair {
        /// Who the phone is for, such as "Pastor's phone"
        #[arg(long)]
        label: Option<String>,
        /// The phone only watches: it sees the live slide, the next and the clock, and can't change the screens
        #[arg(long)]
        view: bool,
    },
    /// Unpair a phone at once, by the id `remote status` lists
    Revoke { id: String },
    /// Stop phones reaching the screens and unpair every one
    Off,
}

pub fn run(action: &RemoteAction, client: &Client) -> Result<String> {
    Ok(match action {
        RemoteAction::Status => serde_json::to_string(&client.remote()?)?,
        &RemoteAction::On { port } => {
            serde_json::to_string(&client.remote_on(&RemoteOn { port })?)?
        }
        RemoteAction::Pair { label, view } => {
            serde_json::to_string(&client.remote_pair(&PairPhone {
                label: label.clone(),
                role: if *view {
                    PhoneRole::View
                } else {
                    PhoneRole::Control
                },
            })?)?
        }
        RemoteAction::Revoke { id } => serde_json::to_string(&client.remote_revoke(id)?)?,
        RemoteAction::Off => serde_json::to_string(&client.remote_off()?)?,
    })
}
