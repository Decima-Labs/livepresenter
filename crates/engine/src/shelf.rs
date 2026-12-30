//! A library kept in one of the home's files, such as the songs or the playlists, saved whole on
//! every change so a crash leaves either the old file or the new one.

use std::collections::BTreeMap;
use std::fmt::Display;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Mutex, MutexGuard, PoisonError};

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
    store: Mutex<Store<T>>,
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
            store: Mutex::new(Store {
                items,
                on_disk: on_disk.as_deref().map(digest_bytes),
                unsaved: false,
            }),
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
        self.lock().items.values().cloned().collect()
    }

    pub fn find(&self, id: &T::Id) -> Option<T> {
        self.lock().items.get(id).cloned()
    }

    pub fn add(&self, item: T) -> Result<T, StoreError> {
        let mut store = self.lock();
        if store.items.contains_key(&item.id()) {
            return Err(StoreError::Exists(format!(
                "a {} called {} already exists; delete it first, or pick another id",
                T::NOUN,
                item.id()
            )));
        }
        if store.items.len() >= T::MAX {
            return Err(full::<T>());
        }
        self.put(&mut store, item)
    }

    pub fn update(&self, item: T) -> Result<T, StoreError> {
        let mut store = self.lock();
        if !store.items.contains_key(&item.id()) {
            return Err(unknown::<T>(&item.id()));
        }
        self.put(&mut store, item)
    }

    /// Changes the item in place; `change` refusing leaves it as it was.
    pub fn change(
        &self,
        id: &T::Id,
        change: impl FnOnce(&mut T) -> Result<(), StoreError>,
    ) -> Result<T, StoreError> {
        let mut store = self.lock();
        let mut item = store
            .items
            .get(id)
            .cloned()
            .ok_or_else(|| unknown::<T>(id))?;
        change(&mut item)?;
        self.put(&mut store, item)
    }

    pub fn delete(&self, id: &T::Id) -> Result<T, StoreError> {
        let mut store = self.lock();
        let mut items = store.items.clone();
        let deleted = items.remove(id).ok_or_else(|| unknown::<T>(id))?;
        self.save(&mut store, items)?;
        Ok(deleted)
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
        let mut store = self.lock();
        let held = store.items.get(id);
        if held.map(digest_of).as_deref() != expected {
            return Err(StoreError::Exists(format!("{id} changed here meanwhile")));
        }
        let Some(item) = new else {
            store.items.remove(id);
            store.unsaved = true;
            drop(store);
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
        drop(store);
        self.bump();
        Ok(())
    }

    /// Saves the changes `replace_synced` holds in memory.
    pub fn keep_synced(&self) -> Result<(), StoreError> {
        let mut store = self.lock();
        if !store.unsaved {
            return Ok(());
        }
        let items = store.items.clone();
        self.save(&mut store, items)
    }

    fn put(&self, store: &mut Store<T>, item: T) -> Result<T, StoreError> {
        if let Some(fault) = item.fault() {
            return Err(StoreError::Invalid(fault));
        }
        let mut items = store.items.clone();
        items.insert(item.id(), item.clone());
        self.save(store, items)?;
        Ok(item)
    }

    fn save(&self, store: &mut Store<T>, items: BTreeMap<T::Id, T>) -> Result<(), StoreError> {
        let bytes = file_bytes(&items).map_err(StoreError::Save)?;
        if bytes.len() as u64 > STORE_MAX_BYTES {
            return Err(full::<T>());
        }
        let digest = replace_own_file(&self.path, store.on_disk.as_deref(), &bytes)
            .map_err(StoreError::Save)?;
        store.on_disk = Some(digest);
        store.items = items;
        store.unsaved = false;
        self.bump();
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, Store<T>> {
        self.store.lock().unwrap_or_else(PoisonError::into_inner)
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

impl<T: Shelved + Send> crate::backups::Kept for Shelf<T>
where
    T::Id: Send,
{
    fn file_name(&self) -> &str {
        self.path
            .file_name()
            .and_then(|name| name.to_str())
            .unwrap_or(T::KEY)
    }

    fn snapshot(&self) -> Result<Vec<u8>> {
        file_bytes(&self.lock().items)
    }

    fn check(&self, bytes: &[u8]) -> Result<()> {
        load::<T>(bytes).map(drop)
    }

    fn restore(&self, bytes: &[u8]) -> Result<()> {
        let items = load::<T>(bytes)?;
        let mut store = self.lock();
        self.save(&mut store, items).map_err(anyhow::Error::from)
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
