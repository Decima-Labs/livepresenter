//! Turning what the singer sings into words, on this Mac: whisper.cpp's large-v3-turbo model,
//! fetched once into the engine's folder and checked against its pinned SHA-256 before it is kept
//! or loaded, runs on the GPU over the last few seconds the ear heard, about once a second. Nothing
//! heard leaves the Mac.

use std::collections::VecDeque;
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use livepresenter_api::singer::{HeardWords, SpeechState};
use sha2::{Digest, Sha256};
use whisper_rs::{
    FullParams, SamplingStrategy, WhisperContext, WhisperContextParameters, WhisperState,
};

use crate::singer::RATE;

pub const MODEL_FILE: &str = "ggml-large-v3-turbo-q5_0.bin";
pub const MODEL_SHA256: &str = "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2";
const MODEL_BYTES: u64 = 574_041_195;
const MODEL_URL: &str =
    "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin";
/// Lets a verify loop fetch the model from a stand-in; only loopback is taken.
pub const MODEL_URL_ENV: &str = "LIVEPRESENTER_SPEECH_MODEL_URL";
/// How much of what was last heard the model reads each time.
const WINDOW: usize = RATE as usize * 4;
/// How much new sound comes in before the model reads again.
const STEP: usize = RATE as usize;
/// A window whose loudest sample is quieter than this has nothing sung in it, so it isn't read:
/// the model makes words up out of silence.
const SUNG_DB: f32 = -40.0;
/// A window the model thinks more likely than this to hold no speech gives no words.
const NO_SPEECH: f32 = 0.6;
/// How long words stay heard after the model last heard any.
const WORDS_FOR: Duration = Duration::from_secs(6);
/// How long what was put up by hand stays up whatever is sung. Only a read that starts this long
/// after counts, and it holds the last four seconds, so the line sung as the hand moved is never
/// matched against the new slide.
const HAND_WINS: Duration = Duration::from_secs(8);
/// How long the engine waits before fetching or loading the model again after it failed.
const RETRY: Duration = Duration::from_secs(30);
/// How many reads in a row may fail before the model is let go of and loaded again.
const MISREADS_MAX: u8 = 3;
/// How long the download may send nothing before it counts as broken.
const STALLED_FOR: Duration = Duration::from_secs(30);
const WORDS_MAX_CHARS: usize = 300;

/// Hears the chosen channel's sound from the ear and keeps the words the model last heard in it.
pub struct Speech {
    inner: Mutex<Inner>,
    changed: Condvar,
    thread: Mutex<Option<std::thread::JoinHandle<()>>>,
    /// Woken each time the model hears new words.
    heard_new: tokio::sync::Notify,
}

struct Inner {
    listening: bool,
    /// Set when the input is chosen again, which tries a model that failed again at once.
    retry: bool,
    /// Counts the choices, so words heard on one input aren't kept for another.
    choice: u64,
    audio: VecDeque<f32>,
    new: usize,
    model: SpeechState,
    words: Option<Reading>,
    /// When anything but the singer last changed what is live.
    hand: Option<Instant>,
    /// Set as the engine stops, so the thread lets go of the model before the process exits.
    stopping: bool,
}

struct Reading {
    started: Instant,
    ended: Instant,
    words: HeardWords,
}

impl Inner {
    /// What the model last read, while its words stay heard.
    fn last_read(&self) -> Option<&Reading> {
        self.words
            .as_ref()
            .filter(|read| self.listening && read.ended.elapsed() < WORDS_FOR)
    }
}

impl Default for Speech {
    fn default() -> Self {
        Self {
            inner: Mutex::new(Inner {
                listening: false,
                retry: false,
                choice: 0,
                audio: VecDeque::with_capacity(WINDOW),
                new: 0,
                model: SpeechState::Off,
                words: None,
                hand: None,
                stopping: false,
            }),
            changed: Condvar::new(),
            thread: Mutex::new(None),
            heard_new: tokio::sync::Notify::new(),
        }
    }
}

impl std::fmt::Debug for Speech {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Speech").finish_non_exhaustive()
    }
}

impl Speech {
    /// Starts hearing a newly chosen input afresh, or stops hearing.
    pub fn want(&self, listening: bool) {
        let mut inner = self.lock();
        inner.listening = listening;
        inner.retry = true;
        inner.choice += 1;
        inner.audio.clear();
        inner.new = 0;
        inner.words = None;
        self.changed.notify_all();
    }

    /// Fetches or loads the model again now, if it failed.
    pub fn retry(&self) {
        self.lock().retry = true;
        self.changed.notify_all();
    }

    /// Takes the next tenth of a second the ear heard.
    pub fn hear(&self, samples: &[i16]) {
        let mut inner = self.lock();
        if !inner.listening {
            return;
        }
        inner
            .audio
            .extend(samples.iter().map(|s| f32::from(*s) / 32_768.0));
        let over = inner.audio.len().saturating_sub(WINDOW);
        inner.audio.drain(..over);
        inner.new += samples.len();
        if inner.new >= STEP {
            self.changed.notify_all();
        }
    }

    /// Waits until the model hears new words.
    pub async fn new_words(&self) {
        self.heard_new.notified().await;
    }

    /// The model's state, and the words it heard in the last few seconds.
    pub fn heard(&self) -> (SpeechState, Option<HeardWords>) {
        let inner = self.lock();
        if !inner.listening {
            return (SpeechState::Off, None);
        }
        let words = inner.last_read().map(|read| read.words.clone());
        (inner.model.clone(), words)
    }

    /// Notes that something other than the singer is changing what is live.
    pub fn moved_by_hand(&self) {
        self.lock().hand = Some(Instant::now());
    }

    /// The words the singer may move the live slide by: those heard, unless a hand moved it too
    /// lately for them to be about what is up now.
    pub fn sung(&self) -> Option<HeardWords> {
        let inner = self.lock();
        inner
            .last_read()
            .filter(|read| {
                inner
                    .hand
                    .is_none_or(|hand| read.started.duration_since(hand) >= HAND_WINS)
            })
            .map(|read| read.words.clone())
    }

    /// Starts the thread that fetches and loads the model into `dir` once something is chosen,
    /// then reads what is heard, on the GPU when `gpu` is set and on the CPU otherwise.
    pub fn start(self: &Arc<Self>, dir: PathBuf, gpu: bool) {
        tracing::info!(gpu, "speech recognition starting");
        let speech = Arc::clone(self);
        match std::thread::Builder::new()
            .name("speech".into())
            .spawn(move || speech.run(&dir, gpu))
        {
            Ok(thread) => {
                *self.thread.lock().unwrap_or_else(PoisonError::into_inner) = Some(thread);
            }
            Err(error) => tracing::error!("speech recognition didn't start: {error}"),
        }
    }

    /// Lets go of the model and waits for the thread to end, so the GPU it ran on is freed
    /// before the process exits rather than torn down under it. A thread still fetching the model
    /// holds no GPU and may be waiting on the network, so it isn't waited for.
    pub fn stop(&self) {
        let mut inner = self.lock();
        inner.stopping = true;
        let fetching = matches!(inner.model, SpeechState::Fetching { .. });
        drop(inner);
        self.changed.notify_all();
        if fetching {
            tracing::info!("speech stopped while fetching the model");
            return;
        }
        let thread = self
            .thread
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take();
        if let Some(thread) = thread
            && thread.join().is_err()
        {
            tracing::error!("the speech thread panicked");
        }
    }

    fn run(&self, dir: &Path, gpu: bool) {
        whisper_rs::install_logging_hooks();
        let mut model: Option<(WhisperContext, WhisperState)> = None;
        let mut misreads = 0;
        loop {
            let mut inner = self.lock();
            while !inner.listening && !inner.stopping {
                inner = self
                    .changed
                    .wait(inner)
                    .unwrap_or_else(PoisonError::into_inner);
            }
            if inner.stopping {
                tracing::info!(loaded = model.is_some(), "speech stopped, the model let go");
                return;
            }
            drop(inner);
            let Some((context, state)) = &mut model else {
                match self.load(dir, gpu) {
                    Ok(loaded) => {
                        tracing::info!("the speech model is ready");
                        model = Some(loaded);
                        self.lock().model = SpeechState::Ready;
                    }
                    Err(error) => self.failed(&error),
                }
                continue;
            };
            let mut inner = self.lock();
            while inner.listening && !inner.stopping && inner.new < STEP {
                inner = self
                    .changed
                    .wait(inner)
                    .unwrap_or_else(PoisonError::into_inner);
            }
            if !inner.listening || inner.stopping {
                continue;
            }
            inner.new = 0;
            let choice = inner.choice;
            let started = Instant::now();
            let window: Vec<f32> = inner.audio.iter().copied().collect();
            drop(inner);
            if peak_db(&window) < SUNG_DB {
                continue;
            }
            let read = words(context, state, &window);
            misreads = if read.is_ok() { 0 } else { misreads + 1 };
            match read {
                Ok(Some(words)) => {
                    let mut inner = self.lock();
                    if inner.choice == choice {
                        inner.words = Some(Reading {
                            started,
                            ended: Instant::now(),
                            words,
                        });
                        self.heard_new.notify_one();
                    }
                }
                Ok(None) => {}
                Err(error) if misreads < MISREADS_MAX => {
                    tracing::warn!("the speech model couldn't read: {error:#}");
                }
                Err(error) => {
                    model = None;
                    misreads = 0;
                    self.failed(&error);
                }
            }
        }
    }

    /// Says why the model can't be used, then waits until it is worth loading again.
    fn failed(&self, error: &anyhow::Error) {
        let why = format!("{error:#}");
        tracing::warn!(why, "the speech model isn't ready");
        let mut inner = self.lock();
        inner.model = SpeechState::Failed { why };
        inner.retry = false;
        let (mut inner, _) = self
            .changed
            .wait_timeout_while(inner, RETRY, |inner| !inner.retry && !inner.stopping)
            .unwrap_or_else(PoisonError::into_inner);
        inner.retry = false;
    }

    fn load(&self, dir: &Path, gpu: bool) -> Result<(WhisperContext, WhisperState)> {
        let path = self.fetch(dir)?;
        let mut inner = self.lock();
        if inner.stopping {
            bail!("the engine is stopping");
        }
        inner.model = SpeechState::Loading;
        drop(inner);
        let path = path
            .to_str()
            .context("the engine's folder isn't a path the speech model can load from")?;
        let mut params = WhisperContextParameters::default();
        params.use_gpu(gpu);
        let context = WhisperContext::new_with_params(path, params)
            .context("the speech model didn't load")?;
        let state = context
            .create_state()
            .context("the speech model didn't start")?;
        Ok((context, state))
    }

    /// The model in `dir`, checked against its pinned SHA-256, fetched first if it isn't there.
    fn fetch(&self, dir: &Path) -> Result<PathBuf> {
        let path = dir.join(MODEL_FILE);
        if path.exists() {
            if matches_pin(&path)? {
                return Ok(path);
            }
            tracing::warn!(
                "the kept speech model doesn't match its pinned SHA-256; fetching it again"
            );
            std::fs::remove_file(&path).context("removing a speech model that doesn't match")?;
        }
        std::fs::create_dir_all(dir).with_context(|| format!("making {}", dir.display()))?;
        let url = match std::env::var(MODEL_URL_ENV) {
            Err(_) => MODEL_URL.to_owned(),
            Ok(url) if is_loopback(&url) => url,
            Ok(url) => bail!("{MODEL_URL_ENV} takes only http://127.0.0.1:<port>/…, not {url}"),
        };
        self.fetching(0);
        let part = dir.join(format!("{MODEL_FILE}.part"));
        let (mut hash, mut got) = match hashed(&part) {
            Ok((hash, got)) if got < MODEL_BYTES => (hash, got),
            _ => (Sha256::new(), 0),
        };
        tracing::info!(from = got, "fetching the speech model, once");
        let agent: ureq::Agent = ureq::Agent::config_builder()
            .tls_config(
                ureq::tls::TlsConfig::builder()
                    .provider(ureq::tls::TlsProvider::NativeTls)
                    .root_certs(ureq::tls::RootCerts::PlatformVerifier)
                    .build(),
            )
            .https_only(!is_loopback(&url))
            .proxy(None)
            .max_redirects(4)
            .timeout_connect(Some(Duration::from_secs(15)))
            .timeout_recv_response(Some(Duration::from_secs(30)))
            .timeout_per_read(Some(STALLED_FOR))
            .user_agent(format!(
                "LivePresenter/{} (Decima Labs)",
                env!("CARGO_PKG_VERSION")
            ))
            .build()
            .into();
        let response = agent
            .get(&url)
            .header("Range", format!("bytes={got}-"))
            .call()
            .context("the speech model couldn't be fetched")?;
        let carries_on = got > 0
            && response
                .headers()
                .get("content-range")
                .and_then(|range| range.to_str().ok())
                .is_some_and(|range| range.starts_with(&format!("bytes {got}-")));
        if !carries_on {
            (hash, got) = (Sha256::new(), 0);
        }
        let mut file = std::fs::OpenOptions::new()
            .create(true)
            .append(carries_on)
            .write(true)
            .truncate(!carries_on)
            .open(&part)
            .context("making the speech model's file")?;
        let mut body = response
            .into_body()
            .into_with_config()
            .limit(MODEL_BYTES - got + 1)
            .reader();
        let mut buffer = vec![0u8; 1 << 20];
        let kept = loop {
            // What came down before the connection broke, or the engine stopped, is carried on from.
            let read = body
                .read(&mut buffer)
                .context("the speech model stopped coming down")?;
            if self.lock().stopping {
                bail!("the engine is stopping");
            }
            let bytes = buffer.get(..read).unwrap_or_default();
            hash.update(bytes);
            got += read as u64;
            self.fetching(got);
            if let Err(error) = file.write_all(bytes) {
                break Err(error).context("writing the speech model");
            }
            if read == 0 {
                break Ok(());
            }
        }
        .and_then(|()| {
            if got != MODEL_BYTES || crate::tokens::hex(&hash.finalize()) != MODEL_SHA256 {
                bail!(
                    "the speech model that came down didn't match its pinned SHA-256, so it wasn't kept"
                );
            }
            file.sync_all().context("writing the speech model")?;
            std::fs::rename(&part, &path).context("keeping the speech model")
        });
        if kept.is_err() {
            let _ = std::fs::remove_file(&part);
        }
        kept.map(|()| path)
    }

    fn fetching(&self, got: u64) {
        self.lock().model = SpeechState::Fetching {
            percent: u8::try_from((got * 100 / MODEL_BYTES).min(99)).unwrap_or(99),
        };
    }

    fn lock(&self) -> MutexGuard<'_, Inner> {
        self.inner.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn matches_pin(path: &Path) -> Result<bool> {
    let (hash, read) = hashed(path)?;
    Ok(read == MODEL_BYTES && crate::tokens::hex(&hash.finalize()) == MODEL_SHA256)
}

/// The SHA-256 of what is in the file so far, and its length.
fn hashed(path: &Path) -> Result<(Sha256, u64)> {
    let mut file =
        std::fs::File::open(path).with_context(|| format!("reading {}", path.display()))?;
    let mut hash = Sha256::new();
    let mut read: u64 = 0;
    let mut buffer = vec![0u8; 1 << 20];
    loop {
        let got = file
            .read(&mut buffer)
            .with_context(|| format!("reading {}", path.display()))?;
        if got == 0 {
            break;
        }
        hash.update(buffer.get(..got).unwrap_or_default());
        read += got as u64;
    }
    Ok((hash, read))
}

fn is_loopback(url: &str) -> bool {
    url.strip_prefix("http://127.0.0.1:")
        .and_then(|rest| rest.split_once('/'))
        .is_some_and(|(port, _)| port.parse::<u16>().is_ok())
}

/// The words the model hears in `window`, if it hears any it's willing to call speech.
fn words(
    context: &WhisperContext,
    state: &mut WhisperState,
    window: &[f32],
) -> Result<Option<HeardWords>> {
    let mut params = FullParams::new(SamplingStrategy::Greedy { best_of: 1 });
    params.set_language(Some("en"));
    params.set_no_context(true);
    params.set_single_segment(true);
    params.set_no_timestamps(true);
    params.set_suppress_blank(true);
    params.set_suppress_nst(true);
    params.set_print_special(false);
    params.set_print_progress(false);
    params.set_print_realtime(false);
    params.set_print_timestamps(false);
    params.set_no_speech_thold(NO_SPEECH);
    state
        .full(params, window)
        .context("the speech model couldn't read what was heard")?;
    let end = context.token_eot();
    let mut text = String::new();
    let mut sure = Vec::new();
    for segment in state.as_iter() {
        if segment.no_speech_probability() > NO_SPEECH {
            continue;
        }
        text.push_str(&segment.to_str_lossy().unwrap_or_default());
        for at in 0..segment.n_tokens() {
            if let Some(token) = segment.get_token(at)
                && token.token_id() < end
            {
                sure.push(token.token_probability());
            }
        }
    }
    let text = spoken(&text);
    if text.is_empty() || sure.is_empty() {
        return Ok(None);
    }
    #[expect(clippy::cast_precision_loss, reason = "a few dozen tokens")]
    let mean = sure.iter().sum::<f32>() / sure.len() as f32;
    #[expect(
        clippy::cast_possible_truncation,
        clippy::cast_sign_loss,
        reason = "clamped to 0 to 100 first"
    )]
    let sure = (mean * 100.0).clamp(0.0, 100.0).round() as u8;
    Ok(Some(HeardWords { text, sure }))
}

/// `text` without what the model marks as not sung, such as `[Music]` or `(singing)`, or
/// characters that aren't words, on one line.
fn spoken(text: &str) -> String {
    let mut out = String::new();
    let mut depth = 0u32;
    for c in text.chars() {
        match c {
            '[' | '(' => depth += 1,
            ']' | ')' => depth = depth.saturating_sub(1),
            '♪' | '♫' => {}
            c if depth == 0 && !c.is_control() => out.push(c),
            _ => {}
        }
    }
    out.split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .chars()
        .take(WORDS_MAX_CHARS)
        .collect()
}

fn peak_db(window: &[f32]) -> f32 {
    let peak = window.iter().fold(0.0f32, |peak, s| peak.max(s.abs()));
    if peak == 0.0 {
        return f32::NEG_INFINITY;
    }
    20.0 * peak.log10()
}
