#![forbid(unsafe_code)]
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! The operator's window. It drives the engine only through the public API in `crates/api`.

#[cfg(target_os = "macos")]
mod bundled;
#[cfg(debug_assertions)]
mod drive;
mod engine;
mod layouts;
mod lock;
mod looks;
mod place;
mod stage_layouts;
#[cfg(target_os = "macos")]
mod updates;
#[cfg(not(target_os = "macos"))]
#[path = "updates_elsewhere.rs"]
mod updates;

use tauri::Manager as _;

// One list of commands; a debug build adds the loops' drive report to it.
macro_rules! handler {
    ($($extra:path),*) => {
        tauri::generate_handler![
            $($extra,)*
            engine::live,
            engine::engine_restarts,
            engine::engine_restart,
            engine::engine_notice,
            engine::engine_trouble_show,
            lock::lock_state,
            lock::lock_set,
            lock::lock_open,
            place::place_get,
            place::place_set,
            engine::open_link,
            engine::ndi,
            engine::ndi_choose,
            engine::record,
            engine::record_start,
            engine::record_stop,
            engine::record_folder_set,
            engine::stream,
            engine::stream_set,
            engine::stream_forget,
            engine::stream_start,
            engine::stream_stop,
            engine::inputs,
            engine::camera_access,
            engine::camera_ask,
            engine::audio_outputs,
            engine::audio_output_choose,
            engine::screen_displays,
            engine::screen_display_choose,
            engine::audio_play,
            engine::audio_status,
            engine::audio_stop,
            engine::audio_pause,
            engine::media_volume,
            engine::media_folder,
            engine::media_rename,
            engine::media_swap,
            engine::media_delete,
            engine::library_uses,
            engine::media_settings,
            engine::outputs,
            engine::decklink,
            engine::decklink_audience,
            engine::decklink_overlay,
            engine::app_version,
            engine::remotes,
            engine::network_on,
            engine::network_off,
            engine::phone_on,
            engine::phone_off,
            engine::phone_status,
            engine::phone_pair,
            engine::phone_revoke,
            engine::remote_add,
            engine::remote_revoke,
            engine::midi,
            engine::singer,
            engine::singer_choose,
            engine::singer_heard,
            engine::singer_switch,
            engine::follow,
            engine::follow_set,
            engine::follow_stop,
            engine::follow_take_over,
            engine::follow_resume,
            engine::midi_set,
            engine::send,
            engine::screen_pattern,
            engine::stage_preview,
            engine::screens_identify,
            engine::themes,
            engine::theme_starters,
            engine::fonts,
            engine::theme_file,
            engine::theme_add,
            engine::theme_update,
            engine::theme_delete,
            engine::messages,
            engine::timers,
            engine::macros,
            engine::macro_add,
            engine::macro_update,
            engine::macro_delete,
            engine::macro_restore,
            engine::settings,
            engine::settings_change,
            engine::usage,
            engine::backups,
            engine::backup_restore,
            engine::planning_center,
            engine::planning_center_connect,
            engine::planning_center_disconnect,
            engine::planning_center_live,
            engine::planning_center_plans,
            engine::planning_center_import,
            engine::planning_center_fill,
            engine::planning_center_links,
            engine::usage_report,
            engine::save_report,
            engine::sync_status,
            engine::sync_create,
            engine::pick_folder,
            engine::pick_record_folder,
            engine::sync_places,
            engine::pick_picture_folder,
            engine::pick_propresenter_folder,
            engine::propresenter_folders,
            engine::propresenter_bring,
            engine::propresenter_bring_progress,
            engine::propresenter_bring_cancel,
            engine::picture_folder,
            engine::media_folder_import,
            engine::sync_join,
            engine::sync_now,
            engine::sync_code,
            engine::sync_leave,
            engine::songs,
            engine::song,
            engine::playlists,
            engine::playlist_create,
            engine::message_add,
            engine::message_delete,
            engine::message_restore,
            engine::message_update,
            engine::timer_add,
            engine::timer_message,
            engine::timer_delete,
            engine::timer_restore,
            engine::timer_update,
            engine::playlist_add,
            engine::playlist_remove,
            engine::playlist_replace,
            engine::playlist_theme,
            engine::playlist_move,
            engine::playlist_folder,
            engine::playlist_rename,
            engine::playlist_delete,
            engine::playlist_restore,
            engine::bibles,
            engine::bible_lookup,
            engine::bible_search,
            engine::media,
            engine::missing_media,
            engine::slides,
            engine::frame,
            engine::media_thumbnail,
            engine::stage_frame,
            engine::stream_frame,
            engine::song_file,
            engine::song_file_import,
            engine::media_file_import,
            engine::bundle_import,
            engine::media_file_chunk,
            engine::song_replace,
            engine::song_delete,
            engine::song_restore,
            engine::song_new,
            engine::song_find,
            engine::song_duplicates,
            engine::song_merge,
            engine::song_merge_undo,
            engine::import_limits,
            engine::bible_file_import,
            layouts::layouts,
            layouts::layout_save,
            layouts::layout_delete,
            layouts::layout_preview,
            stage_layouts::stage_layouts,
            stage_layouts::stage_layout_save,
            stage_layouts::stage_layout_delete,
            looks::looks,
            looks::look_save,
            looks::look_delete,
            updates::update_status,
            updates::update_check,
            updates::update_install,
            updates::update_put_off,
            updates::update_quit,
        ]
    };
}

fn main() -> Result<(), tauri::Error> {
    #[expect(
        clippy::disallowed_methods,
        reason = "tauri's generated context calls process::exit"
    )]
    #[cfg_attr(
        not(target_os = "macos"),
        expect(unused_mut, reason = "only a Mac sets the version from its bundle")
    )]
    let mut context = tauri::generate_context!();
    // The bundle's Info.plist holds the full version, a beta's included, which the updater compares
    #[cfg(target_os = "macos")]
    if let Some(version) = bundled::bundle_version() {
        context.package_info_mut().version = version;
    }
    let engine = engine::Engine::from_env();
    #[cfg(target_os = "macos")]
    bundled::start_engine(engine.home());
    let builder = tauri::Builder::default()
        .plugin(tauri_plugin_updater::Builder::new().build())
        .manage(engine)
        .manage(engine::Bringing::default())
        .manage(updates::Updates::default());
    #[cfg(debug_assertions)]
    let builder = builder.invoke_handler(lock::guarded(handler!(drive::drive_report)));
    #[cfg(not(debug_assertions))]
    let builder = builder.invoke_handler(lock::guarded(handler!()));
    builder
        .setup(setup)
        .on_window_event(|window, event| {
            if let tauri::WindowEvent::CloseRequested { api, .. } = event
                && updates::holds_quit(window.app_handle())
            {
                api.prevent_close();
            }
        })
        .run(context)
}

fn setup(app: &mut tauri::App) -> Result<(), Box<dyn std::error::Error>> {
    let headless = std::env::var_os(livepresenter_api::HEADLESS_ENV)
        .is_some_and(|value| !value.is_empty() && value != "0");
    #[cfg(target_os = "macos")]
    if headless {
        app.set_activation_policy(tauri::ActivationPolicy::Prohibited);
    }
    #[cfg(target_os = "macos")]
    bundled::add_menu(app)?;
    let title = format!("{} · Operator", livepresenter_api::PRODUCT_NAME);
    let mut config = app
        .config()
        .app
        .windows
        .iter()
        .find(|window| window.label == "main")
        .ok_or("tauri.conf.json has no main window")?
        .clone();
    #[cfg(debug_assertions)]
    {
        config.incognito = drive::driven();
        if let Some((width, height)) = drive::size() {
            config.width = width;
            config.height = height;
        }
    }
    let builder = tauri::WebviewWindowBuilder::from_config(app.handle(), &config)?;
    #[cfg(debug_assertions)]
    let builder = if drive::driven() {
        builder.initialization_script(drive::CATCH_ERRORS)
    } else {
        builder
    };
    let window = builder.build()?;
    window.set_title(&title)?;
    if !headless {
        window.show()?;
    }
    #[cfg(debug_assertions)]
    drive::start(window);
    updates::start(app.handle());
    Ok(())
}
