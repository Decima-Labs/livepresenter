//! `livepresenter install`: links `livepresenter` and `lp` in a folder on the PATH to this copy,
//! as the app's Install Command-Line Tool does.

use std::os::unix::fs::{MetadataExt as _, PermissionsExt as _};
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};

pub const DEFAULT_DIR: &str = "/usr/local/bin";
const NAMES: [&str; 2] = ["livepresenter", "lp"];
const BUNDLED: &str = "LivePresenter.app/Contents/MacOS/";
/// wheel and admin: a folder only they can also change is as safe as one only you can.
const ADMIN_GROUPS: [u32; 2] = [0, 80];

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
    let mut linked = Vec::new();
    for name in NAMES {
        let target = folder.join(name);
        if !target.is_file() {
            bail!("{} is missing beside this copy", target.display());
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
    let me = rustix::process::geteuid().as_raw();
    let mut at = Some(dir.as_path());
    while let Some(folder) = at {
        let found =
            std::fs::metadata(folder).with_context(|| format!("reading {}", folder.display()))?;
        if !found.is_dir() {
            bail!("{} isn't a folder", folder.display());
        }
        let mode = found.permissions().mode();
        let sticky = mode & 0o1000 != 0;
        let others = mode & 0o002 != 0 && !(sticky && folder != dir);
        let group = mode & 0o020 != 0 && !ADMIN_GROUPS.contains(&found.gid());
        if (found.uid() != 0 && found.uid() != me) || others || group {
            bail!(
                "{} can be changed by other people, so they could swap the links; pick a folder only you or an administrator can change",
                folder.display()
            );
        }
        at = folder.parent();
    }
    Ok(dir)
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
