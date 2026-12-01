//! Plays the live video: FFmpeg decodes it in its own process and a thread hands each frame to
//! the renderer when it's due. Each start is a new session, and the screen takes a frame only
//! while its session is the one on screen, so a frame still on its way when the video stops
//! can't overwrite what came after it.

use std::io::Read;
use std::process::{Child, ChildStdout};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::mpsc::{self, Receiver, RecvTimeoutError, Sender};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow};
use livepresenter_api::library::MediaId;
use winit::event_loop::EventLoopProxy;

use crate::app::UserEvent;
use crate::render::Picture;

/// A decoder that goes this long without a frame while playing is stuck, and is stopped.
const STALL: Duration = Duration::from_secs(10);

/// A video being decoded: FFmpeg writes `width` x `height` RGBA frames, one every `period`.
#[derive(Debug)]
pub struct Stream {
    pub child: Child,
    pub width: u32,
    pub height: u32,
    pub period: Duration,
}

#[derive(Debug)]
pub struct Player {
    proxy: EventLoopProxy<UserEvent>,
    now: Mutex<Option<Playing>>,
    sessions: AtomicU64,
    on_screen: Arc<AtomicU64>,
}

#[derive(Debug)]
struct Playing {
    session: u64,
    media: MediaId,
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
        Self {
            proxy,
            now: Mutex::default(),
            sessions: AtomicU64::new(0),
            on_screen: Arc::default(),
        }
    }

    /// The session whose frames the screen shows; 0 for none.
    pub fn on_screen(&self) -> Arc<AtomicU64> {
        Arc::clone(&self.on_screen)
    }

    /// Plays on `media` if it's paused part way, else starts it from its first frame. Its session.
    /// The player isn't held while the video starts, so a stop meanwhile is never kept waiting and
    /// wins: the start is undone.
    pub fn play(
        &self,
        media: &MediaId,
        start: impl FnOnce() -> Result<Stream, crate::media::ImportError>,
    ) -> Result<u64, crate::media::ImportError> {
        let session = {
            let mut now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
            if let Some(playing) = now.as_ref()
                && playing.media == *media
                && !playing.thread.is_finished()
                && playing.control.send(Control::Play).is_ok()
            {
                return Ok(playing.session);
            }
            self.on_screen.store(0, Ordering::Release);
            if let Some(old) = now.take() {
                old.end();
            }
            self.sessions.fetch_add(1, Ordering::AcqRel) + 1
        };
        let mut stream = start()?;
        let mut now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        if self.sessions.load(Ordering::Acquire) != session {
            let _ = stream.child.kill();
            let _ = stream.child.wait();
            return Err(crate::media::ImportError::Unreadable(
                "the video was stopped before it started".into(),
            ));
        }
        self.on_screen.store(session, Ordering::Release);
        let playing = Self::spawn(stream, media, session, self.proxy.clone()).map_err(|error| {
            self.on_screen.store(0, Ordering::Release);
            crate::media::ImportError::Save(error)
        })?;
        *now = Some(playing);
        Ok(session)
    }

    /// Holds the video on its frame. The paused session, if a video is playing.
    pub fn pause(&self) -> Option<u64> {
        let now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        let playing = now.as_ref()?;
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
        media: &MediaId,
        session: u64,
        proxy: EventLoopProxy<UserEvent>,
    ) -> Result<Playing> {
        let stdout = stream.child.stdout.take();
        let child = Arc::new(Mutex::new(stream.child));
        let playing = Self::start(
            stdout,
            Shown {
                session,
                width: stream.width,
                height: stream.height,
                period: stream.period,
            },
            Arc::clone(&child),
            proxy,
        );
        match playing {
            Ok((control, thread)) => Ok(Playing {
                session,
                media: media.clone(),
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
        shown: Shown,
        decoder: Arc<Mutex<Child>>,
        proxy: EventLoopProxy<UserEvent>,
    ) -> Result<(Sender<Control>, JoinHandle<()>)> {
        let stdout = stdout.ok_or_else(|| anyhow!("FFmpeg has no output to read"))?;
        let frame_bytes = usize::try_from(u64::from(shown.width) * u64::from(shown.height) * 4)?;
        let (frames_tx, frames) = mpsc::sync_channel(1);
        std::thread::Builder::new()
            .name("video-read".into())
            .spawn(move || read_frames(stdout, frame_bytes, &frames_tx))
            .context("starting the video reader")?;
        let (control, controls) = mpsc::channel();
        let thread = std::thread::Builder::new()
            .name("video".into())
            .spawn(move || {
                shown.play_out(&frames, &controls, &proxy);
                let mut child = decoder.lock().unwrap_or_else(PoisonError::into_inner);
                let _ = child.kill();
                let _ = child.wait();
                let _ = proxy.send_event(UserEvent::VideoEnded(shown.session));
            })
            .context("starting the video")?;
        Ok((control, thread))
    }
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
}

impl Shown {
    /// Hands each frame to the screen when it's due, until the video ends, its decoder stalls,
    /// or the player lets go of it.
    fn play_out(
        &self,
        frames: &Receiver<Vec<u8>>,
        controls: &Receiver<Control>,
        proxy: &EventLoopProxy<UserEvent>,
    ) {
        let mut shown: u32 = 0;
        let mut playing = true;
        let (mut since, mut from) = (Instant::now(), 0);
        loop {
            let control = if playing {
                let due = since + self.period * (shown - from);
                controls.recv_timeout(due.saturating_duration_since(Instant::now()))
            } else {
                controls.recv().map_err(|_| RecvTimeoutError::Disconnected)
            };
            match control {
                Ok(Control::Pause) => playing = false,
                Ok(Control::Play) if !playing => {
                    playing = true;
                    (since, from) = (Instant::now(), shown);
                }
                Ok(Control::Play) => {}
                Err(RecvTimeoutError::Disconnected) => return,
                Err(RecvTimeoutError::Timeout) => match frames.recv_timeout(STALL) {
                    Ok(rgba) => {
                        let position = self.period * shown;
                        let picture = Picture {
                            width: self.width,
                            height: self.height,
                            rgba,
                        };
                        let at = u64::try_from(position.as_millis()).unwrap_or(u64::MAX);
                        if proxy
                            .send_event(UserEvent::VideoFrame(self.session, picture, at))
                            .is_err()
                        {
                            return;
                        }
                        shown = shown.saturating_add(1);
                    }
                    Err(RecvTimeoutError::Timeout) => {
                        tracing::warn!("FFmpeg stopped sending video frames; stopped it");
                        return;
                    }
                    Err(RecvTimeoutError::Disconnected) => return,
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
