use anyhow::{Result, anyhow};
use clap::Subcommand;
use livepresenter_api::calendar::Calendar;
use livepresenter_api::client::Client;
use livepresenter_api::problem::json_fault;

#[derive(Debug, Subcommand)]
pub enum CalendarAction {
    Status,
    Set,
}

pub fn run(action: &CalendarAction, client: &Client) -> Result<String> {
    Ok(match action {
        CalendarAction::Status => serde_json::to_string(&client.calendar()?)?,
        CalendarAction::Set => {
            let json = crate::read_stdin()?;
            let calendar: Calendar = serde_json::from_str(&json).map_err(|error| {
                anyhow!("the calendar on standard input: {}", json_fault(&error))
            })?;
            serde_json::to_string(&client.calendar_set(&calendar)?)?
        }
    })
}
