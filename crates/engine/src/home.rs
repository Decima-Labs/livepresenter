use std::fmt::Write as _;
use std::fs;
use std::fs::{File, TryLockError};
use std::io::{ErrorKind, Write};
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use rustix::fs::{CWD, RenameFlags, renameat_with};
use rustix::io::Errno;

use crate::tokens::{digest_bytes, read_if_present};

#[derive(Debug)]
pub struct Home {
    dir: PathBuf,
    token: String,
    _lock: File,
}

/// Space the engine gives back to itself to start with when the disk is full.
const RESERVE: &str = "reserve";
const RESERVE_BYTES: usize = 1 << 20;

impl Home {
    pub fn open(dir: PathBuf) -> Result<Self> {
        create_private_dir(&dir)?;
        let lock = take_lock(&dir)?;
        remove_if_present(&dir.join(livepresenter_api::home::ENGINE_FILE))?;
        let token = new_token()?;
        let token_file = dir.join(livepresenter_api::home::TOKEN_FILE);
        let reserve = dir.join(RESERVE);
        match write_private(&token_file, token.as_bytes()) {
            Err(error) if crate::media::disk_full(&error) => {
                tracing::warn!("the disk is full; starting on the space kept back for it");
                remove_if_present(&reserve)?;
                write_private(&token_file, token.as_bytes())?;
            }
            written => {
                written?;
                if !reserve.exists()
                    && let Err(error) = write_private(&reserve, &vec![0; RESERVE_BYTES])
                {
                    tracing::warn!(error = format!("{error:#}"), "couldn't keep space back");
                }
            }
        }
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

    /// Tidies up as the engine stops with `result`. Stopped on purpose, it also forgets what was
    /// live and the recording and stream that were going, so its next start begins with clear
    /// screens and neither records nor streams; a crashed engine's next start puts them back, or
    /// says it couldn't.
    pub fn stopped(&self, result: Result<()>) -> Result<()> {
        self.remove_engine_file();
        if result.is_ok() {
            for file in [
                livepresenter_api::home::LIVE_FILE,
                livepresenter_api::home::RECORDING_FILE,
                livepresenter_api::home::STREAMING_FILE,
            ] {
                if let Err(error) = remove_if_present(&self.dir.join(file)) {
                    tracing::warn!(%error, file, "couldn't forget it as the engine stopped");
                }
            }
        }
        result
    }

    pub fn remove_engine_file(&self) {
        let path = self.engine_file();
        if let Err(error) = fs::remove_file(&path) {
            tracing::warn!(path = %path.display(), %error, "couldn't remove the engine file");
        }
    }
}

/// What to tell whoever made a change that `error` kept from being saved.
pub(crate) fn unsaved(error: &anyhow::Error) -> &'static str {
    if crate::media::disk_full(error) {
        "this Mac's disk is full; free some space and try again"
    } else {
        "see the engine log"
    }
}

pub fn write_private(path: &Path, bytes: &[u8]) -> Result<()> {
    let staging = stage_private(path, bytes)?;
    fs::rename(&staging, path).with_context(|| format!("moving {} into place", path.display()))
}

/// Replaces one of the engine's own files with `bytes` only while it still holds what the engine
/// last read (`on_disk` is that digest, or None for no file), so a hand edit is never lost.
/// Returns the digest of what it wrote.
pub(crate) fn replace_own_file(path: &Path, on_disk: Option<&str>, bytes: &[u8]) -> Result<String> {
    let changed = || {
        anyhow::anyhow!(
            "{} changed since the engine read it; restart the engine to load it",
            path.display()
        )
    };
    if read_if_present(path)?
        .as_deref()
        .map(digest_bytes)
        .as_deref()
        != on_disk
    {
        return Err(changed());
    }
    let staging = stage_private(path, bytes)?;
    let flags = if on_disk.is_some() {
        RenameFlags::EXCHANGE
    } else {
        RenameFlags::NOREPLACE
    };
    match renameat_with(CWD, &staging, CWD, path, flags) {
        Ok(()) => {}
        Err(Errno::NOTSUP) => {
            return replace_without_exchange(path, on_disk, &staging, bytes);
        }
        Err(Errno::EXIST | Errno::NOENT) => {
            remove_if_present(&staging)?;
            return Err(changed());
        }
        Err(error) => {
            return Err(error).with_context(|| format!("moving {} into place", path.display()));
        }
    }
    let replaced = read_if_present(&staging).ok().flatten();
    if on_disk.is_some() && replaced.as_deref().map(digest_bytes).as_deref() != on_disk {
        renameat_with(CWD, &staging, CWD, path, RenameFlags::EXCHANGE)
            .with_context(|| format!("putting the edited {} back", path.display()))?;
        remove_if_present(&staging)?;
        return Err(changed());
    }
    if let Err(error) = remove_if_present(&staging) {
        tracing::warn!(
            error = format!("{error:#}"),
            path = %staging.display(),
            "couldn't remove the leftover file after saving"
        );
    }
    Ok(digest_bytes(bytes))
}

/// For a volume such as HFS+ with no atomic exchange: checks the file once more, then renames
/// over it, so a hand edit can be lost only within that instant rather than every save failing.
fn replace_without_exchange(
    path: &Path,
    on_disk: Option<&str>,
    staging: &Path,
    bytes: &[u8],
) -> Result<String> {
    if read_if_present(path)?
        .as_deref()
        .map(digest_bytes)
        .as_deref()
        != on_disk
    {
        remove_if_present(staging)?;
        bail!(
            "{} changed since the engine read it; restart the engine to load it",
            path.display()
        );
    }
    fs::rename(staging, path).with_context(|| format!("moving {} into place", path.display()))?;
    Ok(digest_bytes(bytes))
}

/// Parses one of the engine's own files, naming only the fault and where it is: serde's own
/// message quotes the file, which may hold a secret or a terminal escape.
pub(crate) fn parse_own_file<T: serde::de::DeserializeOwned>(bytes: &[u8]) -> Result<T> {
    serde_json::from_slice(bytes).map_err(|error| {
        anyhow::anyhow!(
            "{}, at line {} column {}",
            livepresenter_api::theme::file_fault(&error),
            error.line(),
            error.column()
        )
    })
}

/// The `format` a file from another LivePresenter gives, whatever else it holds: a newer one's can
/// hold fields this engine refuses.
pub(crate) fn file_format(bytes: &[u8]) -> Option<u32> {
    #[derive(serde::Deserialize)]
    struct Versioned {
        format: u32,
    }
    serde_json::from_slice::<Versioned>(bytes)
        .ok()
        .map(|file| file.format)
}

/// Whether a file failed to parse on something only a newer LivePresenter would have written.
pub(crate) fn from_newer(error: &serde_json::Error) -> bool {
    let message = error.to_string();
    ["unknown field `", "unknown variant `"]
        .iter()
        .any(|start| message.starts_with(start))
}

fn stage_private(path: &Path, bytes: &[u8]) -> Result<PathBuf> {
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
    Ok(staging)
}

pub(crate) fn create_private_dir(dir: &Path) -> Result<()> {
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

pub(crate) fn remove_if_present(path: &Path) -> Result<()> {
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
