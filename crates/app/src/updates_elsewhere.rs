//! Off a Mac the app doesn't update itself yet: there's no signed installer to swap in, so the
//! status says so and nothing is checked or downloaded.

use serde::Serialize;
use tauri::AppHandle;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize)]
#[serde(tag = "state", rename_all = "snake_case")]
pub enum Status {
    #[default]
    Unavailable,
}

#[derive(Default)]
pub struct Updates;

pub fn start(_app: &AppHandle) {}

pub async fn check(_app: &AppHandle, _asked: bool) {}

#[tauri::command]
pub fn update_status(_updates: tauri::State<'_, Updates>) -> Status {
    Status::Unavailable
}

#[tauri::command]
pub fn update_check(_app: AppHandle) {}

#[tauri::command]
pub fn update_install(_app: AppHandle) {}
