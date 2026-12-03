//! The phone remote's password and whether it is on.
//! The password lives only in the Keychain; the engine holds a salted hash of it while it runs.

use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};

use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::keychain::Item;
use crate::settings::Store;

const SERVICE: &str = "LivePresenter phone remote";
const ACCOUNT: &str = "password";

/// Kept in remote.json so the remote comes back on after a restart; the password isn't in it.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kept {
    #[serde(default)]
    on: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    port: Option<u16>,
}

#[derive(Debug)]
pub struct Remote {
    password: Item,
    kept: Store<Kept>,
    state: Mutex<Signins>,
}

#[derive(Debug, Default)]
struct Signins {
    salt: [u8; 32],
    hash: Option<[u8; 32]>,
}

impl Remote {
    /// # Errors
    /// remote.json can't be read, or the Keychain can't be read while the remote is on.
    pub fn open(path: PathBuf) -> Result<Self> {
        let remote = Self {
            password: Item::new(SERVICE, ACCOUNT),
            kept: Store::open(path)?,
            state: Mutex::default(),
        };
        let mut state = remote.lock();
        getrandom::fill(&mut state.salt)
            .map_err(|error| anyhow::anyhow!("no system randomness: {error}"))?;
        if remote.kept.get().on {
            if let Some(password) = remote.password.find()? {
                state.hash = Some(hash(&state.salt, &password));
            } else {
                tracing::warn!(
                    "the phone remote was on but its password is gone from the Keychain; it stays off"
                );
            }
        }
        drop(state);
        Ok(remote)
    }

    /// The port phones reach, when the remote is on.
    pub fn port(&self) -> Option<u16> {
        self.lock().hash.map(|_| {
            self.kept
                .get()
                .port
                .unwrap_or(livepresenter_api::remote::DEFAULT_PORT)
        })
    }

    /// Keeps a new password.
    /// # Errors
    /// The Keychain or remote.json couldn't be written.
    pub fn turn_on(&self, password: &str, port: u16) -> Result<()> {
        let mut state = self.lock();
        self.password.store(password.as_bytes())?;
        self.kept
            .set(Kept {
                on: true,
                port: Some(port),
            })
            .context("saving remote.json")?;
        state.hash = Some(hash(&state.salt, password.as_bytes()));
        Ok(())
    }

    /// # Errors
    /// The password couldn't be taken out of the Keychain, or remote.json couldn't be written;
    /// the remote is off either way.
    pub fn turn_off(&self) -> Result<()> {
        let mut state = self.lock();
        state.hash = None;
        self.kept
            .set(Kept::default())
            .context("saving remote.json")?;
        self.password.forget()
    }

    fn lock(&self) -> MutexGuard<'_, Signins> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn hash(salt: &[u8; 32], password: &[u8]) -> [u8; 32] {
    Sha256::new()
        .chain_update(salt)
        .chain_update(password)
        .finalize()
        .into()
}
