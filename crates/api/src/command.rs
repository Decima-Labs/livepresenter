use schemars::{JsonSchema, Schema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use strum::{EnumDiscriminants, EnumIter, IntoEnumIterator};

use crate::SlideText;
use crate::library::{Cue, LayoutId, MediaId, PlaylistPlace};
use crate::lower_thirds::{self, ClearLowerThird, ShowLowerThird};
use crate::macros::MacroRef;
use crate::messages::{ClearMessage, ShowMessage};
use crate::props::{self, ClearProp, ShowProp};
use crate::record::{self, RecordStart, StopRecording};
use crate::screen_looks::{self, UseLook};
use crate::screens::{self, ClearStageNote, Freeze, SetLook, SetTransition, StageNote, Unfreeze};
use crate::stage_layouts::{self, SetStageLayout};
use crate::stream::{self, StopStream, StreamStart};
use crate::theme::ThemeId;
use crate::timelines::{TimelineLoop, TimelinePause, TimelinePlay, TimelineSeek, TimelineTimecode};
use crate::timers::TimerRef;

#[derive(
    Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, JsonSchema,
)]
pub enum Scope {
    #[serde(rename = "library:read")]
    LibraryRead,
    #[serde(rename = "library:write")]
    LibraryWrite,
    #[serde(rename = "live:view")]
    LiveView,
    #[serde(rename = "live:cue")]
    LiveCue,
    #[serde(rename = "live:control")]
    LiveControl,
    #[serde(rename = "outputs:admin")]
    OutputsAdmin,
    #[serde(rename = "admin")]
    Admin,
}

impl Scope {
    /// The scope as one an agent may use only while a person has armed AI, if it is one.
    #[must_use]
    pub fn agents_need_arm(self) -> Option<ArmedScope> {
        match self {
            Self::LiveControl => Some(ArmedScope::LiveControl),
            Self::OutputsAdmin => Some(ArmedScope::OutputsAdmin),
            Self::LibraryRead
            | Self::LibraryWrite
            | Self::LiveView
            | Self::LiveCue
            | Self::Admin => None,
        }
    }
}

/// The scopes an agent may use only while a person has armed AI.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ArmedScope {
    LiveControl,
    OutputsAdmin,
}

impl From<ArmedScope> for Scope {
    fn from(scope: ArmedScope) -> Self {
        match scope {
            ArmedScope::LiveControl => Self::LiveControl,
            ArmedScope::OutputsAdmin => Self::OutputsAdmin,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema, EnumDiscriminants)]
#[strum_discriminants(name(Area), derive(EnumIter))]
#[serde(tag = "area", rename_all = "snake_case")]
pub enum Command {
    Live(LiveCmd),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema, EnumDiscriminants)]
#[strum_discriminants(name(LiveKind), derive(EnumIter))]
#[serde(tag = "type", rename_all = "snake_case")]
pub enum LiveCmd {
    ShowText(ShowText),
    ShowCue(ShowCue),
    Next(Next),
    Back(Back),
    Clear(Clear),
    SetBackground(SetBackground),
    Play(Play),
    Pause(Pause),
    Stop(Stop),
    Seek(Seek),
    SetLoop(SetLoop),
    ShowMessage(ShowMessage),
    ClearMessage(ClearMessage),
    ShowProp(ShowProp),
    ClearProp(ClearProp),
    ShowLowerThird(ShowLowerThird),
    ClearLowerThird(ClearLowerThird),
    StartTimer(TimerRef),
    StopTimer(TimerRef),
    ResetTimer(TimerRef),
    RunMacro(MacroRef),
    Freeze(Freeze),
    Unfreeze(Unfreeze),
    SetLook(SetLook),
    SetTransition(SetTransition),
    StageNote(StageNote),
    ClearStageNote(ClearStageNote),
    SetStageLayout(SetStageLayout),
    UseLook(UseLook),
    StartRecording(RecordStart),
    StopRecording(StopRecording),
    StartStream(StreamStart),
    StopStream(StopStream),
    TimelinePlay(TimelinePlay),
    TimelinePause(TimelinePause),
    TimelineSeek(TimelineSeek),
    TimelineLoop(TimelineLoop),
    TimelineTimecode(TimelineTimecode),
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShowText {
    pub text: SlideText,
    /// The theme to show the words in; the plain theme when left out.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub theme: Option<ThemeId>,
    /// The layout to place the words in; see `GET /v1/library/layouts`. Left out, the words
    /// fill the theme's margins.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub layout: Option<LayoutId>,
}

/// Puts one slide of a song, passage or media item on the screens.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShowCue {
    pub cue: Cue,
    /// Which of the cue's slides, counting from 0; see `POST /v1/library/slides`.
    #[serde(default)]
    pub slide: u32,
    /// The playlist place it went up from, if any; Next and Back then run on through that playlist.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub from: Option<PlaylistPlace>,
}

/// Puts the live item's next slide on the screens, as a clicker or Stream Deck's Next does; after a clear, the slide after the one it took off.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Next {}

/// Puts the live item's slide before the one showing on the screens.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Back {}

/// Takes things off the screens. Left without `layers`, the live slide or media goes and a message,
/// prop or lower third stays up.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Clear {
    /// What to take off: `"all"`, as ProPresenter's Clear All, or a list of layers.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub layers: Option<ClearLayers>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(untagged)]
pub enum ClearLayers {
    All(AllLayers),
    Some(Vec<ClearLayer>),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum AllLayers {
    All,
}

/// One layer `clear` can take off: `slide` takes live words off, `media` a live picture or video,
/// or the background `live_set_background` put behind live words, which stay up, and `audio` fades
/// the music out over two seconds. `"all"` leaves the music as it is.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum ClearLayer {
    Slide,
    Media,
    Message,
    Props,
    LowerThird,
    Audio,
}

impl ClearLayers {
    #[must_use]
    pub fn has(&self, layer: ClearLayer) -> bool {
        match self {
            Self::All(_) => true,
            Self::Some(layers) => layers.contains(&layer),
        }
    }
}

/// Puts a picture or video behind the live words in place of their own background. It stays as the
/// item's other slides go up, until it is changed or cleared or another item goes live, and the
/// stored item isn't changed.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetBackground {
    /// The picture or video, from `GET /v1/library/media`; left out, the item's own background comes back.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub media: Option<MediaId>,
}

/// Plays the live video from where it is, or from its start once it has ended.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Play {}

/// Holds the live video on the frame it has reached.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Pause {}

/// Stops the live video and shows its first frame again.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Stop {}

/// Moves the live video to a point in it. A playing video plays on from there; otherwise the
/// screens hold that frame. Past its end, the video ends.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Seek {
    pub position_ms: u64,
}

/// Whether the live video starts again from its first frame when it ends, rather than stopping.
/// The video keeps it for itself, as a media item's own setting: it loops or stops as set each
/// time it goes live after, and a video never set stops at its end.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetLoop {
    pub on: bool,
    /// Dissolves from the last frame into the first at the loop point, for a video that wasn't
    /// made to loop; a video that was loops best without it.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub soft: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Kind {
    Live(LiveKind),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Operation {
    pub id: &'static str,
    pub path: &'static str,
    pub scope: Scope,
    pub cli: &'static str,
    pub summary: &'static str,
}

impl Command {
    #[must_use]
    pub fn kind(&self) -> Kind {
        match self {
            Self::Live(command) => Kind::Live(command.into()),
        }
    }

    #[must_use]
    pub fn required_scope(&self) -> Scope {
        self.kind().operation().scope
    }
}

const STOP: Operation = Operation {
    id: "live_stop",
    path: "/v1/live/stop",
    scope: Scope::LiveControl,
    cli: "live stop",
    summary: "Stop the video on the audience screens and show its first frame",
};

const NEXT: Operation = Operation {
    id: "live_next",
    path: "/v1/live/next",
    scope: Scope::LiveControl,
    cli: "live next",
    summary: "Put the live item's next slide on every audience screen",
};
const BACK: Operation = Operation {
    id: "live_back",
    path: "/v1/live/back",
    scope: Scope::LiveControl,
    cli: "live back",
    summary: "Put the live item's slide before the one showing on every audience screen",
};
const SEEK: Operation = Operation {
    id: "live_seek",
    path: "/v1/live/seek",
    scope: Scope::LiveControl,
    cli: "live seek",
    summary: "Move the video on the audience screens to a point in it",
};
const SHOW_TEXT: Operation = Operation {
    id: "live_show_text",
    path: "/v1/live/show-text",
    scope: Scope::LiveControl,
    cli: "live show",
    summary: "Put words on every audience screen",
};
const SET_BACKGROUND: Operation = Operation {
    id: "live_set_background",
    path: "/v1/live/set-background",
    scope: Scope::LiveControl,
    cli: "live background",
    summary: "Put a picture or video behind the live words, which stay up; left out, the item's own background comes back",
};
const SET_LOOP: Operation = Operation {
    id: "live_set_loop",
    path: "/v1/live/set-loop",
    scope: Scope::LiveControl,
    cli: "live loop",
    summary: "Say whether the live video starts again when it ends, rather than stopping",
};
const TIMELINE_PLAY: Operation = Operation {
    id: "live_timeline_play",
    path: "/v1/live/timeline-play",
    scope: Scope::LiveControl,
    cli: "live timeline-play",
    summary: "Play the live song's timeline from where it is, against its audio track, a free-running clock, or incoming timecode",
};
const TIMELINE_PAUSE: Operation = Operation {
    id: "live_timeline_pause",
    path: "/v1/live/timeline-pause",
    scope: Scope::LiveControl,
    cli: "live timeline-pause",
    summary: "Hold the live song's timeline where it is",
};
const TIMELINE_SEEK: Operation = Operation {
    id: "live_timeline_seek",
    path: "/v1/live/timeline-seek",
    scope: Scope::LiveControl,
    cli: "live timeline-seek",
    summary: "Move the live song's timeline to a time and put up the slide that belongs there",
};
const TIMELINE_LOOP: Operation = Operation {
    id: "live_timeline_loop",
    path: "/v1/live/timeline-loop",
    scope: Scope::LiveControl,
    cli: "live timeline-loop",
    summary: "Say whether the live song's timeline starts again when it ends; a free-running clock loops at the last cue, an audio clock loops at the track's end, and a timecode timeline refuses looping",
};
const TIMELINE_TIMECODE: Operation = Operation {
    id: "live_timeline_timecode",
    path: "/v1/live/timeline-timecode",
    scope: Scope::LiveControl,
    cli: "live timeline-timecode",
    summary: "Drive the live song's timeline from an LTC or MTC position; hardware reading comes later",
};

impl Kind {
    #[must_use]
    pub fn all() -> Vec<Self> {
        Area::iter()
            .flat_map(|area| match area {
                Area::Live => LiveKind::iter().map(Self::Live).collect::<Vec<_>>(),
            })
            .collect()
    }

    #[must_use]
    pub fn operation(self) -> Operation {
        match self {
            Self::Live(LiveKind::Freeze) => screens::FREEZE,
            Self::Live(LiveKind::ShowProp) => props::SHOW_PROP,
            Self::Live(LiveKind::ClearProp) => props::CLEAR_PROP,
            Self::Live(LiveKind::ShowLowerThird) => lower_thirds::SHOW_LOWER_THIRD,
            Self::Live(LiveKind::ClearLowerThird) => lower_thirds::CLEAR_LOWER_THIRD,
            Self::Live(LiveKind::Unfreeze) => screens::UNFREEZE,
            Self::Live(LiveKind::SetLook) => screens::SET_LOOK,
            Self::Live(LiveKind::SetTransition) => screens::SET_TRANSITION,
            Self::Live(LiveKind::StageNote) => screens::STAGE_NOTE,
            Self::Live(LiveKind::ClearStageNote) => screens::CLEAR_STAGE_NOTE,
            Self::Live(LiveKind::SetStageLayout) => stage_layouts::SET_STAGE_LAYOUT,
            Self::Live(LiveKind::UseLook) => screen_looks::USE_LOOK,
            Self::Live(LiveKind::StartRecording) => record::START_RECORDING,
            Self::Live(LiveKind::StopRecording) => record::STOP_RECORDING,
            Self::Live(LiveKind::StartStream) => stream::START_STREAM,
            Self::Live(LiveKind::StopStream) => stream::STOP_STREAM,
            Self::Live(LiveKind::ShowText) => SHOW_TEXT,
            Self::Live(LiveKind::ShowCue) => Operation {
                id: "live_show_cue",
                path: "/v1/live/show-cue",
                scope: Scope::LiveControl,
                cli: "live cue",
                summary: "Put one slide of a song, Bible passage or media item on every audience screen",
            },
            Self::Live(LiveKind::Next) => NEXT,
            Self::Live(LiveKind::Back) => BACK,
            Self::Live(LiveKind::Clear) => Operation {
                id: "live_clear",
                path: "/v1/live/clear",
                scope: Scope::LiveControl,
                cli: "live clear",
                summary: "Clear the audience screens",
            },
            Self::Live(LiveKind::SetBackground) => SET_BACKGROUND,
            Self::Live(LiveKind::Play) => Operation {
                id: "live_play",
                path: "/v1/live/play",
                scope: Scope::LiveControl,
                cli: "live play",
                summary: "Play the video on the audience screens",
            },
            Self::Live(LiveKind::Pause) => Operation {
                id: "live_pause",
                path: "/v1/live/pause",
                scope: Scope::LiveControl,
                cli: "live pause",
                summary: "Pause the video on the audience screens",
            },
            Self::Live(LiveKind::Stop) => STOP,
            Self::Live(LiveKind::Seek) => SEEK,
            Self::Live(LiveKind::SetLoop) => SET_LOOP,
            Self::Live(LiveKind::ShowMessage) => Operation {
                id: "live_show_message",
                path: "/v1/live/show-message",
                scope: Scope::LiveControl,
                cli: "message show",
                summary: "Put a stored message, with its blanks filled in, over whatever the audience screens show",
            },
            Self::Live(LiveKind::ClearMessage) => Operation {
                id: "live_clear_message",
                path: "/v1/live/clear-message",
                scope: Scope::LiveControl,
                cli: "message clear",
                summary: "Take the message off the audience screens, leaving what is live under it",
            },
            Self::Live(LiveKind::StartTimer) => Operation {
                id: "live_start_timer",
                path: "/v1/live/start-timer",
                scope: Scope::LiveControl,
                cli: "timer start",
                summary: "Start a stored timer on the stage, or carry a stopped one on from where it was",
            },
            Self::Live(LiveKind::StopTimer) => Operation {
                id: "live_stop_timer",
                path: "/v1/live/stop-timer",
                scope: Scope::LiveControl,
                cli: "timer stop",
                summary: "Hold a countdown or count-up where it is; a time-of-day timer can't be held",
            },
            Self::Live(LiveKind::ResetTimer) => Operation {
                id: "live_reset_timer",
                path: "/v1/live/reset-timer",
                scope: Scope::LiveControl,
                cli: "timer reset",
                summary: "Take a timer off the stage; started again, it runs from its start",
            },
            Self::Live(LiveKind::RunMacro) => Operation {
                id: "live_run_macro",
                path: "/v1/live/run-macro",
                scope: Scope::LiveControl,
                cli: "macro run",
                summary: "Run a stored macro's commands in order, stopping at the first that is refused",
            },
            Self::Live(LiveKind::TimelinePlay) => TIMELINE_PLAY,
            Self::Live(LiveKind::TimelinePause) => TIMELINE_PAUSE,
            Self::Live(LiveKind::TimelineSeek) => TIMELINE_SEEK,
            Self::Live(LiveKind::TimelineLoop) => TIMELINE_LOOP,
            Self::Live(LiveKind::TimelineTimecode) => TIMELINE_TIMECODE,
        }
    }

    /// Parses a request body; from text, not a `serde_json::Value`, so a repeated key is refused
    /// rather than the last one silently winning.
    pub fn parse(self, body: &str) -> Result<Command, serde_json::Error> {
        if !body.trim_start().starts_with('{') {
            return Err(serde::de::Error::custom("the body must be a JSON object"));
        }
        Ok(match self {
            Self::Live(kind) => Command::Live(match kind {
                LiveKind::ShowText => LiveCmd::ShowText(serde_json::from_str(body)?),
                LiveKind::ShowCue => LiveCmd::ShowCue(serde_json::from_str(body)?),
                LiveKind::Next => LiveCmd::Next(serde_json::from_str(body)?),
                LiveKind::Back => LiveCmd::Back(serde_json::from_str(body)?),
                LiveKind::Clear => LiveCmd::Clear(serde_json::from_str(body)?),
                LiveKind::SetBackground => LiveCmd::SetBackground(serde_json::from_str(body)?),
                LiveKind::Play => LiveCmd::Play(serde_json::from_str(body)?),
                LiveKind::Pause => LiveCmd::Pause(serde_json::from_str(body)?),
                LiveKind::Stop => LiveCmd::Stop(serde_json::from_str(body)?),
                LiveKind::Seek => LiveCmd::Seek(serde_json::from_str(body)?),
                LiveKind::SetLoop => LiveCmd::SetLoop(serde_json::from_str(body)?),
                LiveKind::ShowMessage => LiveCmd::ShowMessage(serde_json::from_str(body)?),
                LiveKind::ClearMessage => LiveCmd::ClearMessage(serde_json::from_str(body)?),
                LiveKind::ShowProp => LiveCmd::ShowProp(serde_json::from_str(body)?),
                LiveKind::ClearProp => LiveCmd::ClearProp(serde_json::from_str(body)?),
                LiveKind::ShowLowerThird => LiveCmd::ShowLowerThird(serde_json::from_str(body)?),
                LiveKind::ClearLowerThird => LiveCmd::ClearLowerThird(serde_json::from_str(body)?),
                LiveKind::StartTimer => LiveCmd::StartTimer(serde_json::from_str(body)?),
                LiveKind::StopTimer => LiveCmd::StopTimer(serde_json::from_str(body)?),
                LiveKind::ResetTimer => LiveCmd::ResetTimer(serde_json::from_str(body)?),
                LiveKind::RunMacro => LiveCmd::RunMacro(serde_json::from_str(body)?),
                LiveKind::Freeze => LiveCmd::Freeze(serde_json::from_str(body)?),
                LiveKind::Unfreeze => LiveCmd::Unfreeze(serde_json::from_str(body)?),
                LiveKind::SetLook => LiveCmd::SetLook(serde_json::from_str(body)?),
                LiveKind::SetTransition => LiveCmd::SetTransition(serde_json::from_str(body)?),
                LiveKind::StageNote => LiveCmd::StageNote(serde_json::from_str(body)?),
                LiveKind::ClearStageNote => LiveCmd::ClearStageNote(serde_json::from_str(body)?),
                LiveKind::SetStageLayout => LiveCmd::SetStageLayout(serde_json::from_str(body)?),
                LiveKind::UseLook => LiveCmd::UseLook(serde_json::from_str(body)?),
                LiveKind::StartRecording => LiveCmd::StartRecording(serde_json::from_str(body)?),
                LiveKind::StopRecording => LiveCmd::StopRecording(serde_json::from_str(body)?),
                LiveKind::StartStream => LiveCmd::StartStream(serde_json::from_str(body)?),
                LiveKind::StopStream => LiveCmd::StopStream(serde_json::from_str(body)?),
                LiveKind::TimelinePlay => LiveCmd::TimelinePlay(serde_json::from_str(body)?),
                LiveKind::TimelinePause => LiveCmd::TimelinePause(serde_json::from_str(body)?),
                LiveKind::TimelineSeek => LiveCmd::TimelineSeek(serde_json::from_str(body)?),
                LiveKind::TimelineLoop => LiveCmd::TimelineLoop(serde_json::from_str(body)?),
                LiveKind::TimelineTimecode => {
                    LiveCmd::TimelineTimecode(serde_json::from_str(body)?)
                }
            }),
        })
    }

    #[must_use]
    pub fn request_schema(self, generator: &mut SchemaGenerator) -> Schema {
        match self {
            Self::Live(LiveKind::ShowText) => generator.subschema_for::<ShowText>(),
            Self::Live(LiveKind::ShowCue) => generator.subschema_for::<ShowCue>(),
            Self::Live(LiveKind::Next) => generator.subschema_for::<Next>(),
            Self::Live(LiveKind::Back) => generator.subschema_for::<Back>(),
            Self::Live(LiveKind::Clear) => generator.subschema_for::<Clear>(),
            Self::Live(LiveKind::SetBackground) => generator.subschema_for::<SetBackground>(),
            Self::Live(LiveKind::Play) => generator.subschema_for::<Play>(),
            Self::Live(LiveKind::Pause) => generator.subschema_for::<Pause>(),
            Self::Live(LiveKind::Stop) => generator.subschema_for::<Stop>(),
            Self::Live(LiveKind::Seek) => generator.subschema_for::<Seek>(),
            Self::Live(LiveKind::SetLoop) => generator.subschema_for::<SetLoop>(),
            Self::Live(LiveKind::ShowMessage) => generator.subschema_for::<ShowMessage>(),
            Self::Live(LiveKind::ClearMessage) => generator.subschema_for::<ClearMessage>(),
            Self::Live(LiveKind::ShowProp) => generator.subschema_for::<ShowProp>(),
            Self::Live(LiveKind::ClearProp) => generator.subschema_for::<ClearProp>(),
            Self::Live(LiveKind::ShowLowerThird) => generator.subschema_for::<ShowLowerThird>(),
            Self::Live(LiveKind::ClearLowerThird) => generator.subschema_for::<ClearLowerThird>(),
            Self::Live(LiveKind::StartTimer | LiveKind::StopTimer | LiveKind::ResetTimer) => {
                generator.subschema_for::<TimerRef>()
            }
            Self::Live(LiveKind::RunMacro) => generator.subschema_for::<MacroRef>(),
            Self::Live(LiveKind::Freeze) => generator.subschema_for::<Freeze>(),
            Self::Live(LiveKind::Unfreeze) => generator.subschema_for::<Unfreeze>(),
            Self::Live(LiveKind::SetLook) => generator.subschema_for::<SetLook>(),
            Self::Live(LiveKind::SetTransition) => generator.subschema_for::<SetTransition>(),
            Self::Live(LiveKind::StageNote) => generator.subschema_for::<StageNote>(),
            Self::Live(LiveKind::ClearStageNote) => generator.subschema_for::<ClearStageNote>(),
            Self::Live(LiveKind::SetStageLayout) => generator.subschema_for::<SetStageLayout>(),
            Self::Live(LiveKind::UseLook) => generator.subschema_for::<UseLook>(),
            Self::Live(LiveKind::StartRecording) => generator.subschema_for::<RecordStart>(),
            Self::Live(LiveKind::StopRecording) => generator.subschema_for::<StopRecording>(),
            Self::Live(LiveKind::StartStream) => generator.subschema_for::<StreamStart>(),
            Self::Live(LiveKind::StopStream) => generator.subschema_for::<StopStream>(),
            Self::Live(LiveKind::TimelinePlay) => generator.subschema_for::<TimelinePlay>(),
            Self::Live(LiveKind::TimelinePause) => generator.subschema_for::<TimelinePause>(),
            Self::Live(LiveKind::TimelineSeek) => generator.subschema_for::<TimelineSeek>(),
            Self::Live(LiveKind::TimelineLoop) => generator.subschema_for::<TimelineLoop>(),
            Self::Live(LiveKind::TimelineTimecode) => generator.subschema_for::<TimelineTimecode>(),
        }
    }
}
