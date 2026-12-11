use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Duration;

use livepresenter_api::client::{Client, ClientError};

#[cfg(windows)]
use std::os::windows::process::CommandExt as _;

const ENGINE: &str = "livepresenterd";
const HELPERS: &str = "Helpers";
const WATCH: Duration = Duration::from_secs(1);
const NOT_STOPPED: &str = "The screens couldn't be stopped; quit LivePresenter and open it again";
const NOT_SHIPPED: &str = "Quit LivePresenter and open it again";

#[cfg(windows)]
const NO_CONSOLE_WINDOW: u32 = 0x0800_0000;

static HELD: AtomicBool = AtomicBool::new(false);

const FAILURE_REPEAT: Duration = Duration::from_secs(60);

static LAST_FAILURE: std::sync::Mutex<Option<(String, std::time::Instant)>> =
    std::sync::Mutex::new(None);

pub fn hold_engine(held: bool) {
    HELD.store(held, Ordering::SeqCst);
}

fn engine_name() -> String {
    format!("{ENGINE}{}", std::env::consts::EXE_SUFFIX)
}

/// The bundled engine, in `Contents/Helpers` with the FFmpeg and DeckLink shim it runs. In
/// `Contents/MacOS` macOS would list it as the app it shares the bundle with, a regular app, and
/// flash a second LivePresenter in the Dock each time it starts.
fn engine_program() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    let helpers = crate::bundled::bundle_dir()?.with_file_name(HELPERS);
    #[cfg(not(target_os = "macos"))]
    let helpers = std::env::current_exe()
        .ok()?
        .canonicalize()
        .ok()?
        .parent()?
        .join(HELPERS);
    let program = helpers.join(engine_name());
    program.is_file().then_some(program)
}

pub fn can_restart() -> bool {
    engine_program().is_some()
}

pub fn start_engine(home: Option<PathBuf>) {
    let (Some(program), Some(home)) = (engine_program(), home) else {
        return;
    };
    std::thread::spawn(move || {
        let mut ours: Option<Child> = None;
        loop {
            // An engine this app started is reaped once it dies, as a zombie would still look alive.
            if !HELD.load(Ordering::SeqCst)
                && ours
                    .as_mut()
                    .is_none_or(|child| !matches!(child.try_wait(), Ok(None)))
            {
                ours = absent(&home)
                    .then(|| spawn_engine(&program, &home))
                    .flatten();
                if ours.is_some() {
                    clear_start_failure();
                }
            }
            std::thread::sleep(WATCH);
        }
    });
}

pub fn absent(home: &Path) -> bool {
    matches!(
        Client::from_home(home, None).and_then(|client| client.health()),
        Err(ClientError::NotRunning { .. }
            | ClientError::Stale { .. }
            | ClientError::EngineFile { .. })
    )
}

pub fn restart_engine(home: &Path) -> Result<(), String> {
    if engine_program().is_none() {
        return Err(NOT_SHIPPED.to_owned());
    }
    let Some(pid) = std::fs::read(home.join(livepresenter_api::home::ENGINE_FILE))
        .ok()
        .and_then(|text| serde_json::from_slice::<livepresenter_api::EngineFile>(&text).ok())
        .map(|engine| engine.pid)
    else {
        return Ok(());
    };
    let name = engine_name();
    let ours = process_name(pid)
        .and_then(|named| Path::new(&named).file_name().map(std::ffi::OsStr::to_owned))
        .is_some_and(|named| same_name(&named, &name));
    if !ours {
        return Ok(());
    }
    if kill(pid) {
        Ok(())
    } else {
        Err(NOT_STOPPED.to_owned())
    }
}

#[cfg(unix)]
fn same_name(named: &std::ffi::OsStr, engine: &str) -> bool {
    named == engine
}

#[cfg(windows)]
fn same_name(named: &std::ffi::OsStr, engine: &str) -> bool {
    named.eq_ignore_ascii_case(engine)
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
    let out = system_tool("tasklist.exe")
        .args(["/FI", &format!("PID eq {pid}"), "/FO", "CSV", "/NH"])
        .output()
        .ok()?;
    let text = String::from_utf8_lossy(&out.stdout);
    let row = text.lines().next()?.strip_prefix('"')?;
    row.split('"').next().map(str::to_owned)
}

#[cfg(unix)]
fn kill(pid: u32) -> bool {
    use rustix::io::Errno;
    use rustix::process::{Pid, Signal, kill_process};

    i32::try_from(pid)
        .ok()
        .and_then(Pid::from_raw)
        .is_some_and(|pid| matches!(kill_process(pid, Signal::KILL), Ok(()) | Err(Errno::SRCH)))
}

#[cfg(windows)]
fn kill(pid: u32) -> bool {
    system_tool("taskkill.exe")
        .args(["/F", "/PID", &pid.to_string()])
        .status()
        .is_ok_and(|status| status.success() || status.code() == Some(PROCESS_GONE))
}

#[cfg(windows)]
const PROCESS_GONE: i32 = 128;

#[cfg(windows)]
fn system_tool(name: &str) -> Command {
    let root = std::env::var_os("SystemRoot")
        .filter(|root| !root.is_empty())
        .map_or_else(|| PathBuf::from(r"C:\Windows"), PathBuf::from);
    let mut command = Command::new(root.join("System32").join(name));
    command.creation_flags(NO_CONSOLE_WINDOW);
    command
}

#[cfg(target_os = "macos")]
fn log_dir() -> Option<PathBuf> {
    std::env::var_os("HOME").map(|user| PathBuf::from(user).join("Library/Logs/LivePresenter"))
}

#[cfg(not(target_os = "macos"))]
fn log_dir() -> Option<PathBuf> {
    let set = |name| {
        std::env::var_os(name)
            .filter(|value| !value.is_empty())
            .map(PathBuf::from)
    };
    let base = if cfg!(windows) {
        set("LOCALAPPDATA")
    } else {
        set("XDG_STATE_HOME").or_else(|| set("HOME").map(|home| home.join(".local/state")))
    };
    base.map(|dir| dir.join(livepresenter_api::PRODUCT_NAME).join("Logs"))
}

fn engine_log() -> Option<std::fs::File> {
    let logs = log_dir()?;
    std::fs::create_dir_all(&logs).ok()?;
    std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(logs.join("engine.log"))
        .ok()
}

fn spawn_engine(program: &Path, home: &Path) -> Option<Child> {
    let (out, err) = match engine_log().and_then(|file| Some((file.try_clone().ok()?, file))) {
        Some((out, err)) => (Stdio::from(out), Stdio::from(err)),
        None => (Stdio::null(), Stdio::null()),
    };
    // The engine still stays offscreen when LIVEPRESENTER_HEADLESS is set.
    let mut engine = Command::new(program);
    engine
        .arg("--home")
        .arg(home)
        .arg("--audience-window")
        .stdin(Stdio::null())
        .stdout(out)
        .stderr(err);
    #[cfg(windows)]
    engine.creation_flags(NO_CONSOLE_WINDOW);
    match engine.spawn() {
        Ok(child) => Some(child),
        Err(error) => {
            log_start_failure(&format!("couldn't start {}: {error}", program.display()));
            None
        }
    }
}

fn clear_start_failure() {
    if let Ok(mut last) = LAST_FAILURE.lock() {
        *last = None;
    }
}

fn log_start_failure(line: &str) {
    let Ok(mut last) = LAST_FAILURE.lock() else {
        return;
    };
    let due = last
        .as_ref()
        .is_none_or(|(previous, at)| previous != line || at.elapsed() >= FAILURE_REPEAT);
    if due {
        log_line(line);
        *last = Some((line.to_owned(), std::time::Instant::now()));
    }
}

fn log_line(line: &str) {
    use std::io::Write as _;
    if let Some(mut log) = engine_log() {
        let _ = writeln!(log, "livepresenter-app: {line}");
    }
}
