//! Streaming a screen with the mixed sound ([`livepresenter_api::stream`]): the recorder's paced
//! frames and sound go to FFmpeg for H.264 and AAC in FLV, which [`crate::rtmp`] publishes. The
//! server's address is kept in stream.json and its key in the Keychain, never in a file or a log.

use std::path::Path;
use std::sync::{Arc, Mutex, PoisonError};

use livepresenter_api::record::{RecordFeed, RecordFormat};
use livepresenter_api::stream::{
    KBPS_DEFAULT, KBPS_MAX, KBPS_MIN, StreamStart, StreamState, StreamStatus, Streaming,
};
use serde::{Deserialize, Serialize};
use std::sync::atomic::Ordering::Relaxed;

use crate::ffmpeg::{Encode, Tools};
use crate::keychain::Item;
use crate::record::Recorder;
use crate::rtmp::{Health, Target};
use crate::settings::Store;

pub const STREAM_FILE: &str = "stream.json";
const SERVICE: &str = "LivePresenter stream";
const ACCOUNT: &str = "stream key";

#[derive(Debug, thiserror::Error)]
pub enum Refusal {
    #[error("a stream is already going")]
    Streaming,
    #[error("nothing is streaming")]
    NotStreaming,
    #[error("no server and stream key are set")]
    NoDestination,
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

/// Streams one screen at a time to the server set.
#[derive(Debug)]
pub struct Streamer {
    tap: Recorder,
    kept: Store<Kept>,
    key: Item,
    going: Mutex<Option<(Arc<Health>, u32)>>,
}

impl Streamer {
    /// # Errors
    /// stream.json can't be read.
    pub fn open(home: &Path) -> anyhow::Result<Self> {
        Ok(Self {
            tap: Recorder::in_movies(home),
            kept: Store::open(home.join(STREAM_FILE))?,
            key: Item::new(SERVICE, ACCOUNT),
            going: Mutex::default(),
        })
    }

    pub fn tap(&self) -> &Recorder {
        &self.tap
    }

    pub fn status(&self) -> StreamStatus {
        let (going, stopped) = self.tap.going();
        let health = self
            .going
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone();
        let streaming = going
            .zip(health.clone())
            .map(|((feed, time), (health, kbps))| Streaming {
                feed,
                state: if health.live.load(Relaxed) {
                    StreamState::Live
                } else if health.was_live.load(Relaxed) {
                    StreamState::Reconnecting
                } else {
                    StreamState::Connecting
                },
                seconds: time.as_secs(),
                kbps_target: kbps,
                kbps_sent: health.kbps.load(Relaxed),
                frames_dropped: health.dropped.load(Relaxed),
                reconnects: health.reconnects.load(Relaxed),
            });
        StreamStatus {
            url: self.kept.get().url,
            key_kept: self.key.find().is_ok_and(|key| key.is_some()),
            streaming,
            problem: stopped.or_else(|| health.and_then(|(health, _)| health.problem())),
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

    /// # Errors
    /// One is going, nowhere is set, the bitrate is out of range, or FFmpeg couldn't start.
    pub fn start(
        &self,
        tools: &Tools,
        start: StreamStart,
        size: (u32, u32),
    ) -> Result<StreamStatus, Refusal> {
        let kbps = start.kbps.unwrap_or(KBPS_DEFAULT);
        if !(KBPS_MIN..=KBPS_MAX).contains(&kbps) {
            return Err(Refusal::Invalid(format!(
                "kbps must be from {KBPS_MIN} to {KBPS_MAX}"
            )));
        }
        let url = self.kept.get().url.ok_or(Refusal::NoDestination)?;
        let key = self
            .key
            .find()
            .map_err(|error| Refusal::Failed(format!("the key couldn't be read: {error:#}")))?
            .ok_or(Refusal::NoDestination)?;
        let key = String::from_utf8(key).map_err(|_| Refusal::NoDestination)?;
        let target = Target::parse(&url, &key).map_err(Refusal::Invalid)?;
        let health = Arc::new(Health::default());
        let publishing = Arc::clone(&health);
        let feed = start.feed.unwrap_or(RecordFeed::Stream);
        let begun = self
            .tap
            .begin(feed, RecordFormat::H264, None, size, move |sound, log| {
                let mut child = tools.recorder(size, sound, Encode::Flv { kbps }, log)?;
                let flv = child
                    .stdout
                    .take()
                    .ok_or_else(|| anyhow::anyhow!("FFmpeg gave no output"))?;
                std::thread::Builder::new()
                    .name("stream-publish".into())
                    .spawn(move || crate::rtmp::publish(&target, flv, &publishing))?;
                Ok(child)
            });
        match begun {
            Ok(()) => {}
            Err(crate::record::Refusal::Recording) => return Err(Refusal::Streaming),
            Err(refusal) => return Err(Refusal::Failed(refusal.to_string())),
        }
        *self.going.lock().unwrap_or_else(PoisonError::into_inner) = Some((health, kbps));
        tracing::info!(%url, ?feed, kbps, "streaming");
        Ok(self.status())
    }

    /// # Errors
    /// Nothing is streaming.
    pub fn stop(&self) -> Result<StreamStatus, Refusal> {
        if self.tap.going().0.is_none() {
            return Err(Refusal::NotStreaming);
        }
        let _ = self.tap.stop();
        tracing::info!("stream stopped");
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
