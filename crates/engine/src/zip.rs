//! Zip files read without trusting them: the whole directory is checked before any byte is
//! inflated, so parts that overlap (a zip bomb), names that point outside the file, encryption,
//! and parts larger than the caller allows are refused, and every part is checked against its
//! size and CRC as it's inflated.

use std::collections::{BTreeMap, HashSet};
use std::fs::File;
use std::os::unix::fs::FileExt;
use std::path::Path;

use anyhow::{Context, Result, anyhow, ensure};

/// The largest zip file read.
pub const FILE_MAX_BYTES: u64 = 512 << 20;
const ENTRIES_MAX: usize = 10_000;
/// All the parts one zip inflates together.
const INFLATE_MAX_BYTES: u64 = 512 << 20;

/// Whether `file` starts like a zip.
pub fn is_zip(file: &Path) -> bool {
    let mut magic = [0_u8; 4];
    File::open(file).is_ok_and(|f| f.read_exact_at(&mut magic, 0).is_ok())
        && magic == *b"PK\x03\x04"
}

/// A zip file's directory, checked whole before any part is read. Parts are named without regard
/// to case, as Office's are.
pub struct Zip {
    file: File,
    /// By lower-case name.
    entries: BTreeMap<String, Entry>,
    inflated: u64,
}

struct Entry {
    /// The name as the zip spells it, where the map's key is lower-cased.
    name: String,
    deflated: bool,
    crc: u32,
    stored: u64,
    size: u64,
    data: u64,
}

impl Zip {
    pub fn open(path: &Path) -> Result<Self> {
        let not_zip = || anyhow!("it isn't a zip file LivePresenter reads");
        let file = File::open(path).context("opening the file")?;
        let len = file.metadata()?.len();
        ensure!(
            len <= FILE_MAX_BYTES,
            "it's larger than {} MB",
            FILE_MAX_BYTES >> 20
        );
        let tail_len = len.min(22 + 0xFFFF);
        let mut tail = vec![0; usize::try_from(tail_len)?];
        file.read_exact_at(&mut tail, len - tail_len)?;
        let end = (0..=tail.len().checked_sub(22).ok_or_else(not_zip)?)
            .rev()
            .find(|&i| {
                tail.get(i..)
                    .is_some_and(|rest| rest.starts_with(b"PK\x05\x06"))
            })
            .ok_or_else(not_zip)?;
        let end_at = len - tail_len + u64::try_from(end)?;
        let eocd = tail.get(end..).ok_or_else(not_zip)?;
        let (count, dir_len, dir_at) = (le16(eocd, 10), le32(eocd, 12), le32(eocd, 16));
        ensure!(
            le16(eocd, 4) == 0 && le16(eocd, 6) == 0 && le16(eocd, 8) == count,
            "it's split across several files"
        );
        ensure!(
            count != 0xFFFF && dir_at != 0xFFFF_FFFF && dir_len != 0xFFFF_FFFF,
            "it uses zip extensions LivePresenter doesn't read"
        );
        ensure!(
            usize::from(count) <= ENTRIES_MAX,
            "it holds more than {ENTRIES_MAX} files"
        );
        let (dir_at, dir_len) = (u64::from(dir_at), u64::from(dir_len));
        ensure!(dir_at + dir_len <= end_at, not_zip());
        let mut dir = vec![0; usize::try_from(dir_len)?];
        file.read_exact_at(&mut dir, dir_at)?;
        let mut entries = BTreeMap::new();
        let mut names = HashSet::new();
        let mut spans = Vec::new();
        let mut at = 0;
        for _ in 0..count {
            let header = dir.get(at..at + 46).ok_or_else(not_zip)?;
            ensure!(header.starts_with(b"PK\x01\x02"), not_zip());
            let (flags, method) = (le16(header, 8), le16(header, 10));
            let (stored, size) = (u64::from(le32(header, 20)), u64::from(le32(header, 24)));
            let name_len = usize::from(le16(header, 28));
            let skip = usize::from(le16(header, 30)) + usize::from(le16(header, 32));
            let local = u64::from(le32(header, 42));
            let name = dir.get(at + 46..at + 46 + name_len).ok_or_else(not_zip)?;
            at += 46 + name_len + skip;
            ensure!(flags & 0x41 == 0, "it's encrypted");
            ensure!(
                method == 0 && stored == size || method == 8,
                "it's compressed in a way LivePresenter doesn't read"
            );
            let name = std::str::from_utf8(name).map_err(|_| not_zip())?;
            ensure!(
                safe_name(name),
                "it holds a file whose name points outside it"
            );
            ensure!(
                names.insert(name.to_lowercase()),
                "it holds two files with the same name"
            );
            let data = data_at(&file, local, name_len).map_err(|_| not_zip())?;
            ensure!(data + stored <= dir_at, not_zip());
            spans.push((local, data + stored));
            if name.ends_with('/') {
                continue;
            }
            let crc = le32(header, 16);
            let deflated = method == 8;
            entries.insert(
                name.to_lowercase(),
                Entry {
                    name: name.to_owned(),
                    deflated,
                    crc,
                    stored,
                    size,
                    data,
                },
            );
        }
        spans.sort_unstable();
        ensure!(
            spans
                .windows(2)
                .all(|pair| matches!(pair, [before, after] if before.1 <= after.0)),
            "its files overlap, as a zip bomb's do"
        );
        Ok(Self {
            file,
            entries,
            inflated: 0,
        })
    }

    /// Every file's name as the zip spells it, in lower-cased name order.
    pub fn names(&self) -> impl Iterator<Item = &str> {
        self.entries.values().map(|entry| entry.name.as_str())
    }

    pub fn contains(&self, name: &str) -> bool {
        self.entries.contains_key(&name.to_lowercase())
    }

    /// A part's bytes, refused if it inflates to more than `most`.
    pub fn read(&mut self, name: &str, most: u64) -> Result<Vec<u8>> {
        let entry = self
            .entries
            .get(&name.to_lowercase())
            .ok_or_else(|| anyhow!("a part it links to is missing"))?;
        ensure!(
            entry.size <= most,
            "a part of it is larger than {} MB",
            most >> 20
        );
        // Deflate never grows data by more than a few bytes per block, so a part far larger
        // packed than unpacked is padding, read in full each time it's asked for.
        ensure!(
            entry.stored <= entry.size + entry.size / 64 + 1024,
            "a part of it is padded with junk"
        );
        self.inflated = self.inflated.saturating_add(entry.size.max(entry.stored));
        ensure!(
            self.inflated <= INFLATE_MAX_BYTES,
            "it unpacks to more than {} MB",
            INFLATE_MAX_BYTES >> 20
        );
        let mut raw = vec![0; usize::try_from(entry.stored)?];
        self.file.read_exact_at(&mut raw, entry.data)?;
        let size = usize::try_from(entry.size)?;
        let bytes = if entry.deflated {
            miniz_oxide::inflate::decompress_to_vec_with_limit(&raw, size)
                .map_err(|_| anyhow!("a part of it unpacks to more than it says"))?
        } else {
            raw
        };
        ensure!(
            bytes.len() == size && crc32fast::hash(&bytes) == entry.crc,
            "a part of it is damaged"
        );
        Ok(bytes)
    }

    /// A UTF-8 part without its byte order mark, refused if it inflates to more than `most`.
    pub fn text(&mut self, name: &str, most: u64) -> Result<String> {
        let bytes = self.read(name, most)?;
        let mut text =
            String::from_utf8(bytes).map_err(|_| anyhow!("a part of it isn't UTF-8 text"))?;
        if text.starts_with('\u{feff}') {
            text.drain(..'\u{feff}'.len_utf8());
        }
        Ok(text)
    }
}

/// Where a part's bytes start, after its local header, which must agree with the directory.
fn data_at(file: &File, local: u64, name_len: usize) -> Result<u64> {
    let mut head = [0_u8; 30];
    file.read_exact_at(&mut head, local)?;
    ensure!(head.starts_with(b"PK\x03\x04") && usize::from(le16(&head, 26)) == name_len);
    Ok(local + 30 + u64::from(le16(&head, 26)) + u64::from(le16(&head, 28)))
}

/// Whether a zip entry's name stays inside the file wherever it's unpacked.
pub(crate) fn safe_name(name: &str) -> bool {
    !name.is_empty()
        && !name.starts_with('/')
        && !name.contains(['\\', '\0', ':'])
        && name
            .split('/')
            .all(|segment| segment != ".." && segment != ".")
}

/// The little-endian number at `at`; every caller has checked the record is long enough.
fn le16(bytes: &[u8], at: usize) -> u16 {
    bytes
        .get(at..at + 2)
        .and_then(|b| b.try_into().ok())
        .map_or(0, u16::from_le_bytes)
}

fn le32(bytes: &[u8], at: usize) -> u32 {
    bytes
        .get(at..at + 4)
        .and_then(|b| b.try_into().ok())
        .map_or(0, u32::from_le_bytes)
}
