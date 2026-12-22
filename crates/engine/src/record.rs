//! Recording a screen with the mixed sound ([`livepresenter_api::record`]). The renderer hands
//! over each new frame of the recorded screen and the mix its sound; a paced thread gives FFmpeg
//! the newest frame 30 times a second and the sound due by then, so picture and sound stay
//! together however rarely the screen changes and however quiet the room is. A recording to a
//! file is kept in the engine's home while it goes, so an engine that crashes mid-service records
//! on in a new file as it starts again, and names the one the crash ended.

use std::io::{ErrorKind, Read as _, Seek as _, SeekFrom, Write as _};
use std::os::unix::fs::{DirBuilderExt as _, MetadataExt as _};
use std::os::unix::net::UnixListener;
use std::path::{Path, PathBuf};
use std::process::Child;
use std::sync::mpsc::{Receiver, SyncSender, TrySendError, sync_channel};
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError};
use std::thread::JoinHandle;
use std::time::{Duration, Instant};

use livepresenter_api::record::{RecordFeed, RecordFormat, RecordStart, RecordStatus, Recording};
use rustix::fs::Access;

use crate::ffmpeg::{Encode, SOUND_RATE, Tools, record_encoder};
use crate::settings::Store;

const RATE: u64 = 30;
/// The sound sent lags the picture by this much, so the mix's next batch has usually arrived
/// and a late one doesn't leave a gap.
const SOUND_LAG: Duration = Duration::from_millis(80);
/// Sound held past what is due, a second of stereo, beyond which the oldest is dropped.
const SOUND_HELD: usize = SOUND_RATE as usize * 2;
/// How long FFmpeg has to connect for the sound, and to finish the file once stopped.
const CONNECT_WAIT: Duration = Duration::from_secs(10);
const FINISH_WAIT: Duration = Duration::from_secs(20);
/// Ticks of sound waiting for FFmpeg to take them: ten seconds.
const SOUND_QUEUE: usize = 300;
/// Frames waiting for FFmpeg to take them: half a second. The picture and the sound each have a
/// thread of their own, as FFmpeg stops reading one until the other catches up; a tick that
/// waited on either would starve the other and stall both.
const PICTURE_QUEUE: usize = 15;
const LOG_TAIL: u64 = 400;
/// The free space a recording leaves on its disk, for the engine's own files and the rest of the
/// Mac.
const DISK_SPARE: u64 = 500_000_000;
/// How often a recording looks at that, and has the disk hold what is written so far.
const DISK_EVERY: Duration = Duration::from_secs(2);
/// How often in a row an encoder may fail before its recording or stream ends, and how long one
/// must run to break the row.
const FAILURES: u64 = 3;
const STEADY: Duration = Duration::from_secs(60);
const DISK_FULL: &str = "the disk is almost full";
pub(crate) const CUT_OFF: &str = "LivePresenter stopped unexpectedly";

/// How long after a crash what was on the screens and the recording still go on; after longer, what
/// they were for is over.
pub(crate) const OVER_SECS: i64 = 60 * 60;

/// The space each format takes in a second, about.
const fn usual_rate(format: RecordFormat) -> u64 {
    match format {
        RecordFormat::H264 => 830_000,
        RecordFormat::Hevc => 420_000,
        RecordFormat::Prores => 22_000_000,
    }
}

#[derive(Debug, thiserror::Error)]
pub enum Refusal {
    #[error("a recording is already going")]
    Recording,
    #[error("nothing is recording")]
    NotRecording,
    #[error("{0}")]
    BadFolder(String),
    #[error("{0}")]
    Failed(String),
}

/// Starts an FFmpeg, given the sound's socket, its log and the recording's file, if it has one.
pub(crate) type Spawn =
    Box<dyn Fn(&Path, std::fs::File, Option<&Path>) -> anyhow::Result<Child> + Send>;
/// An FFmpeg started, the socket it takes the sound from, and the folder that is in.
type Encoder = (Child, UnixListener, PathBuf);

/// Records one screen at a time.
#[derive(Debug, Clone)]
pub struct Recorder {
    inner: Arc<Inner>,
}

#[derive(Debug)]
struct Inner {
    state: Mutex<State>,
    ended: Condvar,
    movies: PathBuf,
    /// The folder recordings go in instead, if one was chosen.
    chosen: Store<Option<Chosen>>,
    /// Where the recording going to a file is kept while it goes.
    kept: PathBuf,
    /// Held by the one status that is asking the drives.
    asking: Arc<tokio::sync::Mutex<()>>,
}

/// A folder chosen for recordings and where its drive was mounted then. A folder left at that path
/// while the drive is away is on another drive, which a recording there would fill instead.
#[derive(Debug, Clone, serde::Serialize, serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct Chosen {
    folder: PathBuf,
    drive: PathBuf,
}

impl Chosen {
    fn check(&self) -> Result<(), String> {
        let nearest = nearest_folder(&self.folder);
        if nearest.and_then(drive_of).as_ref() != Some(&self.drive) {
            let drive = self.drive.file_name().unwrap_or(self.drive.as_os_str());
            return Err(format!("the drive {} isn't connected", drive.display()));
        }
        nearest
            .map_or(Ok(()), |folder| {
                rustix::fs::access(folder, Access::WRITE_OK)
            })
            .map_err(|error| self.unwritable(&error.into()))
    }

    /// Checks by writing a file there too, which has macOS ask now whether the app may.
    fn try_out(&self) -> Result<(), String> {
        self.check()?;
        let probe = self
            .folder
            .join(format!(".livepresenter-{}", std::process::id()));
        std::fs::create_dir_all(&self.folder)
            .and_then(|()| std::fs::write(&probe, b"LivePresenter"))
            .and_then(|()| std::fs::remove_file(&probe))
            .map_err(|error| self.unwritable(&error))
    }

    fn unwritable(&self, error: &std::io::Error) -> String {
        format!("{} can't be written to: {error}", self.folder.display())
    }
}

/// The recording to a file that was going, as kept.
#[derive(Debug, serde::Serialize, serde::Deserialize)]
#[serde(deny_unknown_fields)]
struct Going {
    feed: RecordFeed,
    format: RecordFormat,
    file: PathBuf,
}

#[derive(Debug, Default)]
struct State {
    job: Option<Job>,
    drives: Drives,
    last_file: Option<PathBuf>,
    problem: Option<String>,
}

/// What the drives recordings go to said when a status last asked them.
#[derive(Debug, Default)]
struct Drives {
    folder_problem: Option<String>,
    free: Option<u64>,
    /// The movie then being written, its size and the space left beside it.
    movie: Option<(PathBuf, u64, Option<u64>)>,
}

#[derive(Debug)]
struct Job {
    feed: RecordFeed,
    format: RecordFormat,
    /// FFmpeg's `-c:v` name for this recording.
    encoder: String,
    /// The movie file; none for a stream.
    file: Option<PathBuf>,
    size: (u32, u32),
    started: Instant,
    /// The newest frame of the recorded screen at the recording's size.
    frame: Option<Arc<Vec<u8>>>,
    /// Mixed sound not yet sent, interleaved stereo.
    sound: Vec<f32>,
    held: u64,
    stop: bool,
}

impl Recorder {
    /// Recordings go in the folder chosen, else in the user's Movies folder, or in the engine's
    /// home when there's no `HOME`; the folder is made when the first starts.
    ///
    /// # Errors
    /// The file that keeps the folder chosen can't be read.
    pub fn open(engine_home: &Path) -> anyhow::Result<Self> {
        let movies = std::env::var_os("HOME")
            .filter(|home| Path::new(home).is_absolute())
            .map_or_else(
                || engine_home.join("Recordings"),
                |home| {
                    PathBuf::from(home)
                        .join("Movies")
                        .join(livepresenter_api::PRODUCT_NAME)
                },
            );
        let inner = Inner {
            state: Mutex::default(),
            ended: Condvar::new(),
            movies,
            chosen: Store::open(engine_home.join(livepresenter_api::home::RECORD_FOLDER_FILE))?,
            kept: engine_home.join(livepresenter_api::home::RECORDING_FILE),
            asking: Arc::default(),
        };
        Ok(Self {
            inner: Arc::new(inner),
        })
    }

    /// Has recordings go in `folder` from the next file on, or in the Movies folder for none.
    ///
    /// # Errors
    /// The folder isn't there, can't be written to, or couldn't be kept.
    pub fn choose_folder(&self, folder: Option<PathBuf>) -> Result<RecordStatus, Refusal> {
        let chosen = folder
            .map(|folder| {
                let drive = Some(&folder)
                    .filter(|folder| folder.is_absolute() && folder.is_dir())
                    .and_then(|folder| drive_of(folder))
                    .ok_or_else(|| format!("{} isn't a folder on this Mac", folder.display()))?;
                let chosen = Chosen { folder, drive };
                chosen.try_out().map(|()| chosen)
            })
            .transpose()
            .map_err(Refusal::BadFolder)?;
        self.inner
            .chosen
            .set(chosen)
            .map_err(|error| Refusal::Failed(format!("the folder couldn't be kept: {error:#}")))?;
        Ok(self.status())
    }

    /// How the recording is going, asking the drives, which can take a while to answer.
    pub fn status(&self) -> RecordStatus {
        let drives = self.inner.ask_drives();
        self.inner.lock().drives = drives;
        self.last_status()
    }

    /// The same, from a drive that may not answer in time: past `within`, what it last said. One
    /// thread at most waits on it, and not one of Tokio's, which an engine quitting waits for.
    pub async fn status_within(&self, within: Duration) -> RecordStatus {
        let asked = async {
            let turn = Arc::clone(&self.inner.asking).lock_owned().await;
            let (tell, told) = tokio::sync::oneshot::channel();
            let recorder = self.clone();
            std::thread::Builder::new()
                .name("record-status".into())
                .spawn(move || {
                    let _ = tell.send(recorder.status());
                    drop(turn);
                })
                .ok()?;
            told.await.ok()
        };
        if let Ok(Some(status)) = tokio::time::timeout(within, asked).await {
            return status;
        }
        let mut status = self.last_status();
        if status.recording.is_some() && status.problem.is_none() {
            status.problem = Some("the drive being recorded to isn't answering".to_owned());
        }
        status
    }

    fn last_status(&self) -> RecordStatus {
        let chosen = self.inner.chosen.get().map(|chosen| chosen.folder);
        let state = self.inner.lock();
        let drives = &state.drives;
        let folder_problem = chosen.as_ref().and(drives.folder_problem.clone());
        let folder = chosen
            .as_ref()
            .filter(|_| folder_problem.is_none())
            .unwrap_or(&self.inner.movies);
        RecordStatus {
            recording: state.job.as_ref().and_then(|job| {
                let file = job.file.as_ref()?;
                let seconds = job.started.elapsed().as_secs();
                let (bytes, left) = drives
                    .movie
                    .as_ref()
                    .filter(|(movie, ..)| movie == file)
                    .map_or((0, None), |(_, bytes, left)| (*bytes, *left));
                let rate = usual_rate(job.format).max(bytes / seconds.max(10));
                Some(Recording {
                    feed: job.feed,
                    format: job.format,
                    encoder: job.encoder.clone(),
                    file: file.display().to_string(),
                    seconds,
                    bytes,
                    frames_held: job.held,
                    seconds_left: left.map(|left| left.saturating_sub(DISK_SPARE) / rate),
                })
            }),
            folder: folder.display().to_string(),
            chosen_folder: chosen.as_ref().map(|folder| folder.display().to_string()),
            folder_problem,
            disk_free_bytes: drives.free,
            last_file: state
                .last_file
                .as_ref()
                .map(|file| file.display().to_string()),
            problem: state.problem.clone(),
        }
    }

    /// The screen the renderer draws a frame of on each change and the frame's size, while one is
    /// recording.
    pub fn wanted(&self) -> Option<(RecordFeed, (u32, u32))> {
        self.inner
            .lock()
            .job
            .as_ref()
            .filter(|job| !job.stop)
            .map(|job| (job.feed, job.size))
    }

    /// The feed going and how long it has gone, and why the last one stopped on its own.
    pub(crate) fn going(&self) -> (Option<(RecordFeed, Duration)>, Option<String>) {
        let state = self.inner.lock();
        let job = state.job.as_ref().filter(|job| !job.stop);
        let going = job.map(|job| (job.feed, job.started.elapsed()));
        (going, state.problem.clone())
    }

    /// Takes a new frame of `feed`, BGRA at `size`; one of another size is left out.
    pub fn send(&self, feed: RecordFeed, bgra: &Arc<Vec<u8>>, size: (u32, u32)) {
        let mut state = self.inner.lock();
        if let Some(job) = state
            .job
            .as_mut()
            .filter(|job| job.feed == feed && job.size == size)
        {
            job.frame = Some(Arc::clone(bgra));
        }
    }

    /// Takes the mixed sound, interleaved stereo at [`SOUND_RATE`].
    pub fn send_sound(&self, stereo: &[f32]) {
        let mut state = self.inner.lock();
        if let Some(job) = state.job.as_mut() {
            job.sound.extend_from_slice(stereo);
            let over = job.sound.len().saturating_sub(SOUND_HELD);
            job.sound.drain(..over);
        }
    }

    /// Starts recording a `size` frame, the size the renderer draws the screen at.
    ///
    /// # Errors
    /// One is already going, or the folder, the file or FFmpeg couldn't be made or started.
    pub fn start(
        &self,
        tools: &Tools,
        start: RecordStart,
        size: (u32, u32),
    ) -> Result<RecordStatus, Refusal> {
        if self.inner.lock().job.is_some() {
            return Err(Refusal::Recording);
        }
        let format = start.format.unwrap_or_default();
        let feed = start.feed.unwrap_or_default();
        let encoder = record_encoder(format, tools.h264_encoder(), tools.hevc_encoder());
        let (file, elsewhere) = self.inner.next_file().map_err(Refusal::Failed)?;
        if disk_full(&file) {
            return Err(Refusal::Failed(DISK_FULL.to_owned()));
        }
        let tools = tools.clone();
        let spawn: Spawn = Box::new(move |sound, log, file| {
            let file = file.unwrap_or(Path::new(""));
            tools.recorder(size, sound, Encode::File(format, file), log)
        });
        let first = Some(file.clone());
        self.begin(feed, format, encoder.clone(), first, size, spawn)?;
        tracing::info!(file = %file.display(), ?feed, ?format, encoder = %encoder, "recording");
        let mut state = self.inner.lock();
        self.inner.keep(&state);
        if state.job.is_some() && elsewhere.is_some() {
            state.problem = elsewhere;
        }
        drop(state);
        Ok(self.status())
    }

    /// Has the status name `why` the last one stopped, unless another is going by now.
    pub(crate) fn cut_off(&self, why: String) {
        let mut state = self.inner.lock();
        if state.job.is_none() {
            state.problem = Some(why);
        }
    }

    /// Records on in a new file when a recording was going as the engine last stopped without
    /// meaning to, as in a crash, naming the file the crash ended as the last one. Says whether
    /// one started.
    pub fn resume(&self, tools: Option<&Tools>, size: (u32, u32)) -> bool {
        let kept = match std::fs::read(&self.inner.kept) {
            Err(error) if error.kind() == ErrorKind::NotFound => return false,
            kept => kept.ok(),
        };
        let Some(going) = kept.and_then(|kept| serde_json::from_slice::<Going>(&kept).ok()) else {
            tracing::warn!("the recording that was going can't be read; it isn't started again");
            self.inner.forget();
            self.cut_off(CUT_OFF.to_owned());
            return false;
        };
        self.inner.lock().last_file = Some(going.file.clone());
        let written = std::fs::metadata(&going.file).and_then(|file| file.modified());
        if written.is_ok_and(|at| {
            at.elapsed()
                .is_ok_and(|since| since.as_secs() > OVER_SECS.unsigned_abs())
        }) {
            tracing::warn!(file = %going.file.display(), "the recording that was going ended too long ago to record on");
            self.inner.forget();
            self.cut_off(CUT_OFF.to_owned());
            return false;
        }
        let Some(tools) = tools else {
            tracing::warn!(file = %going.file.display(), "the engine stopped mid-recording and has no FFmpeg to record on with");
            self.inner.forget();
            self.cut_off(format!("{CUT_OFF} and has no FFmpeg to record on with"));
            return false;
        };
        let start = RecordStart {
            feed: Some(going.feed),
            format: Some(going.format),
        };
        match self.start(tools, start, size) {
            Ok(_) => {
                tracing::warn!(ended = %going.file.display(), "the engine stopped mid-recording; recording on in a new file");
                true
            }
            Err(refusal) => {
                tracing::warn!(%refusal, ended = %going.file.display(), "the engine stopped mid-recording and couldn't record on");
                self.inner.forget();
                let mut state = self.inner.lock();
                state.last_file = Some(going.file);
                state.problem = Some(refusal.to_string());
                false
            }
        }
    }

    /// Starts sending `feed` at `size` with the mix's sound to the FFmpeg `spawn` starts, given
    /// the sound's socket and FFmpeg's log. `encoder` is the `-c:v` name status reports.
    ///
    /// # Errors
    /// One is already going, or FFmpeg or its socket couldn't be started.
    pub(crate) fn begin(
        &self,
        feed: RecordFeed,
        format: RecordFormat,
        encoder: String,
        file: Option<PathBuf>,
        size: (u32, u32),
        spawn: Spawn,
    ) -> Result<(), Refusal> {
        let mut state = self.inner.lock();
        if state.job.is_some() {
            return Err(Refusal::Recording);
        }
        let first = launch(&spawn, file.as_deref()).map_err(Refusal::Failed)?;
        state.job = Some(Job {
            feed,
            format,
            encoder,
            file,
            size,
            started: Instant::now(),
            frame: None,
            sound: Vec::new(),
            held: 0,
            stop: false,
        });
        state.problem = None;
        let inner = Arc::clone(&self.inner);
        let spawned = std::thread::Builder::new()
            .name("record".into())
            .spawn(move || pace(&inner, first, &spawn));
        if let Err(error) = spawned {
            state.job = None;
            return Err(Refusal::Failed(format!("no thread to record on: {error}")));
        }
        Ok(())
    }

    /// Asks what is going to stop, without waiting for it.
    pub(crate) fn halt(&self) {
        if let Some(job) = &mut self.inner.lock().job {
            job.stop = true;
        }
    }

    /// Stops the recording and waits for its file to be finished.
    ///
    /// # Errors
    /// Nothing is recording.
    pub fn stop(&self) -> Result<(), Refusal> {
        let mut state = self.inner.lock();
        let Some(job) = state.job.as_mut() else {
            return Err(Refusal::NotRecording);
        };
        job.stop = true;
        let deadline = Instant::now() + FINISH_WAIT + CONNECT_WAIT;
        while state.job.is_some() {
            let left = deadline.saturating_duration_since(Instant::now());
            if left.is_zero() {
                break;
            }
            state = self
                .inner
                .ended
                .wait_timeout(state, left)
                .unwrap_or_else(PoisonError::into_inner)
                .0;
        }
        Ok(())
    }
}

impl Inner {
    fn lock(&self) -> MutexGuard<'_, State> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    /// Asks without the state locked, since the screens and the sound wait for that lock.
    fn ask_drives(&self) -> Drives {
        let chosen = self.chosen.get();
        let folder_problem = chosen.as_ref().and_then(|chosen| chosen.check().err());
        let folder = match &chosen {
            Some(chosen) if folder_problem.is_none() => &chosen.folder,
            _ => &self.movies,
        };
        let going = self.lock().job.as_ref().and_then(|job| job.file.clone());
        Drives {
            free: disk_free(folder),
            movie: going.map(|file| {
                let bytes = std::fs::metadata(&file).map_or(0, |meta| meta.len());
                let left = disk_free(&file);
                (file, bytes, left)
            }),
            folder_problem,
        }
    }

    /// Keeps the recording to a file that is going, under the lock so one that ended, and was
    /// forgotten, isn't kept after it.
    fn keep(&self, state: &State) {
        let Some(job) = &state.job else { return };
        let Some(file) = job.file.clone() else { return };
        let (feed, format) = (job.feed, job.format);
        let kept = serde_json::to_vec(&Going { feed, format, file })
            .map_err(anyhow::Error::from)
            .and_then(|bytes| crate::home::write_private(&self.kept, &bytes));
        if let Err(error) = kept {
            tracing::warn!(
                error = format!("{error:#}"),
                "couldn't keep the recording; a crash would end it"
            );
        }
    }

    /// The next recording's file, its folder made, and why that isn't the folder chosen.
    fn next_file(&self) -> Result<(PathBuf, Option<String>), String> {
        let mut elsewhere = None;
        if let Some(chosen) = self.chosen.get() {
            match chosen.try_out() {
                Ok(()) => return Ok((new_file(&chosen.folder), None)),
                Err(why) => {
                    elsewhere = Some(format!("{why}; recording to {}", self.movies.display()));
                }
            }
        }
        std::fs::create_dir_all(&self.movies)
            .map_err(|error| format!("{} couldn't be made: {error}", self.movies.display()))?;
        Ok((new_file(&self.movies), elsewhere))
    }

    /// Starts another encoder for what the last one failed at, `why`; a recording goes on in a
    /// new file.
    fn again(&self, spawn: &Spawn, why: &str) -> Result<Encoder, String> {
        let to_file = self
            .lock()
            .job
            .as_ref()
            .is_some_and(|job| job.file.is_some());
        let (file, elsewhere) = to_file.then(|| self.next_file()).transpose()?.unzip();
        let encoder = launch(spawn, file.as_deref())?;
        let mut state = self.lock();
        let Some(job) = &mut state.job else {
            return Ok(encoder);
        };
        // The sound that came in between has no picture to go with, and would play late.
        job.sound.clear();
        if to_file {
            let ended = std::mem::replace(&mut job.file, file);
            state.last_file = ended;
            let why = elsewhere.flatten().unwrap_or_else(|| why.to_owned());
            state.problem = Some(format!("{why}; recording on in a new file"));
            self.keep(&state);
        }
        Ok(encoder)
    }

    /// Forgets the recording kept as going, once it has ended in any way but a crash.
    fn forget(&self) {
        if let Err(error) = crate::home::remove_if_present(&self.kept) {
            tracing::warn!(
                error = format!("{error:#}"),
                "couldn't forget the recording that ended"
            );
        }
    }
}

/// `LivePresenter 2026-12-05 10-30-00.mov`, with a number after it if that is taken.
fn new_file(folder: &Path) -> PathBuf {
    let stamp = jiff::ZonedDateTime::now()
        .strftime("%Y-%m-%d %H-%M-%S")
        .to_string();
    let product = livepresenter_api::PRODUCT_NAME;
    let mut file = folder.join(format!("{product} {stamp}.mov"));
    let mut n = 2;
    while file.exists() {
        file = folder.join(format!("{product} {stamp} {n}.mov"));
        n += 1;
    }
    file
}

/// A folder only this user can reach, for the socket the sound passes through.
fn private_dir() -> std::io::Result<PathBuf> {
    let mut salt = [0u8; 4];
    getrandom::fill(&mut salt).map_err(|error| std::io::Error::other(error.to_string()))?;
    let salt = u32::from_le_bytes(salt);
    let dir = std::env::temp_dir().join(crate::leftovers::name("record", &format!("{salt:08x}")));
    std::fs::DirBuilder::new().mode(0o700).create(&dir)?;
    Ok(dir)
}

fn launch(spawn: &Spawn, file: Option<&Path>) -> Result<Encoder, String> {
    let socket_dir = private_dir()
        .map_err(|error| format!("no private folder for the sound to pass through: {error}"))?;
    let started = launch_in(&socket_dir, spawn, file);
    if started.is_err() {
        let _ = std::fs::remove_dir_all(&socket_dir);
    }
    started.map(|(child, listener)| (child, listener, socket_dir))
}

fn launch_in(
    socket_dir: &Path,
    spawn: &Spawn,
    file: Option<&Path>,
) -> Result<(Child, UnixListener), String> {
    let socket = socket_dir.join("sound");
    let listener = UnixListener::bind(&socket)
        .and_then(|listener| listener.set_nonblocking(true).map(|()| listener))
        .map_err(|error| format!("the sound socket couldn't be opened: {error}"))?;
    let log = std::fs::File::create(socket_dir.join("ffmpeg.log"))
        .map_err(|error| format!("FFmpeg's log couldn't be made: {error}"))?;
    let child = spawn(&socket, log, file).map_err(|error| format!("{error:#}"))?;
    Ok((child, listener))
}

/// Records with one encoder after another until the recording is stopped, its disk is full or
/// encoders keep failing.
fn pace(inner: &Inner, mut encoder: Encoder, spawn: &Spawn) {
    let mut failures = 0;
    let problem = loop {
        let began = Instant::now();
        let (problem, over) = encode(inner, encoder);
        if began.elapsed() >= STEADY {
            failures = 0;
        }
        failures += 1;
        let Some(why) = problem.as_ref().filter(|_| !over && failures <= FAILURES) else {
            break problem;
        };
        std::thread::sleep(Duration::from_secs(failures - 1));
        if inner.lock().job.as_ref().is_none_or(|job| job.stop) {
            break problem;
        }
        match inner.again(spawn, why) {
            Ok(next) => encoder = next,
            Err(error) => break Some(error),
        }
    };
    let mut state = inner.lock();
    if let Some(file) = state.job.take().and_then(|job| job.file) {
        tracing::info!(file = %file.display(), "recording finished");
        inner.forget();
        state.last_file = Some(file);
    }
    state.problem = problem;
    inner.ended.notify_all();
}

/// Gives FFmpeg a frame and its sound each tick until the recording stops or FFmpeg does, then
/// finishes the file. Says what went wrong, and whether that ends the recording.
fn encode(inner: &Inner, (mut child, listener, socket_dir): Encoder) -> (Option<String>, bool) {
    let (sound_tx, sound_rx) = sync_channel::<Vec<f32>>(SOUND_QUEUE);
    let (picture_tx, picture_rx) = sync_channel::<Arc<Vec<u8>>>(PICTURE_QUEUE);
    let sounder = std::thread::Builder::new()
        .name("record-sound".into())
        .spawn(move || send_sound(&listener, &sound_rx));
    let picturer = child.stdin.take().map(|stdin| {
        std::thread::Builder::new()
            .name("record-picture".into())
            .spawn(move || send_pictures(stdin, &picture_rx))
    });
    let problem = match (picturer.as_ref(), sounder.as_ref()) {
        (Some(Ok(_)), Ok(_)) => feed(inner, &picture_tx, &sound_tx),
        (None, _) => Some("FFmpeg took no frames".to_owned()),
        (Some(Err(error)), _) | (_, Err(error)) => {
            Some(format!("no thread to send the recording on: {error}"))
        }
    };
    drop(sound_tx);
    drop(picture_tx);
    if let Ok(sounder) = sounder {
        let _ = sounder.join();
    }
    if let Some(Ok(picturer)) = picturer {
        let _ = picturer.join();
    }
    let finished = finish(&mut child);
    let (file, stopped) = inner
        .lock()
        .job
        .as_ref()
        .map_or((None, false), |job| (job.file.clone(), job.stop));
    // A stream's server is let go of before its FFmpeg, whose complaint about that is no problem.
    let problem = problem
        .or(finished.err())
        .filter(|_| !stopped || file.is_some())
        .map(|mut why| {
            if file.as_deref().is_some_and(disk_full) {
                DISK_FULL.clone_into(&mut why);
            }
            let tail = log_tail(&socket_dir.join("ffmpeg.log"));
            tracing::warn!(%why, ffmpeg = %tail, "the recording stopped");
            why
        });
    let _ = std::fs::remove_dir_all(socket_dir);
    let over = stopped || problem.as_deref() == Some(DISK_FULL);
    (problem, over)
}

/// The ticks themselves; says why it stopped, if not asked to.
fn feed(
    inner: &Inner,
    picture_tx: &SyncSender<Arc<Vec<u8>>>,
    sound_tx: &SyncSender<Vec<f32>>,
) -> Option<String> {
    let started = Instant::now();
    let (size, file) = inner
        .lock()
        .job
        .as_ref()
        .map_or(((0, 0), None), |job| (job.size, job.file.clone()));
    let mut looked = started;
    let mut settling: Option<JoinHandle<()>> = None;
    let black = Arc::new(vec![0; size.0 as usize * size.1 as usize * 4]);
    let mut frames: u64 = 0;
    let mut due_frames: u64 = 0;
    let mut samples: u64 = 0;
    let mut pending: Vec<f32> = Vec::new();
    loop {
        // The next tick by the clock, not by the frames sent, so a full queue waits for it
        // rather than spinning.
        let next = started + tick(due_frames);
        if let Some(wait) = next.checked_duration_since(Instant::now()) {
            std::thread::sleep(wait);
        }
        let (stop, frame, sound) = {
            let mut state = inner.lock();
            let job = state.job.as_mut()?;
            (job.stop, job.frame.clone(), std::mem::take(&mut job.sound))
        };
        if stop {
            return None;
        }
        if let Some(file) = file.as_deref().filter(|_| looked.elapsed() >= DISK_EVERY) {
            looked = Instant::now();
            if disk_full(file) {
                return Some(DISK_FULL.to_owned());
            }
            if settling.as_ref().is_none_or(JoinHandle::is_finished) {
                let file = file.to_owned();
                settling = std::thread::Builder::new()
                    .name("record-settle".into())
                    .spawn(move || settle(&file))
                    .ok();
            }
        }
        pending.extend(sound);
        let elapsed = started.elapsed();
        // The sound goes only as far as the picture sent, never past it. FFmpeg reads whichever
        // input is behind, so sound sent ahead of a picture it is short of fills the queue, the
        // send waits, no picture is sent, and the recording stops for good while it says it goes.
        let due_samples = stereo_samples(tick(frames).saturating_sub(SOUND_LAG));
        let need = usize::try_from(due_samples.saturating_sub(samples)).unwrap_or(usize::MAX);
        let mut chunk: Vec<f32> = pending.drain(..need.min(pending.len())).collect();
        chunk.resize(need, 0.0);
        let over = pending.len().saturating_sub(SOUND_HELD);
        pending.drain(..over);
        samples += chunk.len() as u64;
        if !chunk.is_empty() && sound_tx.send(chunk).is_err() {
            return Some("FFmpeg stopped taking sound".to_owned());
        }
        let picture = frame.unwrap_or_else(|| Arc::clone(&black));
        due_frames = u64::try_from(elapsed.as_millis()).unwrap_or(u64::MAX) * RATE / 1000 + 1;
        let before = frames;
        while frames < due_frames {
            match picture_tx.try_send(Arc::clone(&picture)) {
                Ok(()) => frames += 1,
                Err(TrySendError::Full(_)) => break,
                Err(TrySendError::Disconnected(_)) => {
                    return Some("FFmpeg stopped taking frames".to_owned());
                }
            }
        }
        if let (Some(job), 2..) = (inner.lock().job.as_mut(), frames - before) {
            job.held += frames - before - 1;
        }
    }
}

/// Has the disk hold what is written of `file`. The Mac otherwise keeps it in memory a while, and
/// a power cut would lose that. A slow disk takes its time over it, so not on the paced thread.
fn settle(file: &Path) {
    if let Err(error) = std::fs::File::open(file).and_then(|file| file.sync_all()) {
        tracing::debug!(%error, "the disk couldn't be made to hold the recording so far");
    }
}

fn tick(frames: u64) -> Duration {
    Duration::from_micros(frames * 1_000_000 / RATE)
}

/// Interleaved stereo samples in `time`, always a whole number of pairs.
fn stereo_samples(time: Duration) -> u64 {
    let pairs = time.as_micros() * u128::from(SOUND_RATE) / 1_000_000;
    u64::try_from(pairs).unwrap_or(u64::MAX / 2) * 2
}

/// Sends FFmpeg each frame as it is queued.
fn send_pictures(mut stdin: std::process::ChildStdin, pictures: &Receiver<Arc<Vec<u8>>>) {
    for picture in pictures {
        if stdin.write_all(&picture).is_err() {
            return;
        }
    }
}

/// Waits for FFmpeg to connect for the sound, then sends it each batch as it comes.
fn send_sound(listener: &UnixListener, chunks: &Receiver<Vec<f32>>) {
    let deadline = Instant::now() + CONNECT_WAIT;
    let mut stream = loop {
        match listener.accept() {
            Ok((stream, _)) => break stream,
            Err(error) if error.kind() == ErrorKind::WouldBlock && Instant::now() < deadline => {
                std::thread::sleep(Duration::from_millis(20));
            }
            Err(error) => {
                tracing::warn!(%error, "FFmpeg never connected for the recording's sound");
                return;
            }
        }
    };
    if stream.set_nonblocking(false).is_err() {
        return;
    }
    for chunk in chunks {
        let bytes: Vec<u8> = chunk
            .iter()
            .flat_map(|sample| sample.to_le_bytes())
            .collect();
        if stream.write_all(&bytes).is_err() {
            return;
        }
    }
}

/// Lets FFmpeg finish the file once its inputs end, stopping it if it takes too long.
fn finish(child: &mut Child) -> Result<(), String> {
    let deadline = Instant::now() + FINISH_WAIT;
    loop {
        match child.try_wait() {
            Ok(Some(status)) if status.success() => return Ok(()),
            Ok(Some(status)) => return Err(format!("FFmpeg ended with {status}")),
            Ok(None) if Instant::now() < deadline => std::thread::sleep(Duration::from_millis(50)),
            Ok(None) => {
                let _ = child.kill();
                let _ = child.wait();
                return Err(
                    "FFmpeg didn't finish the file in time; its last seconds may be missing"
                        .to_owned(),
                );
            }
            Err(error) => return Err(format!("FFmpeg couldn't be waited for: {error}")),
        }
    }
}

fn log_tail(log: &Path) -> String {
    let Ok(mut file) = std::fs::File::open(log) else {
        return String::new();
    };
    let length = file.metadata().map_or(0, |meta| meta.len());
    let _ = file.seek(SeekFrom::Start(length.saturating_sub(LOG_TAIL)));
    let mut tail = String::new();
    let _ = file.take(LOG_TAIL).read_to_string(&mut tail);
    tail.trim().to_owned()
}

/// Whether the disk `path` is on has less left than a recording leaves free.
fn disk_full(path: &Path) -> bool {
    disk_free(path).is_some_and(|free| free < DISK_SPARE)
}

/// Free space on the disk `path` is on, or on its nearest folder that exists.
pub(crate) fn disk_free(path: &Path) -> Option<u64> {
    let stats = rustix::fs::statvfs(nearest_folder(path)?).ok()?;
    stats.f_bavail.checked_mul(stats.f_frsize)
}

fn nearest_folder(path: &Path) -> Option<&Path> {
    path.ancestors().find(|dir| dir.is_dir())
}

/// Where the drive `folder` is on is mounted.
fn drive_of(folder: &Path) -> Option<PathBuf> {
    let drive = std::fs::metadata(folder).ok()?.dev();
    let on_it = |dir: &&Path| std::fs::metadata(dir).is_ok_and(|meta| meta.dev() == drive);
    let top = folder.ancestors().take_while(on_it).last()?;
    Some(top.to_owned())
}
