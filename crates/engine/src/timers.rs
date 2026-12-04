//! The stored timers, kept in their own file in the home, and the clocks of the ones started.
#![deny(clippy::arithmetic_side_effects)]

use std::collections::BTreeMap;
use std::time::{Duration, Instant};

use livepresenter_api::library::TimerId;
use livepresenter_api::timers::{
    ClockTime, Overrun, TIMERS_MAX, Timer, TimerKind, TimerReading, clock_text,
};

use crate::app::TimerOp;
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
    /// Runs a timer, carrying a stopped one on from where it was with the setting it started
    /// with, so a changed timer runs as changed once it has been reset.
    pub fn start(&mut self, timer: Timer, now: Instant) {
        let clock = self.0.entry(timer.id.clone()).or_insert(Clock {
            timer,
            since: None,
            banked: Duration::ZERO,
        });
        clock.since.get_or_insert(now);
    }

    pub fn stop(&mut self, id: &TimerId, now: Instant) -> Outcome {
        let Some(clock) = self.0.get_mut(id) else {
            return Outcome::NotStarted;
        };
        if matches!(clock.timer.kind, TimerKind::TimeOfDay { .. }) {
            return Outcome::CantHold;
        }
        if let Some(since) = clock.since.take() {
            clock.banked = clock
                .banked
                .saturating_add(now.saturating_duration_since(since));
        }
        Outcome::Done
    }

    pub fn run(&mut self, op: TimerOp, now: Instant) -> Outcome {
        match op {
            TimerOp::Start(timer) => {
                self.start(timer, now);
                Outcome::Done
            }
            TimerOp::Stop(id) => self.stop(&id, now),
            TimerOp::Reset(id) => self.reset(&id),
            TimerOp::Set {
                timer,
                seconds,
                running,
            } => {
                self.set(timer, seconds, running, now);
                Outcome::Done
            }
        }
    }

    /// Sets a timer's clock to read `seconds`, running or held, as the main Mac's reads.
    pub fn set(&mut self, timer: Timer, seconds: i64, running: bool, now: Instant) {
        let elapsed_ms = match timer.kind {
            TimerKind::Countdown { seconds: length } => i64::from(u32::from(length))
                .saturating_sub(seconds)
                .saturating_mul(1000),
            TimerKind::CountUp {} => seconds.saturating_mul(1000),
            TimerKind::TimeOfDay { .. } => 0,
        };
        let clock = Clock {
            timer,
            since: running.then_some(now),
            banked: Duration::from_millis(u64::try_from(elapsed_ms).unwrap_or(0)),
        };
        self.0.insert(clock.timer.id.clone(), clock);
    }

    /// Takes a timer off the stage; started again, it runs from its start.
    pub fn reset(&mut self, id: &TimerId) -> Outcome {
        match self.0.remove(id) {
            Some(_) => Outcome::Done,
            None => Outcome::NotStarted,
        }
    }

    /// Each started timer as it reads at `now`, with `wall` the time of day on the engine's
    /// clock for the time-of-day timers.
    pub fn readings(&self, now: Instant, wall: &jiff::ZonedDateTime) -> Vec<TimerReading> {
        self.0
            .values()
            .map(|clock| {
                let elapsed = clock.banked.saturating_add(
                    clock
                        .since
                        .map_or(Duration::ZERO, |since| now.saturating_duration_since(since)),
                );
                let elapsed = i64::try_from(elapsed.as_millis()).unwrap_or(i64::MAX);
                let seconds = match clock.timer.kind {
                    TimerKind::Countdown { seconds } => ceil_seconds(
                        i64::from(u32::from(seconds))
                            .saturating_mul(1000)
                            .saturating_sub(elapsed),
                    ),
                    TimerKind::CountUp {} => elapsed.div_euclid(1000),
                    TimerKind::TimeOfDay { at } => ceil_seconds(until(wall, at)),
                };
                let seconds = match clock.timer.overrun {
                    Overrun::CountOn => seconds,
                    Overrun::Stop => seconds.max(0),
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
    ms.div_euclid(1000)
        .saturating_add(i64::from(ms.rem_euclid(1000) > 0))
}

/// Milliseconds from `wall` to the nearest `hour:minute`, negative once it has passed, so a
/// 00:10 start counts down from 23:55 and a 23:50 one counts past it after midnight. It looks at
/// yesterday's, today's and tomorrow's on the clock, as a day that changes the clock isn't 24
/// hours long.
fn until(wall: &jiff::ZonedDateTime, at: ClockTime) -> i64 {
    let now = wall.timestamp().as_millisecond();
    let date = wall.date();
    [date.yesterday().ok(), Some(date), date.tomorrow().ok()]
        .into_iter()
        .flatten()
        .filter_map(|day| {
            let target = day.at(at.hour, at.minute, 0, 0);
            target.to_zoned_datetime(wall.time_zone().clone()).ok()
        })
        .map(|target| target.timestamp().as_millisecond().saturating_sub(now))
        .min_by_key(|ms| ms.unsigned_abs())
        .unwrap_or(0)
}
