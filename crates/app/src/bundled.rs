//! What the app does only when it runs from LivePresenter.app: link the command-line tool onto the
//! PATH and add its menus.

use std::path::{Path, PathBuf};
use std::process::Command;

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
