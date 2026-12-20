//! Plays the live video: FFmpeg decodes it in its own process and a thread hands each frame to
//! the renderer when it's due. Each start is a new session, and the screen takes a frame only
//! while its session is the one on screen, so a frame still on its way when the video stops
//! can't overwrite what came after it.

use std::io::Read;
use std::path::PathBuf;
use std::process::{Child, ChildStdout};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow};
use livepresenter_api::library::MediaId;
use livepresenter_api::screens::OutputName;
use winit::event_loop::EventLoopProxy;

use crate::app::UserEvent;
use crate::audio::{Audio, Levels, Track};
use crate::ffmpeg::Tools;
use crate::media::ImportError;
use crate::render::Picture;

/// A decoder that goes this long without a frame while playing is stuck, and is stopped.
const STALL: Duration = Duration::from_secs(10);
/// The most frames a video hands the screen before the screen has taken them. The screen's queue
/// has no bound, so a screen busy for a second while the video plays on would otherwise hold
/// every frame decoded in that second, 8 MB each at 1080p. Past this the video skips frames.
const WAITING: usize = 3;

/// Frames a video has handed to the screen that the screen hasn't taken yet.
#[derive(Debug, Default)]
struct Waiting {
    now: AtomicUsize,
    most: AtomicUsize,
    skipped: AtomicU64,
}

/// One frame on its way to the screen, counted as waiting until the screen lets go of it.
#[derive(Debug)]
pub struct Sent(Arc<Waiting>);

impl Sent {
    /// Counts a frame as sent, and says whether more are waiting than may be.
    fn new(waiting: &Arc<Waiting>) -> (Self, bool) {
        let now = waiting.now.fetch_add(1, Ordering::AcqRel) + 1;
        waiting.most.fetch_max(now, Ordering::AcqRel);
        (Self(Arc::clone(waiting)), now > WAITING)
    }
}

impl Drop for Sent {
    fn drop(&mut self) {
        self.0.now.fetch_sub(1, Ordering::AcqRel);
    }
}

/// Starts decoding the live video from a point in it; called again each time a looping video
/// ends.
pub type Starter = Arc<dyn Fn(Duration) -> Result<Stream, ImportError> + Send + Sync>;

/// Whether a video starts again when it ends, and whether it dissolves into its start.
#[derive(Debug, Default)]
pub struct Looping {
    pub on: AtomicBool,
    pub soft: AtomicBool,
}

/// A video being decoded: FFmpeg writes `width` x `height` RGBA frames, one every `period`.
#[derive(Debug)]
pub struct Stream {
    pub child: Child,
    pub width: u32,
    pub height: u32,
    /// Where in the video its first frame is.
    pub from: Duration,
    pub period: Duration,
    /// Its soundtrack, for a video that has one and plays with sound.
    pub sound: Option<Soundtrack>,
    /// A frame already read off the decoder, shown first.
    pub first: Option<Vec<u8>>,
    /// A camera or capture card, whose frames are shown as they come: it keeps its own time.
    pub live: bool,
}

/// A video's soundtrack and the sound output it plays through.
#[derive(Debug, Clone)]
pub struct Soundtrack {
    pub tools: Tools,
    pub media: MediaId,
    pub source: PathBuf,
    /// Where the video stops, when before its end.
    pub until: Option<Duration>,
    /// How long the soundtrack is from the start of the file, for a looping video to repeat it
    /// without a hole.
    pub length: Option<Duration>,
    /// The output and its channels, or None for the computer's default.
    pub device: Option<crate::sound_outputs::Route>,
    pub levels: Arc<Levels>,
    /// The live video's loop, which hushes its sound under walk-in music while it is on.
    pub looping: Option<Arc<Looping>>,
    /// The sound that goes out with the picture, mixed with walk-in music.
    pub bus: Option<Arc<crate::audio::Bus>>,
}

impl Soundtrack {
    /// Plays the soundtrack `from` a point in it; None, logged, if it won't start, as the picture
    /// plays on without it. A looping video repeats from `from` for its remaining length, with the
    /// next pass decoding ahead so the loop has no hole.
    fn play(&self, from: Duration) -> Option<Audio> {
        let audio = Audio::default();
        let looping = self
            .looping
            .as_ref()
            .is_some_and(|looping| looping.on.load(Ordering::Acquire));
        // Only a start from the top repeats: a resume mid-way plays out once so the picture's
        // loop can start the soundtrack from the top again.
        let remaining = self.length.and_then(|length| length.checked_sub(from));
        let repeats = looping
            && matches!((self.length, remaining), (Some(total), Some(left)) if left == total);
        let track = Track {
            media: self.media.clone(),
            source: self.source.clone(),
            length: if repeats { remaining } else { None },
            from,
            until: self.until,
            video: true,
            hush: self.looping.clone(),
        };
        match audio.play(
            &self.tools,
            vec![track],
            Duration::ZERO,
            repeats,
            crate::audio::Destination {
                device: self.device,
                bus: self.bus.clone(),
            },
            &self.levels,
        ) {
            Ok(_) => Some(audio),
            Err(error) => {
                tracing::warn!(media = %self.media, "the video plays without its sound: {error:#}");
                None
            }
        }
    }
}

/// Where a player's frames go: the live video's screens, or one output's back wall.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Shows {
    Live,
    Wall(OutputName),
}

/// A player for each output's back wall, so a video wall plays behind its picture whatever is live.
#[derive(Debug)]
pub struct Walls {
    audience: Player,
    stage: Player,
    ndi: Player,
    decklink: Player,
}

impl Walls {
    pub fn new(proxy: &EventLoopProxy<UserEvent>) -> Self {
        let wall = |output| Player::showing(proxy.clone(), Shows::Wall(output));
        Self {
            audience: wall(OutputName::Audience),
            stage: wall(OutputName::Stage),
            ndi: wall(OutputName::Ndi),
            decklink: wall(OutputName::Decklink),
        }
    }

    pub fn player(&self, output: OutputName) -> &Player {
        match output {
            OutputName::Audience => &self.audience,
            OutputName::Stage => &self.stage,
            OutputName::Ndi => &self.ndi,
            OutputName::Decklink => &self.decklink,
        }
    }

    /// Whether `session` is the one playing on `output`'s wall now.
    pub fn on_screen(&self, output: OutputName, session: u64) -> bool {
        self.player(output).on_screen.load(Ordering::Acquire) == session
    }
}

#[derive(Debug)]
pub struct Player {
    proxy: EventLoopProxy<UserEvent>,
    shows: Shows,
    now: Mutex<Option<Playing>>,
    sessions: Arc<AtomicU64>,
    on_screen: Arc<AtomicU64>,
    ended: Arc<AtomicU64>,
    looping: Arc<Looping>,
    backdrop: Arc<Looping>,
    /// Never on: an input that stops has been unplugged or refused, and starting it again would
    /// only fail again.
    input: Arc<Looping>,
}

#[derive(Debug)]
struct Playing {
    session: u64,
    /// None for a camera or capture card.
    media: Option<MediaId>,
    paused: bool,
    /// Plays behind a slide's words rather than as the live video.
    behind: bool,
    control: Sender<Control>,
    child: Arc<Mutex<Child>>,
    thread: JoinHandle<()>,
}

#[derive(Debug, Clone, Copy)]
enum Control {
    Play,
    Pause,
}

impl Player {
    pub fn new(proxy: EventLoopProxy<UserEvent>) -> Self {
        Self::showing(proxy, Shows::Live)
    }

    fn showing(proxy: EventLoopProxy<UserEvent>, shows: Shows) -> Self {
        Self {
            proxy,
            shows,
            now: Mutex::default(),
            sessions: Arc::default(),
            on_screen: Arc::default(),
            ended: Arc::default(),
            looping: Arc::default(),
            backdrop: Arc::new(Looping {
                on: AtomicBool::new(true),
                soft: AtomicBool::new(false),
            }),
            input: Arc::default(),
        }
    }

    /// Whether a video starts again when it ends.
    pub fn looping(&self) -> Arc<Looping> {
        Arc::clone(&self.looping)
    }

    /// Moves on each time a video starts or anything else is shown, so a start still under way
    /// can tell it has been replaced.
    pub fn sessions(&self) -> Arc<AtomicU64> {
        Arc::clone(&self.sessions)
    }

    /// The session whose frames the screen shows; 0 for none.
    pub fn on_screen(&self) -> Arc<AtomicU64> {
        Arc::clone(&self.on_screen)
    }

    /// The last session that played to its end without going round again; 0 for none.
    pub fn ended(&self) -> Arc<AtomicU64> {
        Arc::clone(&self.ended)
    }

    /// Plays on `media` if it's paused part way, else starts it from its first frame. Its session.
    pub fn play(&self, media: &MediaId, start: Starter) -> Result<u64, ImportError> {
        {
            let mut now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
            if let Some(playing) = now.as_mut()
                && playing.media.as_ref() == Some(media)
                && !playing.thread.is_finished()
                && playing.control.send(Control::Play).is_ok()
            {
                playing.paused = false;
                return Ok(playing.session);
            }
        }
        self.begin(
            Some(media),
            Duration::ZERO,
            false,
            start,
            Arc::clone(&self.looping),
        )
    }

    /// Plays `media` behind a slide's words, always on a loop.
    pub fn play_backdrop(&self, media: &MediaId, start: Starter) -> Result<u64, ImportError> {
        self.begin(
            Some(media),
            Duration::ZERO,
            false,
            start,
            Arc::clone(&self.backdrop),
        )
    }

    /// Shows a camera or capture card live until something else is shown.
    pub fn play_input(&self, start: Starter) -> Result<u64, ImportError> {
        self.begin(None, Duration::ZERO, false, start, Arc::clone(&self.input))
    }

    /// Whether `media` is playing or held part way now, in front or behind.
    pub fn runs(&self, media: &MediaId) -> bool {
        let now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        now.as_ref().is_some_and(|playing| {
            playing.media.as_ref() == Some(media) && !playing.thread.is_finished()
        })
    }

    /// Whether `media` is playing behind a slide's words now, so the next slide with the same
    /// background can carry it on rather than start it again.
    pub fn behind(&self, media: &MediaId) -> bool {
        let now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        now.as_ref().is_some_and(|playing| {
            playing.behind && playing.media.as_ref() == Some(media) && !playing.thread.is_finished()
        })
    }

    /// Starts `media` again `at` a point in it, playing on if it was playing, else holding that
    /// frame. Whether it plays.
    pub fn seek(&self, media: &MediaId, at: Duration, start: Starter) -> Result<bool, ImportError> {
        let playing = {
            let now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
            now.as_ref().is_some_and(|playing| {
                playing.media.as_ref() == Some(media)
                    && !playing.paused
                    && !playing.thread.is_finished()
            })
        };
        self.begin(Some(media), at, !playing, start, Arc::clone(&self.looping))?;
        Ok(playing)
    }

    /// Starts a new session of `media` from `at`, held on its first frame if `hold`. The player
    /// isn't held while the video starts, so a stop meanwhile is never kept waiting and wins: the
    /// start is undone.
    fn begin(
        &self,
        media: Option<&MediaId>,
        at: Duration,
        hold: bool,
        start: Starter,
        looping: Arc<Looping>,
    ) -> Result<u64, ImportError> {
        let session = {
            let mut now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
            self.on_screen.store(0, Ordering::Release);
            if let Some(old) = now.take() {
                old.end();
            }
            self.sessions.fetch_add(1, Ordering::AcqRel) + 1
        };
        let mut stream = start(at)?;
        let mut now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        if self.sessions.load(Ordering::Acquire) != session {
            let _ = stream.child.kill();
            let _ = stream.child.wait();
            return Err(ImportError::Unreadable(
                "the video was stopped before it started".into(),
            ));
        }
        self.on_screen.store(session, Ordering::Release);
        let shown = Shown {
            session,
            width: stream.width,
            height: stream.height,
            period: stream.period,
            offset: stream.from,
            hold,
            sound: stream.sound.take(),
            voice: None,
            live: stream.live,
            looped: false,
            shows: self.shows,
            waiting: Arc::default(),
        };
        let behind = Arc::ptr_eq(&looping, &self.backdrop);
        let restart = Restart { start, looping };
        let ended = Arc::clone(&self.ended);
        let mut playing = Self::spawn(stream, media, shown, restart, ended, self.proxy.clone())
            .map_err(|error| {
                self.on_screen.store(0, Ordering::Release);
                ImportError::Save(error)
            })?;
        playing.behind = behind;
        *now = Some(playing);
        Ok(session)
    }

    /// Holds the video on its frame. The paused session, if a video is playing.
    pub fn pause(&self) -> Option<u64> {
        let mut now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        let playing = now.as_mut()?;
        playing.paused = true;
        let _ = playing.control.send(Control::Pause);
        Some(playing.session)
    }

    /// Ends whatever is playing, and any video still starting.
    pub fn stop(&self) {
        self.on_screen.store(0, Ordering::Release);
        let mut now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        self.sessions.fetch_add(1, Ordering::AcqRel);
        if let Some(old) = now.take() {
            old.end();
        }
    }

    fn spawn(
        mut stream: Stream,
        media: Option<&MediaId>,
        shown: Shown,
        restart: Restart,
        ended: Arc<AtomicU64>,
        proxy: EventLoopProxy<UserEvent>,
    ) -> Result<Playing> {
        let session = shown.session;
        let stdout = stream.child.stdout.take();
        let first = stream.first.take();
        let child = Arc::new(Mutex::new(stream.child));
        match Self::start(
            stdout,
            first,
            shown,
            restart,
            Arc::clone(&child),
            ended,
            proxy,
        ) {
            Ok((control, thread)) => Ok(Playing {
                session,
                media: media.cloned(),
                paused: false,
                behind: false,
                control,
                child,
                thread,
            }),
            Err(error) => {
                let mut child = child.lock().unwrap_or_else(PoisonError::into_inner);
                let _ = child.kill();
                let _ = child.wait();
                Err(error)
            }
        }
    }

    fn start(
        stdout: Option<ChildStdout>,
        first: Option<Vec<u8>>,
        mut shown: Shown,
        restart: Restart,
        decoder: Arc<Mutex<Child>>,
        ended: Arc<AtomicU64>,
        proxy: EventLoopProxy<UserEvent>,
    ) -> Result<(Sender<Control>, JoinHandle<()>)> {
        let mut frames = read(stdout, first, &shown)?;
        let (control, controls) = mpsc::channel();
        let thread = std::thread::Builder::new()
            .name("video".into())
            .spawn(move || {
                let end = loop {
                    let end = shown.play_out(&frames, &controls, &proxy);
                    if end != Ended::AtItsEnd || !restart.looping.on.load(Ordering::Acquire) {
                        break end;
                    }
                    // A repeating soundtrack keeps playing across the picture's restart; one that
                    // ended with the file is dropped so the next pass starts it again.
                    if shown.voice.as_ref().is_some_and(|voice| !voice.active()) {
                        shown.voice = None;
                    }
                    match restart.again(&decoder, &mut shown) {
                        Ok(next) => {
                            frames = next;
                        }
                        Err(error) => {
                            tracing::warn!("couldn't start the video again: {error:#}");
                            break Ended::Otherwise;
                        }
                    }
                };
                let mut child = decoder.lock().unwrap_or_else(PoisonError::into_inner);
                let _ = child.kill();
                let _ = child.wait();
                if end == Ended::AtItsEnd {
                    ended.store(shown.session, Ordering::Release);
                }
                tracing::info!(
                    most_waiting = shown.waiting.most.load(Ordering::Acquire),
                    skipped = shown.waiting.skipped.load(Ordering::Acquire),
                    "the video's frames on their way to the screen"
                );
                if shown.shows == Shows::Live {
                    let _ = proxy.send_event(UserEvent::VideoEnded(shown.session));
                }
            })
            .context("starting the video")?;
        Ok((control, thread))
    }
}

/// How a looping video starts again from its first frame when it ends.
struct Restart {
    start: Starter,
    looping: Arc<Looping>,
}

impl Restart {
    /// Swaps the ended decoder for a new one from the start, so stopping the player ends it.
    fn again(&self, decoder: &Mutex<Child>, shown: &mut Shown) -> Result<Receiver<Vec<u8>>> {
        let mut stream = (self.start)(Duration::ZERO).map_err(|error| anyhow!("{error}"))?;
        let stdout = stream.child.stdout.take();
        {
            let mut child = decoder.lock().unwrap_or_else(PoisonError::into_inner);
            let _ = child.kill();
            let _ = child.wait();
            *child = stream.child;
        }
        shown.offset = stream.from;
        shown.hold = false;
        shown.looped = self.looping.soft.load(Ordering::Acquire);
        shown.sound = stream.sound.take();
        read(stdout, stream.first.take(), shown)
    }
}

/// Reads the decoder's frames on a thread of their own, one waiting at most.
fn read(
    stdout: Option<ChildStdout>,
    first: Option<Vec<u8>>,
    shown: &Shown,
) -> Result<Receiver<Vec<u8>>> {
    let stdout = stdout.ok_or_else(|| anyhow!("FFmpeg has no output to read"))?;
    let frame_bytes = usize::try_from(u64::from(shown.width) * u64::from(shown.height) * 4)?;
    let (frames_tx, frames) = mpsc::sync_channel(1);
    std::thread::Builder::new()
        .name("video-read".into())
        .spawn(move || {
            if first.is_none_or(|frame| frames_tx.send(frame).is_ok()) {
                read_frames(stdout, frame_bytes, &frames_tx);
            }
        })
        .context("starting the video reader")?;
    Ok(frames)
}

impl Playing {
    fn end(self) {
        let mut child = self.child.lock().unwrap_or_else(PoisonError::into_inner);
        let _ = child.kill();
    }
}

struct Shown {
    session: u64,
    width: u32,
    height: u32,
    period: Duration,
    /// Where in the video the first frame is.
    offset: Duration,
    /// Holds the first frame rather than playing on.
    hold: bool,
    sound: Option<Soundtrack>,
    /// The soundtrack playing with this pass; kept across a loop so the next pass can start it
    /// before the picture's decoder is ready again.
    voice: Option<Audio>,
    /// Shows each frame as it comes rather than at its time.
    live: bool,
    /// Dissolves into its first frame as a soft loop goes round. The dissolve waits for that frame
    /// because a busy computer can take longer to start the decoder again than the dissolve lasts.
    looped: bool,
    shows: Shows,
    waiting: Arc<Waiting>,
}

#[derive(Debug, PartialEq, Eq)]
enum Ended {
    AtItsEnd,
    Otherwise,
}

impl Shown {
    /// The soundtrack playing from the `frame`th frame shown, if there is one.
    fn sound_at(&self, frame: u32) -> Option<Audio> {
        self.sound.as_ref()?.play(self.offset + self.period * frame)
    }

    /// Hands each frame to the screen when it's due, until the video ends, its decoder stalls,
    /// or the player lets go of it.
    fn play_out(
        &mut self,
        frames: &Receiver<Vec<u8>>,
        controls: &Receiver<Control>,
        proxy: &EventLoopProxy<UserEvent>,
    ) -> Ended {
        let mut shown: u32 = 0;
        let mut playing = true;
        let mut hold = self.hold;
        let (mut since, mut from) = (Instant::now(), 0);
        if !hold && self.voice.is_none() {
            self.voice = self.sound_at(0);
        }
        loop {
            let control = if playing {
                let due = if self.live {
                    Instant::now()
                } else {
                    since + self.period * (shown - from)
                };
                controls.recv_timeout(due.saturating_duration_since(Instant::now()))
            } else {
                controls.recv().map_err(|_| RecvTimeoutError::Disconnected)
            };
            match control {
                Ok(Control::Pause) => {
                    playing = false;
                    drop(self.voice.take());
                }
                Ok(Control::Play) if !playing => {
                    playing = true;
                    (since, from) = (Instant::now(), shown);
                    let voice = self.sound_at(shown);
                    drop(std::mem::replace(&mut self.voice, voice));
                }
                Ok(Control::Play) => {}
                Err(RecvTimeoutError::Disconnected) => return Ended::Otherwise,
                Err(RecvTimeoutError::Timeout) => match frames.recv_timeout(STALL) {
                    Ok(rgba) => {
                        let (sent, over) = Sent::new(&self.waiting);
                        if over && shown > 0 {
                            drop(sent);
                            self.waiting.skipped.fetch_add(1, Ordering::AcqRel);
                            shown = shown.saturating_add(1);
                            continue;
                        }
                        let position = self.offset + self.period * shown;
                        let picture = Picture {
                            width: self.width,
                            height: self.height,
                            rgba,
                        };
                        let at = u64::try_from(position.as_millis()).unwrap_or(u64::MAX);
                        if shown == 0
                            && self.looped
                            && self.shows == Shows::Live
                            && proxy
                                .send_event(UserEvent::VideoLooped(self.session))
                                .is_err()
                        {
                            return Ended::Otherwise;
                        }
                        let frame = match self.shows {
                            Shows::Live => UserEvent::VideoFrame(self.session, picture, at, sent),
                            Shows::Wall(output) => {
                                UserEvent::WallFrame(output, self.session, picture, sent)
                            }
                        };
                        if proxy.send_event(frame).is_err() {
                            return Ended::Otherwise;
                        }
                        shown = shown.saturating_add(1);
                        playing &= !std::mem::take(&mut hold);
                    }
                    Err(RecvTimeoutError::Timeout) => {
                        tracing::warn!("FFmpeg stopped sending video frames; stopped it");
                        return Ended::Otherwise;
                    }
                    Err(RecvTimeoutError::Disconnected) => return Ended::AtItsEnd,
                },
            }
        }
    }
}

fn read_frames(mut stdout: ChildStdout, frame_bytes: usize, frames: &mpsc::SyncSender<Vec<u8>>) {
    loop {
        let mut frame = vec![0; frame_bytes];
        if stdout.read_exact(&mut frame).is_err() || frames.send(frame).is_err() {
            return;
        }
    }
}
