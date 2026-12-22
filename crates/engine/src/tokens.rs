use std::collections::{BTreeMap, BTreeSet};
use std::fmt::Write as _;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result, bail};
use livepresenter_api::{Grant, MintedToken, NewToken, Scope, TokenInfo, TokenKind, TokenList};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

pub const LOCAL_ID: &str = "local";
const MAX_TOKENS: usize = 256;

#[derive(Debug, Clone)]
pub struct Caller {
    pub id: String,
    pub grant: Grant,
}

#[derive(Debug)]
pub struct Tokens {
    path: PathBuf,
    local_hash: String,
    store: Mutex<Store>,
}

#[derive(Debug, Clone)]
struct Store {
    tokens: BTreeMap<String, TokenInfo>,
    on_disk: Option<String>,
    /// The ids revoked since the file was last saved, which it still holds.
    unsaved: BTreeSet<String>,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Stored {
    sha256: String,
    info: TokenInfo,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct TokensFile {
    tokens: Vec<Stored>,
}

#[derive(Debug, thiserror::Error)]
pub enum MintError {
    #[error("this engine already holds {MAX_TOKENS} tokens; revoke one first")]
    Full,
    #[error(transparent)]
    Save(#[from] anyhow::Error),
}

#[derive(Debug, thiserror::Error)]
pub enum RevokeError {
    #[error("the local token is replaced each time the engine starts, so it can't be revoked")]
    Local,
    #[error("no token has the id {0}")]
    Unknown(String),
    #[error("the token is revoked until the engine restarts, but the token file couldn't be saved")]
    Unsaved(#[source] anyhow::Error),
}

impl Tokens {
    pub fn open(path: PathBuf, local_token: &str) -> Result<Self> {
        let on_disk = read_if_present(&path)?;
        let tokens = match &on_disk {
            Some(bytes) => load(bytes).with_context(|| {
                format!(
                    "{} isn't a valid token file; move it aside to start with no minted tokens",
                    path.display()
                )
            })?,
            None => BTreeMap::new(),
        };
        if on_disk.is_some() {
            make_private(&path)?;
        }
        Ok(Self {
            path,
            local_hash: digest_bytes(local_token.as_bytes()),
            store: Mutex::new(Store {
                tokens,
                on_disk: on_disk.as_deref().map(digest_bytes),
                unsaved: BTreeSet::new(),
            }),
        })
    }

    pub fn resolve(&self, authorization: &[u8]) -> Option<Caller> {
        let presented = std::str::from_utf8(authorization)
            .ok()?
            .strip_prefix("Bearer ")?;
        let hash = digest_bytes(presented.as_bytes());
        if hash == self.local_hash {
            return Some(Caller {
                id: LOCAL_ID.to_owned(),
                grant: Grant::Human {
                    scopes: [Scope::Admin].into(),
                },
            });
        }
        self.lock().tokens.get(&hash).map(|info| Caller {
            id: info.id.clone(),
            grant: info.grant.clone(),
        })
    }

    /// Whether the token with `id` still works.
    pub fn holds(&self, id: &str) -> bool {
        id == LOCAL_ID || self.lock().tokens.values().any(|info| info.id == id)
    }

    pub fn list(&self) -> TokenList {
        let mut tokens: Vec<TokenInfo> = self.lock().tokens.values().cloned().collect();
        tokens.sort_by_key(|info| (info.created_unix, info.id.clone()));
        TokenList { tokens }
    }

    pub fn mint(&self, new: NewToken) -> Result<MintedToken, MintError> {
        let mut store = self.lock();
        if store.tokens.len() >= MAX_TOKENS {
            return Err(MintError::Full);
        }
        let prefix = match new.grant.kind() {
            TokenKind::Human => "lp_hum_",
            TokenKind::Device => "lp_dev_",
            TokenKind::Agent => livepresenter_api::AGENT_TOKEN,
        };
        let token = format!("{prefix}{}", random_hex(32)?);
        let info = TokenInfo {
            id: format!("tok_{}", random_hex(6)?),
            name: new.name,
            grant: new.grant,
            created_unix: SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map_or(0, |age| age.as_secs()),
        };
        let mut next = store.clone();
        next.tokens
            .insert(digest_bytes(token.as_bytes()), info.clone());
        self.save(&mut next)?;
        *store = next;
        Ok(MintedToken { token, info })
    }

    pub fn revoke(&self, id: &str) -> Result<TokenList, RevokeError> {
        if id == LOCAL_ID {
            return Err(RevokeError::Local);
        }
        {
            let mut store = self.lock();
            let before = store.tokens.len();
            store.tokens.retain(|_, info| info.id != id);
            if store.tokens.len() == before && !store.unsaved.contains(id) {
                return Err(RevokeError::Unknown(id.to_owned()));
            }
            store.unsaved.insert(id.to_owned());
            let mut next = store.clone();
            self.save(&mut next).map_err(RevokeError::Unsaved)?;
            *store = next;
        }
        Ok(self.list())
    }

    fn save(&self, store: &mut Store) -> Result<()> {
        let file = TokensFile {
            tokens: store
                .tokens
                .iter()
                .map(|(sha256, info)| Stored {
                    sha256: sha256.clone(),
                    info: info.clone(),
                })
                .collect(),
        };
        let bytes = serde_json::to_vec_pretty(&file)?;
        store.on_disk = Some(crate::home::replace_own_file(
            &self.path,
            store.on_disk.as_deref(),
            &bytes,
        )?);
        store.unsaved.clear();
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, Store> {
        self.store.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn load(bytes: &[u8]) -> Result<BTreeMap<String, TokenInfo>> {
    let file: TokensFile = crate::home::parse_own_file(bytes)?;
    if file.tokens.len() > MAX_TOKENS {
        bail!(
            "it holds {} tokens; an engine keeps at most {MAX_TOKENS}",
            file.tokens.len()
        );
    }
    let mut ids = BTreeSet::new();
    let mut tokens = BTreeMap::new();
    for Stored { sha256, info } in file.tokens {
        if !is_lower_hex(&sha256, 64) {
            bail!(
                "{} has a sha256 that isn't 64 lowercase hex digits",
                info.id
            );
        }
        if !info
            .id
            .strip_prefix("tok_")
            .is_some_and(|rest| is_lower_hex(rest, 12))
        {
            bail!("{:?} isn't an id the engine mints", info.id);
        }
        if !ids.insert(info.id.clone()) {
            bail!("the id {} appears twice", info.id);
        }
        if tokens.insert(sha256, info).is_some() {
            bail!("two tokens share one sha256");
        }
    }
    Ok(tokens)
}

/// The most any of the engine's own files holds: a library of `SONGS_MAX` songs of a few KiB each.
pub(crate) const STORE_MAX_BYTES: u64 = 32 * 1024 * 1024;

/// Reads one of the engine's own files: never through a symlink, never a FIFO or device that
/// could block the engine, and never more than it could have written.
pub(crate) fn read_if_present(path: &Path) -> Result<Option<Vec<u8>>> {
    read_own_file(path, STORE_MAX_BYTES)
}

/// As `read_if_present`, for a file the engine writes larger than its settings files.
pub(crate) fn read_own_file(path: &Path, most: u64) -> Result<Option<Vec<u8>>> {
    use std::io::Read;
    let mut options = std::fs::OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::custom_flags(
        &mut options,
        libc::O_NOFOLLOW | libc::O_NONBLOCK,
    );
    let file = match options.open(path) {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(None),
        Err(_) if std::fs::symlink_metadata(path).is_ok_and(|m| m.file_type().is_symlink()) => {
            bail!(
                "{} is a symlink; the engine only reads files it wrote",
                path.display()
            )
        }
        Err(error) => return Err(error).with_context(|| format!("reading {}", path.display())),
    };
    let metadata = file
        .metadata()
        .with_context(|| format!("reading {}", path.display()))?;
    if !metadata.is_file() {
        bail!(
            "{} isn't a plain file; the engine only reads files it wrote",
            path.display()
        );
    }
    let mut bytes = Vec::new();
    file.take(most + 1)
        .read_to_end(&mut bytes)
        .with_context(|| format!("reading {}", path.display()))?;
    if bytes.len() as u64 > most {
        bail!(
            "{} is over {} MiB, far more than the engine writes",
            path.display(),
            most / 1024 / 1024
        );
    }
    Ok(Some(bytes))
}

fn make_private(path: &Path) -> Result<()> {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let mode = std::fs::metadata(path)
            .with_context(|| format!("reading {}", path.display()))?
            .permissions()
            .mode();
        if mode & 0o077 != 0 {
            std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))
                .with_context(|| format!("making {} private to you", path.display()))?;
            tracing::warn!(path = %path.display(), was = format!("{:o}", mode & 0o777), "made the token file private to you");
        }
    }
    Ok(())
}

fn is_lower_hex(text: &str, len: usize) -> bool {
    text.len() == len && text.bytes().all(|b| matches!(b, b'0'..=b'9' | b'a'..=b'f'))
}

pub(crate) fn digest_bytes(bytes: &[u8]) -> String {
    hex(&Sha256::digest(bytes))
}

pub(crate) fn random_hex(bytes: usize) -> Result<String> {
    let mut buffer = vec![0_u8; bytes];
    if let Err(error) = getrandom::fill(&mut buffer) {
        bail!("no system randomness: {error}");
    }
    Ok(hex(&buffer))
}

pub(crate) fn hex(bytes: &[u8]) -> String {
    bytes
        .iter()
        .fold(String::with_capacity(bytes.len() * 2), |mut out, b| {
            let _ = write!(out, "{b:02x}");
            out
        })
}
