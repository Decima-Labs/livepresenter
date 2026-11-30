use std::collections::BTreeMap;
use std::fmt::Write as _;
use std::path::PathBuf;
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
    stored: Mutex<BTreeMap<String, TokenInfo>>,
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
    #[error(transparent)]
    Save(#[from] anyhow::Error),
}

impl Tokens {
    pub fn open(path: PathBuf, local_token: &str) -> Result<Self> {
        let stored = match std::fs::read(&path) {
            Ok(bytes) => {
                let file: TokensFile = serde_json::from_slice(&bytes).with_context(|| {
                    format!(
                        "{} isn't a valid token file; move it aside to start with no minted tokens",
                        path.display()
                    )
                })?;
                file.tokens
                    .into_iter()
                    .map(|token| (token.sha256, token.info))
                    .collect()
            }
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => BTreeMap::new(),
            Err(error) => return Err(error).with_context(|| format!("reading {}", path.display())),
        };
        Ok(Self {
            path,
            local_hash: digest(local_token),
            stored: Mutex::new(stored),
        })
    }

    pub fn resolve(&self, authorization: &[u8]) -> Option<Caller> {
        let presented = std::str::from_utf8(authorization)
            .ok()?
            .strip_prefix("Bearer ")?;
        let hash = digest(presented);
        if hash == self.local_hash {
            return Some(Caller {
                id: LOCAL_ID.to_owned(),
                grant: Grant::Human {
                    scopes: [Scope::Admin].into(),
                },
            });
        }
        self.lock().get(&hash).map(|info| Caller {
            id: info.id.clone(),
            grant: info.grant.clone(),
        })
    }

    pub fn list(&self) -> TokenList {
        let mut tokens: Vec<TokenInfo> = self.lock().values().cloned().collect();
        tokens.sort_by_key(|info| (info.created_unix, info.id.clone()));
        TokenList { tokens }
    }

    pub fn mint(&self, new: NewToken) -> Result<MintedToken, MintError> {
        let mut stored = self.lock();
        if stored.len() >= MAX_TOKENS {
            return Err(MintError::Full);
        }
        let prefix = match new.grant.kind() {
            TokenKind::Human => "lp_hum_",
            TokenKind::Device => "lp_dev_",
            TokenKind::Agent => "lp_agt_",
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
        let mut next = stored.clone();
        next.insert(digest(&token), info.clone());
        self.save(&next)?;
        *stored = next;
        Ok(MintedToken { token, info })
    }

    pub fn revoke(&self, id: &str) -> Result<TokenList, RevokeError> {
        if id == LOCAL_ID {
            return Err(RevokeError::Local);
        }
        {
            let mut stored = self.lock();
            let mut next = stored.clone();
            next.retain(|_, info| info.id != id);
            if next.len() == stored.len() {
                return Err(RevokeError::Unknown(id.to_owned()));
            }
            self.save(&next)?;
            *stored = next;
        }
        Ok(self.list())
    }

    fn save(&self, stored: &BTreeMap<String, TokenInfo>) -> Result<()> {
        let file = TokensFile {
            tokens: stored
                .iter()
                .map(|(sha256, info)| Stored {
                    sha256: sha256.clone(),
                    info: info.clone(),
                })
                .collect(),
        };
        crate::home::write_private(&self.path, &serde_json::to_vec_pretty(&file)?)
    }

    fn lock(&self) -> MutexGuard<'_, BTreeMap<String, TokenInfo>> {
        self.stored.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn digest(token: &str) -> String {
    hex(&Sha256::digest(token.as_bytes()))
}

fn random_hex(bytes: usize) -> Result<String> {
    let mut buffer = vec![0_u8; bytes];
    if let Err(error) = getrandom::fill(&mut buffer) {
        bail!("no system randomness: {error}");
    }
    Ok(hex(&buffer))
}

fn hex(bytes: &[u8]) -> String {
    bytes
        .iter()
        .fold(String::with_capacity(bytes.len() * 2), |mut out, b| {
            let _ = write!(out, "{b:02x}");
            out
        })
}
