//! The Bible translations: the ones people import, kept one file each in the home's bibles
//! folder, and the passages they open as.

mod books;
mod format;
mod import;
mod reference;
mod search;
mod slides;
mod usfm;
mod xml;

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};

use anyhow::{Context, Result, bail};
use livepresenter_api::bible::{
    BibleHit, BibleHits, BibleImport, BibleImported, BibleVerse, BibleVerses,
};
use livepresenter_api::library::{
    BibleId, BibleList, BibleSummary, Number, Passage, Slide, Verses,
};

use crate::tokens::read_if_present;
use format::Text;

/// The folder in the home that holds imported translations.
pub const DIR: &str = "bibles";
pub const FILE_EXTENSION: &str = "lpb";
/// How many translations a church can import; each is about a megabyte on disk.
pub const IMPORTED_MAX: usize = 50;

#[derive(Debug)]
pub struct Bibles {
    dir: PathBuf,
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

/// Why a lookup or search found nothing to answer with.
#[derive(Debug, PartialEq, Eq, thiserror::Error)]
pub enum FindError {
    #[error("no translation is called {0}; see livepresenter bible list")]
    Bible(BibleId),
    #[error("{0} has no {1}")]
    Passage(BibleId, String),
    #[error(transparent)]
    Reference(#[from] reference::ReferenceError),
    #[error(transparent)]
    Search(#[from] search::SearchError),
}

#[derive(Debug, thiserror::Error)]
pub enum StoreError {
    #[error("the file can't be imported: {0}")]
    Rejected(String),
    #[error("a translation called {0} is already in the library; delete it first")]
    Exists(String),
    #[error(
        "the library holds {IMPORTED_MAX} translations, the most an engine keeps; delete one first"
    )]
    Full,
    #[error("no translation is called {0}; see livepresenter bible list")]
    Unknown(String),
    #[error(transparent)]
    Save(anyhow::Error),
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
            dir: dir.to_owned(),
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

    fn text(&self, id: &BibleId) -> Result<Arc<Text>, FindError> {
        self.lock()
            .get(id)
            .map(|entry| Arc::clone(&entry.text))
            .ok_or_else(|| FindError::Bible(id.clone()))
    }

    /// The verses a reference such as "John 3:16-18" names.
    ///
    /// # Errors
    /// There is no such translation, the reference can't be read, or the translation lacks the
    /// passage.
    pub fn lookup(&self, id: &BibleId, written: &str) -> Result<BibleVerses, FindError> {
        let passage = reference::parse(written)?;
        let text = self.text(id)?;
        let missing = || FindError::Passage(id.clone(), reference::write(&passage));
        let chapter = text
            .chapter(passage.book, passage.chapter.get())
            .ok_or_else(missing)?;
        let (first, last) = match passage.verses {
            Some(Verses { first, last }) => (first.get(), last.get()),
            None => (1, u16::try_from(chapter.len()).unwrap_or(u16::MAX)),
        };
        let verses: Vec<BibleVerse> = (first..=last)
            .filter_map(|n| {
                let words = chapter.get(usize::from(n).checked_sub(1)?)?;
                Some(BibleVerse {
                    verse: Number::try_from(n).ok()?,
                    text: words.to_string(),
                })
                .filter(|verse| !verse.text.is_empty())
            })
            .collect();
        if usize::from(last) > chapter.len() || verses.is_empty() {
            return Err(missing());
        }
        Ok(BibleVerses {
            bible: id.clone(),
            reference: reference::write(&passage),
            passage,
            verses,
        })
    }

    /// The verses, in canon order, that have every one of `words`.
    ///
    /// # Errors
    /// There is no such translation, or no words or too many to look for.
    pub fn search(&self, id: &BibleId, words: &str, limit: u16) -> Result<BibleHits, FindError> {
        let text = self.text(id)?;
        let (found, more) = search::search(&text, words, usize::from(limit))?;
        let hits = found
            .into_iter()
            .filter_map(|hit| {
                let verse = Number::try_from(hit.verse).ok()?;
                let passage = Passage {
                    book: hit.book,
                    chapter: Number::try_from(hit.chapter).ok()?,
                    verses: Some(Verses {
                        first: verse,
                        last: verse,
                    }),
                };
                Some(BibleHit {
                    reference: reference::write(&passage),
                    passage,
                    text: hit.text.to_owned(),
                })
            })
            .collect();
        Ok(BibleHits {
            bible: id.clone(),
            hits,
            more,
        })
    }

    /// Whether a translation called `id` could be added now, asked before reading its file.
    ///
    /// # Errors
    /// The id is taken or the library is full.
    pub fn room_for(&self, id: &BibleId) -> Result<(), StoreError> {
        let store = self.lock();
        if store.contains_key(id) {
            return Err(StoreError::Exists(id.to_string()));
        }
        if store.len() >= IMPORTED_MAX {
            return Err(StoreError::Full);
        }
        Ok(())
    }

    /// Reads a translation from a file other Bible software writes, and keeps it.
    ///
    /// # Errors
    /// The file isn't one it reads, the id is taken, the library is full, or the file can't be
    /// saved.
    pub fn import(&self, about: BibleImport, bytes: &[u8]) -> Result<BibleImported, StoreError> {
        let parsed =
            import::read(bytes).map_err(|error| StoreError::Rejected(error.to_string()))?;
        let summary = BibleSummary::from(about);
        let file = format::encode(&summary, &parsed.text)
            .map_err(|error| StoreError::Rejected(error.to_string()))?;
        // The engine reads every translation back when it starts, so one it can't read back
        // would keep it from starting.
        format::decode(&file).map_err(|error| StoreError::Rejected(error.to_string()))?;
        let imported = BibleImported {
            bible: summary.clone(),
            books: count(parsed.text.book_count()),
            verses: count(parsed.text.verse_count()),
            skipped_books: parsed.skipped_books,
        };
        let mut store = self.lock();
        if store.contains_key(&summary.id) {
            return Err(StoreError::Exists(summary.id.to_string()));
        }
        if store.len() >= IMPORTED_MAX {
            return Err(StoreError::Full);
        }
        let path = self.path(&summary.id);
        crate::home::replace_own_file(&path, None, &file).map_err(|error| {
            if path.exists() {
                StoreError::Exists(summary.id.to_string())
            } else {
                StoreError::Save(error)
            }
        })?;
        store.insert(
            summary.id.clone(),
            Entry {
                summary,
                text: Arc::new(parsed.text),
            },
        );
        Ok(imported)
    }

    /// # Errors
    /// No translation has that id, or its file can't be removed.
    pub fn delete(&self, id: &BibleId) -> Result<BibleSummary, StoreError> {
        let mut store = self.lock();
        if !store.contains_key(id) {
            return Err(StoreError::Unknown(id.to_string()));
        }
        let path = self.path(id);
        match std::fs::remove_file(&path) {
            Ok(()) => {}
            Err(error) if error.kind() == std::io::ErrorKind::NotFound => {}
            Err(error) => {
                return Err(StoreError::Save(
                    anyhow::Error::from(error).context(format!("removing {}", path.display())),
                ));
            }
        }
        store
            .remove(id)
            .map(|entry| entry.summary)
            .ok_or_else(|| StoreError::Unknown(id.to_string()))
    }

    fn path(&self, id: &BibleId) -> PathBuf {
        self.dir.join(format!("{id}.{FILE_EXTENSION}"))
    }

    fn lock(&self) -> MutexGuard<'_, BTreeMap<BibleId, Entry>> {
        self.store.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn count(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}
