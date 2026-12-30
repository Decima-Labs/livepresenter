#![forbid(unsafe_code)]
//! The one schema every client and the engine share. The Rust types here are the source of
//! truth; `schema/openapi.json` is generated from them and checked for drift.

/// The largest request body the engine takes, where a route sets no larger one of its own.
pub const BODY_MAX_BYTES: usize = 64 * 1024;

/// The largest whole song or playlist the engine takes; a song holds the look of its every slide.
pub const LIBRARY_BODY_MAX_BYTES: usize = 4 * 1024 * 1024;

pub mod audio;
pub mod auth;
pub mod backups;
pub mod bible;
pub mod bundles;
mod chordpro;
#[cfg(feature = "client")]
pub mod client;
pub mod command;
pub mod devices;
pub mod displays;
pub mod duplicates;
pub mod follow;
pub mod inputs;
pub mod layouts;
pub mod library;
pub mod looks;
pub mod lower_thirds;
pub mod macros;
pub mod messages;
pub mod midi;
pub mod network;
pub mod openapi;
#[cfg(feature = "client")]
pub mod picture_folder;
pub mod planning_center;
pub mod playlist_templates;
pub mod playlists;
pub mod problem;
pub mod propresenter;
pub mod props;
pub mod record;
pub mod remote;
pub mod screen_looks;
pub mod screens;
pub mod settings;
pub mod singer;
pub mod song_find;
pub mod songs;
pub mod songselect;
pub mod stage;
pub mod stage_layouts;
pub mod stream;
pub mod sync;
pub mod theme;
pub mod timers;
pub mod usage;
pub mod xml;

use std::borrow::Cow;

pub use auth::{
    AGENT_TOKEN, AgentScope, AiArm, ArmRequest, Grant, Me, MintedToken, NewToken, TokenInfo,
    TokenKind, TokenList, TokenName,
};
pub use command::{
    AllLayers, ArmedScope, Back, Clear, ClearLayer, ClearLayers, Command, Kind, LiveCmd, Next,
    Pause, Play, Scope, Seek, SetBackground, SetLoop, ShowCue, ShowText, Stop,
};
pub use devices::{
    DeckLinkAudience, DeckLinkAudienceChoice, DeckLinkCard, DeckLinkHealth, DeckLinkMode,
    DeckLinkOutput, DeckLinkOverlay, DeckLinkOverlayChoice, DeckLinkProfile, DeckLinkProfileChoice,
    DeckLinkReport, DeckLinkStatus, Duplex, Keying, NDI_NAME_MAX_BYTES, NDI_NAME_MAX_CHARS,
    NDI_NAME_RULE, NdiChoice, NdiFeed, NdiRuntime, NdiSender, NdiStatus, PixelFormat, Profile,
    Reference, VideoConnection, ndi_name_fault, ndi_name_key,
};
pub use problem::{Problem, ProblemCode};
use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::{Deserialize, Serialize};
pub use theme::{FontList, FontName, Theme, ThemeFile, ThemeFileFormat, ThemeId, ThemeList};

pub const PRODUCT_NAME: &str = "LivePresenter";
/// Set to 1 and no program of ours opens a window or a Dock icon: the verify loops set it.
pub const HEADLESS_ENV: &str = "LIVEPRESENTER_HEADLESS";
pub const API_VERSION: u32 = 1;

pub mod routes {
    pub const HEALTH: &str = "/v1/health";
    pub const LIVE: &str = "/v1/live";
    pub const COMMANDS: &str = "/v1/commands";
    pub const AUDIENCE_FRAME: &str = "/v1/screens/audience/frame.png";
    pub const STAGE: &str = "/v1/screens/stage";
    pub const STAGE_FRAME: &str = "/v1/screens/stage/frame.png";
    pub const STAGE_PREVIEW: &str = "/v1/screens/stage/preview.png";
    pub const STREAM_FRAME: &str = "/v1/screens/stream/frame.png";
    pub const SCREEN_PATTERN: &str = "/v1/screens/{screen}/pattern";
    pub const SCREENS_IDENTIFY: &str = "/v1/screens/identify";
    pub const SCREEN_DISPLAYS: &str = "/v1/screens/displays";
    pub const AUDIO: &str = "/v1/audio";
    pub const AUDIO_PLAY: &str = "/v1/audio/play";
    pub const AUDIO_STOP: &str = "/v1/audio/stop";
    pub const AUDIO_PAUSE: &str = "/v1/audio/pause";
    pub const AUDIO_OUTPUT: &str = "/v1/audio/output";
    pub const INPUTS: &str = "/v1/inputs";
    pub const INPUT_ACCESS: &str = "/v1/inputs/access";
    pub const OPENAPI: &str = "/v1/openapi.json";
    pub const AI_ARM: &str = "/v1/live/ai-arm";
    pub const TOKENS: &str = "/v1/auth/tokens";
    pub const ME: &str = "/v1/auth/me";
    pub const TOKEN: &str = "/v1/auth/tokens/{id}";
    pub const DECKLINK: &str = "/v1/devices/decklink";
    pub const DECKLINK_AUDIENCE: &str = "/v1/devices/decklink/audience";
    pub const DECKLINK_OVERLAY: &str = "/v1/devices/decklink/overlay";
    pub const DECKLINK_PROFILE: &str = "/v1/devices/decklink/profile";
    pub const NDI: &str = "/v1/devices/ndi";
    pub const RECORD: &str = "/v1/record";
    pub const RECORD_FOLDER: &str = "/v1/record/folder";
    pub const STREAM: &str = "/v1/stream";
    pub const STREAM_DESTINATION: &str = "/v1/stream/destination";
    pub const THEMES: &str = "/v1/library/themes";
    pub const FONTS: &str = "/v1/library/fonts";
    pub const THEME: &str = "/v1/library/themes/{id}";
    pub const SONGS: &str = "/v1/library/songs";
    pub const SONG: &str = "/v1/library/songs/{id}";
    pub const SONG_FIND: &str = "/v1/library/song-find";
    pub const SONG_DUPLICATES: &str = "/v1/library/song-duplicates";
    pub const SONG_MERGE: &str = "/v1/library/song-merge";
    pub const SONG_MERGE_UNDO: &str = "/v1/library/song-merge/undo";
    pub const SONGSELECT_IMPORT: &str = "/v1/library/imports/songselect";
    pub const PROPRESENTER_IMPORT: &str = "/v1/library/imports/propresenter";
    pub const PLAYLISTS: &str = "/v1/library/playlists";
    pub const PLAYLIST: &str = "/v1/library/playlists/{id}";
    pub const PLAYLIST_ITEMS: &str = "/v1/library/playlists/{id}/items";
    pub const PLAYLIST_ITEM: &str = "/v1/library/playlists/{id}/items/{at}";
    pub const PLAYLIST_MOVE: &str = "/v1/library/playlists/{id}/move";
    pub const PLAYLIST_FOLDER: &str = "/v1/library/playlists/{id}/folder";
    pub const PLAYLIST_NAME: &str = "/v1/library/playlists/{id}/name";
    pub const PLAYLIST_THEME: &str = "/v1/library/playlists/{id}/theme";
    pub const PLAYLIST_BUNDLE: &str = "/v1/library/playlists/{id}/bundle";
    pub const PLAYLIST_TEMPLATES: &str = "/v1/library/playlist-templates";
    pub const PLAYLIST_TEMPLATE: &str = "/v1/library/playlist-templates/{id}";
    pub const PLAYLIST_TEMPLATE_SAVE: &str = "/v1/library/playlists/{id}/template";
    pub const PLAYLIST_TEMPLATE_USE: &str = "/v1/library/playlist-templates/{id}/playlist";
    pub const BUNDLES: &str = "/v1/library/bundles";
    pub const USAGE: &str = "/v1/library/usage";
    pub const BIBLES: &str = "/v1/library/bibles";
    pub const BIBLE: &str = "/v1/library/bibles/{id}";
    pub const BIBLE_LOOKUP: &str = "/v1/library/bibles/{id}/lookup";
    pub const BIBLE_SEARCH: &str = "/v1/library/bibles/{id}/search";
    pub const MEDIA: &str = "/v1/library/media";
    pub const MEDIA_ITEM: &str = "/v1/library/media/{id}";
    pub const MEDIA_VOLUME: &str = "/v1/library/media/{id}/volume";
    pub const MEDIA_FOLDER: &str = "/v1/library/media/{id}/folder";
    pub const MEDIA_NAME: &str = "/v1/library/media/{id}/name";
    pub const MEDIA_SWAP: &str = "/v1/library/media/{id}/swap";
    pub const MEDIA_SETTINGS: &str = "/v1/library/media/{id}/settings";
    pub const MEDIA_THUMBNAIL: &str = "/v1/library/media/{id}/thumbnail.png";
    pub const USES: &str = "/v1/library/{shelf}/{id}/uses";
    pub const MISSING_MEDIA: &str = "/v1/library/missing-media";
    pub const MEDIA_RELINK: &str = "/v1/library/media-relink";
    pub const SLIDES: &str = "/v1/library/slides";
    pub const MESSAGES: &str = "/v1/library/messages";
    pub const MESSAGE: &str = "/v1/library/messages/{id}";
    pub const TIMERS: &str = "/v1/library/timers";
    pub const TIMER: &str = "/v1/library/timers/{id}";
    pub const MACROS: &str = "/v1/library/macros";
    pub const MACRO: &str = "/v1/library/macros/{id}";
    pub const LAYOUTS: &str = "/v1/library/layouts";
    pub const LAYOUT: &str = "/v1/library/layouts/{id}";
    pub const LAYOUT_PREVIEW: &str = "/v1/library/layout-preview";
    pub const STAGE_LAYOUTS: &str = "/v1/library/stage-layouts";
    pub const STAGE_LAYOUT: &str = "/v1/library/stage-layouts/{id}";
    pub const LOOKS: &str = "/v1/library/looks";
    pub const LOOK: &str = "/v1/library/looks/{id}";
    pub const SETTINGS: &str = "/v1/settings";
    pub const REMOTE: &str = "/v1/remote";
    pub const REMOTE_PAIR: &str = "/v1/remote/pair";
    pub const REMOTE_PHONE: &str = "/v1/remote/phones/{id}";
    pub const NETWORK: &str = "/v1/network";
    pub const MIDI: &str = "/v1/midi";
    pub const SINGER: &str = "/v1/singer";
    pub const SINGER_HEARD: &str = "/v1/singer/heard";
    pub const SINGER_SWITCH: &str = "/v1/singer/switch";
    pub const FOLLOW: &str = "/v1/follow";
    pub const FOLLOW_TAKE_OVER: &str = "/v1/follow/take-over";
    pub const FOLLOW_RESUME: &str = "/v1/follow/resume";
    pub const BACKUPS: &str = "/v1/backups";
    pub const BACKUP_RESTORE: &str = "/v1/backups/restore";
    pub const SYNC: &str = "/v1/sync";
    pub const SYNC_CREATE: &str = "/v1/sync/create";
    pub const SYNC_JOIN: &str = "/v1/sync/join";
    pub const SYNC_NOW: &str = "/v1/sync/now";
    pub const SYNC_CODE: &str = "/v1/sync/code";
    pub const PLANNING_CENTER: &str = "/v1/planning-center";
    pub const PLANNING_CENTER_CONNECT: &str = "/v1/planning-center/connect";
    pub const PLANNING_CENTER_PLANS: &str = "/v1/planning-center/plans";
    pub const PLANNING_CENTER_IMPORT: &str = "/v1/planning-center/import";
    pub const PLANNING_CENTER_LINKS: &str = "/v1/planning-center/links";
    pub const PLANNING_CENTER_SYNC: &str = "/v1/planning-center/sync";
    pub const PLANNING_CENTER_LIVE: &str = "/v1/planning-center/live";
    pub const PLANNING_CENTER_FILL: &str = "/v1/planning-center/fill";
}

pub mod home {
    use std::path::PathBuf;

    pub const ENGINE_FILE: &str = "engine.json";
    pub const TOKEN_FILE: &str = "api-token";
    pub const TOKENS_FILE: &str = "tokens.json";
    pub const THEMES_FILE: &str = "themes.json";
    pub const SONGS_FILE: &str = "songs.json";
    pub const PLAYLISTS_FILE: &str = "playlists.json";
    pub const PLAYLIST_TEMPLATES_FILE: &str = "playlist-templates.json";
    pub const USAGE_FILE: &str = "usage.json";
    pub const SONG_MERGES_FILE: &str = "song-merges.json";
    pub const MEDIA_FILE: &str = "media.json";
    pub const MESSAGES_FILE: &str = "messages.json";
    pub const TIMERS_FILE: &str = "timers.json";
    pub const MACROS_FILE: &str = "macros.json";
    pub const LAYOUTS_FILE: &str = "layouts.json";
    pub const STAGE_LAYOUTS_FILE: &str = "stage-layouts.json";
    pub const LOOKS_FILE: &str = "looks.json";
    pub const DECKLINK_FILE: &str = "decklink.json";
    pub const NDI_FILE: &str = "ndi.json";
    pub const SETTINGS_FILE: &str = "settings.json";
    pub const REMOTE_FILE: &str = "remote.json";
    pub const NETWORK_FILE: &str = "network.json";
    pub const MIDI_FILE: &str = "midi.json";
    pub const FOLLOW_FILE: &str = "follow.json";
    pub const SOUND_FILE: &str = "sound.json";
    pub const SINGER_FILE: &str = "singer.json";
    /// Where the speech model is kept once it has come down.
    pub const SPEECH_DIR: &str = "speech";
    pub const DISPLAYS_FILE: &str = "displays.json";
    pub const BACKUPS_DIR: &str = "backups";
    pub const SYNC_FILE: &str = "sync.json";
    pub const SYNC_STATE_FILE: &str = "sync-state.json";
    pub const PLANNING_CENTER_FILE: &str = "planning-center.json";
    pub const PLANNING_CENTER_LINKS_FILE: &str = "planning-center-links.json";
    pub const MEDIA_DIR: &str = "media";
    pub const LOCK_FILE: &str = "engine.lock";
    /// What the screens show, kept as it changes until the engine stops on purpose so a crashed one puts it back.
    pub const LIVE_FILE: &str = "live.json";
    /// The recording going, kept while it goes so an engine that crashes mid-service records on in a new file.
    pub const RECORDING_FILE: &str = "recording.json";
    /// The folder chosen for recordings.
    pub const RECORD_FOLDER_FILE: &str = "record-folder.json";
    /// The stream going, written again every few seconds it is live so an engine that crashes mid-service streams on.
    pub const STREAMING_FILE: &str = "streaming.json";

    #[must_use]
    pub fn default_dir() -> Option<PathBuf> {
        dirs::data_dir().map(|dir| dir.join(super::PRODUCT_NAME))
    }
}

pub const SLIDE_TEXT_MAX_CHARS: usize = 2000;

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct SlideText(String);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum SlideTextError {
    #[error("slide text is longer than {SLIDE_TEXT_MAX_CHARS} characters")]
    TooLong,
    #[error("slide text holds a control character other than a newline or tab")]
    ControlCharacter,
    #[error("slide text holds an invisible character that reorders or hides words: U+{0:04X}")]
    InvisibleFormatting(u32),
}

impl SlideText {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl TryFrom<String> for SlideText {
    type Error = SlideTextError;

    fn try_from(text: String) -> Result<Self, Self::Error> {
        if text.chars().count() > SLIDE_TEXT_MAX_CHARS {
            return Err(SlideTextError::TooLong);
        }
        if text
            .chars()
            .any(|c| c.is_control() && c != '\n' && c != '\t')
        {
            return Err(SlideTextError::ControlCharacter);
        }
        if let Some(c) = text.chars().find(|&c| hides_or_reorders(c)) {
            return Err(SlideTextError::InvisibleFormatting(u32::from(c)));
        }
        // One selector picks a glyph's form and one joiner links two glyphs; a run of them,
        // even alternating, spells out hidden bytes. A joiner may follow a selector, as in ❤️‍🔥.
        if let Some((_, c)) = text.chars().zip(text.chars().skip(1)).find(|&(a, b)| {
            (selects_variation(a) || joins(a))
                && (selects_variation(b) || joins(b))
                && !(selects_variation(a) && joins(b))
        }) {
            return Err(SlideTextError::InvisibleFormatting(u32::from(c)));
        }
        Ok(Self(text))
    }
}

fn joins(c: char) -> bool {
    matches!(c, '\u{200C}' | '\u{200D}')
}

/// Whether the text draws anything, so a name or a value can't be made of spaces, joiners and
/// selectors alone.
#[must_use]
pub fn shows_something(text: &str) -> bool {
    text.chars()
        .any(|c| !c.is_whitespace() && !selects_variation(c) && !joins(c))
}

fn selects_variation(c: char) -> bool {
    matches!(c, '\u{180B}'..='\u{180F}' | '\u{FE00}'..='\u{FE0F}' | '\u{E0100}'..='\u{E01EF}')
}

/// The format and filler characters that draw nothing yet hide, smuggle or reorder words.
/// Joiners U+200C and U+200D and a single variation selector stay, because emoji and many
/// scripts need them.
#[must_use]
pub fn hides_or_reorders(c: char) -> bool {
    matches!(
        c,
        '\u{00AD}'
            | '\u{034F}'
            | '\u{0600}'..='\u{0605}'
            | '\u{061C}'
            | '\u{06DD}'
            | '\u{070F}'
            | '\u{0890}'..='\u{0891}'
            | '\u{08E2}'
            | '\u{115F}'
            | '\u{1160}'
            | '\u{17B4}'
            | '\u{17B5}'
            | '\u{180E}'
            | '\u{200B}'
            | '\u{200E}'
            | '\u{200F}'
            | '\u{2028}'..='\u{202E}'
            | '\u{2060}'..='\u{206F}'
            | '\u{2800}'
            | '\u{3164}'
            | '\u{FEFF}'
            | '\u{FFA0}'
            | '\u{FFF9}'..='\u{FFFC}'
            | '\u{FFFE}'
            | '\u{FFFF}'
            | '\u{110BD}'
            | '\u{110CD}'
            | '\u{13430}'..='\u{1343F}'
            | '\u{1BCA0}'..='\u{1BCA3}'
            | '\u{1D173}'..='\u{1D17A}'
            | '\u{E0000}'..='\u{E007F}'
    )
}

impl From<SlideText> for String {
    fn from(text: SlideText) -> Self {
        text.0
    }
}

impl JsonSchema for SlideText {
    fn schema_name() -> Cow<'static, str> {
        "SlideText".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "maxLength": SLIDE_TEXT_MAX_CHARS,
            "description": "Slide words. Newlines and tabs are the only control characters allowed, and bidi overrides, isolates and marks, line separators, zero-width spaces, soft hyphens, tag characters, other invisible format characters and runs of variation selectors and joiners are refused."
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "type", rename_all = "snake_case", deny_unknown_fields)]
// One Live is held at a time, so a small Nothing saves nothing, and a boxed slide would stop
// the engine matching on what is inside it.
#[allow(clippy::large_enum_variant)]
pub enum Live {
    #[default]
    Nothing,
    Text {
        text: SlideText,
        theme: ThemeId,
        /// The layout the words are placed in; absent when they fill the theme's margins.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        layout: Option<library::LayoutId>,
    },
    /// One slide of a song, passage or media item.
    Cue {
        cue: library::Cue,
        index: u32,
        slide: library::Slide,
        /// The playlist place it went up from; absent when it went up on its own.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        from: Option<Box<library::PlaylistPlace>>,
    },
}

impl Live {
    /// Whether words are live, rather than a picture, video or camera, or nothing.
    #[must_use]
    pub fn has_words(&self) -> bool {
        match self {
            Self::Nothing => false,
            Self::Text { .. } => true,
            Self::Cue { slide, .. } => matches!(
                slide,
                library::Slide::Text { .. } | library::Slide::Layout { .. }
            ),
        }
    }

    /// The live slide's own background.
    #[must_use]
    pub fn background(&self) -> Option<&library::MediaId> {
        match self {
            Self::Cue {
                slide: library::Slide::Text { background, .. },
                ..
            } => background.as_ref(),
            Self::Cue { .. } | Self::Text { .. } | Self::Nothing => None,
        }
    }

    /// The command that puts the live cue up as it is; none for words shown on their own.
    #[must_use]
    pub fn show_cue(&self) -> Option<ShowCue> {
        let Self::Cue {
            cue, index, from, ..
        } = self
        else {
            return None;
        };
        Some(ShowCue {
            cue: cue.clone(),
            slide: *index,
            from: from.as_deref().cloned(),
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct State {
    pub live: Live,
    /// The picture or video put behind the live words in place of the slide's own background, by
    /// `POST /v1/live/set-background`; absent while the slide's own shows.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub background: Option<library::MediaId>,
    /// Where the live video is; present only while a video is live.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video: Option<Playback>,
    /// The message shown over what is live; present only while one is up.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub message: Option<messages::ShownMessage>,
    /// The top prop above the slides; present only while one is up.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prop: Option<props::ShownProp>,
    /// Every prop above the slides, bottom to top.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub props: Vec<props::ShownProp>,
    /// The lower third on the stream, and the audience screen if asked; present only while one is up.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lower_third: Option<lower_thirds::ShowLowerThird>,
    /// The timers that have been started, as the stage shows them; present only while one is.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub timers: Vec<timers::TimerReading>,
    /// What each screen shows, whether they are frozen and the note for the stage; absent while
    /// every screen shows everything, unfrozen, with no note.
    #[serde(default, skip_serializing_if = "screens::Screens::is_default")]
    pub screens: screens::Screens,
    /// How loud the sound going out is, walk-in music and video sound together; absent while
    /// nothing louder than -60 dBFS has gone out in the last quarter second.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sound: Option<SoundLevel>,
    /// The walk-in music and where it is; present only while a track is playing or held.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio: Option<audio::AudioStatus>,
    /// The playlist's sound item that Next or Back last landed on, with the slide before
    /// it still up, so the following step goes on from it; absent once something else goes live.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub landed: Option<library::PlaylistPlace>,
    /// The camera or NDI source that stopped sending while it was live, as it went up. It goes back
    /// up once it sends again, unless something else goes live or the screens are cleared first.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lost_input: Option<ShowCue>,
    /// The last macro an item or slide set off that didn't finish; absent while all have.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub macro_stopped: Option<macros::MacroStopped>,
}

impl State {
    /// What shows behind the live words: the background put there, or else the slide's own.
    #[must_use]
    pub fn backdrop(&self) -> Option<&library::MediaId> {
        self.background.as_ref().or_else(|| self.live.background())
    }
}

/// The sound going out, for a level meter.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SoundLevel {
    /// Its loudest sample in the last tenth of a second or so, in dBFS: -60 to 0.
    pub peak_db: i8,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Playback {
    pub playing: bool,
    /// How far into the video the frame on screen is, in milliseconds.
    pub position_ms: u64,
    /// The video starts again from its first frame when it ends, rather than stopping; see
    /// `POST /v1/live/set-loop`.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub looping: bool,
    /// The loop dissolves from the last frame into the first.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub soft_loop: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Health {
    pub product: String,
    pub api_version: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct EngineFile {
    pub port: u16,
    pub pid: u32,
}
