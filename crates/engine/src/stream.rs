//! Streaming a screen with the mixed sound ([`livepresenter_api::stream`]): the recorder's paced
//! frames and sound go to FFmpeg for H.264 and AAC in FLV, which [`crate::rtmp`] publishes. The
//! server's address and key are kept together among the saved secrets, the key never in a file or a log.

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
/// How long stopping waits for the publisher to have stopped sending.
const HALT_WAIT: std::time::Duration = std::time::Duration::from_secs(2);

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

/// Where streams go, as last read from or written to the saved secrets.
#[derive(Debug, Clone, Default)]
struct Destination {
    url: Option<String>,
    key_kept: bool,
}

/// Streams one screen at a time to the server set.
#[derive(Debug)]
pub struct Streamer {
    tap: Recorder,
    kept: Store<Kept>,
    key: Item,
    /// Every call for a saved secret for the key, and starting and ending a stream, is made holding this, so
    /// forgetting can't race reading the key or a stream starting with it, and the status reads what
    /// it holds rather than the saved secret.
    destination: Mutex<Option<Destination>>,
    going: Mutex<Option<(Arc<Health>, u32)>>,
}

/// The saved item holds the address and the key together, so neither can be kept without the
/// other and a key never goes to an address it wasn't set with.
fn sealed(url: &str, key: &str) -> Vec<u8> {
    format!("{url}\n{key}").into_bytes()
}

/// The address and key the saved item holds. An item kept before the address went in with it
/// holds only the key, which is never used: anything that can write the user's files can rewrite
/// stream.json, so its address can't be trusted with the key.
fn unsealed(secret: Vec<u8>) -> Option<(String, String)> {
    let secret = String::from_utf8(secret).ok()?;
    let (url, key) = secret.split_once('\n')?;
    Some((url.to_owned(), key.to_owned()))
}

impl Streamer {
    /// # Errors
    /// stream.json can't be read.
    pub fn open(home: &Path) -> anyhow::Result<Self> {
        Ok(Self {
            tap: Recorder::in_movies(home),
            kept: Store::open(home.join(STREAM_FILE))?,
            key: Item::new(SERVICE, ACCOUNT),
            destination: Mutex::default(),
            going: Mutex::default(),
        })
    }

    pub fn tap(&self) -> &Recorder {
        &self.tap
    }

    /// The address and key, read from the saved secrets while holding the destination's lock.
    fn read(&self) -> anyhow::Result<Option<(String, String)>> {
        Ok(self.key.find()?.and_then(unsealed))
    }

    fn destination(&self) -> Destination {
        let mut destination = self
            .destination
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        destination
            .get_or_insert_with(|| match self.read() {
                Ok(Some((url, _))) => Destination {
                    url: Some(url),
                    key_kept: true,
                },
                _ => Destination {
                    url: self.kept.get().url,
                    key_kept: false,
                },
            })
            .clone()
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
        let Destination { url, key_kept } = self.destination();
        StreamStatus {
            url,
            key_kept,
            streaming,
            problem: stopped.or_else(|| health.and_then(|(health, _)| health.problem())),
        }
    }

    /// Checks the address and key, then keeps both among the saved secrets, and the address in
    /// stream.json for those who read it there. Refused while a stream is going, which keeps
    /// the address and key it started with.
    ///
    /// # Errors
    /// A stream is going, the address or key is malformed, or they couldn't be kept.
    pub fn set(&self, url: &str, key: &str) -> Result<StreamStatus, Refusal> {
        Target::parse(url, key).map_err(Refusal::Invalid)?;
        let mut destination = self
            .destination
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        if self.tap.going().0.is_some() {
            return Err(Refusal::Streaming);
        }
        self.key
            .store(&sealed(url, key))
            .map_err(|error| Refusal::Failed(format!("the key couldn't be kept: {error:#}")))?;
        *destination = Some(Destination {
            url: Some(url.to_owned()),
            key_kept: true,
        });
        self.kept
            .set(Kept {
                url: Some(url.to_owned()),
            })
            .map_err(|error| Refusal::Failed(format!("the address couldn't be kept: {error:#}")))?;
        drop(destination);
        tracing::info!(url = %crate::rtmp::redacted(url), "stream server set");
        Ok(self.status())
    }

    /// Stops any stream going, so the key goes nowhere more, then forgets the address and key.
    ///
    /// # Errors
    /// The key couldn't be taken from the saved secrets, or stream.json couldn't be written.
    pub fn forget(&self) -> Result<StreamStatus, Refusal> {
        let mut destination = self
            .destination
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        self.end();
        *destination = None;
        self.key
            .forget()
            .map_err(|error| Refusal::Failed(format!("the key couldn't be removed: {error:#}")))?;
        *destination = Some(Destination::default());
        self.kept.set(Kept::default()).map_err(|error| {
            Refusal::Failed(format!("the address couldn't be removed: {error:#}"))
        })?;
        drop(destination);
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
        let destination = self
            .destination
            .lock()
            .unwrap_or_else(PoisonError::into_inner);
        let (url, key) = self
            .read()
            .map_err(|error| Refusal::Failed(format!("the key couldn't be read: {error:#}")))?
            .ok_or(Refusal::NoDestination)?;
        let target = Target::parse(&url, &key).map_err(Refusal::Invalid)?;
        let health = Arc::new(Health::default());
        let publishing = Arc::clone(&health);
        let feed = start.feed.unwrap_or(RecordFeed::Stream);
        let encoder = tools.h264_encoder().to_owned();
        let begun = self.tap.begin(
            feed,
            RecordFormat::H264,
            encoder,
            None,
            size,
            move |sound, log| {
                let mut child = tools.recorder(size, sound, Encode::Flv { kbps }, log)?;
                let flv = child
                    .stdout
                    .take()
                    .ok_or_else(|| anyhow::anyhow!("FFmpeg gave no output"))?;
                std::thread::Builder::new()
                    .name("stream-publish".into())
                    .spawn(move || crate::rtmp::publish(&target, flv, &publishing))?;
                Ok(child)
            },
        );
        match begun {
            Ok(()) => {}
            Err(crate::record::Refusal::Recording) => return Err(Refusal::Streaming),
            Err(refusal) => return Err(Refusal::Failed(refusal.to_string())),
        }
        *self.going.lock().unwrap_or_else(PoisonError::into_inner) = Some((health, kbps));
        drop(destination);
        tracing::info!(url = %crate::rtmp::redacted(&url), ?feed, kbps, "streaming");
        Ok(self.status())
    }

    /// Ends the publisher first, so nothing more goes to the server, then the recorder feeding it.
    fn end(&self) {
        let going = self
            .going
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone();
        if let Some((health, _)) = going
            && !health.halt(HALT_WAIT)
        {
            tracing::warn!("the stream's publisher didn't stop in time");
        }
        let _ = self.tap.stop();
    }

    /// # Errors
    /// Nothing is streaming.
    pub fn stop(&self) -> Result<StreamStatus, Refusal> {
        if self.tap.going().0.is_none() {
            return Err(Refusal::NotStreaming);
        }
        self.end();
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
