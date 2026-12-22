//! Plays the live video: FFmpeg decodes it in its own process and a thread hands each frame to
//! the renderer when it's due. Each start is a new session, and the screen takes a frame only
//! while its session is the one on screen, so a frame still on its way when the video stops
//! can't overwrite what came after it.

use std::io::{BufRead, BufReader, Read};
use std::path::PathBuf;
use std::process::{Child, ChildStderr, ChildStdout};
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
use crate::audio::{Audio, LEAD, Levels, Track};
use crate::ffmpeg::Tools;
use crate::media::ImportError;
use crate::render::Picture;

/// A decoder that goes this long without a frame while playing is stuck, and is stopped.
const STALL: Duration = Duration::from_secs(10);
/// How many seconds a video behind words that won't start waits before each try, then the last.
const RETRY_S: [u64; 4] = [1, 2, 5, 10];
/// The most frames a video hands the screen before the screen has taken them. The screen's queue
/// has no bound, so a screen busy for a second while the video plays on would otherwise hold
/// every frame decoded in that second, 8 MB each at 1080p. Past this the video skips frames.
const WAITING: usize = 3;
/// How often a video whose frame holds still moves its position on and looks at whether it loops.
const LOOK: Duration = Duration::from_millis(250);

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

/// Starts decoding the live video from a point in it; called again before each time a looping
/// video comes round.
pub type Starter = Arc<dyn Fn(Duration) -> Result<Stream, ImportError> + Send + Sync>;

/// Whether a video starts again when it ends, and whether it dissolves into its start.
#[derive(Debug, Default)]
pub struct Looping {
    pub on: AtomicBool,
    pub soft: AtomicBool,
}

/// An FFmpeg decoding a video, ended when it's let go of.
#[derive(Debug)]
pub struct Decoder(pub Child);

impl Drop for Decoder {
    fn drop(&mut self) {
        let _ = self.0.kill();
        let _ = self.0.wait();
    }
}

/// A video being decoded: FFmpeg writes `width` x `height` RGBA frames, and when each is due unless
/// it's a camera or capture card, whose frames are shown as they come.
#[derive(Debug)]
pub struct Stream {
    pub child: Decoder,
    pub width: u32,
    pub height: u32,
    /// Where in the video it starts decoding.
    pub from: Duration,
    /// Where the video starts when it comes round.
    pub start: Duration,
    /// Where it ends, if that's known: its last frame and its sound may end before.
    pub end: Option<Duration>,
    /// Its soundtrack, for a video that has one and plays with sound.
    pub sound: Option<Soundtrack>,
    /// A frame already read off the decoder, shown first.
    pub first: Option<Vec<u8>>,
}

/// A decoded frame and when in the video it's due, or None for as soon as it comes.
struct Frame {
    rgba: Vec<u8>,
    at: Option<Duration>,
}

/// A video's soundtrack and the sound output it plays through.
#[derive(Debug, Clone)]
pub struct Soundtrack {
    pub tools: Tools,
    pub media: MediaId,
    pub source: PathBuf,
    /// Where the video starts and ends, as its [`Stream`] says.
    pub start: Duration,
    pub end: Option<Duration>,
    /// The output chosen for it, or None for the Mac's default.
    pub outlet: Option<crate::sound_outputs::Outlet>,
    pub levels: Arc<Levels>,
    /// The live video's loop, which hushes its sound under walk-in music while it is on.
    pub looping: Option<Arc<Looping>>,
    /// The sound that goes out with the picture, mixed with walk-in music.
    pub bus: Option<Arc<crate::audio::Bus>>,
}

impl Soundtrack {
    /// Plays the soundtrack `from` a point in it; None, logged, if it won't start, as the picture
    /// plays on without it. If the video ends while it loops, the sound comes round from the video's
    /// start with no hole, as each pass is decoded ahead.
    fn play(&self, from: Duration) -> Option<Audio> {
        let audio = Audio::default();
        let track = |from| Track {
            media: self.media.clone(),
            source: self.source.clone(),
            length: self.end.map(|end| end.saturating_sub(from)),
            from,
            until: self.end,
            video: true,
            hush: self.looping.clone(),
        };
        match audio.play(
            audio.turn(),
            &self.tools,
            vec![track(from), track(self.start)],
            Duration::ZERO,
            self.end.is_some(),
            crate::audio::Destination {
                outlet: self.outlet.clone(),
                bus: self.bus.clone(),
                levels: Arc::clone(&self.levels),
            },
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

    /// Whether `media` plays on any wall now.
    pub fn runs(&self, media: &MediaId) -> bool {
        let walls = [&self.audience, &self.stage, &self.ndi, &self.decklink];
        walls.iter().any(|wall| wall.runs(media))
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
    child: Arc<Mutex<Decoder>>,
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
            return Err(ImportError::Unreadable(
                "the video was stopped before it started".into(),
            ));
        }
        self.on_screen.store(session, Ordering::Release);
        let shown = Shown {
            session,
            width: stream.width,
            height: stream.height,
            from: stream.from,
            since: None,
            start: stream.start,
            end: stream.end,
            hold,
            sound: stream.sound.take(),
            voice: None,
            looped: false,
            shows: self.shows,
            waiting: Arc::default(),
        };
        let behind = Arc::ptr_eq(&looping, &self.backdrop);
        let restart = Restart {
            start,
            looping,
            behind,
            tries: 0,
            next: None,
        };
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
        let frames = read(&mut stream)?;
        let child = Arc::new(Mutex::new(stream.child));
        let decoder = Arc::clone(&child);
        let (control, thread) = Self::start(frames, shown, restart, decoder, ended, proxy)?;
        Ok(Playing {
            session,
            media: media.cloned(),
            paused: false,
            behind: false,
            control,
            child,
            thread,
        })
    }

    fn start(
        mut frames: Receiver<Frame>,
        mut shown: Shown,
        mut restart: Restart,
        decoder: Arc<Mutex<Decoder>>,
        ended: Arc<AtomicU64>,
        proxy: EventLoopProxy<UserEvent>,
    ) -> Result<(Sender<Control>, JoinHandle<()>)> {
        let (control, controls) = mpsc::channel();
        let thread = std::thread::Builder::new()
            .name("video".into())
            .spawn(move || {
                let end = loop {
                    let end = shown.play_out(&frames, &controls, &mut restart, &proxy);
                    let goes_on = match end {
                        Ended::AtItsEnd => restart.loops(),
                        Ended::Stalled => restart.behind,
                        Ended::Otherwise => false,
                    };
                    if !goes_on {
                        break end;
                    }
                    if end == Ended::Stalled {
                        kill(&decoder);
                        shown.since = None;
                    }
                    match restart.keep_on(&decoder, &mut shown, &controls) {
                        Some(next) => frames = next,
                        None => break Ended::Otherwise,
                    }
                };
                kill(&decoder);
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

/// How a looping video comes round: the next pass's decoder starts before this one ends, so its
/// first frame is ready in time even when FFmpeg is slow to start on a busy Mac.
struct Restart {
    start: Starter,
    looping: Arc<Looping>,
    behind: bool,
    /// How many passes running gave no frame.
    tries: usize,
    next: Option<Receiver<Result<Stream, ImportError>>>,
}

impl Restart {
    /// Whether the video loops, letting go of a next pass it no longer needs.
    fn loops(&mut self) -> bool {
        let loops = self.looping.on.load(Ordering::Acquire);
        self.next.take_if(|_| !loops);
        loops
    }

    /// Starts the next pass's decoder unless it's started.
    fn ready(&mut self) {
        if self.next.is_some() {
            return;
        }
        let (started, next) = mpsc::channel();
        let start = Arc::clone(&self.start);
        match std::thread::Builder::new()
            .name("video-next".into())
            .spawn(move || started.send(start(Duration::ZERO)).is_ok())
        {
            Ok(_) => self.next = Some(next),
            Err(error) => tracing::warn!("couldn't start the video's next pass: {error}"),
        }
    }

    /// Starts the next pass. A video behind words is tried until it starts or the player lets go of
    /// it, as nobody has a button to set it moving again.
    fn keep_on(
        &mut self,
        decoder: &Mutex<Decoder>,
        shown: &mut Shown,
        controls: &Receiver<Control>,
    ) -> Option<Receiver<Frame>> {
        loop {
            if let Some(last) = self.tries.checked_sub(1) {
                let wait = RETRY_S.get(last).or(RETRY_S.last()).copied();
                match controls.recv_timeout(Duration::from_secs(wait.unwrap_or(1))) {
                    Ok(control) => shown.hold = matches!(control, Control::Pause),
                    Err(RecvTimeoutError::Timeout) => {}
                    Err(RecvTimeoutError::Disconnected) => return None,
                }
            }
            self.tries += 1;
            match self.again(decoder, shown) {
                Ok(frames) => return Some(frames),
                Err(error) => tracing::warn!("couldn't start the video again: {error:#}"),
            }
            if !self.behind {
                return None;
            }
        }
    }

    /// The pass's next frame, or none once it has no more. It stalls when its decoder is stuck or,
    /// for a video behind words, ended without its first frame.
    fn frame(&mut self, frames: &Receiver<Frame>, first: bool) -> Result<Option<Frame>, Ended> {
        match frames.recv_timeout(STALL) {
            Ok(frame) => {
                self.tries = 0;
                Ok(Some(frame))
            }
            Err(RecvTimeoutError::Disconnected) if !(first && self.behind) => Ok(None),
            Err(why) => {
                tracing::warn!("FFmpeg stopped sending video frames ({why}); stopped it");
                Err(Ended::Stalled)
            }
        }
    }

    /// Swaps the ended decoder for the next pass's, so stopping the player ends it.
    fn again(&mut self, decoder: &Mutex<Decoder>, shown: &mut Shown) -> Result<Receiver<Frame>> {
        self.ready();
        let next = self.next.take().context("no thread to start it")?;
        let mut stream = next.recv()?.map_err(|error| anyhow!("{error}"))?;
        let frames = read(&mut stream)?;
        *decoder.lock().unwrap_or_else(PoisonError::into_inner) = stream.child;
        // The soundtrack comes round by itself, so the clock carries on with it unless it ended or
        // the video's start or end was changed.
        let same = shown.end.is_some() && (shown.start, shown.end) == (stream.start, stream.end);
        shown.voice.take_if(|voice| !same || !voice.active());
        shown.since = shown
            .since
            .zip(shown.end)
            .map(|(since, end)| since + end.saturating_sub(shown.from))
            .filter(|_| shown.voice.is_some() || stream.sound.is_none());
        (shown.width, shown.height) = (stream.width, stream.height);
        (shown.from, shown.start, shown.end) = (stream.from, stream.start, stream.end);
        shown.looped = self.looping.soft.load(Ordering::Acquire);
        shown.sound = stream.sound;
        Ok(frames)
    }
}

fn kill(decoder: &Mutex<Decoder>) {
    let mut child = decoder.lock().unwrap_or_else(PoisonError::into_inner);
    let _ = child.0.kill();
    let _ = child.0.wait();
}

/// Reads the decoder's frames on a thread of their own, which holds each until it's wanted.
fn read(stream: &mut Stream) -> Result<Receiver<Frame>> {
    let child = &mut stream.child.0;
    let stdout = child
        .stdout
        .take()
        .ok_or_else(|| anyhow!("FFmpeg has no output to read"))?;
    let times = child.stderr.take().map(BufReader::new);
    let frame_bytes = usize::try_from(u64::from(stream.width) * u64::from(stream.height) * 4)?;
    let (first, from) = (stream.first.take(), stream.from);
    let (frames_tx, frames) = mpsc::sync_channel(0);
    std::thread::Builder::new()
        .name("video-read".into())
        .spawn(move || {
            let first = first.map(|rgba| Frame { rgba, at: None });
            if first.is_none_or(|frame| frames_tx.send(frame).is_ok()) {
                read_frames(stdout, times, from, frame_bytes, &frames_tx);
            }
        })
        .context("starting the video reader")?;
    Ok(frames)
}

fn read_frames(
    mut stdout: ChildStdout,
    mut times: Option<BufReader<ChildStderr>>,
    from: Duration,
    frame_bytes: usize,
    frames: &mpsc::SyncSender<Frame>,
) {
    loop {
        let mut rgba = vec![0; frame_bytes];
        if stdout.read_exact(&mut rgba).is_err() {
            return;
        }
        let at = match times.as_mut().map(next_time) {
            Some(Some(after)) => Some(from + after),
            Some(None) => return,
            None => None,
        };
        if frames.send(Frame { rgba, at }).is_err() {
            return;
        }
    }
}

/// The next frame's time, passing over anything else a library inside FFmpeg writes there.
fn next_time(times: &mut BufReader<ChildStderr>) -> Option<Duration> {
    let mut line = Vec::new();
    while times.read_until(b'\n', &mut line).ok()? > 0 {
        let time = str::from_utf8(&line)
            .ok()
            .and_then(|line| line.trim().parse::<i64>().ok());
        if let Some(micros) = time {
            return Some(Duration::from_micros(u64::try_from(micros).unwrap_or(0)));
        }
        line.clear();
    }
    None
}

impl Playing {
    fn end(self) {
        let mut child = self.child.lock().unwrap_or_else(PoisonError::into_inner);
        let _ = child.0.kill();
    }
}

/// The pass on screen and its clock: the video was at `from` at the moment `since`, and stands
/// there while that is None.
struct Shown {
    session: u64,
    width: u32,
    height: u32,
    from: Duration,
    since: Option<Instant>,
    start: Duration,
    end: Option<Duration>,
    /// Holds the first frame rather than playing on.
    hold: bool,
    sound: Option<Soundtrack>,
    /// The soundtrack playing now, which plays on by itself as the video comes round.
    voice: Option<Audio>,
    /// Dissolves into its first frame as a soft loop goes round. The dissolve waits for that frame
    /// because a busy Mac can take longer to start the decoder again than the dissolve lasts.
    looped: bool,
    shows: Shows,
    waiting: Arc<Waiting>,
}

#[derive(Debug, PartialEq, Eq)]
enum Ended {
    AtItsEnd,
    Stalled,
    Otherwise,
}

impl Shown {
    /// Settles the clock as a pass's first frame is ready. It keeps to its sound, passing over any
    /// passes the frame was too late for; without sound it starts again from a late frame.
    fn settle(&mut self) {
        let late = self.now().saturating_sub(self.from);
        if self.voice.is_none() && late > LOOK {
            self.since = Some(Instant::now());
        } else if let Some(end) = self.end
            && let length = end.saturating_sub(self.start)
            && let Some(passes) = late.as_nanos().checked_div(length.as_nanos())
        {
            let missed = length.saturating_mul(u32::try_from(passes).unwrap_or(u32::MAX));
            self.since = self.since.map(|since| since + missed);
        }
    }

    /// Sets the clock and the sound going from where the video stands.
    fn resume(&mut self) {
        self.voice = self.sound.as_ref().and_then(|sound| sound.play(self.from));
        self.since = Some(Instant::now());
    }

    /// Stops the clock and the sound where the video is.
    fn stand(&mut self) {
        self.from = self.now();
        self.since = None;
        drop(self.voice.take());
    }

    /// How far into the video the clock is.
    fn now(&self) -> Duration {
        self.from + self.since.map_or(Duration::ZERO, |since| since.elapsed())
    }

    /// Hands each frame to the screen when it's due, until the video ends, its decoder stalls,
    /// or the player lets go of it. The last frame stays up until the video's end, as the sound can
    /// go on after it.
    fn play_out(
        &mut self,
        frames: &Receiver<Frame>,
        controls: &Receiver<Control>,
        restart: &mut Restart,
        proxy: &EventLoopProxy<UserEvent>,
    ) -> Ended {
        let (mut playing, mut first, mut done) = (!std::mem::take(&mut self.hold), true, false);
        let mut waiting: Option<Frame> = None;
        let (mut last, mut lasts) = (self.from, Duration::ZERO);
        // The sound's decoder starts beside the picture's, so play waits for the slower and not both.
        if playing && self.since.is_none() {
            self.resume();
        }
        loop {
            if waiting.is_none() && !done {
                waiting = match restart.frame(frames, first) {
                    Ok(next) => next,
                    Err(end) => {
                        self.hold = !playing;
                        return end;
                    }
                };
                done = waiting.is_none();
            }
            let ends = self.end.or(done.then_some(last + lasts));
            let ends = ends.filter(|_| done || restart.loops());
            let control = if first || playing {
                let due = waiting
                    .as_ref()
                    .map(|frame| frame.at.filter(|_| !first).unwrap_or_default());
                let next = due.into_iter().chain(ends).min();
                let wait = next.map_or(LOOK, |next| next.saturating_sub(self.now()).min(LOOK));
                controls.recv_timeout(wait)
            } else {
                controls.recv().map_err(|_| RecvTimeoutError::Disconnected)
            };
            match control {
                Ok(Control::Pause) if playing => {
                    playing = false;
                    self.stand();
                }
                Ok(Control::Play) if !playing => {
                    playing = true;
                    self.resume();
                }
                Ok(Control::Pause | Control::Play) => {}
                Err(RecvTimeoutError::Disconnected) => return Ended::Otherwise,
                Err(RecvTimeoutError::Timeout) => {
                    if first && waiting.is_some() {
                        self.settle();
                    }
                    let now = self.now();
                    if playing && self.end.is_some_and(|end| now + LEAD >= end) && restart.loops() {
                        restart.ready();
                    }
                    let due = |at| at <= now && ends.is_none_or(|ends| at < ends);
                    let frame = waiting.take_if(|frame| first || frame.at.is_none_or(due));
                    let position = frame
                        .as_ref()
                        .and_then(|frame| frame.at.filter(|_| !first))
                        .unwrap_or_else(|| ends.map_or(now, |ends| ends.min(now)));
                    let at = u64::try_from(position.as_millis()).unwrap_or(u64::MAX);
                    if let Some(frame) = frame {
                        (last, lasts) = (position, position.saturating_sub(last));
                        let (sent, over) = Sent::new(&self.waiting);
                        if over && !first {
                            drop(sent);
                            self.waiting.skipped.fetch_add(1, Ordering::AcqRel);
                            continue;
                        }
                        let picture = Picture {
                            width: self.width,
                            height: self.height,
                            rgba: frame.rgba,
                        };
                        if first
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
                        first = false;
                    } else if self.shows == Shows::Live
                        && proxy
                            .send_event(UserEvent::VideoAt(self.session, at))
                            .is_err()
                    {
                        return Ended::Otherwise;
                    }
                    if ends.is_some_and(|ends| now >= ends) {
                        return Ended::AtItsEnd;
                    }
                }
            }
        }
    }
}
