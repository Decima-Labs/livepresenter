use std::fs::{File, Metadata, OpenOptions};
use std::path::{Component, Path, PathBuf};

use livepresenter_api::bible::BIBLE_FILE_MAX_BYTES;
use livepresenter_api::bundles::BUNDLE_MAX_BYTES;
use livepresenter_api::library::MEDIA_FILE_MAX_BYTES;
use livepresenter_api::propresenter::PRO_FILE_MAX_BYTES;
use serde_json::Value;

use super::refused;

const SECRET_NAMES: [&str; 3] = ["api-token", "tokens.json", "remote.json"];

#[derive(Debug, Clone)]
pub(crate) struct Roots {
    home: PathBuf,
    dirs: Vec<PathBuf>,
}

impl Roots {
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
            && (path
                .file_name()
                .and_then(|name| name.to_str())
                .is_some_and(secret_name)
                || std::fs::metadata(path).is_ok_and(|metadata| self.secret_metadata(&metadata)))
    }

    fn secret_metadata(&self, metadata: &Metadata) -> bool {
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            SECRET_NAMES.iter().any(|name| {
                std::fs::metadata(self.home.join(name)).is_ok_and(|secret| {
                    secret.dev() == metadata.dev() && secret.ino() == metadata.ino()
                })
            })
        }
        #[cfg(not(unix))]
        {
            let _ = metadata;
            false
        }
    }
}

fn secret_name(name: &str) -> bool {
    SECRET_NAMES
        .iter()
        .any(|secret| name.eq_ignore_ascii_case(secret))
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

pub(crate) fn send_limit(name: &str) -> u64 {
    match name {
        "bible_import" => BIBLE_FILE_MAX_BYTES as u64,
        "playlist_import" => BUNDLE_MAX_BYTES,
        "song_import_pro" => PRO_FILE_MAX_BYTES as u64,
        _ => MEDIA_FILE_MAX_BYTES,
    }
}

fn open_read(path: &Path) -> std::io::Result<File> {
    let mut options = OpenOptions::new();
    options.read(true);
    #[cfg(unix)]
    std::os::unix::fs::OpenOptionsExt::custom_flags(&mut options, libc::O_NONBLOCK);
    options.open(path)
}

fn hard_linked(metadata: &Metadata) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        metadata.nlink() > 1
    }
    #[cfg(not(unix))]
    {
        let _ = metadata;
        false
    }
}

pub(crate) fn open_to_send(roots: &Roots, name: &str, path: Option<&Value>) -> Result<File, Value> {
    let path = path
        .and_then(Value::as_str)
        .ok_or_else(|| refused(&format!("{name} needs file, the path of the file to send")))?;
    let given = Path::new(path);
    if !given.is_absolute() {
        return Err(refused(&format!("{name}'s file is an absolute path")));
    }
    if given
        .file_name()
        .and_then(|file_name| file_name.to_str())
        .is_some_and(secret_name)
    {
        return Err(refused(&format!(
            "{name}'s file is one of the engine's own secret files"
        )));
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
    let file = open_read(&real)
        .map_err(|failure| refused(&format!("couldn't open {name}'s file: {}", failure.kind())))?;
    let metadata = file
        .metadata()
        .map_err(|failure| refused(&format!("couldn't read {name}'s file: {}", failure.kind())))?;
    if !metadata.is_file() {
        return Err(refused(&format!("{name}'s file isn't a regular file")));
    }
    if roots.secret_metadata(&metadata) {
        return Err(refused(&format!(
            "{name}'s file is one of the engine's own secret files"
        )));
    }
    if hard_linked(&metadata) {
        return Err(refused(&format!("{name}'s file has more than one link")));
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

pub(crate) fn prepare_save(roots: &Roots, name: &str, path: &str) -> Result<PathBuf, Value> {
    let given = Path::new(path);
    if !given.is_absolute() {
        return Err(refused(&format!("{name}'s save_to is an absolute path")));
    }
    if given
        .file_name()
        .and_then(|file_name| file_name.to_str())
        .is_some_and(secret_name)
    {
        return Err(refused(&format!(
            "{name}'s save_to is one of the engine's own secret files"
        )));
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
