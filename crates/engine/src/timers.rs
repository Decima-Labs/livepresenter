//! The stored timers, kept in their own file in the home, and the clocks of the ones started.

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

use livepresenter_api::library::TimerId;
use livepresenter_api::timers::{
    ClockTime, TIMERS_MAX, Timer, TimerKind, TimerReading, clock_text,
};

use crate::shelf::{Shelf, Shelved};

pub type Timers = Shelf<Timer>;

impl Shelved for Timer {
    type Id = TimerId;
    const NOUN: &'static str = "timer";
    const KEY: &'static str = "timers";
    const MAX: usize = TIMERS_MAX;

    fn id(&self) -> TimerId {
        self.id.clone()
    }
}

const DAY: i64 = 86_400_000;

/// What a start, stop or reset did.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Outcome {
    Done,
    /// The timer was never started, so there was nothing to stop or reset.
    NotStarted,
    /// A time-of-day timer counts to its time and can't be held.
    CantHold,
}

#[derive(Debug, Default)]
pub struct Clocks(BTreeMap<TimerId, Clock>);

#[derive(Debug)]
struct Clock {
    timer: Timer,
    since: Option<Instant>,
    banked: Duration,
}

impl Clocks {
    /// Runs a timer, carrying a stopped one on from where it was. A timer at its start takes
    /// the setting it is given, so a changed timer runs as changed once it has been reset.
    pub fn start(&mut self, timer: Timer, now: Instant) {
        let clock = self.0.entry(timer.id.clone()).or_insert_with(|| Clock {
            timer: timer.clone(),
            since: None,
            banked: Duration::ZERO,
        });
        if clock.since.is_none() {
            if clock.banked.is_zero() {
                clock.timer = timer;
            }
            clock.since = Some(now);
        }
    }

    pub fn stop(&mut self, id: &TimerId, now: Instant) -> Outcome {
        let Some(clock) = self.0.get_mut(id) else {
            return Outcome::NotStarted;
        };
        if matches!(clock.timer.kind, TimerKind::TimeOfDay { .. }) {
            return Outcome::CantHold;
        }
        if let Some(since) = clock.since.take() {
            clock.banked += now.saturating_duration_since(since);
        }
        Outcome::Done
    }

    pub fn reset(&mut self, id: &TimerId) -> Outcome {
        let Some(clock) = self.0.get_mut(id) else {
            return Outcome::NotStarted;
        };
        if matches!(clock.timer.kind, TimerKind::TimeOfDay { .. }) {
            self.0.remove(id);
        } else {
            clock.since = None;
            clock.banked = Duration::ZERO;
        }
        Outcome::Done
    }

    /// Each started timer as it reads at `now`, with `wall` the time of day on the engine's
    /// clock for the time-of-day timers.
    pub fn readings(&self, now: Instant, wall: &jiff::ZonedDateTime) -> Vec<TimerReading> {
        self.0
            .values()
            .map(|clock| {
                let elapsed = clock.banked
                    + clock
                        .since
                        .map_or(Duration::ZERO, |since| now.saturating_duration_since(since));
                let elapsed = i64::try_from(elapsed.as_millis()).unwrap_or(i64::MAX);
                let seconds = match clock.timer.kind {
                    TimerKind::Countdown { seconds } => {
                        ceil_seconds(i64::from(u32::from(seconds)) * 1000 - elapsed)
                    }
                    TimerKind::CountUp {} => elapsed.div_euclid(1000),
                    TimerKind::TimeOfDay { at } => ceil_seconds(until(wall, at)),
                };
                TimerReading {
                    timer: clock.timer.id.clone(),
                    name: clock.timer.name.clone(),
                    running: clock.since.is_some(),
                    seconds,
                    text: clock_text(seconds),
                }
            })
            .collect()
    }
}

fn ceil_seconds(ms: i64) -> i64 {
    ms.div_euclid(1000) + i64::from(ms.rem_euclid(1000) > 0)
}

/// Milliseconds from `wall` to the nearest `hour:minute`, negative once it has passed, so a
/// 00:10 start counts down from 23:55 and a 23:50 one counts past it after midnight.
fn until(wall: &jiff::ZonedDateTime, at: ClockTime) -> i64 {
    let target =
        (wall.date().at(at.hour, at.minute, 0, 0)).to_zoned_datetime(wall.time_zone().clone());
    let ms = target.map_or(0, |target| {
        target.timestamp().as_millisecond() - wall.timestamp().as_millisecond()
    });
    (ms + DAY / 2).rem_euclid(DAY) - DAY / 2
}
