use std::fmt::Write as _;
use std::fs;
use std::fs::{File, TryLockError};
use std::io::{ErrorKind, Write};
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};

#[derive(Debug)]
pub struct Home {
    dir: PathBuf,
    token: String,
    _lock: File,
}

impl Home {
    pub fn open(dir: PathBuf) -> Result<Self> {
        create_private_dir(&dir)?;
        let lock = take_lock(&dir)?;
        remove_if_present(&dir.join(livepresenter_api::home::ENGINE_FILE))?;
        let token = new_token()?;
        write_private(
            &dir.join(livepresenter_api::home::TOKEN_FILE),
            token.as_bytes(),
        )?;
        Ok(Self {
            dir,
            token,
            _lock: lock,
        })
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
    remove_if_present(&staging)?;
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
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
    #[cfg(unix)]
    fs::set_permissions(dir, std::os::unix::fs::PermissionsExt::from_mode(0o700))
        .with_context(|| format!("making the home folder {} private to you", dir.display()))?;
    Ok(())
}

fn take_lock(dir: &Path) -> Result<File> {
    let path = dir.join(livepresenter_api::home::LOCK_FILE);
    let mut options = fs::OpenOptions::new();
    options.write(true).create(true).truncate(false);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let file = options
        .open(&path)
        .with_context(|| format!("opening {}", path.display()))?;
    match file.try_lock() {
        Ok(()) => Ok(file),
        Err(TryLockError::WouldBlock) => bail!(
            "an engine is already serving {}; stop it or pass another --home",
            dir.display()
        ),
        Err(TryLockError::Error(error)) => {
            Err(error).with_context(|| format!("locking {}", path.display()))
        }
    }
}

fn remove_if_present(path: &Path) -> Result<()> {
    match fs::remove_file(path) {
        Err(error) if error.kind() != ErrorKind::NotFound => {
            Err(error).with_context(|| format!("removing {}", path.display()))
        }
        _ => Ok(()),
    }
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
