//! Copies of the library and settings in the home's backups folder, one folder each, taken as the
//! engine starts, once a day while it runs and when asked. Media, imported Bibles, the tokens and
//! the sync key stay out: media and Bibles are large and come back from their own files, and a
//! backup must never hold a secret.

use std::fs;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError};

use anyhow::{Context, Result, anyhow, bail};
use livepresenter_api::backups::{BACKUPS_KEPT, Backup, BackupList, BackupReason, BackupRestored};
use livepresenter_api::library::BackupId;
use serde::{Deserialize, Serialize};

use crate::home::{create_private_dir, parse_own_file, write_private};
use crate::tokens::{digest_bytes, read_if_present};

const MANIFEST_FILE: &str = "backup.json";
const TAKING_DIR: &str = ".taking";
const DAY_SECONDS: i64 = 24 * 60 * 60;

/// One of the home's files a backup holds, read and replaced through the store that owns it.
pub trait Kept: Sync {
    /// Its file's name, in the home and in a backup.
    fn file_name(&self) -> &str;
    /// What it holds now, as its file would hold it.
    fn snapshot(&self) -> Result<Vec<u8>>;
    /// Whether `bytes` would load, changing nothing.
    fn check(&self, bytes: &[u8]) -> Result<()>;
    /// Replaces everything it holds with `bytes`.
    fn restore(&self, bytes: &[u8]) -> Result<()>;
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Manifest {
    taken: String,
    reason: BackupReason,
    /// Of every file it holds, so a backup is skipped when nothing changed since the newest.
    digest: String,
}

#[derive(Debug, thiserror::Error)]
pub enum RestoreError {
    #[error("no backup is called {0}; see livepresenter backup list")]
    NotFound(BackupId),
    #[error("{0:#}")]
    Invalid(anyhow::Error),
    #[error(transparent)]
    Failed(#[from] anyhow::Error),
}

#[derive(Debug)]
pub struct Backups {
    dir: PathBuf,
    lock: Mutex<()>,
}

impl Backups {
    /// # Errors
    /// The backups folder can't be made.
    pub fn open(dir: PathBuf) -> Result<Self> {
        create_private_dir(&dir)?;
        Ok(Self {
            dir,
            lock: Mutex::new(()),
        })
    }

    pub fn list(&self) -> BackupList {
        let mut backups: Vec<Backup> = self
            .ids()
            .into_iter()
            .filter_map(|id| {
                let manifest = self.manifest(&id)?;
                Some(Backup {
                    id,
                    taken: manifest.taken,
                    reason: manifest.reason,
                })
            })
            .collect();
        backups.sort_by(|a, b| b.id.cmp(&a.id));
        BackupList { backups }
    }

    /// Whether a day has passed since the newest backup, or there is none.
    pub fn due(&self) -> bool {
        let newest = self.list().backups.into_iter().next();
        newest
            .and_then(|backup| backup.taken.parse::<jiff::Timestamp>().ok())
            .is_none_or(|taken| {
                jiff::Timestamp::now().as_second() - taken.as_second() >= DAY_SECONDS
            })
    }

    /// Takes a backup of `kept`, or answers with the newest when nothing changed since it.
    ///
    /// # Errors
    /// A store couldn't be read or the backup couldn't be written.
    pub fn take(&self, kept: &[&dyn Kept], reason: BackupReason) -> Result<Backup> {
        let _held = self.lock();
        self.take_held(kept, reason)
    }

    /// Checks every file in the backup loads, backs up the library as it is, then replaces each
    /// store with the backup's file. A store that wasn't backed up yet when it was taken is left
    /// as it is.
    ///
    /// # Errors
    /// The backup doesn't exist, lost a file since it was taken, holds one that wouldn't load, or
    /// a store couldn't be saved; after the backup taken first, the answer names it so the restore can be undone.
    pub fn restore(
        &self,
        kept: &[&dyn Kept],
        id: &BackupId,
    ) -> Result<BackupRestored, RestoreError> {
        let _held = self.lock();
        let folder = self.dir.join(id.to_string());
        let Some(manifest) = self.manifest(id) else {
            return Err(RestoreError::NotFound(id.clone()));
        };
        let mut files = Vec::with_capacity(kept.len());
        let mut left = Vec::new();
        for store in kept {
            let name = store.file_name();
            match read_if_present(&folder.join(name)).map_err(RestoreError::Invalid)? {
                Some(bytes) => {
                    store
                        .check(&bytes)
                        .with_context(|| format!("its {name} won't load"))
                        .map_err(RestoreError::Invalid)?;
                    files.push((*store, bytes));
                }
                None => left.push(name),
            }
        }
        if let Some(name) = left.first()
            && manifest.digest != digest(&files)
        {
            return Err(RestoreError::Invalid(anyhow!("it has no {name}")));
        }
        let undo = self
            .take_held(kept, BackupReason::BeforeRestore)
            .map_err(RestoreError::Failed)?;
        for (store, bytes) in &files {
            store.restore(bytes).map_err(|error| {
                RestoreError::Failed(error.context(format!(
                    "restoring {} from {id}; restore {} to undo what was restored",
                    store.file_name(),
                    undo.id
                )))
            })?;
        }
        Ok(BackupRestored {
            restored: id.clone(),
            undo: undo.id,
            left: left
                .iter()
                .map(|name| name.trim_end_matches(".json").replace('-', " "))
                .collect(),
        })
    }

    fn take_held(&self, kept: &[&dyn Kept], reason: BackupReason) -> Result<Backup> {
        let mut files = Vec::with_capacity(kept.len());
        for store in kept {
            let bytes = store
                .snapshot()
                .with_context(|| format!("reading {}", store.file_name()))?;
            files.push((*store, bytes));
        }
        let digest = digest(&files);
        if let Some(newest) = self.list().backups.into_iter().next()
            && self
                .manifest(&newest.id)
                .is_some_and(|manifest| manifest.digest == digest)
        {
            return Ok(newest);
        }
        let now = jiff::Timestamp::now();
        let id = self.free_id(&now)?;
        let staging = self.dir.join(TAKING_DIR);
        remove_dir(&staging)?;
        create_private_dir(&staging)?;
        for (store, bytes) in &files {
            write_private(&staging.join(store.file_name()), bytes)?;
        }
        let manifest = Manifest {
            taken: now.to_string(),
            reason,
            digest,
        };
        write_private(
            &staging.join(MANIFEST_FILE),
            &serde_json::to_vec_pretty(&manifest)?,
        )?;
        fs::rename(&staging, self.dir.join(id.to_string()))
            .with_context(|| format!("moving backup {id} into place"))?;
        self.prune();
        Ok(Backup {
            id,
            taken: manifest.taken,
            reason,
        })
    }

    fn free_id(&self, now: &jiff::Timestamp) -> Result<BackupId> {
        let stamp = now.strftime("%Y%m%d-%H%M%S").to_string();
        for n in 1..100 {
            let name = if n == 1 {
                stamp.clone()
            } else {
                format!("{stamp}-{n}")
            };
            if !self.dir.join(&name).exists() {
                return Ok(BackupId::try_from(name)?);
            }
        }
        bail!("too many backups taken in the same second")
    }

    /// Deletes the oldest backups past the number kept.
    fn prune(&self) {
        let mut ids = self.ids();
        ids.sort();
        let extra = ids.len().saturating_sub(BACKUPS_KEPT);
        for id in ids.into_iter().take(extra) {
            if let Err(error) = remove_dir(&self.dir.join(id.to_string())) {
                tracing::warn!(error = format!("{error:#}"), %id, "couldn't delete an old backup");
            }
        }
    }

    /// The folders here named as backups, whatever they hold.
    fn ids(&self) -> Vec<BackupId> {
        let Ok(entries) = fs::read_dir(&self.dir) else {
            return Vec::new();
        };
        entries
            .filter_map(|entry| {
                let entry = entry.ok()?;
                entry.file_type().ok()?.is_dir().then_some(())?;
                BackupId::try_from(entry.file_name().into_string().ok()?).ok()
            })
            .collect()
    }

    fn manifest(&self, id: &BackupId) -> Option<Manifest> {
        let path = self.dir.join(id.to_string()).join(MANIFEST_FILE);
        parse_own_file(&read_if_present(&path).ok()??).ok()
    }

    fn lock(&self) -> MutexGuard<'_, ()> {
        self.lock.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn digest(files: &[(&dyn Kept, Vec<u8>)]) -> String {
    let mut whole = Vec::new();
    for (store, bytes) in files {
        whole.extend_from_slice(store.file_name().as_bytes());
        whole.extend_from_slice(&(bytes.len() as u64).to_le_bytes());
        whole.extend_from_slice(bytes);
    }
    digest_bytes(&whole)
}

fn remove_dir(dir: &Path) -> Result<()> {
    match fs::remove_dir_all(dir) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => {
            Err(error).with_context(|| format!("deleting {}", dir.display()))
        }
        _ => Ok(()),
    }
}
