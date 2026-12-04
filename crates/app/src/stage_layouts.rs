//! The stage layout editor's way to the engine: the stored stage layouts, saving and deleting one.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use livepresenter_api::library::StageLayoutId;
use livepresenter_api::stage_layouts::{STAGE_LAYOUTS_MAX, StageLayout, StageLayoutList};

use crate::engine::{Engine, Fault};
use crate::layouts::{fits, free_id, parse, refused};

#[tauri::command(async)]
pub fn stage_layouts(engine: tauri::State<'_, Engine>) -> Result<StageLayoutList, Fault> {
    Ok(engine.client()?.stage_layouts()?)
}

/// Stores `layout` as `layout_save` stores a slide layout: a new one takes the first free id from
/// its own, and an opened one is stored only while the engine still holds it as it was opened.
#[tauri::command(async)]
pub fn stage_layout_save(
    engine: tauri::State<'_, Engine>,
    layout: serde_json::Value,
    opened: Option<serde_json::Value>,
) -> Result<StageLayout, Fault> {
    let mut layout: StageLayout = parse(layout)?;
    let opened: Option<StageLayout> = opened.map(parse).transpose()?;
    fits(&layout)?;
    let client = engine.client()?;
    let stored = client.stage_layouts()?.layouts;
    let Some(opened) = opened else {
        let taken: Vec<StageLayoutId> = stored.iter().map(|known| known.id.clone()).collect();
        layout.id = free_id(&layout.id, &taken, STAGE_LAYOUTS_MAX)?;
        return Ok(client.stage_layout_add(&layout)?);
    };
    if layout.id != opened.id {
        return Err(refused("a stage layout keeps the id it was opened with"));
    }
    match stored.iter().find(|known| known.id == opened.id) {
        None => Err(refused(
            "this stage layout was deleted elsewhere since you opened it, so it wasn't saved",
        )),
        Some(known) if *known != opened => Err(refused(
            "this stage layout was changed elsewhere since you opened it, so it wasn't saved; open it again to see the change",
        )),
        Some(_) => Ok(client.stage_layout_update(&layout)?),
    }
}

#[tauri::command(async)]
pub fn stage_layout_delete(
    engine: tauri::State<'_, Engine>,
    id: StageLayoutId,
) -> Result<StageLayout, Fault> {
    Ok(engine.client()?.stage_layout_delete(&id)?)
}
