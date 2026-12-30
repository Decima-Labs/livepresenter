//! The looks editor's way to the engine: the church's own looks, saving and deleting one.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use livepresenter_api::library::LookId;
use livepresenter_api::screen_looks::{
    BUILT_IN_LOOKS, SCREEN_LOOKS_MAX, ScreenLook, ScreenLookList,
};

use crate::engine::{Engine, Fault};
use crate::layouts::{free_id, parse, refused};

#[tauri::command(async)]
pub fn looks(engine: tauri::State<'_, Engine>) -> Result<ScreenLookList, Fault> {
    Ok(engine.client()?.looks()?)
}

#[tauri::command(async)]
pub fn audience_screen_add(
    engine: tauri::State<'_, Engine>,
    id: String,
    name: String,
) -> Result<livepresenter_api::State, Fault> {
    let add = livepresenter_api::screens::AddAudienceScreen {
        id: livepresenter_api::library::ScreenId::try_from(id)
            .map_err(|error| refused(&error.to_string()))?,
        name: livepresenter_api::library::Label::try_from(name)
            .map_err(|error| refused(&error.to_string()))?,
    };
    Ok(engine.client()?.audience_screen_add(&add)?)
}

/// Stores `look` as `stage_layout_save` stores a stage layout: a new one takes the first id from
/// its name that neither a built-in look nor a stored one has, and an opened one is stored only
/// while the engine still holds it as it was opened.
#[tauri::command(async)]
pub fn look_save(
    engine: tauri::State<'_, Engine>,
    look: serde_json::Value,
    opened: Option<serde_json::Value>,
) -> Result<ScreenLook, Fault> {
    let mut look: ScreenLook = parse(look)?;
    let opened: Option<ScreenLook> = opened.map(parse).transpose()?;
    let client = engine.client()?;
    let stored = client.looks()?.looks;
    let Some(opened) = opened else {
        let taken: Vec<LookId> = stored
            .iter()
            .map(|known| known.id.clone())
            .chain(
                BUILT_IN_LOOKS
                    .iter()
                    .filter_map(|built_in| LookId::try_from(built_in.id.to_owned()).ok()),
            )
            .collect();
        look.id = free_id(&look.id, &taken, SCREEN_LOOKS_MAX + BUILT_IN_LOOKS.len())?;
        return Ok(client.look_add(&look)?);
    };
    if look.id != opened.id {
        return Err(refused("a look keeps the id it was opened with"));
    }
    match stored.iter().find(|known| known.id == opened.id) {
        None => Err(refused(
            "this look was deleted elsewhere since you opened it, so it wasn't saved",
        )),
        Some(known) if *known != opened => Err(refused(
            "this look was changed elsewhere since you opened it, so it wasn't saved; open it again to see the change",
        )),
        Some(_) => Ok(client.look_update(&look)?),
    }
}

#[tauri::command(async)]
pub fn look_delete(engine: tauri::State<'_, Engine>, id: LookId) -> Result<ScreenLook, Fault> {
    Ok(engine.client()?.look_delete(&id)?)
}
