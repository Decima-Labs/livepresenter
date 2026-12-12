//! Secrets kept in the login store of saved secrets, or in the store `LIVEPRESENTER_KEYCHAIN` names, which the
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
    /// The store of saved secrets can't be opened or written.
    pub fn store(&self, secret: &[u8]) -> Result<()> {
        imp::store(self, secret)
    }

    /// The secret, or None when none is kept.
    /// # Errors
    /// The store of saved secrets can't be opened or read.
    pub fn find(&self) -> Result<Option<Vec<u8>>> {
        imp::find(self)
    }

    /// # Errors
    /// The store of saved secrets can't be opened, or the secret can't be removed.
    pub fn forget(&self) -> Result<()> {
        imp::forget(self)
    }
}

#[cfg(target_os = "macos")]
pub(crate) mod imp {
    use std::path::Path;
    use std::sync::OnceLock;

    use anyhow::{Context, Result};
    use security_framework::os::macos::keychain::{KeychainUserInteractionLock, SecKeychain};
    use security_framework::os::macos::passwords::find_generic_password;

    use super::Item;

    const NOT_FOUND: i32 = -25300;

    fn open(item: &Item) -> Result<SecKeychain> {
        open_at(item.keychain.as_deref())
    }

    /// The keychain at `path`, else the login keychain, with Keychain dialogs off.
    pub(crate) fn open_at(path: Option<&Path>) -> Result<SecKeychain> {
        // The engine runs headless, so a Keychain dialog would wait on whoever sits at this Mac;
        // with interaction off, a locked or untrusting keychain fails at once instead. The setting
        // is process-wide, so the lock is kept for the engine's life rather than per call, where
        // one call's drop would turn dialogs back on under another.
        static NO_DIALOGS: OnceLock<KeychainUserInteractionLock> = OnceLock::new();
        if NO_DIALOGS.get().is_none() {
            let _ = NO_DIALOGS.set(
                SecKeychain::disable_user_interaction().context("turning off Keychain dialogs")?,
            );
        }
        match path {
            Some(path) => SecKeychain::open(path)
                .with_context(|| format!("opening the keychain at {}", path.display())),
            None => SecKeychain::default().context("opening the login keychain"),
        }
    }

    pub(super) fn store(item: &Item, secret: &[u8]) -> Result<()> {
        open(item)?
            .set_generic_password(item.service, item.account, secret)
            .with_context(|| format!("saving {} on this computer", item.service))
    }

    pub(super) fn find(item: &Item) -> Result<Option<Vec<u8>>> {
        let keychain = open(item)?;
        match find_generic_password(Some(&[keychain]), item.service, item.account) {
            Ok((secret, _)) => Ok(Some(secret.as_ref().to_vec())),
            Err(error) if error.code() == NOT_FOUND => Ok(None),
            Err(error) => Err(error)
                .with_context(|| format!("reading the {} saved on this computer", item.service)),
        }
    }

    pub(super) fn forget(item: &Item) -> Result<()> {
        let keychain = open(item)?;
        match find_generic_password(Some(&[keychain]), item.service, item.account) {
            Ok((_, found)) => {
                found.delete();
                Ok(())
            }
            Err(error) if error.code() == NOT_FOUND => Ok(()),
            Err(error) => Err(error)
                .with_context(|| format!("removing the {} saved on this computer", item.service)),
        }
    }
}

#[cfg(not(target_os = "macos"))]
mod imp {
    use anyhow::{Result, bail};

    use super::Item;

    pub(super) fn store(item: &Item, _: &[u8]) -> Result<()> {
        bail!(
            "{} needs a secure key store, which isn't available on this computer yet",
            item.service
        )
    }

    pub(super) fn find(_: &Item) -> Result<Option<Vec<u8>>> {
        Ok(None)
    }

    pub(super) fn forget(_: &Item) -> Result<()> {
        Ok(())
    }
}
