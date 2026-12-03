//! Following a main Mac as its backup: the main's address and whether this Mac follows it, kept
//! in follow.json, the main's key in the Keychain, and asking the main what it shows.

use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use anyhow::Result;
use livepresenter_api::follow::{FollowStatus, QUIET_AFTER_MS};
use livepresenter_api::{Me, Scope, State, routes};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use crate::keychain::Item;
use crate::settings::Store;

const SERVICE: &str = "LivePresenter backup";
const ACCOUNT: &str = "main key";
const ASK_TIMEOUT: Duration = Duration::from_secs(2);
const ANSWER_MAX_BYTES: u64 = 1024 * 1024;
const KEY_MAX_CHARS: usize = 200;
const ADDRESS_MAX_CHARS: usize = 300;

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Mode {
    #[default]
    Off,
    Following,
    TookOver,
}

/// Kept in follow.json so a backup follows again after a restart, and one taken over stays so;
/// the key isn't in it.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kept {
    #[serde(default)]
    mode: Mode,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    address: Option<String>,
}

#[derive(Debug, Default)]
struct Heard {
    at: Option<Instant>,
    waiting: Option<String>,
    problem: Option<String>,
}

#[derive(Debug)]
pub struct Follow {
    kept: Store<Kept>,
    key: Item,
    heard: Mutex<Heard>,
}

pub enum Refusal {
    Invalid(String),
    Refused(String),
    Unreachable(String),
    Store(anyhow::Error),
}

impl Follow {
    /// # Errors
    /// follow.json can't be read.
    pub fn open(path: PathBuf) -> Result<Self> {
        Ok(Self {
            kept: Store::open(path)?,
            key: Item::new(SERVICE, ACCOUNT),
            heard: Mutex::default(),
        })
    }

    pub fn status(&self) -> FollowStatus {
        let kept = self.kept.get();
        let address = kept.address.unwrap_or_default();
        let main = main_name(&address);
        match kept.mode {
            Mode::Off => FollowStatus::Off,
            Mode::TookOver => FollowStatus::TookOver { main, address },
            Mode::Following => {
                let heard = self.lock();
                let heard_ago_ms = heard
                    .at
                    .map(|at| u64::try_from(at.elapsed().as_millis()).unwrap_or(u64::MAX));
                FollowStatus::Following {
                    main,
                    address,
                    heard_ago_ms,
                    quiet: heard_ago_ms.is_none_or(|ago| ago > QUIET_AFTER_MS),
                    waiting: heard.waiting.clone(),
                    problem: heard.problem.clone(),
                }
            }
        }
    }

    /// Asks the main with the key before keeping either, so a wrong address or key changes nothing.
    ///
    /// # Errors
    /// The address or key is malformed, the main can't be reached or refuses the key, the key
    /// can do more than watch, or the key or follow.json can't be saved.
    pub fn set(&self, address: &str, key: &str) -> Result<FollowStatus, Refusal> {
        let address = checked_address(address).map_err(Refusal::Invalid)?;
        check_key(key).map_err(Refusal::Invalid)?;
        let me: Me = ask(&address, key, routes::ME)?;
        if me
            .grant
            .scopes()
            .into_iter()
            .any(|scope| scope != Scope::LiveView)
        {
            return Err(Refusal::Refused(
                "that key can do more than watch; make one on the main with livepresenter tokens new --kind device --scope live:view \"Backup Mac\"".into(),
            ));
        }
        let _: State = ask(&address, key, routes::LIVE)?;
        self.key.store(key.as_bytes()).map_err(Refusal::Store)?;
        let kept = Kept {
            mode: Mode::Following,
            address: Some(address),
        };
        if let Err(error) = self.kept.set(kept) {
            let _ = self.key.forget();
            return Err(Refusal::Store(error));
        }
        *self.lock() = Heard {
            at: Some(Instant::now()),
            ..Heard::default()
        };
        Ok(self.status())
    }

    /// # Errors
    /// The key or follow.json can't be removed.
    pub fn forget(&self) -> Result<FollowStatus, Refusal> {
        self.kept.set(Kept::default()).map_err(Refusal::Store)?;
        *self.lock() = Heard::default();
        self.key.forget().map_err(Refusal::Store)?;
        Ok(FollowStatus::Off)
    }

    fn lock(&self) -> MutexGuard<'_, Heard> {
        self.heard.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// The main's name as its address gives it: `booth-mac` for `http://booth-mac.local:1026`.
fn main_name(address: &str) -> String {
    let host = address.strip_prefix("http://").unwrap_or(address);
    let host = host.rsplit_once(':').map_or(host, |(host, _)| host);
    host.strip_suffix(".local").unwrap_or(host).to_owned()
}

/// `http://host:port`, as `network status` on the main gives it, with no path, user or query.
fn checked_address(address: &str) -> Result<String, String> {
    let wrong = || {
        "the address must be the main's from its network status, such as http://booth-mac.local:1026"
            .to_owned()
    };
    let address = address.trim();
    if address.chars().count() > ADDRESS_MAX_CHARS {
        return Err(wrong());
    }
    let rest = address.strip_prefix("http://").ok_or_else(wrong)?;
    let rest = rest.strip_suffix('/').unwrap_or(rest);
    let (host, port) = rest.rsplit_once(':').ok_or_else(wrong)?;
    let port_ok = port.parse::<u16>().is_ok_and(|port| port != 0);
    let host_ok = !host.is_empty()
        && host
            .chars()
            .all(|c| c.is_ascii_alphanumeric() || matches!(c, '.' | '-'));
    if !port_ok || !host_ok {
        return Err(wrong());
    }
    Ok(format!("http://{host}:{port}"))
}

fn check_key(key: &str) -> Result<(), String> {
    let ok = key.starts_with("lp_")
        && key.len() <= KEY_MAX_CHARS
        && key.chars().all(|c| c.is_ascii_alphanumeric() || c == '_');
    if ok {
        Ok(())
    } else {
        Err(
            "that isn't a LivePresenter key; make one on the main with livepresenter tokens new"
                .into(),
        )
    }
}

fn ask<T: DeserializeOwned>(address: &str, key: &str, path: &str) -> Result<T, Refusal> {
    let agent: ureq::Agent = ureq::Agent::config_builder()
        .https_only(false)
        .proxy(None)
        .max_redirects(0)
        .http_status_as_error(false)
        .timeout_global(Some(ASK_TIMEOUT))
        .user_agent(format!(
            "LivePresenter/{} backup",
            env!("CARGO_PKG_VERSION")
        ))
        .build()
        .into();
    let mut response = agent
        .get(format!("{address}{path}"))
        .header("Authorization", format!("Bearer {key}"))
        .header("Accept", "application/json")
        .call()
        .map_err(|error| {
            Refusal::Unreachable(if matches!(error, ureq::Error::Timeout(_)) {
                "the main took over 2 seconds to answer".to_owned()
            } else {
                format!("the main couldn't be reached: {error}")
            })
        })?;
    match response.status().as_u16() {
        200 => {}
        401 | 403 => {
            return Err(Refusal::Refused(
                "the main didn't take the key; make a new one there".into(),
            ));
        }
        code => return Err(Refusal::Unreachable(format!("the main answered {code}"))),
    }
    response
        .body_mut()
        .with_config()
        .limit(ANSWER_MAX_BYTES)
        .read_json()
        .map_err(|_| {
            Refusal::Unreachable(
                "the main gave an answer this Mac can't read; are both on the same LivePresenter version?".into(),
            )
        })
}
