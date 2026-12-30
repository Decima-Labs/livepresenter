use std::collections::BTreeMap;

use anyhow::{Context, Result, bail};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::library::{Label, MessageId};
use livepresenter_api::lower_thirds::HideAfter;
use livepresenter_api::messages::{ClearMessage, Message, MessageText, ShowMessage, Values};
use livepresenter_api::{Command, LiveCmd};

#[derive(Debug, Subcommand)]
pub enum MessageAction {
    /// List the stored messages as JSON
    List,
    /// Store a message, such as `message add child-page "Child page" "Parent of {Child}, please come to {Room}"`
    Add {
        id: String,
        name: String,
        text: String,
    },
    /// Replace a stored message's name and words
    Update {
        id: String,
        name: String,
        text: String,
    },
    /// Delete a stored message; one on the screens stays up until cleared
    Delete { id: String },
    /// Put a message over the audience screens, such as `message show child-page --value "Child=Sam B" --value Room=Nursery`
    Show {
        id: String,
        /// One blank's value, as its name, an equals sign and the value
        #[arg(long = "value", value_name = "BLANK=VALUE")]
        values: Vec<String>,
        /// Take it down after this many seconds, 1 to 300; it stays until cleared without this
        #[arg(long, value_name = "SECONDS")]
        hide_after: Option<u16>,
    },
    /// Take the message off the audience screens, leaving what is live under it
    Clear,
}

pub fn run(action: MessageAction, client: &Client) -> Result<String> {
    let message = |id: String, name: String, text: String| -> Result<Message> {
        Ok(Message {
            id: MessageId::try_from(id)?,
            name: Label::try_from(name)?,
            text: MessageText::try_from(text)?,
        })
    };
    Ok(match action {
        MessageAction::List => serde_json::to_string(&client.messages()?)?,
        MessageAction::Add { id, name, text } => {
            serde_json::to_string(&client.message_add(&message(id, name, text)?)?)?
        }
        MessageAction::Update { id, name, text } => {
            serde_json::to_string(&client.message_update(&message(id, name, text)?)?)?
        }
        MessageAction::Delete { id } => {
            serde_json::to_string(&client.message_delete(&MessageId::try_from(id)?)?)?
        }
        MessageAction::Show {
            id,
            values,
            hide_after,
        } => {
            let command = Command::Live(LiveCmd::ShowMessage(ShowMessage {
                message: MessageId::try_from(id)?,
                values: values_of(values)?,
                hide_after_s: hide_after.map(HideAfter::try_from).transpose()?,
            }));
            serde_json::to_string(&client.send(&command)?)?
        }
        MessageAction::Clear => {
            let command = Command::Live(LiveCmd::ClearMessage(ClearMessage {}));
            serde_json::to_string(&client.send(&command)?)?
        }
    })
}

fn values_of(pairs: Vec<String>) -> Result<Values> {
    let mut values = BTreeMap::new();
    for pair in pairs {
        let (name, value) = pair
            .split_once('=')
            .context("each --value is a blank's name, an equals sign and its value")?;
        if values.insert(name.to_owned(), value.to_owned()).is_some() {
            bail!("each blank can be given only one --value");
        }
    }
    Ok(Values::try_from(values)?)
}
