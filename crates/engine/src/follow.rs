//! Following a main Mac as its backup: the main's address and whether this Mac follows it, kept
//! in follow.json, the main's key in the Keychain, and asking the main what it shows.

use std::collections::BTreeSet;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use anyhow::Result;
use livepresenter_api::follow::{FollowStatus, QUIET_AFTER_MS};
use livepresenter_api::{Me, Scope, State, routes};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::keychain::Item;
use crate::settings::Store;

const SERVICE: &str = "LivePresenter backup";
const ACCOUNT: &str = "main key";
const ASK_TIMEOUT: Duration = Duration::from_secs(2);
const ANSWER_MAX_BYTES: u64 = 1024 * 1024;
/// How many fields one answer can hold that this build doesn't know.
const NEW_FIELDS_MAX: usize = 1000;
const LOCAL_NETWORK: &str = "; check that both Macs are on the same network, and that LivePresenter is on in System Settings › Privacy & Security › Local Network";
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
    /// The main's key, once read from the Keychain, so it isn't read at every beat.
    key: Option<String>,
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
    Off,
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

    pub fn mode(&self) -> Mode {
        self.kept.get().mode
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
        let (me, _) = ask::<Me>(&address, key, routes::ME)?;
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
        ask::<State>(&address, key, routes::LIVE)?;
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
            key: Some(key.to_owned()),
            at: Some(Instant::now()),
            ..Heard::default()
        };
        Ok(self.status())
    }

    /// # Errors
    /// This Mac isn't a backup, or follow.json can't be saved.
    pub fn switch(&self, mode: Mode) -> Result<FollowStatus, Refusal> {
        let mut kept = self.kept.get();
        if kept.mode == Mode::Off {
            return Err(Refusal::Off);
        }
        if kept.mode != mode {
            kept.mode = mode;
            self.kept.set(kept).map_err(Refusal::Store)?;
            let mut heard = self.lock();
            *heard = Heard {
                key: heard.key.take(),
                ..Heard::default()
            };
        }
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

    /// What the main shows now, and what can't be shown of it because the main runs a newer
    /// LivePresenter. Blocks for up to two seconds.
    ///
    /// # Errors
    /// Why the main's answer didn't come or couldn't be read, to show the operator.
    pub fn fetch(&self) -> Result<(State, Option<String>), String> {
        let Some(address) = self.kept.get().address else {
            return Err("no main Mac is set".into());
        };
        let cached = self.lock().key.clone();
        let key = if let Some(key) = cached {
            key
        } else {
            let key = match self.key.find() {
                Ok(Some(key)) => String::from_utf8(key).map_err(|_| "the kept key isn't text")?,
                Ok(None) => {
                    return Err(
                        "the main's key is missing from the Keychain; set the main again".into(),
                    );
                }
                Err(error) => return Err(format!("the Keychain couldn't be read: {error:#}")),
            };
            self.lock().key = Some(key.clone());
            key
        };
        let (state, new) = ask(&address, &key, routes::LIVE).map_err(|refusal| match refusal {
            Refusal::Refused(why) | Refusal::Unreachable(why) | Refusal::Invalid(why) => why,
            Refusal::Off | Refusal::Store(_) => "the main couldn't be asked".into(),
        })?;
        let new = Vec::from_iter(new).join(", ");
        let missing = format!(
            "everything on the main, which runs a newer LivePresenter; update this Mac (new there: {new})"
        );
        Ok((state, (!new.is_empty()).then_some(missing)))
    }

    pub fn answered(&self) {
        let mut heard = self.lock();
        heard.at = Some(Instant::now());
        heard.problem = None;
    }

    /// Notes why the main didn't answer; true when the reason is new, so it is logged once.
    pub fn unanswered(&self, why: String) -> bool {
        let mut heard = self.lock();
        let new = heard.problem.as_ref() != Some(&why);
        heard.problem = Some(why);
        new
    }

    /// Notes what the backup can't show yet; true when it changed, so it is logged once.
    pub fn waiting(&self, what: Option<String>) -> bool {
        let mut heard = self.lock();
        let changed = heard.waiting != what;
        heard.waiting = what;
        changed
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

/// Whether the main couldn't be found at all, which macOS also says of a Mac on this network when
/// it keeps this app off it.
fn unfound(error: &ureq::Error) -> bool {
    use std::io::ErrorKind::{HostUnreachable, NetworkUnreachable};
    match error {
        ureq::Error::HostNotFound | ureq::Error::Timeout(ureq::Timeout::Resolve) => true,
        ureq::Error::Io(error) => {
            matches!(error.kind(), HostUnreachable | NetworkUnreachable)
                || error.to_string().contains("failed to lookup address")
        }
        _ => false,
    }
}

/// Reads an answer from a main that may be newer, leaving out each field this build doesn't know
/// and naming it. One is found by renaming it: the same refusal then gives its new name.
fn read<T: DeserializeOwned>(mut answer: Value) -> Option<(T, BTreeSet<String>)> {
    let mut new = BTreeSet::new();
    for _ in 0..NEW_FIELDS_MAX {
        let refusal = match T::deserialize(&answer) {
            Ok(read) => return Some((read, new)),
            Err(error) => error.to_string(),
        };
        let (field, _) = refusal.strip_prefix("unknown field `")?.split_once('`')?;
        // Still sorted where it was, so another new field beside it isn't refused first.
        let renamed = format!("{field}\0");
        let told = refusal.replacen(&format!("`{field}`"), &format!("`{renamed}`"), 1);
        let mut places = Vec::new();
        holders(&answer, field, "", &mut places);
        let place = places.into_iter().find(|place| {
            let mut probe = answer.clone();
            if let Some(Value::Object(object)) = probe.pointer_mut(place)
                && let Some(value) = object.remove(field)
            {
                object.insert(renamed.clone(), value);
            }
            T::deserialize(&probe).is_err_and(|error| error.to_string() == told)
        })?;
        let holder = answer.pointer_mut(&place)?.as_object_mut()?;
        holder.remove(field)?;
        new.insert(field.to_owned());
    }
    None
}

/// Where each object in `value` with `field` is, as JSON pointers.
fn holders(value: &Value, field: &str, at: &str, places: &mut Vec<String>) {
    match value {
        Value::Object(object) => {
            if object.contains_key(field) {
                places.push(at.to_owned());
            }
            for (name, value) in object {
                holders(value, field, &format!("{at}/{name}"), places);
            }
        }
        Value::Array(items) => {
            for (index, value) in items.iter().enumerate() {
                holders(value, field, &format!("{at}/{index}"), places);
            }
        }
        _ => {}
    }
}

/// What the main answered, and the fields of it this build doesn't know.
fn ask<T: DeserializeOwned>(
    address: &str,
    key: &str,
    path: &str,
) -> Result<(T, BTreeSet<String>), Refusal> {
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
            Refusal::Unreachable(
                if matches!(error, ureq::Error::Timeout(_)) && !unfound(&error) {
                    "the main took over 2 seconds to answer".to_owned()
                } else {
                    let hint = if unfound(&error) { LOCAL_NETWORK } else { "" };
                    format!("the main couldn't be reached: {error}{hint}")
                },
            )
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
        .ok()
        .and_then(read)
        .ok_or_else(|| {
            Refusal::Unreachable(
                "the main gave an answer this Mac can't read; are both on the same LivePresenter version?".into(),
            )
        })
}
