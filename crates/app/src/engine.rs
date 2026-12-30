//! The operator UI's only way to the engine: the public HTTP API, through the same client the CLI
//! uses. The web view can't open connections of its own, and never sees the token.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::collections::{BTreeSet, HashMap};
use std::io::Write as _;
use std::os::unix::fs::OpenOptionsExt as _;
use std::path::PathBuf;
use std::sync::{Arc, Mutex, PoisonError};

use livepresenter_api::auth::{
    Grant, MintedToken, NewToken, TokenInfo, TokenKind, TokenList, TokenName,
};
use livepresenter_api::bible::{
    BIBLE_FILE_MAX_BYTES, BibleHits, BibleImport, BibleImported, BibleLookup, BibleSearch,
    BibleVerses,
};
use livepresenter_api::bundles::{BUNDLE_MAX_BYTES, BundleImported};
use livepresenter_api::client::{Client, ClientError};
use livepresenter_api::duplicates::{
    MergeUndo, MergeUndone, SongDuplicates, SongMerge, SongMerged,
};
use livepresenter_api::follow::{FollowSet, FollowStatus};
use livepresenter_api::library::{
    BibleId, BibleList, Cue, LIBRARY_ID_MAX_CHARS, Label, MEDIA_FILE_MAX_BYTES,
    MEDIA_PDF_MAX_BYTES, MacroId, MediaId, MediaList, MediaSummary, MessageId, Playlist,
    PlaylistId, PlaylistList, SlideList, SongId, SongList, TemplateId, TimerId, UsedBy,
};
use livepresenter_api::looks::looks;
use livepresenter_api::macros::{Macro, MacroList, MacroSteps};
use livepresenter_api::messages::{Message, MessageList, MessageText};
use livepresenter_api::midi::{MidiStatus, MidiTriggers};
use livepresenter_api::network::{NetworkOn, NetworkStatus};
use livepresenter_api::planning_center::{
    PlanningCenterConnect, PlanningCenterFill, PlanningCenterFilled, PlanningCenterImport,
    PlanningCenterImported, PlanningCenterLinks, PlanningCenterLive, PlanningCenterPlans,
    PlanningCenterStatus,
};
use livepresenter_api::playlist_templates::{PlaylistTemplateList, TemplateSave, TemplateUse};
use livepresenter_api::playlists::{
    PlaylistAdd, PlaylistFolder, PlaylistMove, PlaylistName, PlaylistReplace, PlaylistTheme,
};
use livepresenter_api::propresenter::{self, ProImport};
use livepresenter_api::remote::{PairPhone, PairingPin, PhoneRole, RemoteOn, RemoteStatus};
use livepresenter_api::settings::Settings;
use livepresenter_api::singer::{SingerChoice, SingerHeard, SingerStatus, SingerSwitch};
use livepresenter_api::song_find::{SongFind, SongHits};
use livepresenter_api::songs::Song;
use livepresenter_api::songselect::{self, SongImport};
use livepresenter_api::stream::StreamStatus;
use livepresenter_api::sync::{
    SyncCode, SyncCreate, SyncCreated, SyncJoin, SyncPass, SyncPlace, SyncStatus,
};
use livepresenter_api::theme::{THEME_FILE_MAX_BYTES, file_fault, starter_pack};
use livepresenter_api::timers::{AtZero, Overrun, Timer, TimerKind, TimerList};
use livepresenter_api::usage::{Day, between, by_song, report};
use livepresenter_api::{Command, Scope, State, Theme, ThemeFile, ThemeId, ThemeList, home};
use serde::Serialize;
use tauri::ipc::{InvokeBody, Request};

#[derive(Debug)]
pub struct Engine {
    home: Option<PathBuf>,
    token: Token,
    /// The picked files the web view is sending or has sent, by the x-upload name it gave each.
    uploads: Mutex<HashMap<String, Upload>>,
}

/// The most picked files held at once; a new one beyond it drops the oldest, which the web view
/// gave up on.
const UPLOADS_HELD: usize = 16;

/// A picked file the web view sends in pieces, kept in a private temporary file so a large deck
/// never sits whole in the app's memory.
#[derive(Debug)]
struct Upload {
    path: PathBuf,
    file: std::fs::File,
    written: u64,
    started: std::time::Instant,
}

impl Upload {
    fn create() -> Result<Self, Fault> {
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .unwrap_or_default()
            .as_nanos();
        let path = std::env::temp_dir().join(format!(
            "livepresenter-upload-{}-{nanos}",
            std::process::id()
        ));
        let file = std::fs::OpenOptions::new()
            .write(true)
            .create_new(true)
            .mode(0o600)
            .open(&path)
            .map_err(|error| unreadable(format!("couldn't hold the file: {error}")))?;
        Ok(Self {
            path,
            file,
            written: 0,
            started: std::time::Instant::now(),
        })
    }
}

impl Drop for Upload {
    fn drop(&mut self) {
        let _ = std::fs::remove_file(&self.path);
    }
}

#[derive(Debug)]
enum Token {
    Local,
    Given(String),
    /// Set but unusable. Never fall back to the home's own token, which may hold more scopes than
    /// the one the operator meant to run with.
    Unusable,
}

/// Why a request didn't reach the engine or was refused, in a shape the UI can branch on.
#[derive(Debug, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Fault {
    NoHome,
    BadToken,
    NotRunning {
        detail: String,
    },
    Refused {
        status: u16,
        code: Option<&'static str>,
        detail: String,
    },
    Unanswered {
        detail: String,
    },
    Unreachable {
        detail: String,
    },
    /// The engine did it and answered in words another version of LivePresenter uses.
    OtherVersion {
        detail: String,
    },
    /// A file the operator picked that the app can't read as what it says it is.
    Unreadable {
        detail: String,
    },
    /// The folder picker, save dialog or browser couldn't open, or gave a path that can't be used.
    NoPicker {
        detail: &'static str,
    },
    /// The volunteer lock is on, and the command isn't one a locked app runs.
    Locked {
        detail: &'static str,
    },
    /// The volunteer lock's file couldn't be read or written, or the password was empty.
    LockStore {
        detail: String,
    },
    /// A name the operator typed that the engine wouldn't take.
    BadName {
        detail: String,
    },
    /// A key that isn't a remote's, such as this app's own, which the Remote pane never takes back.
    NotARemote {
        detail: &'static str,
    },
    /// A report's days that aren't dates, or run backwards.
    Report {
        detail: &'static str,
    },
}

fn unreadable(detail: impl ToString) -> Fault {
    Fault::Unreadable {
        detail: detail.to_string(),
    }
}

impl From<ClientError> for Fault {
    fn from(error: ClientError) -> Self {
        let detail = error.to_string();
        match error {
            ClientError::NotRunning { .. }
            | ClientError::Stale { .. }
            | ClientError::Read { .. }
            | ClientError::EngineFile { .. } => Self::NotRunning { detail },
            ClientError::Refused {
                status,
                code,
                detail,
            } => Self::Refused {
                status,
                code: code.map(<&str>::from),
                detail,
            },
            ClientError::Unanswered => Self::Unanswered { detail },
            ClientError::Unreadable(_) => Self::OtherVersion { detail },
            ClientError::Transport(_) => Self::Unreachable { detail },
        }
    }
}

impl Engine {
    /// The engine home and token the CLI would use: `LIVEPRESENTER_HOME` and
    /// `LIVEPRESENTER_TOKEN`, else the default home and its local token.
    #[must_use]
    pub fn from_env() -> Self {
        let set = |name| std::env::var_os(name).filter(|value| !value.is_empty());
        Self {
            home: set("LIVEPRESENTER_HOME")
                .map(PathBuf::from)
                .or_else(home::default_dir),
            token: match set("LIVEPRESENTER_TOKEN").map(std::ffi::OsString::into_string) {
                None => Token::Local,
                Some(Ok(token)) if !token.chars().any(char::is_control) => Token::Given(token),
                Some(_) => Token::Unusable,
            },
            uploads: Mutex::default(),
        }
    }

    pub fn home(&self) -> Option<PathBuf> {
        self.home.clone()
    }

    /// A fresh client each call, so the app finds an engine that started or restarted after it. Its
    /// deletes go through, as the app asks what uses an item first.
    pub(crate) fn client(&self) -> Result<Client, Fault> {
        let home = self.home.as_deref().ok_or(Fault::NoHome)?;
        let token = match &self.token {
            Token::Local => None,
            Token::Given(token) => Some(token.as_str()),
            Token::Unusable => return Err(Fault::BadToken),
        };
        Ok(Client::from_home(home, token)?.anyway(true))
    }

    fn pid(&self) -> Option<u32> {
        crate::bundled::engine_pid(self.home.as_deref()?)
    }
}

/// Where a remote such as Companion points, and the keys remotes hold now.
#[derive(Debug, Serialize)]
pub struct Remotes {
    address: String,
    tokens: Vec<TokenInfo>,
    phone: RemoteStatus,
    network: NetworkStatus,
}

/// Only device keys are remotes: listing a person's or an agent's key here would let the pane
/// take back the key this app or the operator runs on.
fn remote_keys(client: &Client) -> Result<Vec<TokenInfo>, Fault> {
    let mut tokens = client.tokens()?.tokens;
    tokens.retain(|info| info.grant.kind() == TokenKind::Device);
    Ok(tokens)
}

#[tauri::command(async)]
pub fn remotes(engine: tauri::State<'_, Engine>) -> Result<Remotes, Fault> {
    let client = engine.client()?;
    Ok(Remotes {
        tokens: remote_keys(&client)?,
        address: client.base().to_owned(),
        phone: client.remote()?,
        network: client.network()?,
    })
}

/// Lets Companion and other remotes on the church's network reach the engine, on its usual port,
/// as `livepresenter network on` does.
#[tauri::command(async)]
pub fn network_on(engine: tauri::State<'_, Engine>) -> Result<NetworkStatus, Fault> {
    Ok(engine.client()?.network_on(&NetworkOn { port: None })?)
}

#[tauri::command(async)]
pub fn network_off(engine: tauri::State<'_, Engine>) -> Result<NetworkStatus, Fault> {
    Ok(engine.client()?.network_off()?)
}

#[tauri::command(async)]
pub fn phone_on(
    engine: tauri::State<'_, Engine>,
    port: Option<u16>,
) -> Result<RemoteStatus, Fault> {
    Ok(engine.client()?.remote_on(&RemoteOn { port })?)
}

#[tauri::command(async)]
pub fn phone_status(engine: tauri::State<'_, Engine>) -> Result<RemoteStatus, Fault> {
    Ok(engine.client()?.remote()?)
}

/// A PIN that pairs one phone: one that runs the screens, or one that only watches them.
#[tauri::command(async)]
pub fn phone_pair(
    engine: tauri::State<'_, Engine>,
    label: Option<String>,
    control: bool,
) -> Result<PairingPin, Fault> {
    let role = if control {
        PhoneRole::Control
    } else {
        PhoneRole::View
    };
    Ok(engine.client()?.remote_pair(&PairPhone { label, role })?)
}

#[tauri::command(async)]
pub fn phone_revoke(engine: tauri::State<'_, Engine>, id: String) -> Result<RemoteStatus, Fault> {
    Ok(engine.client()?.remote_revoke(&id)?)
}

#[tauri::command(async)]
pub fn phone_off(engine: tauri::State<'_, Engine>) -> Result<RemoteStatus, Fault> {
    Ok(engine.client()?.remote_off()?)
}

/// A key for a remote: one that runs the screens, or one that only watches them.
#[tauri::command(async)]
pub fn remote_add(
    engine: tauri::State<'_, Engine>,
    name: String,
    control: bool,
) -> Result<MintedToken, Fault> {
    let name = TokenName::try_from(name.trim().to_owned()).map_err(|error| Fault::BadName {
        detail: error.to_string(),
    })?;
    let client = engine.client()?;
    let wanted = looks(name.as_str());
    if remote_keys(&client)?
        .iter()
        .any(|info| looks(info.name.as_str()) == wanted)
    {
        return Err(Fault::BadName {
            detail: "a remote already has that name, or one that looks the same".to_owned(),
        });
    }
    let scopes = if control {
        BTreeSet::from([Scope::LiveView, Scope::LiveControl])
    } else {
        BTreeSet::from([Scope::LiveView])
    };
    Ok(client.mint(&NewToken {
        name,
        grant: Grant::Device { scopes },
    })?)
}

#[tauri::command(async)]
pub fn remote_revoke(engine: tauri::State<'_, Engine>, id: String) -> Result<TokenList, Fault> {
    let client = engine.client()?;
    // A key whose removal the engine couldn't save is off its list, and is taken back by asking again.
    if client
        .tokens()?
        .tokens
        .iter()
        .any(|info| info.id == id && info.grant.kind() != TokenKind::Device)
    {
        return Err(Fault::NotARemote {
            detail: "that key isn't a remote's, so this pane can't take it back",
        });
    }
    let mut left = client.revoke(&id)?;
    left.tokens
        .retain(|info| info.grant.kind() == TokenKind::Device);
    Ok(left)
}

#[tauri::command(async)]
pub fn singer(engine: tauri::State<'_, Engine>) -> Result<SingerStatus, Fault> {
    Ok(engine.client()?.singer()?)
}

#[tauri::command(async)]
pub fn singer_heard(engine: tauri::State<'_, Engine>) -> Result<SingerHeard, Fault> {
    Ok(engine.client()?.singer_heard()?)
}

#[tauri::command(async)]
pub fn singer_choose(
    engine: tauri::State<'_, Engine>,
    choice: SingerChoice,
) -> Result<SingerStatus, Fault> {
    Ok(engine.client()?.singer_choose(&choice)?)
}

#[tauri::command(async)]
pub fn singer_switch(
    engine: tauri::State<'_, Engine>,
    switch: SingerSwitch,
) -> Result<SingerStatus, Fault> {
    Ok(engine.client()?.singer_switch(&switch)?)
}

#[tauri::command(async)]
pub fn midi(engine: tauri::State<'_, Engine>) -> Result<MidiStatus, Fault> {
    Ok(engine.client()?.midi()?)
}

#[tauri::command(async)]
pub fn midi_set(
    engine: tauri::State<'_, Engine>,
    triggers: MidiTriggers,
) -> Result<MidiStatus, Fault> {
    Ok(engine.client()?.midi_set(&triggers)?)
}

#[tauri::command(async)]
pub fn follow(engine: tauri::State<'_, Engine>) -> Result<FollowStatus, Fault> {
    Ok(engine.client()?.follow()?)
}

#[tauri::command(async)]
pub fn follow_set(
    engine: tauri::State<'_, Engine>,
    main: FollowSet,
) -> Result<FollowStatus, Fault> {
    Ok(engine.client()?.follow_set(&main)?)
}

#[tauri::command(async)]
pub fn follow_stop(engine: tauri::State<'_, Engine>) -> Result<FollowStatus, Fault> {
    Ok(engine.client()?.follow_stop()?)
}

#[tauri::command(async)]
pub fn follow_take_over(engine: tauri::State<'_, Engine>) -> Result<FollowStatus, Fault> {
    Ok(engine.client()?.follow_take_over()?)
}

#[tauri::command(async)]
pub fn follow_resume(engine: tauri::State<'_, Engine>) -> Result<FollowStatus, Fault> {
    Ok(engine.client()?.follow_resume()?)
}

#[tauri::command(async)]
pub fn live(engine: tauri::State<'_, Engine>) -> Result<State, Fault> {
    Ok(engine.client()?.state()?)
}

#[tauri::command(async)]
pub fn send(engine: tauri::State<'_, Engine>, command: Command) -> Result<State, Fault> {
    Ok(engine.client()?.send(&command)?)
}

#[tauri::command(async)]
pub fn screens_identify(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::screens::Identified, Fault> {
    Ok(engine.client()?.screens_identify()?)
}

#[tauri::command(async)]
pub fn screen_pattern(
    engine: tauri::State<'_, Engine>,
    screen: livepresenter_api::screens::ScreenName,
    pattern: Option<livepresenter_api::screens::Pattern>,
) -> Result<State, Fault> {
    Ok(engine.client()?.screen_pattern(screen, pattern)?)
}

#[tauri::command(async)]
pub fn record(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::record::RecordStatus, Fault> {
    Ok(engine.client()?.record()?)
}

#[tauri::command(async)]
pub fn record_start(
    engine: tauri::State<'_, Engine>,
    start: livepresenter_api::record::RecordStart,
) -> Result<livepresenter_api::record::RecordStatus, Fault> {
    Ok(engine.client()?.record_start(&start)?)
}

#[tauri::command(async)]
pub fn record_stop(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::record::RecordStatus, Fault> {
    Ok(engine.client()?.record_stop()?)
}

#[tauri::command(async)]
pub fn record_folder_set(
    engine: tauri::State<'_, Engine>,
    choice: livepresenter_api::record::RecordFolder,
) -> Result<livepresenter_api::record::RecordStatus, Fault> {
    Ok(engine.client()?.record_folder_set(&choice)?)
}

#[tauri::command(async)]
pub fn stream(engine: tauri::State<'_, Engine>) -> Result<StreamStatus, Fault> {
    Ok(engine.client()?.stream()?)
}

/// The key goes from the field to the engine, which keeps it in the Keychain; nothing here keeps it.
#[tauri::command(async)]
pub fn stream_set(
    engine: tauri::State<'_, Engine>,
    set: livepresenter_api::stream::StreamDestination,
) -> Result<StreamStatus, Fault> {
    Ok(engine.client()?.stream_set(&set)?)
}

#[tauri::command(async)]
pub fn stream_forget(engine: tauri::State<'_, Engine>) -> Result<StreamStatus, Fault> {
    Ok(engine.client()?.stream_forget()?)
}

#[tauri::command(async)]
pub fn stream_start(
    engine: tauri::State<'_, Engine>,
    start: livepresenter_api::stream::StreamStart,
) -> Result<StreamStatus, Fault> {
    Ok(engine.client()?.stream_start(&start)?)
}

#[tauri::command(async)]
pub fn stream_stop(engine: tauri::State<'_, Engine>) -> Result<StreamStatus, Fault> {
    Ok(engine.client()?.stream_stop()?)
}

#[tauri::command(async)]
pub fn ndi(engine: tauri::State<'_, Engine>) -> Result<livepresenter_api::NdiStatus, Fault> {
    Ok(engine.client()?.ndi()?)
}

#[tauri::command(async)]
pub fn ndi_choose(
    engine: tauri::State<'_, Engine>,
    choice: livepresenter_api::NdiChoice,
) -> Result<livepresenter_api::NdiStatus, Fault> {
    Ok(engine.client()?.ndi_choose(&choice)?)
}

#[tauri::command(async)]
pub fn inputs(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::inputs::VideoInputs, Fault> {
    Ok(engine.client()?.inputs()?)
}

#[tauri::command(async)]
pub fn camera_access(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::inputs::CameraAccess, Fault> {
    Ok(engine.client()?.input_access()?)
}

#[tauri::command(async)]
pub fn camera_ask(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::inputs::CameraAccess, Fault> {
    Ok(engine.client()?.input_ask()?)
}

#[tauri::command(async)]
pub fn audio_outputs(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::audio::AudioOutputs, Fault> {
    Ok(engine.client()?.audio_outputs()?)
}

#[tauri::command(async)]
pub fn audio_output_choose(
    engine: tauri::State<'_, Engine>,
    choice: livepresenter_api::audio::AudioOutputChoice,
) -> Result<livepresenter_api::audio::AudioOutputs, Fault> {
    Ok(engine.client()?.audio_output_choose(&choice)?)
}

#[tauri::command(async)]
pub fn screen_displays(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::displays::Displays, Fault> {
    Ok(engine.client()?.screen_displays()?)
}

#[tauri::command(async)]
pub fn screen_display_choose(
    engine: tauri::State<'_, Engine>,
    choice: livepresenter_api::displays::DisplayChoice,
) -> Result<livepresenter_api::displays::Displays, Fault> {
    Ok(engine.client()?.screen_display_choose(&choice)?)
}

#[derive(serde::Serialize)]
pub struct Outputs {
    engine: Option<u32>,
    decklink: livepresenter_api::DeckLinkStatus,
    ndi: livepresenter_api::NdiStatus,
}

// Only the status reads: listing the cards asks the driver, too slow to repeat every few seconds.
#[tauri::command(async)]
pub fn outputs(engine: tauri::State<'_, Engine>) -> Result<Outputs, Fault> {
    let pid = engine.pid();
    let client = engine.client()?;
    Ok(Outputs {
        engine: pid,
        decklink: client.decklink_status()?,
        ndi: client.ndi()?,
    })
}

#[derive(serde::Serialize)]
pub struct DeckLink {
    /// The engine that listed the cards, read before asking so a restart in between shows as a change.
    engine: Option<u32>,
    report: livepresenter_api::DeckLinkReport,
    status: livepresenter_api::DeckLinkStatus,
}

#[tauri::command(async)]
pub fn decklink(engine: tauri::State<'_, Engine>) -> Result<DeckLink, Fault> {
    let pid = engine.pid();
    let client = engine.client()?;
    Ok(DeckLink {
        engine: pid,
        report: client.decklink()?,
        status: client.decklink_status()?,
    })
}

#[tauri::command(async)]
pub fn decklink_audience(
    engine: tauri::State<'_, Engine>,
    choice: Option<livepresenter_api::DeckLinkAudienceChoice>,
) -> Result<livepresenter_api::DeckLinkStatus, Fault> {
    let client = engine.client()?;
    Ok(match choice {
        Some(choice) => client.decklink_audience(&choice)?,
        None => client.decklink_audience_off()?,
    })
}

#[tauri::command(async)]
pub fn decklink_overlay(
    engine: tauri::State<'_, Engine>,
    choice: Option<livepresenter_api::DeckLinkOverlayChoice>,
) -> Result<livepresenter_api::DeckLinkStatus, Fault> {
    let client = engine.client()?;
    Ok(match choice {
        Some(choice) => client.decklink_overlay(&choice)?,
        None => client.decklink_overlay_off()?,
    })
}

#[tauri::command(async)]
pub fn themes(engine: tauri::State<'_, Engine>) -> Result<ThemeList, Fault> {
    Ok(engine.client()?.themes()?)
}

#[tauri::command(async)]
pub fn fonts(engine: tauri::State<'_, Engine>) -> Result<livepresenter_api::FontList, Fault> {
    Ok(engine.client()?.fonts()?)
}

/// The starter themes' ids: the engine never changes these, so the app offers a copy instead.
#[tauri::command]
pub fn theme_starters() -> Vec<ThemeId> {
    starter_pack().into_iter().map(|theme| theme.id).collect()
}

/// A theme file the operator picked, read but not yet imported: what the theme sheet starts from.
#[derive(Debug, Serialize)]
pub struct ThemePicked {
    theme: Theme,
    exists: bool,
}

#[tauri::command(async)]
pub fn theme_file(
    engine: tauri::State<'_, Engine>,
    request: Request<'_>,
) -> Result<ThemePicked, Fault> {
    let file = body(&request)?;
    if u64::try_from(file.len()).map_or(true, |len| len > THEME_FILE_MAX_BYTES) {
        return Err(unreadable(format!(
            "a theme file is at most {THEME_FILE_MAX_BYTES} bytes"
        )));
    }
    let picked: ThemeFile = serde_json::from_slice(file).map_err(|error| {
        unreadable(format!(
            "it isn't a LivePresenter theme file: {}",
            file_fault(&error)
        ))
    })?;
    let exists = engine
        .client()?
        .themes()?
        .themes
        .iter()
        .any(|stored| stored.id == picked.theme.id);
    Ok(ThemePicked {
        theme: picked.theme,
        exists,
    })
}

#[tauri::command(async)]
pub fn theme_add(engine: tauri::State<'_, Engine>, theme: Theme) -> Result<Theme, Fault> {
    Ok(engine.client()?.theme_import(&theme)?)
}

#[tauri::command(async)]
pub fn theme_update(engine: tauri::State<'_, Engine>, theme: Theme) -> Result<Theme, Fault> {
    Ok(engine.client()?.theme_update(&theme)?)
}

/// Deletes a theme; the app keeps what came back so Undo can add it again.
#[tauri::command(async)]
pub fn theme_delete(engine: tauri::State<'_, Engine>, id: ThemeId) -> Result<Theme, Fault> {
    Ok(engine.client()?.theme_delete(&id)?)
}

#[tauri::command(async)]
pub fn messages(engine: tauri::State<'_, Engine>) -> Result<MessageList, Fault> {
    Ok(engine.client()?.messages()?)
}

#[tauri::command(async)]
pub fn timers(engine: tauri::State<'_, Engine>) -> Result<TimerList, Fault> {
    Ok(engine.client()?.timers()?)
}

#[tauri::command(async)]
pub fn macros(engine: tauri::State<'_, Engine>) -> Result<MacroList, Fault> {
    Ok(engine.client()?.macros()?)
}

/// Stores a macro the operator built, under an id made from its name.
#[tauri::command(async)]
pub fn macro_add(
    engine: tauri::State<'_, Engine>,
    name: String,
    commands: Vec<Command>,
) -> Result<Macro, Fault> {
    let name = label(name, "a macro's name")?;
    let commands = MacroSteps::try_from(commands).map_err(|error| Fault::BadName {
        detail: error.to_string(),
    })?;
    let client = engine.client()?;
    let taken = client
        .macros()?
        .macros
        .into_iter()
        .map(|stored| stored.id.into())
        .collect();
    let id = MacroId::try_from(fresh_id(name.as_str(), &taken, "macro")).map_err(|error| {
        Fault::BadName {
            detail: error.to_string(),
        }
    })?;
    Ok(client.macro_add(&Macro { id, name, commands })?)
}

/// Replaces a stored macro's name and commands.
#[tauri::command(async)]
pub fn macro_update(
    engine: tauri::State<'_, Engine>,
    id: MacroId,
    name: String,
    commands: Vec<Command>,
) -> Result<Macro, Fault> {
    let name = label(name, "a macro's name")?;
    let commands = MacroSteps::try_from(commands).map_err(|error| Fault::BadName {
        detail: error.to_string(),
    })?;
    Ok(engine
        .client()?
        .macro_update(&Macro { id, name, commands })?)
}

#[tauri::command(async)]
pub fn library_uses(
    engine: tauri::State<'_, Engine>,
    shelf: String,
    id: String,
) -> Result<UsedBy, Fault> {
    Ok(engine.client()?.uses(&shelf, &id)?)
}

/// Deletes a stored macro.
#[tauri::command(async)]
pub fn macro_delete(engine: tauri::State<'_, Engine>, id: MacroId) -> Result<Macro, Fault> {
    Ok(engine.client()?.macro_delete(&id)?)
}

/// Puts back the macro a delete took, under its own id.
#[tauri::command(async)]
pub fn macro_restore(engine: tauri::State<'_, Engine>, gone: Macro) -> Result<Macro, Fault> {
    Ok(engine.client()?.macro_add(&gone)?)
}

#[tauri::command(async)]
pub fn settings(engine: tauri::State<'_, Engine>) -> Result<Settings, Fault> {
    Ok(engine.client()?.settings()?)
}

#[tauri::command(async)]
pub fn settings_change(
    engine: tauri::State<'_, Engine>,
    change: serde_json::Map<String, serde_json::Value>,
) -> Result<Settings, Fault> {
    Ok(engine.client()?.settings_change(&change)?)
}

#[tauri::command(async)]
pub fn backups(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::backups::BackupList, Fault> {
    Ok(engine.client()?.backups()?)
}

#[tauri::command(async)]
pub fn backup_restore(
    engine: tauri::State<'_, Engine>,
    restore: livepresenter_api::backups::BackupRestore,
) -> Result<livepresenter_api::backups::BackupRestored, Fault> {
    Ok(engine.client()?.backup_restore(&restore)?)
}

#[tauri::command(async)]
pub fn planning_center(engine: tauri::State<'_, Engine>) -> Result<PlanningCenterStatus, Fault> {
    Ok(engine.client()?.planning_center_status()?)
}

/// Hands a personal access token to the engine, which checks it with Planning Center and keeps
/// its secret in the Keychain; the app never stores it.
#[tauri::command(async)]
pub fn planning_center_connect(
    engine: tauri::State<'_, Engine>,
    app_id: String,
    secret: String,
) -> Result<PlanningCenterStatus, Fault> {
    Ok(engine
        .client()?
        .planning_center_connect(&PlanningCenterConnect {
            app_id: app_id.trim().to_owned(),
            secret: secret.trim().to_owned(),
        })?)
}

#[tauri::command(async)]
pub fn planning_center_live(
    engine: tauri::State<'_, Engine>,
    advance: bool,
) -> Result<PlanningCenterStatus, Fault> {
    Ok(engine
        .client()?
        .planning_center_live(&PlanningCenterLive { advance })?)
}

#[tauri::command(async)]
pub fn planning_center_disconnect(
    engine: tauri::State<'_, Engine>,
) -> Result<PlanningCenterStatus, Fault> {
    Ok(engine.client()?.planning_center_disconnect()?)
}

#[tauri::command(async)]
pub fn planning_center_plans(
    engine: tauri::State<'_, Engine>,
) -> Result<PlanningCenterPlans, Fault> {
    Ok(engine.client()?.planning_center_plans()?)
}

#[tauri::command(async)]
pub fn planning_center_import(
    engine: tauri::State<'_, Engine>,
    import: PlanningCenterImport,
) -> Result<PlanningCenterImported, Fault> {
    Ok(engine.client()?.planning_center_import(&import)?)
}

#[tauri::command(async)]
pub fn planning_center_fill(
    engine: tauri::State<'_, Engine>,
    fill: PlanningCenterFill,
) -> Result<PlanningCenterFilled, Fault> {
    Ok(engine.client()?.planning_center_fill(&fill)?)
}

#[tauri::command(async)]
pub fn planning_center_links(
    engine: tauri::State<'_, Engine>,
) -> Result<PlanningCenterLinks, Fault> {
    Ok(engine.client()?.planning_center_links()?)
}

/// The songs shown live since the day `from`, and whether the log holds any use at all to report.
#[tauri::command(async)]
pub fn usage(engine: tauri::State<'_, Engine>, from: Day) -> Result<serde_json::Value, Fault> {
    let mut uses = engine.client()?.usage()?.uses;
    let logged = !uses.is_empty();
    uses.retain(|used| between(used, Some(&from), None));
    Ok(serde_json::json!({ "logged": logged, "songs": by_song(&uses) }))
}

/// CCLI's song usage report of the songs shown live from `from` to `to`, each a YYYY-MM-DD day and kept.
#[tauri::command(async)]
pub fn usage_report(
    engine: tauri::State<'_, Engine>,
    from: String,
    to: String,
) -> Result<String, Fault> {
    let day = |day: String| {
        Day::try_from(day).map_err(|_| Fault::Report {
            detail: "a report runs from one day to another, each picked as a date",
        })
    };
    let (from, to) = (day(from)?, day(to)?);
    if from > to {
        return Err(Fault::Report {
            detail: "the report's first day comes after its last; pick an earlier From",
        });
    }
    let mut uses = engine.client()?.usage()?.uses;
    uses.retain(|used| between(used, Some(&from), Some(&to)));
    Ok(report(&uses))
}

/// A report the app saves, which names the save dialog and the kind of file it writes.
#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Report {
    Ccli,
    BringOver,
}

impl Report {
    fn title(self) -> &'static str {
        match self {
            Self::Ccli => "Save the CCLI report",
            Self::BringOver => "Save the Bring over report",
        }
    }

    fn kind(self) -> (&'static str, &'static str) {
        match self {
            Self::Ccli => ("CSV", "csv"),
            Self::BringOver => ("Plain text", "txt"),
        }
    }
}

/// The Mac's own save dialog for a report. The page only hands over the words; where they go is
/// the operator's pick, so a page script can't write anywhere else.
#[tauri::command]
pub async fn save_report(report: Report, name: String, text: String) -> Result<bool, Fault> {
    if headless() {
        return Err(Fault::NoPicker {
            detail: "the save dialog doesn't open in a headless run",
        });
    }
    let (kind, extension) = report.kind();
    let Some(picked) = rfd::AsyncFileDialog::new()
        .set_title(report.title())
        .set_file_name(name)
        .add_filter(kind, &[extension])
        .save_file()
        .await
    else {
        return Ok(false);
    };
    std::fs::write(picked.path(), text).map_err(|_| Fault::NoPicker {
        detail: "the report couldn't be written there; pick another folder",
    })?;
    Ok(true)
}

/// A web page or System Settings pane the app links to. The page names one of these, never a URL, so a page script can't
/// send the browser anywhere else.
#[derive(Debug, Clone, Copy, serde::Deserialize)]
#[serde(rename_all = "kebab-case")]
pub enum Link {
    Source,
    Ndi,
    NdiRuntime,
    Propresenter,
    CameraPrivacy,
    MicrophonePrivacy,
    LocalNetworkPrivacy,
}

impl Link {
    const fn url(self) -> &'static str {
        match self {
            Self::Source => "https://github.com/Decima-Labs/livepresenter",
            Self::Ndi => "https://ndi.video",
            Self::NdiRuntime => "https://ndi.link/NDIRedistV6Apple",
            Self::Propresenter => {
                "https://github.com/Decima-Labs/livepresenter/blob/main/docs/coming-from-propresenter.md"
            }
            Self::CameraPrivacy => {
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Camera"
            }
            Self::MicrophonePrivacy => {
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension?Privacy_Microphone"
            }
            // macOS has no link to the Local Network list itself, so this opens the page above it.
            Self::LocalNetworkPrivacy => {
                "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension"
            }
        }
    }
}

/// Opens a page in the Mac's browser. A headless run never does, since nothing a loop starts may
/// put a window on screen.
#[tauri::command(async)]
pub fn open_link(link: Link) -> Result<(), Fault> {
    if headless() {
        return Err(Fault::NoPicker {
            detail: "links don't open in a headless run",
        });
    }
    match std::process::Command::new("/usr/bin/open")
        .arg(link.url())
        .status()
    {
        Ok(status) if status.success() => Ok(()),
        _ => Err(Fault::NoPicker {
            detail: "the browser didn't open the page",
        }),
    }
}

#[tauri::command]
pub fn app_version(app: tauri::AppHandle) -> String {
    app.package_info().version.to_string()
}

fn headless() -> bool {
    std::env::var_os(livepresenter_api::HEADLESS_ENV)
        .is_some_and(|value| !value.is_empty() && value != "0")
}

#[tauri::command(async)]
pub fn sync_status(engine: tauri::State<'_, Engine>) -> Result<SyncStatus, Fault> {
    Ok(engine.client()?.sync_status()?)
}

#[tauri::command(async)]
pub fn sync_create(
    engine: tauri::State<'_, Engine>,
    create: SyncCreate,
) -> Result<SyncCreated, Fault> {
    Ok(engine.client()?.sync_create(&create)?)
}

/// The folders a sync service already shares between Macs, for the Cloud sync pane to offer.
#[tauri::command]
pub fn sync_places() -> Vec<SyncPlace> {
    livepresenter_api::sync::sync_places()
}

/// The Mac's own folder picker, for the folder sync goes through. A headless run never opens it,
/// since nothing a loop starts may put a window on screen.
#[tauri::command]
pub async fn pick_folder() -> Result<Option<String>, Fault> {
    chosen_folder("Choose the folder to sync through").await
}

/// The same picker, for the folder recordings go in.
#[tauri::command]
pub async fn pick_record_folder() -> Result<Option<String>, Fault> {
    chosen_folder("Choose the folder recordings go in").await
}

async fn chosen_folder(title: &str) -> Result<Option<String>, Fault> {
    if headless() {
        return Err(Fault::NoPicker {
            detail: "the folder picker doesn't open in a headless run",
        });
    }
    let Some(picked) = rfd::AsyncFileDialog::new()
        .set_title(title)
        .pick_folder()
        .await
    else {
        return Ok(None);
    };
    match picked.path().to_str() {
        Some(path) => Ok(Some(path.to_owned())),
        None => Err(Fault::NoPicker {
            detail: "that folder's path isn't valid text; rename it or pick another",
        }),
    }
}

#[tauri::command(async)]
pub fn sync_join(engine: tauri::State<'_, Engine>, join: SyncJoin) -> Result<SyncStatus, Fault> {
    Ok(engine.client()?.sync_join(&join)?)
}

#[tauri::command(async)]
pub fn sync_code(engine: tauri::State<'_, Engine>) -> Result<SyncCode, Fault> {
    Ok(engine.client()?.sync_code()?)
}

#[tauri::command(async)]
pub fn sync_now(engine: tauri::State<'_, Engine>) -> Result<SyncPass, Fault> {
    Ok(engine.client()?.sync_now()?)
}

#[tauri::command(async)]
pub fn sync_leave(engine: tauri::State<'_, Engine>) -> Result<SyncStatus, Fault> {
    Ok(engine.client()?.sync_leave()?)
}

#[tauri::command(async)]
pub fn songs(engine: tauri::State<'_, Engine>) -> Result<SongList, Fault> {
    Ok(engine.client()?.songs()?)
}

/// One song with its sections and arrangement, so the slides can be labelled by group.
#[tauri::command(async)]
pub fn song(engine: tauri::State<'_, Engine>, id: SongId) -> Result<Song, Fault> {
    Ok(engine.client()?.song(&id)?)
}

/// The songs whose words, title, author or CCLI number have every typed word, each with the
/// first slide that has them, so a song opens where its words are.
#[tauri::command(async)]
pub fn song_find(engine: tauri::State<'_, Engine>, find: SongFind) -> Result<SongHits, Fault> {
    Ok(engine.client()?.song_find(&find)?)
}

/// The library's songs that look like copies of one another, each group with the one to keep first.
#[tauri::command(async)]
pub fn song_duplicates(engine: tauri::State<'_, Engine>) -> Result<SongDuplicates, Fault> {
    Ok(engine.client()?.song_duplicates()?)
}

#[tauri::command(async)]
pub fn song_merge(engine: tauri::State<'_, Engine>, merge: SongMerge) -> Result<SongMerged, Fault> {
    Ok(engine.client()?.song_merge(&merge)?)
}

#[tauri::command(async)]
pub fn song_merge_undo(
    engine: tauri::State<'_, Engine>,
    undo: MergeUndo,
) -> Result<MergeUndone, Fault> {
    Ok(engine.client()?.song_merge_undo(&undo)?)
}

#[tauri::command(async)]
pub fn playlists(engine: tauri::State<'_, Engine>) -> Result<PlaylistList, Fault> {
    Ok(engine.client()?.playlists()?)
}

/// An id made from `name` that no id in `taken` has yet: lowercase letters, digits and single
/// dashes, then -2, -3 and so on, or `fallback` when the name has none of those.
fn fresh_id(name: &str, taken: &BTreeSet<String>, fallback: &str) -> String {
    let stem = id_stem(name, fallback);
    (1..=taken.len() + 1)
        .map(|n| {
            if n == 1 {
                stem.clone()
            } else {
                format!("{stem}-{n}")
            }
        })
        .find(|id| !taken.contains(id))
        .unwrap_or_default()
}

/// The operator's name for something, which the engine stores as a label.
fn label(name: String, what: &str) -> Result<Label, Fault> {
    Label::try_from(name.trim().to_owned()).map_err(|error| Fault::BadName {
        detail: format!("{what}: {error}"),
    })
}

fn id_stem(name: &str, fallback: &str) -> String {
    let mut stem = String::new();
    for c in name.chars().flat_map(char::to_lowercase) {
        if c.is_ascii_lowercase() || c.is_ascii_digit() {
            stem.push(c);
        } else if !stem.is_empty() && !stem.ends_with('-') {
            stem.push('-');
        }
        if stem.len() >= LIBRARY_ID_MAX_CHARS - 4 {
            break;
        }
    }
    let stem = stem.trim_end_matches('-');
    if stem.is_empty() {
        fallback.to_owned()
    } else {
        stem.to_owned()
    }
}

#[tauri::command(async)]
pub fn playlist_templates(engine: tauri::State<'_, Engine>) -> Result<PlaylistTemplateList, Fault> {
    Ok(engine.client()?.playlist_templates()?)
}

#[tauri::command(async)]
pub fn playlist_template_save(
    engine: tauri::State<'_, Engine>,
    playlist: PlaylistId,
    name: String,
) -> Result<livepresenter_api::playlist_templates::PlaylistTemplate, Fault> {
    let name = label(name, "a template's name")?;
    let client = engine.client()?;
    let taken = client
        .playlist_templates()?
        .templates
        .into_iter()
        .map(|template| template.id.into())
        .collect();
    let id =
        TemplateId::try_from(fresh_id(name.as_str(), &taken, "template")).map_err(|error| {
            Fault::BadName {
                detail: error.to_string(),
            }
        })?;
    Ok(client.playlist_template_save(
        &playlist,
        &TemplateSave {
            id,
            name: Some(name),
        },
    )?)
}

#[tauri::command(async)]
pub fn playlist_template_use(
    engine: tauri::State<'_, Engine>,
    template: TemplateId,
    name: String,
    folder: Option<String>,
) -> Result<Playlist, Fault> {
    let folder = folder
        .map(|folder| label(folder, "a folder's name"))
        .transpose()?;
    let name = label(name, "a playlist's name")?;
    let client = engine.client()?;
    let taken = client
        .playlists()?
        .playlists
        .into_iter()
        .map(|playlist| playlist.id.into())
        .collect();
    let id =
        PlaylistId::try_from(fresh_id(name.as_str(), &taken, "playlist")).map_err(|error| {
            Fault::BadName {
                detail: error.to_string(),
            }
        })?;
    Ok(client.playlist_template_use(&template, &TemplateUse { id, name, folder })?)
}

#[tauri::command(async)]
pub fn playlist_template_delete(
    engine: tauri::State<'_, Engine>,
    id: TemplateId,
) -> Result<livepresenter_api::playlist_templates::PlaylistTemplate, Fault> {
    Ok(engine.client()?.playlist_template_delete(&id)?)
}

/// Makes a playlist from the name the operator typed, holding `items`, in `folder` when given,
/// with an id made from the name that no playlist has yet, so the operator never sees or picks an
/// id.
#[tauri::command(async)]
pub fn playlist_create(
    engine: tauri::State<'_, Engine>,
    name: String,
    items: Vec<Cue>,
    folder: Option<String>,
) -> Result<Playlist, Fault> {
    let folder = folder
        .map(|folder| label(folder, "a folder's name"))
        .transpose()?;
    let name = label(name, "a playlist's name")?;
    let client = engine.client()?;
    let taken = client
        .playlists()?
        .playlists
        .into_iter()
        .map(|playlist| playlist.id.into())
        .collect();
    let id =
        PlaylistId::try_from(fresh_id(name.as_str(), &taken, "playlist")).map_err(|error| {
            Fault::BadName {
                detail: error.to_string(),
            }
        })?;
    Ok(client.playlist_create(&Playlist {
        id,
        name,
        items,
        folder,
    })?)
}

/// Stores a message the operator wrote, such as "Parent of {Child}, please come to the nursery",
/// under an id made from its name.
#[tauri::command(async)]
pub fn message_add(
    engine: tauri::State<'_, Engine>,
    name: String,
    text: String,
) -> Result<Message, Fault> {
    let name = label(name, "a message's name")?;
    let text = MessageText::try_from(text.trim().to_owned()).map_err(|error| Fault::BadName {
        detail: format!("the message: {error}"),
    })?;
    let client = engine.client()?;
    let stored = client.messages()?.messages;
    store_message(&client, stored, name, text)
}

fn store_message(
    client: &Client,
    stored: Vec<Message>,
    name: Label,
    text: MessageText,
) -> Result<Message, Fault> {
    let taken = stored
        .into_iter()
        .map(|message| message.id.into())
        .collect();
    let id = MessageId::try_from(fresh_id(name.as_str(), &taken, "message")).map_err(|error| {
        Fault::BadName {
            detail: error.to_string(),
        }
    })?;
    Ok(client.message_add(&Message { id, name, text })?)
}

/// Deletes a stored message; one on the screens stays up until cleared.
#[tauri::command(async)]
pub fn message_delete(engine: tauri::State<'_, Engine>, id: MessageId) -> Result<Message, Fault> {
    Ok(engine.client()?.message_delete(&id)?)
}

/// Puts back the message a delete took, under its own id.
#[tauri::command(async)]
pub fn message_restore(engine: tauri::State<'_, Engine>, gone: Message) -> Result<Message, Fault> {
    Ok(engine.client()?.message_add(&gone)?)
}

/// Replaces a stored message's name and words.
#[tauri::command(async)]
pub fn message_update(
    engine: tauri::State<'_, Engine>,
    id: MessageId,
    name: String,
    text: String,
) -> Result<Message, Fault> {
    let name = label(name, "a message's name")?;
    let text = MessageText::try_from(text.trim().to_owned()).map_err(|error| Fault::BadName {
        detail: format!("the message: {error}"),
    })?;
    Ok(engine
        .client()?
        .message_update(&Message { id, name, text })?)
}

/// Stores a timer the operator made, under an id made from its name.
#[tauri::command(async)]
pub fn timer_add(
    engine: tauri::State<'_, Engine>,
    name: String,
    kind: TimerKind,
    at_zero: Option<AtZero>,
    overrun: Option<Overrun>,
) -> Result<Timer, Fault> {
    let name = label(name, "a timer's name")?;
    let client = engine.client()?;
    let taken = client
        .timers()?
        .timers
        .into_iter()
        .map(|timer| timer.id.into())
        .collect();
    let id = TimerId::try_from(fresh_id(name.as_str(), &taken, "timer")).map_err(|error| {
        Fault::BadName {
            detail: error.to_string(),
        }
    })?;
    Ok(client.timer_add(&Timer {
        id,
        name,
        kind,
        at_zero,
        overrun: overrun.unwrap_or_default(),
    })?)
}

/// The message that shows only this timer's count, stored the first time it's asked for. It takes no
/// words from the caller, so a locked app may ask for it.
#[tauri::command(async)]
pub fn timer_message(engine: tauri::State<'_, Engine>, timer: TimerId) -> Result<Message, Fault> {
    let client = engine.client()?;
    let refused = |detail: &str| Fault::BadName {
        detail: detail.to_owned(),
    };
    let timer = client
        .timers()?
        .timers
        .into_iter()
        .find(|stored| stored.id == timer)
        .ok_or_else(|| refused("this timer was deleted"))?;
    let text = [timer.name.as_str().to_owned(), timer.id.into()]
        .into_iter()
        .find_map(|blank: String| {
            MessageText::try_from(format!("{{{blank}}}"))
                .ok()
                .filter(|text| text.blanks() == [blank.as_str()])
        })
        .ok_or_else(|| refused("rename this timer with letters, digits and spaces to show it"))?;
    let stored = client.messages()?.messages;
    if let Some(message) = stored.iter().find(|message| message.text == text) {
        return Ok(message.clone());
    }
    let name = label(
        format!("{} countdown", timer.name.as_str()),
        "a message's name",
    )?;
    store_message(&client, stored, name, text)
}

/// Deletes a stored timer, taking it off the stage.
#[tauri::command(async)]
pub fn timer_delete(engine: tauri::State<'_, Engine>, id: TimerId) -> Result<Timer, Fault> {
    Ok(engine.client()?.timer_delete(&id)?)
}

/// Puts back the timer a delete took, under its own id.
#[tauri::command(async)]
pub fn timer_restore(engine: tauri::State<'_, Engine>, gone: Timer) -> Result<Timer, Fault> {
    Ok(engine.client()?.timer_add(&gone)?)
}

/// Replaces a stored timer's name and setting; a started one keeps its old setting until reset.
#[tauri::command(async)]
pub fn timer_update(
    engine: tauri::State<'_, Engine>,
    id: TimerId,
    name: String,
    kind: TimerKind,
    at_zero: Option<AtZero>,
    overrun: Option<Overrun>,
) -> Result<Timer, Fault> {
    let name = label(name, "a timer's name")?;
    Ok(engine.client()?.timer_update(&Timer {
        id,
        name,
        kind,
        at_zero,
        overrun: overrun.unwrap_or_default(),
    })?)
}

/// Puts a song, passage or media item in a playlist, at the end unless `at` says where.
#[tauri::command(async)]
pub fn playlist_add(
    engine: tauri::State<'_, Engine>,
    id: PlaylistId,
    cue: Cue,
    at: Option<u32>,
) -> Result<Playlist, Fault> {
    Ok(engine
        .client()?
        .playlist_add(&id, &PlaylistAdd { cue, at })?)
}

#[tauri::command(async)]
pub fn playlist_theme(
    engine: tauri::State<'_, Engine>,
    id: PlaylistId,
    theme: Option<ThemeId>,
) -> Result<Playlist, Fault> {
    Ok(engine
        .client()?
        .playlist_theme(&id, &PlaylistTheme { theme })?)
}

#[tauri::command(async)]
pub fn playlist_remove(
    engine: tauri::State<'_, Engine>,
    id: PlaylistId,
    at: u32,
    was: Cue,
) -> Result<Playlist, Fault> {
    Ok(engine.client()?.playlist_remove(&id, at, Some(&was))?)
}

/// Changes one playlist item where it is, refused when another item is there by now.
#[tauri::command(async)]
pub fn playlist_replace(
    engine: tauri::State<'_, Engine>,
    id: PlaylistId,
    at: u32,
    cue: Cue,
    was: Cue,
) -> Result<Playlist, Fault> {
    let change = PlaylistReplace {
        cue,
        was: Some(was),
    };
    Ok(engine.client()?.playlist_replace(&id, at, &change)?)
}

/// Puts a playlist in the folder the operator named, or takes it out of one when `folder` is null.
#[tauri::command(async)]
pub fn playlist_folder(
    engine: tauri::State<'_, Engine>,
    id: PlaylistId,
    folder: Option<String>,
) -> Result<Playlist, Fault> {
    let folder = folder
        .map(|folder| label(folder, "a folder's name"))
        .transpose()?;
    Ok(engine
        .client()?
        .playlist_folder(&id, &PlaylistFolder { folder })?)
}

#[tauri::command(async)]
pub fn playlist_rename(
    engine: tauri::State<'_, Engine>,
    id: PlaylistId,
    name: String,
) -> Result<Playlist, Fault> {
    let name = label(name, "a playlist's name")?;
    Ok(engine
        .client()?
        .playlist_rename(&id, &PlaylistName { name })?)
}

/// Deletes a playlist; the app keeps what came back so Undo can put it back as it was.
#[tauri::command(async)]
pub fn playlist_delete(
    engine: tauri::State<'_, Engine>,
    id: PlaylistId,
) -> Result<Playlist, Fault> {
    Ok(engine.client()?.playlist_delete(&id)?)
}

/// Puts back a playlist Delete took, with its id, items and folder.
#[tauri::command(async)]
pub fn playlist_restore(
    engine: tauri::State<'_, Engine>,
    playlist: Playlist,
) -> Result<Playlist, Fault> {
    Ok(engine.client()?.playlist_create(&playlist)?)
}

#[tauri::command(async)]
pub fn playlist_move(
    engine: tauri::State<'_, Engine>,
    id: PlaylistId,
    from: u32,
    to: u32,
    was: Cue,
) -> Result<Playlist, Fault> {
    let step = PlaylistMove {
        from,
        to,
        was: Some(was),
    };
    Ok(engine.client()?.playlist_move(&id, &step)?)
}

#[tauri::command(async)]
pub fn bibles(engine: tauri::State<'_, Engine>) -> Result<BibleList, Fault> {
    Ok(engine.client()?.bibles()?)
}

/// The passage a typed reference names, read by the engine so the app takes every form the CLI
/// and MCP take, such as "jn 3 16".
#[tauri::command(async)]
pub fn bible_lookup(
    engine: tauri::State<'_, Engine>,
    bible: BibleId,
    lookup: BibleLookup,
) -> Result<BibleVerses, Fault> {
    Ok(engine.client()?.bible_lookup(&bible, &lookup)?)
}

#[tauri::command(async)]
pub fn bible_search(
    engine: tauri::State<'_, Engine>,
    bible: BibleId,
    search: BibleSearch,
) -> Result<BibleHits, Fault> {
    Ok(engine.client()?.bible_search(&bible, &search)?)
}

#[tauri::command(async)]
pub fn media(engine: tauri::State<'_, Engine>) -> Result<MediaList, Fault> {
    Ok(engine.client()?.media()?)
}

/// The media ids the library lacks that playlists, layouts or macros still name.
#[tauri::command(async)]
pub fn missing_media(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::library::MissingMediaList, Fault> {
    Ok(engine.client()?.missing_media()?)
}

#[tauri::command(async)]
pub fn slides(engine: tauri::State<'_, Engine>, cue: Cue) -> Result<SlideList, Fault> {
    Ok(engine.client()?.slides(&cue)?)
}

/// The audience screen as it looks now or, with `settled`, once it has finished moving to the
/// live slide, as PNG bytes the web view gets as an `ArrayBuffer` rather than a JSON array of
/// numbers.
#[tauri::command(async)]
pub fn frame(
    engine: tauri::State<'_, Engine>,
    settled: Option<bool>,
    width: Option<u32>,
) -> Result<tauri::ipc::Response, Fault> {
    Ok(tauri::ipc::Response::new(
        engine
            .client()?
            .audience_frame(settled.unwrap_or_default(), width)?,
    ))
}

/// A picture or presentation in Media, shrunk to the engine's thumbnail size, as PNG bytes like
/// `frame`.
#[tauri::command(async)]
pub fn media_thumbnail(
    engine: tauri::State<'_, Engine>,
    id: MediaId,
) -> Result<tauri::ipc::Response, Fault> {
    Ok(tauri::ipc::Response::new(
        engine.client()?.media_thumbnail(&id)?,
    ))
}

/// A stage screen, the first unless `screen` names the other, with the first started timer, as
/// PNG bytes like `frame`.
#[tauri::command(async)]
pub fn stage_frame(
    engine: tauri::State<'_, Engine>,
    screen: Option<livepresenter_api::stage::StageScreen>,
) -> Result<tauri::ipc::Response, Fault> {
    let asked = livepresenter_api::stage::StageQuery {
        timer: None,
        screen,
    };
    Ok(tauri::ipc::Response::new(
        engine.client()?.stage_frame(&asked)?,
    ))
}

/// The stage screen drawn for a slide that need not be live, as PNG bytes like `frame`.
#[tauri::command(async)]
pub fn stage_preview(
    engine: tauri::State<'_, Engine>,
    preview: livepresenter_api::stage::StagePreview,
) -> Result<tauri::ipc::Response, Fault> {
    Ok(tauri::ipc::Response::new(
        engine.client()?.stage_preview(&preview)?,
    ))
}

/// The stream screen, which carries the words overlay, as PNG bytes like `frame`.
#[tauri::command(async)]
pub fn stream_frame(
    engine: tauri::State<'_, Engine>,
    settled: Option<bool>,
    width: Option<u32>,
) -> Result<tauri::ipc::Response, Fault> {
    Ok(tauri::ipc::Response::new(
        engine
            .client()?
            .stream_frame(settled.unwrap_or_default(), width)?,
    ))
}

/// A song file the operator picked, read but not yet imported: what the import sheet shows.
#[derive(Debug, Serialize)]
pub struct SongFile {
    song: Song,
    slides: usize,
    exists: bool,
    /// What a `ProPresenter` file holds that the song won't bring over.
    left_out: Vec<String>,
}

/// The bytes the web view sent as the request's raw body.
fn body<'a>(request: &'a Request<'_>) -> Result<&'a [u8], Fault> {
    match request.body() {
        InvokeBody::Raw(bytes) => Ok(bytes),
        InvokeBody::Json(_) => Err(unreadable("the app sent no file")),
    }
}

/// A header the web view set, which it percent-encodes so names outside ASCII survive.
fn header(request: &Request<'_>, name: &str) -> Result<String, Fault> {
    let bad = || unreadable(format!("the app sent no readable {name}"));
    let text = request
        .headers()
        .get(name)
        .and_then(|value| value.to_str().ok())
        .ok_or_else(bad)?;
    let mut bytes = Vec::with_capacity(text.len());
    let mut rest = text.as_bytes();
    while let Some((&first, tail)) = rest.split_first() {
        if first == b'%' {
            let (hex, after) = tail.split_at_checked(2).ok_or_else(bad)?;
            // from_str_radix takes a leading sign, so "%+a" would read as 0x0a without this.
            if !hex.iter().all(u8::is_ascii_hexdigit) {
                return Err(bad());
            }
            let hex = std::str::from_utf8(hex).map_err(|_| bad())?;
            bytes.push(u8::from_str_radix(hex, 16).map_err(|_| bad())?);
            rest = after;
        } else {
            bytes.push(first);
            rest = tail;
        }
    }
    String::from_utf8(bytes).map_err(|_| bad())
}

enum SongFormat {
    SongSelect,
    ProPresenter,
}

fn song_format(request: &Request<'_>) -> Result<SongFormat, Fault> {
    match header(request, "x-format")?.as_str() {
        "songselect" => Ok(SongFormat::SongSelect),
        "propresenter" => Ok(SongFormat::ProPresenter),
        _ => Err(unreadable(
            "the app can import SongSelect and ProPresenter song files",
        )),
    }
}

/// Reads a picked song file with the same parser the engine runs, so the sheet can show what
/// importing it would store before anything is stored.
#[tauri::command(async)]
pub fn song_file(
    engine: tauri::State<'_, Engine>,
    request: Request<'_>,
) -> Result<SongFile, Fault> {
    let file = body(&request)?;
    let mut left_out = Vec::new();
    let song = match song_format(&request)? {
        SongFormat::SongSelect => {
            let text = songselect::decode(file).map_err(unreadable)?;
            if songselect::is_openlyrics(&text) {
                engine.client()?.song_import(&SongImport {
                    file: text,
                    id: None,
                    preview: true,
                })?
            } else {
                songselect::parse(&text, None).map_err(unreadable)?
            }
        }
        SongFormat::ProPresenter => {
            let read = propresenter::read(file, None).map_err(unreadable)?;
            left_out = read.left_out;
            read.song
        }
    };
    let exists = engine
        .client()?
        .songs()?
        .songs
        .iter()
        .any(|stored| stored.id == song.id);
    let slides = song
        .sections
        .iter()
        .map(|section| section.slides().count())
        .sum();
    Ok(SongFile {
        song,
        slides,
        exists,
        left_out,
    })
}

#[tauri::command(async)]
pub fn song_file_import(
    engine: tauri::State<'_, Engine>,
    request: Request<'_>,
) -> Result<Song, Fault> {
    let file = body(&request)?;
    let client = engine.client()?;
    Ok(match song_format(&request)? {
        SongFormat::SongSelect => client.song_import(&SongImport {
            file: songselect::decode(file).map_err(unreadable)?,
            id: None,
            preview: false,
        })?,
        SongFormat::ProPresenter => client.song_import_pro(&ProImport::default(), file)?,
    })
}

/// What New song holds: the words as typed or pasted, headings such as "Chorus" included.
#[derive(Debug, serde::Deserialize)]
#[serde(deny_unknown_fields)]
pub struct NewSong {
    id: SongId,
    title: String,
    words: String,
}

/// Stores a song the operator typed, refusing an id the library already has.
#[tauri::command(async)]
pub fn song_new(engine: tauri::State<'_, Engine>, song: NewSong) -> Result<Song, Fault> {
    let song = songselect::typed(song.id, &song.title, &song.words).map_err(unreadable)?;
    Ok(engine.client()?.song_add(&song)?)
}

/// Deletes a song; the app keeps what came back so Undo can put it back as it was.
#[tauri::command(async)]
pub fn song_delete(engine: tauri::State<'_, Engine>, id: SongId) -> Result<Song, Fault> {
    Ok(engine.client()?.song_delete(&id)?)
}

/// Puts back a song Delete took, with its id, words and arrangements.
#[tauri::command(async)]
pub fn song_restore(engine: tauri::State<'_, Engine>, song: Song) -> Result<Song, Fault> {
    Ok(engine.client()?.song_add(&song)?)
}

/// Stores the song a picked file holds in place of the one with its id, as the preview showed it.
/// Whether the app starts the screens again itself, as it does when it runs from LivePresenter.app.
#[tauri::command]
pub fn engine_restarts() -> bool {
    #[cfg(target_os = "macos")]
    return crate::bundled::bundle_dir().is_some();
    #[cfg(not(target_os = "macos"))]
    false
}

/// Why the screens can't start, or that they still run the version before; null when all is well.
#[tauri::command]
pub fn engine_notice() -> Option<serde_json::Value> {
    #[cfg(target_os = "macos")]
    return serde_json::to_value(crate::bundled::notice()).ok();
    #[cfg(not(target_os = "macos"))]
    None
}

/// Shows the file the screens can't start with in the Finder, which a headless run never opens.
#[tauri::command(async)]
pub fn engine_trouble_show(engine: tauri::State<'_, Engine>) -> bool {
    #[cfg(target_os = "macos")]
    return !headless()
        && engine
            .home()
            .is_some_and(|home| crate::bundled::show_trouble(&home));
    #[cfg(not(target_os = "macos"))]
    engine.home().is_none()
}

/// Starts the screens again when they stopped answering.
#[tauri::command(async)]
pub fn engine_restart(engine: tauri::State<'_, Engine>) -> Result<(), String> {
    let home = engine
        .home()
        .ok_or("The app has no engine home to restart")?;
    #[cfg(target_os = "macos")]
    return crate::bundled::restart_engine(&home);
    #[cfg(not(target_os = "macos"))]
    Err(format!(
        "Quit LivePresenter and open it again ({})",
        home.display()
    ))
}

/// Stores a song over the one with its id; `back` says it is an Undo, whose boxes the song held before.
#[tauri::command(async)]
pub fn song_replace(
    engine: tauri::State<'_, Engine>,
    song: Song,
    opened: Option<Song>,
    back: Option<bool>,
) -> Result<Song, Fault> {
    let client = engine.client()?.anyway(back.unwrap_or_default());
    Ok(client.song_update(&song, opened.as_ref())?)
}

/// Takes the next piece of the picked file the x-upload header names; the piece at offset 0
/// starts a new file, so several files can arrive at once.
#[tauri::command(async)]
pub fn media_file_chunk(
    engine: tauri::State<'_, Engine>,
    request: Request<'_>,
) -> Result<(), Fault> {
    let key = upload_key(&request)?;
    let offset: u64 = header(&request, "x-offset")?
        .parse()
        .map_err(|_| unreadable("the app sent no readable x-offset"))?;
    let chunk = body(&request)?;
    let mut uploads = engine
        .uploads
        .lock()
        .unwrap_or_else(PoisonError::into_inner);
    if offset == 0 {
        uploads.remove(&key);
        if uploads.len() >= UPLOADS_HELD {
            let oldest = uploads
                .iter()
                .min_by_key(|(_, upload)| upload.started)
                .map(|(key, _)| key.clone());
            if let Some(oldest) = oldest {
                uploads.remove(&oldest);
            }
        }
        uploads.insert(key.clone(), Upload::create()?);
    }
    let written = u64::try_from(chunk.len())
        .ok()
        .and_then(|len| offset.checked_add(len))
        .filter(|written| *written <= MEDIA_FILE_MAX_BYTES);
    let Some(written) = written else {
        uploads.remove(&key);
        return Err(unreadable(format!(
            "a media file is at most {MEDIA_FILE_MAX_BYTES} bytes"
        )));
    };
    let current = uploads
        .get_mut(&key)
        .filter(|current| current.written == offset)
        .ok_or_else(|| unreadable("the file arrived out of order; pick it again"))?;
    current
        .file
        .write_all(chunk)
        .map_err(|error| unreadable(format!("couldn't hold the file: {error}")))?;
    current.written = written;
    Ok(())
}

/// Sends the file the web view sent in pieces, such as a slide deck, to the media library under
/// the id and name it chose. On a refusal the file is kept, so it can try again with another id.
#[tauri::command(async)]
pub fn media_file_import(
    engine: tauri::State<'_, Engine>,
    request: Request<'_>,
) -> Result<MediaSummary, Fault> {
    let id = MediaId::try_from(header(&request, "x-id")?).map_err(unreadable)?;
    let name = Label::try_from(header(&request, "x-name")?).map_err(unreadable)?;
    let client = engine.client()?;
    let key = upload_key(&request)?;
    let upload = take_upload(&engine, &key)?;
    let file = std::fs::File::open(&upload.path)
        .map_err(|error| unreadable(format!("couldn't read the file back: {error}")))?;
    let stored = client.media_import(&id, &name, file);
    if stored.is_err() {
        engine
            .uploads
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .insert(key, upload);
    }
    Ok(stored?)
}

/// The x-upload name the web view gave a picked file it sends in pieces.
fn upload_key(request: &Request<'_>) -> Result<String, Fault> {
    let key = header(request, "x-upload")?;
    if key.is_empty()
        || key.len() > 64
        || !key.bytes().all(|b| b.is_ascii_alphanumeric() || b == b'-')
    {
        return Err(unreadable("the app sent no readable x-upload"));
    }
    Ok(key)
}

fn take_upload(engine: &Engine, key: &str) -> Result<Upload, Fault> {
    engine
        .uploads
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .remove(key)
        .ok_or_else(|| unreadable("the app sent no file"))
}

/// The Mac's own folder picker, for a folder of pictures to import. A headless run never opens
/// it, since nothing a loop starts may put a window on screen.
#[tauri::command]
pub async fn pick_picture_folder() -> Result<Option<String>, Fault> {
    if headless() {
        return Err(Fault::NoPicker {
            detail: "the folder picker doesn't open in a headless run",
        });
    }
    let Some(picked) = rfd::AsyncFileDialog::new()
        .set_title("Choose a folder of pictures")
        .pick_folder()
        .await
    else {
        return Ok(None);
    };
    match picked.path().to_str() {
        Some(path) => Ok(Some(path.to_owned())),
        None => Err(Fault::NoPicker {
            detail: "that folder's path isn't valid text; rename it or pick another",
        }),
    }
}

/// The Mac's own folder picker, opened at ProPresenter's library folder when there is one. A
/// headless run never opens it, since nothing a loop starts may put a window on screen.
#[tauri::command]
pub async fn pick_propresenter_folder() -> Result<Option<String>, Fault> {
    if headless() {
        return Err(Fault::NoPicker {
            detail: "the folder picker doesn't open in a headless run",
        });
    }
    let mut dialog = rfd::AsyncFileDialog::new().set_title("Choose your ProPresenter folder");
    if let Some(folder) = propresenter::bring::default_folder().filter(|folder| folder.is_dir()) {
        dialog = dialog.set_directory(folder);
    }
    let Some(picked) = dialog.pick_folder().await else {
        return Ok(None);
    };
    match picked.path().to_str() {
        Some(path) => Ok(Some(path.to_owned())),
        None => Err(Fault::NoPicker {
            detail: "that folder's path isn't valid text; rename it or pick another",
        }),
    }
}

/// ProPresenter's library folders found where it usually keeps them, for the welcome to offer.
#[tauri::command]
pub fn propresenter_folders() -> Vec<String> {
    propresenter::bring::usual_folders()
        .into_iter()
        .filter_map(|folder| folder.to_str().map(str::to_owned))
        .collect()
}

/// The bring under way or last run, for the sheet to count and its Cancel to stop.
#[derive(Default)]
pub struct Bringing(Mutex<Arc<propresenter::bring::Progress>>);

impl Bringing {
    fn current(&self) -> Arc<propresenter::bring::Progress> {
        Arc::clone(&self.0.lock().unwrap_or_else(PoisonError::into_inner))
    }

    fn start(&self) -> Arc<propresenter::bring::Progress> {
        let fresh = Arc::default();
        *self.0.lock().unwrap_or_else(PoisonError::into_inner) = Arc::clone(&fresh);
        fresh
    }
}

/// Every song and playlist in a ProPresenter folder that the library lacks, each with what
/// happened to it and what it left out.
#[tauri::command(async)]
pub fn propresenter_bring(
    engine: tauri::State<'_, Engine>,
    bringing: tauri::State<'_, Bringing>,
    folder: String,
) -> Result<Vec<propresenter::bring::Brought>, Fault> {
    let progress = bringing.start();
    propresenter::bring::bring(&engine.client()?, std::path::Path::new(&folder), &progress).map_err(
        |error| match error {
            propresenter::bring::BringError::Client(error) => Fault::from(error),
            other => unreadable(other),
        },
    )
}

/// How many of its songs and playlists the bring under way has brought, of all it found.
#[tauri::command]
pub fn propresenter_bring_progress(
    bringing: tauri::State<'_, Bringing>,
) -> propresenter::bring::Songs {
    bringing.current().songs()
}

/// Stops the bring under way once the song, playlist or media file it's on has landed, keeping
/// what landed.
#[tauri::command]
pub fn propresenter_bring_cancel(bringing: tauri::State<'_, Bringing>) {
    bringing.current().stop();
}

/// What a folder of pictures would come in as, before it's sent.
#[derive(Debug, Serialize)]
pub struct PictureFolder {
    pictures: usize,
    left_out: usize,
    bytes: u64,
}

/// How many pictures the folder holds and their size, or why it can't come in.
#[tauri::command(async)]
pub fn picture_folder(folder: PathBuf) -> Result<PictureFolder, Fault> {
    let found = livepresenter_api::picture_folder::pictures(&folder).map_err(unreadable)?;
    let bytes = found
        .pictures
        .iter()
        .filter_map(|picture| std::fs::metadata(picture).ok())
        .map(|meta| meta.len())
        .sum();
    Ok(PictureFolder {
        pictures: found.pictures.len(),
        left_out: found.left_out,
        bytes,
    })
}

/// Sends a folder's pictures to the media library as one presentation, a page per picture.
#[tauri::command(async)]
pub fn media_folder_import(
    engine: tauri::State<'_, Engine>,
    id: MediaId,
    name: Label,
    folder: PathBuf,
) -> Result<MediaSummary, Fault> {
    let found = livepresenter_api::picture_folder::pictures(&folder).map_err(unreadable)?;
    Ok(engine
        .client()?
        .media_import_pictures(&id, &name, found.pictures)?)
}

/// Imports the playlist bundle the web view sent in pieces, with its songs, themes and media.
#[tauri::command(async)]
pub fn bundle_import(
    engine: tauri::State<'_, Engine>,
    request: Request<'_>,
) -> Result<BundleImported, Fault> {
    let client = engine.client()?;
    let upload = take_upload(&engine, &upload_key(&request)?)?;
    let file = std::fs::File::open(&upload.path)
        .map_err(|error| unreadable(format!("couldn't read the file back: {error}")))?;
    Ok(client.playlist_import(file)?)
}

/// The largest file of each kind the engine takes, so the web view can refuse a bigger one
/// before reading it into memory.
#[derive(Debug, Serialize)]
pub struct ImportLimits {
    songselect: usize,
    propresenter: usize,
    pptx: u64,
    pdf: u64,
    theme: u64,
    bible: usize,
    bundle: u64,
}

#[tauri::command]
pub fn import_limits() -> ImportLimits {
    ImportLimits {
        songselect: songselect::SONGSELECT_MAX_BYTES,
        propresenter: propresenter::PRO_FILE_MAX_BYTES,
        pptx: MEDIA_FILE_MAX_BYTES,
        pdf: MEDIA_PDF_MAX_BYTES,
        theme: THEME_FILE_MAX_BYTES,
        bible: BIBLE_FILE_MAX_BYTES,
        bundle: BUNDLE_MAX_BYTES,
    }
}

/// Imports the translation the operator picked, its USFM books already joined into one file.
#[tauri::command(async)]
pub fn bible_file_import(
    engine: tauri::State<'_, Engine>,
    request: Request<'_>,
) -> Result<BibleImported, Fault> {
    let about = BibleImport {
        id: BibleId::try_from(header(&request, "x-id")?).map_err(unreadable)?,
        name: Label::try_from(header(&request, "x-name")?).map_err(unreadable)?,
        license: Label::try_from(header(&request, "x-license")?).map_err(unreadable)?,
    };
    Ok(engine.client()?.bible_import(&about, body(&request)?)?)
}

#[tauri::command(async)]
pub fn media_settings(
    engine: tauri::State<'_, Engine>,
    id: MediaId,
    settings: livepresenter_api::library::MediaSettings,
) -> Result<MediaSummary, Fault> {
    Ok(engine.client()?.media_settings(&id, &settings)?)
}

#[tauri::command(async)]
pub fn media_folder(
    engine: tauri::State<'_, Engine>,
    id: MediaId,
    folder: livepresenter_api::library::MediaFolder,
) -> Result<MediaSummary, Fault> {
    Ok(engine.client()?.media_folder(&id, &folder)?)
}

#[tauri::command(async)]
pub fn media_rename(
    engine: tauri::State<'_, Engine>,
    id: MediaId,
    name: String,
) -> Result<MediaSummary, Fault> {
    let name = label(name, "a media item's name")?;
    Ok(engine
        .client()?
        .media_rename(&id, &livepresenter_api::library::MediaName { name })?)
}

/// Puts `with`'s file in `id`'s place and `id`'s in `with`'s; the same swap again puts both back.
#[tauri::command(async)]
pub fn media_swap(
    engine: tauri::State<'_, Engine>,
    id: MediaId,
    with: MediaId,
) -> Result<MediaSummary, Fault> {
    Ok(engine
        .client()?
        .media_swap(&id, &livepresenter_api::library::MediaSwap { with })?)
}

/// Deletes a media item and its file, which can't be brought back.
#[tauri::command(async)]
pub fn media_delete(engine: tauri::State<'_, Engine>, id: MediaId) -> Result<MediaSummary, Fault> {
    Ok(engine.client()?.media_delete(&id)?)
}

#[tauri::command(async)]
pub fn media_volume(
    engine: tauri::State<'_, Engine>,
    id: MediaId,
    volume: livepresenter_api::library::MediaVolume,
) -> Result<MediaSummary, Fault> {
    Ok(engine.client()?.media_volume(&id, &volume)?)
}

#[tauri::command(async)]
pub fn audio_play(
    engine: tauri::State<'_, Engine>,
    play: livepresenter_api::audio::AudioPlay,
) -> Result<livepresenter_api::audio::AudioStatus, Fault> {
    Ok(engine.client()?.audio_play(&play)?)
}

#[tauri::command(async)]
pub fn audio_stop(
    engine: tauri::State<'_, Engine>,
    stop: livepresenter_api::audio::AudioStop,
) -> Result<livepresenter_api::audio::AudioStatus, Fault> {
    Ok(engine.client()?.audio_stop(&stop)?)
}

#[tauri::command(async)]
pub fn audio_pause(
    engine: tauri::State<'_, Engine>,
    pause: livepresenter_api::audio::AudioPause,
) -> Result<livepresenter_api::audio::AudioStatus, Fault> {
    Ok(engine.client()?.audio_pause(&pause)?)
}

#[tauri::command(async)]
pub fn audio_status(
    engine: tauri::State<'_, Engine>,
) -> Result<livepresenter_api::audio::AudioStatus, Fault> {
    Ok(engine.client()?.audio_status()?)
}
