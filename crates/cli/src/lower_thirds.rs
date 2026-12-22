use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::library::Label;
use livepresenter_api::lower_thirds::{
    ClearLowerThird, HideAfter, LowerThirdOn, Person, ShowLowerThird,
};
use livepresenter_api::settings::Settings;
use livepresenter_api::{Command, LiveCmd};

#[derive(Debug, Subcommand)]
pub enum LowerThirdAction {
    /// Put a name over a second line low on the stream, such as
    /// `lower-third show "Pastor Dan Smith" --second "Lead Pastor" --hide-after 8`
    Show {
        name: String,
        /// The line under the name, such as a role or a scripture reference
        #[arg(long)]
        second: Option<String>,
        /// Put it on the audience screen too, not only the stream
        #[arg(long)]
        audience: bool,
        /// Take it down after this many seconds, 1 to 300; left out, it stays until cleared
        #[arg(long)]
        hide_after: Option<u16>,
    },
    /// Take the lower third down
    Clear,
    /// Keep someone on the quick list, or change their second line if they're on it
    Save {
        name: String,
        #[arg(long)]
        second: Option<String>,
    },
    /// Take someone off the quick list
    Forget { name: String },
}

pub fn run(action: LowerThirdAction, client: &Client) -> Result<String> {
    let command = match action {
        LowerThirdAction::Show {
            name,
            second,
            audience,
            hide_after,
        } => LiveCmd::ShowLowerThird(ShowLowerThird {
            name: Label::try_from(name)?,
            second: second.map(Label::try_from).transpose()?,
            on: if audience {
                LowerThirdOn::StreamAndAudience
            } else {
                LowerThirdOn::Stream
            },
            hide_after_s: hide_after.map(HideAfter::try_from).transpose()?,
        }),
        LowerThirdAction::Clear => LiveCmd::ClearLowerThird(ClearLowerThird {}),
        LowerThirdAction::Save { name, second } => {
            let mut settings = client.settings()?;
            let person = Person {
                name: Label::try_from(name)?,
                second: second.map(Label::try_from).transpose()?,
            };
            match settings
                .people
                .iter_mut()
                .find(|kept| kept.name == person.name)
            {
                Some(kept) => *kept = person,
                None => settings.people.push(person),
            }
            return Ok(serde_json::to_string(&keep(client, settings.people)?)?);
        }
        LowerThirdAction::Forget { name } => {
            let mut settings = client.settings()?;
            let before = settings.people.len();
            settings.people.retain(|kept| kept.name.as_str() != name);
            if settings.people.len() == before {
                return Err(crate::NotFound(format!(
                    "{name} isn't on the quick list; see livepresenter settings show"
                ))
                .into());
            }
            return Ok(serde_json::to_string(&keep(client, settings.people)?)?);
        }
    };
    Ok(serde_json::to_string(
        &client.send(&Command::Live(command))?,
    )?)
}

/// Keeps `people` as the quick list and leaves every other setting as it is.
fn keep(client: &Client, people: Vec<Person>) -> Result<Settings> {
    let change = [("people".to_owned(), serde_json::to_value(people)?)];
    Ok(client.settings_change(&change.into_iter().collect())?)
}
