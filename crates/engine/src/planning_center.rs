//! Planning Center Services: a personal access token kept in the macOS Keychain, the next plans
//! of each service type, and a plan's items. The token's secret lives only in the Keychain and
//! in the Authorization header of a request to Planning Center; it is never logged or answered.

use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use anyhow::{Context, Result};
use livepresenter_api::library::Label;
use livepresenter_api::planning_center::{PlanningCenterPlan, PlanningCenterStatus};
use serde::{Deserialize, Serialize};

use crate::home::{parse_own_file, remove_if_present, write_private};
use crate::tokens::read_if_present;

const SERVICE: &str = "LivePresenter Planning Center";
const ACCOUNT: &str = "personal-access-token";
const HOST: &str = "https://api.planningcenteronline.com";
/// Lets a verify loop point the engine at a stand-in Planning Center; only loopback is taken.
pub const URL_ENV: &str = "LIVEPRESENTER_PLANNING_CENTER_URL";
/// Lets a verify loop keep the token in a scratch keychain instead of the login keychain.
pub const KEYCHAIN_ENV: &str = "LIVEPRESENTER_KEYCHAIN";
const API_VERSION: &str = "2018-11-01";
const BODY_MAX_BYTES: u64 = 4 * 1024 * 1024;
const TOKEN_PART_MAX: usize = 200;
const SERVICE_TYPES_MAX: usize = 25;
const PLANS_PER_TYPE: usize = 5;
const ITEM_PAGES_MAX: usize = 3;
const PAGE: usize = 100;

#[derive(Debug, thiserror::Error)]
pub enum Refusal {
    #[error("this engine isn't connected to Planning Center; connect it first")]
    Off,
    #[error("{0}")]
    Refused(String),
    #[error("{0}")]
    NotFound(String),
    #[error("{0}")]
    Unreachable(String),
    #[error("{0:#}")]
    Store(anyhow::Error),
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Saved {
    organization: Label,
}

/// One item of a plan, in its order.
#[derive(Debug)]
pub enum Item {
    Song {
        title: String,
        ccli: Option<u32>,
    },
    /// A header, which only divides the plan.
    Header,
    Other {
        title: String,
    },
}

#[derive(Debug)]
pub struct PlanningCenter {
    file: PathBuf,
    keychain: Option<PathBuf>,
    host: String,
    organization: Mutex<Option<Label>>,
}

impl PlanningCenter {
    /// # Errors
    /// The file can't be read or isn't one this engine wrote, or the stand-in URL isn't loopback.
    pub fn open(file: PathBuf) -> Result<Self> {
        let host = match std::env::var(URL_ENV) {
            Ok(url) if is_loopback(&url) => url.trim_end_matches('/').to_owned(),
            Ok(url) => anyhow::bail!("{URL_ENV} takes only http://127.0.0.1:<port>, not {url}"),
            Err(_) => HOST.to_owned(),
        };
        let organization = match read_if_present(&file)? {
            Some(bytes) => Some(
                parse_own_file::<Saved>(&bytes)
                    .with_context(|| format!("{} isn't one this engine wrote; move it aside to connect Planning Center again", file.display()))?
                    .organization,
            ),
            None => None,
        };
        Ok(Self {
            file,
            keychain: std::env::var_os(KEYCHAIN_ENV).map(PathBuf::from),
            host,
            organization: Mutex::new(organization),
        })
    }

    pub fn status(&self) -> PlanningCenterStatus {
        status(self.lock().clone())
    }

    /// Checks the token with Planning Center, then keeps it; a token Planning Center refuses is
    /// never kept.
    ///
    /// # Errors
    /// The token is malformed or refused, Planning Center can't be reached, or it can't be kept.
    pub fn connect(&self, app_id: &str, secret: &str) -> Result<PlanningCenterStatus, Refusal> {
        let credential = Credential::new(app_id, secret)?;
        let mut organization = self.lock();
        let root: Root = self.get(&credential, "/services/v2")?;
        let name = Label::try_from(root.data.attributes.name.clone()).map_err(|_| {
            Refusal::Unreachable(
                "Planning Center gave an organization name the engine can't show".into(),
            )
        })?;
        keychain::store(self.keychain.as_deref(), credential.joined.as_bytes())
            .map_err(Refusal::Store)?;
        let bytes = serde_json::to_vec_pretty(&Saved {
            organization: name.clone(),
        })
        .map_err(|error| Refusal::Store(error.into()))?;
        if let Err(error) = write_private(&self.file, &bytes) {
            let _ = keychain::forget(self.keychain.as_deref());
            return Err(Refusal::Store(error));
        }
        *organization = Some(name);
        Ok(status(organization.clone()))
    }

    /// # Errors
    /// The Keychain item or the file couldn't be removed.
    pub fn disconnect(&self) -> Result<PlanningCenterStatus, Refusal> {
        let mut organization = self.lock();
        keychain::forget(self.keychain.as_deref()).map_err(Refusal::Store)?;
        remove_if_present(&self.file).map_err(Refusal::Store)?;
        *organization = None;
        Ok(PlanningCenterStatus::Off)
    }

    /// The next few plans of each service type, soonest first.
    ///
    /// # Errors
    /// Not connected, the token was refused, or Planning Center can't be reached.
    pub fn plans(&self) -> Result<Vec<PlanningCenterPlan>, Refusal> {
        let credential = self.credential()?;
        let types: List<Named> = self.get(
            &credential,
            &format!("/services/v2/service_types?per_page={SERVICE_TYPES_MAX}&order=sequence"),
        )?;
        let mut plans = Vec::new();
        for service_type in types.data {
            let id = numeric(&service_type.id)?;
            let Some(type_name) = label_or(&service_type.attributes.name, "Service") else {
                continue;
            };
            let found: List<PlanAttributes> = self.get(
                &credential,
                &format!("/services/v2/service_types/{id}/plans?filter=future&order=sort_date&per_page={PLANS_PER_TYPE}"),
            )?;
            for plan in found.data {
                let a = plan.attributes;
                let title = a.title.as_deref().map(str::trim).filter(|t| !t.is_empty());
                let dates = a.dates.as_deref().unwrap_or("No date");
                let name =
                    title.map_or_else(|| dates.to_owned(), |title| format!("{dates} · {title}"));
                let Some(name) = label_or(&name, "Untitled plan") else {
                    continue;
                };
                plans.push(PlanningCenterPlan {
                    service_type: id.clone(),
                    service_type_name: type_name.clone(),
                    plan: numeric(&plan.id)?,
                    name,
                    sort_date: a.sort_date.unwrap_or_default(),
                });
            }
        }
        plans.sort_by(|a, b| a.sort_date.cmp(&b.sort_date));
        Ok(plans)
    }

    /// A plan's title and its items in order.
    ///
    /// # Errors
    /// Not connected, the token was refused, the plan isn't there, or Planning Center can't be
    /// reached.
    pub fn plan(&self, service_type: &str, plan: &str) -> Result<(Label, Vec<Item>), Refusal> {
        let credential = self.credential()?;
        let (service_type, plan) = (numeric(service_type)?, numeric(plan)?);
        let base = format!("/services/v2/service_types/{service_type}/plans/{plan}");
        let found: One<PlanAttributes> = self.get(&credential, &base)?;
        let a = found.data.attributes;
        let name = match (a.dates.as_deref(), a.title.as_deref().map(str::trim)) {
            (Some(dates), Some(title)) if !title.is_empty() => format!("{dates} · {title}"),
            (Some(dates), _) => dates.to_owned(),
            (None, Some(title)) if !title.is_empty() => title.to_owned(),
            _ => "Planning Center plan".to_owned(),
        };
        let mut raw = Vec::new();
        for page in 0..ITEM_PAGES_MAX {
            let items: Items = self.get(
                &credential,
                &format!(
                    "{base}/items?include=song&per_page={PAGE}&offset={}",
                    page * PAGE
                ),
            )?;
            let full = items.data.len() == PAGE;
            raw.push(items);
            if !full {
                break;
            }
        }
        let mut items: Vec<(i64, Item)> = Vec::new();
        for page in &raw {
            for item in &page.data {
                items.push((item.attributes.sequence.unwrap_or(0), page.item(item)));
            }
        }
        items.sort_by_key(|(sequence, _)| *sequence);
        Ok((
            label_or(&name, "Planning Center plan").ok_or_else(|| {
                Refusal::Unreachable(
                    "Planning Center gave a plan name the engine can't show".into(),
                )
            })?,
            items.into_iter().map(|(_, item)| item).collect(),
        ))
    }

    fn credential(&self) -> Result<Credential, Refusal> {
        if self.lock().is_none() {
            return Err(Refusal::Off);
        }
        let bytes = keychain::load(self.keychain.as_deref())
            .map_err(Refusal::Store)?
            .ok_or(Refusal::Off)?;
        let joined = String::from_utf8(bytes).map_err(|_| {
            Refusal::Refused("the Keychain item isn't one this engine wrote; connect again".into())
        })?;
        Ok(Credential { joined })
    }

    fn get<T: serde::de::DeserializeOwned>(
        &self,
        credential: &Credential,
        path: &str,
    ) -> Result<T, Refusal> {
        let agent: ureq::Agent = ureq::Agent::config_builder()
            .tls_config(
                ureq::tls::TlsConfig::builder()
                    .provider(ureq::tls::TlsProvider::NativeTls)
                    .root_certs(ureq::tls::RootCerts::PlatformVerifier)
                    .build(),
            )
            .https_only(!is_loopback(&self.host))
            .proxy(None)
            .max_redirects(0)
            .http_status_as_error(false)
            .timeout_global(Some(Duration::from_secs(20)))
            .user_agent(format!(
                "LivePresenter/{} (Decima Labs)",
                env!("CARGO_PKG_VERSION")
            ))
            .build()
            .into();
        let unreachable = |error: ureq::Error| {
            tracing::warn!(%error, path, "couldn't reach Planning Center");
            Refusal::Unreachable(format!("Planning Center couldn't be reached: {error}"))
        };
        let mut response = agent
            .get(format!("{}{path}", self.host))
            .header("Authorization", credential.basic())
            .header("X-PCO-API-Version", API_VERSION)
            .header("Accept", "application/json")
            .call()
            .map_err(unreachable)?;
        let code = response.status().as_u16();
        match code {
            200 => {}
            401 | 403 => {
                return Err(Refusal::Refused(
                    "Planning Center didn't accept the token; check its application id and secret, and that it can read Services".into(),
                ));
            }
            404 => {
                return Err(Refusal::NotFound(
                    "Planning Center has no such plan, or this token can't see it".into(),
                ));
            }
            429 => {
                let wait = response
                    .headers()
                    .get("Retry-After")
                    .and_then(|v| v.to_str().ok())
                    .unwrap_or("a few");
                return Err(Refusal::Unreachable(format!(
                    "Planning Center asked the engine to slow down; try again in {wait} seconds"
                )));
            }
            _ => {
                tracing::warn!(
                    status = code,
                    path,
                    "Planning Center answered with an error"
                );
                return Err(Refusal::Unreachable(format!(
                    "Planning Center answered {code}"
                )));
            }
        }
        response
            .body_mut()
            .with_config()
            .limit(BODY_MAX_BYTES)
            .read_json()
            .map_err(|error| {
                tracing::warn!(%error, path, "couldn't read Planning Center's answer");
                Refusal::Unreachable("Planning Center gave an answer the engine can't read".into())
            })
    }

    fn lock(&self) -> MutexGuard<'_, Option<Label>> {
        self.organization
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }
}

fn status(organization: Option<Label>) -> PlanningCenterStatus {
    organization.map_or(PlanningCenterStatus::Off, |organization| {
        PlanningCenterStatus::On { organization }
    })
}

fn is_loopback(url: &str) -> bool {
    url.strip_prefix("http://127.0.0.1:")
        .map(|rest| rest.trim_end_matches('/'))
        .is_some_and(|port| port.parse::<u16>().is_ok())
}

fn numeric(id: &str) -> Result<String, Refusal> {
    if (1..=20).contains(&id.len()) && id.bytes().all(|b| b.is_ascii_digit()) {
        Ok(id.to_owned())
    } else {
        Err(Refusal::NotFound(format!(
            "{id:?} isn't a Planning Center id; ids are digits, as livepresenter planning-center plans lists them"
        )))
    }
}

/// The text tidied onto one line and cut to a label's length, or the fallback when nothing of it
/// can be shown.
pub fn label_or(text: &str, fallback: &str) -> Option<Label> {
    let one_line: String = text.split_whitespace().collect::<Vec<_>>().join(" ");
    let short: String = one_line
        .chars()
        .take(livepresenter_api::library::LABEL_MAX_CHARS)
        .collect();
    Label::try_from(short)
        .or_else(|_| Label::try_from(fallback.to_owned()))
        .ok()
}

/// `app_id:secret`, as HTTP Basic sends it. Never Debug-printed.
struct Credential {
    joined: String,
}

impl Credential {
    fn new(app_id: &str, secret: &str) -> Result<Self, Refusal> {
        let part = |text: &str| {
            (1..=TOKEN_PART_MAX).contains(&text.len())
                && text.bytes().all(|b| b.is_ascii_graphic() && b != b':')
        };
        if !part(app_id) || !part(secret) {
            return Err(Refusal::Refused(
                "an application id and a secret are each 1 to 200 visible characters, with no spaces or colons".into(),
            ));
        }
        Ok(Self {
            joined: format!("{app_id}:{secret}"),
        })
    }

    fn basic(&self) -> String {
        format!("Basic {}", base64(self.joined.as_bytes()))
    }
}

fn base64(bytes: &[u8]) -> String {
    const ALPHABET: &[u8; 64] = b"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
    let mut out = String::with_capacity(bytes.len().div_ceil(3) * 4);
    for chunk in bytes.chunks(3) {
        let n = chunk
            .iter()
            .enumerate()
            .fold(0u32, |n, (i, b)| n | u32::from(*b) << (16 - 8 * i));
        for i in 0..4 {
            if i <= chunk.len() {
                out.push(
                    ALPHABET
                        .get((n >> (18 - 6 * i) & 63) as usize)
                        .map_or('=', |c| char::from(*c)),
                );
            } else {
                out.push('=');
            }
        }
    }
    out
}

#[derive(Deserialize)]
struct Root {
    data: Resource<Named>,
}

#[derive(Deserialize)]
struct Named {
    name: String,
}

#[derive(Deserialize)]
struct Resource<A> {
    id: String,
    attributes: A,
}

#[derive(Deserialize)]
struct List<A> {
    data: Vec<Resource<A>>,
}

#[derive(Deserialize)]
struct One<A> {
    data: Resource<A>,
}

#[derive(Deserialize)]
struct PlanAttributes {
    title: Option<String>,
    dates: Option<String>,
    sort_date: Option<String>,
}

#[derive(Deserialize)]
struct Items {
    data: Vec<RawItem>,
    #[serde(default)]
    included: Vec<Included>,
}

#[derive(Deserialize)]
struct RawItem {
    attributes: ItemAttributes,
    #[serde(default)]
    relationships: Option<ItemRelationships>,
}

#[derive(Deserialize)]
struct ItemAttributes {
    title: Option<String>,
    item_type: Option<String>,
    sequence: Option<i64>,
}

#[derive(Deserialize)]
struct ItemRelationships {
    song: Option<Link>,
}

#[derive(Deserialize)]
struct Link {
    data: Option<Linked>,
}

#[derive(Deserialize)]
struct Linked {
    id: String,
}

#[derive(Deserialize)]
struct Included {
    #[serde(rename = "type")]
    kind: String,
    id: String,
    attributes: SongAttributes,
}

#[derive(Deserialize, Default)]
#[serde(default)]
struct SongAttributes {
    title: Option<String>,
    ccli_number: Option<u64>,
}

impl Items {
    fn item(&self, item: &RawItem) -> Item {
        let title = item.attributes.title.clone().unwrap_or_default();
        match item.attributes.item_type.as_deref() {
            Some("header") => Item::Header,
            Some("song") => {
                let song = item
                    .relationships
                    .as_ref()
                    .and_then(|r| r.song.as_ref())
                    .and_then(|link| link.data.as_ref())
                    .and_then(|linked| {
                        self.included
                            .iter()
                            .find(|inc| inc.kind == "Song" && inc.id == linked.id)
                    });
                Item::Song {
                    title: song
                        .and_then(|s| s.attributes.title.clone())
                        .filter(|t| !t.trim().is_empty())
                        .unwrap_or(title),
                    ccli: song
                        .and_then(|s| s.attributes.ccli_number)
                        .and_then(|n| u32::try_from(n).ok()),
                }
            }
            _ => Item::Other { title },
        }
    }
}

/// Tidies a title for matching: lower case, letters and digits only, single spaces.
pub fn title_key(title: &str) -> String {
    title
        .to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .collect::<Vec<_>>()
        .join(" ")
}

#[cfg(target_os = "macos")]
mod keychain {
    use std::path::Path;

    use anyhow::{Context, Result};
    use security_framework::os::macos::keychain::SecKeychain;
    use security_framework::os::macos::passwords::find_generic_password;

    use super::{ACCOUNT, SERVICE};

    const NOT_FOUND: i32 = -25300;

    fn open(path: Option<&Path>) -> Result<SecKeychain> {
        match path {
            Some(path) => SecKeychain::open(path)
                .with_context(|| format!("opening the keychain at {}", path.display())),
            None => SecKeychain::default().context("opening the login keychain"),
        }
    }

    pub(super) fn store(path: Option<&Path>, secret: &[u8]) -> Result<()> {
        open(path)?
            .set_generic_password(SERVICE, ACCOUNT, secret)
            .context("saving the Planning Center token in the Keychain")
    }

    pub(super) fn load(path: Option<&Path>) -> Result<Option<Vec<u8>>> {
        let keychain = open(path)?;
        match find_generic_password(Some(&[keychain]), SERVICE, ACCOUNT) {
            Ok((password, _)) => Ok(Some(password.to_owned())),
            Err(error) if error.code() == NOT_FOUND => Ok(None),
            Err(error) => Err(error).context("reading the Planning Center token from the Keychain"),
        }
    }

    pub(super) fn forget(path: Option<&Path>) -> Result<()> {
        let keychain = open(path)?;
        match find_generic_password(Some(&[keychain]), SERVICE, ACCOUNT) {
            Ok((_, item)) => {
                item.delete();
                Ok(())
            }
            Err(error) if error.code() == NOT_FOUND => Ok(()),
            Err(error) => {
                Err(error).context("removing the Planning Center token from the Keychain")
            }
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod keychain {
    use std::path::Path;

    use anyhow::{Result, bail};

    pub(super) fn store(_: Option<&Path>, _: &[u8]) -> Result<()> {
        bail!("Planning Center needs the macOS Keychain")
    }

    pub(super) fn load(_: Option<&Path>) -> Result<Option<Vec<u8>>> {
        Ok(None)
    }

    pub(super) fn forget(_: Option<&Path>) -> Result<()> {
        Ok(())
    }
}
