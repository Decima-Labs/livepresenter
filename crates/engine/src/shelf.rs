//! A library kept in one of the home's files, such as the songs or the playlists, saved whole on
//! every change so a crash leaves either the old file or the new one.

use std::collections::BTreeMap;
use std::fmt::Display;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard, PoisonError, RwLock, RwLockReadGuard, RwLockWriteGuard};

use anyhow::{Context, Result, bail};
use serde::de::{DeserializeOwned, MapAccess, Visitor};
use serde::{Deserialize, Deserializer, Serialize};

use crate::home::{parse_own_file, replace_own_file};
use crate::tokens::{STORE_MAX_BYTES, digest_bytes, read_if_present};

pub trait Shelved: Clone + std::fmt::Debug + Serialize + DeserializeOwned {
    type Id: Ord + Clone + Display + std::fmt::Debug;
    const NOUN: &'static str;
    const KEY: &'static str;
    const MAX: usize;

    fn id(&self) -> Self::Id;

    /// Why the item can't be kept, beyond what its type already refuses.
    fn fault(&self) -> Option<String> {
        None
    }
}

#[derive(Debug)]
pub struct Shelf<T: Shelved> {
    path: PathBuf,
    store: RwLock<Store<T>>,
    saving: Mutex<()>,
    generation: AtomicU64,
}

#[derive(Debug)]
struct Store<T: Shelved> {
    items: BTreeMap<T::Id, T>,
    on_disk: Option<String>,
    /// Synced changes held only here until `keep_synced`, or the next edit, saves them.
    unsaved: bool,
}

#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error("{0}")]
    Exists(String),
    #[error("{0}")]
    Unknown(String),
    #[error("{0}")]
    Full(String),
    #[error("{0}")]
    Invalid(String),
    #[error(transparent)]
    Save(anyhow::Error),
}

impl<T: Shelved> Shelf<T> {
    /// # Errors
    /// The file can't be read, or isn't one this engine wrote.
    pub fn open(path: PathBuf) -> Result<Self> {
        let move_aside = || {
            format!(
                "{} isn't a valid {} file; move it aside to start with none",
                path.display(),
                T::KEY
            )
        };
        let on_disk = read_if_present(&path).with_context(move_aside)?;
        let items = match &on_disk {
            Some(bytes) => load::<T>(bytes).with_context(move_aside)?,
            None => BTreeMap::new(),
        };
        Ok(Self {
            path,
            store: RwLock::new(Store {
                items,
                on_disk: on_disk.as_deref().map(digest_bytes),
                unsaved: false,
            }),
            saving: Mutex::new(()),
            generation: AtomicU64::new(1),
        })
    }

    #[must_use]
    pub fn generation(&self) -> u64 {
        self.generation.load(Ordering::Acquire)
    }

    fn bump(&self) {
        self.generation.fetch_add(1, Ordering::AcqRel);
    }

    pub fn all(&self) -> Vec<T> {
        self.read().items.values().cloned().collect()
    }

    pub fn find(&self, id: &T::Id) -> Option<T> {
        self.read().items.get(id).cloned()
    }

    pub fn add(&self, item: T) -> Result<T, StoreError> {
        let _saving = self.saving();
        if self.read().items.contains_key(&item.id()) {
            return Err(StoreError::Exists(format!(
                "a {} called {} already exists; delete it first, or pick another id",
                T::NOUN,
                item.id()
            )));
        }
        if self.read().items.len() >= T::MAX {
            return Err(full::<T>());
        }
        self.put(item).map(|(item, _)| item)
    }

    pub(crate) fn add_counted(&self, item: T) -> Result<(T, u64), StoreError> {
        let _saving = self.saving();
        if self.read().items.contains_key(&item.id()) {
            return Err(StoreError::Exists(format!(
                "a {} called {} already exists; delete it first, or pick another id",
                T::NOUN,
                item.id()
            )));
        }
        if self.read().items.len() >= T::MAX {
            return Err(full::<T>());
        }
        self.put(item)
    }

    pub fn update(&self, item: T) -> Result<T, StoreError> {
        let _saving = self.saving();
        if !self.read().items.contains_key(&item.id()) {
            return Err(unknown::<T>(&item.id()));
        }
        self.put(item).map(|(item, _)| item)
    }

    /// Changes the item in place; `change` refusing leaves it as it was.
    pub fn change(
        &self,
        id: &T::Id,
        change: impl FnOnce(&mut T) -> Result<(), StoreError>,
    ) -> Result<T, StoreError> {
        let _saving = self.saving();
        let mut item = self
            .read()
            .items
            .get(id)
            .cloned()
            .ok_or_else(|| unknown::<T>(id))?;
        change(&mut item)?;
        self.put(item).map(|(item, _)| item)
    }

    pub(crate) fn change_counted(
        &self,
        id: &T::Id,
        change: impl FnOnce(&mut T) -> Result<(), StoreError>,
    ) -> Result<(T, u64), StoreError> {
        let _saving = self.saving();
        let mut item = self
            .read()
            .items
            .get(id)
            .cloned()
            .ok_or_else(|| unknown::<T>(id))?;
        change(&mut item)?;
        self.put(item)
    }

    pub fn delete(&self, id: &T::Id) -> Result<T, StoreError> {
        self.delete_counted(id).map(|(item, _)| item)
    }

    pub(crate) fn delete_counted(&self, id: &T::Id) -> Result<(T, u64), StoreError> {
        let _saving = self.saving();
        let mut items = self.read().items.clone();
        let deleted = items.remove(id).ok_or_else(|| unknown::<T>(id))?;
        let generation = self.save(items)?;
        Ok((deleted, generation))
    }

    /// Puts in or takes out what another engine synced, only if the item is still as this engine
    /// last synced it (`expected`), so an edit made here meanwhile is never lost. The change is
    /// held in memory until `keep_synced`, so a pass taking thousands of items writes the file once.
    pub fn replace_synced(
        &self,
        id: &T::Id,
        expected: Option<&str>,
        new: Option<T>,
    ) -> Result<(), StoreError> {
        let _saving = self.saving();
        let mut store = self.write();
        let held = store.items.get(id);
        if held.map(digest_of).as_deref() != expected {
            return Err(StoreError::Exists(format!("{id} changed here meanwhile")));
        }
        let Some(item) = new else {
            store.items.remove(id);
            store.unsaved = true;
            self.bump();
            return Ok(());
        };
        if &item.id() != id {
            return Err(StoreError::Invalid(format!("it names another {}", T::NOUN)));
        }
        if let Some(fault) = item.fault() {
            return Err(StoreError::Invalid(fault));
        }
        if held.is_none() && store.items.len() >= T::MAX {
            return Err(full::<T>());
        }
        store.items.insert(item.id(), item);
        store.unsaved = true;
        self.bump();
        Ok(())
    }

    /// Saves the changes `replace_synced` holds in memory.
    pub fn keep_synced(&self) -> Result<(), StoreError> {
        let _saving = self.saving();
        if !self.read().unsaved {
            return Ok(());
        }
        let items = self.read().items.clone();
        self.save(items).map(drop)
    }

    fn put(&self, item: T) -> Result<(T, u64), StoreError> {
        if let Some(fault) = item.fault() {
            return Err(StoreError::Invalid(fault));
        }
        let mut items = self.read().items.clone();
        items.insert(item.id(), item.clone());
        let generation = self.save(items)?;
        Ok((item, generation))
    }

    fn save(&self, items: BTreeMap<T::Id, T>) -> Result<u64, StoreError> {
        let bytes = file_bytes(&items).map_err(StoreError::Save)?;
        if bytes.len() as u64 > STORE_MAX_BYTES {
            return Err(full::<T>());
        }
        let on_disk = self.read().on_disk.clone();
        let digest =
            replace_own_file(&self.path, on_disk.as_deref(), &bytes).map_err(StoreError::Save)?;
        let mut store = self.write();
        store.on_disk = Some(digest);
        store.items = items;
        store.unsaved = false;
        self.bump();
        Ok(self.generation())
    }

    fn read(&self) -> RwLockReadGuard<'_, Store<T>> {
        self.store.read().unwrap_or_else(PoisonError::into_inner)
    }

    fn write(&self) -> RwLockWriteGuard<'_, Store<T>> {
        self.store.write().unwrap_or_else(PoisonError::into_inner)
    }

    fn saving(&self) -> MutexGuard<'_, ()> {
        self.saving.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

/// The same on every engine for the same item, so sync can tell whether it changed.
pub fn digest_of<T: Serialize>(item: &T) -> String {
    livepresenter_api::songs::digest_of(item).unwrap_or_else(|error| {
        tracing::error!(%error, "couldn't digest a library item");
        digest_bytes(b"livepresenter:unserializable")
    })
}

fn unknown<T: Shelved>(id: &T::Id) -> StoreError {
    StoreError::Unknown(format!(
        "no {} is called {id}; see livepresenter {} list",
        T::NOUN,
        T::NOUN
    ))
}

fn full<T: Shelved>() -> StoreError {
    StoreError::Full(format!(
        "the library already holds {} {}s or {} MiB of them; delete one first",
        T::MAX,
        T::NOUN,
        STORE_MAX_BYTES / 1024 / 1024
    ))
}

impl<T: Shelved + Send + Sync> crate::backups::Kept for Shelf<T>
where
    T::Id: Send + Sync,
{
    fn file_name(&self) -> &str {
        self.path
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or(T::KEY)
    }

    fn snapshot(&self) -> Result<Vec<u8>> {
        file_bytes(&self.read().items)
    }

    fn check(&self, bytes: &[u8]) -> Result<()> {
        load::<T>(bytes).map(drop)
    }

    fn restore(&self, bytes: &[u8]) -> Result<()> {
        let items = load::<T>(bytes)?;
        let _saving = self.saving();
        self.save(items).map(drop).map_err(anyhow::Error::from)
    }
}

fn file_bytes<T: Shelved>(items: &BTreeMap<T::Id, T>) -> Result<Vec<u8>> {
    let file = BTreeMap::from([(T::KEY, items.values().collect::<Vec<_>>())]);
    Ok(serde_json::to_vec_pretty(&file)?)
}

fn load<T: Shelved>(bytes: &[u8]) -> Result<BTreeMap<T::Id, T>> {
    let Entries(entries) = parse_own_file::<Entries<T>>(bytes)?;
    let mut entries = entries.into_iter();
    let (Some((key, list)), None) = (entries.next(), entries.next()) else {
        bail!("it should hold only a {} list, once", T::KEY);
    };
    if key != T::KEY {
        bail!("it should hold only a {} list, once", T::KEY);
    }
    if list.len() > T::MAX {
        bail!(
            "it holds {} {}s; an engine keeps at most {}",
            list.len(),
            T::NOUN,
            T::MAX
        );
    }
    let mut items = BTreeMap::new();
    for item in list {
        if item.fault().is_some() {
            bail!("the {} {} breaks a rule", T::NOUN, item.id());
        }
        let id = item.id();
        if items.insert(id.clone(), item).is_some() {
            bail!("the id {id} appears twice");
        }
    }
    Ok(items)
}

/// A file's keys in the order written, so a list given twice is refused rather than the last
/// one silently replacing the first.
struct Entries<T>(Vec<(String, Vec<T>)>);

impl<'de, T: Deserialize<'de>> Deserialize<'de> for Entries<T> {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        deserializer.deserialize_map(EntriesVisitor(std::marker::PhantomData))
    }
}

struct EntriesVisitor<T>(std::marker::PhantomData<T>);

impl<'de, T: Deserialize<'de>> Visitor<'de> for EntriesVisitor<T> {
    type Value = Entries<T>;

    fn expecting(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "an object holding one list")
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Self::Value, A::Error> {
        let mut entries = Vec::new();
        while let Some(entry) = map.next_entry()? {
            entries.push(entry);
        }
        Ok(Entries(entries))
    }
}
