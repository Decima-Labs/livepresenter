//! In-app updates. The app looks for a newer release on its channel when it opens, once a day and
//! from Help › Check for Updates…, and offers it on the update chip. One press downloads it,
//! checks its signature and Developer ID, waits until nothing is live and every output is off,
//! stops the engine, swaps the app in place and opens the new one. Another press puts a waiting
//! update off, keeping what was downloaded. Quitting with nothing live offers to install it, even
//! with a projector on, which goes dark with the app's quit either way. The library, settings and
//! keychain items live outside the app, so they stay as they are.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::collections::HashSet;
use std::ffi::OsStr;
use std::path::{Component, Path, PathBuf};
use std::process::Command;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant, SystemTime};

use livepresenter_api::{Live, State, client::Client, client::ClientError};
use serde::Serialize;
use tauri::{AppHandle, Manager};
use tauri_plugin_updater::{Error, Update, UpdaterExt};

/// The menu item's id.
#[cfg_attr(
    not(target_os = "macos"),
    allow(dead_code, reason = "only a Mac shows the update menu")
)]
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
/// How long a check or download goes on without hearing anything. The whole download has no limit,
/// since a slow line can need longer than any that would fit a fast one.
const STALL: Duration = Duration::from_mins(1);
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
    /// Downloaded and checked; it installs once nothing is live and every output is off.
    Waiting {
        version: String,
    },
    /// Downloaded and checked, and put off until the operator presses again or quits.
    PutOff {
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

/// An update whose archive was downloaded and checked.
#[derive(Clone)]
struct Ready {
    update: Update,
    bytes: Arc<Vec<u8>>,
}

#[derive(Default)]
pub struct Updates {
    status: Mutex<Status>,
    offer: Mutex<Option<Update>>,
    ready: Mutex<Option<Ready>>,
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
        if now.busy() {
            return;
        }
        let mut ready = held(&self.ready);
        *ready = ready.take().filter(|ready| {
            offer
                .as_ref()
                .is_some_and(|offer| same(&ready.update, offer))
        });
        *now = ready.as_ref().map_or(status, Ready::put_off);
        *held(&self.offer) = offer;
    }

    /// A check that couldn't be made, unless a download started while it tried. An update offered
    /// before is kept.
    fn failed(&self, reason: String) {
        let mut now = held(&self.status);
        if !now.busy() {
            *now = Status::Failed { reason };
        }
    }

    /// The offered update, with its download when that is already here, marked as downloading or
    /// waiting, unless one already is.
    fn take(&self) -> Option<(Update, Option<Ready>)> {
        let mut now = held(&self.status);
        if now.busy() {
            return None;
        }
        let update = held(&self.offer).clone()?;
        let ready = held(&self.ready).clone();
        let version = update.version.clone();
        *now = if ready.is_some() {
            Status::Waiting { version }
        } else {
            Status::Downloading {
                version,
                percent: Some(0),
            }
        };
        Some((update, ready))
    }

    fn put_off(&self) {
        let mut now = held(&self.status);
        if let Status::Waiting { version } = &*now {
            *now = Status::PutOff {
                version: version.clone(),
            };
        }
    }

    fn waiting(&self) -> bool {
        matches!(self.status(), Status::Waiting { .. })
    }

    /// Marks a downloaded update as installing and gives back what it was, unless it was put off,
    /// which only a quit goes past, or is installing already.
    fn begin(&self, quitting: bool) -> Option<Status> {
        let mut now = held(&self.status);
        let version = match &*now {
            Status::Waiting { version } => version.clone(),
            Status::PutOff { version } if quitting => version.clone(),
            _ => return None,
        };
        Some(std::mem::replace(&mut *now, Status::Installing { version }))
    }
}

impl Ready {
    fn put_off(&self) -> Status {
        Status::PutOff {
            version: self.update.version.clone(),
        }
    }
}

fn same(one: &Update, other: &Update) -> bool {
    one.version == other.version && one.signature == other.signature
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

fn debug_secs(name: &str, shipped: Duration) -> Duration {
    debug_env(name)
        .and_then(|seconds| seconds.parse().ok())
        .map_or(shipped, Duration::from_secs)
}

/// Whether this app can update itself: it runs from LivePresenter.app, and when it's a debug
/// build, a loop named a feed, so other loops never reach the real one.
fn enabled() -> bool {
    crate::engine_process::bundle_dir().is_some()
        && (!cfg!(debug_assertions) || debug_env(FEED_ENV).is_some())
}

const FEED_ENV: &str = "LIVEPRESENTER_UPDATE_FEED";

/// Checks on launch, again until one gets through, then once a day while the app runs.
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
            std::thread::sleep(debug_secs("LIVEPRESENTER_UPDATE_WAKE", WAKE));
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
    let found = find(app).await;
    if found.is_ok() {
        *held(&updates.checked) = Some(SystemTime::now());
    }
    match found {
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
    let stall = debug_secs("LIVEPRESENTER_UPDATE_STALL", STALL);
    let mut builder = app
        .updater_builder()
        .endpoints(vec![url])
        .map_err(|error| error.to_string())?
        .configure_client(move |client| client.connect_timeout(stall).read_timeout(stall))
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

/// The waiting chip's one press: the update doesn't install until it is pressed again.
#[tauri::command]
pub fn update_put_off(updates: tauri::State<'_, Updates>) {
    updates.put_off();
}

/// Whether closing the window or quitting waits: a downloaded update is offered first when it can
/// install now, and one that is installing quits the app itself.
pub fn holds_quit(app: &AppHandle) -> bool {
    match app.state::<Updates>().status() {
        Status::Installing { .. } => true,
        Status::Waiting { .. } | Status::PutOff { .. } => {
            let app = app.clone();
            tauri::async_runtime::spawn(async move {
                let window = app.get_webview_window("main");
                if !quiet(app.state::<crate::engine::Engine>().home(), true).await
                    || window.is_none_or(|window| window.eval("openUpdateQuit()").is_err())
                {
                    app.exit(0);
                }
            });
            true
        }
        _ => false,
    }
}

/// Quits, first installing the downloaded update when `install` says so.
#[tauri::command]
pub async fn update_quit(app: AppHandle, install: bool) -> Result<(), String> {
    let ready = held(&app.state::<Updates>().ready).clone();
    if install && let Some(ready) = ready {
        match install_now(&app, &ready, true).await {
            Ok(true) => {}
            Ok(false) => {
                return Err("Something is live or an output is on, so it can't install now".into());
            }
            Err(reason) => {
                crate::engine_process::hold_engine(false);
                app.state::<Updates>().set(ready.put_off());
                return Err(reason);
            }
        }
    }
    app.exit(0);
    Ok(())
}

/// The update chip's one press: installs the offered update and opens the new app.
#[tauri::command]
pub fn update_install(app: AppHandle) {
    tauri::async_runtime::spawn(async move {
        let updates = app.state::<Updates>();
        let Some((update, ready)) = updates.take() else {
            return;
        };
        if let Err(reason) = install(&app, update, ready).await {
            crate::engine_process::hold_engine(false);
            updates.set(Status::Failed { reason });
        }
    });
}

async fn install(app: &AppHandle, update: Update, ready: Option<Ready>) -> Result<(), String> {
    let ready = match ready {
        Some(ready) => ready,
        None => download(app, update).await?,
    };
    if install_when_clear(app, &ready).await? {
        relaunch(app)?;
    }
    Ok(())
}

async fn download(app: &AppHandle, update: Update) -> Result<Ready, String> {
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
        .map_err(|error| match error {
            Error::Reqwest(_) | Error::Network(_) | Error::Io(_) => format!(
                "The update didn't finish downloading; check this Mac's internet connection, then try again: {error}"
            ),
            error => format!("The update isn't signed by LivePresenter: {error}"),
        })?;
    let bytes = Arc::new(bytes);
    let checked = Arc::clone(&bytes);
    let signed = version.clone();
    tauri::async_runtime::spawn_blocking(move || developer_id(&checked, &signed))
        .await
        .map_err(|error| error.to_string())??;
    let ready = Ready { update, bytes };
    *held(&updates.ready) = Some(ready.clone());
    updates.set(Status::Waiting { version });
    Ok(ready)
}

/// Installs the update once everything has been quiet long enough, and whether it did: one put off
/// meanwhile doesn't.
async fn install_when_clear(app: &AppHandle, ready: &Ready) -> Result<bool, String> {
    let updates = app.state::<Updates>();
    let home = app.state::<crate::engine::Engine>().home();
    let quiet_for = quiet_for();
    let mut quiet_since: Option<Instant> = None;
    while updates.waiting() {
        if !quiet(home.clone(), false).await {
            quiet_since = None;
        } else if quiet_since.get_or_insert_with(Instant::now).elapsed() >= quiet_for
            && install_now(app, ready, false).await?
        {
            return Ok(true);
        }
        pause(SETTLE).await;
    }
    Ok(false)
}

/// Swaps the app for the update, and whether it did: not while anything is live, nor, unless the
/// operator is quitting, while an output is on.
async fn install_now(app: &AppHandle, ready: &Ready, quitting: bool) -> Result<bool, String> {
    let updates = app.state::<Updates>();
    let home = app.state::<crate::engine::Engine>().home();
    let bundle = crate::engine_process::bundle_dir()
        .and_then(|dir| dir.parent()?.parent().map(Path::to_path_buf))
        .ok_or("LivePresenter isn't running from its app, so it can't update itself")?;
    let Some(was) = updates.begin(quitting) else {
        return Ok(false);
    };
    refuse_unless_replaceable(&bundle)?;
    crate::engine_process::hold_engine(true);
    // The last look, as close to stopping the engine as it can be
    if !quiet(home.clone(), quitting).await {
        crate::engine_process::hold_engine(false);
        updates.set(was);
        return Ok(false);
    }
    if let Some(home) = &home {
        stop_engine(home).await?;
    }
    let ready = ready.clone();
    tauri::async_runtime::spawn_blocking(move || ready.update.install(ready.bytes.as_slice()))
        .await
        .map_err(|error| error.to_string())?
        .map_err(|error| format!("The update didn't install: {error}"))?;
    Ok(true)
}

/// How long nothing must be on screen or playing before the engine is replaced.
pub fn quiet_for() -> Duration {
    debug_secs("LIVEPRESENTER_UPDATE_QUIET", QUIET)
}

async fn quiet(home: Option<PathBuf>, quitting: bool) -> bool {
    tauri::async_runtime::spawn_blocking(move || {
        home.as_deref().is_none_or(|home| clear(home, quitting))
    })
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
/// or stream. Unless the operator is quitting, every output is off too, as the room sees one drop
/// out for the new engine. An engine that isn't running shows nothing.
pub fn clear(home: &Path, quitting: bool) -> bool {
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
        && (quitting || outputs_off(&client))
}

/// Whether no screen is on a display, a `DeckLink` card or NDI. A choice that is kept but isn't
/// going out, as with its card unplugged, is nothing to drop.
fn outputs_off(client: &Client) -> bool {
    client
        .screen_displays()
        .is_ok_and(|displays| displays.screens.iter().all(|screen| screen.on.is_none()))
        && client.decklink_status().is_ok_and(|cards| {
            !cards.audience.is_some_and(|output| output.running)
                && !cards.overlay.is_some_and(|output| output.running)
        })
        && client
            .ndi()
            .is_ok_and(|ndi| ndi.senders.iter().all(|sender| sender.problem.is_some()))
}

/// Stops the engine so the new app starts the new one; the app's watch is held off meanwhile.
pub async fn stop_engine(home: &Path) -> Result<(), String> {
    if let Some(pid) = crate::engine_process::engine_pid(home) {
        let _ = Command::new("/bin/kill")
            .arg("-TERM")
            .arg(pid.to_string())
            .status();
    }
    let started = Instant::now();
    while !crate::engine_process::absent(home) {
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
    match crate::engine_process::version_of(app) {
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
