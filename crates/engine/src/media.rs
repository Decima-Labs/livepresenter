//! Videos, images and presentations, kept in the home: the media file lists them and the media
//! folder holds each one's files under its id: a page PNG per still, and a video's own bytes
//! beside its first frame.

use std::collections::BTreeMap;
use std::fs;
use std::io::ErrorKind;
use std::path::{Path, PathBuf};
use std::sync::{Mutex, MutexGuard, PoisonError};

use anyhow::{Context, Result, bail};
use livepresenter_api::home::{MEDIA_DIR, MEDIA_FILE};
use livepresenter_api::library::{
    Label, MEDIA_ITEMS_MAX, MediaId, MediaKind, MediaList, MediaSummary, Slide,
};
use serde::{Deserialize, Serialize};

use crate::home::{parse_own_file, replace_own_file};
use crate::tokens::{digest_bytes, read_if_present};

#[derive(Debug)]
pub struct Media {
    index: PathBuf,
    dir: PathBuf,
    store: Mutex<Store>,
}

#[derive(Debug, Clone)]
struct Store {
    items: BTreeMap<MediaId, Item>,
    on_disk: Option<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Item {
    id: MediaId,
    name: Label,
    kind: MediaKind,
    pages: u32,
    width: u32,
    height: u32,
}

#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct IndexFile {
    media: Vec<Item>,
}

#[derive(Debug, thiserror::Error)]
pub enum DeleteError {
    #[error("nothing in the media library is called {0}; see livepresenter media list")]
    Unknown(String),
    #[error(transparent)]
    Save(anyhow::Error),
}

impl Media {
    /// # Errors
    /// The media file can't be read, isn't one this engine wrote, or names an item whose folder
    /// is gone.
    pub fn open(home: &Path) -> Result<Self> {
        let index = home.join(MEDIA_FILE);
        let dir = home.join(MEDIA_DIR);
        let move_aside = || {
            format!(
                "{} isn't a valid media file; move it and the {} folder aside to start with an empty media library",
                index.display(),
                dir.display()
            )
        };
        create_private_dir(&dir)?;
        let on_disk = read_if_present(&index).with_context(move_aside)?;
        let items = match &on_disk {
            Some(bytes) => load(bytes, &dir).with_context(move_aside)?,
            None => BTreeMap::new(),
        };
        Ok(Self {
            index,
            dir,
            store: Mutex::new(Store {
                items,
                on_disk: on_disk.as_deref().map(digest_bytes),
            }),
        })
    }

    pub fn list(&self) -> MediaList {
        MediaList {
            media: self.lock().items.values().map(summary).collect(),
        }
    }

    /// The item's slides, or None when the library has no such item.
    pub fn slides(&self, id: &MediaId) -> Option<Vec<Slide>> {
        let store = self.lock();
        let item = store.items.get(id)?;
        Some(match item.kind {
            MediaKind::Video => vec![Slide::Video { media: id.clone() }],
            MediaKind::Image | MediaKind::Presentation => (0..item.pages)
                .map(|page| Slide::Page {
                    media: id.clone(),
                    page,
                })
                .collect(),
        })
    }

    pub fn delete(&self, id: &MediaId) -> Result<MediaSummary, DeleteError> {
        let mut store = self.lock();
        let mut next = store.clone();
        let Some(deleted) = next.items.remove(id) else {
            return Err(DeleteError::Unknown(id.to_string()));
        };
        self.save(&mut next).map_err(DeleteError::Save)?;
        *store = next;
        remove_dir(&self.folder(id));
        Ok(summary(&deleted))
    }

    fn folder(&self, id: &MediaId) -> PathBuf {
        self.dir.join(id.to_string())
    }

    fn save(&self, store: &mut Store) -> Result<()> {
        let bytes = serde_json::to_vec_pretty(&IndexFile {
            media: store.items.values().cloned().collect(),
        })?;
        store.on_disk = Some(replace_own_file(
            &self.index,
            store.on_disk.as_deref(),
            &bytes,
        )?);
        Ok(())
    }

    fn lock(&self) -> MutexGuard<'_, Store> {
        self.store.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn load(bytes: &[u8], dir: &Path) -> Result<BTreeMap<MediaId, Item>> {
    let file: IndexFile = parse_own_file(bytes)?;
    if file.media.len() > MEDIA_ITEMS_MAX {
        bail!(
            "it holds {} items; an engine keeps at most {MEDIA_ITEMS_MAX}",
            file.media.len()
        );
    }
    let mut items = BTreeMap::new();
    for item in file.media {
        let id = item.id.clone();
        if item.pages == 0 || (item.kind != MediaKind::Presentation && item.pages != 1) {
            bail!("{id} has the wrong number of pages");
        }
        if !dir.join(id.to_string()).is_dir() {
            bail!("{id}'s folder is missing");
        }
        if items.insert(id.clone(), item).is_some() {
            bail!("the id {id} appears twice");
        }
    }
    Ok(items)
}

fn summary(item: &Item) -> MediaSummary {
    MediaSummary {
        id: item.id.clone(),
        name: item.name.clone(),
        kind: item.kind,
    }
}

fn create_private_dir(dir: &Path) -> Result<()> {
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    std::os::unix::fs::DirBuilderExt::mode(&mut builder, 0o700);
    match builder.create(dir) {
        Ok(()) => Ok(()),
        Err(error) if error.kind() == ErrorKind::AlreadyExists && dir.is_dir() => Ok(()),
        Err(error) => Err(error).with_context(|| format!("creating {}", dir.display())),
    }
}

fn remove_dir(dir: &Path) {
    match fs::remove_dir_all(dir) {
        Err(error) if error.kind() != ErrorKind::NotFound => {
            tracing::warn!(dir = %dir.display(), %error, "couldn't remove a media folder");
        }
        _ => {}
    }
}
