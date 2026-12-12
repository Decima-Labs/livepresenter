//! Off a Mac the app doesn't update itself yet: there's no signed installer to swap in, so the
//! status says so and nothing is checked or downloaded.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use serde::Serialize;
use tauri::AppHandle;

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
