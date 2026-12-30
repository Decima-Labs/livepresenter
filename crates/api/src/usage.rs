//! The CCLI usage log: each song shown live, once for each day it was shown, with what a
//! church's CCLI report asks for.

use std::borrow::Cow;
use std::collections::{HashMap, HashSet};

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{Label, SongId};
use crate::routes;
use crate::songs::CCLI_MAX;

/// Years of weekly services; a full log keeps showing songs and only stops logging them.
pub const USAGE_MAX: usize = 10_000;

/// A day on the engine's clock, as YYYY-MM-DD.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct Day(String);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
#[error("a day is written YYYY-MM-DD, such as 2026-03-29")]
pub struct DayError;

impl TryFrom<String> for Day {
    type Error = DayError;

    fn try_from(day: String) -> Result<Self, DayError> {
        let parts: Vec<&str> = day.split('-').collect();
        let number = |at: usize, width: usize, range: std::ops::RangeInclusive<u16>| {
            parts.get(at).is_some_and(|part| {
                part.len() == width
                    && part.bytes().all(|b| b.is_ascii_digit())
                    && part.parse().is_ok_and(|n| range.contains(&n))
            })
        };
        if parts.len() == 3
            && number(0, 4, 0..=9999)
            && number(1, 2, 1..=12)
            && number(2, 2, 1..=31)
        {
            Ok(Self(day))
        } else {
            Err(DayError)
        }
    }
}

impl Day {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl From<Day> for String {
    fn from(day: Day) -> Self {
        day.0
    }
}

impl std::fmt::Display for Day {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(&self.0)
    }
}

impl JsonSchema for Day {
    fn schema_name() -> Cow<'static, str> {
        "Day".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "format": "date",
            "pattern": "^[0-9]{4}-[0-9]{2}-[0-9]{2}$",
            "description": "A day as YYYY-MM-DD",
        })
    }
}

/// A song shown live on a day, with its details as they were then.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SongUse {
    pub day: Day,
    pub song: SongId,
    pub title: Label,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    #[schemars(range(min = 1, max = 99_999_999))]
    pub ccli: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub author: Option<Label>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub copyright: Option<Label>,
}

impl SongUse {
    /// Why a use read from disk can't be kept, beyond what its types refuse.
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        self.ccli
            .is_some_and(|ccli| !(1..=CCLI_MAX).contains(&ccli))
            .then(|| format!("a CCLI song number is 1 to {CCLI_MAX}"))
    }
}

/// The uses as CSV for a CCLI report, one row each, as the CLI's export and the app's report write it.
#[must_use]
pub fn csv(uses: &[SongUse]) -> String {
    let mut out = row(&["Date", "Title", "CCLI Song Number", "Author", "Copyright"]);
    for used in uses {
        let ccli = used.ccli.map_or_default(|ccli| ccli.to_string());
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

/// The headings of CCLI's song usage report: the song, then how often it was used each way. CCLI counts a song once a
/// day however many services used it, so Digital is the days it was shown; Print, Record and Translate stay empty,
/// since the operator knows those and the engine doesn't.
pub const REPORT_HEADINGS: [&str; 8] = [
    "Song Title",
    "CCLI Song Number",
    "Author",
    "Copyright",
    "Digital",
    "Print",
    "Record",
    "Translate",
];

/// Whether a use falls between `from` and `to`, each kept, either left open.
#[must_use]
pub fn between(used: &SongUse, from: Option<&Day>, to: Option<&Day>) -> bool {
    from.is_none_or(|from| used.day >= *from) && to.is_none_or(|to| used.day <= *to)
}

/// A song in the log, its details as last shown, with how many days it was shown.
#[derive(Debug, Clone, Copy, Serialize)]
pub struct SongDays<'a> {
    #[serde(flatten)]
    pub song: &'a SongUse,
    pub days: usize,
}

/// The songs in the uses, most used first. A CCLI number is one song however many copies of it the library holds or
/// has held, as before its duplicates were merged, and a day counts once whichever copies were shown on it.
#[must_use]
pub fn by_song(uses: &[SongUse]) -> Vec<SongDays<'_>> {
    let numbers: HashMap<&SongId, u32> = uses
        .iter()
        .filter_map(|used| Some((&used.song, used.ccli?)))
        .collect();
    let mut shown: HashMap<Result<u32, &SongId>, (&SongUse, HashSet<&Day>)> = HashMap::new();
    for used in uses {
        let key = numbers.get(&used.song).copied().ok_or(&used.song);
        let (song, days) = shown.entry(key).or_insert_with(|| (used, HashSet::new()));
        *song = used;
        days.insert(&used.day);
    }
    let mut songs: Vec<SongDays<'_>> = shown
        .into_values()
        .map(|(song, days)| SongDays {
            song,
            days: days.len(),
        })
        .collect();
    songs.sort_by(|a, b| {
        b.days
            .cmp(&a.days)
            .then_with(|| a.song.title.as_str().cmp(b.song.title.as_str()))
            .then_with(|| a.song.song.cmp(&b.song.song))
    });
    songs
}

/// The uses as CCLI's song usage report: one row a song, its details as last shown, most used first.
#[must_use]
pub fn report(uses: &[SongUse]) -> String {
    let mut out = row(&REPORT_HEADINGS);
    for SongDays { song, days } in by_song(uses) {
        let ccli = song.ccli.map_or_default(|ccli| ccli.to_string());
        out.push('\n');
        out.push_str(&row(&[
            song.title.as_str(),
            &ccli,
            song.author.as_ref().map_or("", |author| author.as_str()),
            song.copyright
                .as_ref()
                .map_or("", |copyright| copyright.as_str()),
            &days.to_string(),
            "",
            "",
            "",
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

/// The usage log, oldest day first.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct UsageList {
    pub uses: Vec<SongUse>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    paths.insert(
        routes::USAGE.into(),
        json!({ "get": {
            "operationId": "usage",
            "summary": "The CCLI usage log: each song shown live, once for each day it was shown",
            "x-scope": "library:read",
            "x-cli": "usage list",
            "responses": {
                "200": { "description": "The log, oldest day first", "content": { "application/json": {
                    "schema": generator.subschema_for::<UsageList>().to_value(),
                } } },
                "default": problems,
            },
        } }),
    );
}
