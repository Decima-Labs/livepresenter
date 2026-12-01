use std::collections::{BTreeMap, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError, SyncSender, TrySendError, sync_channel};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, ensure};
use livepresenter_api::{
    DeckLinkAudience, DeckLinkAudienceChoice, DeckLinkCard, DeckLinkMode, DeckLinkOutput,
    DeckLinkReport, DeckLinkStatus, Duplex, Keying, PixelFormat, VideoConnection,
};
use livepresenter_decklink_sys::{
    Connection, Endpoint, EnumerateError, LoadError, Mode, OutputError, Shim,
};
use serde::{Deserialize, Serialize};
use tokio::sync::oneshot;
use winit::event_loop::EventLoopProxy;

use crate::app::UserEvent;
use crate::home::{parse_own_file, replace_own_file};
use crate::tokens::{digest_bytes, read_if_present};

pub const SHIM_ENV: &str = "LIVEPRESENTER_DECKLINK_SHIM";
const ANSWER_WITHIN: Duration = Duration::from_secs(5);
const RETRY_EVERY: Duration = Duration::from_secs(2);
const MOST_READERS: usize = 64;
const MOST_CHANGES: usize = 4;
const STUCK: &str =
    "the DeckLink shim isn't answering; restart the engine once Desktop Video is working";
const UNFINISHED: &str =
    "the DeckLink card hasn't finished that change; read the output's status to see where it ended";
const OFF: &str = "DeckLink output is off; see the engine log";
/// Formats a mode may offer, best first: BGRA needs no conversion, and 10-bit keeps more of the
/// picture than 8-bit YUV when the card converts.
const PREFERRED: [PixelFormat; 4] = [
    PixelFormat::Bgra8,
    PixelFormat::Yuv10,
    PixelFormat::Rgb10,
    PixelFormat::Yuv8,
];

/// The shim lives on its own thread, which loads it once and answers requests one at a time. A
/// shim that hangs then holds only that thread: start, other requests and shutdown go on without
/// it, and a request made meanwhile says the shim isn't answering.
#[derive(Debug)]
pub struct DeckLink {
    queue: Arc<Queue>,
    feed: Arc<Feed>,
}

/// What waits for the shim's thread. Readers wait in lists the thread answers together, so however
/// many read at once they cost one wake-up and one enumeration, and can't crowd out a change.
#[derive(Debug)]
struct Queue {
    waiting: Mutex<Waiting>,
    wake: SyncSender<()>,
}

type Answer<T> = oneshot::Sender<T>;

#[derive(Debug, Default)]
struct Waiting {
    reports: Vec<Answer<DeckLinkReport>>,
    statuses: Vec<Answer<DeckLinkStatus>>,
    changes: VecDeque<Change>,
}

type Change = (
    Option<DeckLinkAudienceChoice>,
    Answer<Result<DeckLinkStatus, Refusal>>,
);

enum Unanswered {
    NotTaken(&'static str),
    Late,
}

/// What the renderer hands the audience output: the size to draw at while one is running, and
/// the newest frame, which replaces one the output hasn't taken yet so a slow card never makes
/// frames queue up.
#[derive(Debug)]
pub struct Feed {
    size: AtomicU64,
    latest: Mutex<Option<Frame>>,
    queue: Arc<Queue>,
}

#[derive(Debug)]
pub struct Frame {
    pub bgra: Vec<u8>,
    pub width: u32,
    pub height: u32,
}

#[derive(Debug, thiserror::Error)]
pub enum Refusal {
    #[error("{0}")]
    Choice(String),
    #[error("{0}")]
    Failed(String),
    #[error("{0}")]
    Store(String),
    #[error("{0}")]
    Unfinished(String),
}

/// The settings kept in the home: where the audience screen goes out.
#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Saved {
    audience: Option<Chosen>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Chosen {
    output: String,
    connection: VideoConnection,
    mode: String,
    format: PixelFormat,
}

#[derive(Debug)]
struct Running {
    output: u64,
    width: u32,
    height: u32,
}

struct Worker {
    shim: Result<Shim, String>,
    path: PathBuf,
    on_disk: Option<String>,
    audience: Option<Chosen>,
    running: Option<Running>,
    problem: Option<String>,
    tried: Instant,
    feed: Arc<Feed>,
    proxy: EventLoopProxy<UserEvent>,
}

/// A choice an output offers now, with what the shim needs to start it.
struct Offered {
    chosen: Chosen,
    output: u64,
    connection: Connection,
    format: livepresenter_decklink_sys::PixelFormat,
    mode: Mode,
}

impl DeckLink {
    /// # Errors
    /// The settings file can't be read, or isn't one this engine wrote.
    pub fn start(path: PathBuf, proxy: EventLoopProxy<UserEvent>) -> Result<Self> {
        let move_aside = || {
            format!(
                "{} isn't a valid DeckLink settings file; move it aside to start with no output",
                path.display()
            )
        };
        let on_disk = read_if_present(&path).with_context(move_aside)?;
        let saved = match &on_disk {
            Some(bytes) => load(bytes).with_context(move_aside)?,
            None => Saved::default(),
        };
        let (wake, woken) = sync_channel(1);
        let queue = Arc::new(Queue {
            waiting: Mutex::default(),
            wake,
        });
        let feed = Arc::new(Feed {
            size: AtomicU64::new(0),
            latest: Mutex::new(None),
            queue: Arc::clone(&queue),
        });
        let worker = Worker {
            shim: Err(OFF.into()),
            path,
            on_disk: on_disk.as_deref().map(digest_bytes),
            audience: saved.audience,
            running: None,
            problem: None,
            tried: Instant::now(),
            feed: Arc::clone(&feed),
            proxy,
        };
        let served = Arc::clone(&queue);
        let started = std::thread::Builder::new()
            .name("decklink".into())
            .spawn(move || serve(worker, &served, &woken));
        if let Err(error) = started {
            tracing::warn!(%error, "DeckLink output is off: no thread to run the shim on");
        }
        Ok(Self { queue, feed })
    }

    pub fn feed(&self) -> Arc<Feed> {
        Arc::clone(&self.feed)
    }

    pub async fn report(&self) -> DeckLinkReport {
        self.ask(|waiting, answer| reader(waiting, answer, |w| &mut w.reports))
            .await
            .unwrap_or_else(|unanswered| unavailable(unanswered.why().into()))
    }

    /// # Errors
    /// The shim isn't answering.
    pub async fn status(&self) -> Result<DeckLinkStatus, Refusal> {
        self.ask(|waiting, answer| reader(waiting, answer, |w| &mut w.statuses))
            .await
            .map_err(|unanswered| Refusal::Failed(unanswered.why().into()))
    }

    /// Sends the audience screen to `choice`, or stops sending it when None.
    ///
    /// # Errors
    /// No output offers the choice, the card wouldn't start or stop, or the choice couldn't be
    /// kept; the output that was running before then carries on. A change the card is still
    /// making when the answer is due is `Unfinished`.
    pub async fn choose(
        &self,
        choice: Option<DeckLinkAudienceChoice>,
    ) -> Result<DeckLinkStatus, Refusal> {
        self.ask(|waiting, answer| {
            let room = waiting.changes.len() < MOST_CHANGES;
            if room {
                waiting.changes.push_back((choice, answer));
            }
            room
        })
        .await
        .map_err(|unanswered| match unanswered {
            Unanswered::NotTaken(why) => Refusal::Failed(why.into()),
            Unanswered::Late => Refusal::Unfinished(UNFINISHED.into()),
        })?
    }

    async fn ask<T>(
        &self,
        add: impl FnOnce(&mut Waiting, Answer<T>) -> bool,
    ) -> Result<T, Unanswered> {
        let (reply, answer) = oneshot::channel();
        if !add(&mut self.queue.lock(), reply) {
            return Err(Unanswered::NotTaken(STUCK));
        }
        if let Err(TrySendError::Disconnected(())) = self.queue.wake.try_send(()) {
            return Err(Unanswered::NotTaken(OFF));
        }
        match tokio::time::timeout(ANSWER_WITHIN, answer).await {
            Ok(Ok(answer)) => Ok(answer),
            Ok(Err(_)) | Err(_) => Err(Unanswered::Late),
        }
    }
}

impl Unanswered {
    const fn why(&self) -> &'static str {
        match self {
            Self::NotTaken(why) => why,
            Self::Late => STUCK,
        }
    }
}

fn reader<T>(
    waiting: &mut Waiting,
    answer: Answer<T>,
    list: impl FnOnce(&mut Waiting) -> &mut Vec<Answer<T>>,
) -> bool {
    let room = waiting.reports.len() + waiting.statuses.len() < MOST_READERS;
    if room {
        list(waiting).push(answer);
    }
    room
}

impl Queue {
    fn lock(&self) -> MutexGuard<'_, Waiting> {
        self.waiting.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

impl Feed {
    /// The size to draw the audience screen at for the output, while one is running.
    pub fn size(&self) -> Option<(u32, u32)> {
        let packed = self.size.load(Ordering::Acquire);
        let width = u32::try_from(packed >> 32).ok()?;
        let height = u32::try_from(packed & u64::from(u32::MAX)).ok()?;
        (packed != 0).then_some((width, height))
    }

    pub fn send(&self, frame: Frame) {
        *self.latest.lock().unwrap_or_else(PoisonError::into_inner) = Some(frame);
        let _ = self.queue.wake.try_send(());
    }

    fn set_size(&self, size: Option<(u32, u32)>) {
        let packed = size.map_or(0, |(width, height)| {
            (u64::from(width) << 32) | u64::from(height)
        });
        self.size.store(packed, Ordering::Release);
    }

    fn take(&self) -> Option<Frame> {
        self.latest
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .take()
    }
}

fn load(bytes: &[u8]) -> Result<Saved> {
    let saved: Saved = parse_own_file(bytes)?;
    if let Some(chosen) = &saved.audience {
        ensure!(
            output_id(&chosen.output).is_some(),
            "its output isn't a 16-digit hex id"
        );
        ensure!(mode_code(&chosen.mode), "its mode isn't a four-letter code");
    }
    Ok(saved)
}

fn output_id(hex: &str) -> Option<u64> {
    if hex.len() == 16 && hex.bytes().all(|b| b.is_ascii_hexdigit()) {
        u64::from_str_radix(hex, 16).ok()
    } else {
        None
    }
}

fn mode_code(code: &str) -> bool {
    code.len() == 4 && code.bytes().all(|b| b.is_ascii_alphanumeric())
}

fn unavailable(why: String) -> DeckLinkReport {
    DeckLinkReport {
        unavailable: Some(why),
        cards: Vec::new(),
    }
}

/// Answers every caller still waiting for a list with one enumeration, so callers who gave up
/// don't each cost a call into the shim, and sends only the newest frame each time round. A kept
/// choice that isn't running is tried again on a timer, never by a read, so a read reports an
/// outage rather than hiding it.
fn serve(mut worker: Worker, queue: &Queue, woken: &Receiver<()>) {
    worker.shim = load_shim();
    worker.bring_up();
    loop {
        let wait = worker.retry_in();
        let woke = match wait {
            Some(wait) => woken.recv_timeout(wait),
            None => woken.recv().map_err(|_| RecvTimeoutError::Disconnected),
        };
        if woke == Err(RecvTimeoutError::Disconnected) {
            return;
        }
        if worker.retry_in() == Some(Duration::ZERO) {
            worker.bring_up();
        }
        let Waiting {
            mut reports,
            statuses,
            changes,
        } = std::mem::take(&mut *queue.lock());
        for (choice, reply) in changes {
            if !reply.is_closed() {
                let _ = reply.send(worker.choose(choice));
            }
        }
        if !statuses.is_empty() {
            let status = worker.status();
            for reply in statuses {
                let _ = reply.send(status.clone());
            }
        }
        worker.send_frame();
        reports.retain(|reply| !reply.is_closed());
        if reports.is_empty() {
            continue;
        }
        let report = report(&mut worker.shim);
        for reply in reports {
            let _ = reply.send(report.clone());
        }
    }
}

impl Worker {
    /// How long until the kept choice should be tried again, when it isn't running.
    fn retry_in(&self) -> Option<Duration> {
        (self.audience.is_some() && self.running.is_none() && self.shim.is_ok())
            .then(|| RETRY_EVERY.saturating_sub(self.tried.elapsed()))
    }

    fn status(&self) -> DeckLinkStatus {
        DeckLinkStatus {
            audience: self.audience.clone().map(|chosen| DeckLinkAudience {
                output: chosen.output,
                connection: chosen.connection,
                mode: chosen.mode,
                format: chosen.format,
                running: self.running.is_some(),
                problem: self.problem.clone(),
            }),
        }
    }

    /// Starts the kept choice, if there is one, noting why when it can't be.
    fn bring_up(&mut self) {
        self.tried = Instant::now();
        let Some(chosen) = self.audience.clone() else {
            return;
        };
        let wanted = DeckLinkAudienceChoice {
            output: chosen.output,
            connection: chosen.connection,
            mode: chosen.mode,
            format: Some(chosen.format),
        };
        let was = self.problem.clone();
        let started = self
            .offered(&wanted)
            .and_then(|offered| self.start(&offered));
        if let (Ok(()), Some(was)) = (&started, was) {
            tracing::info!(was, "the DeckLink audience output is running again");
        }
        if let Err(refusal) = started {
            let why = refusal.to_string();
            if self.problem.as_deref() != Some(why.as_str()) {
                tracing::warn!(why, "the DeckLink audience output isn't running");
            }
            self.problem = Some(why);
        }
    }

    fn choose(
        &mut self,
        choice: Option<DeckLinkAudienceChoice>,
    ) -> Result<DeckLinkStatus, Refusal> {
        self.unchanged_on_disk()?;
        let Some(choice) = choice else {
            self.halt()?;
            if let Err(refusal) = self.save(None) {
                self.bring_up();
                return Err(refusal);
            }
            self.audience = None;
            self.problem = None;
            tracing::info!("stopped sending the audience screen to DeckLink");
            return Ok(self.status());
        };
        let offered = self.offered(&choice)?;
        if self.audience.as_ref() == Some(&offered.chosen) && self.running.is_some() {
            return Ok(self.status());
        }
        self.halt()?;
        if let Err(refusal) = self.start(&offered) {
            self.bring_up();
            return Err(refusal);
        }
        if let Err(refusal) = self.save(Some(offered.chosen.clone())) {
            if self.halt().is_ok() {
                self.bring_up();
            }
            return Err(refusal);
        }
        tracing::info!(
            output = offered.chosen.output,
            mode = offered.chosen.mode,
            "the audience screen goes out on a DeckLink output"
        );
        self.audience = Some(offered.chosen);
        self.problem = None;
        Ok(self.status())
    }

    /// What the card offers that matches `choice` now, with the best format when none is named.
    fn offered(&mut self, choice: &DeckLinkAudienceChoice) -> Result<Offered, Refusal> {
        let refused = |why: &str| Refusal::Choice(why.to_owned());
        let output = output_id(&choice.output)
            .ok_or_else(|| refused("the output must be a 16-digit hex persistent id"))?;
        let shim = self
            .shim
            .as_mut()
            .map_err(|why| Refusal::Failed(why.clone()))?;
        let failed = |error: EnumerateError| Refusal::Failed(error.to_string());
        let endpoint = shim
            .endpoints()
            .map_err(failed)?
            .into_iter()
            .find(|endpoint| endpoint.persistent_id == output)
            .ok_or_else(|| refused("no DeckLink output has that persistent id now"))?;
        let mode = shim
            .modes(&endpoint)
            .map_err(failed)?
            .into_iter()
            .filter(sixteen_by_nine)
            .find(|mode| mode.code == choice.mode)
            .ok_or_else(|| refused("that output has no 16:9 mode with that code"))?;
        let wire = mode
            .connections
            .iter()
            .copied()
            .find(|offered| connection(*offered) == choice.connection)
            .ok_or_else(|| refused("that output can't send that mode on that connection"))?;
        let not_offered = || refused("that mode isn't offered in that pixel format");
        let picked = match choice.format {
            Some(wanted) => mode
                .formats
                .iter()
                .copied()
                .find(|offered| format(*offered) == wanted),
            None => PREFERRED.into_iter().find_map(|best| {
                mode.formats
                    .iter()
                    .copied()
                    .find(|offered| format(*offered) == best)
            }),
        }
        .ok_or_else(not_offered)?;
        Ok(Offered {
            chosen: Chosen {
                output: format!("{output:016x}"),
                connection: choice.connection,
                mode: mode.code.clone(),
                format: format(picked),
            },
            output,
            connection: wire,
            format: picked,
            mode,
        })
    }

    fn start(&mut self, offered: &Offered) -> Result<(), Refusal> {
        let shim = self
            .shim
            .as_mut()
            .map_err(|why| Refusal::Failed(why.clone()))?;
        shim.start(
            offered.output,
            offered.connection,
            &offered.mode.code,
            offered.format,
            None,
        )
        .map_err(|error| Refusal::Failed(error.to_string()))?;
        let (width, height) = (offered.mode.width, offered.mode.height);
        self.running = Some(Running {
            output: offered.output,
            width,
            height,
        });
        self.problem = None;
        self.feed.set_size(Some((width, height)));
        let _ = self.proxy.send_event(UserEvent::DeckLinkStarted);
        Ok(())
    }

    /// Stops the running output. One the card won't stop stays running, so nothing claims it's off
    /// while it's still on air.
    fn halt(&mut self) -> Result<(), Refusal> {
        if let (Some(running), Ok(shim)) = (&self.running, &mut self.shim)
            && let Err(error) = shim.stop(running.output)
        {
            tracing::warn!(%error, "couldn't stop the DeckLink audience output");
            return Err(Refusal::Failed(format!(
                "the running output wouldn't stop ({error}), so it carries on"
            )));
        }
        self.running = None;
        self.feed.set_size(None);
        self.feed.take();
        Ok(())
    }

    /// Refuses a change before it touches the output when the settings file was changed by hand,
    /// since the change couldn't be kept.
    fn unchanged_on_disk(&self) -> Result<(), Refusal> {
        match read_if_present(&self.path) {
            Ok(bytes) if bytes.as_deref().map(digest_bytes) == self.on_disk => Ok(()),
            _ => Err(Refusal::Store(
                "decklink.json was changed outside the engine; move it aside and restart the engine"
                    .into(),
            )),
        }
    }

    fn save(&mut self, audience: Option<Chosen>) -> Result<(), Refusal> {
        let bytes = serde_json::to_vec_pretty(&Saved { audience })
            .map_err(|error| Refusal::Store(error.to_string()))?;
        match replace_own_file(&self.path, self.on_disk.as_deref(), &bytes) {
            Ok(digest) => {
                self.on_disk = Some(digest);
                Ok(())
            }
            Err(error) => {
                tracing::error!(
                    error = format!("{error:#}"),
                    "couldn't save the DeckLink settings"
                );
                Err(Refusal::Store("see the engine log".into()))
            }
        }
    }

    fn send_frame(&mut self) {
        let Some(frame) = self.feed.take() else {
            return;
        };
        let (Some(running), Ok(shim)) = (&self.running, &mut self.shim) else {
            return;
        };
        if (frame.width, frame.height) != (running.width, running.height) {
            return;
        }
        let sent = shim.frame(
            running.output,
            &frame.bgra,
            frame.width,
            frame.height,
            frame.width.saturating_mul(4),
        );
        if let Err(error) = sent {
            self.lose(&error);
        }
    }

    /// Stops an output that refused a frame and says why until it is started again.
    fn lose(&mut self, error: &OutputError) {
        tracing::warn!(%error, "the DeckLink audience output stopped taking frames");
        if let (Some(running), Ok(shim)) = (self.running.take(), &mut self.shim)
            && let Err(error) = shim.stop(running.output)
        {
            tracing::warn!(%error, "couldn't stop the DeckLink output that stopped taking frames");
        }
        self.feed.set_size(None);
        self.feed.take();
        self.problem = Some(error.to_string());
        self.tried = Instant::now();
    }
}

fn sixteen_by_nine(mode: &Mode) -> bool {
    u64::from(mode.width) * 9 == u64::from(mode.height) * 16
}

fn load_shim() -> Result<Shim, String> {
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
            keying: endpoint.keying.into_iter().map(keying).collect(),
            modes: modes
                .into_iter()
                .filter(sixteen_by_nine)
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

const fn keying(keying: livepresenter_decklink_sys::Keying) -> Keying {
    match keying {
        livepresenter_decklink_sys::Keying::Internal => Keying::Internal,
        livepresenter_decklink_sys::Keying::External => Keying::External,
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
