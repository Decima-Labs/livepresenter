//! The layout editor's way to the engine: the stored layouts, saving and deleting one, and the
//! engine's own drawing of a layout that isn't saved yet.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use livepresenter_api::layouts::{Layout, LayoutList, LayoutPreview};
use livepresenter_api::library::LayoutId;

use crate::engine::{Engine, Fault};

#[tauri::command(async)]
pub fn layouts(engine: tauri::State<'_, Engine>) -> Result<LayoutList, Fault> {
    Ok(engine.client()?.layouts()?)
}

/// Stores `layout`: it replaces the stored layout with its id, or is added when there is none.
#[tauri::command(async)]
pub fn layout_save(engine: tauri::State<'_, Engine>, layout: Layout) -> Result<Layout, Fault> {
    let client = engine.client()?;
    let stored = client
        .layouts()?
        .layouts
        .iter()
        .any(|known| known.id == layout.id);
    Ok(if stored {
        client.layout_update(&layout)?
    } else {
        client.layout_add(&layout)?
    })
}

#[tauri::command(async)]
pub fn layout_delete(engine: tauri::State<'_, Engine>, id: LayoutId) -> Result<Layout, Fault> {
    Ok(engine.client()?.layout_delete(&id)?)
}

/// The layout drawn as the audience would see it, as PNG bytes like `frame`.
#[tauri::command(async)]
pub fn layout_preview(
    engine: tauri::State<'_, Engine>,
    preview: LayoutPreview,
) -> Result<tauri::ipc::Response, Fault> {
    Ok(tauri::ipc::Response::new(
        engine.client()?.layout_preview(&preview)?,
    ))
}
