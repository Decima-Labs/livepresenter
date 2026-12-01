use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Mutex, MutexGuard, PoisonError};

use anyhow::{Context, Result, bail};
use livepresenter_api::theme::ThemeName;
use livepresenter_api::theme::{USER_THEMES_MAX, starter_pack};
use livepresenter_api::{Theme, ThemeId, ThemeList};

use crate::tokens::{digest_bytes, read_if_present};

/// The starter pack, which never changes, and the themes people import, kept in the home's
/// themes file.
#[derive(Debug)]
pub struct Themes {
    path: PathBuf,
    starter: Vec<Theme>,
    store: Mutex<Store>,
}

#[derive(Debug, Clone)]
struct Store {
    imported: BTreeMap<ThemeId, Theme>,
    on_disk: Option<String>,
}

#[derive(Debug, thiserror::Error)]
pub enum ImportError {
    #[error("{0} is a starter theme, which can't be replaced; give yours another id")]
    Starter(String),
    #[error("a theme called {0} is already in the library; delete it first to replace it")]
    Exists(String),
    #[error("{0} is a starter theme's name; give yours another so the two can be told apart")]
    StarterName(String),
    #[error("the library already holds {USER_THEMES_MAX} imported themes; delete one first")]
    Full,
    #[error(transparent)]
    Save(anyhow::Error),
}

#[derive(Debug, thiserror::Error)]
pub enum DeleteError {
    #[error("{0} is a starter theme, which can't be deleted")]
    Starter(String),
    #[error("no imported theme is called {0}; see livepresenter theme list")]
    Unknown(String),
    #[error(transparent)]
    Save(anyhow::Error),
}

impl Themes {
    /// # Errors
    /// The themes file can't be read, or isn't one this engine wrote.
    pub fn open(path: PathBuf) -> Result<Self> {
        let starter = starter_pack();
        let move_aside = || {
            format!(
                "{} isn't a valid themes file; move it aside to start with only the starter themes",
                path.display()
            )
        };
        let on_disk = read_if_present(&path).with_context(move_aside)?;
        let imported = match &on_disk {
            Some(bytes) => load(bytes, &starter).with_context(move_aside)?,
            None => BTreeMap::new(),
        };
        Ok(Self {
            path,
            starter,
            store: Mutex::new(Store {
                imported,
                on_disk: on_disk.as_deref().map(digest_bytes),
            }),
        })
    }

    pub fn list(&self) -> ThemeList {
        let store = self.lock();
        ThemeList {
            themes: self
                .starter
                .iter()
                .chain(store.imported.values())
                .cloned()
                .collect(),
        }
    }

    pub fn find(&self, id: &ThemeId) -> Option<Theme> {
        self.starter
            .iter()
            .find(|theme| &theme.id == id)
            .cloned()
            .or_else(|| self.lock().imported.get(id).cloned())
    }

    pub fn import(&self, theme: Theme) -> Result<Theme, ImportError> {
        if self.is_starter(&theme.id) {
            return Err(ImportError::Starter(theme.id.into()));
        }
        if let Some(starter) = self.starter_named(&theme.name) {
            return Err(ImportError::StarterName(starter.name.as_str().to_owned()));
        }
        let mut store = self.lock();
        if store.imported.contains_key(&theme.id) {
            return Err(ImportError::Exists(theme.id.into()));
        }
        if store.imported.len() >= USER_THEMES_MAX {
            return Err(ImportError::Full);
        }
        let mut next = store.clone();
        next.imported.insert(theme.id.clone(), theme.clone());
        self.save(&mut next).map_err(ImportError::Save)?;
        *store = next;
        Ok(theme)
    }

    pub fn delete(&self, id: &ThemeId) -> Result<Theme, DeleteError> {
        if self.is_starter(id) {
            return Err(DeleteError::Starter(id.as_str().to_owned()));
        }
        let mut store = self.lock();
        let mut next = store.clone();
        let Some(deleted) = next.imported.remove(id) else {
            return Err(DeleteError::Unknown(id.as_str().to_owned()));
        };
        self.save(&mut next).map_err(DeleteError::Save)?;
        *store = next;
        Ok(deleted)
    }

    fn starter_named(&self, name: &ThemeName) -> Option<&Theme> {
        let name = name.as_str().to_lowercase();
        self.starter
            .iter()
            .find(|theme| theme.name.as_str().to_lowercase() == name)
    }

    fn is_starter(&self, id: &ThemeId) -> bool {
        self.starter.iter().any(|theme| &theme.id == id)
    }

    fn save(&self, store: &mut Store) -> Result<()> {
        let now_on_disk = read_if_present(&self.path)?.as_deref().map(digest_bytes);
        if now_on_disk != store.on_disk {
            bail!(
                "{} changed since the engine read it; restart the engine to load it",
                self.path.display()
            );
        }
        let bytes = serde_json::to_vec_pretty(&ThemeList {
            themes: store.imported.values().cloned().collect(),
        })?;
        crate::home::write_private(&self.path, &bytes)?;
        store.on_disk = Some(digest_bytes(&bytes));
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, Store> {
        self.store.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn load(bytes: &[u8], starter: &[Theme]) -> Result<BTreeMap<ThemeId, Theme>> {
    let file: ThemeList = serde_json::from_slice(bytes)?;
    if file.themes.len() > USER_THEMES_MAX {
        bail!(
            "it holds {} themes; an engine keeps at most {USER_THEMES_MAX}",
            file.themes.len()
        );
    }
    let mut imported = BTreeMap::new();
    for theme in file.themes {
        if starter.iter().any(|known| known.id == theme.id) {
            bail!("{} is a starter theme's id", theme.id.as_str());
        }
        if starter
            .iter()
            .any(|known| known.name.as_str().to_lowercase() == theme.name.as_str().to_lowercase())
        {
            bail!("{} is a starter theme's name", theme.name.as_str());
        }
        let id = theme.id.clone();
        if imported.insert(id.clone(), theme).is_some() {
            bail!("the id {} appears twice", id.as_str());
        }
    }
    Ok(imported)
}
