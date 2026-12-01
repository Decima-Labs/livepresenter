use anyhow::Result;
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::usage::{Day, SongUse};

#[derive(Debug, Subcommand)]
pub enum UsageAction {
    /// List the songs shown live as JSON, once for each day each was shown
    List {
        #[command(flatten)]
        days: Days,
    },
    /// Print the songs shown live as CSV, ready for a CCLI report
    Export {
        #[command(flatten)]
        days: Days,
    },
}

#[derive(Debug, clap::Args)]
pub struct Days {
    /// The first day to include, as YYYY-MM-DD
    #[arg(long)]
    from: Option<String>,
    /// The last day to include, as YYYY-MM-DD
    #[arg(long)]
    to: Option<String>,
}

pub fn run(action: &UsageAction, client: &Client) -> Result<String> {
    let (UsageAction::List { days } | UsageAction::Export { days }) = action;
    let from = days.from.clone().map(Day::try_from).transpose()?;
    let to = days.to.clone().map(Day::try_from).transpose()?;
    let mut log = client.usage()?;
    log.uses.retain(|used| {
        from.as_ref().is_none_or(|from| used.day >= *from)
            && to.as_ref().is_none_or(|to| used.day <= *to)
    });
    Ok(match action {
        UsageAction::List { .. } => serde_json::to_string(&log)?,
        UsageAction::Export { .. } => csv(&log.uses),
    })
}

fn csv(uses: &[SongUse]) -> String {
    let mut out = row(&["Date", "Title", "CCLI Song Number", "Author", "Copyright"]);
    for used in uses {
        let ccli = used.ccli.map(|ccli| ccli.to_string()).unwrap_or_default();
        out.push('\n');
        out.push_str(&row(&[
            used.day.as_str(),
            used.title.as_str(),
            &ccli,
            used.author.as_ref().map_or("", |author| author.as_str()),
            used.copyright
                .as_ref()
                .map_or("", |copyright| copyright.as_str()),
        ]));
    }
    out
}

/// Quotes every cell, and puts a `'` before one a spreadsheet would run as a formula, since a
/// song's title or author may come from an imported file.
fn row(cells: &[&str]) -> String {
    cells
        .iter()
        .map(|cell| {
            let formula = cell.starts_with(['=', '+', '-', '@', '\t', '\r']);
            format!(
                "\"{}{}\"",
                if formula { "'" } else { "" },
                cell.replace('"', "\"\"")
            )
        })
        .collect::<Vec<_>>()
        .join(",")
}
