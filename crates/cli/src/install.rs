//! `livepresenter install`: links `livepresenter` and `lp` in a folder on the PATH to this copy,
//! as the app's Install Command-Line Tool does.

use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use livepresenter_decklink_sys::writable_by_others;

pub const DEFAULT_DIR: &str = "/usr/local/bin";
const NAMES: [&str; 2] = ["livepresenter", "lp"];
const BUNDLED: &str = "LivePresenter.app/Contents/MacOS/";

/// The links it made, as JSON.
pub fn install(dir: &Path) -> Result<String> {
    let program = std::env::current_exe()
        .and_then(std::fs::canonicalize)
        .context("the command-line tool can't find itself")?;
    let folder = program
        .parent()
        .context("the command-line tool has no folder")?;
    let on = rustix::fs::statvfs(folder).context("reading the disk this copy is on")?;
    if on.f_flag.contains(rustix::fs::StatVfsMountFlags::RDONLY) {
        bail!(
            "this copy is on a read-only disk, such as the LivePresenter disk image; drag LivePresenter to Applications, open it from there, then install again"
        );
    }
    let dir = trusted_dir(dir)?;
    trusted(folder, true).map_err(|why| {
        anyhow::anyhow!(
            "{} can be changed by other people ({why}), so they could swap what the links run; move LivePresenter to Applications and install from there",
            folder.display()
        )
    })?;
    let mut links = Vec::new();
    for name in NAMES {
        let target = folder.join(name);
        let found = std::fs::symlink_metadata(&target)
            .ok()
            .filter(std::fs::Metadata::is_file)
            .with_context(|| format!("{} is missing beside this copy", target.display()))?;
        if let Some(why) = writable_by_others(&target, &found, false) {
            bail!(
                "{} can be changed by other people ({why}), so they could swap what the link runs",
                target.display()
            );
        }
        let link = dir.join(name);
        if let Ok(found) = std::fs::symlink_metadata(&link) {
            let ours = found.file_type().is_symlink()
                && std::fs::read_link(&link).is_ok_and(|to| {
                    to == target || to.to_string_lossy().ends_with(&format!("{BUNDLED}{name}"))
                });
            if !ours {
                bail!(
                    "{} is another program, not a LivePresenter link; move it aside first, or pass --dir",
                    link.display()
                );
            }
        }
        links.push((name, link, target));
    }
    let mut linked = Vec::new();
    for (name, link, target) in links {
        let staged = dir.join(format!(".{name}.livepresenter-{}", std::process::id()));
        std::os::unix::fs::symlink(&target, &staged).map_err(|error| denied(&dir, &error))?;
        if let Err(error) = std::fs::rename(&staged, &link) {
            let _ = std::fs::remove_file(&staged);
            return Err(denied(&dir, &error));
        }
        linked.push(serde_json::json!({ "link": link, "to": target }));
    }
    Ok(serde_json::json!({ "linked": linked }).to_string())
}

/// The folder, refused when someone other than you or an administrator could swap the links.
fn trusted_dir(dir: &Path) -> Result<PathBuf> {
    let dir = std::fs::canonicalize(dir).with_context(|| {
        format!(
            "{} doesn't exist; make it first, or pass another --dir",
            dir.display()
        )
    })?;
    if !dir.is_dir() {
        bail!("{} isn't a folder", dir.display());
    }
    trusted(&dir, false).map_err(|_| {
        anyhow::anyhow!(
            "{} can be changed by other people, so they could swap the links; pick a folder only you or an administrator can change",
            dir.display()
        )
    })?;
    Ok(dir)
}

/// Why someone other than you or an administrator could change `folder` or a folder above it.
/// A sticky folder passes only above `folder`, or at it when `sticky_ok`: in the links' own
/// folder others could still claim a name first.
fn trusted(folder: &Path, sticky_ok: bool) -> std::result::Result<(), &'static str> {
    for (index, at) in folder.ancestors().enumerate() {
        let found = std::fs::symlink_metadata(at).map_err(|_| "a folder can't be read")?;
        if let Some(why) = writable_by_others(at, &found, index > 0 || sticky_ok) {
            return Err(why);
        }
    }
    Ok(())
}

fn denied(dir: &Path, error: &std::io::Error) -> anyhow::Error {
    if error.kind() == std::io::ErrorKind::PermissionDenied {
        anyhow::anyhow!(
            "you can't write to {}; the app's Install Command-Line Tool asks for an administrator, or pass --dir with a folder you own",
            dir.display()
        )
    } else {
        anyhow::anyhow!("couldn't link in {}: {error}", dir.display())
    }
}
