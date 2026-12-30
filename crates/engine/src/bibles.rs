//! The Bible translations: the ones that come with LivePresenter, the ones people import, kept
//! one file each in the home's bibles folder, and the passages they open as.

mod books;
pub(crate) use books::name as book_name;

/// A passage written out under its English book name, such as "Romans 5:8; 6:23".
pub(crate) fn write_passage(passage: &Passage) -> String {
    reference::write(passage, book_name(passage.book))
}
mod format;
mod import;
mod reference;
mod search;
mod slides;
pub use slides::THEME;
mod usfm;
mod xml;

use std::collections::BTreeMap;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, MutexGuard, OnceLock, PoisonError};

use anyhow::{Context, Result, bail};
use livepresenter_api::bible::{
    BibleHit, BibleHits, BibleImport, BibleImported, BibleVerse, BibleVerses,
};
use livepresenter_api::library::{
    BibleId, BibleList, BibleSummary, Number, Parallel, Passage, Slide, Verses,
};

use crate::tokens::read_own_file;
use format::Text;

/// A translation's verses in each chapter of one book, by chapter number.
pub type Chapters<'a> = &'a dyn Fn(u16) -> Option<&'a [Box<str>]>;

/// The folder in the home that holds imported translations.
pub const DIR: &str = "bibles";
pub const FILE_EXTENSION: &str = "lpb";
/// How many translations a church can import; each is about a megabyte on disk.
pub const IMPORTED_MAX: usize = 50;

/// Where the translations that come with LivePresenter are, when not in the app's Resources.
pub const BUNDLED_DIR_ENV: &str = "LIVEPRESENTER_BIBLES_DIR";

/// The folder of translations that come with LivePresenter, each free to redistribute with
/// its source and licence in the `.txt` beside it: `LIVEPRESENTER_BIBLES_DIR`, else the app's
/// `Contents/Resources/bibles`. `None` when there is none, as in a development build.
pub fn bundled_dir() -> Option<PathBuf> {
    let dir = match std::env::var_os(BUNDLED_DIR_ENV) {
        Some(dir) => PathBuf::from(dir),
        None => std::env::current_exe()
            .ok()?
            .parent()?
            .parent()?
            .join("Resources")
            .join(DIR),
    };
    dir.is_dir().then_some(dir)
}

#[derive(Debug)]
pub struct Bibles {
    dir: PathBuf,
    store: Mutex<BTreeMap<BibleId, Entry>>,
}

#[derive(Debug, Clone)]
struct Entry {
    summary: BibleSummary,
    text: Arc<OnceLock<Arc<Text>>>,
    /// A bundled translation's file, opened on first use so six of them don't slow every start.
    bundled: Option<Arc<[u8]>>,
}

impl Entry {
    fn imported(summary: BibleSummary, text: Text) -> Self {
        Self {
            summary,
            text: Arc::new(OnceLock::from(Arc::new(text))),
            bundled: None,
        }
    }

    /// The words, opening a bundled file the first time; `None` only if a bundled file is
    /// broken, which the bundled-Bible loop rules out for every one shipped.
    fn text(&self) -> Option<Arc<Text>> {
        if let Some(text) = self.text.get() {
            return Some(Arc::clone(text));
        }
        let (_, text) = format::decode(self.bundled.as_deref()?)
            .inspect_err(
                |e| tracing::error!(id = %self.summary.id, "a bundled translation won't open: {e}"),
            )
            .ok()?;
        Some(Arc::clone(self.text.get_or_init(|| Arc::new(text))))
    }
}

#[derive(Debug, PartialEq, Eq)]
pub enum Missing {
    Bible(BibleId),
    Passage(BibleId),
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
    Search(#[from] crate::words::SearchError),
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
    #[error("{0} comes with LivePresenter and can't be replaced or deleted; give yours another id")]
    Bundled(String),
    #[error(transparent)]
    Save(anyhow::Error),
}

impl Bibles {
    /// Loads the translations in `bundled` and every one in `dir`, which it creates when missing.
    ///
    /// # Errors
    /// A file in either can't be read or isn't one this engine wrote, or one in `dir` has a
    /// bundled one's id.
    pub fn open(dir: &Path, bundled: Option<&Path>) -> Result<Self> {
        crate::home::create_private_dir(dir)?;
        let mut store = match bundled {
            Some(bundled) => open_bundled(bundled)?,
            None => BTreeMap::new(),
        };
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
            let bytes = read_own_file(&path, format::TRANSLATION_MAX_BYTES)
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
            if store.contains_key(&id) {
                return Err(anyhow::anyhow!(
                    "a translation that comes with LivePresenter has its id"
                ))
                .with_context(move_aside);
            }
            store.insert(id, Entry::imported(summary, text));
        }
        if imported(&store) > IMPORTED_MAX {
            bail!(
                "{} holds {} translations; an engine keeps at most {IMPORTED_MAX}",
                dir.display(),
                imported(&store)
            );
        }
        Ok(Self {
            dir: dir.to_owned(),
            store: Mutex::new(store),
        })
    }

    /// Whether the translation comes with every engine rather than having been imported.
    pub fn is_bundled(&self, id: &BibleId) -> bool {
        self.lock()
            .get(id)
            .is_some_and(|entry| entry.bundled.is_some())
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

    pub fn slides(
        &self,
        id: &BibleId,
        passage: &Passage,
        per_slide: Option<std::num::NonZeroU8>,
        theme: &livepresenter_api::theme::Theme,
        parallel: Option<&Parallel>,
    ) -> Result<Vec<Slide>, Missing> {
        let book = passage.book;
        let mut passage = passage.clone();
        let opened = |id: &BibleId, passage: &Passage| {
            let entry = self.lock().get(id).cloned();
            let text = entry
                .and_then(|entry| entry.text())
                .ok_or_else(|| Missing::Bible(id.clone()))?;
            passage
                .parts()
                .all(|part| text.chapter(book, part.chapter.get()).is_some())
                .then_some(text)
                .ok_or_else(|| Missing::Passage(id.clone()))
        };
        let first_text = opened(id, &passage)?;
        passage = first_text.widened(&passage);
        let first_book = first_text.book_name(book);
        let first = |at| first_text.chapter(book, at);
        let Some(parallel) = parallel else {
            return slides::slides(id, first_book, &passage, per_slide, theme, &first)
                .ok_or_else(|| Missing::Passage(id.clone()));
        };
        let second_text = opened(&parallel.bible, &passage)?;
        // Widening for one translation can land inside a verse the other joins.
        loop {
            let wider = first_text.widened(&second_text.widened(&passage));
            if wider == passage {
                break;
            }
            passage = wider;
        }
        let second = |at| second_text.chapter(book, at);
        slides::parallel(
            [
                (id, first_book, &first),
                (&parallel.bible, second_text.book_name(book), &second),
            ],
            &passage,
            per_slide,
            theme,
            parallel.layout,
        )
        .ok_or_else(|| Missing::Passage(parallel.bible.clone()))
    }

    fn text(&self, id: &BibleId) -> Result<Arc<Text>, FindError> {
        let entry = self.lock().get(id).cloned();
        entry
            .and_then(|entry| entry.text())
            .ok_or_else(|| FindError::Bible(id.clone()))
    }

    /// The verses a reference such as "John 3:16-18", or "Juan 3:16" in a Spanish translation,
    /// names.
    ///
    /// # Errors
    /// There is no such translation, the reference can't be read, or the translation lacks the
    /// passage.
    pub fn lookup(&self, id: &BibleId, written: &str) -> Result<BibleVerses, FindError> {
        let text = match self.text(id) {
            Ok(text) => text,
            Err(missing) => {
                // Without the translation no chapter's length is known, so any will do to read
                // the reference's shape.
                reference::parse(written, &[], |_, _| {
                    Some(livepresenter_api::library::VERSE_NUMBER_MAX)
                })?;
                return Err(missing);
            }
        };
        let passage = reference::parse(written, &text.names(), |book, at| {
            text.chapter(book, at)
                .and_then(|verses| u16::try_from(verses.len()).ok())
        })
        .map_err(|fault| match fault {
            reference::ReferenceError::Chapter(book, at) => {
                FindError::Passage(id.clone(), format!("{} {at}", text.book_name(book)))
            }
            fault => fault.into(),
        })?;
        let passage = text.widened(&passage);
        let shown = reference::write(&passage, text.book_name(passage.book));
        let missing = || FindError::Passage(id.clone(), shown.clone());
        let mut verses = Vec::new();
        for part in passage.parts() {
            let chapter = text
                .chapter(passage.book, part.chapter.get())
                .ok_or_else(missing)?;
            let (first, last) = match part.verses {
                Some(Verses { first, last }) => (first.get(), last.get()),
                None => (1, u16::try_from(chapter.len()).unwrap_or(u16::MAX)),
            };
            if usize::from(last) > chapter.len() {
                return Err(missing());
            }
            verses.extend((first..=last).filter_map(|n| {
                Some(BibleVerse {
                    chapter: part.chapter,
                    verse: Number::try_from(n).ok()?,
                    text: format::words(chapter, n)?.to_owned(),
                })
            }));
        }
        if verses.is_empty() {
            return Err(missing());
        }
        Ok(BibleVerses {
            bible: id.clone(),
            reference: shown,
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
                let passage = text.widened(&Passage {
                    book: hit.book,
                    chapter: Number::try_from(hit.chapter).ok()?,
                    verses: Some(Verses {
                        first: verse,
                        last: verse,
                    }),
                    more: Vec::new(),
                });
                Some(BibleHit {
                    reference: reference::write(&passage, text.book_name(hit.book)),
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
        vacant(&self.lock(), id)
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
        vacant(&store, &summary.id)?;
        let path = self.path(&summary.id);
        crate::home::replace_own_file(&path, None, &file).map_err(|error| {
            if path.exists() {
                StoreError::Exists(summary.id.to_string())
            } else {
                StoreError::Save(error)
            }
        })?;
        store.insert(summary.id.clone(), Entry::imported(summary, parsed.text));
        Ok(imported)
    }

    /// # Errors
    /// No translation has that id, or its file can't be removed.
    pub fn delete(&self, id: &BibleId) -> Result<BibleSummary, StoreError> {
        let mut store = self.lock();
        match store.get(id) {
            None => return Err(StoreError::Unknown(id.to_string())),
            Some(entry) if entry.bundled.is_some() => {
                return Err(StoreError::Bundled(id.to_string()));
            }
            Some(_) => {}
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

/// Reads only each file's summary; the words open on first use.
fn open_bundled(dir: &Path) -> Result<BTreeMap<BibleId, Entry>> {
    let mut store = BTreeMap::new();
    let listing = std::fs::read_dir(dir).with_context(|| format!("listing {}", dir.display()))?;
    for item in listing {
        let path = item
            .with_context(|| format!("listing {}", dir.display()))?
            .path();
        if path.extension().and_then(|e| e.to_str()) != Some(FILE_EXTENSION) {
            continue;
        }
        let broken = || {
            format!(
                "{} is a broken translation that comes with LivePresenter; reinstall LivePresenter",
                path.display()
            )
        };
        let bytes: Arc<[u8]> = std::fs::read(&path).with_context(broken)?.into();
        let summary = format::summary(&bytes).with_context(broken)?;
        if path.file_stem().and_then(|stem| stem.to_str()) != Some(summary.id.to_string().as_str())
        {
            bail!("{}", broken());
        }
        store.insert(
            summary.id.clone(),
            Entry {
                summary,
                text: Arc::default(),
                bundled: Some(bytes),
            },
        );
    }
    Ok(store)
}

fn imported(store: &BTreeMap<BibleId, Entry>) -> usize {
    store
        .values()
        .filter(|entry| entry.bundled.is_none())
        .count()
}

/// Whether a translation called `id` could be added to the store.
fn vacant(store: &BTreeMap<BibleId, Entry>, id: &BibleId) -> Result<(), StoreError> {
    match store.get(id) {
        Some(entry) if entry.bundled.is_some() => Err(StoreError::Bundled(id.to_string())),
        Some(_) => Err(StoreError::Exists(id.to_string())),
        None if imported(store) >= IMPORTED_MAX => Err(StoreError::Full),
        None => Ok(()),
    }
}

fn count(n: usize) -> u32 {
    u32::try_from(n).unwrap_or(u32::MAX)
}
