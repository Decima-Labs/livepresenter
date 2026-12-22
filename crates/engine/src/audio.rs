//! Walk-in music: FFmpeg decodes each track in its own process, a thread here mixes them, each
//! dissolving into the next with equal-power gains, and writes the mix in real time to FFmpeg's
//! sound output, or to the file `LIVEPRESENTER_AUDIO_SINK` names, which is how the loops listen
//! without a sound reaching the Mac's speakers.

use std::collections::{BTreeMap, HashMap};
use std::f64::consts::FRAC_PI_2;
use std::fs::File;
use std::io::{ErrorKind, Read, Write};
use std::path::PathBuf;
use std::process::{Child, ChildStdout};
use std::sync::atomic::{AtomicBool, AtomicU64, AtomicUsize, Ordering};
use std::sync::mpsc::{self, Receiver, Sender, SyncSender, TryRecvError};
use std::sync::{Arc, Mutex, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use livepresenter_api::SoundLevel;
use livepresenter_api::audio::{AudioStatus, AudioTrack};
use livepresenter_api::library::{MediaId, Volume};

use crate::ffmpeg::{SOUND_RATE, Tools};
use crate::sound_outputs::{KeptOutput, Outlet, route};
use crate::video::Looping;

pub const SINK_ENV: &str = "LIVEPRESENTER_AUDIO_SINK";
/// Frames mixed at a time: 10 ms.
const CHUNK: usize = 480;
const SAMPLES: usize = CHUNK * 2;
/// How far ahead of the clock the mix is written, so a late wake never leaves the output dry.
const AHEAD: Duration = Duration::from_millis(100);
/// Decoded chunks a track keeps waiting: half a second.
const WAITING: usize = 50;
/// How long before its crossfade the next track's decoder starts, so its sound is waiting when the crossfade begins
/// even when FFmpeg is slow to start on a busy Mac.
pub const LEAD: Duration = Duration::from_secs(2);
/// How long a new track may take to decode its first chunk before play gives up; longer than a
/// busy Mac needs to start FFmpeg, shorter than an operator waits for Next.
const READY: Duration = Duration::from_secs(5);
/// Mixed chunks waiting for the sound output: a quarter second, as sound for a picture must keep near it.
const QUEUE: usize = 25;
/// How long the output may take nothing with its queue full before it's given up for lost, and how
/// often a lost one is tried again.
const RETRY: Duration = Duration::from_secs(1);
/// How long an output may take to start, as a wireless one does, before it's given up.
const OPENING: Duration = Duration::from_secs(15);
/// Chunks an output takes before it has surely started: three seconds, as FFmpeg reads up to half
/// that ahead of an output that plays nothing.
const STARTED: usize = 300;
/// How long a finished mix waits for the output to take what was queued.
const TAKEN: Duration = Duration::from_millis(500);
/// How long the meter holds a peak before a quieter one takes its place.
const PEAK_HOLD: Duration = Duration::from_millis(100);
/// How long after the last sound the meter reads silence.
const PEAK_GONE: Duration = Duration::from_millis(250);
const METER_FLOOR_DB: f32 = -60.0;

#[derive(Debug, Clone)]
pub struct Track {
    pub media: MediaId,
    pub source: PathBuf,
    pub length: Option<Duration>,
    /// Where in the file it starts.
    pub from: Duration,
    /// Where in the file it stops, when before its end.
    pub until: Option<Duration>,
    /// The file is a video, whose soundtrack plays.
    pub video: bool,
    /// The video's loop: while it is on, the soundtrack comes round again, and falls silent under
    /// walk-in music, so a pre-service loop and the music don't play over each other.
    pub hush: Option<Arc<Looping>>,
}

impl Track {
    fn hushed(&self, levels: &Levels) -> bool {
        self.hush
            .as_ref()
            .is_some_and(|looping| looping.on.load(Ordering::Acquire))
            && levels.music.load(Ordering::Acquire)
    }
}

/// What every mixer shares: each item's volume, which reaches a track already playing, and the
/// loudest sample any mixer sent out lately, for the meter.
#[derive(Debug, Default)]
pub struct Levels {
    volumes: Mutex<HashMap<MediaId, Volume>>,
    peak: Mutex<Option<(Instant, f32)>>,
    /// Walk-in music is playing.
    music: AtomicBool,
    /// How many mixes of music, and of video sound, have lost their sound output.
    music_lost: AtomicUsize,
    video_lost: AtomicUsize,
}

impl Levels {
    pub fn set(&self, media: &MediaId, volume: Volume) {
        let mut volumes = lock(&self.volumes);
        if volume.is_full() {
            volumes.remove(media);
        } else {
            volumes.insert(media.clone(), volume);
        }
    }

    fn gain(&self, media: &MediaId) -> f32 {
        lock(&self.volumes)
            .get(media)
            .map_or(1.0, |volume| volume.gain())
    }

    fn heard(&self, peak: f32) {
        let now = Instant::now();
        let mut held = lock(&self.peak);
        match *held {
            Some((at, loudest)) if now.duration_since(at) < PEAK_HOLD && loudest >= peak => {}
            _ => *held = Some((now, peak)),
        }
    }

    /// Whether music, or video sound, is playing that the room can't hear, as its output is gone.
    pub fn output_lost(&self, video: bool) -> bool {
        self.losses(video).load(Ordering::Acquire) > 0
    }

    fn losses(&self, video: bool) -> &AtomicUsize {
        if video {
            &self.video_lost
        } else {
            &self.music_lost
        }
    }

    /// The meter's reading, or None for silence.
    pub fn reading(&self) -> Option<SoundLevel> {
        let (at, peak) = (*lock(&self.peak))?;
        let db = 20.0 * peak.log10();
        if at.elapsed() > PEAK_GONE || db.is_nan() || db < METER_FLOOR_DB {
            return None;
        }
        Some(SoundLevel {
            peak_db: whole_db(db.min(0.0)),
        })
    }
}

#[derive(Debug, Default)]
pub struct Audio {
    now: Mutex<Option<Walk>>,
    /// Counts each play and stop asked for, so one still starting gives way to a later one.
    turn: AtomicU64,
}

#[derive(Debug)]
struct Walk {
    stop: Sender<u64>,
    thread: JoinHandle<()>,
    status: Arc<Mutex<AudioStatus>>,
    paused: Arc<AtomicBool>,
}

impl Walk {
    fn end(self) {
        let _ = self.stop.send(0);
        let _ = self.thread.join();
    }
}

impl Audio {
    /// Takes the next turn, for a [`Self::play`] asked for now.
    pub fn turn(&self) -> u64 {
        self.turn.fetch_add(1, Ordering::AcqRel) + 1
    }

    pub fn status(&self) -> AudioStatus {
        let now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        now.as_ref()
            .filter(|walk| !walk.thread.is_finished())
            .map_or_default(|walk| lock(&walk.status).clone())
    }

    /// Whether a mixer is still writing; a finished track is not.
    pub fn active(&self) -> bool {
        let now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        now.as_ref().is_some_and(|walk| !walk.thread.is_finished())
    }

    /// Plays `tracks` in turn in place of anything playing, each dissolving into the next over
    /// `crossfade`, from the first again after the last when `repeat`, where `to`
    /// says, each track at its volume in `levels`. The first track's decoder is ready before
    /// anything playing is cut, so Next from one sound to the next leaves no hole while FFmpeg
    /// starts. Plays nothing if another play or a stop has been asked for since `turn`.
    pub fn play(
        &self,
        turn: u64,
        tools: &Tools,
        tracks: Vec<Track>,
        crossfade: Duration,
        repeat: bool,
        to: Destination,
    ) -> Result<AudioStatus> {
        let first = tracks.first().context("no tracks to play")?;
        let mut current = Voice::start(tools, first, 0)?;
        let out = Output::open(tools, &to)?;
        current.wait_ready()?;
        let superseded = || self.turn.load(Ordering::Acquire) != turn;
        let old = {
            let mut now = lock(&self.now);
            if superseded() { None } else { now.take() }
        };
        if let Some(old) = old {
            old.end();
        }
        let status = Arc::new(Mutex::new(AudioStatus {
            playing: Some(AudioTrack {
                media: first.media.clone(),
                index: 0,
                position_ms: 0,
            }),
            media: tracks.iter().map(|track| track.media.clone()).collect(),
            crossfade_ms: u32::try_from(crossfade.as_millis()).unwrap_or(u32::MAX),
            repeat,
            fading_out: false,
            paused: false,
            output_lost: false,
            video_output_lost: false,
        }));
        let paused = Arc::new(AtomicBool::new(false));
        let (stop, stops) = mpsc::channel();
        let mut now = lock(&self.now);
        if superseded() {
            drop(now);
            return Ok(self.status());
        }
        let mixer = Mixer {
            tools: tools.clone(),
            tracks,
            crossfade: frames(crossfade),
            repeat,
            current,
            queued: None,
            next: None,
            status: Arc::clone(&status),
            levels: to.levels,
            bus: to.bus.map(|bus| bus.join()),
            paused: Arc::clone(&paused),
        };
        let thread = std::thread::Builder::new()
            .name("audio".into())
            .spawn(move || mixer.run(out, &stops))
            .context("starting the audio mixer")?;
        let started = lock(&status).clone();
        *now = Some(Walk {
            stop,
            thread,
            status,
            paused,
        });
        Ok(started)
    }

    /// Holds the music where it is, or plays on from there; the tracks keep their place.
    pub fn pause(&self, paused: bool) -> AudioStatus {
        let now = self.now.lock().unwrap_or_else(PoisonError::into_inner);
        let Some(walk) = now.as_ref().filter(|walk| !walk.thread.is_finished()) else {
            return AudioStatus::default();
        };
        walk.paused.store(paused, Ordering::Release);
        let mut status = lock(&walk.status);
        status.paused = paused;
        status.clone()
    }

    /// Fades the music out over `fade`, or ends it at once for none.
    pub fn stop(&self, fade: Duration) -> AudioStatus {
        self.turn();
        let mut now = lock(&self.now);
        if fade.is_zero() {
            let old = now.take();
            drop(now);
            if let Some(walk) = old {
                walk.end();
            }
            return AudioStatus::default();
        }
        let Some(walk) = now.as_ref().filter(|walk| !walk.thread.is_finished()) else {
            return AudioStatus::default();
        };
        let _ = walk.stop.send(frames(fade));
        let mut status = lock(&walk.status);
        status.fading_out = true;
        status.clone()
    }
}

impl Drop for Audio {
    fn drop(&mut self) {
        let now = self.now.get_mut().unwrap_or_else(PoisonError::into_inner);
        if let Some(walk) = now.take() {
            walk.end();
        }
    }
}

/// Where a mix plays: the sound output and its channels, None for the Mac's default, and where
/// else it goes as it's written.
#[derive(Debug)]
pub struct Destination {
    pub outlet: Option<Outlet>,
    pub bus: Option<Arc<Bus>>,
    pub levels: Arc<Levels>,
}

/// The sound that goes out with the picture, to the NDI screens and embedded in the DeckLink
/// audience output: walk-in music and video sound mixed into one, as the room hears them, each
/// already hushed or not by its own mixer.
#[derive(Debug)]
pub struct Bus {
    ndi: crate::ndi::Ndi,
    decklink: Arc<crate::decklink::Feed>,
    taps: crate::stream::Taps,
    mixing: Mutex<Mixing>,
}

#[derive(Debug, Default)]
struct Mixing {
    /// Mixed samples not yet sent, the first of them at `start` on the bus's count.
    pending: Vec<f32>,
    start: u64,
    /// Where each joined mixer writes next.
    joined: BTreeMap<u64, u64>,
    next: u64,
}

/// How far, in interleaved samples, the bus waits for a mixer that falls behind before sending
/// without it: a fifth of a second.
const BUS_WAITS: usize = SOUND_RATE as usize * 2 / 5;

impl Bus {
    #[must_use]
    pub fn new(
        ndi: crate::ndi::Ndi,
        decklink: Arc<crate::decklink::Feed>,
        taps: crate::stream::Taps,
    ) -> Arc<Self> {
        Arc::new(Self {
            ndi,
            decklink,
            taps,
            mixing: Mutex::default(),
        })
    }

    /// The recording and the stream the mixed sound also goes to.
    pub fn taps(&self) -> &crate::stream::Taps {
        &self.taps
    }

    fn join(self: &Arc<Self>) -> Inlet {
        let mut mixing = lock(&self.mixing);
        let id = mixing.next;
        mixing.next += 1;
        let start = mixing.start;
        mixing.joined.insert(id, start);
        Inlet {
            bus: Arc::clone(self),
            id,
        }
    }

    /// Sends what every joined mixer has written, and what one far behind is no longer waited for.
    fn flush(&self, mixing: &mut Mixing) {
        let written = mixing.joined.values().min().map_or(usize::MAX, |&least| {
            usize::try_from(least.saturating_sub(mixing.start)).unwrap_or(usize::MAX)
        });
        let ready = written
            .max(mixing.pending.len().saturating_sub(BUS_WAITS))
            .min(mixing.pending.len());
        if ready == 0 {
            return;
        }
        let sent: Vec<f32> = mixing.pending.drain(..ready).collect();
        mixing.start += ready as u64;
        self.ndi.send_sound(&sent);
        self.decklink.send_sound(&sent);
        self.taps.send_sound(&sent);
    }
}

/// One mixer's way onto the bus; it leaves when dropped.
struct Inlet {
    bus: Arc<Bus>,
    id: u64,
}

impl Inlet {
    fn send(&self, stereo: &[f32]) {
        let mut mixing = lock(&self.bus.mixing);
        let at = mixing
            .joined
            .get(&self.id)
            .copied()
            .unwrap_or_default()
            .max(mixing.start);
        let offset = usize::try_from(at - mixing.start).unwrap_or(usize::MAX);
        let end = offset.saturating_add(stereo.len());
        if mixing.pending.len() < end {
            mixing.pending.resize(end, 0.0);
        }
        for (mixed, sample) in mixing.pending.iter_mut().skip(offset).zip(stereo) {
            *mixed += sample;
        }
        mixing.joined.insert(self.id, at + stereo.len() as u64);
        self.bus.flush(&mut mixing);
    }
}

impl Drop for Inlet {
    fn drop(&mut self) {
        let mut mixing = lock(&self.bus.mixing);
        mixing.joined.remove(&self.id);
        self.bus.flush(&mut mixing);
    }
}

struct Mixer {
    tools: Tools,
    tracks: Vec<Track>,
    crossfade: u64,
    repeat: bool,
    current: Voice,
    /// The next track, decoding ahead until its crossfade begins.
    queued: Option<Voice>,
    next: Option<Voice>,
    status: Arc<Mutex<AudioStatus>>,
    levels: Arc<Levels>,
    bus: Option<Inlet>,
    paused: Arc<AtomicBool>,
}

impl Mixer {
    fn run(mut self, mut out: Output, stops: &Receiver<u64>) {
        let music = self.tracks.iter().all(|track| !track.video);
        if music {
            self.levels.music.store(true, Ordering::Release);
        }
        let clock = Instant::now();
        let mut written: u64 = 0;
        let mut fade: Option<(u64, u64)> = None;
        let mut mix = [0.0_f32; SAMPLES];
        let mut was_paused = false;
        let ran_out = loop {
            match stops.try_recv() {
                // One more chunk fades out what is playing, as a cut mid-wave clicks.
                Ok(0) | Err(TryRecvError::Disconnected) => {
                    let (total, left) = fade.unwrap_or((1, 1));
                    let chunk = CHUNK as u64;
                    fade = Some((chunk.saturating_mul(total) / left.max(1), chunk));
                }
                Ok(frames) => {
                    fade.get_or_insert((frames, frames));
                }
                Err(TryRecvError::Empty) => {}
            }
            let paused = self.paused.load(Ordering::Acquire);
            if !paused
                && fade.is_none()
                && self.next.is_none()
                && self.queued.is_none()
                && self.due(frames(LEAD))
            {
                self.queued = self.start_after(self.current.index);
            }
            if !paused && fade.is_none() && self.next.is_none() && self.due(0) {
                self.next = self.after_current();
            }
            mix.fill(0.0);
            if !(paused && was_paused) {
                let heard = clock + Duration::from_millis(written * 1000 / u64::from(SOUND_RATE));
                self.current.wait_chunk(heard);
                if let Some(next) = self.next.as_mut() {
                    next.wait_chunk(heard);
                }
            }
            // Paused, the mix is silence and no track moves on; the chunk either side of a pause
            // is ramped so the cut doesn't click.
            let ended = if paused && was_paused {
                false
            } else {
                let ended = self.fill(&mut mix);
                if paused != was_paused {
                    ramp(&mut mix, paused);
                }
                ended
            };
            was_paused = paused;
            if let Some((total, left)) = fade.as_mut() {
                for frame in mix.as_chunks_mut::<2>().0 {
                    let gain = ratio(*left, *total);
                    for sample in frame {
                        *sample *= gain;
                    }
                    *left = left.saturating_sub(1);
                }
            }
            self.levels.heard(
                mix.iter()
                    .fold(0.0, |loudest, sample| loudest.max(sample.abs())),
            );
            if let Some(bus) = &self.bus {
                bus.send(&mix);
            }
            out.send(&mix);
            written += CHUNK as u64;
            self.report();
            if ended || fade.is_some_and(|(_, left)| left == 0) {
                break fade.is_none();
            }
            let due = clock + Duration::from_millis(written * 1000 / u64::from(SOUND_RATE));
            if let Some(wait) = due.checked_duration_since(Instant::now() + AHEAD) {
                std::thread::sleep(wait);
            }
        };
        if music {
            self.levels.music.store(false, Ordering::Release);
        }
        out.finish(ran_out);
    }

    /// Whether the current track is within `lead` frames of starting to dissolve into the next.
    fn due(&self, lead: u64) -> bool {
        self.current
            .length
            .is_some_and(|length| self.current.played + self.crossfade + lead >= length)
    }

    /// The track after the current one: the one decoding ahead, else one started now.
    fn after_current(&mut self) -> Option<Voice> {
        self.queued
            .take()
            .filter(|next| self.place(next.index).is_some())
            .or_else(|| self.start_after(self.current.index))
    }

    /// Mixes the next chunk into `mix`. Whether the music has run out.
    fn fill(&mut self, mix: &mut [f32; SAMPLES]) -> bool {
        let level = self.level(self.current.index);
        let next_level = self
            .next
            .as_ref()
            .map_or(1.0, |next| self.level(next.index));
        let Some(next) = self.next.as_mut() else {
            if !self.current.add(mix, level, |_| 1.0) {
                return false;
            }
            return match self.after_current() {
                Some(next) => {
                    self.current = next;
                    false
                }
                None => true,
            };
        };
        let length = self.crossfade.max(1);
        let begun = next.played;
        let progress = |frame: usize| ratio(begun + frame as u64, length).min(1.0);
        next.add(mix, next_level, |frame| {
            narrow((f64::from(progress(frame)) * FRAC_PI_2).sin())
        });
        let current_ended = self.current.add(mix, level, |frame| {
            narrow((f64::from(progress(frame)) * FRAC_PI_2).cos())
        });
        if (current_ended || next.played >= length)
            && let Some(next) = self.next.take()
        {
            self.current = next;
        }
        false
    }

    /// What the `index`th track is multiplied by for its volume.
    fn level(&self, index: usize) -> f32 {
        self.tracks.get(index).map_or(1.0, |track| {
            if track.hushed(&self.levels) {
                0.0
            } else {
                self.levels.gain(&track.media)
            }
        })
    }

    /// Which track plays at `at`, counting on past the list's end, or None for none. A video's list
    /// is what was left of the pass it started in and then the whole pass, which comes round for as
    /// long as the video loops.
    fn place(&self, at: usize) -> Option<usize> {
        let count = self.tracks.len();
        match &self.tracks.last()?.hush {
            Some(looping) => (self.repeat && looping.on.load(Ordering::Acquire))
                .then(|| at.min(count.saturating_sub(1))),
            None => (at < count || self.repeat).then(|| at % count),
        }
    }

    /// Starts the first track after `index` that opens, or None at the list's end.
    fn start_after(&self, index: usize) -> Option<Voice> {
        for step in 1..=self.tracks.len() {
            let at = self.place(index + step)?;
            let track = self.tracks.get(at)?;
            match Voice::start(&self.tools, track, at) {
                Ok(voice) => return Some(voice),
                Err(error) => tracing::warn!(media = %track.media, "skipped a track: {error:#}"),
            }
        }
        None
    }

    fn report(&self) {
        let Some(track) = self.tracks.get(self.current.index) else {
            return;
        };
        let mut status = lock(&self.status);
        status.playing = Some(AudioTrack {
            media: track.media.clone(),
            index: u32::try_from(self.current.index).unwrap_or(u32::MAX),
            position_ms: self.current.played * 1000 / u64::from(SOUND_RATE),
        });
    }
}

/// One track being decoded, its chunks read ahead on a thread of their own.
struct Voice {
    index: usize,
    decoder: Child,
    chunks: Receiver<[f32; SAMPLES]>,
    /// The first chunk, held until mixed, so play can wait for it before cutting what was playing.
    primed: Option<[f32; SAMPLES]>,
    played: u64,
    length: Option<u64>,
    /// A video's soundtrack, which keeps to the picture's clock for exactly its length: silent where
    /// its decoder is late or the file's sound is shorter.
    keeps_time: bool,
    /// Chunks the clock passed before the decoder made them, dropped as they come.
    late: usize,
    ended: bool,
    /// The level its last chunk ended at.
    level: Option<f32>,
}

impl Voice {
    fn start(tools: &Tools, track: &Track, index: usize) -> Result<Self> {
        let (sender, chunks) = mpsc::sync_channel(WAITING);
        let mut voice = Self {
            index,
            decoder: if track.video {
                tools.soundtrack(&track.source, track.from, track.until)?
            } else {
                tools.sound(&track.source, track.from)?
            },
            chunks,
            primed: None,
            played: 0,
            length: track.length.map(frames),
            keeps_time: track.video && track.length.is_some(),
            late: 0,
            ended: false,
            level: None,
        };
        let stdout = voice
            .decoder
            .stdout
            .take()
            .context("FFmpeg has no output to read")?;
        std::thread::Builder::new()
            .name("audio-decode".into())
            .spawn(move || read_chunks(stdout, &sender))
            .context("starting a track's reader")?;
        Ok(voice)
    }

    /// Waits until the first chunk is decoded, so the mixer never starts in silence.
    fn wait_ready(&mut self) -> Result<()> {
        if self.primed.is_some() || self.ended {
            return Ok(());
        }
        match self.chunks.recv_timeout(READY) {
            Ok(chunk) => {
                self.primed = Some(chunk);
                Ok(())
            }
            Err(mpsc::RecvTimeoutError::Timeout) => {
                bail!("the track's decoder never started")
            }
            Err(mpsc::RecvTimeoutError::Disconnected) => {
                self.ended = true;
                bail!("the track's decoder ended before any sound")
            }
        }
    }

    /// Waits until `heard`, when the chunk mixed now reaches the room, for a chunk the decoder hasn't
    /// made yet. The mix runs ahead of the clock, so a decoder slow to start or held up on a busy Mac
    /// would otherwise leave gaps of silence in sound that comes in time.
    fn wait_chunk(&mut self, heard: Instant) {
        if self.primed.is_some() || self.ended {
            return;
        }
        match self.chunk(heard) {
            Ok(chunk) => self.primed = Some(chunk),
            Err(mpsc::RecvTimeoutError::Timeout) => {}
            Err(mpsc::RecvTimeoutError::Disconnected) => self.ended = !self.keeps_time,
        }
    }

    /// The decoder's next chunk still to be heard, waiting for it until `by`.
    fn chunk(&mut self, by: Instant) -> Result<[f32; SAMPLES], mpsc::RecvTimeoutError> {
        loop {
            let wait = by.saturating_duration_since(Instant::now());
            let chunk = self.chunks.recv_timeout(wait)?;
            let Some(late) = self.late.checked_sub(1) else {
                return Ok(chunk);
            };
            self.late = late;
        }
    }

    /// Adds the next chunk into `mix` at `level`, each frame scaled by `gain`; nothing while the
    /// decoder is still starting. Whether the track has ended.
    fn add(&mut self, mix: &mut [f32; SAMPLES], level: f32, gain: impl Fn(usize) -> f32) -> bool {
        self.ended |= self.keeps_time && self.length.is_some_and(|length| self.played >= length);
        if self.ended {
            return true;
        }
        let made = match self.primed.take() {
            Some(chunk) => Ok(chunk),
            None => self.chunk(Instant::now()),
        };
        let chunk = match made {
            Ok(chunk) => chunk,
            Err(gone) if self.keeps_time => {
                self.late += usize::from(gone == mpsc::RecvTimeoutError::Timeout);
                self.played += CHUNK as u64;
                return false;
            }
            Err(mpsc::RecvTimeoutError::Timeout) => return false,
            Err(mpsc::RecvTimeoutError::Disconnected) => {
                self.ended = true;
                return true;
            }
        };
        // A new level is reached across the chunk, as a jump would click.
        let from = self.level.unwrap_or(level);
        self.level = Some(level);
        let frames = mix
            .as_chunks_mut::<2>()
            .0
            .iter_mut()
            .zip(chunk.as_chunks::<2>().0);
        for (frame, (out, sound)) in frames.enumerate() {
            let gain = gain(frame) * (from + (level - from) * ratio(frame as u64, CHUNK as u64));
            for (out, sound) in out.iter_mut().zip(sound) {
                *out += sound * gain;
            }
        }
        self.played += CHUNK as u64;
        false
    }
}

impl Drop for Voice {
    fn drop(&mut self) {
        let _ = self.decoder.kill();
        let _ = self.decoder.wait();
    }
}

fn read_chunks(mut stdout: ChildStdout, chunks: &SyncSender<[f32; SAMPLES]>) {
    let mut bytes = [0_u8; SAMPLES * 4];
    loop {
        let mut filled = 0;
        while filled < bytes.len() {
            match stdout.read(bytes.get_mut(filled..).unwrap_or_default()) {
                Ok(0) => break,
                Ok(read) => filled += read,
                Err(error) if error.kind() == ErrorKind::Interrupted => {}
                Err(_) => return,
            }
        }
        if filled == 0 {
            return;
        }
        if let Some(rest) = bytes.get_mut(filled..) {
            rest.fill(0);
        }
        let mut chunk = [0.0_f32; SAMPLES];
        for (sample, le) in chunk.iter_mut().zip(bytes.as_chunks::<4>().0) {
            *sample = f32::from_le_bytes(*le);
        }
        if chunks.send(chunk).is_err() || filled < bytes.len() {
            return;
        }
    }
}

/// The FFmpeg playing the sound, shared so the mixer can end one that stalls.
#[derive(Default)]
struct Speaker {
    child: Mutex<Option<Child>>,
    /// Chunks it has taken since it was opened.
    taken: AtomicUsize,
}

impl Speaker {
    fn started(&self) -> bool {
        self.taken.load(Ordering::Acquire) >= STARTED
    }

    fn end(&self) {
        if let Some(child) = lock(&self.child).as_mut() {
            let _ = child.kill();
        }
    }
}

/// The sound output, written on a thread of its own, so one that stalls or goes holds up neither
/// the mixer nor the sound going out with the picture.
struct Output {
    chunks: SyncSender<[f32; SAMPLES]>,
    speaker: Arc<Speaker>,
    /// Closes once the output has taken every chunk.
    taken: Receiver<()>,
    full: Option<Instant>,
    levels: Arc<Levels>,
    video: bool,
    /// Held while an output is slow to start.
    waiting: Option<Lost>,
}

impl Output {
    fn open(tools: &Tools, to: &Destination) -> Result<Self> {
        let speaker = Arc::new(Speaker::default());
        let video = to.outlet.as_ref().is_some_and(|outlet| outlet.video);
        let mut writer = Writer {
            tools: tools.clone(),
            outlet: to.outlet.clone(),
            video,
            chosen: None,
            speaker: Arc::clone(&speaker),
            sink: None,
            tried: Instant::now(),
            lost: None,
            levels: Arc::clone(&to.levels),
        };
        if let Err(error) = writer.open() {
            if !video {
                return Err(error);
            }
            writer.lose(&error);
        }
        let (chunks, mixed) = mpsc::sync_channel(QUEUE);
        let (taking, taken) = mpsc::channel();
        std::thread::Builder::new()
            .name("audio-out".into())
            .spawn(move || {
                writer.run(&mixed);
                drop(taking);
                writer.close();
            })
            .context("starting the sound output")?;
        Ok(Self {
            chunks,
            speaker,
            taken,
            full: None,
            levels: Arc::clone(&to.levels),
            video,
            waiting: None,
        })
    }

    /// Queues a chunk, or drops it while the output isn't keeping up. Ending a stalled FFmpeg fails
    /// the write it blocks, and the output is opened again.
    fn send(&mut self, mix: &[f32; SAMPLES]) {
        if self.chunks.try_send(*mix).is_ok() {
            self.full = None;
            self.waiting = None;
            return;
        }
        let full = self.full.get_or_insert_with(Instant::now).elapsed();
        if full > OPENING || full > RETRY && self.speaker.started() {
            self.full = None;
            self.speaker.end();
        } else if full > RETRY && self.waiting.is_none() {
            self.waiting = Some(Lost::new(&self.levels, self.video));
        }
    }

    /// Ends the sound: at once after a stop, but sound that `ran_out` before its output started
    /// still plays when it does.
    fn finish(self, ran_out: bool) {
        let Self {
            chunks,
            speaker,
            taken,
            ..
        } = self;
        drop(chunks);
        let late = ran_out && !speaker.started();
        let end = move |within| {
            if taken.recv_timeout(within) == Err(mpsc::RecvTimeoutError::Timeout) {
                speaker.end();
            }
        };
        if late {
            let _ = std::thread::Builder::new()
                .name("audio-late".into())
                .spawn(move || end(OPENING));
        } else {
            end(TAKEN);
        }
    }
}

/// Counts a mix the room can't hear until it's dropped.
struct Lost {
    levels: Arc<Levels>,
    video: bool,
}

impl Lost {
    fn new(levels: &Arc<Levels>, video: bool) -> Self {
        levels.losses(video).fetch_add(1, Ordering::AcqRel);
        Self {
            levels: Arc::clone(levels),
            video,
        }
    }
}

impl Drop for Lost {
    fn drop(&mut self) {
        self.levels
            .losses(self.video)
            .fetch_sub(1, Ordering::AcqRel);
    }
}

struct Writer {
    tools: Tools,
    outlet: Option<Outlet>,
    video: bool,
    /// The output chosen when it last opened one, to follow a new choice while it plays.
    chosen: Option<KeptOutput>,
    speaker: Arc<Speaker>,
    sink: Option<Sink>,
    tried: Instant,
    lost: Option<Lost>,
    levels: Arc<Levels>,
}

impl Writer {
    fn run(&mut self, mixed: &Receiver<[f32; SAMPLES]>) {
        while let Ok(mut chunk) = mixed.recv() {
            let moved = self.outlet.as_ref().and_then(Outlet::chosen) != self.chosen;
            if moved || self.sink.is_none() && self.tried.elapsed() >= RETRY {
                if let Some(sink) = &mut self.sink {
                    ramp(&mut chunk, true);
                    let _ = sink.write(&chunk);
                }
                self.close();
                // What was mixed meanwhile is dropped, as sound that starts late stays late.
                while mixed.try_recv().is_ok() {}
                if mixed.try_recv() == Err(TryRecvError::Disconnected) {
                    return;
                }
                if let Err(error) = self.open() {
                    self.lose(&error);
                }
                chunk = mixed.try_iter().last().unwrap_or(chunk);
                ramp(&mut chunk, false);
            }
            let Some(sink) = &mut self.sink else { continue };
            if let Err(error) = sink.write(&chunk) {
                self.close();
                self.lose(&error);
                continue;
            }
            self.speaker.taken.fetch_add(1, Ordering::AcqRel);
            if self.lost.is_some() && self.speaker.started() {
                self.lost = None;
                tracing::info!("the sound output is back");
            }
        }
    }

    fn open(&mut self) -> Result<()> {
        self.tried = Instant::now();
        self.speaker.taken.store(0, Ordering::Release);
        self.chosen = self.outlet.as_ref().and_then(Outlet::chosen);
        let (index, pair) = route(&self.tools, self.chosen.as_ref())?
            .map_or((None, 1), |route| (Some(route.index), route.pair));
        let to: Box<dyn Write + Send> = match std::env::var_os(SINK_ENV).map(PathBuf::from) {
            Some(path) if !path.is_absolute() => {
                bail!("{SINK_ENV} is {}, not a full path", path.display());
            }
            Some(path) if !path.is_dir() => Box::new(
                File::options()
                    .create(true)
                    .append(true)
                    .open(&path)
                    .with_context(|| format!("opening {}", path.display()))?,
            ),
            // A loop's folder holds a program run as FFmpeg's sound output is, to hang or end.
            folder => {
                let stand_in = folder.map(|folder| folder.join("speaker"));
                let mut child = self.tools.speaker(stand_in.as_deref(), index, pair + 1)?;
                let stdin = child.stdin.take();
                *lock(&self.speaker.child) = Some(child);
                Box::new(stdin.context("FFmpeg's sound output has no input")?)
            }
        };
        self.sink = Some(Sink {
            to,
            before: usize::from(pair.saturating_sub(1)),
            frames: Vec::new(),
        });
        Ok(())
    }

    fn lose(&mut self, error: &anyhow::Error) {
        if self.lost.is_none() {
            let what = if self.video { "the video" } else { "the music" };
            tracing::warn!("{what} plays without its sound until its output is back: {error:#}");
            self.lost = Some(Lost::new(&self.levels, self.video));
        }
    }

    /// Lets the output play what it holds and end, even one still starting, without waiting for it.
    fn close(&mut self) {
        self.sink = None;
        if let Some(mut child) = lock(&self.speaker.child).take() {
            let _ = std::thread::Builder::new()
                .name("audio-end".into())
                .spawn(move || crate::ffmpeg::wait(&mut child, OPENING));
        }
    }
}

/// Where the mix is written, with the silent channels before its pair.
struct Sink {
    to: Box<dyn Write + Send>,
    before: usize,
    frames: Vec<u8>,
}

impl Sink {
    fn write(&mut self, mix: &[f32; SAMPLES]) -> Result<()> {
        self.frames.clear();
        for frame in mix.as_chunks::<2>().0 {
            self.frames.resize(self.frames.len() + self.before * 4, 0);
            for sample in frame {
                self.frames.extend_from_slice(&sample.to_le_bytes());
            }
        }
        self.to
            .write_all(&self.frames)
            .context("writing to the sound output")
    }
}

/// Fades a chunk out, or in, over its length.
fn ramp(mix: &mut [f32; SAMPLES], out: bool) {
    for (at, frame) in mix.as_chunks_mut::<2>().0.iter_mut().enumerate() {
        let gain = ratio(at as u64, CHUNK as u64);
        for sample in frame {
            *sample *= if out { 1.0 - gain } else { gain };
        }
    }
}

fn frames(length: Duration) -> u64 {
    u64::try_from(length.as_millis() * u128::from(SOUND_RATE) / 1000).unwrap_or(u64::MAX)
}

#[allow(clippy::cast_precision_loss)]
fn ratio(part: u64, whole: u64) -> f32 {
    narrow(part as f64 / whole.max(1) as f64)
}

#[allow(clippy::cast_possible_truncation)]
fn narrow(gain: f64) -> f32 {
    gain as f32
}

#[allow(clippy::cast_possible_truncation)]
fn whole_db(db: f32) -> i8 {
    db.round() as i8
}

fn lock<T>(mutex: &Mutex<T>) -> std::sync::MutexGuard<'_, T> {
    mutex.lock().unwrap_or_else(PoisonError::into_inner)
}
