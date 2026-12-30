use anyhow::{Result, anyhow};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::dmx::{DmxChannel, DmxSettings, RecallLook, SendDmx};
use livepresenter_api::library::Label;
use livepresenter_api::problem::json_fault;

#[derive(Debug, Subcommand)]
pub enum DmxAction {
    Status,
    Set,
    Send {
        #[arg(long)]
        channel: u16,
        #[arg(long)]
        value: u8,
    },
    Recall {
        look: String,
    },
}

pub fn run(action: &DmxAction, client: &Client) -> Result<String> {
    Ok(match action {
        DmxAction::Status => serde_json::to_string(&client.dmx()?)?,
        DmxAction::Set => {
            let json = crate::read_stdin()?;
            let settings: DmxSettings = serde_json::from_str(&json).map_err(|error| {
                anyhow!("the DMX settings on standard input: {}", json_fault(&error))
            })?;
            serde_json::to_string(&client.dmx_set(&settings)?)?
        }
        DmxAction::Send { channel, value } => {
            let send = SendDmx {
                protocol: None,
                host: None,
                port: None,
                universe: None,
                channels: vec![DmxChannel {
                    channel: *channel,
                    value: *value,
                }],
            };
            serde_json::to_string(&client.send(&Command::Live(LiveCmd::SendDmx(send)))?)?
        }
        DmxAction::Recall { look } => {
            let look = Label::try_from(look.clone())?;
            serde_json::to_string(
                &client.send(&Command::Live(LiveCmd::RecallLook(RecallLook { look })))?,
            )?
        }
    })
}
