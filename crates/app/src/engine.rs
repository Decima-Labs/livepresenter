//! The operator UI's only way to the engine: the public HTTP API, through the same client the CLI
//! uses. The web view can't open connections of its own, and never sees the token.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::path::PathBuf;

use livepresenter_api::client::{Client, ClientError};
use livepresenter_api::{Command, State, ThemeList, home};
use serde::Serialize;

#[derive(Debug)]
pub struct Engine {
    home: Option<PathBuf>,
    token: Option<String>,
}

/// Why a request didn't reach the engine or was refused, in a shape the UI can branch on.
#[derive(Debug, Serialize)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Fault {
    NoHome,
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
            token: set("LIVEPRESENTER_TOKEN").and_then(|token| token.into_string().ok()),
        }
    }

    /// A fresh client each call, so the app finds an engine that started or restarted after it.
    fn client(&self) -> Result<Client, Fault> {
        let home = self.home.as_deref().ok_or(Fault::NoHome)?;
        Ok(Client::from_home(home, self.token.as_deref())?)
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
