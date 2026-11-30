use std::path::{Path, PathBuf};
use std::time::Duration;

use crate::{Command, EngineFile, Health, State, home, routes};

const FRAME_LIMIT_BYTES: u64 = 64 * 1024 * 1024;

#[derive(Debug, thiserror::Error)]
pub enum ClientError {
    #[error(
        "no engine is running for {home}: {file} is missing; start the engine with --home {home}"
    )]
    NotRunning { home: PathBuf, file: PathBuf },
    #[error(
        "no engine is running for {home}: {file} was left by an engine that stopped; start the engine with --home {home}"
    )]
    Stale { home: PathBuf, file: PathBuf },
    #[error("couldn't read {path}: {source}")]
    Read {
        path: PathBuf,
        source: std::io::Error,
    },
    #[error("{path} isn't a valid engine file: {source}")]
    EngineFile {
        path: PathBuf,
        source: serde_json::Error,
    },
    #[error("the engine refused the request with HTTP {0}")]
    Status(u16),
    #[error("couldn't reach the engine: {0}")]
    Transport(ureq::Error),
}

impl From<ureq::Error> for ClientError {
    fn from(error: ureq::Error) -> Self {
        match error {
            ureq::Error::StatusCode(code) => Self::Status(code),
            other => Self::Transport(other),
        }
    }
}

#[derive(Debug)]
pub struct Client {
    base: String,
    authorization: String,
    agent: ureq::Agent,
}

impl Client {
    pub fn from_home(home_dir: &Path) -> Result<Self, ClientError> {
        let engine_path = home_dir.join(home::ENGINE_FILE);
        if !engine_path.is_file() {
            return Err(ClientError::NotRunning {
                home: home_dir.to_path_buf(),
                file: engine_path,
            });
        }
        if !engine_holds_lock(home_dir)? {
            return Err(ClientError::Stale {
                home: home_dir.to_path_buf(),
                file: engine_path,
            });
        }
        let engine_text = read(&engine_path)?;
        let engine: EngineFile =
            serde_json::from_str(&engine_text).map_err(|source| ClientError::EngineFile {
                path: engine_path,
                source,
            })?;
        let token = read(&home_dir.join(home::TOKEN_FILE))?;
        Ok(Self::new(engine.port, token.trim()))
    }

    #[must_use]
    pub fn new(port: u16, token: &str) -> Self {
        let agent = ureq::Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(10)))
            .build()
            .into();
        Self {
            base: format!("http://127.0.0.1:{port}"),
            authorization: format!("Bearer {token}"),
            agent,
        }
    }

    pub fn health(&self) -> Result<Health, ClientError> {
        Ok(self
            .agent
            .get(format!("{}{}", self.base, routes::HEALTH))
            .call()?
            .body_mut()
            .read_json()?)
    }

    pub fn state(&self) -> Result<State, ClientError> {
        Ok(self
            .agent
            .get(format!("{}{}", self.base, routes::STATE))
            .header("Authorization", &self.authorization)
            .call()?
            .body_mut()
            .read_json()?)
    }

    pub fn send(&self, command: &Command) -> Result<State, ClientError> {
        Ok(self
            .agent
            .post(format!("{}{}", self.base, routes::COMMANDS))
            .header("Authorization", &self.authorization)
            .send_json(command)?
            .body_mut()
            .read_json()?)
    }

    pub fn audience_frame(&self) -> Result<Vec<u8>, ClientError> {
        Ok(self
            .agent
            .get(format!("{}{}", self.base, routes::AUDIENCE_FRAME))
            .header("Authorization", &self.authorization)
            .call()?
            .body_mut()
            .with_config()
            .limit(FRAME_LIMIT_BYTES)
            .read_to_vec()?)
    }
}

fn engine_holds_lock(home_dir: &Path) -> Result<bool, ClientError> {
    let path = home_dir.join(home::LOCK_FILE);
    let file = match std::fs::File::open(&path) {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(false),
        Err(source) => return Err(ClientError::Read { path, source }),
    };
    match file.try_lock_shared() {
        Ok(()) => Ok(false),
        Err(std::fs::TryLockError::WouldBlock) => Ok(true),
        Err(std::fs::TryLockError::Error(source)) => Err(ClientError::Read { path, source }),
    }
}

fn read(path: &Path) -> Result<String, ClientError> {
    std::fs::read_to_string(path).map_err(|source| ClientError::Read {
        path: path.to_path_buf(),
        source,
    })
}
