//! A folder of pictures sent to the engine as one presentation: its pictures, in the order Finder
//! lists them, packed on the fly into an uncompressed zip the engine reads as one page per
//! picture. Nothing is written to disk and each file is read once, as it's sent.

use std::fs::File;
use std::io::{self, Read};
use std::path::{Path, PathBuf};

use crate::library::MEDIA_PAGES_MAX;

/// The kinds of picture a folder's files may be, by extension.
pub const PICTURE_EXTENSIONS: [&str; 9] = [
    "png", "jpg", "jpeg", "heic", "heif", "webp", "bmp", "tif", "tiff",
];
/// The engine reads a zip of at most this many bytes.
pub const PACKED_MAX_BYTES: u64 = 512 << 20;

#[derive(Debug, thiserror::Error)]
pub enum FolderError {
    #[error("the folder couldn't be read: {0}")]
    Unreadable(#[from] io::Error),
    #[error("the folder has no pictures (PNG, JPEG, HEIC, WebP, BMP or TIFF)")]
    Empty,
    #[error("the folder has more than {MEDIA_PAGES_MAX} pictures")]
    TooMany,
    #[error("the folder's pictures come to more than {} MB", PACKED_MAX_BYTES >> 20)]
    TooLarge,
}

/// What a folder holds for a presentation.
#[derive(Debug)]
pub struct Found {
    /// Its pictures, not its subfolders' or hidden files, sorted as Finder sorts names, so 2.jpg
    /// comes before 10.jpg.
    pub pictures: Vec<PathBuf>,
    /// How many other files it holds, which stay out.
    pub left_out: usize,
}

/// The pictures in `folder`, and how many files beside them aren't one.
///
/// # Errors
/// The folder can't be read, or holds no pictures, too many or too many bytes of them.
pub fn pictures(folder: &Path) -> Result<Found, FolderError> {
    let mut found = Vec::new();
    let mut left_out = 0;
    let mut total: u64 = 0;
    for entry in std::fs::read_dir(folder)? {
        let entry = entry?;
        let name = entry.file_name().to_string_lossy().into_owned();
        let meta = std::fs::metadata(entry.path())?;
        if name.starts_with('.') || !meta.is_file() {
            continue;
        }
        let picture = name.rsplit_once('.').is_some_and(|(_, ext)| {
            PICTURE_EXTENSIONS.contains(&ext.to_ascii_lowercase().as_str())
        });
        if !picture {
            left_out += 1;
            continue;
        }
        total = total.saturating_add(meta.len());
        found.push((name, entry.path()));
    }
    if found.is_empty() {
        return Err(FolderError::Empty);
    }
    if u32::try_from(found.len()).map_or(true, |count| count > MEDIA_PAGES_MAX) {
        return Err(FolderError::TooMany);
    }
    // Each picture adds its headers and descriptor, well under 200 bytes.
    if total.saturating_add(200 * found.len() as u64) > PACKED_MAX_BYTES {
        return Err(FolderError::TooLarge);
    }
    found.sort_by(|(a, _), (b, _)| natural(a, b));
    Ok(Found {
        pictures: found.into_iter().map(|(_, path)| path).collect(),
        left_out,
    })
}

/// Names compared as Finder does: runs of digits by their value, the rest without case.
fn natural(a: &str, b: &str) -> std::cmp::Ordering {
    let (mut a, mut b) = (a.chars().peekable(), b.chars().peekable());
    loop {
        match (a.peek().copied(), b.peek().copied()) {
            (None, None) => return std::cmp::Ordering::Equal,
            (None, Some(_)) => return std::cmp::Ordering::Less,
            (Some(_), None) => return std::cmp::Ordering::Greater,
            (Some(x), Some(y)) if x.is_ascii_digit() && y.is_ascii_digit() => {
                let digits = |chars: &mut std::iter::Peekable<std::str::Chars<'_>>| {
                    let mut run = String::new();
                    while let Some(c) = chars.next_if(char::is_ascii_digit) {
                        run.push(c);
                    }
                    run.trim_start_matches('0').to_owned()
                };
                let (x, y) = (digits(&mut a), digits(&mut b));
                let order = x.len().cmp(&y.len()).then_with(|| x.cmp(&y));
                if order.is_ne() {
                    return order;
                }
            }
            (Some(x), Some(y)) => {
                let order = x.to_lowercase().cmp(y.to_lowercase());
                if order.is_ne() {
                    return order;
                }
                a.next();
                b.next();
            }
        }
    }
}

struct Record {
    name: Vec<u8>,
    crc: u32,
    size: u32,
    offset: u32,
}

struct Current {
    file: File,
    hasher: crc32fast::Hasher,
    size: u64,
    name: Vec<u8>,
    offset: u32,
}

/// The pictures as a zip, read once from start to end, as a request body is.
#[allow(missing_debug_implementations)]
pub struct Packed {
    files: std::iter::Enumerate<std::vec::IntoIter<PathBuf>>,
    buffer: Vec<u8>,
    at: usize,
    current: Option<Current>,
    records: Vec<Record>,
    offset: u64,
    finished: bool,
}

/// Packs `pictures`, as [`pictures`] lists them; each file is opened as its turn comes.
#[must_use]
pub fn pack(pictures: Vec<PathBuf>) -> Packed {
    Packed {
        files: pictures.into_iter().enumerate(),
        buffer: Vec::new(),
        at: 0,
        current: None,
        records: Vec::new(),
        offset: 0,
        finished: false,
    }
}

/// Bit 3: the sizes and CRC follow the data, since they're only known once it's read.
const FLAGS: u16 = 0x0808;
/// 1 January 1980, the earliest date a zip holds; the engine doesn't read it.
const DATE: u16 = 0x0021;

fn too_large() -> io::Error {
    io::Error::other(FolderError::TooLarge.to_string())
}

impl Packed {
    fn emit(&mut self, bytes: Vec<u8>) -> io::Result<()> {
        self.offset += bytes.len() as u64;
        if self.offset > PACKED_MAX_BYTES {
            return Err(too_large());
        }
        self.buffer = bytes;
        self.at = 0;
        Ok(())
    }

    fn offset(&self) -> io::Result<u32> {
        u32::try_from(self.offset).map_err(|_| too_large())
    }

    fn directory(&self) -> io::Result<Vec<u8>> {
        let mut out = Vec::new();
        for record in &self.records {
            out.extend_from_slice(b"PK\x01\x02");
            for half in [20, 20, FLAGS, 0, 0, DATE] {
                out.extend_from_slice(&u16::to_le_bytes(half));
            }
            for word in [record.crc, record.size, record.size] {
                out.extend_from_slice(&word.to_le_bytes());
            }
            let name_len = u16::try_from(record.name.len()).map_err(io::Error::other)?;
            for half in [name_len, 0, 0, 0, 0] {
                out.extend_from_slice(&half.to_le_bytes());
            }
            out.extend_from_slice(&0_u32.to_le_bytes());
            out.extend_from_slice(&record.offset.to_le_bytes());
            out.extend_from_slice(&record.name);
        }
        let count = u16::try_from(self.records.len()).map_err(io::Error::other)?;
        let dir_len = u32::try_from(out.len()).map_err(io::Error::other)?;
        out.extend_from_slice(b"PK\x05\x06");
        for half in [0, 0, count, count] {
            out.extend_from_slice(&u16::to_le_bytes(half));
        }
        out.extend_from_slice(&dir_len.to_le_bytes());
        out.extend_from_slice(&self.offset()?.to_le_bytes());
        out.extend_from_slice(&0_u16.to_le_bytes());
        Ok(out)
    }
}

impl Read for Packed {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        loop {
            if let Some(mut rest) = self.buffer.get(self.at..).filter(|rest| !rest.is_empty()) {
                let n = rest.read(buf)?;
                self.at += n;
                return Ok(n);
            }
            if let Some(current) = &mut self.current {
                let n = current.file.read(buf)?;
                if n > 0 {
                    current.hasher.update(buf.get(..n).unwrap_or_default());
                    current.size += n as u64;
                    self.offset += n as u64;
                    if self.offset > PACKED_MAX_BYTES {
                        return Err(too_large());
                    }
                    return Ok(n);
                }
                let Some(done) = self.current.take() else {
                    continue;
                };
                let size = u32::try_from(done.size).map_err(|_| too_large())?;
                let crc = done.hasher.finalize();
                let mut descriptor = b"PK\x07\x08".to_vec();
                for word in [crc, size, size] {
                    descriptor.extend_from_slice(&word.to_le_bytes());
                }
                self.records.push(Record {
                    name: done.name,
                    crc,
                    size,
                    offset: done.offset,
                });
                self.emit(descriptor)?;
                continue;
            }
            if let Some((number, path)) = self.files.next() {
                let file = File::open(&path)?;
                let ext = path
                    .extension()
                    .map_or_default(|ext| ext.to_string_lossy().to_ascii_lowercase());
                // The number keeps Finder's order; the file's own name after it titles its page.
                let stem = path
                    .file_stem()
                    .map_or_default(|stem| stem.to_string_lossy().into_owned());
                let name = format!("{:04} {stem}.{ext}", number + 1).into_bytes();
                let mut header = b"PK\x03\x04".to_vec();
                for half in [20, FLAGS, 0, 0, DATE] {
                    header.extend_from_slice(&u16::to_le_bytes(half));
                }
                header.extend_from_slice(&[0; 12]);
                let name_len = u16::try_from(name.len()).map_err(io::Error::other)?;
                header.extend_from_slice(&name_len.to_le_bytes());
                header.extend_from_slice(&0_u16.to_le_bytes());
                header.extend_from_slice(&name);
                let offset = self.offset()?;
                self.current = Some(Current {
                    file,
                    hasher: crc32fast::Hasher::new(),
                    size: 0,
                    name,
                    offset,
                });
                self.emit(header)?;
                continue;
            }
            if self.finished {
                return Ok(0);
            }
            self.finished = true;
            let directory = self.directory()?;
            self.buffer = directory;
            self.at = 0;
        }
    }
}
