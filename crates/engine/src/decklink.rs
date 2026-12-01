use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::mpsc::{Receiver, SyncSender, TrySendError, sync_channel};
use std::time::Duration;

use livepresenter_api::{
    DeckLinkCard, DeckLinkMode, DeckLinkOutput, DeckLinkReport, Duplex, PixelFormat,
    VideoConnection,
};
use livepresenter_decklink_sys::{Connection, Endpoint, EnumerateError, LoadError, Mode, Shim};
use tokio::sync::oneshot;

pub const SHIM_ENV: &str = "LIVEPRESENTER_DECKLINK_SHIM";
const ANSWER_WITHIN: Duration = Duration::from_secs(5);
const MOST_WAITING: usize = 32;
const STUCK: &str =
    "the DeckLink shim isn't answering; restart the engine once Desktop Video is working";

/// The shim lives on its own thread, which loads it once and answers lists one at a time. A shim
/// that hangs then holds only that thread: start, other requests and shutdown go on without it,
/// and a list asked for meanwhile says the shim isn't answering.
#[derive(Debug)]
pub struct DeckLink {
    requests: SyncSender<oneshot::Sender<DeckLinkReport>>,
}

impl DeckLink {
    pub fn start() -> Self {
        let (requests, waiting) = sync_channel(MOST_WAITING);
        let started = std::thread::Builder::new()
            .name("decklink".into())
            .spawn(move || serve(&waiting));
        if let Err(error) = started {
            tracing::warn!(%error, "DeckLink output is off: no thread to run the shim on");
        }
        Self { requests }
    }

    pub async fn report(&self) -> DeckLinkReport {
        let (reply, answer) = oneshot::channel();
        match self.requests.try_send(reply) {
            Ok(()) => {}
            Err(TrySendError::Full(_)) => return unavailable(STUCK.into()),
            Err(TrySendError::Disconnected(_)) => {
                return unavailable("DeckLink output is off; see the engine log".into());
            }
        }
        match tokio::time::timeout(ANSWER_WITHIN, answer).await {
            Ok(Ok(report)) => report,
            Ok(Err(_)) | Err(_) => unavailable(STUCK.into()),
        }
    }
}

fn unavailable(why: String) -> DeckLinkReport {
    DeckLinkReport {
        unavailable: Some(why),
        cards: Vec::new(),
    }
}

/// Answers every caller still waiting with one enumeration, so callers who gave up don't each
/// cost a call into the shim.
fn serve(requests: &Receiver<oneshot::Sender<DeckLinkReport>>) {
    let mut shim = load();
    while let Ok(first) = requests.recv() {
        let mut waiting = vec![first];
        waiting.extend(requests.try_iter());
        waiting.retain(|reply| !reply.is_closed());
        if waiting.is_empty() {
            continue;
        }
        let report = report(&mut shim);
        for reply in waiting {
            let _ = reply.send(report.clone());
        }
    }
}

fn load() -> Result<Shim, String> {
    let path = std::env::var_os(SHIM_ENV)
        .map(PathBuf::from)
        .or_else(Shim::bundled_path)
        .ok_or("no folder to look for the DeckLink shim in")?;
    match Shim::load(&path) {
        Ok(shim) => {
            tracing::info!(shim = %shim.path().display(), "DeckLink shim loaded");
            Ok(shim)
        }
        Err(error) => {
            if matches!(error, LoadError::Missing(_)) {
                tracing::info!(%error, "DeckLink output is off");
            } else {
                tracing::warn!(%error, "DeckLink output is off");
            }
            Err(error.to_string())
        }
    }
}

fn report(shim: &mut Result<Shim, String>) -> DeckLinkReport {
    let shim = match shim {
        Ok(shim) => shim,
        Err(why) => return unavailable(why.clone()),
    };
    let listed = shim.endpoints().and_then(|endpoints| {
        endpoints
            .into_iter()
            .map(|endpoint| {
                let modes = shim.modes(&endpoint)?;
                Ok((endpoint, modes))
            })
            .collect::<Result<Vec<_>, EnumerateError>>()
    });
    match listed {
        Ok(endpoints) => DeckLinkReport {
            unavailable: None,
            cards: cards(endpoints),
        },
        Err(error) => {
            tracing::warn!(%error, "couldn't list the DeckLink cards");
            unavailable(error.to_string())
        }
    }
}

fn cards(endpoints: Vec<(Endpoint, Vec<Mode>)>) -> Vec<DeckLinkCard> {
    let mut groups: BTreeMap<u64, DeckLinkCard> = BTreeMap::new();
    for (endpoint, modes) in endpoints {
        let card = groups
            .entry(endpoint.group_id)
            .or_insert_with(|| DeckLinkCard {
                group_id: format!("{:016x}", endpoint.group_id),
                model: endpoint.model.clone(),
                outputs: Vec::new(),
            });
        card.outputs.push(DeckLinkOutput {
            persistent_id: format!("{:016x}", endpoint.persistent_id),
            display_name: endpoint.display_name,
            sub_device: endpoint.sub_device_index,
            connections: endpoint.connections.into_iter().map(connection).collect(),
            duplex: duplex(endpoint.duplex),
            modes: modes
                .into_iter()
                .filter(|mode| u64::from(mode.width) * 9 == u64::from(mode.height) * 16)
                .map(|mode| DeckLinkMode {
                    code: mode.code,
                    name: mode.name,
                    width: mode.width,
                    height: mode.height,
                    interlaced: mode.interlaced,
                    frame_duration: mode.frame_duration,
                    time_scale: mode.time_scale,
                    connections: mode.connections.into_iter().map(connection).collect(),
                    formats: mode.formats.into_iter().map(format).collect(),
                })
                .collect(),
        });
    }
    let mut cards: Vec<DeckLinkCard> = groups.into_values().collect();
    for card in &mut cards {
        card.outputs.sort_by_key(|output| output.sub_device);
    }
    cards
}

const fn connection(connection: Connection) -> VideoConnection {
    match connection {
        Connection::Sdi => VideoConnection::Sdi,
        Connection::Hdmi => VideoConnection::Hdmi,
        Connection::OpticalSdi => VideoConnection::OpticalSdi,
        Connection::Component => VideoConnection::Component,
        Connection::Composite => VideoConnection::Composite,
        Connection::SVideo => VideoConnection::SVideo,
    }
}

const fn duplex(duplex: livepresenter_decklink_sys::Duplex) -> Duplex {
    match duplex {
        livepresenter_decklink_sys::Duplex::Inactive => Duplex::Inactive,
        livepresenter_decklink_sys::Duplex::Half => Duplex::Half,
        livepresenter_decklink_sys::Duplex::Full => Duplex::Full,
        livepresenter_decklink_sys::Duplex::Simplex => Duplex::Simplex,
    }
}

const fn format(format: livepresenter_decklink_sys::PixelFormat) -> PixelFormat {
    match format {
        livepresenter_decklink_sys::PixelFormat::Yuv8 => PixelFormat::Yuv8,
        livepresenter_decklink_sys::PixelFormat::Yuv10 => PixelFormat::Yuv10,
        livepresenter_decklink_sys::PixelFormat::Bgra8 => PixelFormat::Bgra8,
        livepresenter_decklink_sys::PixelFormat::Rgb10 => PixelFormat::Rgb10,
    }
}
