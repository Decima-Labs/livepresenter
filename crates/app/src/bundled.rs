//! What the app does only when it runs from LivePresenter.app: start the engine that ships beside
//! it, and link the command-line tool onto the PATH.

use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Mutex, OnceLock, PoisonError};
use std::time::{Duration, Instant};

use livepresenter_api::client::{Client, ClientError};
use tauri::Manager;

pub const INSTALL_CLI: &str = "install-cli";
const SHORTCUTS: &str = "shortcuts";
const PROPRESENTER: &str = "propresenter";
const DUPLICATES: &str = "duplicates";
const WELCOME: &str = "welcome";
const QUIT: &str = "quit";

/// The app's `Contents/MacOS` folder, when it runs from an app bundle.
pub fn bundle_dir() -> Option<PathBuf> {
    let program = std::env::current_exe().ok()?.canonicalize().ok()?;
    let dir = program.parent()?;
    dir.ends_with("Contents/MacOS").then(|| dir.to_path_buf())
}

/// The full version an app bundle says it is, such as 0.2.0-beta.1, from its Info.plist.
pub fn version_of(app: &Path) -> Option<semver::Version> {
    plist::Value::from_file(app.join("Contents/Info.plist"))
        .ok()?
        .into_dictionary()?
        .get(VERSION_KEY)?
        .as_string()?
        .parse()
        .ok()
}

/// This app's version, when it runs from a bundle.
pub fn bundle_version() -> Option<semver::Version> {
    version_of(bundle_dir()?.parent()?.parent()?)
}

/// The Info.plist key scripts/assemble-app.sh writes the full version under, as
/// `CFBundleShortVersionString` holds only numbers.
const VERSION_KEY: &str = "LivePresenterVersion";

/// How often the app looks for its engine while it runs.
const WATCH: Duration = Duration::from_secs(1);
/// The longest wait between tries at an engine that can't start.
const SLOWEST: Duration = Duration::from_secs(8);
/// How large the engine's log grows before the next start sets it aside.
const LOG_BYTES: u64 = 10_000_000;

/// Set while an update replaces the app, so the watch doesn't start the old engine again.
static HELD: AtomicBool = AtomicBool::new(false);

pub fn hold_engine(held: bool) {
    HELD.store(held, Ordering::SeqCst);
}

/// What the operator needs to know of the engine the app keeps: why it can't start and what to do,
/// or that it is still the one from before the app was replaced.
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

/// The watch, which Restart wakes from the wait between tries.
static WATCHER: OnceLock<std::thread::Thread> = OnceLock::new();

pub fn notice() -> Notice {
    NOTICE
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .clone()
}

fn tell(notice: Notice) {
    *NOTICE.lock().unwrap_or_else(PoisonError::into_inner) = notice;
}

/// Shows the file that keeps the engine from starting in the Finder, or else its library folder.
pub fn show_trouble(home: &Path) -> bool {
    let shown = notice().file.unwrap_or_else(|| home.to_path_buf());
    let opened = Command::new("/usr/bin/open").arg("-R").arg(shown).status();
    opened.is_ok_and(|status| status.success())
}

/// Starts the bundled engine on `home`, off the main thread, unless one already answers there, and
/// starts it again whenever it stops while the app runs, so a crashed or killed engine is back on
/// the audience screens in seconds rather than once someone thinks to quit and reopen the app.
/// It keeps running after the app quits, so closing the operator window never blanks the
/// audience screens; one still running from before the app was replaced gives way to the new one
/// once nothing is on the screens and every output is off.
pub fn start_engine(home: Option<PathBuf>) {
    let (Some(dir), Some(home)) = (bundle_dir(), home) else {
        return;
    };
    let watch = std::thread::spawn(move || {
        let mut ours: Option<Started> = None;
        let mut wait = WATCH;
        let mut old = runs_replaced(&dir, &home);
        let mut quiet_since: Option<Instant> = None;
        loop {
            if !HELD.load(Ordering::SeqCst) {
                // An engine this app started is reaped once it dies, as a zombie would still look alive.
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
                    match Started::spawn(&dir, &home) {
                        Ok(engine) => ours = Some(engine),
                        Err(error) => tell(Notice {
                            trouble: Some(format!(
                                "part of LivePresenter is missing or damaged; install it again ({error})"
                            )),
                            ..Notice::default()
                        }),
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

/// Whether the engine on `home` was started from this app before another version took its place:
/// it runs from the same path, but not the file there now.
fn runs_replaced(dir: &Path, home: &Path) -> bool {
    use std::os::unix::fs::MetadataExt;
    let program = engine_program(dir);
    let Some((pid, runs)) = running(home) else {
        return false;
    };
    let Ok(now) = std::fs::metadata(&program) else {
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

/// The pid the engine file on `home` names, new each time an engine starts.
pub fn engine_pid(home: &Path) -> Option<u32> {
    let text = std::fs::read(home.join(livepresenter_api::home::ENGINE_FILE)).ok()?;
    let engine: livepresenter_api::EngineFile = serde_json::from_slice(&text).ok()?;
    Some(engine.pid)
}

/// The pid the engine file on `home` names and the program that pid runs.
fn running(home: &Path) -> Option<(String, PathBuf)> {
    let pid = engine_pid(home)?.to_string();
    let listed = Command::new("/bin/ps")
        .args(["-o", "comm=", "-p", &pid])
        .output()
        .ok()?;
    let program = PathBuf::from(String::from_utf8_lossy(&listed.stdout).trim());
    Some((pid, program))
}

/// Whether no engine answers on `home`.
pub fn absent(home: &Path) -> bool {
    matches!(
        Client::from_home(home, None).and_then(|client| client.health()),
        Err(ClientError::NotRunning { .. }
            | ClientError::Stale { .. }
            | ClientError::EngineFile { .. })
    )
}

/// Stops the engine on `home` that no longer answers, as one stuck would, so the watch starts it
/// again within a second and it puts back what the screens showed. Only the engine LivePresenter
/// ships is stopped, never another program that has since taken its pid.
pub fn restart_engine(home: &Path) -> Result<(), String> {
    if bundle_dir().is_none() {
        return Err("Quit LivePresenter and open it again".to_owned());
    }
    let Some((pid, _)) =
        running(home).filter(|(_, runs)| runs.file_name() == Some("livepresenterd".as_ref()))
    else {
        if let Some(watch) = WATCHER.get() {
            watch.unpark();
        }
        return Ok(());
    };
    match Command::new("/bin/kill").args(["-KILL", &pid]).status() {
        Ok(status) if status.success() => Ok(()),
        _ => {
            Err("The screens couldn't be stopped; quit LivePresenter and open it again".to_owned())
        }
    }
}

/// The bundled engine, in `Contents/Helpers` with the FFmpeg and DeckLink shim it runs. In
/// `Contents/MacOS` macOS would list it as the app it shares the bundle with, a regular app, and
/// flash a second LivePresenter in the Dock each time it starts.
fn engine_program(dir: &Path) -> PathBuf {
    dir.with_file_name("Helpers").join("livepresenterd")
}

fn engine_log() -> Option<PathBuf> {
    let logs = PathBuf::from(std::env::var_os("HOME")?).join("Library/Logs/LivePresenter");
    std::fs::create_dir_all(&logs).ok()?;
    Some(logs.join("engine.log"))
}

/// An engine this app started, and where its part of the log begins.
struct Started {
    child: Child,
    answered: bool,
    log: Option<PathBuf>,
    from: u64,
}

impl Started {
    fn spawn(dir: &Path, home: &Path) -> std::io::Result<Self> {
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
        // The engine still stays offscreen when LIVEPRESENTER_HEADLESS is set.
        let child = Command::new(engine_program(dir))
            .arg("--home")
            .arg(home)
            .arg("--audience-window")
            .stdin(Stdio::null())
            .stdout(out)
            .stderr(err)
            .spawn()?;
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

    /// Why it stopped before the screens were up, from the error it logged last, in words for
    /// whoever is at the Mac.
    fn trouble(&self, home: &Path, status: &str) -> Notice {
        let said = self
            .log
            .as_ref()
            .and_then(|log| std::fs::read(log).ok())
            .and_then(|log| Some(log.get(usize::try_from(self.from).ok()?..)?.to_vec()))
            .unwrap_or_default();
        let said = format!("\n{}", String::from_utf8_lossy(&said));
        let error = said.rsplit_once("\nError: ").map_or("", |(_, error)| error);
        let error = error.replace(&format!("{}/", home.display()), "");
        let first = error.lines().next().unwrap_or_default();
        let named = first.split(' ').next().filter(|name| !name.is_empty());
        let file = named.map(|name| home.join(name)).filter(|at| at.exists());
        let why = if error.contains("(os error 28)") {
            "this Mac's disk is full. Free some space and they start by themselves".to_owned()
        } else if first.contains("already serving") {
            "another copy of them is still running. Restart this Mac".to_owned()
        } else if error.contains("a field or value isn't one the file can hold") {
            format!("{first}. If a newer LivePresenter saved it, update this one instead")
        } else if first.is_empty() {
            format!(
                "their engine stopped as it opened ({status}). Restart this Mac, then install LivePresenter again if they still can't"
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

/// Adds Install Command-Line Tool… to the app menu and has its Quit offer a waiting update, a Library menu with Find Duplicate Songs…, and
/// Welcome and Screen Setup, Keyboard Shortcuts, Coming from ProPresenter and Check for Updates…
/// to the Help menu, when the app runs from a bundle.
pub fn add_menu(app: &tauri::App) -> tauri::Result<()> {
    if bundle_dir().is_none() {
        return Ok(());
    }
    let menu = tauri::menu::Menu::default(app.handle())?;
    let item = tauri::menu::MenuItem::with_id(
        app,
        INSTALL_CLI,
        "Install Command-Line Tool…",
        true,
        None::<&str>,
    )?;
    if let Some(tauri::menu::MenuItemKind::Submenu(first)) = menu.items()?.first() {
        first.insert(&item, 1)?;
        first.remove_at(first.items()?.len().saturating_sub(1))?;
        first.append(&tauri::menu::MenuItem::with_id(
            app,
            QUIT,
            "Quit LivePresenter",
            true,
            Some("CmdOrCtrl+Q"),
        )?)?;
    }
    let welcome = tauri::menu::MenuItem::with_id(
        app,
        WELCOME,
        "Welcome and Screen Setup…",
        true,
        None::<&str>,
    )?;
    let shortcuts =
        tauri::menu::MenuItem::with_id(app, SHORTCUTS, "Keyboard Shortcuts", true, None::<&str>)?;
    let updates = tauri::menu::MenuItem::with_id(
        app,
        crate::updates::CHECK,
        "Check for Updates…",
        true,
        None::<&str>,
    )?;
    let propresenter = tauri::menu::MenuItem::with_id(
        app,
        PROPRESENTER,
        "Coming from ProPresenter",
        true,
        None::<&str>,
    )?;
    let duplicates = tauri::menu::MenuItem::with_id(
        app,
        DUPLICATES,
        "Find Duplicate Songs…",
        true,
        None::<&str>,
    )?;
    let library = tauri::menu::Submenu::with_items(app, "Library", true, &[&duplicates])?;
    let mut before_window = None;
    for (at, submenu) in menu.items()?.iter().enumerate() {
        if let tauri::menu::MenuItemKind::Submenu(window) = submenu
            && window.text()? == "Window"
        {
            before_window = Some(at);
        }
    }
    match before_window {
        Some(at) => menu.insert(&library, at)?,
        None => menu.append(&library)?,
    }
    for submenu in menu.items()? {
        if let tauri::menu::MenuItemKind::Submenu(help) = submenu
            && help.text()? == "Help"
        {
            help.append(&welcome)?;
            help.append(&shortcuts)?;
            help.append(&propresenter)?;
            help.append(&updates)?;
        }
    }
    app.set_menu(menu)?;
    app.on_menu_event(|app, event| {
        if event.id() == INSTALL_CLI {
            tauri::async_runtime::spawn(install_cli());
        } else if event.id() == crate::updates::CHECK {
            let app = app.clone();
            tauri::async_runtime::spawn(async move { crate::updates::check(&app, true).await });
        } else if event.id() == QUIT {
            if !crate::updates::holds_quit(app) {
                app.exit(0);
            }
        } else if event.id() == PROPRESENTER {
            let _ = crate::engine::open_link(crate::engine::Link::Propresenter);
        } else if let Some(window) = app.get_webview_window("main") {
            if event.id() == WELCOME {
                let _ = window.eval("openWelcome()");
            } else if event.id() == SHORTCUTS {
                let _ = window.eval("openShortcuts()");
            } else if event.id() == DUPLICATES {
                let _ = window.eval("openDuplicates()");
            }
        }
    });
    Ok(())
}

/// Runs the bundled `livepresenter install`, asking for an administrator when /usr/local/bin
/// needs one, and says how it went.
async fn install_cli() {
    let Some(dir) = bundle_dir() else { return };
    let cli = dir.join("livepresenter");
    let said = tauri::async_runtime::spawn_blocking(move || run_install(&cli))
        .await
        .unwrap_or_else(|error| Err(error.to_string()));
    let (level, title, text) = match said {
        Ok(()) => (
            rfd::MessageLevel::Info,
            "Command-line tool installed",
            "Type livepresenter or lp in Terminal to drive LivePresenter.".to_owned(),
        ),
        Err(why) => (
            rfd::MessageLevel::Warning,
            "Couldn't install the command-line tool",
            why,
        ),
    };
    rfd::AsyncMessageDialog::new()
        .set_level(level)
        .set_title(title)
        .set_description(text)
        .show()
        .await;
}

fn run_install(cli: &Path) -> Result<(), String> {
    match Command::new(cli).arg("install").output() {
        Ok(done) if done.status.success() => Ok(()),
        Ok(done) => {
            let why = String::from_utf8_lossy(&done.stderr).trim().to_owned();
            if why.contains("you can't write to") {
                as_administrator(cli)
            } else {
                Err(why)
            }
        }
        Err(error) => Err(format!("couldn't run {}: {error}", cli.display())),
    }
}

fn as_administrator(cli: &Path) -> Result<(), String> {
    let quoted = cli
        .to_str()
        .ok_or("the app's folder isn't valid text")?
        .replace('\'', "'\\''");
    let script = format!(
        "do shell script \"'{}' install\" with administrator privileges",
        quoted.replace('\\', "\\\\").replace('"', "\\\"")
    );
    match Command::new("/usr/bin/osascript")
        .arg("-e")
        .arg(script)
        .output()
    {
        Ok(done) if done.status.success() => Ok(()),
        Ok(done) => Err(String::from_utf8_lossy(&done.stderr).trim().to_owned()),
        Err(error) => Err(format!("couldn't ask for an administrator: {error}")),
    }
}
