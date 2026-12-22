//! How the verify loops drive the real UI without a window. Debug builds only, so a shipped app
//! never runs script it didn't bundle: each line written to the file `LIVEPRESENTER_APP_DRIVE`
//! names (a FIFO) runs in the web view, but for `:close`, which closes the window as its close
//! button does, and `drive_report` appends what the script saw to `LIVEPRESENTER_APP_DRIVE_OUT`.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::io::{BufRead, BufReader, Write};

pub const SCRIPT_ENV: &str = "LIVEPRESENTER_APP_DRIVE";
pub const REPORT_ENV: &str = "LIVEPRESENTER_APP_DRIVE_OUT";

/// A driven app keeps its web storage in memory, so a loop starts from none and leaves none behind
/// for the next loop or a developer's own run of the same build.
pub fn driven() -> bool {
    std::env::var_os(SCRIPT_ENV).is_some()
}

/// The window size a driven app opens at, as `WIDTHxHEIGHT` in points, so a loop sees the layout
/// an operator gets in a narrower or wider window than the default.
pub const SIZE_ENV: &str = "LIVEPRESENTER_APP_SIZE";

pub fn size() -> Option<(f64, f64)> {
    if !driven() {
        return None;
    }
    let size = std::env::var(SIZE_ENV).ok()?;
    let (width, height) = size.split_once('x')?;
    Some((width.parse().ok()?, height.parse().ok()?))
}

/// Runs before the page's own scripts, so an error that stops one, such as a syntax error that
/// leaves the UI dead, reaches the loop's report rather than only the web inspector.
pub const CATCH_ERRORS: &str = r#"(() => {
  const report = (error) => window.__TAURI_INTERNALS__.invoke("drive_report", { line: JSON.stringify({ tag: "page-error", error }) });
  window.addEventListener("error", (e) => report(`${e.message} at ${e.filename}:${e.lineno}`));
  window.addEventListener("unhandledrejection", (e) => report(`unhandled rejection: ${e.reason} at ${e.reason?.stack ?? "?"}`));
})();"#;

pub fn start(window: tauri::WebviewWindow) {
    let Some(path) = std::env::var_os(SCRIPT_ENV) else {
        return;
    };
    std::thread::spawn(move || {
        let Ok(file) = std::fs::File::open(path) else {
            return;
        };
        for line in BufReader::new(file).lines().map_while(Result::ok) {
            let done = if line == ":close" {
                window.close()
            } else {
                window.eval(&line)
            };
            if done.is_err() {
                return;
            }
        }
    });
}

#[tauri::command]
pub fn drive_report(line: String) -> Result<(), String> {
    let path = std::env::var_os(REPORT_ENV).ok_or("no report file")?;
    let mut file = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(path)
        .map_err(|error| error.to_string())?;
    writeln!(
        file,
        "{}",
        line.replace(['\n', '\r', '\u{2028}', '\u{2029}'], " ")
    )
    .map_err(|error| error.to_string())
}
