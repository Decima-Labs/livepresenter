//! The operator UI's only way to the engine: the public HTTP API, through the same client the CLI
//! uses. The web view can't open connections of its own, and never sees the token.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::path::PathBuf;

use livepresenter_api::client::{Client, ClientError};
use livepresenter_api::library::{BibleList, Cue, MediaList, PlaylistList, SlideList, SongList};
use livepresenter_api::macros::MacroList;
use livepresenter_api::messages::MessageList;
use livepresenter_api::timers::TimerList;
use livepresenter_api::{Command, State, ThemeList, home};
use serde::Serialize;

#[derive(Debug)]
pub struct Engine {
    home: Option<PathBuf>,
    token: Token,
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
        }
    }

    /// A fresh client each call, so the app finds an engine that started or restarted after it.
    fn client(&self) -> Result<Client, Fault> {
        let home = self.home.as_deref().ok_or(Fault::NoHome)?;
        let token = match &self.token {
            Token::Local => None,
            Token::Given(token) => Some(token.as_str()),
            Token::Unusable => return Err(Fault::BadToken),
        };
        Ok(Client::from_home(home, token)?)
    }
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
pub fn themes(engine: tauri::State<'_, Engine>) -> Result<ThemeList, Fault> {
    Ok(engine.client()?.themes()?)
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

#[tauri::command(async)]
pub fn songs(engine: tauri::State<'_, Engine>) -> Result<SongList, Fault> {
    Ok(engine.client()?.songs()?)
}

#[tauri::command(async)]
pub fn playlists(engine: tauri::State<'_, Engine>) -> Result<PlaylistList, Fault> {
    Ok(engine.client()?.playlists()?)
}

#[tauri::command(async)]
pub fn bibles(engine: tauri::State<'_, Engine>) -> Result<BibleList, Fault> {
    Ok(engine.client()?.bibles()?)
}

#[tauri::command(async)]
pub fn media(engine: tauri::State<'_, Engine>) -> Result<MediaList, Fault> {
    Ok(engine.client()?.media()?)
}

#[tauri::command(async)]
pub fn slides(engine: tauri::State<'_, Engine>, cue: Cue) -> Result<SlideList, Fault> {
    Ok(engine.client()?.slides(&cue)?)
}

/// The audience screen as the engine last drew it, as PNG bytes the web view gets as an
/// `ArrayBuffer` rather than a JSON array of numbers.
#[tauri::command(async)]
pub fn frame(engine: tauri::State<'_, Engine>) -> Result<tauri::ipc::Response, Fault> {
    Ok(tauri::ipc::Response::new(
        engine.client()?.audience_frame()?,
    ))
}

/// The stage screen with the first started timer, as PNG bytes like `frame`.
#[tauri::command(async)]
pub fn stage_frame(engine: tauri::State<'_, Engine>) -> Result<tauri::ipc::Response, Fault> {
    Ok(tauri::ipc::Response::new(
        engine.client()?.stage_frame(None)?,
    ))
}

/// The stream screen, which carries the words overlay, as PNG bytes like `frame`.
#[tauri::command(async)]
pub fn stream_frame(engine: tauri::State<'_, Engine>) -> Result<tauri::ipc::Response, Fault> {
    Ok(tauri::ipc::Response::new(engine.client()?.stream_frame()?))
}
