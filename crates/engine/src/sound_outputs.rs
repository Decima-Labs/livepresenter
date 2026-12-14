//! The Mac's sound outputs, the one walk-in music plays through and the one video sound plays
//! through, each with its pair of channels, kept in the home's sound.json by macOS's id for it so
//! it's found again when plugged back in. FFmpeg lists inputs too, and playing to one never ends,
//! so only the devices macOS reports as outputs are offered.

use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, bail};
use livepresenter_api::audio::{AudioOutput, AudioOutputs, ChosenOutput};
use serde::{Deserialize, Serialize};
use serde_json::Value;

use crate::ffmpeg::Tools;

/// A folder holding `ffmpeg.txt` and `profiler.json` read in place of asking the Mac, which is
/// how the loops give the engine outputs that don't depend on the machine they run on.
pub const DEVICES_ENV: &str = "LIVEPRESENTER_AUDIO_DEVICES";
const PROFILER: &str = "/usr/sbin/system_profiler";
const PROFILER_WITHIN: Duration = Duration::from_secs(20);
const LIST_WITHIN: Duration = Duration::from_millis(9000);
const PROFILER_RESERVED: Duration = Duration::from_secs(2);
const PROFILER_MAX_BYTES: u64 = 4 << 20;
pub const DEVICE_MAX: usize = 255;

/// The output chosen for walk-in music, none playing through the Mac's default, and the one for
/// video sound, none following the music's.
#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Kept {
    pub chosen: Option<KeptOutput>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video: Option<KeptOutput>,
}

impl Kept {
    /// The output video sound plays through: its own, or else the music's.
    pub fn for_video(&self) -> Option<&KeptOutput> {
        self.video.as_ref().or(self.chosen.as_ref())
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct KeptOutput {
    pub device: String,
    pub name: String,
    /// The first of the pair of channels it plays on; none is 1 and 2.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pair: Option<u16>,
}

/// A sound output and its place in FFmpeg's list, which is how FFmpeg is told to play to it.
#[derive(Debug, Clone)]
pub struct Device {
    pub index: u32,
    pub output: AudioOutput,
}

/// Where sound goes: an output's place in FFmpeg's list, and the first of the pair of channels
/// on it, counting from 1.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Route {
    pub index: u32,
    pub pair: u16,
}

/// Why `pair` can't be a pair of channels on `device`, if it can't.
pub fn pair_fault(pair: u16, device: &AudioOutput) -> Option<String> {
    if pair.is_multiple_of(2) {
        return Some(format!(
            "a pair starts on an odd channel, 1, 3, 5 and on, not {pair}"
        ));
    }
    (u32::from(pair) + 1 > u32::from(device.channels)).then(|| {
        format!(
            "{} has {} channels, so it has no channels {pair} and {}",
            device.name,
            device.channels,
            u32::from(pair) + 1
        )
    })
}

/// The Mac's sound outputs, in FFmpeg's order.
///
/// # Errors
/// FFmpeg or macOS couldn't list them.
pub fn list(tools: &Tools) -> Result<Vec<Device>> {
    let (ffmpeg, profiler) = if let Some(dir) = std::env::var_os(DEVICES_ENV) {
        let dir = PathBuf::from(dir);
        if !dir.is_absolute() {
            bail!("{DEVICES_ENV} is {}, not a full path", dir.display());
        }
        (
            read(&dir.join("ffmpeg.txt"))?,
            read(&dir.join("profiler.json"))?,
        )
    } else {
        let deadline = Instant::now() + LIST_WITHIN;
        let ffmpeg = tools.sound_devices(
            deadline
                .saturating_duration_since(Instant::now())
                .saturating_sub(PROFILER_RESERVED),
        )?;
        (
            ffmpeg,
            profiler_within(deadline.saturating_duration_since(Instant::now()))?,
        )
    };
    let profiler: Value =
        serde_json::from_str(&profiler).context("macOS's list of sound devices isn't JSON")?;
    let items = profiler
        .pointer("/SPAudioDataType/0/_items")
        .and_then(Value::as_array)
        .context("macOS listed no sound devices")?;
    let outputs: Vec<(&str, bool, u16)> = items
        .iter()
        .filter_map(|item| {
            let channels = item.get("coreaudio_device_output")?.as_u64()?;
            let default = item.get("coreaudio_default_audio_output_device")
                == Some(&Value::from("spaudio_yes"));
            Some((
                item.get("_name")?.as_str()?,
                default,
                u16::try_from(channels).unwrap_or(u16::MAX),
            ))
        })
        .collect();
    Ok(ffmpeg
        .lines()
        .filter_map(device_line)
        .filter_map(|(index, name, device)| {
            let &(_, default, channels) = outputs.iter().find(|(output, ..)| *output == name)?;
            Some(Device {
                index,
                output: AudioOutput {
                    device: device.to_owned(),
                    name: name.to_owned(),
                    default,
                    channels,
                },
            })
        })
        .collect())
}

/// Where the chosen output sits in FFmpeg's list now, which changes as devices come and go, and
/// its pair of channels; None for the Mac's default.
pub fn route(tools: &Tools, chosen: Option<&KeptOutput>) -> Result<Option<Route>> {
    let Some(chosen) = chosen else {
        return Ok(None);
    };
    let devices = list(tools)?;
    let Some(found) = devices.iter().find(|d| d.output.device == chosen.device) else {
        bail!(
            "the chosen sound output, {}, isn't connected; connect it or choose another",
            chosen.name
        );
    };
    let pair = chosen.pair.unwrap_or(1);
    if let Some(fault) = pair_fault(pair, &found.output) {
        bail!(
            "the chosen channels on {} won't play: {fault}; choose another pair",
            chosen.name
        );
    }
    tracing::info!(device = found.index, name = %found.output.name, pair, "sound plays through the chosen output");
    Ok(Some(Route {
        index: found.index,
        pair,
    }))
}

/// What walk-in music and video sound play through, given the Mac's outputs.
pub fn outputs(kept: &Kept, devices: &[Device]) -> AudioOutputs {
    let shown = |chosen: &KeptOutput| {
        let found = devices.iter().find(|d| d.output.device == chosen.device);
        ChosenOutput {
            device: chosen.device.clone(),
            name: found.map_or_else(|| chosen.name.clone(), |d| d.output.name.clone()),
            connected: found.is_some(),
            pair: chosen.pair.unwrap_or(1),
        }
    };
    AudioOutputs {
        chosen: kept.chosen.as_ref().map(shown),
        video: kept.video.as_ref().map(shown),
        outputs: devices.iter().map(|d| d.output.clone()).collect(),
    }
}

/// The reason `device` can't be an output's id, if it can't.
pub fn device_fault(device: &str) -> Option<&'static str> {
    if device.is_empty() || device.len() > DEVICE_MAX {
        return Some("a device id is 1 to 255 bytes");
    }
    device
        .chars()
        .any(char::is_control)
        .then_some("a device id has no control characters")
}

/// `[AudioToolbox @ 0x…] [2]            Mac Studio Speakers, BuiltInSpeakerDevice`
fn device_line(line: &str) -> Option<(u32, &str, &str)> {
    let rest = line.strip_prefix("[AudioToolbox @ ")?;
    let rest = rest.split_once("] [")?.1;
    let (index, rest) = rest.split_once(']')?;
    let (name, device) = rest.rsplit_once(", ")?;
    let (name, device) = (name.trim(), device.trim());
    (!name.is_empty() && device_fault(device).is_none()).then_some((
        index.parse().ok()?,
        name,
        device,
    ))
}

fn read(path: &Path) -> Result<String> {
    std::fs::read_to_string(path).with_context(|| format!("reading {}", path.display()))
}

#[cfg(debug_assertions)]
pub const PROFILER_ENV: &str = "LIVEPRESENTER_SYSTEM_PROFILER";

fn profiler_program() -> PathBuf {
    #[cfg(debug_assertions)]
    if let Some(program) = std::env::var_os(PROFILER_ENV).filter(|p| !p.is_empty()) {
        return PathBuf::from(program);
    }
    PathBuf::from(PROFILER)
}

pub(crate) fn profiler() -> Result<String> {
    profiler_within(PROFILER_WITHIN)
}

fn profiler_within(within: Duration) -> Result<String> {
    let mut command = Command::new(profiler_program());
    command
        .args(["SPAudioDataType", "-json"])
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    let (status, out, _) =
        crate::ffmpeg::finish_named("system_profiler", command, within, PROFILER_MAX_BYTES)
            .context("asking macOS for its sound devices")?;
    if !status.success() || out.len() as u64 > PROFILER_MAX_BYTES {
        bail!("macOS couldn't list its sound devices");
    }
    Ok(String::from_utf8_lossy(&out).into_owned())
}
