//! Reads the library `ProPresenter` keeps in Application Support now that it no longer saves
//! `.pro` files: a `SQLite` workspace whose rows are Loro documents carrying the `.pro` format's
//! field names. Each presentation is written back out as the `.pro` bytes it would have saved,
//! so the file reader brings it over exactly as it would a file, and each playlist comes out as
//! a playlist file reads. Only a copy of the database is ever opened, since `SQLite` writes
//! beside any database it opens, and `ProPresenter`'s files must stay as they were.

use std::collections::HashSet;
use std::path::{Component, Path, PathBuf};

use loro::{LoroDoc, LoroValue};
use rusqlite::{Connection, OpenFlags, OptionalExtension};

use super::design::rgb;
use super::playlists::{ProItem, ProPlaylist, decoded, is_media};
use crate::playlists::{PLAYLIST_ITEMS_MAX, PLAYLISTS_MAX};

const DATABASE: &str = "workspace-v1.sqlite3";
/// The largest presentation in a real library of three hundred is 1.5 MB.
const SNAPSHOT_MAX_BYTES: usize = 32 << 20;
const WORKSPACES_MAX: usize = 100;
/// Deeper than any playlist folder or media cue nests.
const DEPTH_MAX: usize = 16;
const URLS_MAX: usize = 64;
const COPY_TRIES: usize = 3;
/// `URL.LocalRelativePath.Root`: the workspace folder, the disk and the home folder.
const ROOT_SHOW: i64 = 10;
const ROOT_BOOT_VOLUME: i64 = 1;
const ROOT_HOME: i64 = 2;

const NOT_HERE: &str = "ProPresenter lists it but hasn't got its slides on this Mac. Open it in \
                        ProPresenter so it downloads, then import again";
const TOO_BIG: &str = "it's over 32 MB, more than any song needs";
const NESTED: &str = "its playlist folders are nested more than 16 deep";
const TOO_MANY: &str = "it holds too many playlists, or a playlist holds too many items";
const BUSY: &str = "ProPresenter kept saving while its library was copied. Quit ProPresenter, \
                    then import again";

/// The workspace database under `folder`, which may be `ProPresenter`'s folder in Application
/// Support, one workspace's folder or its `DocumentStore`. Of several workspaces, the one saved
/// to last.
#[must_use]
pub fn find(folder: &Path) -> Option<PathBuf> {
    let file = |path: PathBuf| {
        std::fs::symlink_metadata(&path)
            .is_ok_and(|meta| meta.is_file())
            .then_some(path)
    };
    file(folder.join(DATABASE))
        .or_else(|| file(folder.join("DocumentStore").join(DATABASE)))
        .or_else(|| {
            std::fs::read_dir(folder.join("Workspaces"))
                .ok()?
                .filter_map(Result::ok)
                .take(WORKSPACES_MAX)
                .filter(|entry| entry.file_type().is_ok_and(|kind| kind.is_dir()))
                .filter_map(|entry| file(entry.path().join("DocumentStore").join(DATABASE)))
                .max_by_key(|database| saved(database))
        })
}

fn saved(database: &Path) -> Option<std::time::SystemTime> {
    [log_of(database), database.to_path_buf()]
        .iter()
        .filter_map(|path| std::fs::symlink_metadata(path).ok()?.modified().ok())
        .max()
}

fn log_of(database: &Path) -> PathBuf {
    let mut name = database.as_os_str().to_owned();
    name.push("-wal");
    PathBuf::from(name)
}

/// One presentation the workspace lists, by its library and name: `All Songs/Amazing Grace`.
#[derive(Debug)]
pub struct Presentation {
    pub path: String,
    id: Vec<u8>,
    here: bool,
    bytes: i64,
}

impl Presentation {
    #[must_use]
    pub fn name(&self) -> &str {
        self.path.rsplit('/').next().unwrap_or(&self.path)
    }
}

/// One cue of a presentation with no words: the file it puts up, under the cue's label.
#[derive(Debug)]
pub struct DeckCue {
    pub name: String,
    pub file: PathBuf,
}

/// An open copy of a workspace database, deleted when this is dropped.
#[derive(Debug)]
pub struct Workspace {
    /// The folder the library's own paths start from.
    folder: PathBuf,
    db: Connection,
    _copy: Scratch,
}

impl Workspace {
    /// Copies the database at `database`, with its write-ahead log, and opens the copy.
    ///
    /// # Errors
    /// The copy can't be made or isn't a database.
    pub fn open(database: &Path) -> Result<Self, String> {
        let folder = database
            .parent()
            .and_then(Path::parent)
            .ok_or_else(|| "it isn't in a workspace folder".to_owned())?
            .to_path_buf();
        let copy = Scratch::new()?;
        let into = copy.0.join(DATABASE);
        copied(database, &into)?;
        let db = Connection::open_with_flags(
            &into,
            OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NO_MUTEX,
        )
        .map_err(unreadable)?;
        db.execute_batch("PRAGMA query_only = 1")
            .map_err(unreadable)?;
        Ok(Self {
            folder,
            db,
            _copy: copy,
        })
    }

    /// The presentations the workspace lists, by library then name, at most `max` of them.
    ///
    /// # Errors
    /// The database isn't a workspace or is damaged.
    pub fn presentations(&self, max: usize) -> Result<Vec<Presentation>, String> {
        let mut statement = self
            .db
            .prepare(
                "SELECT document_id, core_path, availability, byte_count FROM workspace_streams \
                 WHERE kind = 'Presentation' AND scope = 0 AND core_path IS NOT NULL \
                 ORDER BY core_path LIMIT ?1",
            )
            .map_err(unreadable)?;
        statement
            .query_map([i64::try_from(max).unwrap_or(i64::MAX)], |row| {
                Ok(Presentation {
                    id: row.get(0)?,
                    path: row.get(1)?,
                    here: row.get::<_, i64>(2)? == 0,
                    bytes: row.get(3)?,
                })
            })
            .map_err(unreadable)?
            .map(|row| row.map_err(unreadable))
            .collect()
    }

    /// The `.pro` bytes `ProPresenter` would have saved the presentation as.
    ///
    /// # Errors
    /// Its slides aren't on this Mac, or its row is too big or damaged.
    pub fn pro(&self, presentation: &Presentation) -> Result<Vec<u8>, String> {
        Ok(pro(&self.root(presentation)?))
    }

    /// The picture or video each cue of a presentation with no words puts up, in the order it
    /// plays them, as a walk-in loop or a sermon's slides do. A cue that puts up none is passed
    /// over.
    ///
    /// # Errors
    /// Its slides aren't on this Mac, or its row is too big or damaged.
    pub fn deck(&self, presentation: &Presentation) -> Result<Vec<DeckCue>, String> {
        let root = self.root(presentation)?;
        Ok(cues(&root)
            .into_iter()
            .filter(|cue| !matches!(at(cue, "isEnabled"), Some(LoroValue::Bool(false))))
            .filter_map(|cue| {
                let actions = list(at(cue, "actions"));
                let file = actions.iter().find_map(|action| {
                    match at(action, "ActionTypeData").and_then(tagged) {
                        Some(("media", media)) => self.media_of(media),
                        _ => None,
                    }
                })?;
                let name = actions
                    .iter()
                    .find_map(|action| {
                        at(action, "label")
                            .and_then(|label| at(label, "text"))
                            .and_then(text)
                            .filter(|name| !name.trim().is_empty())
                    })
                    .unwrap_or_default()
                    .to_owned();
                Some(DeckCue { name, file })
            })
            .take(PLAYLIST_ITEMS_MAX)
            .collect())
    }

    /// The presentation's Loro document.
    fn root(&self, presentation: &Presentation) -> Result<LoroValue, String> {
        if !presentation.here {
            return Err(NOT_HERE.to_owned());
        }
        if usize::try_from(presentation.bytes).map_or(true, |bytes| bytes > SNAPSHOT_MAX_BYTES) {
            return Err(TOO_BIG.to_owned());
        }
        let snapshot: Vec<u8> = self
            .db
            .query_row(
                "SELECT snapshot FROM workspace_streams WHERE document_id = ?1 AND scope = 0",
                [&presentation.id],
                |row| row.get(0),
            )
            .map_err(unreadable)?;
        document(&snapshot)
    }

    /// Every playlist in the workspace's playlist library, in its order.
    ///
    /// # Errors
    /// The library is damaged, nests too deeply or holds too many playlists or items.
    pub fn playlists(&self) -> Result<Vec<ProPlaylist>, String> {
        let snapshot: Option<Vec<u8>> = self
            .db
            .query_row(
                "SELECT snapshot FROM workspace_streams WHERE kind = 'PlaylistLibrary' \
                 AND scope = 0",
                [],
                |row| row.get(0),
            )
            .optional()
            .map_err(unreadable)?
            .flatten();
        let Some(snapshot) = snapshot else {
            return Ok(Vec::new());
        };
        let root = document(&snapshot)?;
        let mut found = Vec::new();
        for node in list(at(&root, "playlists")) {
            self.node(node, None, 0, &mut found)?;
        }
        Ok(found)
    }

    /// A playlist folder, whose name files the playlists inside it, or a playlist. The outermost
    /// folder is the library itself, whose name is no folder anyone made.
    fn node(
        &self,
        node: &LoroValue,
        folder: Option<&str>,
        depth: usize,
        found: &mut Vec<ProPlaylist>,
    ) -> Result<(), String> {
        if depth > DEPTH_MAX {
            return Err(NESTED.to_owned());
        }
        let meta = at(node, "meta");
        let name = meta.and_then(|meta| at(meta, "name")).and_then(text);
        let children = list(at(node, "children"));
        match meta.and_then(|meta| at(meta, "Kind")).and_then(tagged) {
            Some(("playlist", _)) => {
                if found.len() >= PLAYLISTS_MAX || children.len() > PLAYLIST_ITEMS_MAX {
                    return Err(TOO_MANY.to_owned());
                }
                found.push(ProPlaylist {
                    name: name.unwrap_or_default().to_owned(),
                    folder: folder.map(str::to_owned),
                    items: children.iter().map(|item| self.item(item)).collect(),
                });
            }
            Some(("group", _)) => {
                let inner = name.filter(|name| depth > 0 && !name.trim().is_empty());
                for child in children {
                    self.node(child, inner.or(folder), depth + 1, found)?;
                }
            }
            _ => {}
        }
        Ok(())
    }

    fn item(&self, node: &LoroValue) -> ProItem {
        let meta = at(node, "meta");
        let name = meta
            .and_then(|meta| at(meta, "name"))
            .and_then(text)
            .unwrap_or_default()
            .to_owned();
        let kind = meta
            .and_then(|meta| at(meta, "Kind"))
            .and_then(tagged)
            .and_then(|(_, item)| at(item, "ItemType"))
            .and_then(tagged);
        match kind {
            Some(("header", header)) => ProItem::Header {
                name,
                color: at(header, "color").and_then(|color| rgb(&message(color, COLOR)).ok()?),
            },
            Some(("presentation", presentation)) => ProItem::Presentation {
                name,
                library: at(presentation, "document_path")
                    .and_then(|path| {
                        urls(path)
                            .first()?
                            .text()
                            .rsplit('/')
                            .nth(1)
                            .map(str::to_owned)
                    })
                    .unwrap_or_default(),
                file: at(presentation, "document_path")
                    .and_then(|path| urls(path).first().map(|url| stem(url.text()).to_owned()))
                    .unwrap_or_default(),
                arrangement: at(presentation, "arrangement")
                    .and_then(text)
                    .filter(|id| !id.is_empty())
                    .map(str::to_owned),
            },
            Some(("placeholder", _)) => ProItem::Placeholder { name },
            Some(("cue", cue)) => match self.media_of(cue) {
                Some(file) => ProItem::Media { name, file },
                None => ProItem::Other { name },
            },
            _ => ProItem::Other { name },
        }
    }

    /// The picture, video or sound a cue plays: the first path it saves that's still on this Mac,
    /// or else the first it saves.
    fn media_of(&self, cue: &LoroValue) -> Option<PathBuf> {
        let files: Vec<PathBuf> = urls(cue)
            .into_iter()
            .filter_map(|url| self.resolve(url))
            .filter(|file| is_media(file))
            .collect();
        files
            .iter()
            .find(|file| file.is_file())
            .or(files.first())
            .cloned()
    }

    /// Where on this Mac a path the library saved points.
    fn resolve(&self, url: Url<'_>) -> Option<PathBuf> {
        let below = |from: PathBuf, path: &str| {
            let path = Path::new(path);
            path.components()
                .all(|part| matches!(part, Component::Normal(_)))
                .then(|| from.join(path))
        };
        match url {
            Url::Local(ROOT_SHOW, path) => below(self.folder.clone(), path),
            Url::Local(ROOT_BOOT_VOLUME, path) => below(PathBuf::from("/"), path),
            Url::Local(ROOT_HOME, path) => below(dirs::home_dir()?, path),
            Url::Local(..) => None,
            Url::Absolute(url) => {
                let path = url.strip_prefix("file://")?;
                let path = path.strip_prefix("localhost").unwrap_or(path);
                path.starts_with('/')
                    .then(|| decoded(path.as_bytes()).ok())
                    .flatten()
                    .and_then(|path| String::from_utf8(path).ok())
                    .map(PathBuf::from)
            }
        }
    }
}

/// A folder of its own in the temporary folder, removed with everything in it when dropped.
#[derive(Debug)]
struct Scratch(PathBuf);

impl Scratch {
    fn new() -> Result<Self, String> {
        use std::os::unix::fs::DirBuilderExt;
        let nanos = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |since| since.subsec_nanos());
        let path = std::env::temp_dir().join(format!(
            "livepresenter-propresenter-{}-{nanos}",
            std::process::id()
        ));
        std::fs::DirBuilder::new()
            .mode(0o700)
            .create(&path)
            .map_err(|_| "there's no room in the temporary folder to copy it".to_owned())?;
        Ok(Self(path))
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// Copies the database and its write-ahead log, again when `ProPresenter` saved to either
/// meanwhile, since a database copied mid-save may not hold together.
fn copied(from: &Path, to: &Path) -> Result<(), String> {
    let stamp = |path: &Path| {
        std::fs::symlink_metadata(path)
            .ok()
            .map(|meta| (meta.len(), meta.modified().ok()))
    };
    let failed = |_| "it couldn't be copied to read".to_owned();
    for _ in 0..COPY_TRIES {
        let before = (stamp(from), stamp(&log_of(from)));
        std::fs::copy(from, to).map_err(failed)?;
        if before.1.is_some() {
            std::fs::copy(log_of(from), log_of(to)).map_err(failed)?;
        }
        if (stamp(from), stamp(&log_of(from))) == before {
            return Ok(());
        }
        let _ = std::fs::remove_file(log_of(to));
    }
    Err(BUSY.to_owned())
}

#[allow(clippy::needless_pass_by_value)]
fn unreadable(_: rusqlite::Error) -> String {
    "it isn't a ProPresenter library this version can read, or it's damaged".to_owned()
}

/// A Loro document's root map.
fn document(snapshot: &[u8]) -> Result<LoroValue, String> {
    // One damaged row must cost its own row of the report, not the whole bring.
    std::panic::catch_unwind(|| {
        let doc = LoroDoc::new();
        doc.import(snapshot).ok()?;
        at(&doc.get_deep_value(), "root").cloned()
    })
    .ok()
    .flatten()
    .ok_or_else(|| "it's damaged, so ProPresenter's copy couldn't be read".to_owned())
}

fn at<'a>(value: &'a LoroValue, key: &str) -> Option<&'a LoroValue> {
    match value {
        LoroValue::Map(map) => map.get(key),
        _ => None,
    }
}

fn text(value: &LoroValue) -> Option<&str> {
    match value {
        LoroValue::String(text) => Some(text.as_str()),
        _ => None,
    }
}

fn list(value: Option<&LoroValue>) -> &[LoroValue] {
    match value {
        Some(LoroValue::List(items)) => items.as_slice(),
        _ => &[],
    }
}

/// A protobuf `oneof` as Loro keeps it, `{__tag: "color", color: {…}}`: the field set and its
/// value.
fn tagged(value: &LoroValue) -> Option<(&str, &LoroValue)> {
    let tag = text(at(value, "__tag")?)?;
    Some((tag, at(value, tag)?))
}

/// A `.pro` field's name, number and kind, as `rv.data` numbers them.
type Schema = &'static [(&'static str, u32, Kind)];

#[derive(Clone, Copy)]
enum Kind {
    Text,
    /// An `rv.data.UUID`, the string in its field 1.
    Id,
    Data,
    /// A bool, enum or integer.
    Whole,
    Single,
    Double,
    Message(Schema),
    /// An `rv.data.Media`, its URL the first path found inside, for the name it says.
    Media,
}

use Kind::{Data, Double, Id, Message, Single, Text, Whole};

// Only the fields the `.pro` reader reads; it takes everything else as unset.
const COLOR: Schema = &[
    ("red", 1, Single),
    ("green", 2, Single),
    ("blue", 3, Single),
    ("alpha", 4, Single),
];
const POINT: Schema = &[("x", 1, Double), ("y", 2, Double)];
const SIZE: Schema = &[("width", 1, Double), ("height", 2, Double)];
const RECT: Schema = &[("origin", 1, Message(POINT)), ("size", 2, Message(SIZE))];
const SHADOW: Schema = &[
    ("angle", 2, Double),
    ("offset", 3, Double),
    ("color", 5, Message(COLOR)),
    ("enable", 7, Whole),
];
const FONT: Schema = &[
    ("name", 1, Text),
    ("size", 2, Double),
    ("italic", 4, Whole),
    ("bold", 8, Whole),
];
const ATTRIBUTES: Schema = &[
    ("font", 1, Message(FONT)),
    ("text_solid_fill", 3, Message(COLOR)),
    ("paragraph_style", 6, Message(&[("alignment", 1, Whole)])),
    ("stroke_width", 11, Double),
    ("stroke_color", 12, Message(COLOR)),
];
const TEXT: Schema = &[
    ("attributes", 3, Message(ATTRIBUTES)),
    ("shadow", 4, Message(SHADOW)),
    ("rtf_data", 5, Data),
    ("vertical_alignment", 6, Whole),
];
const FILL: Schema = &[
    ("color", 1, Message(COLOR)),
    ("media", 3, Kind::Media),
    ("enable", 4, Whole),
];
const ELEMENT: Schema = &[
    ("bounds", 3, Message(RECT)),
    ("opacity", 5, Double),
    (
        "path",
        8,
        Message(&[("shape", 3, Message(&[("type", 1, Whole)]))]),
    ),
    ("fill", 9, Message(FILL)),
    ("shadow", 11, Message(SHADOW)),
    ("text", 13, Message(TEXT)),
    ("hidden", 16, Whole),
];
const SLIDE: Schema = &[
    ("elements", 1, Message(&[("element", 1, Message(ELEMENT))])),
    ("draws_background_color", 4, Whole),
    ("background_color", 5, Message(COLOR)),
    ("size", 6, Message(SIZE)),
];
const EFFECT: Schema = &[
    ("name", 3, Text),
    (
        "variables",
        7,
        Message(&[("color", 5, Message(&[("color", 1, Message(COLOR))]))]),
    ),
];
const TRANSITION: Schema = &[("duration", 1, Double), ("effect", 3, Message(EFFECT))];
const PRESENTATION_SLIDE: Schema = &[
    ("base_slide", 1, Message(SLIDE)),
    ("notes", 2, Message(&[("rtf_data", 1, Data)])),
    ("transition", 5, Message(TRANSITION)),
];
const ACTION: Schema = &[
    ("label", 3, Message(&[("text", 2, Text)])),
    ("media", 20, Message(&[("element", 5, Kind::Media)])),
    (
        "slide",
        23,
        Message(&[("presentation", 2, Message(PRESENTATION_SLIDE))]),
    ),
];
const CUE: Schema = &[
    ("uuid", 1, Id),
    ("actions", 10, Message(ACTION)),
    ("isEnabled", 12, Whole),
];
const GROUP: Schema = &[("name", 2, Text), ("color", 3, Message(COLOR))];
const PRESENTATION: Schema = &[
    ("name", 3, Text),
    ("notes", 7, Text),
    (
        "background",
        8,
        Message(&[("color", 1, Message(COLOR)), ("is_enabled", 3, Whole)]),
    ),
    ("selected_arrangement", 10, Id),
    (
        "arrangements",
        11,
        Message(&[
            ("uuid", 1, Id),
            ("name", 2, Text),
            ("group_identifiers_v2", 3, Id),
        ]),
    ),
    (
        "ccli",
        14,
        Message(&[
            ("author", 1, Text),
            ("song_title", 3, Text),
            ("publisher", 4, Text),
            ("copyright_year", 5, Whole),
            ("song_number", 6, Whole),
        ]),
    ),
    ("transition", 18, Message(TRANSITION)),
];

/// A presentation's `.pro` bytes. The workspace keeps its groups as a tree whose leaves are
/// its cues, so they're written as the file's cue groups, and its cues in that order, then
/// any no group holds.
fn pro(root: &LoroValue) -> Vec<u8> {
    let mut fields = Vec::new();
    put_fields(root, PRESENTATION, &mut fields);
    for node in list(at(root, "cue_group_placements")) {
        let Some((meta, group)) = group_of(node) else {
            continue;
        };
        let mut head = Vec::new();
        put_fields(group, GROUP, &mut head);
        head.extend(at(meta, "uuid").and_then(|id| put(1, Id, id)));
        let mut placed = vec![delimited(1, &joined(head))];
        for id in placed_ids(node) {
            placed.extend(put(2, Id, id));
        }
        fields.push(delimited(12, &joined(placed)));
    }
    for cue in cues(root) {
        fields.extend(put(13, Message(CUE), cue));
    }
    joined(fields)
}

/// A node of a presentation's group tree that is a group: its meta and the group.
fn group_of(node: &LoroValue) -> Option<(&LoroValue, &LoroValue)> {
    let meta = at(node, "meta")?;
    match at(meta, "Kind").and_then(tagged) {
        Some(("group", group)) => Some((meta, group)),
        _ => None,
    }
}

/// The ids of the cues a group holds, in its order.
fn placed_ids(node: &LoroValue) -> impl Iterator<Item = &LoroValue> {
    list(at(node, "children"))
        .iter()
        .filter_map(|cue| at(cue, "meta").and_then(|meta| at(meta, "uuid")))
}

/// A presentation's cues in the order its groups place them, then any no group holds.
fn cues(root: &LoroValue) -> Vec<&LoroValue> {
    let Some(LoroValue::Map(cues)) = at(root, "cues") else {
        return Vec::new();
    };
    let placed = list(at(root, "cue_group_placements"))
        .iter()
        .filter(|node| group_of(node).is_some())
        .flat_map(placed_ids)
        .filter_map(text);
    let mut rest: Vec<&str> = cues.keys().map(String::as_str).collect();
    rest.sort_unstable();
    let mut seen = HashSet::new();
    placed
        .chain(rest)
        .filter(|id| seen.insert(*id))
        .filter_map(|id| cues.get(id))
        .collect()
}

/// Each field of `value` the schema names, flattening a `oneof` into the message holding it as
/// protobuf does, in the order of the map's sorted keys.
fn put_fields(value: &LoroValue, schema: Schema, fields: &mut Vec<(u32, Vec<u8>)>) {
    let LoroValue::Map(map) = value else {
        return;
    };
    let mut keys: Vec<&String> = map.keys().collect();
    keys.sort_unstable();
    for key in keys {
        let Some(found) = map.get(key.as_str()) else {
            continue;
        };
        let (name, found) = tagged(found).unwrap_or((key.as_str(), found));
        let Some(&(_, number, kind)) = schema.iter().find(|(known, _, _)| *known == name) else {
            continue;
        };
        match found {
            LoroValue::List(items) => {
                fields.extend(items.iter().filter_map(|item| put(number, kind, item)));
            }
            one => fields.extend(put(number, kind, one)),
        }
    }
}

fn message(value: &LoroValue, schema: Schema) -> Vec<u8> {
    let mut fields = Vec::new();
    put_fields(value, schema, &mut fields);
    joined(fields)
}

/// The fields as one message, in field order as protobuf writes them, repeats in their order.
fn joined(mut fields: Vec<(u32, Vec<u8>)>) -> Vec<u8> {
    fields.sort_by_key(|(number, _)| *number);
    fields.into_iter().flat_map(|(_, bytes)| bytes).collect()
}

/// One field, keyed and encoded, when the value is of the kind the schema says.
fn put(number: u32, kind: Kind, value: &LoroValue) -> Option<(u32, Vec<u8>)> {
    let mut out = Vec::new();
    match (kind, value) {
        (Text, LoroValue::String(text)) => return Some(delimited(number, text.as_bytes())),
        (Id, LoroValue::String(text)) => {
            return Some(delimited(number, &delimited(1, text.as_bytes()).1));
        }
        (Data, LoroValue::Binary(bytes)) => return Some(delimited(number, bytes)),
        (Message(schema), LoroValue::Map(_)) => {
            return Some(delimited(number, &message(value, schema)));
        }
        (Kind::Media, LoroValue::Map(_)) => {
            let url = urls(value)
                .first()
                .map_or_default(|url| delimited(2, url.text().as_bytes()).1);
            return Some(delimited(number, &delimited(2, &url).1));
        }
        (Whole, LoroValue::Bool(on)) => {
            key(number, 0, &mut out);
            varint(u64::from(*on), &mut out);
        }
        (Whole, LoroValue::I64(whole)) => {
            key(number, 0, &mut out);
            varint(whole.cast_unsigned(), &mut out);
        }
        (Single, LoroValue::Double(value)) => {
            key(number, 5, &mut out);
            out.extend(single(*value).to_le_bytes());
        }
        (Double, LoroValue::Double(value)) => {
            key(number, 1, &mut out);
            out.extend(value.to_bits().to_le_bytes());
        }
        _ => return None,
    }
    Some((number, out))
}

#[allow(clippy::cast_possible_truncation)]
fn single(value: f64) -> u32 {
    (value as f32).to_bits()
}

fn delimited(number: u32, bytes: &[u8]) -> (u32, Vec<u8>) {
    let mut out = Vec::with_capacity(bytes.len() + 8);
    key(number, 2, &mut out);
    varint(bytes.len() as u64, &mut out);
    out.extend_from_slice(bytes);
    (number, out)
}

fn key(number: u32, wire: u8, out: &mut Vec<u8>) {
    varint(u64::from(number) << 3 | u64::from(wire), out);
}

fn varint(mut value: u64, out: &mut Vec<u8>) {
    loop {
        let [low, ..] = value.to_le_bytes();
        value >>= 7;
        if value == 0 {
            out.push(low & 0x7F);
            return;
        }
        out.push(low | 0x80);
    }
}

/// A path the library saved: under one of its roots, or a `file://` URL.
#[derive(Clone, Copy)]
enum Url<'a> {
    Local(i64, &'a str),
    Absolute(&'a str),
}

impl<'a> Url<'a> {
    fn text(self) -> &'a str {
        match self {
            Url::Local(_, path) | Url::Absolute(path) => path,
        }
    }
}

/// Every path saved anywhere in `value`, in the order of its sorted keys.
fn urls(value: &LoroValue) -> Vec<Url<'_>> {
    fn walk<'a>(value: &'a LoroValue, depth: usize, out: &mut Vec<Url<'a>>) {
        if depth > DEPTH_MAX || out.len() >= URLS_MAX {
            return;
        }
        match value {
            LoroValue::Map(map) => {
                if let Some(("local", local)) = map.get("RelativeFilePath").and_then(tagged)
                    && let Some(LoroValue::I64(root)) = at(local, "root")
                    && let Some(path) = at(local, "path").and_then(text)
                {
                    out.push(Url::Local(*root, path));
                }
                if let Some(("absolute_string", url)) = map.get("Storage").and_then(tagged)
                    && let Some(url) = text(url).filter(|url| !url.is_empty())
                {
                    out.push(Url::Absolute(url));
                }
                let mut keys: Vec<&String> = map.keys().collect();
                keys.sort_unstable();
                for key in keys {
                    if let Some(inner) = map.get(key.as_str()) {
                        walk(inner, depth + 1, out);
                    }
                }
            }
            LoroValue::List(items) => {
                for item in items.iter() {
                    walk(item, depth + 1, out);
                }
            }
            _ => {}
        }
    }
    let mut out = Vec::new();
    walk(value, 0, &mut out);
    out
}

/// A presentation's file name without `.pro`, as a playlist names the song it plays.
fn stem(path: &str) -> &str {
    let name = path.rsplit('/').next().unwrap_or(path);
    name.len()
        .checked_sub(4)
        .filter(|&at| {
            name.get(at..)
                .is_some_and(|end| end.eq_ignore_ascii_case(".pro"))
        })
        .and_then(|at| name.get(..at))
        .unwrap_or(name)
}
