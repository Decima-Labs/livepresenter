use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{Label, MacroId, PlaylistId};
use crate::routes;

pub const EVENTS_MAX: usize = 64;
pub const MISSED_NOTE: &str = "If LivePresenter was closed at the set time, the event is marked missed and is not run when the app opens.";

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Calendar {
    #[serde(default)]
    pub events: Vec<CalendarEvent>,
    #[serde(default, skip_serializing_if = "String::is_empty")]
    pub missed: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct CalendarEvent {
    pub id: Label,
    pub name: Label,
    pub when: CalendarWhen,
    pub action: CalendarAction,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub last: Option<CalendarLast>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum CalendarWhen {
    Once {
        at: String,
    },
    Weekly {
        weekday: CalendarWeekday,
        time: String,
    },
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum CalendarWeekday {
    Monday,
    Tuesday,
    Wednesday,
    Thursday,
    Friday,
    Saturday,
    Sunday,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum CalendarAction {
    RunMacro { r#macro: MacroId },
    StartPlaylist { playlist: PlaylistId },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum CalendarLast {
    Fired { at: String },
    Missed { at: String },
}

impl Calendar {
    #[must_use]
    pub fn fault(&self) -> Option<String> {
        if self.events.len() > EVENTS_MAX {
            return Some(format!("a calendar holds at most {EVENTS_MAX} events"));
        }
        let mut seen = std::collections::BTreeSet::new();
        for event in &self.events {
            if !seen.insert(event.id.as_str().to_owned()) {
                return Some(format!("two events share the id {}", event.id.as_str()));
            }
            if let Some(fault) = event.when.fault() {
                return Some(fault);
            }
        }
        None
    }

    #[must_use]
    pub fn with_note(mut self) -> Self {
        MISSED_NOTE.clone_into(&mut self.missed);
        self
    }
}

impl CalendarWhen {
    fn fault(&self) -> Option<String> {
        match self {
            Self::Once { at } => civil(at).err(),
            Self::Weekly { time, .. } => clock(time).err(),
        }
    }
}

fn civil(at: &str) -> Result<(), String> {
    let (date, time) = at.split_once('T').ok_or_else(|| {
        "a one-time event needs a date and time such as 2026-12-31T09:00:00".to_owned()
    })?;
    date_ok(date)?;
    clock(time)
}

fn date_ok(date: &str) -> Result<(), String> {
    let mut parts = date.split('-');
    let year = parts.next().and_then(|part| part.parse::<i16>().ok());
    let month = parts.next().and_then(|part| part.parse::<i8>().ok());
    let day = parts.next().and_then(|part| part.parse::<i8>().ok());
    if parts.next().is_some() || year.is_none() || month.is_none() || day.is_none() {
        return Err("a date is year-month-day, such as 2026-12-31".into());
    }
    Ok(())
}

fn clock(time: &str) -> Result<(), String> {
    let mut parts = time.split(':');
    let hour = parts.next().and_then(|part| part.parse::<u8>().ok());
    let minute = parts.next().and_then(|part| part.parse::<u8>().ok());
    let second = parts.next().map_or(Some(0), |part| part.parse::<u8>().ok());
    if parts.next().is_some()
        || hour.is_none_or(|hour| hour > 23)
        || minute.is_none_or(|minute| minute > 59)
        || second.is_none_or(|second| second > 59)
    {
        return Err("a time is hour:minute or hour:minute:second, such as 09:00".into());
    }
    Ok(())
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let calendar = generator.subschema_for::<Calendar>().to_value();
    paths.insert(
        routes::CALENDAR.into(),
        json!({
            "get": {
                "operationId": "calendar",
                "summary": "List calendar events that run a macro or start a playlist",
                "description": MISSED_NOTE,
                "x-scope": "library:read",
                "x-cli": "calendar status",
                "responses": {
                    "200": { "description": "The calendar", "content": { "application/json": { "schema": calendar } } },
                    "default": problems,
                },
            },
            "put": {
                "operationId": "calendar_set",
                "summary": "Replace the calendar events",
                "description": MISSED_NOTE,
                "x-scope": "library:write",
                "x-cli": "calendar set",
                "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<Calendar>().to_value() } } },
                "responses": {
                    "200": { "description": "The calendar as kept", "content": { "application/json": { "schema": generator.subschema_for::<Calendar>().to_value() } } },
                    "default": problems,
                },
            },
        }),
    );
}
