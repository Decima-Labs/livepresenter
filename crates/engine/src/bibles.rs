//! The Bible translations: the ones people import, kept one file each in the home's bibles
//! folder, and the passages they open as.

mod books;
mod format;
mod slides;

use std::collections::BTreeMap;
use std::path::Path;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use anyhow::{Context, Result, bail};
use livepresenter_api::library::{BibleId, BibleList, BibleSummary, Passage, Slide};

use crate::tokens::read_if_present;
use format::Text;

/// The folder in the home that holds imported translations.
pub const DIR: &str = "bibles";
pub const FILE_EXTENSION: &str = "lpb";
/// How many translations a church can import; each is about a megabyte on disk.
pub const IMPORTED_MAX: usize = 50;

#[derive(Debug)]
pub struct Bibles {
    store: Mutex<BTreeMap<BibleId, Entry>>,
}

#[derive(Debug, Clone)]
struct Entry {
    summary: BibleSummary,
    text: Arc<Text>,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Missing {
    Bible,
    Passage,
}

impl Bibles {
    /// Loads every translation in `dir`, which it creates when missing.
    ///
    /// # Errors
    /// A file there can't be read or isn't one this engine wrote.
    pub fn open(dir: &Path) -> Result<Self> {
        crate::home::create_private_dir(dir)?;
        let mut store = BTreeMap::new();
        let listing =
            std::fs::read_dir(dir).with_context(|| format!("listing {}", dir.display()))?;
        for item in listing {
            let path = item
                .with_context(|| format!("listing {}", dir.display()))?
                .path();
            if path.extension().and_then(|e| e.to_str()) != Some(FILE_EXTENSION) {
                continue;
            }
            let move_aside = || {
                format!(
                    "{} isn't a Bible file this engine wrote; move it out of {} to start without it",
                    path.display(),
                    dir.display()
                )
            };
            let id = path
                .file_stem()
                .and_then(|stem| stem.to_str())
                .and_then(|stem| BibleId::try_from(stem.to_owned()).ok())
                .with_context(move_aside)?;
            let bytes = read_if_present(&path)
                .with_context(move_aside)?
                .with_context(move_aside)?;
            let (summary, text) = format::decode(&bytes)
                .map_err(anyhow::Error::from)
                .with_context(move_aside)?;
            if summary.id != id {
                return Err(anyhow::anyhow!(
                    "the translation inside is named for another file"
                ))
                .with_context(move_aside);
            }
            store.insert(
                id,
                Entry {
                    summary,
                    text: Arc::new(text),
                },
            );
        }
        if store.len() > IMPORTED_MAX {
            bail!(
                "{} holds {} translations; an engine keeps at most {IMPORTED_MAX}",
                dir.display(),
                store.len()
            );
        }
        Ok(Self {
            store: Mutex::new(store),
        })
    }

    pub fn list(&self) -> BibleList {
        BibleList {
            bibles: self
                .lock()
                .values()
                .map(|entry| entry.summary.clone())
                .collect(),
        }
    }

    pub fn slides(&self, id: &BibleId, passage: &Passage) -> Result<Vec<Slide>, Missing> {
        let entry = self.lock().get(id).cloned().ok_or(Missing::Bible)?;
        let verses = entry
            .text
            .chapter(passage.book, passage.chapter.get())
            .ok_or(Missing::Passage)?;
        slides::slides(id, passage, verses).ok_or(Missing::Passage)
    }

    fn lock(&self) -> MutexGuard<'_, BTreeMap<BibleId, Entry>> {
        self.store.lock().unwrap_or_else(PoisonError::into_inner)
    }
}
