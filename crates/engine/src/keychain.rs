//! Secrets kept in the login keychain, or in the keychain `LIVEPRESENTER_KEYCHAIN` names, which the
//! verify loops point at a scratch one.

use std::path::PathBuf;

use anyhow::Result;

pub const KEYCHAIN_ENV: &str = "LIVEPRESENTER_KEYCHAIN";

/// One secret, by the service and account it is filed under.
#[derive(Debug, Clone)]
pub struct Item {
    keychain: Option<PathBuf>,
    service: &'static str,
    account: &'static str,
}

impl Item {
    pub fn new(service: &'static str, account: &'static str) -> Self {
        Self {
            keychain: std::env::var_os(KEYCHAIN_ENV).map(PathBuf::from),
            service,
            account,
        }
    }

    /// # Errors
    /// The keychain can't be opened or written.
    pub fn store(&self, secret: &[u8]) -> Result<()> {
        imp::store(self, secret)
    }

    /// # Errors
    /// The keychain can't be opened, or the secret can't be removed.
    pub fn forget(&self) -> Result<()> {
        imp::forget(self)
    }
}

#[cfg(target_os = "macos")]
mod imp {
    use anyhow::{Context, Result};
    use security_framework::os::macos::keychain::SecKeychain;
    use security_framework::os::macos::passwords::find_generic_password;

    use super::Item;

    const NOT_FOUND: i32 = -25300;

    fn open(item: &Item) -> Result<SecKeychain> {
        match &item.keychain {
            Some(path) => SecKeychain::open(path)
                .with_context(|| format!("opening the keychain at {}", path.display())),
            None => SecKeychain::default().context("opening the login keychain"),
        }
    }

    pub(super) fn store(item: &Item, secret: &[u8]) -> Result<()> {
        open(item)?
            .set_generic_password(item.service, item.account, secret)
            .with_context(|| format!("saving {} in the Keychain", item.service))
    }

    pub(super) fn forget(item: &Item) -> Result<()> {
        let keychain = open(item)?;
        match find_generic_password(Some(&[keychain]), item.service, item.account) {
            Ok((_, found)) => {
                found.delete();
                Ok(())
            }
            Err(error) if error.code() == NOT_FOUND => Ok(()),
            Err(error) => {
                Err(error).with_context(|| format!("removing {} from the Keychain", item.service))
            }
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod imp {
    use anyhow::{Result, bail};

    use super::Item;

    pub(super) fn store(item: &Item, _: &[u8]) -> Result<()> {
        bail!("{} needs the macOS Keychain", item.service)
    }

    pub(super) fn forget(_: &Item) -> Result<()> {
        Ok(())
    }
}
