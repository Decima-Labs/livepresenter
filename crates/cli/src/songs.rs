use std::io::{Read, Write};
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::duplicates::{MergeUndo, SongMerge};
use livepresenter_api::library::{Label, MergeId, SongId};
use livepresenter_api::propresenter::{self, PRO_FILE_MAX_BYTES, ProImport};
use livepresenter_api::song_find::{SONG_HITS_DEFAULT, SongFind};
use livepresenter_api::songs::{NamedArrangement, SectionId, Song, file_fault};
use livepresenter_api::songselect::{self, SONGSELECT_MAX_BYTES, SongImport};

const SONG_FILE_MAX_BYTES: u64 = livepresenter_api::LIBRARY_BODY_MAX_BYTES as u64;

#[derive(Debug, Subcommand)]
pub enum SongAction {
    /// List the songs as JSON
    List,
    /// Print one song as JSON
    Show { id: String },
    /// Add a song from a JSON file holding one; see components.schemas.Song in `livepresenter openapi`
    Add { file: PathBuf },
    /// Replace a song with the one in a JSON file, keeping its id
    Update {
        file: PathBuf,
        /// The song as `song show` gave it before the change; refused when it has changed since
        #[arg(long)]
        was: Option<PathBuf>,
    },
    /// Delete a song
    Delete { id: String },
    /// Move the song's chords on the stage screen by -11 to 11 semitones from how they're written;
    /// 0 shows them as written
    Transpose {
        id: String,
        #[arg(allow_negative_numbers = true)]
        steps: i8,
    },
    /// Give a song a named arrangement, its groups by section id in the order they're sung and
    /// repeating as often as they're sung, such as `song arrangement harbour Sunday verse-1
    /// chorus verse-2 chorus`; it replaces one of that name. With --remove it takes it away
    Arrangement {
        id: String,
        name: String,
        groups: Vec<String>,
        #[arg(long, conflicts_with = "groups")]
        remove: bool,
    },
    /// Print, as JSON, the songs whose words, title, author or CCLI number have every one of some
    /// words, each with the first slide that has them
    Find {
        /// Up to 8 words, in any order and case; each matches words starting with it
        #[arg(required = true)]
        words: Vec<String>,
        /// How many songs to print, 1 to 200
        #[arg(long, default_value_t = SONG_HITS_DEFAULT)]
        limit: u16,
    },
    /// Print, as JSON, the songs that look like copies of each other, grouped by CCLI number or
    /// by title and words, the one to keep first
    Duplicates,
    /// Fold copies into the song kept, moving every playlist item over; prints the kept song and
    /// the id `song merge-undo` takes
    Merge {
        keep: String,
        #[arg(required = true)]
        merge: Vec<String>,
    },
    /// Take back a merge: the kept song as it was, the merged songs and their playlist items back
    MergeUndo { undo: String },
    /// Add a song from a CCLI lyrics .txt or .usr file, as CCLI gives them to download, a `ChordPro`
    /// song or an `OpenLyrics` .xml song
    Import {
        file: PathBuf,
        /// The id to keep it under; made from its title when left out
        #[arg(long)]
        id: Option<String>,
        /// Print the song it would add and store nothing
        #[arg(long)]
        preview: bool,
    },
    /// Add a song from a ProPresenter 7 .pro file: its words, groups and arrangement
    ImportPro {
        file: PathBuf,
        /// The id to keep it under; made from its title when left out
        #[arg(long)]
        id: Option<String>,
    },
}

pub fn run(action: SongAction, client: &Client) -> Result<String> {
    Ok(match action {
        SongAction::List => serde_json::to_string(&client.songs()?)?,
        SongAction::Show { id } => serde_json::to_string(&client.song(&SongId::try_from(id)?)?)?,
        SongAction::Add { file } => serde_json::to_string(&client.song_add(&read_song(&file)?)?)?,
        SongAction::Update { file, was } => {
            let was = was.map(|was| read_song(&was)).transpose()?;
            serde_json::to_string(&client.song_update(&read_song(&file)?, was.as_ref())?)?
        }
        SongAction::Delete { id } => {
            serde_json::to_string(&client.song_delete(&SongId::try_from(id)?)?)?
        }
        SongAction::Transpose { id, steps } => {
            let was = client.song(&SongId::try_from(id)?)?;
            let mut song = was.clone();
            song.transpose = steps;
            serde_json::to_string(&client.song_update(&song, Some(&was))?)?
        }
        SongAction::Arrangement {
            id,
            name,
            groups,
            remove,
        } => serde_json::to_string(&arrange(client, id, name, groups, remove)?)?,
        SongAction::Find { words, limit } => {
            serde_json::to_string(&client.song_find(&SongFind {
                words: Label::try_from(words.join(" "))?,
                limit: Some(limit),
            })?)?
        }
        SongAction::Duplicates => serde_json::to_string(&client.song_duplicates()?)?,
        SongAction::Merge { keep, merge } => serde_json::to_string(
            &client.song_merge(&SongMerge {
                keep: SongId::try_from(keep)?,
                merge: merge
                    .into_iter()
                    .map(SongId::try_from)
                    .collect::<Result<_, _>>()?,
            })?,
        )?,
        SongAction::MergeUndo { undo } => {
            serde_json::to_string(&client.song_merge_undo(&MergeUndo {
                undo: MergeId::try_from(undo)?,
            })?)?
        }
        SongAction::Import { file, id, preview } => {
            let import = SongImport {
                file: read_songselect(&file)?,
                id: id.map(SongId::try_from).transpose()?,
                preview,
            };
            serde_json::to_string(&client.song_import(&import)?)?
        }
        SongAction::ImportPro { file, id } => {
            let about = ProImport {
                id: id.map(SongId::try_from).transpose()?,
                title: None,
            };
            let bytes = read_pro(&file)?;
            let song = client.song_import_pro(&about, &bytes)?;
            if let Ok(read) = propresenter::read(&bytes, None) {
                for line in read.left_out {
                    let shown: String = line
                        .chars()
                        .map(|c| match c {
                            '\'' | '"' => c.to_string(),
                            c => c.escape_debug().to_string(),
                        })
                        .collect();
                    let _ = writeln!(std::io::stderr().lock(), "left out: {shown}");
                }
            }
            serde_json::to_string(&song)?
        }
    })
}

/// Gives the song a named arrangement in place of one of that name in any case, or takes it away.
fn arrange(
    client: &Client,
    id: String,
    name: String,
    groups: Vec<String>,
    remove: bool,
) -> Result<Song> {
    let was = client.song(&SongId::try_from(id)?)?;
    let mut song = was.clone();
    let name = Label::try_from(name)?;
    let wanted = name.as_str().to_lowercase();
    let at = song
        .arrangements
        .iter()
        .position(|named| named.name.as_str().to_lowercase() == wanted);
    if remove {
        let at =
            at.with_context(|| format!("{} has no arrangement named {}", song.id, name.as_str()))?;
        song.arrangements.remove(at);
        return Ok(client.song_update(&song, Some(&was))?);
    }
    if groups.is_empty() {
        bail!("name the groups it sings, in order, or pass --remove to take it away");
    }
    let order = groups
        .into_iter()
        .map(|group| {
            let id = SectionId::try_from(group.clone())?;
            if !song.sections.iter().any(|s| s.id == id) {
                let have: Vec<&str> = song.sections.iter().map(|s| s.id.as_str()).collect();
                bail!(
                    "{} has no group {group}; its groups are {}",
                    song.id,
                    have.join(", ")
                );
            }
            Ok(id)
        })
        .collect::<Result<Vec<_>>>()?;
    let named = NamedArrangement { name, order };
    match at.and_then(|at| song.arrangements.get_mut(at)) {
        Some(old) => *old = named,
        None => song.arrangements.push(named),
    }
    Ok(client.song_update(&song, Some(&was))?)
}

/// A path as an error shows it, with control and bidi characters escaped so a file's name
/// can't rewrite the terminal.
fn shown(path: &Path) -> String {
    path.display().to_string().escape_debug().to_string()
}

/// Opens a regular file without blocking, so a FIFO swapped in after a check can't hang us.
fn open_regular(path: &Path) -> Result<std::fs::File> {
    let fd = rustix::fs::open(
        path,
        rustix::fs::OFlags::RDONLY | rustix::fs::OFlags::NONBLOCK | rustix::fs::OFlags::CLOEXEC,
        rustix::fs::Mode::empty(),
    )
    .with_context(|| format!("opening {}", shown(path)))?;
    let file = std::fs::File::from(fd);
    if !file.metadata()?.is_file() {
        bail!("{} isn't a file", shown(path));
    }
    Ok(file)
}

fn read_song(path: &Path) -> Result<Song> {
    let file = open_regular(path)?;
    let mut bytes = Vec::new();
    file.take(SONG_FILE_MAX_BYTES + 1)
        .read_to_end(&mut bytes)
        .with_context(|| format!("reading {}", shown(path)))?;
    if bytes.len() as u64 > SONG_FILE_MAX_BYTES {
        bail!(
            "{} is larger than a song file can be ({SONG_FILE_MAX_BYTES} bytes)",
            shown(path)
        );
    }
    serde_json::from_slice(&bytes).map_err(|error| {
        anyhow::anyhow!(
            "{} isn't a song: {}, at line {} column {}; `livepresenter song show <id>` prints one to start from",
            shown(path),
            file_fault(&error),
            error.line(),
            error.column()
        )
    })
}

fn read_pro(path: &Path) -> Result<Vec<u8>> {
    let file = open_regular(path)?;
    let mut bytes = Vec::new();
    file.take(PRO_FILE_MAX_BYTES as u64 + 1)
        .read_to_end(&mut bytes)
        .with_context(|| format!("reading {}", shown(path)))?;
    if bytes.len() > PRO_FILE_MAX_BYTES {
        bail!(
            "{} is larger than a ProPresenter file can be ({PRO_FILE_MAX_BYTES} bytes)",
            shown(path)
        );
    }
    Ok(bytes)
}

fn read_songselect(path: &Path) -> Result<String> {
    let file = open_regular(path)?;
    let mut bytes = Vec::new();
    file.take(SONGSELECT_MAX_BYTES as u64 + 1)
        .read_to_end(&mut bytes)
        .with_context(|| format!("reading {}", shown(path)))?;
    songselect::decode(&bytes).with_context(|| format!("{} can't be imported", shown(path)))
}
