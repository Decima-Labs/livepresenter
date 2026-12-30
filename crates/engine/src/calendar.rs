use jiff::civil::{DateTime, Time, Weekday};
use jiff::{Timestamp, ZonedDateTime};
use livepresenter_api::calendar::{
    Calendar, CalendarEvent, CalendarLast, CalendarWeekday, CalendarWhen,
};

pub fn now() -> ZonedDateTime {
    ZonedDateTime::now()
}

pub fn mark_missed(calendar: &mut Calendar, awake: &ZonedDateTime, now: &ZonedDateTime) -> bool {
    let mut changed = false;
    for event in &mut calendar.events {
        let Some(due) = due_at(event, now) else {
            continue;
        };
        if already(event, &due) {
            continue;
        }
        if stamp(&due, now) < awake.timestamp() {
            event.last = Some(CalendarLast::Missed {
                at: due.to_string(),
            });
            changed = true;
        }
    }
    changed
}

pub fn due_now(
    event: &CalendarEvent,
    awake: &ZonedDateTime,
    now: &ZonedDateTime,
) -> Option<DateTime> {
    let due = due_at(event, now)?;
    if already(event, &due) {
        return None;
    }
    let at = stamp(&due, now);
    (at >= awake.timestamp() && at <= now.timestamp()).then_some(due)
}

fn already(event: &CalendarEvent, due: &DateTime) -> bool {
    match &event.last {
        Some(CalendarLast::Fired { at } | CalendarLast::Missed { at }) => at == &due.to_string(),
        None => false,
    }
}

fn due_at(event: &CalendarEvent, now: &ZonedDateTime) -> Option<DateTime> {
    match &event.when {
        CalendarWhen::Once { at } => at.parse().ok(),
        CalendarWhen::Weekly { weekday, time } => weekly(*weekday, time, now),
    }
}

fn weekly(weekday: CalendarWeekday, time: &str, now: &ZonedDateTime) -> Option<DateTime> {
    let clock = parse_time(time)?;
    let want = weekday_of(weekday);
    let mut date = now.date();
    for _ in 0..7 {
        if date.weekday() == want {
            let due = date.at(clock.hour(), clock.minute(), clock.second(), 0);
            if due <= now.datetime() {
                return Some(due);
            }
        }
        date = date.yesterday().ok()?;
    }
    None
}

fn parse_time(time: &str) -> Option<Time> {
    if time.len() == 5 {
        format!("{time}:00").parse().ok()
    } else {
        time.parse().ok()
    }
}

fn weekday_of(day: CalendarWeekday) -> Weekday {
    match day {
        CalendarWeekday::Monday => Weekday::Monday,
        CalendarWeekday::Tuesday => Weekday::Tuesday,
        CalendarWeekday::Wednesday => Weekday::Wednesday,
        CalendarWeekday::Thursday => Weekday::Thursday,
        CalendarWeekday::Friday => Weekday::Friday,
        CalendarWeekday::Saturday => Weekday::Saturday,
        CalendarWeekday::Sunday => Weekday::Sunday,
    }
}

fn stamp(due: &DateTime, now: &ZonedDateTime) -> Timestamp {
    due.to_zoned_datetime(now.time_zone().clone())
        .map_or(Timestamp::UNIX_EPOCH, |when| when.timestamp())
}
