#![forbid(unsafe_code)]
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! The operator's window. It drives the engine only through the public API in `crates/api`.

#[cfg(debug_assertions)]
mod drive;
mod engine;
mod layouts;

fn main() -> Result<(), tauri::Error> {
    #[expect(
        clippy::disallowed_methods,
        reason = "tauri's generated context calls process::exit"
    )]
    let context = tauri::generate_context!();
    let builder = tauri::Builder::default().manage(engine::Engine::from_env());
    #[cfg(debug_assertions)]
    let builder = builder.invoke_handler(tauri::generate_handler![
        engine::live,
        engine::remotes,
        engine::remote_add,
        engine::remote_revoke,
        engine::send,
        engine::themes,
        engine::messages,
        engine::timers,
        engine::macros,
        engine::usage,
        engine::sync_status,
        engine::sync_create,
        engine::pick_folder,
        engine::sync_join,
        engine::sync_now,
        engine::sync_code,
        engine::sync_leave,
        engine::songs,
        engine::playlists,
        engine::bibles,
        engine::media,
        engine::slides,
        engine::frame,
        engine::stage_frame,
        engine::stream_frame,
        engine::song_file,
        engine::song_file_import,
        engine::media_file_import,
        engine::media_file_chunk,
        engine::song_replace,
        engine::import_limits,
        drive::drive_report,
        layouts::layouts,
        layouts::layout_save,
        layouts::layout_delete,
        layouts::layout_preview
    ]);
    #[cfg(not(debug_assertions))]
    let builder = builder.invoke_handler(tauri::generate_handler![
        engine::live,
        engine::remotes,
        engine::remote_add,
        engine::remote_revoke,
        engine::send,
        engine::themes,
        engine::messages,
        engine::timers,
        engine::macros,
        engine::usage,
        engine::sync_status,
        engine::sync_create,
        engine::pick_folder,
        engine::sync_join,
        engine::sync_now,
        engine::sync_code,
        engine::sync_leave,
        engine::songs,
        engine::playlists,
        engine::bibles,
        engine::media,
        engine::slides,
        engine::frame,
        engine::stage_frame,
        engine::stream_frame,
        engine::song_file,
        engine::song_file_import,
        engine::media_file_import,
        engine::media_file_chunk,
        engine::song_replace,
        engine::import_limits,
        layouts::layouts,
        layouts::layout_save,
        layouts::layout_delete,
        layouts::layout_preview
    ]);
    builder
        .setup(|app| {
            let headless = std::env::var_os(livepresenter_api::HEADLESS_ENV)
                .is_some_and(|value| !value.is_empty() && value != "0");
            #[cfg(target_os = "macos")]
            if headless {
                app.set_activation_policy(tauri::ActivationPolicy::Prohibited);
            }
            let title = format!("{} · Operator", livepresenter_api::PRODUCT_NAME);
            if let Some(window) = tauri::Manager::get_webview_window(app, "main") {
                window.set_title(&title)?;
                if !headless {
                    window.show()?;
                }
                #[cfg(debug_assertions)]
                drive::start(window);
            }
            Ok(())
        })
        .run(context)
}
