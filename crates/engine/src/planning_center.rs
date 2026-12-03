//! Planning Center Services: a personal access token kept in the macOS Keychain. The token's
//! secret lives only in the Keychain and in the Authorization header of a request to Planning Center; it is never logged or answered.

use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::Duration;

use anyhow::{Context, Result};
use livepresenter_api::library::Label;
use livepresenter_api::planning_center::PlanningCenterStatus;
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

#[derive(Debug, thiserror::Error)]
pub enum Refusal {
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
    attributes: A,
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

    pub(super) fn forget(_: Option<&Path>) -> Result<()> {
        Ok(())
    }
}
