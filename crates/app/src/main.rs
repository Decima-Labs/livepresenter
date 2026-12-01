#![forbid(unsafe_code)]
#![cfg_attr(not(debug_assertions), windows_subsystem = "windows")]
//! The operator's window. For now it only shows the product name; it will drive the engine
//! through the API in `crates/api`.

fn main() -> Result<(), tauri::Error> {
    #[expect(
        clippy::disallowed_methods,
        reason = "tauri's generated context calls process::exit"
    )]
    let context = tauri::generate_context!();
    tauri::Builder::default()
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
            }
            Ok(())
        })
        .run(context)
}
