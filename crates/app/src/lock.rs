//! The volunteer lock: a password that hides editing and Setup in this app. While it's on the app
//! runs only the commands in [`RUNS_LOCKED`]. It guards against accidents, not people, so the CLI and
//! remote keys still work.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::fmt::Write as _;
use std::io::Write as _;
use std::path::{Path, PathBuf};

use hmac::{Hmac, KeyInit, Mac};
use serde::{Deserialize, Serialize};
use sha2::Sha256;

use tauri::ipc::Invoke;
use tauri::{Manager, Wry};

use crate::engine::{Engine, Fault};

const FILE: &str = "volunteer-lock.json";
const ROUNDS: u32 = 200_000;

/// What a locked app may still ask for: reading, running the service, and unlocking. Anything else,
/// a command added later included, is refused, so a menu or key the UI forgets to hide does no harm.
const RUNS_LOCKED: &str = "\
    live send engine_restarts engine_restart engine_notice engine_trouble_show lock_state \
    lock_open place_get place_set open_link ndi record stream inputs audio_outputs screen_displays \
    audio_play audio_status audio_stop audio_pause media_volume outputs decklink app_version \
    remotes phone_status midi singer singer_heard singer_switch follow follow_take_over \
    follow_resume stage_preview themes theme_starters fonts messages timers timer_message macros \
    settings usage backups planning_center planning_center_plans planning_center_live \
    planning_center_links sync_status propresenter_folders propresenter_bring_progress \
    propresenter_bring_cancel songs song song_find song_duplicates playlists bibles bible_lookup \
    bible_search media missing_media media_thumbnail slides frame stage_frame stream_frame \
    import_limits layouts layout_preview stage_layouts looks update_status update_check \
    update_install update_put_off update_quit drive_report";

/// `handler` with the lock in front of it: the one place that keeps the lock's promise.
pub fn guarded(
    handler: impl Fn(Invoke<Wry>) -> bool + Send + Sync + 'static,
) -> impl Fn(Invoke<Wry>) -> bool + Send + Sync + 'static {
    move |invoke| {
        let asked = invoke.message.command();
        if RUNS_LOCKED.split(' ').any(|free| free == asked)
            || !is_locked(&invoke.message.webview_ref().state::<Engine>())
        {
            return handler(invoke);
        }
        invoke.resolver.reject(Fault::Locked {
            detail: "The app is locked. Unlock it to change this.",
        });
        true
    }
}

/// Locked while the lock's file is there, a damaged or unreadable one too.
fn is_locked(engine: &Engine) -> bool {
    path(engine).is_ok_and(|path| !matches!(path.try_exists(), Ok(false)))
}

#[derive(Serialize, Deserialize)]
struct Stored {
    salt: String,
    hash: String,
    rounds: u32,
}

fn path(engine: &Engine) -> Result<PathBuf, Fault> {
    Ok(engine.home().ok_or(Fault::NoHome)?.join(FILE))
}

fn store_fault(error: impl std::fmt::Display) -> Fault {
    Fault::LockStore {
        detail: error.to_string(),
    }
}

/// PBKDF2-HMAC-SHA256 with one 32-byte block, which is all a SHA-256 key needs.
fn derive(password: &str, salt: &[u8], rounds: u32) -> Result<[u8; 32], Fault> {
    let mac =
        <Hmac<Sha256> as KeyInit>::new_from_slice(password.as_bytes()).map_err(store_fault)?;
    let mut block = mac.clone();
    block.update(salt);
    block.update(&1u32.to_be_bytes());
    let mut u: [u8; 32] = block.finalize().into_bytes().into();
    let mut out = u;
    for _ in 1..rounds {
        let mut next = mac.clone();
        next.update(&u);
        u = next.finalize().into_bytes().into();
        for (o, b) in out.iter_mut().zip(u) {
            *o ^= b;
        }
    }
    Ok(out)
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().fold(String::new(), |mut text, b| {
        let _ = write!(text, "{b:02x}");
        text
    })
}

fn unhex(text: &str) -> Option<Vec<u8>> {
    (0..text.len())
        .step_by(2)
        .map(|at| u8::from_str_radix(text.get(at..at + 2)?, 16).ok())
        .collect()
}

/// What typing a password did.
#[derive(Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Tried {
    Opened,
    Wrong,
    /// The lock's file held no password to check against, so it's gone and any password opened it.
    Damaged,
}

fn unlock(path: &Path, done: Tried) -> Result<Tried, Fault> {
    match std::fs::remove_file(path) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(store_fault(error)),
        _ => Ok(done),
    }
}

/// Whether the app is locked now.
#[tauri::command(async)]
pub fn lock_state(engine: tauri::State<'_, Engine>) -> bool {
    is_locked(&engine)
}

/// Locks the app behind `password`, keeping only its salted hash, readable by this user alone.
#[tauri::command(async)]
pub fn lock_set(engine: tauri::State<'_, Engine>, password: String) -> Result<(), Fault> {
    if password.is_empty() {
        return Err(Fault::LockStore {
            detail: "type a password to unlock with".into(),
        });
    }
    let mut salt = [0u8; 16];
    getrandom::fill(&mut salt).map_err(store_fault)?;
    let stored = Stored {
        salt: hex(&salt),
        hash: hex(&derive(&password, &salt, ROUNDS)?),
        rounds: ROUNDS,
    };
    let path = path(&engine)?;
    let fresh = path.with_extension("json.new");
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let mut file = options.open(&fresh).map_err(store_fault)?;
    file.write_all(&serde_json::to_vec(&stored).map_err(store_fault)?)
        .and_then(|()| file.sync_all())
        .map_err(store_fault)?;
    std::fs::rename(&fresh, &path).map_err(store_fault)
}

/// Unlocks the app if `password` is the one it was locked with, and says whether it did.
#[tauri::command(async)]
pub fn lock_open(engine: tauri::State<'_, Engine>, password: String) -> Result<Tried, Fault> {
    let path = path(&engine)?;
    let bytes = match std::fs::read(&path) {
        Ok(bytes) => bytes,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(Tried::Opened),
        Err(error) => return Err(store_fault(error)),
    };
    let stored: Option<Stored> = serde_json::from_slice(&bytes).ok();
    let Some((stored, salt)) = stored.and_then(|s| unhex(&s.salt).map(|salt| (s, salt))) else {
        return unlock(&path, Tried::Damaged);
    };
    let tried = hex(&derive(&password, &salt, stored.rounds)?);
    let same = tried.len() == stored.hash.len()
        && tried
            .bytes()
            .zip(stored.hash.bytes())
            .fold(0u8, |acc, (a, b)| acc | (a ^ b))
            == 0;
    if same {
        unlock(&path, Tried::Opened)
    } else {
        Ok(Tried::Wrong)
    }
}
