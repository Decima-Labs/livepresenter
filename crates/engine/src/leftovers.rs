//! The temporary files LivePresenter makes are named `livepresenter-<kind>-<pid>-<rest>` after the
//! process that made them, which removes each as it finishes. One killed or crashed first leaves
//! its file behind, so the engine clears those whose maker has gone as it starts.

use std::os::unix::fs::MetadataExt as _;
use std::path::Path;

use rustix::io::Errno;
use rustix::process::{Pid, test_kill_process};

/// The recording's sound socket folder, a picked file the app holds, and an update being checked.
const KINDS: [&str; 3] = ["record", "upload", "update"];

/// The name for a temporary file or folder of `kind` made by this process, unique by `rest`.
pub fn name(kind: &str, rest: &str) -> String {
    format!("livepresenter-{kind}-{}-{rest}", std::process::id())
}

/// The process that made a temporary entry called `name`, when it is one of LivePresenter's.
fn maker(name: &str) -> Option<i32> {
    let (kind, rest) = name.strip_prefix("livepresenter-")?.split_once('-')?;
    let (pid, _) = rest.split_once('-')?;
    KINDS.contains(&kind).then(|| pid.parse().ok()).flatten()
}

fn gone(pid: i32) -> bool {
    Pid::from_raw(pid).is_some_and(|pid| test_kill_process(pid) == Err(Errno::SRCH))
}

/// Removes this user's LivePresenter temporary entries in `dir` whose maker has exited, never
/// following a link.
pub fn sweep(dir: &Path) {
    let Ok(entries) = std::fs::read_dir(dir) else {
        return;
    };
    let me = rustix::process::getuid().as_raw();
    let mut removed = 0;
    for entry in entries.flatten() {
        let Some(pid) = entry.file_name().to_str().and_then(maker) else {
            continue;
        };
        let path = entry.path();
        let Ok(meta) = std::fs::symlink_metadata(&path) else {
            continue;
        };
        if meta.uid() != me || !gone(pid) {
            continue;
        }
        let result = if meta.is_dir() {
            std::fs::remove_dir_all(&path)
        } else {
            std::fs::remove_file(&path)
        };
        match result {
            Ok(()) => removed += 1,
            Err(error) => {
                tracing::warn!(path = %path.display(), %error, "a temporary file left by an earlier run couldn't be removed");
            }
        }
    }
    if removed > 0 {
        tracing::info!(
            removed,
            "removed temporary files left by LivePresenter runs that ended early"
        );
    }
}
