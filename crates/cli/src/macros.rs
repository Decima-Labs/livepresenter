use anyhow::{Result, anyhow};
use clap::{Args, Subcommand};
use livepresenter_api::LiveCmd;
use livepresenter_api::client::Client;
use livepresenter_api::command::Command;
use livepresenter_api::library::{Label, MacroId};
use livepresenter_api::macros::{Macro, MacroRef, MacroSteps};
use livepresenter_api::problem::json_fault;

#[derive(Debug, Subcommand)]
pub enum MacroAction {
    /// List the stored macros as JSON
    List,
    /// Store a macro, its commands a JSON array on standard input, each as `livepresenter run` takes it
    Add(MacroArgs),
    /// Replace a stored macro's name and commands, read as for add
    Update(MacroArgs),
    /// Delete a stored macro
    Delete { id: String },
    /// Run a macro's commands in order; a refused step is reported and the rest still run
    Run { id: String },
}

#[derive(Debug, Args)]
pub struct MacroArgs {
    id: String,
    name: String,
}

pub fn run(action: MacroAction, client: &Client) -> Result<String> {
    Ok(match action {
        MacroAction::List => serde_json::to_string(&client.macros()?)?,
        MacroAction::Add(args) => serde_json::to_string(&client.macro_add(&stored(args)?)?)?,
        MacroAction::Update(args) => serde_json::to_string(&client.macro_update(&stored(args)?)?)?,
        MacroAction::Delete { id } => {
            serde_json::to_string(&client.macro_delete(&MacroId::try_from(id)?)?)?
        }
        MacroAction::Run { id } => {
            let command = Command::Live(LiveCmd::RunMacro(MacroRef {
                r#macro: MacroId::try_from(id)?,
            }));
            serde_json::to_string(&client.send(&command)?)?
        }
    })
}

fn stored(args: MacroArgs) -> Result<Macro> {
    let id = MacroId::try_from(args.id)?;
    let name = Label::try_from(args.name)?;
    let json = crate::read_stdin()?;
    let commands: MacroSteps = serde_json::from_str(&json)
        .map_err(|error| anyhow!("the commands on standard input: {}", json_fault(&error)))?;
    Ok(Macro { id, name, commands })
}
