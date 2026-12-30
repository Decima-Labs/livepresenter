#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

use livepresenter_api::{Live, State, client::Client, client::ClientError};
use serde::Serialize;
use tauri::AppHandle;

const QUIET: Duration = Duration::from_secs(30);
const ENGINE_STOP: Duration = Duration::from_secs(20);

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum Status {
    #[default]
    Unavailable,
}

#[derive(Default)]
pub struct Updates {
    status: Status,
}

pub fn start(_app: &AppHandle) {}

#[tauri::command]
pub fn update_status(updates: tauri::State<'_, Updates>) -> Status {
    updates.status.clone()
}

#[tauri::command]
pub fn update_check(_app: AppHandle) {}

#[tauri::command]
pub fn update_install(_app: AppHandle) {}

#[tauri::command]
pub fn update_put_off(_updates: tauri::State<'_, Updates>) {}

pub fn holds_quit(_app: &AppHandle) -> bool {
    false
}

#[tauri::command]
pub async fn update_quit(app: AppHandle, _install: bool) -> Result<(), String> {
    app.exit(0);
    Ok(())
}

pub fn quiet_for() -> Duration {
    QUIET
}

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

pub async fn stop_engine(home: &Path) -> Result<(), String> {
    if let Some(pid) = engine_pid(home).filter(|pid| is_engine(*pid)) {
        stop_pid(pid);
    }
    let started = Instant::now();
    while !absent(home) {
        if started.elapsed() > ENGINE_STOP {
            return Err(
                "The engine didn't stop, so the update waits; quit LivePresenter and try again"
                    .to_owned(),
            );
        }
        let _ = tauri::async_runtime::spawn_blocking(|| {
            std::thread::sleep(Duration::from_millis(200));
        })
        .await;
    }
    Ok(())
}

fn engine_pid(home: &Path) -> Option<u32> {
    let text = std::fs::read(home.join(livepresenter_api::home::ENGINE_FILE)).ok()?;
    let engine: livepresenter_api::EngineFile = serde_json::from_slice(&text).ok()?;
    Some(engine.pid)
}

fn is_engine(pid: u32) -> bool {
    let want = format!("livepresenterd{}", std::env::consts::EXE_SUFFIX);
    process_name(pid).is_some_and(|named| {
        let name = std::path::Path::new(&named)
            .file_name()
            .unwrap_or_else(|| std::ffi::OsStr::new(&named));
        if cfg!(windows) {
            name.eq_ignore_ascii_case(&want)
        } else {
            name == want.as_str()
        }
    })
}

#[cfg(target_os = "linux")]
fn process_name(pid: u32) -> Option<String> {
    let name = std::fs::read_to_string(format!("/proc/{pid}/comm")).ok()?;
    Some(name.trim().to_owned())
}

#[cfg(all(unix, not(target_os = "linux")))]
fn process_name(pid: u32) -> Option<String> {
    let out = Command::new("/bin/ps")
        .args(["-o", "comm=", "-p", &pid.to_string()])
        .output()
        .ok()?;
    Some(String::from_utf8_lossy(&out.stdout).trim().to_owned())
}

#[cfg(windows)]
fn process_name(pid: u32) -> Option<String> {
    let out = Command::new("tasklist.exe")
        .args(["/FI", &format!("PID eq {pid}"), "/FO", "CSV", "/NH"])
        .output()
        .ok()?;
    let text = String::from_utf8_lossy(&out.stdout);
    let row = text.lines().next()?.strip_prefix('"')?;
    row.split('"').next().map(str::to_owned)
}

fn absent(home: &Path) -> bool {
    matches!(
        Client::from_home(home, None).and_then(|client| client.health()),
        Err(ClientError::NotRunning { .. }
            | ClientError::Stale { .. }
            | ClientError::EngineFile { .. })
    )
}

fn stop_pid(pid: u32) {
    #[cfg(unix)]
    {
        let _ = Command::new("/bin/kill")
            .arg("-TERM")
            .arg(pid.to_string())
            .status();
    }
    #[cfg(windows)]
    {
        let _ = Command::new("taskkill.exe")
            .args(["/PID", &pid.to_string(), "/T"])
            .status();
    }
}
