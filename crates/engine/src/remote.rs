//! The phone remote's paired phones, the PIN that pairs the next one, and the limit on wrong
//! guesses. A phone's cookie is kept in remote.json only as its SHA-256, so the file can't sign
//! anyone in; the PIN lives only in memory.

use std::collections::{HashMap, VecDeque};
use std::net::IpAddr;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use anyhow::{Context, Result};
use livepresenter_api::remote::{
    LABEL_MAX_CHARS, PAIRED_FOR_DAYS, PIN_DIGITS, PIN_LASTS_S, PIN_TRIES, PairedPhone, PairingOpen,
    PairingPin, PhoneRole,
};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::keychain::Item;
use crate::settings::Store;
use crate::tokens::{hex, random_hex};

/// Where the password this remote used to sign in with was kept; it is taken out on start.
const OLD_SERVICE: &str = "LivePresenter phone remote";
const OLD_ACCOUNT: &str = "password";
/// The verify loops shorten a PIN's life with this, never lengthen it.
const PIN_SECONDS_ENV: &str = "LIVEPRESENTER_REMOTE_PIN_SECONDS";
const PAIRED_FOR_S: u64 = PAIRED_FOR_DAYS as u64 * 24 * 60 * 60;
const PHONES_AT_MOST: usize = 32;
const TRIES_PER_PEER: u32 = 5;
const FIRST_LOCKOUT: Duration = Duration::from_secs(60);
const LONGEST_LOCKOUT: Duration = Duration::from_mins(15);
const WRONG_PER_MINUTE: usize = 20;
const PEERS_AT_MOST: usize = 4096;

/// Kept in remote.json so the remote and its phones come back after a restart.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kept {
    #[serde(default)]
    on: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    port: Option<u16>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    phones: Vec<Phone>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Phone {
    id: String,
    label: String,
    role: PhoneRole,
    paired_at: u64,
    /// The SHA-256 of the phone's cookie, in hex.
    key: String,
}

#[derive(Debug)]
pub struct Remote {
    pin_lasts_s: u32,
    kept: Store<Kept>,
    state: Mutex<Signins>,
}

#[derive(Debug, Default)]
struct Signins {
    /// Turned off on this run even though remote.json couldn't say so.
    stopped: bool,
    pending: Option<Pending>,
    seen: HashMap<String, Instant>,
    peers: HashMap<IpAddr, Strikes>,
    wrong: VecDeque<Instant>,
}

#[derive(Debug)]
struct Pending {
    pin: String,
    label: String,
    role: PhoneRole,
    until: Instant,
    wrong: u32,
}

#[derive(Debug, Default)]
struct Strikes {
    wrong: u32,
    lockouts: u32,
    until: Option<Instant>,
}

pub enum Login {
    /// The new phone's cookie.
    In {
        cookie: String,
        label: String,
    },
    Wrong,
    Locked(Duration),
}

impl Remote {
    /// # Errors
    /// remote.json can't be read.
    pub fn open(path: PathBuf) -> Result<Self> {
        let pin_lasts_s = std::env::var(PIN_SECONDS_ENV)
            .ok()
            .and_then(|seconds| seconds.parse::<u32>().ok())
            .filter(|seconds| (1..PIN_LASTS_S).contains(seconds))
            .unwrap_or(PIN_LASTS_S);
        let remote = Self {
            pin_lasts_s,
            kept: Store::open(path)?,
            state: Mutex::default(),
        };
        if remote.kept.get().on
            && let Err(error) = Item::new(OLD_SERVICE, OLD_ACCOUNT).forget()
        {
            tracing::warn!(
                error = format!("{error:#}"),
                "couldn't remove the phone remote's old password from this computer"
            );
        }
        Ok(remote)
    }

    /// The port phones reach, when the remote is on.
    pub fn port(&self) -> Option<u16> {
        let kept = self.kept.get();
        kept.on
            .then(|| kept.port.unwrap_or(livepresenter_api::remote::DEFAULT_PORT))
    }

    /// Phones paired before stay paired, unless this run turned the remote off and remote.json
    /// couldn't say so.
    /// # Errors
    /// remote.json couldn't be written; nothing changes.
    pub fn turn_on(&self, port: u16) -> Result<()> {
        let mut state = self.lock();
        let kept = self.kept.get();
        let phones = if state.stopped {
            Vec::new()
        } else {
            kept.phones
        };
        self.kept
            .set(Kept {
                on: true,
                port: Some(port),
                phones,
            })
            .context("saving remote.json")?;
        state.stopped = false;
        Ok(())
    }

    /// Every phone is unpaired and refused at once, even when remote.json can't be written.
    /// # Errors
    /// remote.json couldn't be written, so the phones come back after a restart.
    pub fn turn_off(&self) -> Result<()> {
        let mut state = self.lock();
        state.pending = None;
        state.seen.clear();
        state.stopped = true;
        self.kept
            .set(Kept::default())
            .context("saving remote.json")
            .map(drop)
    }

    fn reachable(&self, state: &Signins) -> bool {
        !state.stopped && self.kept.get().on
    }

    /// A new PIN for one phone, replacing any waiting; None while the remote is off.
    /// # Errors
    /// No system randomness.
    pub fn pair(&self, label: Option<&str>, role: PhoneRole) -> Result<Option<PairingPin>> {
        let mut state = self.lock();
        if !self.reachable(&state) {
            return Ok(None);
        }
        let label = label
            .map(str::trim)
            .filter(|label| !label.is_empty())
            .unwrap_or("Phone")
            .chars()
            .filter(|c| !c.is_control())
            .take(LABEL_MAX_CHARS)
            .collect::<String>();
        let pin = random_pin()?;
        state.pending = Some(Pending {
            pin: pin.clone(),
            label: label.clone(),
            role,
            until: Instant::now() + Duration::from_secs(self.pin_lasts_s.into()),
            wrong: 0,
        });
        Ok(Some(PairingPin {
            pin,
            label,
            role,
            expires_in_s: self.pin_lasts_s,
        }))
    }

    pub fn pairing(&self) -> Option<PairingOpen> {
        let now = Instant::now();
        let state = self.lock();
        let pending = state
            .pending
            .as_ref()
            .filter(|pending| pending.until > now)?;
        Some(PairingOpen {
            label: pending.label.clone(),
            role: pending.role,
            expires_in_s: u32::try_from((pending.until - now).as_secs())
                .unwrap_or(self.pin_lasts_s),
        })
    }

    /// # Errors
    /// No randomness for the phone's cookie, or remote.json couldn't keep the phone; the PIN
    /// stays waiting.
    pub fn login(&self, peer: IpAddr, pin: &str) -> Result<Login> {
        let now = Instant::now();
        let mut state = self.lock();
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
        let open = self.reachable(&state);
        let right = state.pending.as_ref().is_some_and(|pending| {
            open && pending.until > now && fixed_time_eq(pending.pin.as_bytes(), pin.as_bytes())
        });
        if right && let Some(pending) = state.pending.take() {
            return match self.add_phone(&mut state, &pending, now) {
                Ok(cookie) => {
                    state.peers.remove(&peer);
                    Ok(Login::In {
                        cookie,
                        label: pending.label,
                    })
                }
                Err(error) => {
                    state.pending = Some(pending);
                    Err(error)
                }
            };
        }
        if let Some(pending) = state.pending.as_mut() {
            pending.wrong += 1;
            if pending.wrong >= PIN_TRIES || pending.until <= now {
                state.pending = None;
                tracing::warn!(
                    "the phone remote's PIN stopped working after wrong tries or running out"
                );
            }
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

    fn add_phone(&self, state: &mut Signins, pending: &Pending, now: Instant) -> Result<String> {
        let cookie = random_hex(32)?;
        let id = random_hex(4)?;
        let mut kept = self.kept.get();
        let today = unix_now();
        kept.phones.retain(|phone| current(phone, today));
        while kept.phones.len() >= PHONES_AT_MOST {
            kept.phones.remove(0);
        }
        kept.phones.push(Phone {
            id: id.clone(),
            label: pending.label.clone(),
            role: pending.role,
            paired_at: today,
            key: key_of(&cookie),
        });
        self.kept.set(kept).context("saving remote.json")?;
        state.seen.insert(id, now);
        Ok(cookie)
    }

    /// What the phone holding this cookie may do, when it is paired.
    pub fn phone(&self, cookie: &str) -> Option<PhoneRole> {
        let key = key_of(cookie);
        let mut state = self.lock();
        let open = self.reachable(&state);
        let kept = self.kept.get();
        let today = unix_now();
        let phone = kept
            .phones
            .iter()
            .filter(|_| open)
            .find(|phone| fixed_time_eq(phone.key.as_bytes(), key.as_bytes()))
            .filter(|phone| current(phone, today))?;
        state.seen.insert(phone.id.clone(), Instant::now());
        Some(phone.role)
    }

    /// The phone holding this cookie unpairs itself.
    /// # Errors
    /// remote.json couldn't be written.
    pub fn sign_out(&self, cookie: &str) -> Result<()> {
        let key = key_of(cookie);
        let id = self
            .kept
            .get()
            .phones
            .iter()
            .find(|phone| fixed_time_eq(phone.key.as_bytes(), key.as_bytes()))
            .map(|phone| phone.id.clone());
        id.map_or(Ok(()), |id| self.revoke(&id).map(drop))
    }

    /// False when no phone has that id.
    /// # Errors
    /// remote.json couldn't be written; the phone stays paired.
    pub fn revoke(&self, id: &str) -> Result<bool> {
        let mut state = self.lock();
        let mut kept = self.kept.get();
        let before = kept.phones.len();
        kept.phones.retain(|phone| phone.id != id);
        if kept.phones.len() == before {
            return Ok(false);
        }
        self.kept.set(kept).context("saving remote.json")?;
        state.seen.remove(id);
        Ok(true)
    }

    pub fn phones(&self) -> Vec<PairedPhone> {
        let now = Instant::now();
        let today = unix_now();
        let state = self.lock();
        self.kept
            .get()
            .phones
            .into_iter()
            .filter(|phone| current(phone, today))
            .map(|phone| PairedPhone {
                seen_s_ago: state
                    .seen
                    .get(&phone.id)
                    .map(|at| now.duration_since(*at).as_secs()),
                id: phone.id,
                label: phone.label,
                role: phone.role,
                paired_at: phone.paired_at,
            })
            .collect()
    }

    fn lock(&self) -> MutexGuard<'_, Signins> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn current(phone: &Phone, today: u64) -> bool {
    phone.paired_at.saturating_add(PAIRED_FOR_S) > today
}

fn unix_now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map_or(0, |since| since.as_secs())
}

fn key_of(cookie: &str) -> String {
    hex(&Sha256::digest(cookie.as_bytes()))
}

/// Six digits, each of the million equally likely.
fn random_pin() -> Result<String> {
    let range = 10_u32.pow(u32::try_from(PIN_DIGITS).unwrap_or(6));
    let fair = u32::MAX - u32::MAX % range;
    loop {
        let mut bytes = [0_u8; 4];
        getrandom::fill(&mut bytes)
            .map_err(|error| anyhow::anyhow!("no system randomness: {error}"))?;
        let n = u32::from_le_bytes(bytes);
        if n < fair {
            return Ok(format!("{:0width$}", n % range, width = PIN_DIGITS));
        }
    }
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

fn fixed_time_eq(a: &[u8], b: &[u8]) -> bool {
    a.len() == b.len() && a.iter().zip(b).fold(0, |diff, (x, y)| diff | (x ^ y)) == 0
}
