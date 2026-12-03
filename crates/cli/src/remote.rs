use anyhow::{Context, Result};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::remote::RemoteOn;

#[derive(Debug, Subcommand)]
pub enum RemoteAction {
    /// Say whether phones on this network can run the screens, and the address they open
    Status,
    /// Let phones on this network sign in and step the live cue; the password is read from standard input, so it stays out of your shell history
    On {
        /// 1025 when not given
        #[arg(long)]
        port: Option<u16>,
    },
    /// Stop phones reaching the screens, sign every one out and forget the password
    Off,
}

pub fn run(action: &RemoteAction, client: &Client) -> Result<String> {
    Ok(match action {
        RemoteAction::Status => serde_json::to_string(&client.remote()?)?,
        &RemoteAction::On { port } => {
            let password = crate::read_stdin().context("reading the password")?;
            let password = password.strip_suffix('\n').unwrap_or(&password);
            serde_json::to_string(&client.remote_on(&RemoteOn {
                password: password.strip_suffix('\r').unwrap_or(password).to_owned(),
                port,
            })?)?
        }
        RemoteAction::Off => serde_json::to_string(&client.remote_off()?)?,
    })
}
