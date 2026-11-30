use std::fmt::Write as _;
use std::fs;
use std::io::Write;
use std::net::{Ipv4Addr, SocketAddr, TcpStream};
use std::path::{Path, PathBuf};
use std::time::Duration;

use anyhow::{Context, Result, bail};

#[derive(Debug)]
pub struct Home {
    dir: PathBuf,
    token: String,
}

impl Home {
    pub fn open(dir: PathBuf) -> Result<Self> {
        create_private_dir(&dir)?;
        refuse_if_running(&dir.join(livepresenter_api::home::ENGINE_FILE))?;
        let token = new_token()?;
        write_private(
            &dir.join(livepresenter_api::home::TOKEN_FILE),
            token.as_bytes(),
        )?;
        Ok(Self { dir, token })
    }

    pub fn dir(&self) -> &Path {
        &self.dir
    }

    pub fn token(&self) -> &str {
        &self.token
    }

    pub fn engine_file(&self) -> PathBuf {
        self.dir.join(livepresenter_api::home::ENGINE_FILE)
    }

    pub fn remove_engine_file(&self) {
        let path = self.engine_file();
        if let Err(error) = fs::remove_file(&path) {
            tracing::warn!(path = %path.display(), %error, "couldn't remove the engine file");
        }
    }
}

pub fn write_private(path: &Path, bytes: &[u8]) -> Result<()> {
    let staging = path.with_extension("partial");
    let mut options = fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let mut file = options
        .open(&staging)
        .with_context(|| format!("creating {}", staging.display()))?;
    file.write_all(bytes)
        .and_then(|()| file.sync_all())
        .with_context(|| format!("writing {}", staging.display()))?;
    fs::rename(&staging, path).with_context(|| format!("moving {} into place", path.display()))
}

fn create_private_dir(dir: &Path) -> Result<()> {
    let mut builder = fs::DirBuilder::new();
    builder.recursive(true);
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    builder
        .create(dir)
        .with_context(|| format!("creating the home folder {}", dir.display()))?;
    if !dir.is_dir() {
        bail!("{} isn't a folder", dir.display());
    }
    Ok(())
}

fn refuse_if_running(engine_file: &Path) -> Result<()> {
    let Ok(text) = fs::read_to_string(engine_file) else {
        return Ok(());
    };
    let Ok(engine) = serde_json::from_str::<livepresenter_api::EngineFile>(&text) else {
        return Ok(());
    };
    let address = SocketAddr::from((Ipv4Addr::LOCALHOST, engine.port));
    if TcpStream::connect_timeout(&address, Duration::from_millis(300)).is_ok() {
        bail!(
            "an engine (pid {}) is already serving this home on port {}; stop it or pass another --home",
            engine.pid,
            engine.port
        );
    }
    Ok(())
}

fn new_token() -> Result<String> {
    let mut bytes = [0_u8; 32];
    getrandom::fill(&mut bytes)
        .map_err(|error| anyhow::anyhow!("no system randomness: {error}"))?;
    Ok(bytes.iter().fold(String::with_capacity(64), |mut hex, b| {
        let _ = write!(hex, "{b:02x}");
        hex
    }))
}
