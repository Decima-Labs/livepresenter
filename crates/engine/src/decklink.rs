use std::collections::{BTreeMap, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{Receiver, RecvTimeoutError, SyncSender, TrySendError, sync_channel};
use std::sync::{Arc, Mutex, MutexGuard, PoisonError};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, ensure};
use livepresenter_api::{
    DeckLinkAudience, DeckLinkAudienceChoice, DeckLinkCard, DeckLinkHealth, DeckLinkMode,
    DeckLinkOutput,
    DeckLinkOverlay, DeckLinkOverlayChoice, DeckLinkProfile, DeckLinkProfileChoice, DeckLinkReport,
    DeckLinkStatus, Duplex, Keying, PixelFormat, Profile, Reference, VideoConnection,
};
use livepresenter_decklink_sys::{
    CardProfile, Connection, Endpoint, EnumerateError, LoadError, Mode, OutputError, Shim,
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

/// What a DeckLink output carries: the audience screen, or the Words Overlay, which is the live
/// words alone over a clear background, keyed by its alpha.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Role {
    Audience,
    Overlay,
}

impl Role {
    pub const ALL: [Self; 2] = [Self::Audience, Self::Overlay];

    const fn other(self) -> Self {
        match self {
            Self::Audience => Self::Overlay,
            Self::Overlay => Self::Audience,
        }
    }

    const fn name(self) -> &'static str {
        match self {
            Self::Audience => "the audience screen",
            Self::Overlay => "the Words Overlay",
        }
    }
}

/// One of something for each role.
#[derive(Debug, Default)]
struct PerRole<T> {
    audience: T,
    overlay: T,
}

impl<T> PerRole<T> {
    const fn get(&self, role: Role) -> &T {
        match role {
            Role::Audience => &self.audience,
            Role::Overlay => &self.overlay,
        }
    }

    const fn get_mut(&mut self, role: Role) -> &mut T {
        match role {
            Role::Audience => &mut self.audience,
            Role::Overlay => &mut self.overlay,
        }
    }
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
    profiles: VecDeque<ProfileChange>,
}

type ProfileChange = (
    DeckLinkProfileChoice,
    Answer<Result<DeckLinkReport, Refusal>>,
);

type Change = (
    Role,
    Option<Wanted>,
    Answer<Result<DeckLinkStatus, Refusal>>,
);

enum Unanswered {
    NotTaken(&'static str),
    Late,
}

/// A choice of output for one role. Only the API's choices convert into one, so the audience
/// screen never keys and the Words Overlay always does, in BGRA.
#[derive(Debug, Clone)]
pub struct Wanted {
    output: String,
    connection: VideoConnection,
    mode: String,
    format: Option<PixelFormat>,
    keying: Option<Keying>,
}

impl From<DeckLinkAudienceChoice> for Wanted {
    fn from(choice: DeckLinkAudienceChoice) -> Self {
        Self {
            output: choice.output,
            connection: choice.connection,
            mode: choice.mode,
            format: choice.format,
            keying: None,
        }
    }
}

impl From<DeckLinkOverlayChoice> for Wanted {
    fn from(choice: DeckLinkOverlayChoice) -> Self {
        Self {
            output: choice.output,
            connection: choice.connection,
            mode: choice.mode,
            format: Some(PixelFormat::Bgra8),
            keying: Some(choice.keying),
        }
    }
}

/// What the renderer hands each running output: the size to draw at, and the newest frame, which
/// replaces one the output hasn't taken yet so a slow card never makes frames queue up.
#[derive(Debug)]
pub struct Feed {
    sizes: PerRole<AtomicU64>,
    latest: Mutex<PerRole<Option<Frame>>>,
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

/// The settings kept in the home: where the audience screen and the Words Overlay go out.
#[derive(Debug, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Saved {
    audience: Option<Chosen>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    overlay: Option<Chosen>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Chosen {
    output: String,
    connection: VideoConnection,
    mode: String,
    format: PixelFormat,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    keying: Option<Keying>,
}

#[derive(Debug)]
struct Running {
    output: u64,
    width: u32,
    height: u32,
}

/// One role's kept choice and how it is doing.
struct Slot {
    chosen: Option<Chosen>,
    running: Option<Running>,
    problem: Option<String>,
    tried: Instant,
}

struct Worker {
    shim: Result<Shim, String>,
    path: PathBuf,
    on_disk: Option<String>,
    slots: PerRole<Slot>,
    feed: Arc<Feed>,
    proxy: EventLoopProxy<UserEvent>,
}

/// A choice an output offers now, with what the shim needs to start it.
struct Offered {
    chosen: Chosen,
    output: u64,
    connection: Connection,
    format: livepresenter_decklink_sys::PixelFormat,
    keying: Option<livepresenter_decklink_sys::Keying>,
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
            sizes: PerRole::default(),
            latest: Mutex::default(),
            queue: Arc::clone(&queue),
        });
        let slot = |chosen| Slot {
            chosen,
            running: None,
            problem: None,
            tried: Instant::now(),
        };
        let worker = Worker {
            shim: Err(OFF.into()),
            path,
            on_disk: on_disk.as_deref().map(digest_bytes),
            slots: PerRole {
                audience: slot(saved.audience),
                overlay: slot(saved.overlay),
            },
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

    /// Sends `role` to `wanted`, or stops sending it when None.
    ///
    /// # Errors
    /// No output offers the choice, the other role holds that output, the card wouldn't start or
    /// stop, or the choice couldn't be kept; the output that was running before then carries on.
    /// A change the card is still making when the answer is due is `Unfinished`.
    pub async fn choose(
        &self,
        role: Role,
        wanted: Option<Wanted>,
    ) -> Result<DeckLinkStatus, Refusal> {
        self.ask(|waiting, answer| {
            let room = waiting.changes.len() + waiting.profiles.len() < MOST_CHANGES;
            if room {
                waiting.changes.push_back((role, wanted, answer));
            }
            room
        })
        .await
        .map_err(|unanswered| match unanswered {
            Unanswered::NotTaken(why) => Refusal::Failed(why.into()),
            Unanswered::Late => Refusal::Unfinished(UNFINISHED.into()),
        })?
    }

    /// Makes `choice.profile` active on its card.
    ///
    /// # Errors
    /// The card isn't there or doesn't offer that profile, the audience screen or the Words
    /// Overlay goes out on it, or the card wouldn't change.
    pub async fn profile(&self, choice: DeckLinkProfileChoice) -> Result<DeckLinkReport, Refusal> {
        self.ask(|waiting, answer| {
            let room = waiting.changes.len() + waiting.profiles.len() < MOST_CHANGES;
            if room {
                waiting.profiles.push_back((choice, answer));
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
    /// The size to draw `role` at for its output, while one is running.
    pub fn size(&self, role: Role) -> Option<(u32, u32)> {
        let packed = self.sizes.get(role).load(Ordering::Acquire);
        let width = u32::try_from(packed >> 32).ok()?;
        let height = u32::try_from(packed & u64::from(u32::MAX)).ok()?;
        (packed != 0).then_some((width, height))
    }

    pub fn send(&self, role: Role, frame: Frame) {
        *self.lock().get_mut(role) = Some(frame);
        let _ = self.queue.wake.try_send(());
    }

    fn set_size(&self, role: Role, size: Option<(u32, u32)>) {
        let packed = size.map_or(0, |(width, height)| {
            (u64::from(width) << 32) | u64::from(height)
        });
        self.sizes.get(role).store(packed, Ordering::Release);
    }

    fn take(&self, role: Role) -> Option<Frame> {
        self.lock().get_mut(role).take()
    }

    fn lock(&self) -> MutexGuard<'_, PerRole<Option<Frame>>> {
        self.latest.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn load(bytes: &[u8]) -> Result<Saved> {
    let saved: Saved = parse_own_file(bytes)?;
    for (chosen, keyed) in [(&saved.audience, false), (&saved.overlay, true)] {
        let Some(chosen) = chosen else {
            continue;
        };
        ensure!(
            output_id(&chosen.output).is_some(),
            "its output isn't a 16-digit hex id"
        );
        ensure!(mode_code(&chosen.mode), "its mode isn't a four-letter code");
        ensure!(
            chosen.keying.is_some() == keyed,
            "only the Words Overlay is keyed"
        );
        ensure!(
            !keyed || chosen.format == PixelFormat::Bgra8,
            "the Words Overlay goes out only in 8-bit BGRA"
        );
    }
    if let (Some(audience), Some(overlay)) = (&saved.audience, &saved.overlay) {
        ensure!(
            !audience.output.eq_ignore_ascii_case(&overlay.output),
            "the audience screen and the Words Overlay share an output"
        );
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
    for role in Role::ALL {
        worker.bring_up(role);
    }
    loop {
        let wait = worker.retry_in();
        let woke = match wait {
            Some(wait) => woken.recv_timeout(wait),
            None => woken.recv().map_err(|_| RecvTimeoutError::Disconnected),
        };
        if woke == Err(RecvTimeoutError::Disconnected) {
            return;
        }
        for role in Role::ALL {
            if worker.retry_in_for(role) == Some(Duration::ZERO) {
                worker.bring_up(role);
            }
        }
        let Waiting {
            mut reports,
            statuses,
            changes,
            profiles,
        } = std::mem::take(&mut *queue.lock());
        for (role, wanted, reply) in changes {
            if !reply.is_closed() {
                let _ = reply.send(worker.choose(role, wanted));
            }
        }
        for (choice, reply) in profiles {
            if !reply.is_closed() {
                let _ = reply.send(worker.set_profile(&choice));
            }
        }
        if !statuses.is_empty() {
            let status = worker.status();
            for reply in statuses {
                let _ = reply.send(status.clone());
            }
        }
        for role in Role::ALL {
            worker.send_frame(role);
        }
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
    const fn slot(&self, role: Role) -> &Slot {
        self.slots.get(role)
    }

    const fn slot_mut(&mut self, role: Role) -> &mut Slot {
        self.slots.get_mut(role)
    }

    /// How long until the soonest kept choice that isn't running should be tried again.
    fn retry_in(&self) -> Option<Duration> {
        Role::ALL
            .into_iter()
            .filter_map(|role| self.retry_in_for(role))
            .min()
    }

    fn retry_in_for(&self, role: Role) -> Option<Duration> {
        let slot = self.slot(role);
        (slot.chosen.is_some() && slot.running.is_none() && self.shim.is_ok())
            .then(|| RETRY_EVERY.saturating_sub(slot.tried.elapsed()))
    }

    fn status(&mut self) -> DeckLinkStatus {
        let audience_health = self.health(Role::Audience);
        let overlay_health = self.health(Role::Overlay);
        let PerRole { audience, overlay } = &self.slots;
        DeckLinkStatus {
            audience: audience.chosen.clone().map(|chosen| DeckLinkAudience {
                output: chosen.output,
                connection: chosen.connection,
                mode: chosen.mode,
                format: chosen.format,
                running: audience.running.is_some(),
                problem: audience.problem.clone(),
                health: audience_health,
            }),
            overlay: overlay.chosen.clone().and_then(|chosen| {
                Some(DeckLinkOverlay {
                    keying: chosen.keying?,
                    output: chosen.output,
                    connection: chosen.connection,
                    mode: chosen.mode,
                    running: overlay.running.is_some(),
                    problem: overlay.problem.clone(),
                    health: overlay_health,
                })
            }),
        }
    }

    /// The running output's health, or none when it isn't running or the card can't say.
    fn health(&mut self, role: Role) -> Option<DeckLinkHealth> {
        let output = self.slot(role).running.as_ref()?.output;
        let shim = self.shim.as_mut().ok()?;
        let health = shim
            .health(output)
            .inspect_err(|error| {
                tracing::warn!(output = format!("{output:016x}"), %error, "no DeckLink health");
            })
            .ok()?;
        let (reference, reference_mode) = match health.reference {
            livepresenter_decklink_sys::Reference::Unsupported => (Reference::Unsupported, None),
            livepresenter_decklink_sys::Reference::None => (Reference::None, None),
            livepresenter_decklink_sys::Reference::Unlocked => (Reference::Unlocked, None),
            livepresenter_decklink_sys::Reference::Locked(mode) => (Reference::Locked, mode),
        };
        Some(DeckLinkHealth {
            reference,
            reference_mode,
            frames_completed: health.completed,
            frames_late: health.late,
            frames_dropped: health.dropped,
        })
    }

    /// Starts the role's kept choice, if there is one, noting why when it can't be.
    fn bring_up(&mut self, role: Role) {
        self.slot_mut(role).tried = Instant::now();
        let Some(chosen) = self.slot(role).chosen.clone() else {
            return;
        };
        let wanted = Wanted {
            output: chosen.output,
            connection: chosen.connection,
            mode: chosen.mode,
            format: Some(chosen.format),
            keying: chosen.keying,
        };
        let was = self.slot(role).problem.clone();
        let started = self
            .offered(role, &wanted)
            .and_then(|offered| self.start(role, &offered));
        if let (Ok(()), Some(was)) = (&started, was) {
            tracing::info!(
                was,
                role = role.name(),
                "a DeckLink output is running again"
            );
        }
        if let Err(refusal) = started {
            let why = refusal.to_string();
            let slot = self.slot_mut(role);
            if slot.problem.as_deref() != Some(why.as_str()) {
                tracing::warn!(why, role = role.name(), "a DeckLink output isn't running");
            }
            slot.problem = Some(why);
        }
    }

    fn choose(&mut self, role: Role, wanted: Option<Wanted>) -> Result<DeckLinkStatus, Refusal> {
        self.unchanged_on_disk()?;
        let Some(wanted) = wanted else {
            self.halt(role)?;
            if let Err(refusal) = self.save(role, None) {
                self.bring_up(role);
                return Err(refusal);
            }
            let slot = self.slot_mut(role);
            slot.chosen = None;
            slot.problem = None;
            tracing::info!(role = role.name(), "stopped sending to DeckLink");
            return Ok(self.status());
        };
        let offered = self.offered(role, &wanted)?;
        let slot = self.slot(role);
        if slot.chosen.as_ref() == Some(&offered.chosen) && slot.running.is_some() {
            return Ok(self.status());
        }
        self.halt(role)?;
        if let Err(refusal) = self.start(role, &offered) {
            self.bring_up(role);
            return Err(refusal);
        }
        if let Err(refusal) = self.save(role, Some(offered.chosen.clone())) {
            if self.halt(role).is_ok() {
                self.bring_up(role);
            }
            return Err(refusal);
        }
        tracing::info!(
            role = role.name(),
            output = offered.chosen.output,
            mode = offered.chosen.mode,
            "goes out on a DeckLink output"
        );
        let slot = self.slot_mut(role);
        slot.chosen = Some(offered.chosen);
        slot.problem = None;
        Ok(self.status())
    }

    /// What the card offers that matches `wanted` now, with the best format when none is named.
    fn offered(&mut self, role: Role, wanted: &Wanted) -> Result<Offered, Refusal> {
        let refused = |why: &str| Refusal::Choice(why.to_owned());
        let output = output_id(&wanted.output)
            .ok_or_else(|| refused("the output must be a 16-digit hex persistent id"))?;
        let other = role.other();
        if self
            .slot(other)
            .chosen
            .as_ref()
            .and_then(|chosen| output_id(&chosen.output))
            == Some(output)
        {
            return Err(Refusal::Choice(format!(
                "{} goes out on that output; turn it off there or choose another output",
                other.name()
            )));
        }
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
        let keying = wanted
            .keying
            .map(|asked| {
                endpoint
                    .keying
                    .iter()
                    .copied()
                    .find(|offered| keying(*offered) == asked)
                    .ok_or_else(|| refused("that output's card can't key that way"))
            })
            .transpose()?;
        let mode = shim
            .modes(&endpoint)
            .map_err(failed)?
            .into_iter()
            .filter(sixteen_by_nine)
            .find(|mode| mode.code == wanted.mode)
            .ok_or_else(|| refused("that output has no 16:9 mode with that code"))?;
        let wire = mode
            .connections
            .iter()
            .copied()
            .find(|offered| connection(*offered) == wanted.connection)
            .ok_or_else(|| refused("that output can't send that mode on that connection"))?;
        let not_offered = || refused("that mode isn't offered in that pixel format");
        let picked = match wanted.format {
            Some(asked) => mode
                .formats
                .iter()
                .copied()
                .find(|offered| format(*offered) == asked),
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
                connection: wanted.connection,
                mode: mode.code.clone(),
                format: format(picked),
                keying: wanted.keying,
            },
            output,
            connection: wire,
            format: picked,
            keying,
            mode,
        })
    }

    fn start(&mut self, role: Role, offered: &Offered) -> Result<(), Refusal> {
        let shim = self
            .shim
            .as_mut()
            .map_err(|why| Refusal::Failed(why.clone()))?;
        shim.start(
            offered.output,
            offered.connection,
            &offered.mode.code,
            offered.format,
            offered.keying,
        )
        .map_err(|error| Refusal::Failed(error.to_string()))?;
        let (width, height) = (offered.mode.width, offered.mode.height);
        let slot = self.slot_mut(role);
        slot.running = Some(Running {
            output: offered.output,
            width,
            height,
        });
        slot.problem = None;
        self.feed.set_size(role, Some((width, height)));
        let _ = self.proxy.send_event(UserEvent::DeckLinkStarted);
        Ok(())
    }

    /// Stops the role's running output. One the card won't stop stays running, so nothing claims
    /// it's off while it's still on air.
    fn halt(&mut self, role: Role) -> Result<(), Refusal> {
        if let (Some(running), Ok(shim)) = (&self.slots.get(role).running, &mut self.shim)
            && let Err(error) = shim.stop(running.output)
        {
            tracing::warn!(%error, role = role.name(), "couldn't stop a DeckLink output");
            return Err(Refusal::Failed(format!(
                "the running output wouldn't stop ({error}), so it carries on"
            )));
        }
        self.slot_mut(role).running = None;
        self.feed.set_size(role, None);
        self.feed.take(role);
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

    fn save(&mut self, role: Role, chosen: Option<Chosen>) -> Result<(), Refusal> {
        let mut kept = PerRole {
            audience: self.slots.audience.chosen.clone(),
            overlay: self.slots.overlay.chosen.clone(),
        };
        *kept.get_mut(role) = chosen;
        let PerRole { audience, overlay } = kept;
        let bytes = serde_json::to_vec_pretty(&Saved { audience, overlay })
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

    /// Changes a card's profile only while neither role has an output on it, so a running output
    /// is never dropped or turned half duplex under it.
    fn set_profile(&mut self, choice: &DeckLinkProfileChoice) -> Result<DeckLinkReport, Refusal> {
        let refused = |why: &str| Refusal::Choice(why.to_owned());
        let group = output_id(&choice.card)
            .ok_or_else(|| refused("the card must be a 16-digit hex group id"))?;
        let shim = self
            .shim
            .as_mut()
            .map_err(|why| Refusal::Failed(why.clone()))?;
        let failed = |error: EnumerateError| Refusal::Failed(error.to_string());
        let on_card: Vec<u64> = shim
            .endpoints()
            .map_err(failed)?
            .into_iter()
            .filter(|endpoint| endpoint.group_id == group)
            .map(|endpoint| endpoint.persistent_id)
            .collect();
        if on_card.is_empty() {
            return Err(refused("no DeckLink card has that group id now"));
        }
        for role in Role::ALL {
            let slot = self.slots.get(role);
            let chosen = slot
                .chosen
                .as_ref()
                .and_then(|chosen| output_id(&chosen.output));
            let running = slot.running.as_ref().map(|running| running.output);
            if [chosen, running]
                .into_iter()
                .flatten()
                .any(|output| on_card.contains(&output))
            {
                return Err(Refusal::Choice(format!(
                    "{} goes out on that card; turn it off there before changing the card's profile",
                    role.name()
                )));
            }
        }
        let shim = self
            .shim
            .as_mut()
            .map_err(|why| Refusal::Failed(why.clone()))?;
        let offered = shim
            .profiles(group)
            .map_err(failed)?
            .into_iter()
            .find(|offered| profile(offered.profile) == choice.profile)
            .ok_or_else(|| refused("that card doesn't offer that profile"))?;
        if !offered.active {
            shim.activate(group, offered.profile)
                .map_err(|error| Refusal::Failed(error.to_string()))?;
            tracing::info!(
                card = choice.card,
                profile = ?choice.profile,
                "changed a DeckLink card's profile"
            );
        }
        Ok(report(&mut self.shim))
    }

    fn send_frame(&mut self, role: Role) {
        let Some(frame) = self.feed.take(role) else {
            return;
        };
        let (Some(running), Ok(shim)) = (&self.slots.get(role).running, &mut self.shim) else {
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
            self.lose(role, &error);
        }
    }

    /// Stops an output that refused a frame and says why until it is started again.
    fn lose(&mut self, role: Role, error: &OutputError) {
        tracing::warn!(%error, role = role.name(), "a DeckLink output stopped taking frames");
        if let (Some(running), Ok(shim)) = (self.slots.get_mut(role).running.take(), &mut self.shim)
            && let Err(error) = shim.stop(running.output)
        {
            tracing::warn!(%error, "couldn't stop the DeckLink output that stopped taking frames");
        }
        self.feed.set_size(role, None);
        self.feed.take(role);
        let slot = self.slot_mut(role);
        slot.problem = Some(error.to_string());
        slot.tried = Instant::now();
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
        let mut profiles = BTreeMap::new();
        let endpoints = endpoints
            .into_iter()
            .map(|endpoint| {
                if let std::collections::btree_map::Entry::Vacant(entry) =
                    profiles.entry(endpoint.group_id)
                {
                    entry.insert(shim.profiles(endpoint.group_id)?);
                }
                let modes = shim.modes(&endpoint)?;
                Ok((endpoint, modes))
            })
            .collect::<Result<Vec<_>, EnumerateError>>()?;
        Ok((endpoints, profiles))
    });
    match listed {
        Ok((endpoints, profiles)) => DeckLinkReport {
            unavailable: None,
            cards: cards(endpoints, &profiles),
        },
        Err(error) => {
            tracing::warn!(%error, "couldn't list the DeckLink cards");
            unavailable(error.to_string())
        }
    }
}

fn cards(
    endpoints: Vec<(Endpoint, Vec<Mode>)>,
    profiles: &BTreeMap<u64, Vec<CardProfile>>,
) -> Vec<DeckLinkCard> {
    let mut groups: BTreeMap<u64, DeckLinkCard> = BTreeMap::new();
    for (endpoint, modes) in endpoints {
        let card = groups
            .entry(endpoint.group_id)
            .or_insert_with(|| DeckLinkCard {
                group_id: format!("{:016x}", endpoint.group_id),
                model: endpoint.model.clone(),
                profiles: profiles
                    .get(&endpoint.group_id)
                    .into_iter()
                    .flatten()
                    .map(|offered| DeckLinkProfile {
                        profile: profile(offered.profile),
                        outputs: offered.profile.outputs(),
                        duplex: duplex(offered.profile.duplex()),
                        active: offered.active,
                    })
                    .collect(),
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

const fn format(format: livepresenter_decklink_sys::PixelFormat) -> PixelFormat {
    match format {
        livepresenter_decklink_sys::PixelFormat::Yuv8 => PixelFormat::Yuv8,
        livepresenter_decklink_sys::PixelFormat::Yuv10 => PixelFormat::Yuv10,
        livepresenter_decklink_sys::PixelFormat::Bgra8 => PixelFormat::Bgra8,
        livepresenter_decklink_sys::PixelFormat::Rgb10 => PixelFormat::Rgb10,
    }
}

const fn profile(profile: livepresenter_decklink_sys::Profile) -> Profile {
    match profile {
        livepresenter_decklink_sys::Profile::OneFull => Profile::OneFullDuplex,
        livepresenter_decklink_sys::Profile::OneHalf => Profile::OneHalfDuplex,
        livepresenter_decklink_sys::Profile::TwoFull => Profile::TwoFullDuplex,
        livepresenter_decklink_sys::Profile::TwoHalf => Profile::TwoHalfDuplex,
        livepresenter_decklink_sys::Profile::FourHalf => Profile::FourHalfDuplex,
    }
}

const fn keying(keying: livepresenter_decklink_sys::Keying) -> Keying {
    match keying {
        livepresenter_decklink_sys::Keying::Internal => Keying::Internal,
        livepresenter_decklink_sys::Keying::External => Keying::External,
    }
}
