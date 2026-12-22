//! Streaming a screen with the mixed sound ([`livepresenter_api::stream`]): the recorder's paced
//! frames and sound go to FFmpeg for H.264 and AAC in FLV, which [`crate::rtmp`] publishes. The
//! server's address and key are kept together in the Keychain, the key never in a file or a log.

use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, PoisonError};

use anyhow::Context as _;
use livepresenter_api::record::{RecordFeed, RecordFormat};
use livepresenter_api::stream::{
    KBPS_DEFAULT, KBPS_MAX, KBPS_MIN, StreamStart, StreamState, StreamStatus, Streaming,
};
use serde::{Deserialize, Serialize};
use std::sync::atomic::Ordering::Relaxed;
use std::time::Duration;

use crate::ffmpeg::{Encode, Tools};
use crate::keychain::Item;
use crate::record::{CUT_OFF, Recorder, Spawn};
use crate::rtmp::{Health, Target};
use crate::settings::Store;

pub const STREAM_FILE: &str = "stream.json";
const SERVICE: &str = "LivePresenter stream";
const ACCOUNT: &str = "stream key";
/// How often a live stream is kept again, so its file's age says when it was last live.
const KEEP_EVERY: Duration = Duration::from_secs(5);
/// The longest an engine may have been gone and still stream on. After longer the service has
/// moved on, and a stream nobody started would put a room online that thinks it is private.
const RESUME_WITHIN: Duration = Duration::from_secs(120);
/// How long stopping waits for the publisher to have stopped sending.
const HALT_WAIT: Duration = Duration::from_secs(2);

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

/// Where streams go, as last read from or written to the Keychain.
#[derive(Debug, Clone, Default)]
struct Destination {
    url: Option<String>,
    key_kept: bool,
}

/// How the stream last started is going, and its bitrate.
type Going = Option<(Arc<Health>, u32)>;

/// Streams one screen at a time to the server set.
#[derive(Debug)]
pub struct Streamer {
    tap: Recorder,
    kept: Store<Kept>,
    key: Item,
    /// Every Keychain call for the key, and starting and ending a stream, is made holding this, so
    /// forgetting can't race reading the key or a stream starting with it, and the status reads what
    /// it holds rather than the Keychain.
    destination: Mutex<Option<Destination>>,
    going: Arc<Mutex<Going>>,
    /// The [`StreamStart`] of a live stream, which a crash leaves behind. Written and removed
    /// holding `going`, so a stream that was stopped is never kept after it.
    crashed: PathBuf,
}

/// The Keychain item holds the address and the key together, so neither can be kept without the
/// other and a key never goes to an address it wasn't set with.
fn sealed(url: &str, key: &str) -> Vec<u8> {
    format!("{url}\n{key}").into_bytes()
}

/// The address and key the Keychain item holds. An item kept before the address went in with it
/// holds only the key, which is never used: anything that can write the user's files can rewrite
/// stream.json, so its address can't be trusted with the key.
fn unsealed(secret: Vec<u8>) -> Option<(String, String)> {
    let secret = String::from_utf8(secret).ok()?;
    let (url, key) = secret.split_once('\n')?;
    Some((url.to_owned(), key.to_owned()))
}

impl Streamer {
    /// # Errors
    /// stream.json or record-folder.json can't be read.
    pub fn open(home: &Path) -> anyhow::Result<Self> {
        Ok(Self {
            tap: Recorder::open(home)?,
            kept: Store::open(home.join(STREAM_FILE))?,
            key: Item::new(SERVICE, ACCOUNT),
            destination: Mutex::default(),
            going: Arc::default(),
            crashed: home.join(livepresenter_api::home::STREAMING_FILE),
        })
    }

    pub fn tap(&self) -> &Recorder {
        &self.tap
    }

    /// The address and key, read from the Keychain while holding the destination's lock.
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

    /// Checks the address and key, then keeps both in the Keychain, and the address in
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
    /// The key couldn't be taken out of the Keychain, or stream.json couldn't be written.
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
        let (flvs, coming) = std::sync::mpsc::channel();
        std::thread::Builder::new()
            .name("stream-publish".into())
            .spawn(move || crate::rtmp::publish_each(&target, &coming, &publishing))
            .map_err(|error| Refusal::Failed(format!("no thread to stream on: {error}")))?;
        let tools = tools.clone();
        let spawn: Spawn = Box::new(move |sound, log, _| {
            let mut child = tools.recorder(size, sound, Encode::Flv { kbps }, log)?;
            flvs.send(child.stdout.take().context("FFmpeg gave no output")?)?;
            Ok(child)
        });
        let h264 = RecordFormat::H264;
        match self.tap.begin(feed, h264, encoder, None, size, spawn) {
            Ok(()) => {}
            Err(crate::record::Refusal::Recording) => return Err(Refusal::Streaming),
            Err(refusal) => return Err(Refusal::Failed(refusal.to_string())),
        }
        let mut going = self.going.lock().unwrap_or_else(PoisonError::into_inner);
        forget_crashed(&self.crashed);
        *going = Some((Arc::clone(&health), kbps));
        drop(going);
        drop(destination);
        self.keep(
            health,
            StreamStart {
                feed: Some(feed),
                kbps: Some(kbps),
            },
        );
        tracing::info!(url = %crate::rtmp::redacted(&url), ?feed, kbps, "streaming");
        Ok(self.status())
    }

    /// Keeps the stream `health` tells of while it is live, and forgets it once it ends.
    fn keep(&self, health: Arc<Health>, start: StreamStart) {
        let (all, path) = (Arc::clone(&self.going), self.crashed.clone());
        let keeper = std::thread::Builder::new()
            .name("stream-keep".into())
            .spawn(move || {
                loop {
                    let ended = health.ended(KEEP_EVERY);
                    let going = all.lock().unwrap_or_else(PoisonError::into_inner);
                    let current = going
                        .as_ref()
                        .is_some_and(|(it, _)| Arc::ptr_eq(it, &health));
                    if !current || health.halted() {
                        return;
                    }
                    if ended {
                        return forget_crashed(&path);
                    }
                    if health.live.load(Relaxed) {
                        let kept = serde_json::to_vec(&start)
                            .map_err(anyhow::Error::from)
                            .and_then(|bytes| crate::home::write_private(&path, &bytes));
                        if let Err(error) = kept {
                            tracing::warn!(
                                error = format!("{error:#}"),
                                "couldn't keep the stream; a crash would end it"
                            );
                        }
                    }
                }
            });
        if let Err(error) = keeper {
            tracing::warn!(%error, "no thread to keep the stream on; a crash would end it");
        }
    }

    /// Streams on when a stream was live moments before the engine stopped without meaning to, as
    /// in a crash, and has the status say it was cut off when it can't. Says whether one started.
    pub fn resume(&self, tools: Option<&Tools>, size: (u32, u32)) -> bool {
        let kept = match crate::tokens::read_if_present(&self.crashed) {
            Ok(Some(kept)) => kept,
            Ok(None) => return false,
            Err(error) => {
                tracing::warn!(%error, "couldn't read what was streaming before the engine stopped");
                return false;
            }
        };
        let gone = std::fs::metadata(&self.crashed)
            .and_then(|meta| meta.modified())
            .ok()
            .and_then(|at| at.elapsed().ok());
        let Some(gone) = gone.filter(|gone| *gone <= RESUME_WITHIN) else {
            tracing::warn!("the engine stopped mid-stream too long ago to stream on");
            self.tap.cut_off(CUT_OFF.to_owned());
            return false;
        };
        forget_crashed(&self.crashed);
        let started = serde_json::from_slice(&kept)
            .map_err(|error| Refusal::Failed(error.to_string()))
            .and_then(|start| {
                let tools = tools
                    .ok_or_else(|| Refusal::Failed("there is no FFmpeg to stream with".into()))?;
                self.start(tools, start, size)
            });
        match started {
            Ok(_) => tracing::warn!(?gone, "the engine stopped mid-stream; streaming on"),
            Err(ref refusal) => {
                tracing::warn!(%refusal, "the engine stopped mid-stream and couldn't stream on");
                self.tap
                    .cut_off(format!("{CUT_OFF} and couldn't stream on: {refusal}"));
            }
        }
        started.is_ok()
    }

    /// Ends the publisher first, so nothing more goes to the server, then the recorder feeding it,
    /// and forgets any trouble the server gave, as a stream ended on purpose has none to report.
    fn end(&self) {
        // The encoder fails as its publisher ends; asked to stop already, it isn't started again.
        self.tap.halt();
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
        let mut going = self.going.lock().unwrap_or_else(PoisonError::into_inner);
        *going = None;
        forget_crashed(&self.crashed);
        drop(going);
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

fn forget_crashed(path: &Path) {
    if let Err(error) = crate::home::remove_if_present(path) {
        tracing::warn!(
            error = format!("{error:#}"),
            "couldn't forget the stream that ended"
        );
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
    /// stream.json or record-folder.json can't be read.
    pub fn open(home: &Path) -> anyhow::Result<Self> {
        Ok(Self {
            record: Recorder::open(home)?,
            stream: Arc::new(Streamer::open(home)?),
        })
    }

    fn each(&self) -> [&Recorder; 2] {
        [&self.record, self.stream.tap()]
    }

    /// The screens to draw a frame of on each change, and each frame's size.
    pub fn wanted(&self) -> Vec<(RecordFeed, (u32, u32))> {
        let mut wanted: Vec<_> = self.each().iter().filter_map(|tap| tap.wanted()).collect();
        wanted.dedup();
        wanted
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
        let _ = self.record.stop();
        self.stream.end();
    }
}
