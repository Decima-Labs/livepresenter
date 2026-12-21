//! In-app updates. The app looks for a newer release on its channel when it opens, once a day and
//! from Help › Check for Updates…, and offers it on the update chip. One press downloads it,
//! checks its signature and Developer ID, waits until nothing is on screen or playing, stops the
//! engine, swaps the app in place and opens the new one. The library, settings and keychain items
//! live outside the app, so they stay as they are.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::collections::HashSet;
use std::ffi::OsStr;
use std::path::{Component, Path, PathBuf};
use std::process::Command;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant, SystemTime};

use livepresenter_api::{EngineFile, Live, State, client::Client, client::ClientError};
use serde::Serialize;
use tauri::{AppHandle, Manager};
use tauri_plugin_updater::{Update, UpdaterExt};

/// The menu item's id.
pub const CHECK: &str = "check-updates";
/// Where `stable.json` and `beta.json` are: assets on the `updates` release, which
/// scripts/release.sh replaces with each release.
const FEED: &str = "https://github.com/Decima-Labs/livepresenter/releases/download/updates";
/// An update installs only when the new app is signed with Decima's Developer ID, as LivePresenter
/// itself.
const DEVELOPER_ID: &str = "identifier \"org.decimalabs.livepresenter\" and anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] and certificate leaf[field.1.2.840.113635.100.6.1.13] and certificate leaf[subject.OU] = \"262X2S8YKN\"";
const DAILY: Duration = Duration::from_hours(24);
/// How often the daily check looks at the clock; a Mac asleep overnight doesn't count the night.
const WAKE: Duration = Duration::from_mins(10);
const SETTLE: Duration = Duration::from_secs(1);
/// How long nothing must be on screen or playing before the update installs, so it doesn't take
/// the engine down in the moment between one song and the next.
const QUIET: Duration = Duration::from_secs(30);
/// The one folder an update's archive holds.
const BUNDLE: &str = "LivePresenter.app";
const ENGINE_STOP: Duration = Duration::from_secs(20);

/// What the update chip shows.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum Status {
    /// No update is known, and nobody asked.
    #[default]
    Idle,
    Checking,
    /// Someone asked, and this version is the newest.
    Current {
        version: String,
    },
    Available {
        version: String,
    },
    Downloading {
        version: String,
        percent: Option<u8>,
    },
    /// Downloaded, and being unpacked and checked for Decima's signature, which can take a while.
    Verifying {
        version: String,
    },
    /// Downloaded and checked; it installs once nothing is on screen or playing.
    Waiting {
        version: String,
    },
    Installing {
        version: String,
    },
    Failed {
        reason: String,
    },
}

impl Status {
    /// Once a download starts, it runs to the end without a check replacing it.
    fn busy(&self) -> bool {
        matches!(
            self,
            Self::Downloading { .. }
                | Self::Verifying { .. }
                | Self::Waiting { .. }
                | Self::Installing { .. }
        )
    }
}

#[derive(Default)]
pub struct Updates {
    status: Mutex<Status>,
    offer: Mutex<Option<Update>>,
    checked: Mutex<Option<SystemTime>>,
}

fn held<T>(lock: &Mutex<T>) -> MutexGuard<'_, T> {
    lock.lock().unwrap_or_else(PoisonError::into_inner)
}

impl Updates {
    fn status(&self) -> Status {
        held(&self.status).clone()
    }

    fn set(&self, status: Status) {
        *held(&self.status) = status;
    }

    /// What a check found, unless a download started while it looked.
    fn found(&self, status: Status, offer: Option<Update>) {
        let mut now = held(&self.status);
        if !now.busy() {
            *held(&self.offer) = offer;
            *now = status;
        }
    }

    /// A check that couldn't be made, unless a download started while it tried. An update offered
    /// before is kept.
    fn failed(&self, reason: String) {
        let mut now = held(&self.status);
        if !now.busy() {
            *now = Status::Failed { reason };
        }
    }

    /// The offered update, marked as downloading, unless one already is.
    fn take(&self) -> Option<Update> {
        let mut now = held(&self.status);
        if now.busy() {
            return None;
        }
        let update = held(&self.offer).clone()?;
        *now = Status::Downloading {
            version: update.version.clone(),
            percent: Some(0),
        };
        Some(update)
    }
}

/// A debug build takes the feed, key and signer from the environment, so a loop can serve its
/// own; a shipped app never does.
fn debug_env(name: &str) -> Option<String> {
    if cfg!(debug_assertions) {
        std::env::var(name).ok().filter(|value| !value.is_empty())
    } else {
        None
    }
}

/// Whether this app can update itself: it runs from LivePresenter.app, and when it's a debug
/// build, a loop named a feed, so other loops never reach the real one.
fn enabled() -> bool {
    crate::bundled::bundle_dir().is_some()
        && (!cfg!(debug_assertions) || debug_env(FEED_ENV).is_some())
}

const FEED_ENV: &str = "LIVEPRESENTER_UPDATE_FEED";

/// Checks on launch, then once a day while the app runs.
pub fn start(app: &AppHandle) {
    if !enabled() {
        return;
    }
    let app = app.clone();
    std::thread::spawn(move || {
        loop {
            let due = held(&app.state::<Updates>().checked)
                .is_none_or(|at| at.elapsed().is_ok_and(|since| since >= DAILY));
            if due {
                tauri::async_runtime::block_on(check(&app, false));
            }
            std::thread::sleep(WAKE);
        }
    });
}

/// Looks for an update now. Asked from the menu, the chip says what it found, even nothing.
pub async fn check(app: &AppHandle, asked: bool) {
    let updates = app.state::<Updates>();
    if !enabled() || updates.status().busy() {
        return;
    }
    if asked {
        updates.set(Status::Checking);
    }
    *held(&updates.checked) = Some(SystemTime::now());
    match find(app).await {
        Ok(Some(update)) => updates.found(
            Status::Available {
                version: update.version.clone(),
            },
            Some(update),
        ),
        Ok(None) => updates.found(
            if asked {
                Status::Current {
                    version: app.package_info().version.to_string(),
                }
            } else {
                Status::Idle
            },
            None,
        ),
        Err(reason) if asked => updates.failed(format!("Couldn't check for updates: {reason}")),
        Err(_) => {}
    }
}

/// The newest release on this app's channel, when it's newer than this one. A beta reads the
/// beta feed, which also carries each stable release; a stable app reads only stable releases.
async fn find(app: &AppHandle) -> Result<Option<Update>, String> {
    let beta = !app.package_info().version.pre.is_empty();
    let feed = debug_env(FEED_ENV).unwrap_or_else(|| FEED.to_owned());
    let url = format!("{feed}/{}.json", if beta { "beta" } else { "stable" });
    let url = url.parse().map_err(|error| format!("{url}: {error}"))?;
    let mut builder = app
        .updater_builder()
        .endpoints(vec![url])
        .map_err(|error| error.to_string())?
        .timeout(Duration::from_secs(120))
        .version_comparator(move |current, release| {
            release.version > current && (beta || release.version.pre.is_empty())
        });
    if let Some(key) = debug_env("LIVEPRESENTER_UPDATE_PUBKEY") {
        builder = builder.pubkey(key);
    }
    builder
        .build()
        .map_err(|error| error.to_string())?
        .check()
        .await
        .map_err(|error| error.to_string())
}

#[tauri::command]
pub fn update_status(updates: tauri::State<'_, Updates>) -> Status {
    updates.status()
}

#[tauri::command]
pub fn update_check(app: AppHandle) {
    tauri::async_runtime::spawn(async move { check(&app, true).await });
}

/// The update chip's one press: installs the offered update and opens the new app.
#[tauri::command]
pub fn update_install(app: AppHandle) {
    tauri::async_runtime::spawn(async move {
        let updates = app.state::<Updates>();
        let Some(update) = updates.take() else {
            return;
        };
        if let Err(reason) = install(&app, update).await {
            crate::bundled::hold_engine(false);
            updates.set(Status::Failed { reason });
        }
    });
}

async fn install(app: &AppHandle, update: Update) -> Result<(), String> {
    let updates = app.state::<Updates>();
    let version = update.version.clone();
    let mut got = 0_u64;
    let bytes = update
        .download(
            |chunk, total| {
                got = got.saturating_add(u64::try_from(chunk).unwrap_or(u64::MAX));
                let percent = total
                    .filter(|total| *total > 0)
                    .and_then(|total| u8::try_from(got.saturating_mul(100) / total).ok());
                updates.set(Status::Downloading {
                    version: version.clone(),
                    percent,
                });
            },
            || {
                updates.set(Status::Verifying {
                    version: version.clone(),
                });
            },
        )
        .await
        .map_err(|error| {
            format!("The update didn't download or isn't signed by LivePresenter: {error}")
        })?;
    let checked = bytes.clone();
    let signed = version.clone();
    tauri::async_runtime::spawn_blocking(move || developer_id(&checked, &signed))
        .await
        .map_err(|error| error.to_string())??;
    let bundle = crate::bundled::bundle_dir()
        .and_then(|dir| dir.parent()?.parent().map(Path::to_path_buf))
        .ok_or("LivePresenter isn't running from its app, so it can't update itself")?;
    let home = app.state::<crate::engine::Engine>().home();
    let quiet_for = debug_env("LIVEPRESENTER_UPDATE_QUIET")
        .and_then(|seconds| seconds.parse().ok())
        .map_or(QUIET, Duration::from_secs);
    let mut quiet_since: Option<Instant> = None;
    loop {
        updates.set(Status::Waiting {
            version: version.clone(),
        });
        if quiet(home.clone()).await {
            if quiet_since.get_or_insert_with(Instant::now).elapsed() >= quiet_for {
                refuse_unless_replaceable(&bundle)?;
                updates.set(Status::Installing {
                    version: version.clone(),
                });
                crate::bundled::hold_engine(true);
                // The last look, as close to stopping the engine as it can be
                if quiet(home.clone()).await {
                    break;
                }
                crate::bundled::hold_engine(false);
            }
        } else {
            quiet_since = None;
        }
        pause(SETTLE).await;
    }
    if let Some(home) = &home {
        stop_engine(home).await?;
    }
    tauri::async_runtime::spawn_blocking(move || update.install(bytes))
        .await
        .map_err(|error| error.to_string())?
        .map_err(|error| format!("The update didn't install: {error}"))?;
    relaunch(app)
}

async fn quiet(home: Option<PathBuf>) -> bool {
    tauri::async_runtime::spawn_blocking(move || home.as_deref().is_none_or(clear))
        .await
        .unwrap_or(false)
}

/// Stops before the engine does when the update can't go in: the app's folder is one this Mac
/// account can't change, which would ask for an admin's password, or another LivePresenter runs
/// from the same app and would start the old engine again.
fn refuse_unless_replaceable(bundle: &Path) -> Result<(), String> {
    let folder = bundle.parent().unwrap_or(bundle);
    if !writable(folder) || !writable(bundle) {
        return Err(format!(
            "This Mac account can't change apps in {}, so the update can't install; sign in as an admin, or download it from the Releases page",
            folder.display()
        ));
    }
    if another_running(bundle) {
        return Err(
            "Another LivePresenter is open from the same app; quit it, then update".to_owned(),
        );
    }
    Ok(())
}

fn writable(path: &Path) -> bool {
    rustix::fs::access(path, rustix::fs::Access::WRITE_OK).is_ok()
}

fn another_running(bundle: &Path) -> bool {
    let Ok(me) = std::env::current_exe().and_then(|path| path.canonicalize()) else {
        return false;
    };
    let Ok(listed) = Command::new("/bin/ps")
        .args(["-axo", "pid=,comm="])
        .output()
    else {
        return false;
    };
    let own = std::process::id();
    String::from_utf8_lossy(&listed.stdout).lines().any(|line| {
        let Some((pid, program)) = line.trim_start().split_once(' ') else {
            return false;
        };
        let program = Path::new(program.trim());
        pid.parse::<u32>().is_ok_and(|pid| pid != own)
            && program.starts_with(bundle)
            && program.canonicalize().is_ok_and(|program| program == me)
    })
}

async fn pause(time: Duration) {
    let _ = tauri::async_runtime::spawn_blocking(move || std::thread::sleep(time)).await;
}

/// Whether nothing is on any screen, playing or going out: no slide, video, message, prop, lower
/// third, started timer, stage note, test pattern, frozen screen, walk-in music, sound, recording
/// or stream. An engine that isn't running shows nothing.
fn clear(home: &Path) -> bool {
    let client = match Client::from_home(home, None) {
        Ok(client) => client,
        Err(
            ClientError::NotRunning { .. }
            | ClientError::Stale { .. }
            | ClientError::EngineFile { .. },
        ) => return true,
        Err(_) => return false,
    };
    let quiet = |state: &State| {
        state.live == Live::Nothing
            && state.video.is_none()
            && state.message.is_none()
            && state.props.is_empty()
            && state.lower_third.is_none()
            && state.timers.is_empty()
            && state.sound.is_none()
            && !state.screens.frozen
            && state.screens.note.is_none()
            && state.screens.patterns.is_none()
    };
    client.state().is_ok_and(|state| quiet(&state))
        && client
            .audio_status()
            .is_ok_and(|audio| audio.playing.is_none() && !audio.fading_out)
        && client
            .record()
            .is_ok_and(|record| record.recording.is_none())
        && client
            .stream()
            .is_ok_and(|stream| stream.streaming.is_none())
}

/// Stops the engine so the new app starts the new one; the app's watch is held off meanwhile.
async fn stop_engine(home: &Path) -> Result<(), String> {
    let file = home.join(livepresenter_api::home::ENGINE_FILE);
    if let Ok(text) = std::fs::read(&file)
        && let Ok(engine) = serde_json::from_slice::<EngineFile>(&text)
    {
        let _ = Command::new("/bin/kill")
            .arg("-TERM")
            .arg(engine.pid.to_string())
            .status();
    }
    let started = Instant::now();
    while !crate::bundled::absent(home) {
        if started.elapsed() > ENGINE_STOP {
            return Err(
                "The engine didn't stop, so the update waits; quit LivePresenter and try again"
                    .to_owned(),
            );
        }
        pause(Duration::from_millis(200)).await;
    }
    Ok(())
}

/// Unpacks the update beside nothing else and checks the app in it is signed with Decima's
/// Developer ID and is the version its signature names.
fn developer_id(bytes: &[u8], version: &str) -> Result<(), String> {
    let nanos = SystemTime::now()
        .duration_since(SystemTime::UNIX_EPOCH)
        .unwrap_or_default()
        .as_nanos();
    let dir = std::env::temp_dir().join(format!(
        "livepresenter-update-{}-{nanos}",
        std::process::id()
    ));
    let result = unpacked(&dir, bytes).and_then(|app| signed(&app, version));
    let _ = std::fs::remove_dir_all(&dir);
    result
}

/// Unpacks the archive the way the updater installs it, each entry's path less its first folder,
/// after refusing any archive whose unpacked app could differ from what the updater installs:
/// anything outside one LivePresenter.app folder, any `..`, link or special file, or a path twice.
fn unpacked(dir: &Path, bytes: &[u8]) -> Result<PathBuf, String> {
    let refused = |why: &str| format!("The update isn't a LivePresenter app: {why}");
    let app = dir.join(BUNDLE);
    std::fs::create_dir_all(&app).map_err(|error| error.to_string())?;
    let mut archive = tar::Archive::new(flate2::read::GzDecoder::new(bytes));
    let mut seen = HashSet::new();
    for entry in archive
        .entries()
        .map_err(|error| refused(&error.to_string()))?
    {
        let mut entry = entry.map_err(|error| refused(&error.to_string()))?;
        let path = entry
            .path()
            .map_err(|error| refused(&error.to_string()))?
            .into_owned();
        let mut parts = path.components();
        let plain = parts
            .clone()
            .all(|part| matches!(part, Component::Normal(_)));
        if !plain || parts.next() != Some(Component::Normal(OsStr::new(BUNDLE))) {
            return Err(refused(&format!("{} is outside {BUNDLE}", path.display())));
        }
        if !matches!(
            entry.header().entry_type(),
            tar::EntryType::Regular | tar::EntryType::Directory
        ) {
            return Err(refused(&format!(
                "{} isn't a file or folder",
                path.display()
            )));
        }
        let inside = parts.as_path().to_path_buf();
        if !seen.insert(inside.clone()) {
            return Err(refused(&format!("{} is in it twice", path.display())));
        }
        let to = app.join(&inside);
        if let Some(parent) = to.parent() {
            std::fs::create_dir_all(parent).map_err(|error| error.to_string())?;
        }
        entry
            .unpack(&to)
            .map_err(|error| refused(&error.to_string()))?;
    }
    Ok(app)
}

fn signed(app: &Path, version: &str) -> Result<(), String> {
    let requirement =
        debug_env("LIVEPRESENTER_UPDATE_REQUIREMENT").unwrap_or_else(|| DEVELOPER_ID.to_owned());
    let done = Command::new("/usr/bin/codesign")
        .args(["--verify", "--deep", "--strict"])
        .arg(format!("-R={requirement}"))
        .arg(app)
        .output()
        .map_err(|error| error.to_string())?;
    if !done.status.success() {
        return Err(
            "The update isn't signed with LivePresenter's Developer ID, so it wasn't installed"
                .to_owned(),
        );
    }
    match crate::bundled::version_of(app) {
        Some(inside) if inside.to_string() == version => Ok(()),
        _ => Err(format!(
            "The update says it's {version}, but the app inside isn't"
        )),
    }
}

/// Opens the new app from the same place, with the same arguments and environment, then quits.
fn relaunch(app: &AppHandle) -> Result<(), String> {
    use std::os::unix::process::CommandExt;
    let program = std::env::current_exe().map_err(|error| error.to_string())?;
    Command::new(program)
        .args(std::env::args_os().skip(1))
        .process_group(0)
        .spawn()
        .map_err(|error| {
            format!("The update installed, but LivePresenter didn't reopen: {error}; open it again")
        })?;
    app.exit(0);
    Ok(())
}
