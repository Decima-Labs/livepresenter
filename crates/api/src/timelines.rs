use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

use crate::command::{Command, LiveCmd};
use crate::library::{MediaId, SongId};

pub const CUES_MAX: usize = 1000;
pub const CLOCK_ENV: &str = "LIVEPRESENTER_CLOCK_MS";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum TimecodeSource {
    Ltc,
    Mtc,
}

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum TimelineClock {
    #[default]
    Free,
    Audio {
        media: MediaId,
    },
    Timecode {
        source: TimecodeSource,
    },
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TimelineCue {
    pub at_ms: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub slide: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub action: Option<Command>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Timeline {
    #[serde(default)]
    pub clock: TimelineClock,
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub looping: bool,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub cues: Vec<TimelineCue>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TimelinePlay {}
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TimelinePause {}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TimelineSeek {
    pub position_ms: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TimelineLoop {
    pub on: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TimelineTimecode {
    pub position_ms: u64,
    pub source: TimecodeSource,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TimelineReading {
    pub song: SongId,
    pub playing: bool,
    pub looping: bool,
    pub position_ms: u64,
    pub clock: TimelineClock,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
pub struct Transport {
    pub playing: bool,
    pub looping: bool,
    pub held_ms: u64,
    pub started_at: Option<u64>,
}

impl Transport {
    #[must_use]
    pub fn position(self, clock_ms: u64) -> u64 {
        match (self.playing, self.started_at) {
            (true, Some(started)) => self
                .held_ms
                .saturating_add(clock_ms.saturating_sub(started)),
            _ => self.held_ms,
        }
    }

    pub fn play(&mut self, clock_ms: u64) {
        if !self.playing {
            self.started_at = Some(clock_ms);
            self.playing = true;
        }
    }

    pub fn pause(&mut self, clock_ms: u64) {
        self.held_ms = self.position(clock_ms);
        self.playing = false;
        self.started_at = None;
    }

    pub fn seek(&mut self, position_ms: u64, clock_ms: u64) {
        self.held_ms = position_ms;
        if self.playing {
            self.started_at = Some(clock_ms);
        }
    }
}

#[must_use]
pub fn slide_at(cues: &[TimelineCue], position_ms: u64) -> u32 {
    cues.iter()
        .filter(|cue| u64::from(cue.at_ms) <= position_ms)
        .filter_map(|cue| cue.slide)
        .next_back()
        .unwrap_or(0)
}

#[must_use]
pub fn due(
    cues: &[TimelineCue],
    fired_through: Option<u32>,
    position_ms: u64,
) -> Vec<&TimelineCue> {
    cues.iter()
        .filter(|cue| {
            u64::from(cue.at_ms) <= position_ms && fired_through.is_none_or(|was| cue.at_ms > was)
        })
        .collect()
}

#[must_use]
pub fn end_ms(cues: &[TimelineCue]) -> u64 {
    cues.iter()
        .map(|cue| u64::from(cue.at_ms))
        .max()
        .unwrap_or(0)
}

pub fn check(timeline: &Timeline, slides: usize) -> Result<(), &'static str> {
    if timeline.cues.len() > CUES_MAX {
        return Err("a timeline holds at most 1000 cues");
    }
    if timeline
        .cues
        .iter()
        .zip(timeline.cues.iter().skip(1))
        .any(|(was, next)| next.at_ms < was.at_ms)
    {
        return Err("each cue's time comes at or after the one before's");
    }
    for cue in &timeline.cues {
        if cue.slide.is_none() && cue.action.is_none() {
            return Err("a cue names a slide, an action, or both");
        }
        if cue
            .slide
            .is_some_and(|slide| usize::try_from(slide).map_or(true, |n| n >= slides))
        {
            return Err("a cue's slide is one the song has, counting from 0");
        }
        if cue.action.as_ref().is_some_and(timeline_command) {
            return Err("a timeline cue can't run a timeline command");
        }
        if matches!(
            cue.action,
            Some(Command::Live(LiveCmd::RunMacro(_)))
        ) {
            return Err("a timeline cue can't run a macro");
        }
    }
    Ok(())
}

fn timeline_command(command: &Command) -> bool {
    matches!(
        command,
        Command::Live(
            LiveCmd::TimelinePlay(_)
                | LiveCmd::TimelinePause(_)
                | LiveCmd::TimelineSeek(_)
                | LiveCmd::TimelineLoop(_)
                | LiveCmd::TimelineTimecode(_)
        )
    )
}
