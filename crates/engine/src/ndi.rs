use std::collections::HashMap;
use std::collections::hash_map::Entry;
use std::path::PathBuf;
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use anyhow::{Context as _, Result};
use livepresenter_api::{
    NdiChoice, NdiFeed, NdiRuntime, NdiSender, NdiStatus, ndi_name_fault, ndi_name_key,
};
use livepresenter_decklink_sys::ndi as sys;
use winit::event_loop::EventLoopProxy;

use crate::app::UserEvent;
use crate::ffmpeg::SOUND_RATE;
use crate::home::{parse_own_file, replace_own_file};
use crate::tokens::{digest_bytes, read_if_present};

pub const LIBRARY_ENV: &str = "LIVEPRESENTER_NDI_LIBRARY";
const LOADING: &str = "the NDI runtime is still loading";
const STARTING: &str = "not going out yet; the NDI runtime hasn't started it";

/// How often the newest frame is sent again while the screen doesn't change, so a receiver that
/// joins late gets a picture.
const RESEND: Duration = Duration::from_secs(1);
const STOP_WAIT: Duration = Duration::from_secs(2);
/// How often a runtime that didn't load is tried again, so one installed later is taken up.
const RELOAD: Duration = Duration::from_secs(5);
/// Sound held for the senders, a second of stereo, past which the oldest is dropped so a
/// stalled runtime can't grow it.
const SOUND_HELD: usize = SOUND_RATE as usize * 2;
/// The feeds that carry sound; the words overlay is keyed over a picture that has its own.
const SOUNDED: [NdiFeed; 2] = [NdiFeed::Audience, NdiFeed::Stream];

#[derive(Debug, thiserror::Error)]
pub enum Refusal {
    #[error("{0}")]
    Choice(&'static str),
    #[error("{0}")]
    Unavailable(String),
    #[error("{0}")]
    Store(&'static str),
}

/// One frame of a feed: BGRA rows with no padding.
#[derive(Debug)]
pub struct Frame {
    pub bgra: Vec<u8>,
    pub width: u32,
    pub height: u32,
}

/// NDI output. The runtime loads and the senders run on their own thread, so a runtime that hangs
/// holds only that thread, and the renderer only ever replaces each feed's newest frame.
#[derive(Debug, Clone)]
pub struct Ndi {
    inner: Arc<Inner>,
}

#[derive(Debug)]
struct Inner {
    state: Mutex<State>,
    wake: Condvar,
}

#[derive(Debug)]
struct State {
    runtime: NdiRuntime,
    chosen: NdiChoice,
    path: PathBuf,
    on_disk: Option<String>,
    /// Frames drawn since the sender thread last looked, newest per feed.
    frames: HashMap<NdiFeed, Frame>,
    /// Video sound and walk-in music mixed since the sender thread last looked, interleaved stereo.
    sound: Vec<f32>,
    /// What the sender thread last did with each feed: the name it went out under, its
    /// receivers and why it isn't going out, if it isn't.
    senders: HashMap<NdiFeed, (String, u32, Option<String>)>,
    /// The loaded runtime and its finder, for taking sources in as live inputs. The finder has its
    /// own lock, so asking it never holds this one, which the renderer needs.
    receiving: Option<(sys::Ndi, Arc<Mutex<sys::Finder>>)>,
    stopping: bool,
    stopped: bool,
}

impl Ndi {
    /// # Errors
    /// The settings file can't be read, or isn't one this engine wrote.
    pub fn start(path: PathBuf, proxy: EventLoopProxy<UserEvent>) -> Result<Self> {
        let move_aside = || {
            format!(
                "{} isn't a valid NDI settings file; move it aside to start with no NDI output",
                path.display()
            )
        };
        let on_disk = read_if_present(&path).with_context(move_aside)?;
        let chosen = match &on_disk {
            Some(bytes) => load(bytes).with_context(move_aside)?,
            None => NdiChoice::default(),
        };
        let inner = Arc::new(Inner {
            state: Mutex::new(State {
                runtime: NdiRuntime {
                    available: false,
                    version: None,
                    problem: Some(LOADING.into()),
                    install_url: sys::RUNTIME_DOWNLOAD.into(),
                },
                chosen,
                path,
                on_disk: on_disk.as_deref().map(digest_bytes),
                frames: HashMap::new(),
                sound: Vec::new(),
                senders: HashMap::new(),
                receiving: None,
                stopping: false,
                stopped: false,
            }),
            wake: Condvar::new(),
        });
        let worker = Arc::clone(&inner);
        let started = std::thread::Builder::new()
            .name("ndi".into())
            .spawn(move || serve(&worker, &proxy));
        if let Err(error) = started {
            tracing::warn!(%error, "NDI output is off: no thread to load the runtime on");
            let mut state = inner.lock();
            state.runtime.problem = Some("NDI output is off; see the engine log".into());
            state.stopped = true;
        }
        Ok(Self { inner })
    }

    pub fn status(&self) -> NdiStatus {
        let state = self.inner.lock();
        let senders = NdiFeed::ALL
            .into_iter()
            .filter_map(|feed| {
                let name = state.chosen.get(feed)?.clone();
                let (receivers, problem) = match state.senders.get(&feed) {
                    Some((sent, receivers, problem)) if *sent == name => {
                        (*receivers, problem.clone())
                    }
                    _ => (0, Some(STARTING.into())),
                };
                Some(NdiSender {
                    feed,
                    name,
                    receivers,
                    problem,
                })
            })
            .collect();
        NdiStatus {
            runtime: state.runtime.clone(),
            senders,
            notice: sys::TRADEMARK.into(),
            about_url: sys::ABOUT_LINK.into(),
        }
    }

    /// The feeds that go out, which the renderer draws a frame of on each change.
    pub fn wanted(&self) -> Vec<NdiFeed> {
        let state = self.inner.lock();
        if !state.runtime.available {
            return Vec::new();
        }
        NdiFeed::ALL
            .into_iter()
            .filter(|&feed| state.chosen.get(feed).is_some())
            .collect()
    }

    pub fn send(&self, feed: NdiFeed, frame: Frame) {
        let mut state = self.inner.lock();
        state.frames.insert(feed, frame);
        self.inner.wake.notify_all();
    }

    /// Sends the mixed sound, interleaved stereo at [`SOUND_RATE`], with the audience and stream
    /// screens.
    pub fn send_sound(&self, stereo: &[f32]) {
        let mut state = self.inner.lock();
        if !state.runtime.available || SOUNDED.iter().all(|&feed| state.chosen.get(feed).is_none())
        {
            return;
        }
        state.sound.extend_from_slice(stereo);
        let over = state.sound.len().saturating_sub(SOUND_HELD);
        state.sound.drain(..over);
        self.inner.wake.notify_all();
    }

    /// Sends each feed of `choice` under its name and stops the rest, keeping the choice across
    /// restarts.
    ///
    /// # Errors
    /// A name is malformed or used twice, the runtime isn't loaded, or the choice couldn't be kept.
    /// Also says whether the choice changed what goes out, so an unchanged one draws nothing.
    pub fn choose(&self, choice: NdiChoice) -> Result<(NdiStatus, bool), Refusal> {
        let names: Vec<&String> = NdiFeed::ALL
            .into_iter()
            .filter_map(|feed| choice.get(feed))
            .collect();
        if names.iter().any(|name| ndi_name_fault(name).is_some()) {
            return Err(Refusal::Choice(livepresenter_api::NDI_NAME_RULE));
        }
        if names.iter().enumerate().any(|(i, name)| {
            let key = ndi_name_key(name);
            names
                .iter()
                .skip(i + 1)
                .any(|other| ndi_name_key(other) == key)
        }) {
            return Err(Refusal::Choice(
                "each feed needs its own NDI name, so receivers can tell them apart",
            ));
        }
        {
            let mut state = self.inner.lock();
            if !names.is_empty() && !state.runtime.available {
                let why = state.runtime.problem.clone().unwrap_or_default();
                return Err(Refusal::Unavailable(why));
            }
            if state.chosen == choice {
                drop(state);
                return Ok((self.status(), false));
            }
            save(&mut state, &choice)?;
            for feed in NdiFeed::ALL {
                if choice.get(feed).is_none() {
                    state.frames.remove(&feed);
                    state.senders.remove(&feed);
                }
            }
            state.chosen = choice;
            self.inner.wake.notify_all();
        }
        Ok((self.status(), true))
    }
}

impl Ndi {
    /// Takes every NDI source off the network and shuts the runtime down, waiting a little for a
    /// runtime that is slow to let go.
    pub fn stop(&self) {
        let mut state = self.inner.lock();
        state.stopping = true;
        self.inner.wake.notify_all();
        let deadline = Instant::now() + STOP_WAIT;
        while !state.stopped {
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                tracing::warn!("the NDI runtime didn't shut down in time");
                return;
            }
            state = self
                .inner
                .wake
                .wait_timeout(state, left)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
    }
}

impl Ndi {
    /// The NDI sources found on the network so far; none without the runtime.
    pub fn sources(&self) -> Vec<String> {
        let finder = self
            .inner
            .lock()
            .receiving
            .as_ref()
            .map(|(_, finder)| Arc::clone(finder));
        finder.map_or_default(|finder| {
            finder
                .lock()
                .unwrap_or_else(PoisonError::into_inner)
                .sources()
        })
    }

    /// A receiver taking the NDI source called `name`.
    ///
    /// # Errors
    /// The runtime isn't loaded, or wouldn't make a receiver.
    pub fn receiver(&self, name: &str) -> Result<sys::Receiver> {
        let state = self.inner.lock();
        let Some((ndi, _)) = &state.receiving else {
            let why = state.runtime.problem.clone();
            anyhow::bail!("NDI isn't available: {}", why.as_deref().unwrap_or(LOADING));
        };
        let ndi = ndi.clone();
        drop(state);
        Ok(ndi.receiver(name)?)
    }
}

impl Inner {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn load(bytes: &[u8]) -> Result<NdiChoice> {
    let choice: NdiChoice = parse_own_file(bytes)?;
    for feed in NdiFeed::ALL {
        if let Some(fault) = choice.get(feed).and_then(|name| ndi_name_fault(name)) {
            anyhow::bail!("the {} name {fault}", feed.as_str());
        }
    }
    Ok(choice)
}

fn save(state: &mut State, choice: &NdiChoice) -> Result<(), Refusal> {
    let bytes = serde_json::to_vec_pretty(choice)
        .map_err(|_| Refusal::Store("the NDI settings couldn't be written"))?;
    match replace_own_file(&state.path, state.on_disk.as_deref(), &bytes) {
        Ok(digest) => {
            state.on_disk = Some(digest);
            Ok(())
        }
        Err(error) => {
            tracing::error!(
                error = format!("{error:#}"),
                "couldn't save the NDI settings"
            );
            Err(Refusal::Store(
                "ndi.json couldn't be saved or was changed outside the engine; see the engine log",
            ))
        }
    }
}

/// Loads the runtime, then sends each chosen feed's newest frame as it arrives, and again every
/// second while nothing changes.
fn serve(inner: &Inner, proxy: &EventLoopProxy<UserEvent>) {
    if let Some(ndi) = loaded(inner) {
        // What went live before the runtime was ready was never drawn for it.
        let _ = proxy.send_event(UserEvent::NdiChosen);
        send_until_stopped(inner, &ndi);
    }
    let receiving = inner.lock().receiving.take();
    drop(receiving);
    inner.lock().stopped = true;
    inner.wake.notify_all();
}

/// The runtime once it loads, tried again until it does; none if the engine stops first.
fn loaded(inner: &Inner) -> Option<sys::Ndi> {
    let ndi = loop {
        let why = match load_runtime() {
            Ok(ndi) => break ndi,
            Err(error) => error,
        };
        let mut state = inner.lock();
        let problem = Some(why.to_string());
        if state.runtime.problem != problem {
            if matches!(why, sys::NdiError::Missing) {
                tracing::info!("NDI output is off: {why}");
            } else {
                tracing::warn!(error = %why, "NDI output is off");
            }
            state.runtime = described(None, problem);
        }
        let state = inner
            .wake
            .wait_timeout_while(state, RELOAD, |state| !state.stopping)
            .unwrap_or_else(PoisonError::into_inner)
            .0;
        if state.stopping {
            return None;
        }
    };
    tracing::info!(
        runtime = %ndi.path().display(),
        version = ndi.version(),
        "NDI runtime loaded"
    );
    let finder = ndi.finder();
    let mut state = inner.lock();
    state.runtime = described(Some(ndi.version().to_owned()), None);
    match finder {
        Ok(finder) => state.receiving = Some((ndi.clone(), Arc::new(Mutex::new(finder)))),
        Err(error) => tracing::warn!(%error, "NDI sources can't be taken in"),
    }
    drop(state);
    Some(ndi)
}

fn send_until_stopped(inner: &Inner, ndi: &sys::Ndi) {
    let mut running: HashMap<NdiFeed, (String, sys::Sender)> = HashMap::new();
    let mut frames: HashMap<NdiFeed, Frame> = HashMap::new();
    let mut pictured = Instant::now();
    loop {
        let (chosen, drawn, sound) = {
            let state = inner.lock();
            let mut state = if state.frames.is_empty() && state.sound.is_empty() && !state.stopping
            {
                inner
                    .wake
                    .wait_timeout(state, RESEND)
                    .unwrap_or_else(PoisonError::into_inner)
                    .0
            } else {
                state
            };
            if state.stopping {
                return;
            }
            (
                state.chosen.clone(),
                std::mem::take(&mut state.frames),
                std::mem::take(&mut state.sound),
            )
        };
        let picture_due = !drawn.is_empty() || pictured.elapsed() >= RESEND;
        if picture_due {
            pictured = Instant::now();
        }
        frames.extend(drawn);
        running.retain(|feed, (name, _)| chosen.get(*feed) == Some(name));
        frames.retain(|feed, _| chosen.get(*feed).is_some());
        let mut report = HashMap::new();
        for feed in NdiFeed::ALL {
            let Some(name) = chosen.get(feed) else {
                continue;
            };
            if let Entry::Vacant(slot) = running.entry(feed) {
                match ndi.sender(name) {
                    Ok(sender) => {
                        slot.insert((name.clone(), sender));
                    }
                    Err(error) => {
                        report.insert(feed, (name.clone(), 0, Some(error.to_string())));
                        continue;
                    }
                }
            }
            let Some((_, sender)) = running.get_mut(&feed) else {
                continue;
            };
            if SOUNDED.contains(&feed) {
                sender.send_sound(&sound, SOUND_RATE);
            }
            let sent = frames.get(&feed).filter(|_| picture_due).map(|frame| {
                sender.send(
                    &frame.bgra,
                    frame.width,
                    frame.height,
                    frame.width * 4,
                    feed == NdiFeed::Overlay,
                )
            });
            let problem = match sent {
                Some(Err(error)) => Some(error.to_string()),
                _ => None,
            };
            report.insert(feed, (name.clone(), sender.connections(), problem));
        }
        inner.lock().senders = report;
    }
}

fn described(version: Option<String>, problem: Option<String>) -> NdiRuntime {
    NdiRuntime {
        available: problem.is_none(),
        version,
        problem,
        install_url: sys::RUNTIME_DOWNLOAD.into(),
    }
}

/// The runtime the operator named, else the first where NDI's installers put it.
fn load_runtime() -> Result<sys::Ndi, sys::NdiError> {
    match std::env::var_os(LIBRARY_ENV).filter(|path| !path.is_empty()) {
        Some(path) => sys::Ndi::load(&PathBuf::from(path)),
        None => sys::Ndi::find(&sys::Ndi::installed_paths()),
    }
}
