//! Following the singer: the Mac's sound inputs, read through FFmpeg's `AVFoundation` input as
//! Dante Virtual Soundcard and Dante Via appear there, the one input and channel the lead vocal
//! arrives on, kept in singer.json by macOS's id for it, and the ear that listens to that channel
//! alone, as 16 kHz mono, for as long as it is chosen. Nothing heard leaves the Mac.

use std::io::Read;
use std::path::{Path, PathBuf};
use std::process::Child;
use std::sync::{Arc, Condvar, Mutex, MutexGuard, PoisonError, mpsc};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use livepresenter_api::singer::{ChosenSinger, SingerHeard, SingerInput, SingerStatus};
use livepresenter_decklink_sys::access::Device;
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::access::Refused;
use crate::ffmpeg::Tools;

/// A folder holding `ffmpeg.txt` and `profiler.json`, read in place of asking the Mac, and
/// `<index>.mov` for each input listed there, played in place of opening it, and again from the
/// list while the input is still listed: the loops never open a real microphone.
pub const INPUTS_ENV: &str = "LIVEPRESENTER_SOUND_INPUTS";
pub const AUDIO_DEVICES: &str = "AVFoundation audio devices:";
/// The rate the ear hears at, which is the rate speech recognition takes.
pub const RATE: u32 = 16_000;
/// A tenth of a second of samples, read at a time.
const CHUNK: usize = RATE as usize / 10;
/// The meter's floor; anything quieter shows as silent.
const FLOOR_DB: f32 = -60.0;
/// How long the ear waits before trying an input that isn't connected, or stopped, again.
const RETRY: Duration = Duration::from_secs(2);
/// How often the ear checks, while it hears nothing, that its input is still the one wanted.
const CHECK_EVERY: Duration = Duration::from_millis(200);
/// How long an input that was heard may send nothing before it is opened again.
const SILENT_FOR: Duration = Duration::from_secs(3);
/// How long an input may take to send its first sound, as macOS may first ask for the microphone.
const START_WITHIN: Duration = Duration::from_secs(15);
/// How long a list of the inputs is reused, so a meter read several times a second doesn't ask
/// FFmpeg and macOS each time.
const LISTED_FOR: Duration = Duration::from_secs(2);

/// The input the lead vocal arrives on, none while the engine listens to nothing, and whether
/// Switch puts another playlist song or group up from what is heard.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kept {
    pub chosen: Option<KeptSinger>,
    /// When true, heard words that clearly match another song in the live playlist put that item
    /// up, or jump to another group of the live song.
    #[serde(default)]
    pub switch: bool,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct KeptSinger {
    pub device: String,
    pub name: String,
    /// Counting from 1.
    pub channel: u16,
}

/// A sound input and its place in FFmpeg's list.
#[derive(Debug, Clone)]
pub struct Listed {
    pub index: u32,
    pub input: SingerInput,
}

/// The Mac's sound inputs, in FFmpeg's order, each with the channels macOS says it brings in.
///
/// # Errors
/// FFmpeg or macOS couldn't list them.
pub fn list(tools: &Tools) -> Result<Vec<Listed>> {
    let (log, profiler) = match seam()? {
        Some(dir) => (
            read(&dir.join("ffmpeg.txt"))?,
            read(&dir.join("profiler.json"))?,
        ),
        None => (tools.video_devices()?, crate::sound_outputs::profiler()?),
    };
    let profiler: Value =
        serde_json::from_str(&profiler).context("macOS's list of sound devices isn't JSON")?;
    let items = profiler
        .pointer("/SPAudioDataType/0/_items")
        .and_then(Value::as_array)
        .context("macOS listed no sound devices")?;
    let inputs: Vec<(&str, u16)> = items
        .iter()
        .filter_map(|item| {
            let channels = item.get("coreaudio_device_input")?.as_u64()?;
            Some((
                item.get("_name")?.as_str()?,
                u16::try_from(channels).unwrap_or(u16::MAX),
            ))
        })
        .collect();
    Ok(log
        .lines()
        .skip_while(|line| !line.ends_with(AUDIO_DEVICES))
        .skip(1)
        .filter_map(device_line)
        .filter_map(|(index, name, device)| {
            let &(_, channels) = inputs.iter().find(|(input, _)| *input == name)?;
            Some(Listed {
                index,
                input: SingerInput {
                    device: device.to_owned(),
                    name: name.to_owned(),
                    channels,
                },
            })
        })
        .collect())
}

/// Why `channel` isn't one of `input`'s, if it isn't.
pub fn channel_fault(channel: u16, input: &SingerInput) -> Option<String> {
    (channel == 0 || channel > input.channels).then(|| {
        format!(
            "{} has channels 1 to {}, so it has no channel {channel}",
            input.name, input.channels
        )
    })
}

/// What the engine listens to and hears, given the Mac's inputs.
pub fn status(kept: &Kept, inputs: &[Listed], ear: &Ear) -> SingerStatus {
    let chosen = kept.chosen.as_ref().map(|chosen| {
        let found = inputs.iter().find(|l| l.input.device == chosen.device);
        ChosenSinger {
            device: chosen.device.clone(),
            name: found.map_or_else(|| chosen.name.clone(), |l| l.input.name.clone()),
            channel: chosen.channel,
            connected: found.is_some(),
        }
    });
    let (peak_db, problem) = ear.heard();
    let (speech, words) = ear.speech.heard();
    SingerStatus {
        chosen,
        inputs: inputs.iter().map(|l| l.input.clone()).collect(),
        peak_db,
        blocked: problem.as_ref() == Some(&Refused::Blocked(Device::Microphone).to_string()),
        problem,
        speech,
        words,
        switch: kept.switch,
    }
}

/// What the engine hears from the lead vocal now.
pub fn heard(kept: &Kept, ear: &Ear) -> SingerHeard {
    let (peak_db, problem) = ear.heard();
    let (speech, words) = ear.speech.heard();
    SingerHeard {
        listening: kept.chosen.is_some(),
        peak_db,
        problem,
        speech,
        words,
        switch: kept.switch,
    }
}

/// `[AVFoundation indev @ 0x…] [1] Dante Virtual Soundcard  [uid:com.audinate…] [serial:…]`
pub(crate) fn device_line(line: &str) -> Option<(u32, &str, &str)> {
    let rest = line.strip_prefix("[AVFoundation indev @ ")?;
    let rest = rest.split_once("] [")?.1;
    let (index, rest) = rest.split_once(']')?;
    let rest = rest.trim_end();
    let rest = rest
        .rsplit_once(" [serial:")
        .map_or(rest, |(before, _)| before);
    let (name, device) = rest.rsplit_once("  [uid:")?;
    let device = device.strip_suffix(']')?;
    let name = name.trim();
    (!name.is_empty() && crate::sound_outputs::device_fault(device).is_none()).then_some((
        index.parse().ok()?,
        name,
        device,
    ))
}

fn seam() -> Result<Option<PathBuf>> {
    let Some(dir) = std::env::var_os(INPUTS_ENV).map(PathBuf::from) else {
        return Ok(None);
    };
    if !dir.is_absolute() {
        bail!("{INPUTS_ENV} is {}, not a full path", dir.display());
    }
    Ok(Some(dir))
}

fn read(path: &Path) -> Result<String> {
    std::fs::read_to_string(path).with_context(|| format!("reading {}", path.display()))
}

/// Listens to the chosen input's channel on a thread of its own, starting again whenever another
/// is chosen, and keeps how loud it is and why it can't be heard, while it can't, handing what it
/// hears to `speech`.
#[derive(Debug, Default)]
pub struct Ear {
    pub speech: Arc<crate::speech::Speech>,
    state: Mutex<Heard>,
    changed: Condvar,
    listed: Mutex<Option<(Instant, Vec<Listed>)>>,
}

#[derive(Debug, Default)]
struct Heard {
    wanted: Option<KeptSinger>,
    /// Counts the choices, so the thread notices one made while it listens.
    choice: u64,
    peak: Option<f32>,
    problem: Option<String>,
}

impl Ear {
    /// The Mac's sound inputs, as listed in the last two seconds unless `fresh`.
    ///
    /// # Errors
    /// FFmpeg or macOS couldn't list them.
    pub fn inputs(&self, tools: &Tools, fresh: bool) -> Result<Vec<Listed>> {
        let mut listed = self.listed.lock().unwrap_or_else(PoisonError::into_inner);
        if !fresh
            && let Some((at, inputs)) = listed.as_ref()
            && at.elapsed() < LISTED_FOR
        {
            return Ok(inputs.clone());
        }
        let inputs = list(tools)?;
        *listed = Some((Instant::now(), inputs.clone()));
        Ok(inputs)
    }

    /// Listens to `wanted`, or to nothing. Choosing what is already chosen tries the speech
    /// model again at once, if it failed.
    pub fn want(&self, wanted: Option<KeptSinger>) {
        let mut state = self.lock();
        if state.wanted == wanted {
            self.speech.retry();
            return;
        }
        state.wanted = wanted;
        state.choice += 1;
        state.peak = None;
        state.problem = None;
        self.speech.want(state.wanted.is_some());
        self.changed.notify_all();
    }

    /// The loudest sample in the last tenth of a second in whole dBFS, none while it's quieter
    /// than the meter's floor or nothing is heard, and why nothing is heard, while it isn't.
    pub fn heard(&self) -> (Option<i8>, Option<String>) {
        let state = self.lock();
        let peak = state.peak.filter(|db| *db >= FLOOR_DB).map(whole_db);
        (peak, state.problem.clone())
    }

    /// Starts the thread that listens, finding FFmpeg with `tools` each time it starts an input,
    /// and speech recognition, which keeps its model in `speech_dir`.
    pub fn start(
        self: &Arc<Self>,
        tools: impl Fn() -> Option<Tools> + Send + 'static,
        speech_dir: PathBuf,
        gpu: bool,
    ) {
        self.speech.start(speech_dir, gpu);
        let ear = Arc::clone(self);
        let started = std::thread::Builder::new()
            .name("singer".into())
            .spawn(move || ear.run(&tools));
        if let Err(error) = started {
            tracing::error!("the singer's ear didn't start: {error}");
        }
    }

    fn run(&self, tools: &dyn Fn() -> Option<Tools>) {
        loop {
            let (wanted, choice) = {
                let mut state = self.lock();
                while state.wanted.is_none() {
                    state = self
                        .changed
                        .wait(state)
                        .unwrap_or_else(PoisonError::into_inner);
                }
                (state.wanted.clone(), state.choice)
            };
            let Some(wanted) = wanted else { continue };
            let problem = match tools() {
                Some(tools) => match self.listen(&tools, &wanted, choice) {
                    Ok(()) => continue,
                    Err(error) => format!("{error:#}"),
                },
                None => "this engine has no LGPL FFmpeg to listen with".to_owned(),
            };
            let mut state = self.lock();
            if state.choice == choice {
                if state.problem.as_ref() != Some(&problem) {
                    tracing::warn!(name = %wanted.name, problem, "the singer's input can't be heard");
                }
                state.peak = None;
                state.problem = Some(problem);
                drop(
                    self.changed
                        .wait_timeout(state, RETRY)
                        .unwrap_or_else(PoisonError::into_inner),
                );
            }
        }
    }

    /// Hears `wanted` until another is chosen, which is Ok, or it can't be heard.
    fn listen(&self, tools: &Tools, wanted: &KeptSinger, choice: u64) -> Result<()> {
        let found = self
            .inputs(tools, true)?
            .into_iter()
            .find(|l| l.input.device == wanted.device)
            .with_context(|| format!("{} isn't connected", wanted.name))?;
        if let Some(fault) = channel_fault(wanted.channel, &found.input) {
            bail!(fault);
        }
        crate::access::check(Device::Microphone)?;
        let seam = seam()?;
        let mut child = match &seam {
            Some(dir) => {
                tools.voice_file(&dir.join(format!("{}.mov", found.index)), wanted.channel)
            }
            None => tools.voice(&wanted.device, wanted.channel),
        }?;
        tracing::info!(name = %found.input.name, channel = wanted.channel, "listening to the singer");
        let heard = self.hear(&mut child, choice, seam.is_some());
        let _ = child.kill();
        let _ = child.wait();
        heard.with_context(|| format!("{} stopped", found.input.name))
    }

    /// Hears `child` until another input is chosen, or it ends, which is Ok for a stand-in file
    /// that was heard, so the input is listed again and its file played again.
    fn hear(&self, child: &mut Child, choice: u64, file: bool) -> Result<()> {
        let complaint = child.stderr.take().map(crate::ffmpeg::complaint);
        let mut out = child.stdout.take().context("FFmpeg gave no output")?;
        let (send, chunks) = mpsc::sync_channel::<Vec<i16>>(8);
        std::thread::Builder::new()
            .name("singer-read".into())
            .spawn(move || {
                let mut bytes = vec![0u8; CHUNK * 2];
                while out.read_exact(&mut bytes).is_ok() {
                    let samples = bytes
                        .as_chunks::<2>()
                        .0
                        .iter()
                        .map(|&b| i16::from_le_bytes(b))
                        .collect();
                    if send.send(samples).is_err() {
                        return;
                    }
                }
            })
            .context("starting the singer's reader")?;
        let mut heard = false;
        let mut last = Instant::now();
        loop {
            if self.lock().choice != choice {
                return Ok(());
            }
            match chunks.recv_timeout(CHECK_EVERY) {
                Ok(samples) => {
                    let mut state = self.lock();
                    if state.choice != choice {
                        return Ok(());
                    }
                    state.peak = Some(peak_db(&samples));
                    state.problem = None;
                    drop(state);
                    self.speech.hear(&samples);
                    heard = true;
                    last = Instant::now();
                }
                Err(mpsc::RecvTimeoutError::Timeout)
                    if last.elapsed() < if heard { SILENT_FOR } else { START_WITHIN } => {}
                Err(mpsc::RecvTimeoutError::Timeout) => bail!("it sends no sound"),
                Err(mpsc::RecvTimeoutError::Disconnected) if file && heard => return Ok(()),
                Err(mpsc::RecvTimeoutError::Disconnected) => {
                    match complaint.and_then(|said| said.join().ok().flatten()) {
                        Some(said) => bail!(said),
                        None => bail!("FFmpeg ended"),
                    }
                }
            }
        }
    }

    fn lock(&self) -> MutexGuard<'_, Heard> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }
}

fn peak_db(samples: &[i16]) -> f32 {
    let peak = samples.iter().map(|s| s.unsigned_abs()).max().unwrap_or(0);
    if peak == 0 {
        return f32::NEG_INFINITY;
    }
    20.0 * (f32::from(peak) / 32_768.0).log10()
}

#[expect(clippy::cast_possible_truncation, reason = "clamped to -60 to 0 first")]
fn whole_db(db: f32) -> i8 {
    db.clamp(FLOOR_DB, 0.0).round() as i8
}
