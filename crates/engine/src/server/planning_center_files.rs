//! Placeholders filled with the file attached to their plan item. The file comes in the background,
//! through the same staging, turns and import as a file sent to the library, and then takes the
//! placeholder's place if it still stands.

use std::collections::HashSet;
use std::sync::atomic::AtomicBool;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::Instant;

use livepresenter_api::library::{Cue, Label, MediaId, PlaylistId};
use livepresenter_api::planning_center::PlanningCenterFileProblem;

use super::Shared;
use super::planning_center_routes::off_thread;
use super::planning_center_sync::{note_file, one_at_a_time};
use crate::planning_center::{Attachment, Refusal, at_once};

/// A plan's item, for the files attached to it.
#[derive(Debug, Clone)]
pub(super) struct PlanItem {
    pub service_type: String,
    pub plan: String,
    pub item: String,
}

/// A file to bring in for a placeholder.
#[derive(Debug, Clone)]
pub(super) struct Wanted {
    pub from: PlanItem,
    pub attachment: Attachment,
    pub media: MediaId,
}

/// The first file attached to each item the library could take, each as a media cue when the
/// library already has it, or why Planning Center didn't say by the deadline.
pub(super) async fn attached(
    shared: &Shared,
    items: Vec<PlanItem>,
    deadline: Instant,
) -> Vec<Result<Option<(Wanted, Option<Cue>)>, Refusal>> {
    let found = off_thread(shared.clone(), move |shared| {
        Ok(at_once(items, |from| {
            let listed = shared
                .planning_center
                .attachment(&from.service_type, &from.plan, &from.item, deadline)
                .inspect_err(|refusal| {
                    tracing::info!(item = from.item, %refusal, "couldn't list a plan item's files");
                })?;
            Ok(listed.map(|attachment| (from, attachment)))
        }))
    })
    .await
    .unwrap_or_default();
    let held: HashSet<MediaId> = shared
        .media
        .list()
        .media
        .into_iter()
        .map(|m| m.id)
        .collect();
    found
        .into_iter()
        .map(|found| {
            Ok(found?.and_then(|(from, attachment)| {
                let media = MediaId::try_from(format!("pco-{}", attachment.id)).ok()?;
                let cue = held.contains(&media).then(|| media_cue(media.clone()));
                Some((
                    Wanted {
                        from,
                        attachment,
                        media,
                    },
                    cue,
                ))
            }))
        })
        .collect()
}

pub(super) fn media_cue(media: MediaId) -> Cue {
    Cue::Media {
        r#macro: None,
        media,
        transition: None,
        advance_s: None,
        play: false,
        then_next: false,
    }
}

fn arriving() -> &'static Mutex<HashSet<MediaId>> {
    static ARRIVING: OnceLock<Mutex<HashSet<MediaId>>> = OnceLock::new();
    ARRIVING.get_or_init(Mutex::default)
}

/// Brings the file in, in the background, then puts it where the placeholder titled `title`
/// stands, or keeps why it didn't. A file already arriving isn't fetched again. The caller holds
/// the turn.
pub(super) fn bring_in(shared: &Shared, playlist: PlaylistId, title: Label, wanted: Wanted) {
    let fresh = arriving()
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .insert(wanted.media.clone());
    if !fresh {
        return;
    }
    note_file(shared, &playlist, &wanted.from.item, None);
    let shared = shared.clone();
    tokio::spawn(async move {
        let (media, item) = (wanted.media.clone(), wanted.from.item.clone());
        let brought = fetched(&shared, wanted).await;
        arriving()
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .remove(&media);
        let _turn = one_at_a_time().await;
        let missed = |problem: String| {
            let missed = PlanningCenterFileProblem {
                item: item.clone(),
                title: title.clone(),
                problem,
            };
            note_file(&shared, &playlist, &item, Some(missed));
        };
        if let Err(refusal) = brought {
            tracing::warn!(media = %media, %refusal, "didn't bring in a file attached in Planning Center");
            missed(refusal.to_string());
            return;
        }
        let linked = shared.planning_center.link_of(&playlist);
        let placed = shared.songs.playlist_change(&playlist, |playlist| {
            let rows = linked.as_ref().map(|kept| kept.rows_of(&playlist.items));
            let other = |at: usize| {
                let id = linked.as_ref()?.id_of(rows.as_ref()?.get(at)?);
                id.filter(|id| *id != item.as_str())
            };
            if let Some((_, cue)) = playlist.items.iter_mut().enumerate().find(|(at, cue)| {
                matches!(cue, Cue::Placeholder { title: standing } if *standing == title)
                    && other(*at).is_none()
            }) {
                *cue = media_cue(media.clone());
            }
            Ok(())
        });
        match placed {
            Ok(_) => {
                tracing::info!(playlist = %playlist, media = %media, "filled a placeholder with its plan item's file");
            }
            Err(error) => {
                tracing::warn!(playlist = %playlist, %error, "couldn't fill a placeholder with its file");
                missed(error.to_string());
            }
        }
    });
}

async fn fetched(shared: &Shared, wanted: Wanted) -> Result<(), Refusal> {
    let store = |error: crate::media::ImportError| Refusal::Store(anyhow::anyhow!("{error}"));
    if shared
        .media
        .list()
        .media
        .iter()
        .any(|m| m.id == wanted.media)
    {
        return Ok(());
    }
    shared.media.check_new(&wanted.media).map_err(store)?;
    let place = Arc::clone(&shared.uploads)
        .acquire_owned()
        .await
        .map_err(|_| Refusal::Refused("the engine is stopping".into()))?;
    let staging = shared.media.stage().map_err(store)?;
    let Wanted {
        from,
        attachment,
        media,
    } = wanted;
    let name = Label::try_from(attachment.name.clone()).map_err(|_| {
        Refusal::Refused("the file's name isn't one line of 1 to 200 characters".into())
    })?;
    let (staging, bytes) = off_thread(shared.clone(), move |shared| {
        let mut staging = staging;
        let bytes = shared.planning_center.download(
            &from.service_type,
            &from.plan,
            &from.item,
            &attachment.id,
            &mut staging.file,
        )?;
        Ok((staging, bytes))
    })
    .await?;
    let Ok(turn) = Arc::clone(&shared.importing).acquire_owned().await else {
        return Err(Refusal::Refused("the engine is stopping".into()));
    };
    let library = Arc::clone(&shared.media);
    let kept = media.clone();
    tokio::task::spawn_blocking(move || {
        let _held = (turn, place);
        library.import(&staging, &kept, name, &AtomicBool::new(false))
    })
    .await
    .map_err(|error| Refusal::Store(anyhow::anyhow!("the import stopped: {error}")))?
    .map_err(store)?;
    tracing::info!(media = %media, bytes, "brought in a file attached in Planning Center");
    Ok(())
}
