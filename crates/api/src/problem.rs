use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

#[derive(
    Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema, strum::IntoStaticStr,
)]
#[serde(rename_all = "snake_case")]
#[strum(serialize_all = "snake_case")]
pub enum ProblemCode {
    Unauthorized,
    ScopeMissing,
    AiNotArmed,
    PeopleOnly,
    ForeignHost,
    BrowserRequest,
    InvalidRequest,
    UnsupportedMediaType,
    BodyTooLarge,
    NotFound,
    MethodNotAllowed,
    RendererTimeout,
    ShuttingDown,
    FrameFailed,
    StillMoving,
    TokenStoreFailed,
    ThemeNotFound,
    ThemeExists,
    ThemeReadOnly,
    LibraryFull,
    ThemeStoreFailed,
    SongNotFound,
    BibleNotFound,
    PassageNotFound,
    MediaNotFound,
    SlideNotFound,
    LastSlide,
    SongExists,
    SongLibraryFull,
    SongStoreFailed,
    PlaylistNotFound,
    PlaylistExists,
    PlaylistLibraryFull,
    PlaylistStoreFailed,
    MediaExists,
    MediaFull,
    MediaUnreadable,
    MediaToolsMissing,
    MediaStoreFailed,
    BibleFileRejected,
    BibleExists,
    BibleLibraryFull,
    BibleStoreFailed,
    MediaBusy,
    NoVideoLive,
    MessageNotFound,
    MessageExists,
    MessageLibraryFull,
    MessageStoreFailed,
    TimerNotFound,
    TimerExists,
    TimerLibraryFull,
    TimerStoreFailed,
    TimerCantHold,
    BibleBusy,
    PreviewBusy,
    BibleBundled,
    MacroNotFound,
    MacroExists,
    MacroLibraryFull,
    MacroStoreFailed,
    MacroStopped,
    LayoutNotFound,
    LayoutExists,
    LayoutLibraryFull,
    LayoutStoreFailed,
    StageLayoutNotFound,
    StageLayoutExists,
    StageLayoutLibraryFull,
    StageLayoutStoreFailed,
    LookNotFound,
    LookExists,
    LookLibraryFull,
    LookStoreFailed,
    SettingsStoreFailed,
    BackupNotFound,
    BackupInvalid,
    BackupFailed,
    DecklinkChoiceRefused,
    DecklinkFailed,
    DecklinkStoreFailed,
    SyncOn,
    SyncOff,
    SyncFolderRefused,
    SyncWrongCode,
    SyncStoreFailed,
    DecklinkUnfinished,
    NdiChoiceRefused,
    NdiUnavailable,
    NdiStoreFailed,
    MediaNotMissing,
    MediaArriving,
    AudioFailed,
    AudioNoOutput,
    AudioNoInput,
    DisplayNotFound,
    AudioListFailed,
    InputNotConnected,
    InputFailed,
    InputListFailed,
    BundleIncomplete,
    BundleTooLarge,
    BundleInvalid,
    PlaceholderCue,
    HeaderCue,
    PlanningCenterOff,
    PlanningCenterRefused,
    PlanningCenterUnreachable,
    PlanningCenterStoreFailed,
    RemotePortTaken,
    RemoteStoreFailed,
    RemoteOff,
    PhoneNotFound,
    NetworkPortTaken,
    NetworkStoreFailed,
    FarDevice,
    Following,
    FollowOff,
    FollowRefused,
    FollowUnreachable,
    FollowStoreFailed,
    ProPresenterBusy,
    PropNotUp,
    PropsFull,
    Recording,
    NotRecording,
    RecordFailed,
    Streaming,
    NotStreaming,
    NoStreamDestination,
    StreamFailed,
}

impl ProblemCode {
    #[must_use]
    #[allow(clippy::too_many_lines)]
    pub fn status(self) -> u16 {
        match self {
            Self::Unauthorized => 401,
            Self::ScopeMissing
            | Self::AiNotArmed
            | Self::PeopleOnly
            | Self::ForeignHost
            | Self::BrowserRequest
            | Self::FarDevice => 403,
            Self::NotFound
            | Self::ThemeNotFound
            | Self::SongNotFound
            | Self::BibleNotFound
            | Self::PassageNotFound
            | Self::MediaNotFound
            | Self::SlideNotFound
            | Self::LastSlide
            | Self::PlaylistNotFound
            | Self::MessageNotFound
            | Self::TimerNotFound
            | Self::MacroNotFound
            | Self::LayoutNotFound
            | Self::StageLayoutNotFound
            | Self::LookNotFound
            | Self::PropNotUp
            | Self::BackupNotFound
            | Self::AudioNoOutput
            | Self::AudioNoInput
            | Self::PhoneNotFound
            | Self::DisplayNotFound => 404,
            Self::MethodNotAllowed => 405,
            Self::ThemeExists
            | Self::ThemeReadOnly
            | Self::LibraryFull
            | Self::SongExists
            | Self::SongLibraryFull
            | Self::PlaylistExists
            | Self::PlaylistLibraryFull
            | Self::MediaExists
            | Self::MediaFull
            | Self::BibleExists
            | Self::BibleBundled
            | Self::BibleLibraryFull
            | Self::NoVideoLive
            | Self::MessageExists
            | Self::MessageLibraryFull
            | Self::TimerExists
            | Self::TimerLibraryFull
            | Self::TimerCantHold
            | Self::MacroExists
            | Self::MacroLibraryFull
            | Self::LayoutExists
            | Self::LayoutLibraryFull
            | Self::StageLayoutExists
            | Self::StageLayoutLibraryFull
            | Self::LookExists
            | Self::LookLibraryFull
            | Self::PropsFull
            | Self::SyncOn
            | Self::SyncOff
            | Self::MediaNotMissing
            | Self::MediaArriving
            | Self::InputNotConnected
            | Self::BundleIncomplete
            | Self::PlaceholderCue
            | Self::HeaderCue
            | Self::PlanningCenterOff
            | Self::RemotePortTaken
            | Self::RemoteOff
            | Self::NetworkPortTaken
            | Self::Following
            | Self::FollowOff
            | Self::Recording
            | Self::NotRecording
            | Self::Streaming
            | Self::NotStreaming
            | Self::NoStreamDestination
            | Self::StillMoving => 409,
            Self::BodyTooLarge => 413,
            Self::UnsupportedMediaType => 415,
            Self::InvalidRequest
            | Self::MediaUnreadable
            | Self::BibleFileRejected
            | Self::DecklinkChoiceRefused
            | Self::SyncFolderRefused
            | Self::SyncWrongCode
            | Self::NdiChoiceRefused
            | Self::BundleTooLarge
            | Self::BackupInvalid
            | Self::BundleInvalid
            | Self::PlanningCenterRefused
            | Self::FollowRefused => 422,
            Self::FrameFailed
            | Self::TokenStoreFailed
            | Self::ThemeStoreFailed
            | Self::SongStoreFailed
            | Self::PlaylistStoreFailed
            | Self::MediaStoreFailed
            | Self::BibleStoreFailed
            | Self::MessageStoreFailed
            | Self::TimerStoreFailed
            | Self::MacroStoreFailed
            | Self::MacroStopped
            | Self::LayoutStoreFailed
            | Self::StageLayoutStoreFailed
            | Self::LookStoreFailed
            | Self::SettingsStoreFailed
            | Self::BackupFailed
            | Self::DecklinkStoreFailed
            | Self::SyncStoreFailed
            | Self::NdiStoreFailed
            | Self::PlanningCenterStoreFailed
            | Self::RemoteStoreFailed
            | Self::NetworkStoreFailed
            | Self::FollowStoreFailed => 500,
            Self::ShuttingDown
            | Self::MediaToolsMissing
            | Self::MediaBusy
            | Self::BibleBusy
            | Self::PreviewBusy
            | Self::ProPresenterBusy
            | Self::DecklinkFailed
            | Self::DecklinkUnfinished
            | Self::NdiUnavailable
            | Self::RecordFailed
            | Self::StreamFailed
            | Self::AudioFailed
            | Self::AudioListFailed
            | Self::InputFailed
            | Self::InputListFailed
            | Self::PlanningCenterUnreachable
            | Self::FollowUnreachable => 503,
            Self::RendererTimeout => 504,
        }
    }

    const fn remote_title(self) -> &'static str {
        match self {
            Self::RemotePortTaken => {
                "Another program holds that port; pick another for the phone remote"
            }
            Self::NetworkPortTaken => {
                "Another program holds that port; pick another for the API on this network"
            }
            Self::NetworkStoreFailed => {
                "Whether the API is open to this network couldn't be saved; nothing was changed"
            }
            #[cfg(not(target_os = "macos"))]
            Self::FarDevice => "Only computers on this computer's own network may reach the engine",
            #[cfg(target_os = "macos")]
            Self::FarDevice => "Only computers on this Mac's own network may reach the engine",
            Self::RemoteOff => "The phone remote is off; turn it on first",
            Self::PhoneNotFound => "No paired phone has that id",
            _ => "The phone remote's settings couldn't be saved; nothing was changed",
        }
    }

    const fn follow_title(self) -> &'static str {
        match self {
            #[cfg(not(target_os = "macos"))]
            Self::Following => {
                "This computer is following its main computer; take over first to run the screens here"
            }
            #[cfg(target_os = "macos")]
            Self::Following => {
                "This Mac is following its main computer; take over first to run the screens here"
            }
            #[cfg(not(target_os = "macos"))]
            Self::FollowOff => "This computer isn't a backup; follow a main computer first",
            #[cfg(target_os = "macos")]
            Self::FollowOff => "This Mac isn't a backup; follow a main computer first",
            Self::FollowRefused => {
                "The main computer didn't take that key, or the key can do more than watch; nothing was changed"
            }
            #[cfg(not(target_os = "macos"))]
            Self::FollowUnreachable => {
                "The main computer couldn't be reached or gave an answer this computer can't read; nothing was changed"
            }
            #[cfg(target_os = "macos")]
            Self::FollowUnreachable => {
                "The main computer couldn't be reached or gave an answer this Mac can't read; nothing was changed"
            }
            _ => "The backup settings couldn't be saved; nothing was changed",
        }
    }

    fn busy_title(self) -> &'static str {
        match self {
            Self::MediaBusy => {
                "As many files as the engine takes at once are arriving; try again shortly"
            }
            Self::BibleBusy => "Another translation is being imported; try again once it finishes",
            Self::ProPresenterBusy => {
                "As many ProPresenter connections are open as the engine keeps; close one in Companion"
            }
            _ => "Another layout preview is being drawn; try again shortly",
        }
    }

    #[must_use]
    #[allow(clippy::too_many_lines)]
    pub fn title(self) -> &'static str {
        match self {
            Self::Unauthorized => "A valid bearer token is required",
            Self::ScopeMissing => "The token doesn't hold the scope this needs",
            Self::AiNotArmed => {
                "An assistant can run the screens only while a person has let AI run them"
            }
            Self::PeopleOnly => "Only a person's token can do this, never an assistant's",
            Self::ForeignHost => "The Host header must be this engine's own loopback address",
            Self::BrowserRequest => "Browser requests are not accepted",
            Self::InvalidRequest => "The request doesn't match the API schema",
            Self::UnsupportedMediaType => "The body must be application/json",
            Self::BodyTooLarge => "The body is larger than the engine accepts",
            Self::NotFound => "No such route",
            Self::MethodNotAllowed => "This route doesn't take that method",
            Self::RendererTimeout => "The renderer didn't answer in time; nothing was changed",
            Self::ShuttingDown => "The engine is shutting down",
            Self::FrameFailed => "The frame couldn't be captured",
            Self::StillMoving => "The screen is still moving to the next slide; ask again shortly",
            Self::TokenStoreFailed => "The token file couldn't be saved; nothing was changed",
            Self::ThemeNotFound => "No theme has that id",
            Self::ThemeExists => "A theme already has that id; nothing was changed",
            Self::ThemeReadOnly => "The starter themes can't be changed or deleted",
            Self::LibraryFull => "The library holds as many themes as it can; delete one first",
            Self::ThemeStoreFailed => "The theme file couldn't be saved; nothing was changed",
            Self::SongNotFound => "No song has that id",
            Self::BibleNotFound => "No Bible translation has that id",
            Self::PassageNotFound => "That translation has no such passage",
            Self::MediaNotFound => "No video, image or presentation has that id",
            Self::SlideNotFound => "The cue has no slide with that number",
            Self::LastSlide => "Nothing comes after the live slide",
            Self::SongExists => "A song already has that id; nothing was changed",
            Self::SongStoreFailed => "The song library couldn't be saved; nothing was changed",
            Self::PlaylistNotFound => "No playlist has that id",
            Self::PlaylistExists => "A playlist already has that id; nothing was changed",
            Self::PlaylistStoreFailed => "The playlists couldn't be saved; nothing was changed",
            Self::MediaExists => "A media item already has that id; nothing was changed",
            Self::MediaFull => "The media library holds as many items as it can; delete one first",
            Self::MediaUnreadable => "The file isn't a video or image LivePresenter can read",
            Self::MediaToolsMissing => "This engine has no LGPL FFmpeg to read media with",
            Self::MediaStoreFailed => "The media library couldn't be saved; nothing was changed",
            Self::BibleFileRejected => "The file isn't a Bible translation this engine reads",
            Self::BibleExists => "A translation already has that id; nothing was changed",
            Self::BibleLibraryFull => {
                "There are as many translations as there can be; delete one first"
            }
            Self::BibleStoreFailed => "The translation couldn't be saved; nothing was changed",
            Self::MediaBusy | Self::BibleBusy | Self::PreviewBusy | Self::ProPresenterBusy => {
                self.busy_title()
            }
            Self::RemotePortTaken
            | Self::RemoteStoreFailed
            | Self::RemoteOff
            | Self::PhoneNotFound
            | Self::NetworkPortTaken
            | Self::NetworkStoreFailed
            | Self::FarDevice => self.remote_title(),
            Self::Following
            | Self::FollowOff
            | Self::FollowRefused
            | Self::FollowUnreachable
            | Self::FollowStoreFailed => self.follow_title(),
            Self::NoVideoLive => "No video is live; cue one first",
            Self::MessageNotFound => "No message has that id",
            Self::MessageExists => "A message already has that id; nothing was changed",
            Self::MessageLibraryFull => {
                "There are as many messages as there can be; delete one first"
            }
            Self::MessageStoreFailed => "The messages couldn't be saved; nothing was changed",
            Self::TimerNotFound => "No timer has that id",
            Self::TimerExists => "A timer already has that id; nothing was changed",
            Self::TimerLibraryFull => "There are as many timers as there can be; delete one first",
            Self::TimerStoreFailed => "The timers couldn't be saved; nothing was changed",
            Self::TimerCantHold | Self::BibleBundled => self.refused_title(),
            Self::MacroNotFound => "No macro has that id",
            Self::MacroExists => "A macro already has that id; nothing was changed",
            Self::MacroLibraryFull => "There are as many macros as there can be; delete one first",
            Self::MacroStoreFailed => "The macros couldn't be saved; nothing was changed",
            Self::MacroStopped => "The macro stopped part way; the commands before it stay done",
            Self::LayoutNotFound => "No layout has that id",
            Self::LayoutExists => "A layout already has that id; nothing was changed",
            Self::LayoutLibraryFull => "The layouts are as many as can be kept; delete one first",
            Self::LayoutStoreFailed => "The layouts couldn't be saved; nothing was changed",
            Self::StageLayoutNotFound => "No stage layout has that id",
            Self::StageLayoutExists => "A stage layout already has that id; nothing was changed",
            Self::StageLayoutLibraryFull => {
                "The stage layouts are as many as can be kept; delete one first"
            }
            Self::StageLayoutStoreFailed => {
                "The stage layouts couldn't be saved; nothing was changed"
            }
            Self::LookNotFound => "No look has that id",
            Self::PropNotUp => "That prop isn't up; nothing was changed",
            Self::PropsFull => "As many props are up as can be; take one down first",
            Self::Recording => "A recording is already going; stop it first",
            Self::NotRecording => "Nothing is recording",
            Self::RecordFailed => "The recording couldn't start; nothing is recording",
            Self::Streaming => "A stream is already going; stop it first",
            Self::NotStreaming => "Nothing is streaming",
            Self::NoStreamDestination => "No server and stream key are set to stream to",
            Self::StreamFailed => "The stream couldn't start or its key couldn't be kept",
            Self::LookExists => "A look already has that id; nothing was changed",
            Self::LookLibraryFull => "The looks are as many as can be kept; delete one first",
            Self::LookStoreFailed => "The looks couldn't be saved; nothing was changed",
            Self::SettingsStoreFailed => "The settings couldn't be saved; nothing was changed",
            Self::BackupNotFound
            | Self::BackupInvalid
            | Self::BackupFailed
            | Self::BundleIncomplete
            | Self::BundleTooLarge
            | Self::BundleInvalid => self.copy_title(),
            Self::DecklinkChoiceRefused
            | Self::DecklinkFailed
            | Self::DecklinkUnfinished
            | Self::DecklinkStoreFailed
            | Self::NdiChoiceRefused
            | Self::NdiUnavailable
            | Self::NdiStoreFailed
            | Self::DisplayNotFound => self.output_title(),
            Self::SyncOn
            | Self::SyncOff
            | Self::SyncFolderRefused
            | Self::SyncWrongCode
            | Self::SyncStoreFailed => self.sync_title(),
            Self::SongLibraryFull
            | Self::PlaylistLibraryFull
            | Self::MediaNotMissing
            | Self::MediaArriving
            | Self::PlaceholderCue
            | Self::HeaderCue
            | Self::PlanningCenterOff
            | Self::PlanningCenterRefused
            | Self::PlanningCenterUnreachable
            | Self::PlanningCenterStoreFailed => self.library_title(),
            Self::AudioFailed
            | Self::AudioNoOutput
            | Self::AudioNoInput
            | Self::AudioListFailed => self.audio_title(),
            Self::InputNotConnected | Self::InputFailed | Self::InputListFailed => {
                self.input_title()
            }
        }
    }

    const fn library_title(self) -> &'static str {
        match self {
            Self::SongLibraryFull => {
                "The song library is as large as it can be; delete a song first"
            }
            Self::PlaylistLibraryFull => {
                "There are as many playlists as there can be; delete one first"
            }
            Self::MediaNotMissing => {
                "That media item is in the library; only a missing one is relinked"
            }
            Self::MediaArriving => {
                "That picture or video is still arriving from the shared library; the rest of the playlist goes live meanwhile"
            }
            Self::PlaceholderCue => {
                "That item has nothing in the library yet; add its song or slides, then bring the plan or playlist in again"
            }
            Self::HeaderCue => "A header divides the playlist and has no slides to show",
            Self::PlanningCenterOff => {
                "This engine isn't connected to Planning Center; connect it in Setup first"
            }
            Self::PlanningCenterRefused => {
                "Planning Center didn't accept that token; check its application id and secret"
            }
            Self::PlanningCenterUnreachable => {
                "Planning Center couldn't be reached or gave an answer the engine can't read; try again shortly"
            }
            _ => "The Planning Center token couldn't be saved; nothing was changed",
        }
    }

    const fn refused_title(self) -> &'static str {
        match self {
            Self::TimerCantHold => {
                "A time-of-day timer counts to its time and can't be held; reset it to take it away"
            }
            _ => "That translation comes with LivePresenter and can't be replaced or deleted",
        }
    }

    const fn input_title(self) -> &'static str {
        match self {
            Self::InputNotConnected => {
                "That camera or capture card isn't connected; nothing was changed"
            }
            Self::InputFailed => "The camera or capture card didn't start; the screens show black",
            #[cfg(not(target_os = "macos"))]
            _ => "Couldn't read this computer's cameras and capture cards",
            #[cfg(target_os = "macos")]
            _ => "Couldn't read this Mac's cameras and capture cards",
        }
    }

    const fn audio_title(self) -> &'static str {
        match self {
            #[cfg(not(target_os = "macos"))]
            Self::AudioNoOutput => {
                "This computer has no sound output with that device id; nothing was changed"
            }
            #[cfg(target_os = "macos")]
            Self::AudioNoOutput => {
                "This Mac has no sound output with that device id; nothing was changed"
            }
            #[cfg(not(target_os = "macos"))]
            Self::AudioNoInput => {
                "This computer has no sound input with that device id; nothing was changed"
            }
            #[cfg(target_os = "macos")]
            Self::AudioNoInput => {
                "This Mac has no sound input with that device id; nothing was changed"
            }
            #[cfg(not(target_os = "macos"))]
            Self::AudioListFailed => "Couldn't read this computer's sound devices.",
            #[cfg(target_os = "macos")]
            Self::AudioListFailed => "Couldn't read this Mac's sound devices.",
            _ => "The music couldn't start; anything already playing plays on",
        }
    }

    const fn sync_title(self) -> &'static str {
        match self {
            Self::SyncOn => "This engine already shares a library; leave it first",
            Self::SyncOff => "This engine doesn't share a library",
            Self::SyncFolderRefused => {
                "That folder can't hold a shared library, or doesn't hold one; nothing was changed"
            }
            Self::SyncWrongCode => "That isn't the library's code; nothing was changed",
            _ => "The sync settings couldn't be saved; nothing was changed",
        }
    }

    const fn copy_title(self) -> &'static str {
        match self {
            Self::BackupNotFound => "No backup has that id",
            Self::BackupInvalid => "The backup can't be restored; nothing was changed",
            Self::BackupFailed => "The backup couldn't be taken or restored",
            Self::BundleIncomplete => {
                "The playlist names a song or media item the library doesn't hold; relink or remove it first"
            }
            Self::BundleTooLarge => "The playlist's media is more than a bundle holds, 4 GB",
            _ => "That isn't a bundle this LivePresenter can import",
        }
    }

    const fn output_title(self) -> &'static str {
        match self {
            Self::DecklinkChoiceRefused => {
                "The DeckLink card or output can't take that change; nothing was changed"
            }
            Self::DecklinkFailed => {
                "The DeckLink card couldn't make that change; nothing was changed"
            }
            Self::DecklinkUnfinished => {
                "The DeckLink card hasn't finished that change; it may still go through"
            }
            Self::DecklinkStoreFailed => {
                "The DeckLink settings couldn't be saved; nothing was changed"
            }
            Self::NdiUnavailable => {
                "The NDI runtime isn't installed or didn't load; nothing was changed"
            }
            Self::NdiStoreFailed => "The NDI settings couldn't be saved; nothing was changed",
            #[cfg(not(target_os = "macos"))]
            Self::DisplayNotFound => {
                "This computer has no display with that id; see livepresenter screens displays"
            }
            #[cfg(target_os = "macos")]
            Self::DisplayNotFound => {
                "This Mac has no display with that id; see livepresenter screens displays"
            }
            _ => "Those NDI source names can't be used; nothing was changed",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
pub struct Problem {
    #[serde(rename = "type")]
    pub problem_type: String,
    pub title: String,
    pub status: u16,
    pub detail: String,
    pub code: ProblemCode,
}

impl Problem {
    pub const CONTENT_TYPE: &str = "application/problem+json";

    #[must_use]
    pub fn new(code: ProblemCode, detail: impl Into<String>) -> Self {
        let name: &'static str = code.into();
        Self {
            problem_type: format!("urn:livepresenter:problem:{name}"),
            title: code.title().to_owned(),
            status: code.status(),
            detail: detail.into(),
            code,
        }
    }
}

/// The one way the engine and MCP server say why JSON doesn't fit a request: serde's message with the parts that
/// quote the body cut out, so a refusal never carries control, bidi or invisible characters, or
/// anything else the caller sent.
#[must_use]
pub fn json_fault(error: &serde_json::Error) -> String {
    const QUOTING: [&str; 5] = [
        "unknown field",
        "unknown variant",
        "invalid type",
        "invalid value",
        "invalid length",
    ];
    let full = error.to_string();
    let at = format!(" at line {} column {}", error.line(), error.column());
    let message = full.strip_suffix(&at).unwrap_or(&full);
    let quoting = QUOTING.iter().find(|start| message.starts_with(*start));
    let detail = match quoting {
        Some(start)
            if message.ends_with("there are no fields")
                || message.ends_with("there are no variants") =>
        {
            (*start).to_owned()
        }
        Some(start) => message
            .rfind(", expected ")
            .and_then(|tail| message.get(tail..))
            .map_or_else(|| (*start).to_owned(), |tail| format!("{start}{tail}")),
        None => message.to_owned(),
    };
    let safe = detail.chars().count() <= 300
        && !detail
            .chars()
            .any(|c| c.is_control() || crate::hides_or_reorders(c));
    let detail = match (safe, quoting) {
        (true, _) => detail.as_str(),
        (false, Some(start)) => start,
        (false, None) => "the JSON doesn't fit this request",
    };
    if error.line() == 0 {
        return detail.to_owned();
    }
    format!("{detail}{at}")
}
