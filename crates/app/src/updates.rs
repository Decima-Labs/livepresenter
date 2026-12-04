//! In-app updates. The app looks for a newer release on its channel when it opens, once a day and
//! from Help › Check for Updates…, and offers it on the update chip. One press downloads it,
//! checks its signature and Developer ID, waits until nothing is on screen or playing, stops the
//! engine, swaps the app in place and opens the new one. The library, settings and keychain items
//! live outside the app, so they stay as they are.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::path::{Path, PathBuf};
use std::process::Command;
use std::sync::{Mutex, MutexGuard, PoisonError};
use std::time::{Duration, SystemTime};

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
            Self::Downloading { .. } | Self::Waiting { .. } | Self::Installing { .. }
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
        Ok(Some(update)) => {
            updates.set(Status::Available {
                version: update.version.clone(),
            });
            *held(&updates.offer) = Some(update);
        }
        Ok(None) => {
            *held(&updates.offer) = None;
            updates.set(if asked {
                Status::Current {
                    version: app.package_info().version.to_string(),
                }
            } else {
                Status::Idle
            });
        }
        Err(reason) if asked => updates.set(Status::Failed {
            reason: format!("Couldn't check for updates: {reason}"),
        }),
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
        if updates.status().busy() {
            return;
        }
        let Some(update) = held(&updates.offer).clone() else {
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
    updates.set(Status::Downloading {
        version: version.clone(),
        percent: Some(0),
    });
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
            || {},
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
    let home = app.state::<crate::engine::Engine>().home();
    loop {
        let probe = home.clone();
        let quiet =
            tauri::async_runtime::spawn_blocking(move || probe.as_deref().is_none_or(clear))
                .await
                .unwrap_or(false);
        if quiet {
            break;
        }
        updates.set(Status::Waiting {
            version: version.clone(),
        });
        pause(SETTLE).await;
    }
    updates.set(Status::Installing {
        version: version.clone(),
    });
    crate::bundled::hold_engine(true);
    if let Some(home) = &home {
        stop_engine(home).await?;
    }
    tauri::async_runtime::spawn_blocking(move || update.install(bytes))
        .await
        .map_err(|error| error.to_string())?
        .map_err(|error| format!("The update didn't install: {error}"))?;
    relaunch(app)
}

async fn pause(time: Duration) {
    let _ = tauri::async_runtime::spawn_blocking(move || std::thread::sleep(time)).await;
}

/// Whether nothing is on any screen or playing: no slide, video, message, prop, lower third,
/// started timer, walk-in music or sound. An engine that isn't running shows nothing.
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
            && state.prop.is_none()
            && state.lower_third.is_none()
            && state.timers.is_empty()
            && state.sound.is_none()
    };
    client.state().is_ok_and(|state| quiet(&state))
        && client
            .audio_status()
            .is_ok_and(|audio| audio.playing.is_none() && !audio.fading_out)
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
    let started = std::time::Instant::now();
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

fn unpacked(dir: &Path, bytes: &[u8]) -> Result<PathBuf, String> {
    let into = dir.join("app");
    std::fs::create_dir_all(&into).map_err(|error| error.to_string())?;
    let archive = dir.join("update.tar.gz");
    std::fs::write(&archive, bytes).map_err(|error| error.to_string())?;
    let done = Command::new("/usr/bin/tar")
        .arg("-xzf")
        .arg(&archive)
        .arg("-C")
        .arg(&into)
        .output()
        .map_err(|error| error.to_string())?;
    if !done.status.success() {
        return Err("The update isn't a LivePresenter app".to_owned());
    }
    Ok(into.join("LivePresenter.app"))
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
