//! Where a screen with the mixed sound streams to ([`livepresenter_api::stream`]). The server's
//! address is kept in stream.json and its key in the Keychain, never in a file or a log.

use std::path::Path;
use std::sync::Arc;

use livepresenter_api::record::RecordFeed;
use livepresenter_api::stream::StreamStatus;
use serde::{Deserialize, Serialize};

use crate::keychain::Item;
use crate::record::Recorder;
use crate::rtmp::Target;
use crate::settings::Store;

pub const STREAM_FILE: &str = "stream.json";
const SERVICE: &str = "LivePresenter stream";
const ACCOUNT: &str = "stream key";

#[derive(Debug, thiserror::Error)]
pub enum Refusal {
    #[error("{0}")]
    Invalid(String),
    #[error("{0}")]
    Failed(String),
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Kept {
    url: Option<String>,
}

/// Where streams go, and the screen recorder a stream takes its frames and sound from.
#[derive(Debug)]
pub struct Streamer {
    tap: Recorder,
    kept: Store<Kept>,
    key: Item,
}

impl Streamer {
    /// # Errors
    /// stream.json can't be read.
    pub fn open(home: &Path) -> anyhow::Result<Self> {
        Ok(Self {
            tap: Recorder::in_movies(home),
            kept: Store::open(home.join(STREAM_FILE))?,
            key: Item::new(SERVICE, ACCOUNT),
        })
    }

    pub fn tap(&self) -> &Recorder {
        &self.tap
    }

    pub fn status(&self) -> StreamStatus {
        StreamStatus {
            url: self.kept.get().url,
            key_kept: self.key.find().is_ok_and(|key| key.is_some()),
            streaming: None,
            problem: None,
        }
    }

    /// Checks the address and key, then keeps the key in the Keychain and the address in
    /// stream.json.
    ///
    /// # Errors
    /// The address or key is malformed, or either couldn't be kept.
    pub fn set(&self, url: &str, key: &str) -> Result<StreamStatus, Refusal> {
        Target::parse(url, key).map_err(Refusal::Invalid)?;
        self.key
            .store(key.as_bytes())
            .map_err(|error| Refusal::Failed(format!("the key couldn't be kept: {error:#}")))?;
        self.kept
            .set(Kept {
                url: Some(url.to_owned()),
            })
            .map_err(|error| Refusal::Failed(format!("the address couldn't be kept: {error:#}")))?;
        tracing::info!(%url, "stream server set");
        Ok(self.status())
    }

    /// # Errors
    /// The key couldn't be taken out of the Keychain, or stream.json couldn't be written.
    pub fn forget(&self) -> Result<StreamStatus, Refusal> {
        self.key
            .forget()
            .map_err(|error| Refusal::Failed(format!("the key couldn't be removed: {error:#}")))?;
        self.kept.set(Kept::default()).map_err(|error| {
            Refusal::Failed(format!("the address couldn't be removed: {error:#}"))
        })?;
        Ok(self.status())
    }
}

/// Where each screen recorder's frames and sound go: the recording and the stream.
#[derive(Debug, Clone)]
pub struct Taps {
    pub record: Recorder,
    pub stream: Arc<Streamer>,
}

impl Taps {
    /// # Errors
    /// stream.json can't be read.
    pub fn open(home: &Path) -> anyhow::Result<Self> {
        Ok(Self {
            record: Recorder::in_movies(home),
            stream: Arc::new(Streamer::open(home)?),
        })
    }

    fn each(&self) -> [&Recorder; 2] {
        [&self.record, self.stream.tap()]
    }

    /// The screens to draw a frame of on each change.
    pub fn wanted(&self) -> Vec<RecordFeed> {
        let mut feeds: Vec<RecordFeed> =
            self.each().iter().filter_map(|tap| tap.wanted()).collect();
        feeds.dedup();
        feeds
    }

    pub fn send(&self, feed: RecordFeed, bgra: Vec<u8>, size: (u32, u32)) {
        let bgra = Arc::new(bgra);
        for tap in self.each() {
            tap.send(feed, &bgra, size);
        }
    }

    pub fn send_sound(&self, stereo: &[f32]) {
        for tap in self.each() {
            tap.send_sound(stereo);
        }
    }

    pub fn stop(&self) {
        for tap in self.each() {
            let _ = tap.stop();
        }
    }
}
