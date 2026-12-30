//! Timers for the stage screen: a countdown, a count-up, or a countdown to a time of day.

use std::borrow::Cow;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::audio::FadeMs;
use crate::library::{Cue, Label, PlaylistPlace, TimerId};
use crate::routes;

pub const TIMERS_MAX: usize = 50;
pub const COUNTDOWN_MAX_SECONDS: u32 = 86_400;

/// A stored timer, such as a five-minute countdown before the service.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Timer {
    pub id: TimerId,
    pub name: Label,
    pub kind: TimerKind,
    /// What happens as a countdown reaches zero; left out, it runs on past zero.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub at_zero: Option<AtZero>,
    /// Whether a countdown or time of day counts on past zero, shown red, or stops at 0:00.
    #[serde(default, skip_serializing_if = "Overrun::counts_on")]
    pub overrun: Overrun,
}

/// What a countdown or time of day does past zero, as ProPresenter's "allow overrun" sets it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Overrun {
    /// Counts on past zero with a minus sign, which the stage shows red.
    #[default]
    CountOn,
    /// Stops at 0:00.
    Stop,
}

impl Overrun {
    #[must_use]
    pub fn counts_on(&self) -> bool {
        *self == Self::CountOn
    }
}

/// What happens as a countdown or time of day reaches zero, as the slides before a service give
/// way to its first item: a message counting it down comes off the screens, then these.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AtZero {
    /// The playlist item that goes up, such as the service's first.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub go: Option<PlaylistPlace>,
    /// The item at `go`, which goes up wherever it stands in the playlist by then. The engine
    /// fills it in for a place past the first; without it, whatever stands at `go` goes up.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub item: Option<Cue>,
    /// How long the walk-in music takes to fade out; left out, it plays on.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fade_music_ms: Option<FadeMs>,
    /// The playlist's next item goes up when this timer's own playlist item is the one live, in
    /// place of `go`.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub next: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TimerList {
    pub timers: Vec<Timer>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
pub enum TimerKind {
    /// Counts down from `seconds`, then on past zero with a minus sign.
    Countdown { seconds: CountdownSeconds },
    /// Counts up from zero.
    CountUp {},
    /// Counts down to a time of day on the engine's clock, such as 10:30 for the service.
    TimeOfDay { at: ClockTime },
}

/// How long a countdown runs: 1 second to 24 hours.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "u32", into = "u32")]
pub struct CountdownSeconds(u32);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum TimerError {
    #[error("a countdown runs 1 to {COUNTDOWN_MAX_SECONDS} seconds")]
    Seconds,
    #[error("a time of day is written HH:MM on a 24-hour clock, such as 09:45")]
    ClockTime,
}

impl TryFrom<u32> for CountdownSeconds {
    type Error = TimerError;

    fn try_from(seconds: u32) -> Result<Self, TimerError> {
        if (1..=COUNTDOWN_MAX_SECONDS).contains(&seconds) {
            Ok(Self(seconds))
        } else {
            Err(TimerError::Seconds)
        }
    }
}

impl From<CountdownSeconds> for u32 {
    fn from(seconds: CountdownSeconds) -> Self {
        seconds.0
    }
}

impl JsonSchema for CountdownSeconds {
    fn schema_name() -> Cow<'static, str> {
        "CountdownSeconds".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "integer",
            "minimum": 1,
            "maximum": COUNTDOWN_MAX_SECONDS,
            "description": "How long the countdown runs, in seconds",
        })
    }
}

/// A time of day on a 24-hour clock, written HH:MM.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct ClockTime {
    pub hour: i8,
    pub minute: i8,
}

impl TryFrom<String> for ClockTime {
    type Error = TimerError;

    fn try_from(text: String) -> Result<Self, TimerError> {
        let two = |digits: &[u8]| match digits {
            [a, b] if a.is_ascii_digit() && b.is_ascii_digit() => {
                i8::try_from((a - b'0') * 10 + (b - b'0')).ok()
            }
            _ => None,
        };
        let (Some(hour), Some(b':'), Some(minute)) = (
            text.as_bytes().get(..2).and_then(two),
            text.as_bytes().get(2).copied(),
            text.as_bytes().get(3..).and_then(two),
        ) else {
            return Err(TimerError::ClockTime);
        };
        if hour < 24 && minute < 60 {
            Ok(Self { hour, minute })
        } else {
            Err(TimerError::ClockTime)
        }
    }
}

impl From<ClockTime> for String {
    fn from(time: ClockTime) -> Self {
        format!("{:02}:{:02}", time.hour, time.minute)
    }
}

impl JsonSchema for ClockTime {
    fn schema_name() -> Cow<'static, str> {
        "ClockTime".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "pattern": "^([01][0-9]|2[0-3]):[0-5][0-9]$",
            "description": "A time of day on a 24-hour clock, such as 09:45",
        })
    }
}

/// The timer a start, stop or reset is for.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TimerRef {
    pub timer: TimerId,
}

/// A timer that has been started, as the stage shows it now.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TimerReading {
    pub timer: TimerId,
    pub name: Label,
    pub running: bool,
    /// Whole seconds left, negative once a countdown is past zero, or counted up.
    pub seconds: i64,
    /// The time as the stage shows it, such as 4:59, 1:02:03 or -0:12.
    pub text: String,
}

/// Seconds as a stage shows them: M:SS under an hour, H:MM:SS from then on.
#[must_use]
pub fn clock_text(seconds: i64) -> String {
    let sign = if seconds < 0 { "-" } else { "" };
    let total = seconds.unsigned_abs();
    let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60);
    if hours > 0 {
        format!("{sign}{hours}:{minutes:02}:{seconds:02}")
    } else {
        format!("{sign}{minutes}:{seconds:02}")
    }
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let timer = generator.subschema_for::<Timer>().to_value();
    let ok = |description: &str, schema: &Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let body = json!({ "required": true, "content": { "application/json": { "schema": timer } } });
    let id = json!([{ "name": "id", "in": "path", "required": true, "schema": generator.subschema_for::<TimerId>().to_value() }]);
    let write = |name: &str, summary: &str, leaf: &str, stored: &str, extra: &[(&str, &Value)]| {
        let mut operation = json!({
            "operationId": name,
            "summary": summary,
            "x-scope": "library:write",
            "x-cli": format!("timer {leaf}"),
            "responses": ok(stored, &timer),
        });
        if let Value::Object(fields) = &mut operation {
            for (key, value) in extra {
                fields.insert((*key).into(), (*value).clone());
            }
        }
        operation
    };
    paths.insert(
        routes::TIMERS.into(),
        json!({
            "get": {
                "operationId": "timers",
                "summary": "List the timers the stage screen can show",
                "x-scope": "library:read",
                "x-cli": "timer list",
                "responses": ok("The timers", &generator.subschema_for::<TimerList>().to_value()),
            },
            "post": write("timer_add", "Add a timer; one with the id of a timer already there is refused", "add", "The timer as stored", &[("requestBody", &body)]),
        }),
    );
    paths.insert(
        routes::TIMER.into(),
        json!({
            "put": write("timer_update", "Replace a timer; the id in the body must be the one in the path, and a started timer keeps its old setting until reset", "update", "The timer as stored", &[("requestBody", &body), ("parameters", &id)]),
            "delete": write("timer_delete", "Delete a timer, taking it off the stage", "delete", "The timer that was deleted", &[("parameters", &id)]),
        }),
    );
}
