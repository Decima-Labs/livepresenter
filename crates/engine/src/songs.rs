//! The song library, the playlists and the CCLI usage log, each kept in its own file in the home.

use std::collections::BTreeSet;
use std::fmt;
use std::path::Path;
use std::sync::{Arc, Mutex, OnceLock, PoisonError};

use anyhow::Result;
use livepresenter_api::layouts::Items;
use livepresenter_api::library::{
    Cue, Label, MacroId, MediaId, Playlist, PlaylistId, PlaylistList, PlaylistPlace, Slide, SongId,
    SongList,
};
use livepresenter_api::playlists::{
    PLAYLIST_ITEMS_MAX, PLAYLISTS_MAX, PlaylistAdd, PlaylistFolder, PlaylistMove, PlaylistReplace,
    PlaylistTheme,
};
use livepresenter_api::screens::{NoteText, Transition};
use livepresenter_api::settings::LicenceNumber;
use livepresenter_api::song_find::{SongHit, SongHits};
use livepresenter_api::songs::{SONGS_MAX, Section, SectionId, Song, transposed};
use livepresenter_api::theme::{CopyrightOn, Theme};
use livepresenter_api::usage::{Day, SongUse, USAGE_MAX, UsageList};
use livepresenter_api::{SlideText, ThemeId, home};

use crate::places::{Followed, Places};
use crate::planning_center::PlanningCenter;
use crate::shelf::{Shelf, Shelved, StoreError, digest_of};
use crate::words::Wanted;

const LYRICS_THEME: &str = "lyrics";

/// Each slide's words, chords, translation, theme, own boxes, transition, whether it's off, the
/// section it is in, its note and its macro, in the order the song is sung, leaving out any a slide can't
/// hold, so a found slide's number is the one the song opens at.
type Shown<'a> = (
    SlideText,
    Option<&'a str>,
    Option<&'a str>,
    Option<&'a ThemeId>,
    Option<&'a Items>,
    Option<Transition>,
    bool,
    &'a SectionId,
    Option<&'a NoteText>,
    Option<&'a MacroId>,
);

fn shown<'a>(song: &'a Song, arrangement: Option<&Label>) -> impl Iterator<Item = Shown<'a>> {
    song.sung_in(arrangement)
        .flat_map(|section| {
            section
                .chorded_slides()
                .into_iter()
                .zip(section.translated_slides())
                .enumerate()
                .map(|(at, slide)| {
                    (
                        slide,
                        section.theme.as_ref(),
                        section.look(at),
                        section.slide_transition(at),
                        section.is_off(at),
                        &section.id,
                        section.note(at),
                        section.slide_macro(at),
                    )
                })
        })
        .filter_map(
            |(((words, chords), translation), theme, items, transition, off, id, note, fired)| {
                Some((
                    SlideText::try_from(words.to_owned()).ok()?,
                    chords,
                    translation,
                    theme,
                    items,
                    transition,
                    off,
                    id,
                    note,
                    fired,
                ))
            },
        )
}

#[derive(Debug, Clone)]
struct IndexedSong {
    id: SongId,
    title: Label,
    ccli: Option<u32>,
    named: String,
    slides: Vec<IndexedSlide>,
}

#[derive(Debug, Clone)]
struct IndexedSlide {
    at: u32,
    words: String,
    translation: Option<String>,
}

impl IndexedSong {
    fn of(song: &Song) -> Self {
        let named = packed(&crate::words::folded(&format!(
            "{} {} {}",
            song.title.as_str(),
            song.ccli.map_or_default(|ccli| ccli.to_string()),
            song.author.as_ref().map_or("", |author| author.as_str()),
        )));
        let mut slides = Vec::new();
        let mut seen = BTreeSet::new();
        let mut at = 0u32;
        let mut visit = |section: &Section| {
            let first = seen.insert(section.id.clone());
            for (text, translation) in section.slides().zip(section.translated_slides()) {
                if first {
                    slides.push(IndexedSlide {
                        at,
                        words: packed(&crate::words::folded(text)),
                        translation: translation.map(|part| packed(&crate::words::folded(part))),
                    });
                }
                at = at.saturating_add(1);
            }
        };
        if song.arrangement.is_empty() {
            for section in &song.sections {
                visit(section);
            }
        } else {
            for id in &song.arrangement {
                if let Some(section) = song.sections.iter().find(|section| &section.id == id) {
                    visit(section);
                }
            }
        }
        slides.shrink_to_fit();
        Self {
            id: song.id.clone(),
            title: song.title.clone(),
            ccli: song.ccli,
            named,
            slides,
        }
    }

    fn named_has(&self, wanted: &Wanted) -> bool {
        words_have(&self.named, wanted)
    }

    fn slide_with(&self, wanted: &Wanted) -> Option<(u32, bool)> {
        self.slides.iter().find_map(|slide| {
            if words_have(&slide.words, wanted) {
                return Some((slide.at, false));
            }
            slide
                .translation
                .as_ref()
                .filter(|words| words_have(words, wanted))
                .map(|_| (slide.at, true))
        })
    }

    fn slide_text(song: &Song, at: u32, translated: bool) -> Option<String> {
        song.sung_in(None)
            .flat_map(|section| section.slides().zip(section.translated_slides()))
            .nth(at as usize)
            .and_then(|(text, translation)| {
                if translated {
                    translation.map(str::to_owned)
                } else {
                    Some(text.to_owned())
                }
            })
    }
}

struct Found {
    named: bool,
    title: String,
    at: usize,
    slide: Option<(u32, bool)>,
}

fn matching(indexed: &[Arc<IndexedSong>], wanted: &Wanted) -> Vec<Found> {
    let workers = std::thread::available_parallelism()
        .map_or(1, std::num::NonZeroUsize::get)
        .min(4);
    if workers <= 1 || indexed.len() < 256 {
        return matching_range(indexed, 0, wanted);
    }
    let chunk = indexed.len().div_ceil(workers);
    std::thread::scope(|scope| {
        let mut joins = Vec::new();
        for (i, slice) in indexed.chunks(chunk).enumerate() {
            let base = i.saturating_mul(chunk);
            joins.push(scope.spawn(move || matching_range(slice, base, wanted)));
        }
        joins
            .into_iter()
            .flat_map(|join| join.join().unwrap_or_default())
            .collect()
    })
}

fn matching_range(indexed: &[Arc<IndexedSong>], base: usize, wanted: &Wanted) -> Vec<Found> {
    indexed
        .iter()
        .enumerate()
        .filter_map(|(at, song)| {
            let named = song.named_has(wanted);
            let slide = song.slide_with(wanted);
            (named || slide.is_some()).then(|| Found {
                named,
                title: song.title.as_str().to_lowercase(),
                at: base.saturating_add(at),
                slide,
            })
        })
        .collect()
}

fn packed(words: &[String]) -> String {
    let mut words = words.to_vec();
    words.sort();
    words.dedup();
    let mut packed = words.join(" ");
    packed.shrink_to_fit();
    packed
}

fn words_have(have: &str, wanted: &Wanted) -> bool {
    wanted.words().iter().all(|want| {
        let unspaced = want.starts_with(crate::words::unspaced_letter);
        have.split(' ')
            .any(|word| word.starts_with(want) || unspaced && word.contains(want))
    })
}

/// The line CCLI licensing asks for: "Title · Author · © Holder · CCLI Song # · CCLI Licence #",
/// leaving out what the song or the church doesn't have.
fn copyright_line(song: &Song, licence: Option<LicenceNumber>) -> Option<SlideText> {
    let holder = song.copyright.as_ref().map(|holder| {
        let holder = holder.as_str();
        if holder.starts_with('©') {
            holder.to_owned()
        } else {
            format!("© {holder}")
        }
    });
    let parts: Vec<String> = [
        Some(song.title.as_str().to_owned()),
        song.author
            .as_ref()
            .map(|author| author.as_str().to_owned()),
        holder,
        song.ccli.map(|ccli| format!("CCLI Song # {ccli}")),
        licence.map(|licence| format!("CCLI Licence # {}", licence.get())),
    ]
    .into_iter()
    .flatten()
    .collect();
    SlideText::try_from(parts.join(" · ")).ok()
}

#[derive(Debug)]
pub struct Songs {
    lyrics: ThemeId,
    library: Shelf<Song>,
    playlists: Shelf<Playlist>,
    pub(crate) places: Places,
    usage: Shelf<SongUse>,
    pub(crate) merges: Shelf<crate::merge::MergeRecord>,
    /// Told of each change to a playlist, so one linked to a plan stays in step with it.
    pub(crate) planning_center: OnceLock<Arc<PlanningCenter>>,
    search: Mutex<(u64, Arc<Vec<Arc<IndexedSong>>>)>,
}

impl Shelved for Song {
    type Id = SongId;
    const NOUN: &'static str = "song";
    const KEY: &'static str = "songs";
    const MAX: usize = SONGS_MAX;

    fn id(&self) -> SongId {
        self.id.clone()
    }
}

impl Shelved for Playlist {
    type Id = PlaylistId;
    const NOUN: &'static str = "playlist";
    const KEY: &'static str = "playlists";
    const MAX: usize = PLAYLISTS_MAX;

    fn id(&self) -> PlaylistId {
        self.id.clone()
    }

    fn fault(&self) -> Option<String> {
        (self.items.len() > PLAYLIST_ITEMS_MAX)
            .then(|| format!("a playlist holds at most {PLAYLIST_ITEMS_MAX} items"))
    }
}

/// A song on a day: the log keeps one use of each, so cueing a song again that day adds nothing.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub struct UseKey(Day, SongId);

impl fmt::Display for UseKey {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "{} on {}", self.1, self.0)
    }
}

impl Shelved for SongUse {
    type Id = UseKey;
    const NOUN: &'static str = "logged song";
    const KEY: &'static str = "uses";
    const MAX: usize = USAGE_MAX;

    fn id(&self) -> UseKey {
        UseKey(self.day.clone(), self.song.clone())
    }

    fn fault(&self) -> Option<String> {
        SongUse::fault(self)
    }
}

impl Songs {
    /// # Errors
    /// The songs, playlists or usage file can't be read, or isn't one this engine wrote.
    pub fn open(home: &Path) -> Result<Self> {
        Ok(Self {
            lyrics: ThemeId::try_from(LYRICS_THEME.to_owned())?,
            library: Shelf::open(home.join(home::SONGS_FILE))?,
            playlists: Shelf::open(home.join(home::PLAYLISTS_FILE))?,
            places: Places::default(),
            usage: Shelf::open(home.join(home::USAGE_FILE))?,
            merges: Shelf::open(home.join(home::SONG_MERGES_FILE))?,
            planning_center: OnceLock::new(),
            search: Mutex::new((0, Arc::new(Vec::new()))),
        })
    }

    pub fn list(&self) -> SongList {
        SongList {
            songs: self.library.all().iter().map(Song::summary).collect(),
        }
    }

    /// The section the song's slide `at`, counting from 0 in the order it is sung, is in.
    pub fn section_at(
        &self,
        id: &SongId,
        arrangement: Option<&Label>,
        at: u32,
    ) -> Option<SectionId> {
        let song = self.find(id)?;
        shown(&song, arrangement)
            .nth(at as usize)
            .map(|(.., section, _, _)| section.clone())
    }

    /// Each slide's place, section and words in the order the song is sung, for matching what is
    /// heard to a slide or group, passing over those switched off but the one that is `up`; None
    /// when the library has no such song, or the singer is never to move its slides.
    pub fn slide_words(
        &self,
        id: &SongId,
        arrangement: Option<&Label>,
        up: Option<u32>,
    ) -> Option<Vec<(u32, SectionId, String)>> {
        let song = self.find(id).filter(|song| !song.unfollowed)?;
        Some(
            shown(&song, arrangement)
                .zip(0u32..)
                .filter(|((.., off, _, _, _), at)| !off || up == Some(*at))
                .map(|((text, .., section, _, _), at)| {
                    (at, section.clone(), text.as_str().to_owned())
                })
                .collect(),
        )
    }

    /// The name of each slide's section, as the operator's groups are called, in the order the
    /// song is sung.
    pub fn sung_sections(&self, id: &SongId, arrangement: Option<&Label>) -> Vec<String> {
        self.find(id).map_or_else(Vec::new, |song| {
            shown(&song, arrangement)
                .map(|(.., section, _, _)| {
                    let mut name = section.as_str().replace('-', " ");
                    if let Some(first) = name.get_mut(..1) {
                        first.make_ascii_uppercase();
                    }
                    name
                })
                .collect()
        })
    }

    /// The macro the song's slide `at`, counting from 0 in the order it is sung, runs as it goes live.
    pub fn macro_at(&self, id: &SongId, arrangement: Option<&Label>, at: u32) -> Option<MacroId> {
        let song = self.find(id)?;
        shown(&song, arrangement)
            .nth(at as usize)
            .and_then(|(.., fired)| fired.cloned())
    }

    /// Each slide's words, as [`crate::words::folded`] gives them, and whether it is switched off,
    /// in the order the song is sung; None when the library has no such song, or the singer is never
    /// to move its slides.
    pub fn sung_words(
        &self,
        id: &SongId,
        arrangement: Option<&Label>,
    ) -> Option<Vec<(Vec<String>, bool)>> {
        let song = self.find(id).filter(|song| !song.unfollowed)?;
        Some(
            shown(&song, arrangement)
                .map(|(text, .., off, _, _, _)| (crate::words::folded(text.as_str()), off))
                .collect(),
        )
    }

    /// How many slides the song has in the order it is sung.
    pub fn slide_count(&self, id: &SongId, arrangement: Option<&Label>) -> usize {
        self.find(id)
            .map_or(0, |song| shown(&song, arrangement).count())
    }

    pub fn find(&self, id: &SongId) -> Option<Song> {
        self.library.find(id)
    }

    pub fn add(&self, song: Song) -> Result<Song, StoreError> {
        let (song, generation) = self.library.add_counted(song)?;
        self.patch_search(&song.id, generation);
        Ok(song)
    }

    /// Replaces the song, refusing when `was` is given and what the library holds is neither that
    /// nor already `song`, so a change made meanwhile is never lost.
    pub fn update(&self, song: Song, was: Option<&str>) -> Result<Song, StoreError> {
        let id = song.id.clone();
        let (song, generation) = self.library.change_counted(&id, |held| {
            if was.is_some_and(|was| digest_of(held) != was) && *held != song {
                return Err(StoreError::Exists(format!(
                    "{} was changed since it was read; read it again and make the change to that",
                    song.id
                )));
            }
            *held = song;
            Ok(())
        })?;
        self.patch_search(&id, generation);
        Ok(song)
    }

    pub fn delete(&self, id: &SongId) -> Result<Song, StoreError> {
        let (song, generation) = self.library.delete_counted(id)?;
        self.patch_search(id, generation);
        Ok(song)
    }

    /// The song's slides in the order it is sung, or None when the library has no such song.
    /// The cue's theme goes before the song's own, then the church's, then the starter lyrics
    /// theme, passing over any `find` no longer has. The copyright line goes on the slides the
    /// theme puts it on, the first or last being of those switched on if any are, and names the
    /// church's `licence` when it has one.
    pub fn slides(
        &self,
        id: &SongId,
        (theme, background, arrangement): (Option<&ThemeId>, Option<&MediaId>, Option<&Label>),
        church: Option<&ThemeId>,
        find: impl Fn(&ThemeId) -> Option<Theme>,
        licence: Option<LicenceNumber>,
    ) -> Option<Vec<Slide>> {
        let song = self.find(id)?;
        let theme = [theme, song.theme.as_ref(), church]
            .into_iter()
            .flatten()
            .find(|theme| find(theme).is_some())
            .unwrap_or(&self.lyrics);
        let background = background.or(song.background.as_ref()).cloned();
        let line = copyright_line(&song, licence);
        let lit = shown(&song, arrangement).map(|(.., off, _, _, _)| !off);
        let lit: Vec<bool> = lit.collect();
        let first = lit.iter().position(|lit| *lit).unwrap_or(0);
        let last = lit.iter().rposition(|lit| *lit);
        let last = last.unwrap_or(lit.len().saturating_sub(1));
        Some(
            shown(&song, arrangement)
                .enumerate()
                .map(
                    |(at, (text, chords, translation, own, items, transition, _, _, note, _))| {
                        let theme = own.filter(|own| find(own).is_some()).unwrap_or(theme);
                        let on = find(theme).and_then(|theme| theme.copyright);
                        Slide::Text {
                            text,
                            theme: theme.clone(),
                            background: background.clone(),
                            chords: chords.and_then(|chords| {
                                SlideText::try_from(transposed(chords, song.transpose)).ok()
                            }),
                            beside: None,
                            items: items.cloned(),
                            transition,
                            notes: note.cloned(),
                            translation: translation.and_then(|translation| {
                                SlideText::try_from(translation.to_owned()).ok()
                            }),
                            copyright: match on {
                                Some(CopyrightOn::Every) => line.clone(),
                                Some(CopyrightOn::First) if at == first => line.clone(),
                                Some(CopyrightOn::Last) if at == last => line.clone(),
                                _ => None,
                            },
                        }
                    },
                )
                .collect(),
        )
    }

    /// The places of the song's switched-off slides, in the order it is sung; none when the
    /// library has no such song.
    pub fn switched_off(&self, id: &SongId, arrangement: Option<&Label>) -> Vec<u32> {
        self.find(id).map_or_else(Vec::new, |song| {
            shown(&song, arrangement)
                .zip(0u32..)
                .filter_map(|((.., off, _, _, _), at)| off.then_some(at))
                .collect()
        })
    }

    /// The first `limit` songs whose title, author and CCLI number, or one of whose slides in
    /// either language, have every wanted word, and whether more do.
    pub fn find_words(&self, wanted: &Wanted, limit: usize) -> SongHits {
        let indexed = self.indexed();
        let mut found = matching(&indexed, wanted);
        found.sort_by(|a, b| {
            (!a.named, &a.title, indexed.get(a.at).map(|song| &song.id)).cmp(&(
                !b.named,
                &b.title,
                indexed.get(b.at).map(|song| &song.id),
            ))
        });
        let mut hits = Vec::new();
        for found in found {
            let Some(song) = indexed.get(found.at) else {
                continue;
            };
            let Some(held) = self.find(&song.id) else {
                continue;
            };
            let (slide, words) = match found.slide {
                Some((at, translated)) => (
                    Some(at),
                    IndexedSong::slide_text(&held, at, translated),
                ),
                None => (None, None),
            };
            hits.push(SongHit {
                song: song.id.clone(),
                title: song.title.clone(),
                ccli: song.ccli,
                slide,
                words,
            });
            if hits.len() > limit {
                break;
            }
        }
        let more = hits.len() > limit;
        hits.truncate(limit);
        SongHits { hits, more }
    }

    pub(crate) fn warm_search(&self) {
        let _ = self.indexed();
    }

    fn patch_search(&self, id: &SongId, generation: u64) {
        let mut cache = self.search.lock().unwrap_or_else(PoisonError::into_inner);
        if cache.0 == 0
            || cache.0.saturating_add(1) != generation
            || self.library.generation() != generation
        {
            return;
        }
        let songs = Arc::make_mut(&mut cache.1);
        match self.library.find(id) {
            Some(song) => {
                let indexed = IndexedSong::of(&song);
                if let Some(slot) = songs.iter_mut().find(|held| held.id == *id) {
                    *slot = Arc::new(indexed);
                } else {
                    songs.push(Arc::new(indexed));
                }
            }
            None => songs.retain(|held| held.id != *id),
        }
        if self.library.generation() != generation {
            return;
        }
        cache.0 = generation;
    }

    fn indexed(&self) -> Arc<Vec<Arc<IndexedSong>>> {
        let mut cache = self.search.lock().unwrap_or_else(PoisonError::into_inner);
        loop {
            let generation = self.library.generation();
            if cache.0 == generation {
                return Arc::clone(&cache.1);
            }
            let songs = self.library.all();
            if self.library.generation() != generation {
                continue;
            }
            let built = songs
                .iter()
                .map(|song| Arc::new(IndexedSong::of(song)))
                .collect::<Vec<_>>();
            if self.library.generation() != generation {
                continue;
            }
            *cache = (generation, Arc::new(built));
            return Arc::clone(&cache.1);
        }
    }

    /// The shelves a shared library syncs; the usage log stays with the Mac that showed the songs.
    pub fn duplicates(&self) -> livepresenter_api::duplicates::SongDuplicates {
        crate::duplicates::groups(&self.library.all(), &self.playlists.all())
    }

    pub fn synced(&self) -> (&Shelf<Song>, &Shelf<Playlist>) {
        (&self.library, &self.playlists)
    }

    /// The files a backup holds: the songs, the playlists and the usage log.
    pub fn kept(&self) -> [&dyn crate::backups::Kept; 3] {
        [&self.library, &self.playlists, &self.usage]
    }

    pub fn usage(&self) -> UsageList {
        UsageList {
            uses: self.usage.all(),
        }
    }

    /// Logs the song as shown live today, with its details as they are now. A song already
    /// logged today is left alone, and a log that can't take it never stops the song showing.
    pub fn log_use(&self, id: &SongId) {
        let Some(song) = self.find(id) else { return };
        let Ok(day) = Day::try_from(jiff::ZonedDateTime::now().date().to_string()) else {
            tracing::warn!("the clock's date can't be written as a day; the song wasn't logged");
            return;
        };
        let entry = SongUse {
            day,
            song: song.id,
            title: song.title,
            ccli: song.ccli,
            author: song.author,
            copyright: song.copyright,
        };
        if self.usage.find(&entry.id()).is_some() {
            return;
        }
        if let Err(error) = self.usage.add(entry) {
            tracing::warn!(song = %id, %error, "the CCLI usage log couldn't take a song shown live");
        }
    }

    pub fn playlists(&self) -> PlaylistList {
        PlaylistList {
            playlists: self.playlists.all(),
        }
    }

    pub fn playlist(&self, id: &PlaylistId) -> Option<Playlist> {
        self.playlists.find(id)
    }

    pub fn playlist_create(&self, playlist: Playlist) -> Result<Playlist, StoreError> {
        self.playlists.add(playlist)
    }

    /// Changes the playlist in place; `change` refusing leaves it as it was.
    pub fn playlist_change(
        &self,
        id: &PlaylistId,
        change: impl FnOnce(&mut Playlist) -> Result<(), StoreError>,
    ) -> Result<Playlist, StoreError> {
        let playlist = self.playlists.change(id, change)?;
        self.places.find(&playlist, |_| false);
        if let Some(planning_center) = self.planning_center.get() {
            planning_center.follow(id, || self.playlist(id));
        }
        Ok(playlist)
    }

    /// Follows the item that went up from the place through what changes in its playlist.
    pub fn went_up(&self, from: &PlaylistPlace, cue: &Cue) {
        if let Some(playlist) = self.playlist(&from.playlist) {
            self.places.follow(from, cue, playlist.items, false);
        }
    }

    /// Follows the item picked at the place, apart from those that went up.
    pub fn picked(&self, at: &PlaylistPlace, cue: &Cue) {
        if let Some(playlist) = self.playlist(&at.playlist) {
            self.places.follow(at, cue, playlist.items, true);
        }
    }

    /// Where the item last picked stands now, as one there if it isn't followed any more.
    pub fn picked_now(&self, at: PlaylistPlace, cue: &Cue) -> Option<PlaylistPlace> {
        let playlist = self.playlist(&at.playlist)?;
        self.places
            .find(&playlist, |place| place.picked)
            .or_else(|| self.place_of(at, cue))
    }

    /// Where the item that went up from the place as such a cue stands now.
    pub fn place_now(
        &self,
        from: &PlaylistPlace,
        went_up: impl Fn(&Cue) -> bool,
    ) -> Option<PlaylistPlace> {
        let playlist = self.playlist(&from.playlist)?;
        self.places.find(&playlist, |place| {
            !place.picked && place.from == *from && went_up(&place.cue)
        })
    }

    /// The place a cue goes up from: the one named when its item is there, else where it is found.
    pub fn place_of(&self, named: PlaylistPlace, cue: &Cue) -> Option<PlaylistPlace> {
        let playlist = self.playlist(&named.playlist)?;
        let mut items = playlist.items.iter();
        let there = items.clone().nth(usize::try_from(named.at).ok()?);
        let followed = |place: &Followed| place.at == Some(named.at) && place.cue.same_item(cue);
        if there.is_some_and(|item| item.same_item(cue))
            || self.places.find(&playlist, followed).is_some()
        {
            return Some(named);
        }
        let at = u32::try_from(items.position(|item| item.same_item(cue))?).ok()?;
        Some(PlaylistPlace { at, ..named })
    }

    pub fn playlist_delete(&self, id: &PlaylistId) -> Result<Playlist, StoreError> {
        self.playlists.delete(id)
    }

    /// Puts a cue in the running order at `at`, or at the end.
    pub fn playlist_add(&self, id: &PlaylistId, add: PlaylistAdd) -> Result<Playlist, StoreError> {
        self.playlist_change(id, |playlist| {
            let at = add.at.map_or(playlist.items.len(), |at| at as usize);
            if at > playlist.items.len() {
                return Err(no_item(playlist, at));
            }
            playlist.items.insert(at, add.cue);
            Ok(())
        })
    }

    /// Puts a cue in place of the one at `at`, which must still be the one `to.was` names.
    pub fn playlist_replace(
        &self,
        id: &PlaylistId,
        at: u32,
        to: PlaylistReplace,
    ) -> Result<Playlist, StoreError> {
        self.playlist_change(id, |playlist| {
            *item(playlist, at as usize, to.was.as_ref())? = to.cue;
            Ok(())
        })
    }

    pub fn playlist_remove(
        &self,
        id: &PlaylistId,
        at: u32,
        was: Option<&Cue>,
    ) -> Result<Playlist, StoreError> {
        self.playlist_change(id, |playlist| {
            let at = at as usize;
            item(playlist, at, was)?;
            playlist.items.remove(at);
            Ok(())
        })
    }

    pub fn playlist_theme(
        &self,
        id: &PlaylistId,
        to: &PlaylistTheme,
    ) -> Result<Playlist, StoreError> {
        self.playlist_change(id, |playlist| {
            for cue in &mut playlist.items {
                if let Cue::Song { theme, .. } | Cue::Scripture { theme, .. } = cue {
                    theme.clone_from(&to.theme);
                }
            }
            Ok(())
        })
    }

    pub fn playlist_rename(&self, id: &PlaylistId, name: Label) -> Result<Playlist, StoreError> {
        self.playlists.change(id, |playlist| {
            playlist.name = name;
            Ok(())
        })
    }

    pub fn playlist_file(
        &self,
        id: &PlaylistId,
        to: PlaylistFolder,
    ) -> Result<Playlist, StoreError> {
        self.playlists.change(id, |playlist| {
            playlist.folder = to.folder;
            Ok(())
        })
    }

    /// Moves one cue to another place in the running order, shifting the ones between.
    pub fn playlist_move(
        &self,
        id: &PlaylistId,
        step: &PlaylistMove,
    ) -> Result<Playlist, StoreError> {
        self.playlist_change(id, |playlist| {
            let (from, to) = (step.from as usize, step.to as usize);
            item(playlist, from, step.was.as_ref())?;
            item(playlist, to, None)?;
            let cue = playlist.items.remove(from);
            playlist.items.insert(to, cue);
            Ok(())
        })
    }
}

/// The item at `at`, refused when it isn't the one the caller last saw there.
fn item<'a>(
    playlist: &'a mut Playlist,
    at: usize,
    was: Option<&Cue>,
) -> Result<&'a mut Cue, StoreError> {
    if let (Some(now), Some(was)) = (playlist.items.get(at), was)
        && now != was
    {
        return Err(StoreError::Invalid(format!(
            "{} changed since you opened it: another item is at place {at}, so nothing was done; try again",
            playlist.name.as_str()
        )));
    }
    let none = no_item(playlist, at);
    playlist.items.get_mut(at).ok_or(none)
}

fn no_item(playlist: &Playlist, at: usize) -> StoreError {
    StoreError::Invalid(format!(
        "{} has no place {at}; its items count from 0 and it holds {}",
        playlist.id,
        playlist.items.len()
    ))
}
