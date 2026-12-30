//! Planning Center Services: a personal access token kept in the macOS Keychain, the next plans
//! of each service type, and a plan's items. The token's secret lives only in the Keychain and
//! in the Authorization header of a request to Planning Center; it is never logged or answered.

use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use anyhow::{Context, Result};
use livepresenter_api::home::PLANNING_CENTER_LINKS_FILE;
use livepresenter_api::library::{Label, PlaylistId};
use livepresenter_api::planning_center::{
    PlanningCenterLink, PlanningCenterPlan, PlanningCenterPlans, PlanningCenterStatus,
};
use livepresenter_api::playlists::PLAYLIST_ITEMS_MAX;
use serde::{Deserialize, Serialize};

use crate::home::{parse_own_file, remove_if_present, write_private};
use crate::tokens::read_if_present;

mod files;
mod live;
mod rows;

pub use files::Attachment;
pub use rows::{Origin, Row, key};

#[cfg(target_os = "macos")]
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
const PLANS_PER_TYPE: usize = 5;
const ITEM_PAGES_MAX: usize = 4;
const PAGE: usize = 100;
/// Each call to the engine ends within this, under the CLI's and the app's 10 seconds, so a slow
/// Planning Center never outlives the request that asked for it.
pub(crate) const CALL_LIMIT: Duration = Duration::from_secs(8);
/// The most requests one job has with Planning Center at a time.
const AT_ONCE: usize = 6;
const RETRY_AFTER_MAX: u32 = 3600;
/// The most plans kept in step at once, the latest pulled kept; each costs a read or two a check.
const LINKS_MAX: usize = 20;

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
    #[error("{0}")]
    TooLong(String),
    #[error("{0:#}")]
    Store(anyhow::Error),
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Saved {
    organization: Label,
    #[serde(default)]
    advance_live: bool,
}

/// Whether taking an item live moves Services LIVE, and why it last didn't.
#[derive(Debug, Default)]
struct LiveSetting {
    advance: bool,
    problem: Option<String>,
}

/// A plan item as it was last read, so the next read can say what changed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Seen {
    pub kind: String,
    pub title: String,
    /// The song's CCLI number and arrangement, which change it without changing its title.
    pub detail: String,
    /// Planning Center's id for the item. None in a file kept before ids were.
    #[serde(default)]
    pub id: Option<String>,
}

impl Seen {
    /// Whether it's a header with no name, which makes no playlist item.
    pub fn nameless(&self) -> bool {
        self.kind == "header" && self.title.is_empty()
    }

    /// The order the plan sang the song in under an arrangement of this name.
    pub fn order_of(&self, title: &str, arrangement: &str) -> Option<Vec<String>> {
        let (named, order) = self.detail.split_once(' ')?.1.rsplit_once(": ")?;
        let named = named.to_lowercase() == arrangement.to_lowercase();
        (named && self.kind == "song" && self.title == title)
            .then(|| order.split(", ").map(str::to_owned).collect())
    }
}

/// A playlist kept in step with its plan.
#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LinkedPlan {
    pub link: PlanningCenterLink,
    /// The plan's items as last read.
    pub seen: Vec<Seen>,
    /// The items the plan had put in the playlist, by key, in a file kept before `rows` were.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub ours: Vec<String>,
    /// The playlist's items and where each came from; None until a file kept without them is read.
    #[serde(default)]
    pub rows: Option<Vec<Row>>,
    /// The plan's items the operator removed, so one they put back is the plan's again.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub removed: Vec<Row>,
    /// Songs as the plan last had them whose new order waits until they're off the screens.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub waiting: Vec<Seen>,
    /// Whether the playlist still holds an item the plan dropped while it was live.
    #[serde(default)]
    pub holding: bool,
    /// When the plan's last time ends, or it's sorted by when Planning Center gives none.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ends: Option<String>,
}

impl LinkedPlan {
    /// Whether the regular check still reads the plan at `now`: until a day after it ends, and
    /// while a change waits for the live item.
    pub fn followed(&self, now: jiff::Timestamp) -> bool {
        let ended = self.ends.as_deref().and_then(|ends| ends.parse().ok());
        self.holding
            || !self.waiting.is_empty()
            || ended.is_none_or(|ends: jiff::Timestamp| {
                now.duration_since(ends) < jiff::SignedDuration::from_hours(24)
            })
    }

    /// Whether a read that began after `began` already landed. A time still to come was written
    /// before the clock was set back, so it says nothing.
    pub fn read_since(&self, began: jiff::Timestamp) -> bool {
        let checked: Result<jiff::Timestamp, _> = self.link.checked.parse();
        checked.is_ok_and(|checked| checked > began && checked <= jiff::Timestamp::now())
    }
}

/// A plan as Planning Center has it now.
#[derive(Debug)]
pub struct Plan {
    pub name: Label,
    /// Its items, in order.
    pub items: Vec<Item>,
    pub ends: Option<String>,
}

/// One item of a plan, in its order.
#[derive(Debug, Clone)]
pub enum Item {
    Song {
        title: String,
        ccli: Option<u32>,
        arrangement: Option<PlanArrangement>,
        /// The words the plan's arrangement has, with a heading over each section.
        lyrics: Option<String>,
        id: Option<String>,
    },
    /// A header, which divides the plan into parts such as Pre-service and Worship.
    Header { title: String, id: Option<String> },
    Other {
        title: String,
        /// Planning Center's id for the item, which its attached files hang off.
        id: Option<String>,
    },
}

impl Item {
    /// The item as the next read compares it.
    pub fn seen(&self) -> Seen {
        let tidy = |title: &str| title.split_whitespace().collect::<Vec<_>>().join(" ");
        match self {
            Self::Song {
                title,
                ccli,
                arrangement,
                id,
                ..
            } => Seen {
                id: id.clone(),
                kind: "song".into(),
                title: tidy(title),
                detail: format!(
                    "{} {}",
                    ccli.map_or_else(String::new, |n| n.to_string()),
                    arrangement.as_ref().map_or_else(String::new, |a| format!(
                        "{}: {}",
                        a.name,
                        a.sequence.join(", ")
                    ))
                ),
            },
            Self::Header { title, id } => Seen {
                id: id.clone(),
                kind: "header".into(),
                title: tidy(title),
                detail: String::new(),
            },
            Self::Other { title, id } => Seen {
                id: id.clone(),
                kind: "item".into(),
                title: tidy(title),
                detail: String::new(),
            },
        }
    }
}

/// The arrangement a plan sings a song in: its name and its sections' names, as "Verse 1".
#[derive(Debug, Clone)]
pub struct PlanArrangement {
    pub name: String,
    pub sequence: Vec<String>,
}

#[derive(Debug)]
pub struct PlanningCenter {
    file: PathBuf,
    links_file: PathBuf,
    /// The playlists kept in step with their plans, the latest pulled first.
    links: Mutex<Vec<LinkedPlan>>,
    keychain: Option<PathBuf>,
    host: String,
    /// The Keychain account, one per engine home, so one home's token never serves another.
    account: String,
    organization: Mutex<Option<Label>>,
    live: Mutex<LiveSetting>,
    /// Held while the file and the Keychain item change together; never across a network call.
    changing: Mutex<()>,
    /// Kept so its connections are used again.
    agent: ureq::Agent,
    /// Until when Planning Center asked the engine to leave it alone.
    held_until: Mutex<Option<Instant>>,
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
        let saved = match read_if_present(&file)? {
            Some(bytes) => Some(
                parse_own_file::<Saved>(&bytes)
                    .with_context(|| format!("{} isn't one this engine wrote; move it aside to connect Planning Center again", file.display()))?,
            ),
            None => None,
        };
        let advance = saved.as_ref().is_some_and(|saved| saved.advance_live);
        let organization = saved.map(|saved| saved.organization);
        let account = format!("{ACCOUNT} {}", file.parent().unwrap_or(&file).display());
        let links_file = file.with_file_name(PLANNING_CENTER_LINKS_FILE);
        let links = match read_if_present(&links_file)? {
            Some(bytes) => parse_own_file::<Vec<LinkedPlan>>(&bytes).with_context(|| {
                format!(
                    "{} isn't one this engine wrote; move it aside to pull the plans again",
                    links_file.display()
                )
            })?,
            None => Vec::new(),
        };
        let agent = ureq::Agent::config_builder()
            .tls_config(
                ureq::tls::TlsConfig::builder()
                    .provider(ureq::tls::TlsProvider::NativeTls)
                    .root_certs(ureq::tls::RootCerts::PlatformVerifier)
                    .build(),
            )
            .https_only(!is_loopback(&host))
            .proxy(None)
            .max_redirects(0)
            .http_status_as_error(false)
            .max_idle_connections_per_host(AT_ONCE)
            .user_agent(format!(
                "LivePresenter/{} (Decima Labs)",
                env!("CARGO_PKG_VERSION")
            ))
            .build()
            .into();
        Ok(Self {
            agent,
            held_until: Mutex::new(None),
            file,
            links_file,
            links: Mutex::new(links),
            keychain: std::env::var_os(KEYCHAIN_ENV).map(PathBuf::from),
            host,
            account,
            organization: Mutex::new(organization),
            live: Mutex::new(LiveSetting {
                advance,
                problem: None,
            }),
            changing: Mutex::new(()),
        })
    }

    pub fn status(&self) -> PlanningCenterStatus {
        let organization = self.lock().clone();
        status(organization, &self.live_setting())
    }

    /// Turns moving Services LIVE on or off, kept with the connection.
    ///
    /// # Errors
    /// Not connected, or the file couldn't be written.
    pub fn set_advance(&self, advance: bool) -> Result<PlanningCenterStatus, Refusal> {
        let _changing = self.changing();
        let organization = self.lock().clone().ok_or(Refusal::Off)?;
        let bytes = serde_json::to_vec_pretty(&Saved {
            organization,
            advance_live: advance,
        })
        .map_err(|error| Refusal::Store(error.into()))?;
        write_private(&self.file, &bytes).map_err(Refusal::Store)?;
        *self.live_setting() = LiveSetting {
            advance,
            problem: None,
        };
        Ok(self.status())
    }

    /// Whether taking an item live should move Services LIVE.
    pub fn advances(&self) -> bool {
        self.live_setting().advance && self.lock().is_some()
    }

    /// Keeps why Services LIVE last didn't move, or that it did.
    pub fn note_live(&self, problem: Option<String>) {
        self.live_setting().problem = problem;
    }

    /// Checks the token with Planning Center, then keeps it; a token Planning Center refuses is
    /// never kept.
    ///
    /// # Errors
    /// The token is malformed or refused, Planning Center can't be reached, or it can't be kept.
    pub fn connect(&self, app_id: &str, secret: &str) -> Result<PlanningCenterStatus, Refusal> {
        let credential = Credential::new(app_id, secret)?;
        let root: Root = self.get(&credential, "/services/v2", Instant::now() + CALL_LIMIT)?;
        let name = Label::try_from(root.data.attributes.name.clone()).map_err(|_| {
            Refusal::Unreachable(
                "Planning Center gave an organization name the engine can't show".into(),
            )
        })?;
        let advance_live = self.live_setting().advance;
        let bytes = serde_json::to_vec_pretty(&Saved {
            organization: name.clone(),
            advance_live,
        })
        .map_err(|error| Refusal::Store(error.into()))?;
        let _changing = self.changing();
        // The file first: a home that can't be written changes nothing, and a stop between the
        // two leaves a file without a token, which the next call reads as off.
        let previous = read_if_present(&self.file).map_err(Refusal::Store)?;
        write_private(&self.file, &bytes).map_err(Refusal::Store)?;
        if let Err(error) = keychain::store(
            self.keychain.as_deref(),
            &self.account,
            credential.joined.as_bytes(),
        ) {
            let _ = match previous {
                Some(previous) => write_private(&self.file, &previous),
                None => remove_if_present(&self.file),
            };
            return Err(Refusal::Store(error));
        }
        *self.lock() = Some(name);
        Ok(self.status())
    }

    /// # Errors
    /// The Keychain item or the file couldn't be removed.
    pub fn disconnect(&self) -> Result<PlanningCenterStatus, Refusal> {
        let _changing = self.changing();
        remove_if_present(&self.file).map_err(Refusal::Store)?;
        *self.lock() = None;
        *self.live_setting() = LiveSetting::default();
        keychain::forget(self.keychain.as_deref(), &self.account).map_err(Refusal::Store)?;
        Ok(PlanningCenterStatus::Off)
    }

    /// The next few plans of each service type, soonest first, and the service types whose plans
    /// didn't come.
    ///
    /// # Errors
    /// Not connected, the token was refused, or Planning Center gave no service type's plans.
    pub fn plans(&self) -> Result<PlanningCenterPlans, Refusal> {
        let credential = self.credential()?;
        let deadline = Instant::now() + CALL_LIMIT;
        let types: List<Named> = self.get(
            &credential,
            &format!("/services/v2/service_types?per_page={PAGE}&order=sequence"),
            deadline,
        )?;
        let mut asked = Vec::new();
        for service_type in types.data {
            let Ok(id) = numeric(&service_type.id) else {
                tracing::warn!(
                    "Planning Center gave a service type id that isn't digits; left out"
                );
                continue;
            };
            asked.extend(label_or(&service_type.attributes.name, "Service").map(|name| (id, name)));
        }
        let read = at_once(asked, |(id, name)| {
            let plans = self.plans_of(&credential, &id, &name, deadline);
            (name, plans)
        });
        let answered = read.iter().any(|(_, plans)| plans.is_ok());
        let mut listed = PlanningCenterPlans::default();
        for (name, plans) in read {
            match plans {
                Ok(plans) => listed.plans.extend(plans),
                Err(refusal) if !answered => return Err(refusal),
                Err(refusal) => {
                    tracing::warn!(service_type = name.as_str(), %refusal, "couldn't list a service type's plans");
                    listed.missing.push(name);
                }
            }
        }
        listed.plans.sort_by(|a, b| a.sort_date.cmp(&b.sort_date));
        Ok(listed)
    }

    fn plans_of(
        &self,
        credential: &Credential,
        id: &str,
        type_name: &Label,
        deadline: Instant,
    ) -> Result<Vec<PlanningCenterPlan>, Refusal> {
        let found: List<PlanAttributes> = self.get(
            credential,
            &format!("/services/v2/service_types/{id}/plans?filter=future&order=sort_date&per_page={PLANS_PER_TYPE}"),
            deadline,
        )?;
        let mut plans = Vec::new();
        for plan in found.data {
            let a = plan.attributes;
            let title = a.title.as_deref().map(str::trim).filter(|t| !t.is_empty());
            let dates = a.dates.as_deref().unwrap_or("No date");
            let name = title.map_or_else(|| dates.to_owned(), |title| format!("{dates} · {title}"));
            let Some(name) = label_or(&name, "Untitled plan") else {
                continue;
            };
            let (Ok(plan), Some(sort_date)) =
                (numeric(&plan.id), a.sort_date.filter(|date| is_time(date)))
            else {
                tracing::warn!(
                    "Planning Center gave a plan without a digit id or a time; left out"
                );
                continue;
            };
            plans.push(PlanningCenterPlan {
                service_type: id.to_owned(),
                service_type_name: type_name.clone(),
                plan,
                name,
                sort_date,
            });
        }
        Ok(plans)
    }

    /// The plan a playlist is linked to, as [`Self::plan`] reads it. Planning Center also says a
    /// plan isn't there when the token's account can't see its service type, so only a plan
    /// missing from a service type the account sees is gone.
    ///
    /// # Errors
    /// As [`Self::plan`], with `NotFound` only when the plan is gone.
    pub fn linked_plan(
        &self,
        link: &PlanningCenterLink,
        deadline: Instant,
    ) -> Result<Plan, Refusal> {
        let read = self.plan(&link.service_type, &link.plan, deadline);
        if !matches!(read, Err(Refusal::NotFound(_))) {
            return read;
        }
        let path = format!(
            "/services/v2/service_types/{}",
            numeric(&link.service_type)?
        );
        match self.get::<serde::de::IgnoredAny>(&self.credential()?, &path, deadline) {
            Ok(_) => read,
            Err(Refusal::NotFound(_)) => Err(Refusal::Unreachable(
                "the connected Planning Center account can't see this plan; connect one that can, or remove the playlist".into(),
            )),
            Err(refusal) => Err(refusal),
        }
    }

    /// # Errors
    /// Not connected, the token was refused, the plan isn't there, or Planning Center can't be
    /// reached by the deadline.
    pub fn plan(&self, service_type: &str, plan: &str, deadline: Instant) -> Result<Plan, Refusal> {
        let credential = self.credential()?;
        let (service_type, plan) = (numeric(service_type)?, numeric(plan)?);
        let base = format!("/services/v2/service_types/{service_type}/plans/{plan}");
        let found: One<PlanAttributes> = self.get(&credential, &base, deadline)?;
        let a = found.data.attributes;
        let name = match (a.dates.as_deref(), a.title.as_deref().map(str::trim)) {
            (Some(dates), Some(title)) if !title.is_empty() => format!("{dates} · {title}"),
            (Some(dates), _) => dates.to_owned(),
            (None, Some(title)) if !title.is_empty() => title.to_owned(),
            _ => "Planning Center plan".to_owned(),
        };
        let mut raw: Vec<Items> = Vec::new();
        for page in 0..ITEM_PAGES_MAX {
            let items: Items = self.get(
                &credential,
                &format!(
                    "{base}/items?include=song,arrangement&per_page={PAGE}&offset={}",
                    page * PAGE
                ),
                deadline,
            )?;
            let full = items.data.len() == PAGE;
            raw.push(items);
            if !full {
                break;
            }
        }
        let count: usize = raw.iter().map(|page| page.data.len()).sum();
        if count > PLAYLIST_ITEMS_MAX {
            return Err(Refusal::TooLong(format!(
                "a playlist holds at most {PLAYLIST_ITEMS_MAX} items; that plan has more"
            )));
        }
        let mut items: Vec<(i64, Item)> = Vec::new();
        for page in &raw {
            for item in &page.data {
                let made = page.item(item, a.dates.as_deref().unwrap_or("this plan"));
                items.push((item.attributes.sequence.unwrap_or(0), made));
            }
        }
        items.sort_by_key(|(sequence, _)| *sequence);
        Ok(Plan {
            name: label_or(&name, "Planning Center plan").ok_or_else(|| {
                Refusal::Unreachable(
                    "Planning Center gave a plan name the engine can't show".into(),
                )
            })?,
            items: items.into_iter().map(|(_, item)| item).collect(),
            ends: a.last_time_at.or(a.sort_date).filter(|time| is_time(time)),
        })
    }

    /// The playlists kept in step with their plans, the latest pulled first.
    pub fn linked(&self) -> Vec<LinkedPlan> {
        self.links
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// The plan a playlist is kept in step with.
    pub fn link_of(&self, playlist: &PlaylistId) -> Option<LinkedPlan> {
        let mut links = self.linked().into_iter();
        links.find(|kept| kept.link.playlist == *playlist)
    }

    /// Changes the linked playlists and keeps them, the latest pulled first and at most 20.
    ///
    /// # Errors
    /// The file couldn't be written; nothing changes then.
    pub fn change_links(&self, change: impl FnOnce(&mut Vec<LinkedPlan>)) -> Result<()> {
        let mut links = self.links.lock().unwrap_or_else(PoisonError::into_inner);
        let mut changed = links.clone();
        change(&mut changed);
        changed.truncate(LINKS_MAX);
        write_private(&self.links_file, &serde_json::to_vec_pretty(&changed)?)?;
        *links = changed;
        Ok(())
    }

    fn credential(&self) -> Result<Credential, Refusal> {
        if self.lock().is_none() {
            return Err(Refusal::Off);
        }
        let Some(bytes) =
            keychain::load(self.keychain.as_deref(), &self.account).map_err(Refusal::Store)?
        else {
            // The token left the Keychain, or the home came from another Mac: it's off now.
            let _changing = self.changing();
            if keychain::load(self.keychain.as_deref(), &self.account)
                .is_ok_and(|bytes| bytes.is_none())
            {
                tracing::warn!("the Planning Center token isn't in the Keychain; now off");
                if let Err(error) = remove_if_present(&self.file) {
                    tracing::warn!(
                        error = format!("{error:#}"),
                        "couldn't remove planning-center.json"
                    );
                }
                *self.lock() = None;
            }
            return Err(Refusal::Off);
        };
        let joined = String::from_utf8(bytes).map_err(|_| {
            Refusal::Refused("the Keychain item isn't one this engine wrote; connect again".into())
        })?;
        Ok(Credential { joined })
    }

    fn get<T: serde::de::DeserializeOwned>(
        &self,
        credential: &Credential,
        path: &str,
        deadline: Instant,
    ) -> Result<T, Refusal> {
        self.call(credential, path, deadline, None)
    }

    fn post<T: serde::de::DeserializeOwned>(
        &self,
        credential: &Credential,
        path: &str,
        deadline: Instant,
    ) -> Result<T, Refusal> {
        self.call(
            credential,
            path,
            deadline,
            Some("someone else is running Services LIVE, so it stays where they have it"),
        )
    }

    fn call<T: serde::de::DeserializeOwned>(
        &self,
        credential: &Credential,
        path: &str,
        deadline: Instant,
        post: Option<&str>,
    ) -> Result<T, Refusal> {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(Refusal::Unreachable(
                "Planning Center took too long to answer; try again".into(),
            ));
        }
        let held = self
            .held()
            .map(|until| until.saturating_duration_since(Instant::now()));
        if let Some(held) = held.filter(|held| !held.is_zero()) {
            return Err(slow_down(&held.as_secs().saturating_add(1).to_string()));
        }
        let unreachable = |error: ureq::Error| {
            tracing::warn!(%error, path, "couldn't reach Planning Center");
            Refusal::Unreachable(if matches!(error, ureq::Error::Timeout(_)) {
                "Planning Center took too long to answer; try again".to_owned()
            } else {
                format!("Planning Center couldn't be reached: {error}")
            })
        };
        let url = format!("{}{path}", self.host);
        let sent = if post.is_some() {
            self.agent
                .post(url)
                .config()
                .timeout_global(Some(left))
                .build()
                .header("Authorization", credential.basic())
                .header("X-PCO-API-Version", API_VERSION)
                .header("Accept", "application/json")
                .send_empty()
        } else {
            self.agent
                .get(url)
                .config()
                .timeout_global(Some(left))
                .build()
                .header("Authorization", credential.basic())
                .header("X-PCO-API-Version", API_VERSION)
                .header("Accept", "application/json")
                .call()
        };
        let mut response = sent.map_err(unreachable)?;
        let code = response.status().as_u16();
        match code {
            200 | 201 => {}
            403 | 422 if post.is_some() => {
                return Err(Refusal::Refused(post.unwrap_or_default().to_owned()));
            }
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
                    .and_then(|v| v.trim().parse::<u32>().ok())
                    .filter(|seconds| *seconds <= RETRY_AFTER_MAX);
                let Some(seconds) = wait else {
                    return Err(slow_down("a few"));
                };
                *self.held() = Some(Instant::now() + Duration::from_secs(seconds.into()));
                return Err(slow_down(&seconds.to_string()));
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

    fn changing(&self) -> MutexGuard<'_, ()> {
        self.changing.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn held(&self) -> MutexGuard<'_, Option<Instant>> {
        self.held_until
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }

    fn live_setting(&self) -> MutexGuard<'_, LiveSetting> {
        self.live.lock().unwrap_or_else(PoisonError::into_inner)
    }

    fn lock(&self) -> MutexGuard<'_, Option<Label>> {
        self.organization
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
    }
}

fn status(organization: Option<Label>, live: &LiveSetting) -> PlanningCenterStatus {
    organization.map_or(PlanningCenterStatus::Off, |organization| {
        PlanningCenterStatus::On {
            organization,
            advance_live: live.advance,
            live_problem: live.problem.clone(),
        }
    })
}

fn slow_down(seconds: &str) -> Refusal {
    Refusal::Unreachable(format!(
        "Planning Center asked the engine to slow down; try again in {seconds} seconds"
    ))
}

/// Runs `work` on each of `asked`, a few at a time, answering in the order asked.
pub fn at_once<T: Send, R: Send>(asked: Vec<T>, work: impl Fn(T) -> R + Sync) -> Vec<R> {
    let threads = AT_ONCE.min(asked.len());
    let left = Mutex::new(asked.into_iter().enumerate());
    let next = || left.lock().unwrap_or_else(PoisonError::into_inner).next();
    let worker = || {
        std::iter::from_fn(next)
            .map(|(at, one)| (at, work(one)))
            .collect::<Vec<_>>()
    };
    let mut done = std::thread::scope(|scope| {
        let running: Vec<_> = (0..threads).map(|_| scope.spawn(worker)).collect();
        running
            .into_iter()
            .flat_map(|one| {
                one.join()
                    .unwrap_or_else(|panic| std::panic::resume_unwind(panic))
            })
            .collect::<Vec<_>>()
    });
    done.sort_by_key(|(at, _)| *at);
    done.into_iter().map(|(_, made)| made).collect()
}

fn is_loopback(url: &str) -> bool {
    url.strip_prefix("http://127.0.0.1:")
        .map(|rest| rest.trim_end_matches('/'))
        .is_some_and(|port| port.parse::<u16>().is_ok())
}

/// An RFC 3339 time as Planning Center writes one: digits and its few marks, nothing longer.
fn is_time(text: &str) -> bool {
    (10..=40).contains(&text.len())
        && text.bytes().take(4).all(|b| b.is_ascii_digit())
        && text
            .bytes()
            .all(|b| b.is_ascii_digit() || b"-:TZ+.".contains(&b))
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
    last_time_at: Option<String>,
}

#[derive(Deserialize)]
struct Items {
    data: Vec<RawItem>,
    #[serde(default)]
    included: Vec<Included>,
}

#[derive(Deserialize)]
struct RawItem {
    #[serde(default)]
    id: Option<String>,
    attributes: ItemAttributes,
    #[serde(default)]
    relationships: Option<ItemRelationships>,
}

#[derive(Deserialize)]
struct ItemAttributes {
    title: Option<String>,
    item_type: Option<String>,
    sequence: Option<i64>,
    /// The order the song is sung in for this plan alone, by section names.
    custom_arrangement_sequence: Option<Vec<String>>,
}

#[derive(Deserialize)]
struct ItemRelationships {
    song: Option<Link>,
    arrangement: Option<Link>,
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
    attributes: IncludedAttributes,
}

/// A song's or an arrangement's attributes, as both come in the same `included` list.
#[derive(Deserialize, Default)]
#[serde(default)]
struct IncludedAttributes {
    title: Option<String>,
    ccli_number: Option<u64>,
    name: Option<String>,
    sequence: Option<Vec<String>>,
    lyrics: Option<String>,
}

impl Items {
    fn included(&self, link: Option<&Link>, kind: &str) -> Option<&IncludedAttributes> {
        let linked = link?.data.as_ref()?;
        self.included
            .iter()
            .find(|inc| inc.kind == kind && inc.id == linked.id)
            .map(|inc| &inc.attributes)
    }

    fn item(&self, item: &RawItem, dates: &str) -> Item {
        let title = item.attributes.title.clone().unwrap_or_default();
        let id = item.id.clone();
        match item.attributes.item_type.as_deref() {
            Some("header") => Item::Header { title, id },
            Some("song") => {
                let links = item.relationships.as_ref();
                let song = self.included(links.and_then(|r| r.song.as_ref()), "Song");
                let arranged =
                    self.included(links.and_then(|r| r.arrangement.as_ref()), "Arrangement");
                let lyrics = arranged
                    .and_then(|a| a.lyrics.clone())
                    .filter(|words| !words.trim().is_empty());
                let arrangement = arranged.and_then(|a| {
                    Some(PlanArrangement {
                        name: a.name.clone()?,
                        sequence: a.sequence.clone()?,
                    })
                });
                let own = item.attributes.custom_arrangement_sequence.clone();
                let own = own.filter(|own| !own.is_empty()).map(|sequence| {
                    let name = arranged.and_then(|a| a.name.as_deref()).unwrap_or("Order");
                    // Two items can sing one song in orders of their own, in one plan or two on a
                    // date, and a name is cut to a label's length, so the id has to fit in it.
                    let id = id.as_deref().unwrap_or_default();
                    let name = format!("{name:.80} · {dates:.60} · item {id}");
                    PlanArrangement { name, sequence }
                });
                Item::Song {
                    title: song
                        .and_then(|s| s.title.clone())
                        .filter(|t| !t.trim().is_empty())
                        .unwrap_or(title),
                    ccli: song
                        .and_then(|s| s.ccli_number)
                        .and_then(|n| u32::try_from(n).ok()),
                    arrangement: own.or(arrangement),
                    lyrics,
                    id,
                }
            }
            _ => Item::Other { title, id },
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

    use super::SERVICE;

    const NOT_FOUND: i32 = -25300;

    fn open(path: Option<&Path>) -> Result<SecKeychain> {
        crate::keychain::imp::open_at(path)
    }

    pub(super) fn store(path: Option<&Path>, account: &str, secret: &[u8]) -> Result<()> {
        open(path)?
            .set_generic_password(SERVICE, account, secret)
            .context("saving the Planning Center token in the Keychain")
    }

    pub(super) fn load(path: Option<&Path>, account: &str) -> Result<Option<Vec<u8>>> {
        let keychain = open(path)?;
        match find_generic_password(Some(&[keychain]), SERVICE, account) {
            Ok((password, _)) => Ok(Some(password.to_owned())),
            Err(error) if error.code() == NOT_FOUND => Ok(None),
            Err(error) => Err(error).context("reading the Planning Center token from the Keychain"),
        }
    }

    pub(super) fn forget(path: Option<&Path>, account: &str) -> Result<()> {
        let keychain = open(path)?;
        match find_generic_password(Some(&[keychain]), SERVICE, account) {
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

    pub(super) fn store(_: Option<&Path>, _: &str, _: &[u8]) -> Result<()> {
        bail!("Planning Center needs the macOS Keychain")
    }

    #[expect(
        clippy::unnecessary_wraps,
        reason = "the Mac keychain can fail, and callers use the same Result"
    )]
    pub(super) fn load(_: Option<&Path>, _: &str) -> Result<Option<Vec<u8>>> {
        Ok(None)
    }

    #[expect(
        clippy::unnecessary_wraps,
        reason = "the Mac keychain can fail, and callers use the same Result"
    )]
    pub(super) fn forget(_: Option<&Path>, _: &str) -> Result<()> {
        Ok(())
    }
}
