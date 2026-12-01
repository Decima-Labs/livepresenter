//! A library kept in one of the home's files, such as the songs or the playlists, saved whole on
//! every change so a crash leaves either the old file or the new one.

use std::collections::BTreeMap;
use std::fmt::Display;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};

use anyhow::{Context, Result, bail};
use serde::Serialize;
use serde::de::DeserializeOwned;

use crate::home::{parse_own_file, replace_own_file};
use crate::tokens::{STORE_MAX_BYTES, digest_bytes, read_if_present};

pub trait Shelved: Clone + std::fmt::Debug + Serialize + DeserializeOwned {
    type Id: Ord + Clone + Display + std::fmt::Debug;
    const NOUN: &'static str;
    const KEY: &'static str;
    const MAX: usize;

    fn id(&self) -> &Self::Id;

    /// Why the item can't be kept, beyond what its type already refuses.
    fn fault(&self) -> Option<String> {
        None
    }
}

#[derive(Debug)]
pub struct Shelf<T: Shelved> {
    path: PathBuf,
    store: Mutex<Store<T>>,
}

#[derive(Debug)]
struct Store<T: Shelved> {
    items: BTreeMap<T::Id, T>,
    on_disk: Option<String>,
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
            }),
        })
    }

    pub fn all(&self) -> Vec<T> {
        self.lock().items.values().cloned().collect()
    }

    pub fn find(&self, id: &T::Id) -> Option<T> {
        self.lock().items.get(id).cloned()
    }

    pub fn add(&self, item: T) -> Result<T, StoreError> {
        let mut store = self.lock();
        if store.items.contains_key(item.id()) {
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
        if !store.items.contains_key(item.id()) {
            return Err(unknown::<T>(item.id()));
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

    fn put(&self, store: &mut Store<T>, item: T) -> Result<T, StoreError> {
        if let Some(fault) = item.fault() {
            return Err(StoreError::Invalid(fault));
        }
        let mut items = store.items.clone();
        items.insert(item.id().clone(), item.clone());
        self.save(store, items)?;
        Ok(item)
    }

    fn save(&self, store: &mut Store<T>, items: BTreeMap<T::Id, T>) -> Result<(), StoreError> {
        let file = BTreeMap::from([(T::KEY, items.values().collect::<Vec<_>>())]);
        let bytes =
            serde_json::to_vec_pretty(&file).map_err(|error| StoreError::Save(error.into()))?;
        if bytes.len() as u64 > STORE_MAX_BYTES {
            return Err(full::<T>());
        }
        let digest = replace_own_file(&self.path, store.on_disk.as_deref(), &bytes)
            .map_err(StoreError::Save)?;
        store.on_disk = Some(digest);
        store.items = items;
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, Store<T>> {
        self.store.lock().unwrap_or_else(PoisonError::into_inner)
    }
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

fn load<T: Shelved>(bytes: &[u8]) -> Result<BTreeMap<T::Id, T>> {
    let mut file: BTreeMap<String, Vec<T>> = parse_own_file(bytes)?;
    let (Some(list), true) = (file.remove(T::KEY), file.is_empty()) else {
        bail!("it should hold only a {} list", T::KEY);
    };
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
        let id = item.id().clone();
        if items.insert(id.clone(), item).is_some() {
            bail!("the id {id} appears twice");
        }
    }
    Ok(items)
}
