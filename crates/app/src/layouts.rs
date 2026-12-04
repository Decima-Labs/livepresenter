//! The layout editor's way to the engine: the stored layouts, saving and deleting one, and the
//! engine's own drawing of a layout that isn't saved yet.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use livepresenter_api::BODY_MAX_BYTES;
use livepresenter_api::layouts::{LAYOUTS_MAX, Layout, LayoutList, LayoutPreview};
use livepresenter_api::library::{LIBRARY_ID_MAX_CHARS, LayoutId};

use crate::engine::{Engine, Fault};

#[tauri::command(async)]
pub fn layouts(engine: tauri::State<'_, Engine>) -> Result<LayoutList, Fault> {
    Ok(engine.client()?.layouts()?)
}

/// Stores `layout`. A new one (`opened` left out) takes the first free id from its own, so two
/// names that read alike never land on one layout. An opened one is stored only while the engine
/// still holds it as it was opened, so a change or a delete made elsewhere isn't undone unseen.
/// Drafts are parsed here so a refusal reads as its reason alone, as the engine's do.
#[tauri::command(async)]
pub fn layout_save(
    engine: tauri::State<'_, Engine>,
    layout: serde_json::Value,
    opened: Option<serde_json::Value>,
) -> Result<Layout, Fault> {
    let mut layout: Layout = parse(layout)?;
    let opened: Option<Layout> = opened.map(parse).transpose()?;
    fits(&layout)?;
    let client = engine.client()?;
    let stored = client.layouts()?.layouts;
    let Some(opened) = opened else {
        let taken: Vec<LayoutId> = stored.iter().map(|known| known.id.clone()).collect();
        layout.id = free_id(&layout.id, &taken, LAYOUTS_MAX)?;
        return Ok(client.layout_add(&layout)?);
    };
    if layout.id != opened.id {
        return Err(refused("a layout keeps the id it was opened with"));
    }
    match stored.iter().find(|known| known.id == opened.id) {
        None => Err(refused(
            "this layout was deleted elsewhere since you opened it, so it wasn't saved",
        )),
        Some(known) if *known != opened => Err(refused(
            "this layout was changed elsewhere since you opened it, so it wasn't saved; open it again to see the change",
        )),
        Some(_) => Ok(client.layout_update(&layout)?),
    }
}

pub(crate) fn parse<T: serde::de::DeserializeOwned>(draft: serde_json::Value) -> Result<T, Fault> {
    serde_json::from_value(draft).map_err(|error| Fault::Unreadable {
        detail: error.to_string(),
    })
}

pub(crate) fn refused(detail: &str) -> Fault {
    Fault::Refused {
        status: 409,
        code: None,
        detail: detail.to_owned(),
    }
}

/// Refuses a draft too big for the engine to take, saying what to shorten.
pub(crate) fn fits(body: &impl serde::Serialize) -> Result<(), Fault> {
    let bytes = serde_json::to_vec(body).map_or(usize::MAX, |bytes| bytes.len());
    if bytes <= BODY_MAX_BYTES {
        return Ok(());
    }
    Err(Fault::Refused {
        status: 413,
        code: None,
        detail: format!(
            "this layout is {} KB, over the {} KB the engine takes; shorten its text boxes",
            bytes.div_ceil(1024),
            BODY_MAX_BYTES / 1024
        ),
    })
}

/// `wanted` if `taken` doesn't hold it, else the first of `wanted-2`, `wanted-3` and on that is
/// free.
pub(crate) fn free_id<Id>(wanted: &Id, taken: &[Id], most: usize) -> Result<Id, Fault>
where
    Id: Clone + PartialEq + std::fmt::Display + TryFrom<String>,
{
    let free = |id: &Id| !taken.contains(id);
    if free(wanted) {
        return Ok(wanted.clone());
    }
    for n in 2..=most + 1 {
        let suffix = format!("-{n}");
        let base: String = wanted
            .to_string()
            .chars()
            .take(LIBRARY_ID_MAX_CHARS - suffix.len())
            .collect();
        if let Ok(id) = Id::try_from(format!("{base}{suffix}"))
            && free(&id)
        {
            return Ok(id);
        }
    }
    Err(refused("every id this layout's name gives is taken"))
}

#[tauri::command(async)]
pub fn layout_delete(engine: tauri::State<'_, Engine>, id: LayoutId) -> Result<Layout, Fault> {
    Ok(engine.client()?.layout_delete(&id)?)
}

/// The layout drawn as the audience would see it, as PNG bytes like `frame`.
#[tauri::command(async)]
pub fn layout_preview(
    engine: tauri::State<'_, Engine>,
    preview: serde_json::Value,
) -> Result<tauri::ipc::Response, Fault> {
    let preview: LayoutPreview = parse(preview)?;
    fits(&preview)?;
    Ok(tauri::ipc::Response::new(
        engine.client()?.layout_preview(&preview)?,
    ))
}
