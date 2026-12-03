//! The phone remote's password, the phones signed in with it, and the limit on wrong guesses.
//! The password lives only in the Keychain; the engine holds a salted hash of it while it runs.

use std::collections::{HashMap, VecDeque};
use std::net::IpAddr;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use anyhow::{Context, Result};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::keychain::Item;
use crate::settings::Store;
use crate::tokens::random_hex;

const SERVICE: &str = "LivePresenter phone remote";
const ACCOUNT: &str = "password";
const SESSION_FOR: Duration = Duration::from_secs(12 * 60 * 60);
const SESSIONS_AT_MOST: usize = 32;
const TRIES_PER_PEER: u32 = 5;
const FIRST_LOCKOUT: Duration = Duration::from_secs(60);
const LONGEST_LOCKOUT: Duration = Duration::from_secs(15 * 60);
const WRONG_PER_MINUTE: usize = 20;
const PEERS_AT_MOST: usize = 4096;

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
    /// Each signed-in phone's cookie, hashed, and when it ends.
    sessions: HashMap<[u8; 32], Instant>,
    peers: HashMap<IpAddr, Strikes>,
    wrong: VecDeque<Instant>,
}

#[derive(Debug, Default)]
struct Strikes {
    wrong: u32,
    lockouts: u32,
    until: Option<Instant>,
}

pub enum Login {
    /// The new session's cookie.
    In(String),
    Wrong,
    Locked(Duration),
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

    /// Keeps a new password, signing out every phone. If it fails, the old password and the
    /// phones signed in with it stay as they were, on this run and after a restart.
    /// # Errors
    /// The Keychain or remote.json couldn't be written.
    pub fn turn_on(&self, password: &str, port: u16) -> Result<()> {
        let mut state = self.lock();
        let before = self.password.find()?;
        self.password.store(password.as_bytes())?;
        let kept = self.kept.set(Kept {
            on: true,
            port: Some(port),
        });
        if let Err(error) = kept {
            let restored = match before {
                Some(old) => self.password.store(&old),
                None => self.password.forget(),
            };
            if let Err(also) = restored {
                tracing::error!(
                    error = format!("{also:#}"),
                    "couldn't put the phone remote's old password back in the Keychain"
                );
            }
            return Err(error.context("saving remote.json"));
        }
        state.hash = Some(hash(&state.salt, password.as_bytes()));
        state.sessions.clear();
        Ok(())
    }

    /// The password leaves the Keychain first, so the remote stays off after a restart even when
    /// remote.json can't be written.
    /// # Errors
    /// The password couldn't be taken out of the Keychain, or remote.json couldn't be written;
    /// every phone is signed out and refused either way.
    pub fn turn_off(&self) -> Result<()> {
        let mut state = self.lock();
        state.hash = None;
        state.sessions.clear();
        let forgot = self.password.forget();
        let kept = self.kept.set(Kept::default()).context("saving remote.json");
        forgot.and(kept).map(drop)
    }

    /// # Errors
    /// No randomness for the session's cookie.
    pub fn login(&self, peer: IpAddr, password: &str) -> Result<Login> {
        let now = Instant::now();
        let mut state = self.lock();
        let Some(want) = state.hash else {
            return Ok(Login::Wrong);
        };
        while state
            .wrong
            .front()
            .is_some_and(|at| now.duration_since(*at) >= FIRST_LOCKOUT)
        {
            state.wrong.pop_front();
        }
        if let Some(wait) = locked(&state, peer, now) {
            return Ok(Login::Locked(wait));
        }
        if fixed_time_eq(&hash(&state.salt, password.as_bytes()), &want) {
            state.peers.remove(&peer);
            return begin(&mut state, now).map(Login::In);
        }
        state.wrong.push_back(now);
        if state.peers.len() >= PEERS_AT_MOST {
            state
                .peers
                .retain(|_, strikes| strikes.until.is_some_and(|until| until > now));
        }
        let strikes = state.peers.entry(peer).or_default();
        strikes.wrong += 1;
        if strikes.wrong >= TRIES_PER_PEER {
            strikes.wrong = 0;
            strikes.lockouts = strikes.lockouts.saturating_add(1);
            let doubled = FIRST_LOCKOUT * (1 << (strikes.lockouts.min(5) - 1));
            strikes.until = Some(now + doubled.min(LONGEST_LOCKOUT));
        }
        Ok(Login::Wrong)
    }

    pub fn signed_in(&self, cookie: &str) -> bool {
        let key: [u8; 32] = Sha256::digest(cookie.as_bytes()).into();
        let state = self.lock();
        state.hash.is_some()
            && state
                .sessions
                .get(&key)
                .is_some_and(|ends| *ends > Instant::now())
    }

    pub fn sign_out(&self, cookie: &str) {
        let key: [u8; 32] = Sha256::digest(cookie.as_bytes()).into();
        self.lock().sessions.remove(&key);
    }

    pub fn phones(&self) -> u32 {
        let now = Instant::now();
        let count = self
            .lock()
            .sessions
            .values()
            .filter(|ends| **ends > now)
            .count();
        u32::try_from(count).unwrap_or(u32::MAX)
    }

    fn lock(&self) -> MutexGuard<'_, Signins> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn begin(state: &mut Signins, now: Instant) -> Result<String> {
    state.sessions.retain(|_, ends| *ends > now);
    while state.sessions.len() >= SESSIONS_AT_MOST {
        let Some(oldest) = state
            .sessions
            .iter()
            .min_by_key(|(_, ends)| **ends)
            .map(|(key, _)| *key)
        else {
            break;
        };
        state.sessions.remove(&oldest);
    }
    let cookie = random_hex(32)?;
    state
        .sessions
        .insert(Sha256::digest(cookie.as_bytes()).into(), now + SESSION_FOR);
    Ok(cookie)
}

/// How long the peer must wait: its own lockout, or everyone's once too many wrong guesses came
/// in the last minute from anywhere.
fn locked(state: &Signins, peer: IpAddr, now: Instant) -> Option<Duration> {
    let own = state
        .peers
        .get(&peer)
        .and_then(|strikes| strikes.until)
        .filter(|until| *until > now);
    let everyone = (state.wrong.len() >= WRONG_PER_MINUTE)
        .then(|| state.wrong.front().map(|at| *at + FIRST_LOCKOUT))
        .flatten();
    own.into_iter()
        .chain(everyone)
        .max()
        .map(|until| until - now)
}

fn hash(salt: &[u8; 32], password: &[u8]) -> [u8; 32] {
    Sha256::new()
        .chain_update(salt)
        .chain_update(password)
        .finalize()
        .into()
}

fn fixed_time_eq(a: &[u8; 32], b: &[u8; 32]) -> bool {
    a.iter().zip(b).fold(0, |diff, (x, y)| diff | (x ^ y)) == 0
}
