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

    /// Sets a timer's clock to read `seconds`, running or held, as the main computer's reads.
    pub fn set(&mut self, timer: Timer, seconds: i64, running: bool, now: Instant) {
        let elapsed_ms = match timer.kind {
            TimerKind::Countdown { seconds: length } => i64::from(u32::from(length))
                .saturating_sub(seconds)
                .saturating_mul(1000),
            TimerKind::CountUp {} => seconds.saturating_mul(1000),
            TimerKind::TimeOfDay { .. } => 0,
        };
        // A time-of-day timer already past its time was started before it, so it counts on past
        // that time here too rather than rolling to tomorrow's.
        let since = match timer.kind {
            TimerKind::TimeOfDay { .. } if seconds < 0 => now
                .checked_sub(Duration::from_secs(
                    seconds.unsigned_abs().saturating_add(1),
                ))
                .unwrap_or(now),
            _ => now,
        };
        let clock = Clock {
            timer,
            since: running.then_some(since),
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
                    TimerKind::TimeOfDay { at } => {
                        let running_ms = clock.since.map_or(0, |since| {
                            i64::try_from(now.saturating_duration_since(since).as_millis())
                                .unwrap_or(i64::MAX)
                        });
                        ceil_seconds(until(wall, running_ms, at))
                    }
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

/// Milliseconds from `wall` to the first `hour:minute` at or after the timer started, `running_ms`
/// before `wall`, negative once it has passed. Started at 11:20, a 10:30 timer counts to
/// tomorrow's 10:30; started at 23:40, a 23:50 one counts past it after midnight. It looks at
/// yesterday's, today's and tomorrow's on the clock, as a day that changes the clock isn't 24
/// hours long.
fn until(wall: &jiff::ZonedDateTime, running_ms: i64, at: ClockTime) -> i64 {
    let now = wall.timestamp().as_millisecond();
    let started = now.saturating_sub(running_ms);
    let date = wall.date();
    let targets: Vec<i64> = [date.yesterday().ok(), Some(date), date.tomorrow().ok()]
        .into_iter()
        .flatten()
        .filter_map(|day| {
            let target = day.at(at.hour, at.minute, 0, 0);
            target.to_zoned_datetime(wall.time_zone().clone()).ok()
        })
        .map(|target| target.timestamp().as_millisecond())
        .collect();
    targets
        .iter()
        .find(|&&target| target >= started)
        .or(targets.last())
        .map_or(0, |target| target.saturating_sub(now))
}
