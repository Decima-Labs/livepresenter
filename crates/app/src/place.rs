//! The playlist place the live item went up from, kept in the engine's home beside the volunteer
//! lock, so an app quit by accident mid-service still runs on through the playlist when it opens
//! again. Web storage isn't used for it: a loop's app keeps none across a restart, so it couldn't
//! be proven there.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

use crate::engine::Engine;

const FILE: &str = "playlist-place.json";

#[derive(Serialize, Deserialize)]
pub struct Place {
    playlist: String,
    at: usize,
    key: String,
    item: Option<String>,
}

fn path(engine: &Engine) -> Result<PathBuf, String> {
    Ok(engine.home().ok_or("no engine home")?.join(FILE))
}

/// The place kept last, or none when there's none or it can't be read.
#[tauri::command]
pub fn place_get(engine: tauri::State<'_, Engine>) -> Option<Place> {
    serde_json::from_slice(&std::fs::read(path(&engine).ok()?).ok()?).ok()
}

/// Keeps `place`, or forgets it when there's none. A sync command, so the main thread writes
/// places in the order the app sets them.
#[tauri::command]
pub fn place_set(engine: tauri::State<'_, Engine>, place: Option<Place>) -> Result<(), String> {
    let path = path(&engine)?;
    let Some(place) = place else {
        return match std::fs::remove_file(&path) {
            Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(error.to_string()),
            _ => Ok(()),
        };
    };
    let fresh = path.with_extension("json.new");
    std::fs::write(
        &fresh,
        serde_json::to_vec(&place).map_err(|error| error.to_string())?,
    )
    .and_then(|()| std::fs::rename(&fresh, &path))
    .map_err(|error| error.to_string())
}
