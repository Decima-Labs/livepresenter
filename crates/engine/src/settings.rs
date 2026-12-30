//! The operator's settings, kept in the home's settings.json, and other small choices kept the
//! same way in a file of their own.

use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};

use anyhow::{Context, Result};
use livepresenter_api::settings::Settings;
use serde::Serialize;
use serde::de::DeserializeOwned;

use crate::home::{parse_own_file, replace_own_file};
use crate::tokens::{digest_bytes, read_if_present};

#[derive(Debug)]
pub struct Store<T = Settings> {
    path: PathBuf,
    state: Mutex<(T, Option<String>)>,
}

impl<T: Serialize + DeserializeOwned + Default + Clone> Store<T> {
    /// # Errors
    /// The file can't be read, or isn't one this engine wrote.
    pub fn open(path: PathBuf) -> Result<Self> {
        let on_disk = read_if_present(&path).with_context(|| {
            format!(
                "{} can't be read; move it aside to start with no settings",
                path.display()
            )
        })?;
        let settings = match &on_disk {
            Some(bytes) => parse_own_file(bytes).with_context(|| {
                format!(
                    "{} isn't a valid settings file; move it aside to start with no settings",
                    path.display()
                )
            })?,
            None => T::default(),
        };
        Ok(Self {
            path,
            state: Mutex::new((settings, on_disk.as_deref().map(digest_bytes))),
        })
    }

    pub fn get(&self) -> T {
        self.lock().0.clone()
    }

    /// # Errors
    /// The file couldn't be written, or was changed outside the engine.
    pub fn set(&self, settings: T) -> Result<T> {
        self.keep(&mut self.lock(), settings)
    }

    /// Keeps what `next` makes of the settings kept now, with nothing else changing them meanwhile.
    ///
    /// # Errors
    /// `next` refused, or inside it, the file couldn't be written, or was changed outside the engine.
    pub fn change<E>(&self, next: impl FnOnce(&T) -> Result<T, E>) -> Result<Result<T>, E> {
        let mut state = self.lock();
        let settings = next(&state.0)?;
        Ok(self.keep(&mut state, settings))
    }

    fn keep(&self, state: &mut (T, Option<String>), settings: T) -> Result<T> {
        let bytes = serde_json::to_vec_pretty(&settings)?;
        let digest = replace_own_file(&self.path, state.1.as_deref(), &bytes)?;
        *state = (settings.clone(), Some(digest));
        Ok(settings)
    }

    fn lock(&self) -> MutexGuard<'_, (T, Option<String>)> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

impl crate::backups::Kept for Store<Settings> {
    fn file_name(&self) -> &str {
        livepresenter_api::home::SETTINGS_FILE
    }

    fn snapshot(&self) -> Result<Vec<u8>> {
        Ok(serde_json::to_vec_pretty(&self.get())?)
    }

    fn check(&self, bytes: &[u8]) -> Result<()> {
        parse_own_file::<Settings>(bytes).map(drop)
    }

    fn restore(&self, bytes: &[u8]) -> Result<()> {
        self.set(parse_own_file(bytes)?).map(drop)
    }
}
