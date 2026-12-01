use std::collections::BTreeMap;
use std::path::PathBuf;
use std::sync::{Mutex, PoisonError};

use livepresenter_api::{DeckLinkCard, DeckLinkOutput, DeckLinkReport, Duplex, VideoConnection};
use livepresenter_decklink_sys::{Connection, Endpoint, LoadError, Shim};

pub const SHIM_ENV: &str = "LIVEPRESENTER_DECKLINK_SHIM";

/// The loaded shim, or why there is none. Loaded once at start so a swapped file later can't
/// change what runs inside the engine.
#[derive(Debug)]
pub struct DeckLink(Result<Mutex<Shim>, String>);

impl DeckLink {
    pub fn load() -> Self {
        let path = std::env::var_os(SHIM_ENV)
            .map(PathBuf::from)
            .or_else(Shim::bundled_path);
        let Some(path) = path else {
            return Self(Err("no folder to look for the DeckLink shim in".into()));
        };
        match Shim::load(&path) {
            Ok(shim) => {
                tracing::info!(shim = %shim.path().display(), "DeckLink shim loaded");
                Self(Ok(Mutex::new(shim)))
            }
            Err(error) => {
                if matches!(error, LoadError::Missing(_)) {
                    tracing::info!(%error, "DeckLink output is off");
                } else {
                    tracing::warn!(%error, "DeckLink output is off");
                }
                Self(Err(error.to_string()))
            }
        }
    }

    pub fn report(&self) -> DeckLinkReport {
        let unavailable = |why: String| DeckLinkReport {
            unavailable: Some(why),
            cards: Vec::new(),
        };
        let shim = match &self.0 {
            Ok(shim) => shim,
            Err(why) => return unavailable(why.clone()),
        };
        let listed = shim
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .endpoints();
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
}

fn cards(endpoints: Vec<Endpoint>) -> Vec<DeckLinkCard> {
    let mut groups: BTreeMap<u64, DeckLinkCard> = BTreeMap::new();
    for endpoint in endpoints {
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
