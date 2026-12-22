//! What the app does only when it runs from LivePresenter.app: start the engine that ships beside
//! it, and link the command-line tool onto the PATH.

use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::atomic::{AtomicBool, Ordering};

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
const WATCH: std::time::Duration = std::time::Duration::from_secs(1);

/// Set while an update replaces the app, so the watch doesn't start the old engine again.
static HELD: AtomicBool = AtomicBool::new(false);

pub fn hold_engine(held: bool) {
    HELD.store(held, Ordering::SeqCst);
}

/// Starts the bundled engine on `home`, off the main thread, unless one already answers there, and
/// starts it again whenever it stops while the app runs, so a crashed or killed engine is back on
/// the audience screens in seconds rather than once someone thinks to quit and reopen the app.
/// It keeps running after the app quits, so closing the operator window never blanks the
/// audience screens.
pub fn start_engine(home: Option<PathBuf>) {
    let (Some(dir), Some(home)) = (bundle_dir(), home) else {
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
                ours = absent(&home).then(|| spawn_engine(&dir, &home)).flatten();
            }
            std::thread::sleep(WATCH);
        }
    });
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
    let Some(pid) = std::fs::read(home.join(livepresenter_api::home::ENGINE_FILE))
        .ok()
        .and_then(|text| serde_json::from_slice::<livepresenter_api::EngineFile>(&text).ok())
        .map(|engine| engine.pid.to_string())
    else {
        return Ok(());
    };
    let named = Command::new("/bin/ps")
        .args(["-o", "comm=", "-p", &pid])
        .output()
        .map_or_else(
            |_| String::new(),
            |out| String::from_utf8_lossy(&out.stdout).trim().to_owned(),
        );
    if Path::new(&named).file_name() != Some("livepresenterd".as_ref()) {
        return Ok(());
    }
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

fn spawn_engine(dir: &Path, home: &Path) -> Option<Child> {
    let log = std::env::var_os("HOME")
        .map(|user| PathBuf::from(user).join("Library/Logs/LivePresenter"))
        .and_then(|logs| {
            std::fs::create_dir_all(&logs).ok()?;
            std::fs::OpenOptions::new()
                .create(true)
                .append(true)
                .open(logs.join("engine.log"))
                .ok()
        });
    let (out, err) = match log.and_then(|file| Some((file.try_clone().ok()?, file))) {
        Some((out, err)) => (Stdio::from(out), Stdio::from(err)),
        None => (Stdio::null(), Stdio::null()),
    };
    // The engine still stays offscreen when LIVEPRESENTER_HEADLESS is set.
    Command::new(engine_program(dir))
        .arg("--home")
        .arg(home)
        .arg("--audience-window")
        .stdin(Stdio::null())
        .stdout(out)
        .stderr(err)
        .spawn()
        .ok()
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
