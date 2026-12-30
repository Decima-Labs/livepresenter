use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock, PoisonError};
use std::time::{Duration, Instant};

use livepresenter_api::client::{Client, ClientError};

#[cfg(windows)]
use std::os::windows::process::CommandExt as _;

const ENGINE: &str = "livepresenterd";
const HELPERS: &str = "Helpers";
const WATCH: Duration = Duration::from_secs(1);
const SLOWEST: Duration = Duration::from_secs(8);
const FAILURE_REPEAT: Duration = Duration::from_secs(60);
const LOG_BYTES: u64 = 10_000_000;
const NOT_STOPPED: &str = "The screens couldn't be stopped; quit LivePresenter and open it again";
const NOT_SHIPPED: &str = "Quit LivePresenter and open it again";

#[cfg(windows)]
const NO_CONSOLE_WINDOW: u32 = 0x0800_0000;

static HELD: AtomicBool = AtomicBool::new(false);

static LAST_FAILURE: Mutex<Option<(String, Instant)>> = Mutex::new(None);

#[derive(Debug, Clone, Default, serde::Serialize)]
pub struct Notice {
    trouble: Option<String>,
    old: bool,
    #[serde(skip)]
    file: Option<PathBuf>,
}

static NOTICE: Mutex<Notice> = Mutex::new(Notice {
    trouble: None,
    old: false,
    file: None,
});

static WATCHER: OnceLock<std::thread::Thread> = OnceLock::new();

#[cfg_attr(
    not(target_os = "macos"),
    expect(
        dead_code,
        reason = "only a Mac holds the engine while an update installs"
    )
)]
pub fn hold_engine(held: bool) {
    HELD.store(held, Ordering::SeqCst);
}

pub fn notice() -> Notice {
    NOTICE
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .clone()
}

fn tell(notice: Notice) {
    *NOTICE.lock().unwrap_or_else(PoisonError::into_inner) = notice;
}

pub fn show_trouble(home: &Path) -> bool {
    let shown = notice().file.unwrap_or_else(|| home.to_path_buf());
    #[cfg(target_os = "macos")]
    {
        Command::new("/usr/bin/open")
            .arg("-R")
            .arg(shown)
            .status()
            .is_ok_and(|status| status.success())
    }
    #[cfg(target_os = "linux")]
    {
        let open = if shown.is_file() {
            shown.parent().unwrap_or(shown.as_path())
        } else {
            shown.as_path()
        };
        Command::new("xdg-open")
            .arg(open)
            .status()
            .is_ok_and(|status| status.success())
    }
    #[cfg(windows)]
    {
        let root = std::env::var_os("SystemRoot")
            .filter(|root| !root.is_empty())
            .map_or_else(|| PathBuf::from(r"C:\Windows"), PathBuf::from);
        let mut command = Command::new(root.join("explorer.exe"));
        command.raw_arg(format!("/select,\"{}\"", shown.display()));
        command.spawn().is_ok()
    }
}

fn engine_name() -> String {
    format!("{ENGINE}{}", std::env::consts::EXE_SUFFIX)
}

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
    let watch = std::thread::spawn(move || {
        let mut ours: Option<Started> = None;
        let mut wait = WATCH;
        let mut old = runs_replaced(&program, &home);
        let mut quiet_since: Option<Instant> = None;
        loop {
            if !HELD.load(Ordering::SeqCst) {
                let stopped = ours.as_mut().and_then(Started::stopped);
                if let Some(status) = stopped
                    && let Some(engine) = ours.take()
                    && !engine.answered
                {
                    tell(engine.trouble(&home, &status));
                    wait = (wait * 2).min(SLOWEST);
                }
                if !absent(&home) {
                    wait = WATCH;
                    if let Some(engine) = ours.as_mut() {
                        engine.answered = true;
                    }
                    tell(Notice {
                        old,
                        ..Notice::default()
                    });
                } else if ours.is_none() {
                    old = false;
                    match Started::spawn(&program, &home) {
                        Ok(engine) => {
                            clear_start_failure();
                            ours = Some(engine);
                        }
                        Err(error) => {
                            log_start_failure(&format!(
                                "couldn't start {}: {error}",
                                program.display()
                            ));
                            wait = (wait * 2).min(SLOWEST);
                            tell(Notice {
                                trouble: Some(format!(
                                    "part of LivePresenter is missing or damaged; install it again ({error})"
                                )),
                                ..Notice::default()
                            });
                        }
                    }
                }
                if !old || !crate::updates::clear(&home, false) {
                    quiet_since = None;
                } else if quiet_since.get_or_insert_with(Instant::now).elapsed()
                    >= crate::updates::quiet_for()
                {
                    let _ = tauri::async_runtime::block_on(crate::updates::stop_engine(&home));
                    quiet_since = None;
                }
            }
            std::thread::park_timeout(wait);
        }
    });
    let _ = WATCHER.set(watch.thread().clone());
}

fn runs_replaced(program: &Path, home: &Path) -> bool {
    #[cfg(target_os = "macos")]
    {
        use std::os::unix::fs::MetadataExt;
        let Some((pid, runs)) = running(home) else {
            return false;
        };
        let Ok(now) = std::fs::metadata(program) else {
            return false;
        };
        let Ok(open) = Command::new("/usr/sbin/lsof")
            .args(["-a", "-w", "-d", "txt", "-Fi", "-p", &pid])
            .output()
        else {
            return false;
        };
        let open = String::from_utf8_lossy(&open.stdout);
        let mut files = open.lines().filter_map(|line| line.strip_prefix('i'));
        let first = files.next();
        runs == program && first.is_some_and(|inode| inode != now.ino().to_string())
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (program, home);
        false
    }
}

pub fn engine_pid(home: &Path) -> Option<u32> {
    let text = std::fs::read(home.join(livepresenter_api::home::ENGINE_FILE)).ok()?;
    let engine: livepresenter_api::EngineFile = serde_json::from_slice(&text).ok()?;
    Some(engine.pid)
}

#[cfg_attr(
    not(target_os = "macos"),
    expect(
        dead_code,
        reason = "only a Mac checks whether the running engine was replaced"
    )
)]
fn running(home: &Path) -> Option<(String, PathBuf)> {
    let pid = engine_pid(home)?;
    let named = process_name(pid)?;
    Some((pid.to_string(), PathBuf::from(named)))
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
    let name = engine_name();
    let Some(pid) = engine_pid(home).filter(|pid| {
        process_name(*pid)
            .and_then(|named| Path::new(&named).file_name().map(std::ffi::OsStr::to_owned))
            .is_some_and(|named| same_name(&named, &name))
    }) else {
        if let Some(watch) = WATCHER.get() {
            watch.unpark();
        }
        return Ok(());
    };
    if kill(pid) {
        if let Some(watch) = WATCHER.get() {
            watch.unpark();
        }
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
    use rustix::process::{Pid, Signal, kill_process};

    i32::try_from(pid)
        .ok()
        .and_then(Pid::from_raw)
        .is_some_and(|pid| {
            matches!(
                kill_process(pid, Signal::KILL),
                Ok(()) | Err(rustix::io::Errno::SRCH)
            )
        })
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

fn log_dir() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        std::env::var_os("HOME").map(|user| PathBuf::from(user).join("Library/Logs/LivePresenter"))
    }
    #[cfg(not(target_os = "macos"))]
    {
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
}

fn clear_start_failure() {
    *LAST_FAILURE.lock().unwrap_or_else(PoisonError::into_inner) = None;
}

fn log_start_failure(line: &str) {
    let mut last = LAST_FAILURE.lock().unwrap_or_else(PoisonError::into_inner);
    let due = last
        .as_ref()
        .is_none_or(|(previous, at)| previous != line || at.elapsed() >= FAILURE_REPEAT);
    if due {
        log_line(line);
        *last = Some((line.to_owned(), Instant::now()));
    }
}

fn log_line(line: &str) {
    use std::io::Write as _;

    if let Some(log) = engine_log()
        && let Ok(mut file) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(log)
    {
        let _ = writeln!(file, "livepresenter-app: {line}");
    }
}

fn engine_log() -> Option<PathBuf> {
    let logs = log_dir()?;
    std::fs::create_dir_all(&logs).ok()?;
    Some(logs.join("engine.log"))
}

struct Started {
    child: Child,
    answered: bool,
    log: Option<PathBuf>,
    from: u64,
}

impl Started {
    fn spawn(program: &Path, home: &Path) -> std::io::Result<Self> {
        let log = engine_log();
        let size = |log: &PathBuf| std::fs::metadata(log).map_or(0, |file| file.len());
        if let Some(log) = log.as_ref().filter(|log| size(log) > LOG_BYTES) {
            let _ = std::fs::rename(log, log.with_file_name("engine.old.log"));
        }
        let from = log.as_ref().map_or(0, size);
        let open = |log: &PathBuf| {
            let mut options = std::fs::OpenOptions::new();
            options.create(true).append(true).open(log).ok()
        };
        let (out, err) = match log
            .as_ref()
            .and_then(open)
            .and_then(|file| Some((file.try_clone().ok()?, file)))
        {
            Some((out, err)) => (Stdio::from(out), Stdio::from(err)),
            None => (Stdio::null(), Stdio::null()),
        };
        let mut command = Command::new(program);
        command
            .arg("--home")
            .arg(home)
            .arg("--audience-window")
            .stdin(Stdio::null())
            .stdout(out)
            .stderr(err);
        #[cfg(windows)]
        command.creation_flags(NO_CONSOLE_WINDOW);
        let child = command.spawn()?;
        Ok(Self {
            child,
            answered: false,
            log,
            from,
        })
    }

    fn stopped(&mut self) -> Option<String> {
        match self.child.try_wait() {
            Ok(None) => None,
            Ok(Some(status)) => Some(status.to_string()),
            Err(error) => Some(error.to_string()),
        }
    }

    fn trouble(&self, home: &Path, status: &str) -> Notice {
        let said = self
            .log
            .as_ref()
            .and_then(|log| std::fs::read(log).ok())
            .and_then(|log| Some(log.get(usize::try_from(self.from).ok()?..)?.to_vec()))
            .unwrap_or_default();
        let said = format!("\n{}", String::from_utf8_lossy(&said));
        let error = said.rsplit_once("\nError: ").map_or("", |(_, error)| error);
        let error = error
            .replace(&format!("{}/", home.display()), "")
            .replace(&format!("{}\\", home.display()), "");
        let first = error.lines().next().unwrap_or_default();
        let named = first.split(' ').next().filter(|name| !name.is_empty());
        let file = named.map(|name| home.join(name)).filter(|at| at.exists());
        let why = if error.contains("(os error 28)") {
            "this computer's disk is full. Free some space and they start by themselves".to_owned()
        } else if first.contains("already serving") {
            "another copy of them is still running. Restart this computer".to_owned()
        } else if error.contains("a field or value isn't one the file can hold") {
            format!("{first}. If a newer LivePresenter saved it, update this one instead")
        } else if first.is_empty() {
            format!(
                "their engine stopped as it opened ({status}). Restart this computer, then install LivePresenter again if they still can't"
            )
        } else {
            first.to_owned()
        };
        Notice {
            trouble: Some(why),
            old: false,
            file,
        }
    }
}

#[cfg_attr(
    not(target_os = "macos"),
    expect(dead_code, reason = "only a Mac reads the app bundle")
)]
pub fn bundle_dir() -> Option<PathBuf> {
    #[cfg(target_os = "macos")]
    {
        crate::bundled::bundle_dir()
    }
    #[cfg(not(target_os = "macos"))]
    {
        None
    }
}

#[cfg_attr(
    not(target_os = "macos"),
    expect(dead_code, reason = "only a Mac reads the app bundle's version")
)]
pub fn version_of(app: &Path) -> Option<semver::Version> {
    #[cfg(target_os = "macos")]
    {
        crate::bundled::version_of(app)
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = app;
        None
    }
}
