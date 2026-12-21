//! Paths an assistant may read or write. A `file` or `save_to` stays inside the engine's home
//! or the process working folder, after every symlink is resolved, and never names the
//! engine's own secrets.

use std::fs::{File, OpenOptions};
use std::path::{Component, Path, PathBuf};

use livepresenter_api::bible::BIBLE_FILE_MAX_BYTES;
use livepresenter_api::bundles::BUNDLE_MAX_BYTES;
use livepresenter_api::library::MEDIA_FILE_MAX_BYTES;
use livepresenter_api::propresenter::PRO_FILE_MAX_BYTES;
use serde_json::Value;

use super::refused;

/// Files in the engine home an assistant must not read or create.
const SECRET_NAMES: [&str; 3] = ["api-token", "tokens.json", "remote.json"];

/// The folders `file` and `save_to` may name.
#[derive(Debug, Clone)]
pub(crate) struct Roots {
    home: PathBuf,
    dirs: Vec<PathBuf>,
}

impl Roots {
    /// The engine home, plus the working folder when that isn't `/` or the user's home.
    /// A home that can't be resolved allows no path at all.
    pub(crate) fn open(home: &Path) -> Self {
        let Ok(home) = home.canonicalize() else {
            return Self {
                home: home.to_path_buf(),
                dirs: Vec::new(),
            };
        };
        let mut dirs = vec![home.clone()];
        if let Ok(cwd) = std::env::current_dir().and_then(|dir| dir.canonicalize())
            && allowed_workspace(&cwd)
            && !dirs.iter().any(|root| root == &cwd)
        {
            dirs.push(cwd);
        }
        Self { home, dirs }
    }

    fn holds(&self, path: &Path) -> bool {
        self.dirs
            .iter()
            .any(|root| path.starts_with(root) && path != root)
    }

    fn secret(&self, path: &Path) -> bool {
        path.starts_with(&self.home)
            && path
                .file_name()
                .and_then(|name| name.to_str())
                .is_some_and(|name| SECRET_NAMES.contains(&name))
    }
}

fn allowed_workspace(cwd: &Path) -> bool {
    if cwd.parent().is_none() {
        return false;
    }
    std::env::var_os("HOME")
        .map(PathBuf::from)
        .and_then(|home| home.canonicalize().ok())
        .is_none_or(|home| cwd != home)
}

/// The most a tool may send, matching the engine's own import limits.
pub(crate) fn send_limit(name: &str) -> u64 {
    match name {
        "bible_import" => BIBLE_FILE_MAX_BYTES as u64,
        "playlist_import" => BUNDLE_MAX_BYTES,
        "song_import_pro" => PRO_FILE_MAX_BYTES as u64,
        _ => MEDIA_FILE_MAX_BYTES,
    }
}

/// Opens `path` to send, only when it is a regular file inside an allowed root.
pub(crate) fn open_to_send(roots: &Roots, name: &str, path: Option<&Value>) -> Result<File, Value> {
    let path = path
        .and_then(Value::as_str)
        .ok_or_else(|| refused(&format!("{name} needs file, the path of the file to send")))?;
    let given = Path::new(path);
    if !given.is_absolute() {
        return Err(refused(&format!("{name}'s file is an absolute path")));
    }
    let real = given
        .canonicalize()
        .map_err(|failure| refused(&format!("couldn't open {name}'s file: {}", failure.kind())))?;
    if !roots.holds(&real) {
        return Err(refused(&format!(
            "{name}'s file is outside the folders this assistant may use"
        )));
    }
    if roots.secret(&real) {
        return Err(refused(&format!(
            "{name}'s file is one of the engine's own secret files"
        )));
    }
    let file = File::open(&real)
        .map_err(|failure| refused(&format!("couldn't open {name}'s file: {}", failure.kind())))?;
    let metadata = file
        .metadata()
        .map_err(|failure| refused(&format!("couldn't read {name}'s file: {}", failure.kind())))?;
    if !metadata.is_file() {
        return Err(refused(&format!("{name}'s file isn't a regular file")));
    }
    if metadata.len() > send_limit(name) {
        return Err(refused(&format!(
            "{name}'s file is larger than this tool may send"
        )));
    }
    let again = real
        .canonicalize()
        .map_err(|failure| refused(&format!("couldn't open {name}'s file: {}", failure.kind())))?;
    if again != real || !roots.holds(&again) {
        return Err(refused(&format!(
            "{name}'s file is outside the folders this assistant may use"
        )));
    }
    Ok(file)
}

/// A new file `save_to` may create: the parent is resolved, the name is one segment, and the
/// result stays inside an allowed root.
pub(crate) fn prepare_save(roots: &Roots, name: &str, path: &str) -> Result<PathBuf, Value> {
    let given = Path::new(path);
    if !given.is_absolute() {
        return Err(refused(&format!("{name}'s save_to is an absolute path")));
    }
    let Some(file_name) = given.file_name() else {
        return Err(refused(&format!("{name}'s save_to names a file")));
    };
    if given
        .components()
        .any(|component| matches!(component, Component::ParentDir))
    {
        return Err(refused(&format!(
            "{name}'s save_to is outside the folders this assistant may use"
        )));
    }
    let Some(parent) = given.parent() else {
        return Err(refused(&format!("{name}'s save_to names a file")));
    };
    let parent = parent.canonicalize().map_err(|failure| {
        refused(&format!(
            "couldn't make {name}'s save_to: {}",
            failure.kind()
        ))
    })?;
    let dest = parent.join(file_name);
    if !roots.holds(&dest) {
        return Err(refused(&format!(
            "{name}'s save_to is outside the folders this assistant may use"
        )));
    }
    if roots.secret(&dest) {
        return Err(refused(&format!(
            "{name}'s save_to is one of the engine's own secret files"
        )));
    }
    Ok(dest)
}

/// Creates `path` only when nothing is there yet.
pub(crate) fn create_save(name: &str, path: &Path) -> Result<File, Value> {
    OpenOptions::new()
        .write(true)
        .create_new(true)
        .open(path)
        .map_err(|failure| {
            refused(&format!(
                "couldn't make {name}'s save_to: {}",
                failure.kind()
            ))
        })
}
