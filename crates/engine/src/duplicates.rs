//! Finding songs that look like copies of each other.

use std::collections::{HashMap, HashSet};

use livepresenter_api::duplicates::{DuplicateGroup, DuplicateSong, DuplicateWhy, SongDuplicates};
use livepresenter_api::library::{Cue, Playlist, SongId};
use livepresenter_api::songs::Song;

/// Words alike enough, in percent, for two songs with matching titles to be one song.
const ALIKE_ENOUGH: u8 = 50;
/// Songs sharing one title compared pair by pair; a bigger pile is compared only this far, so a
/// library of thousands of "Untitled" songs can't stall the engine.
const PILE_MAX: usize = 200;
const COPY_WORDS: [&str; 6] = ["copy", "new", "old", "duplicate", "dup", "imported"];

type Pairs = HashSet<(String, String)>;

struct Seen<'a> {
    song: &'a Song,
    title: String,
    pairs: Pairs,
    cued: u32,
}

pub fn groups(songs: &[Song], playlists: &[Playlist]) -> SongDuplicates {
    let mut cued: HashMap<&SongId, u32> = HashMap::new();
    for item in playlists.iter().flat_map(|playlist| &playlist.items) {
        if let Cue::Song { song, .. } = item {
            *cued.entry(song).or_default() += 1;
        }
    }
    let seen: Vec<Seen<'_>> = songs
        .iter()
        .map(|song| Seen {
            song,
            title: title_key(song.title.as_str()),
            pairs: word_pairs(song),
            cued: cued.get(&song.id).copied().unwrap_or(0),
        })
        .collect();

    let mut joined = Joined::default();
    let mut by_ccli: HashMap<u32, usize> = HashMap::new();
    let mut by_title: HashMap<&str, Vec<(usize, &Seen<'_>)>> = HashMap::new();
    for (at, song) in seen.iter().enumerate() {
        if let Some(ccli) = song.song.ccli {
            joined.join(*by_ccli.entry(ccli).or_insert(at), at);
        }
        if !song.title.is_empty() {
            by_title
                .entry(song.title.as_str())
                .or_default()
                .push((at, song));
        }
    }
    for pile in by_title.values() {
        for (n, &(a, one)) in pile.iter().take(PILE_MAX).enumerate() {
            for &(b, other) in pile.iter().take(PILE_MAX).skip(n + 1) {
                let clash =
                    matches!((one.song.ccli, other.song.ccli), (Some(x), Some(y)) if x != y);
                if !clash && alike(&one.pairs, &other.pairs) >= ALIKE_ENOUGH {
                    joined.join(a, b);
                }
            }
        }
    }

    let mut gathered: HashMap<usize, Vec<&Seen<'_>>> = HashMap::new();
    for (at, song) in seen.iter().enumerate() {
        gathered.entry(joined.root(at)).or_default().push(song);
    }
    let mut groups: Vec<DuplicateGroup> = gathered
        .into_values()
        .filter(|members| members.len() > 1)
        .filter_map(group)
        .collect();
    groups.sort_by_cached_key(|group| {
        group
            .songs
            .first()
            .map(|first| (first.title.as_str().to_lowercase(), first.song.clone()))
    });
    SongDuplicates { groups }
}

fn group(mut members: Vec<&Seen<'_>>) -> Option<DuplicateGroup> {
    members.sort_by_cached_key(|seen| {
        (
            std::cmp::Reverse(seen.cued),
            std::cmp::Reverse(seen.song.arrangements.len()),
            std::cmp::Reverse(seen.song.sections.len()),
            seen.song.title.as_str().chars().count(),
            seen.song.id.clone(),
        )
    });
    let keeper = *members.first()?;
    let mut songs: Vec<DuplicateSong> = members
        .iter()
        .map(|seen| DuplicateSong {
            song: seen.song.id.clone(),
            title: seen.song.title.clone(),
            ccli: seen.song.ccli,
            cued: seen.cued,
            alike: alike(&keeper.pairs, &seen.pairs),
        })
        .collect();
    if let Some((_, others)) = songs.split_first_mut() {
        others.sort_by(|a, b| {
            b.alike
                .cmp(&a.alike)
                .then_with(|| a.title.as_str().cmp(b.title.as_str()))
        });
    }
    let one_ccli = keeper.song.ccli.is_some()
        && members
            .iter()
            .all(|seen| seen.song.ccli == keeper.song.ccli);
    Some(DuplicateGroup {
        why: if one_ccli {
            DuplicateWhy::Ccli
        } else {
            DuplicateWhy::TitleAndWords
        },
        songs,
    })
}

/// A title as copies share it: lower case, without bracketed parts, a " - " tail, punctuation or
/// a trailing "copy", "copy 2" or "new".
fn title_key(title: &str) -> String {
    let mut kept = String::new();
    let mut depth = 0u32;
    for c in title.to_lowercase().chars() {
        match c {
            '(' | '[' | '{' => depth += 1,
            ')' | ']' | '}' => depth = depth.saturating_sub(1),
            c if depth == 0 => kept.push(c),
            _ => {}
        }
    }
    let head = [" - ", " \u{2013} ", " \u{2014} "]
        .iter()
        .fold(kept.as_str(), |head, dash| {
            head.split(dash).next().unwrap_or(head)
        });
    let mut words: Vec<&str> = head
        .split(|c: char| !c.is_alphanumeric())
        .filter(|word| !word.is_empty())
        .collect();
    loop {
        let cut = match words.as_slice() {
            [_, .., before, last]
                if last.chars().all(|c| c.is_ascii_digit()) && COPY_WORDS.contains(before) =>
            {
                2
            }
            [_, .., last] if COPY_WORDS.contains(last) => 1,
            _ => break,
        };
        words.truncate(words.len().saturating_sub(cut));
    }
    words.join(" ")
}

/// Each pair of words in a row across the song's sections, in lower case without punctuation; a
/// one-word song gives its word paired with itself.
fn word_pairs(song: &Song) -> Pairs {
    let words: Vec<String> = song
        .sections
        .iter()
        .flat_map(|section| section.text.as_str().split(|c: char| !c.is_alphanumeric()))
        .filter(|word| !word.is_empty())
        .map(str::to_lowercase)
        .collect();
    if let [only] = words.as_slice() {
        return HashSet::from([(only.clone(), only.clone())]);
    }
    words
        .windows(2)
        .filter_map(|pair| match pair {
            [one, next] => Some((one.clone(), next.clone())),
            _ => None,
        })
        .collect()
}

fn alike(one: &Pairs, other: &Pairs) -> u8 {
    let either = one.union(other).count();
    if either == 0 {
        return 100;
    }
    let both = one.intersection(other).count();
    u8::try_from(both * 100 / either).unwrap_or(100)
}

/// Which songs have been joined into one group, as a disjoint-set forest; a song never joined is
/// its own root.
#[derive(Default)]
struct Joined(HashMap<usize, usize>);

impl Joined {
    fn root(&mut self, at: usize) -> usize {
        let mut root = at;
        while let Some(&up) = self.0.get(&root) {
            root = up;
        }
        let mut step = at;
        while step != root {
            match self.0.insert(step, root) {
                Some(up) => step = up,
                None => break,
            }
        }
        root
    }

    fn join(&mut self, a: usize, b: usize) {
        let (a, b) = (self.root(a), self.root(b));
        if a != b {
            self.0.insert(b, a);
        }
    }
}
