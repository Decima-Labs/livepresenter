//! FFmpeg and ffprobe, run as separate programs: a crafted file that breaks a decoder takes down
//! only that process, the LGPL build stays a replaceable program beside the engine, and the
//! engine needs no `unsafe`. Every run reads one local file through a short list of containers
//! and codecs, so a playlist or reference can't reach another file or the network.

use std::io::{BufRead, BufReader, Read};
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::mpsc::{self, RecvTimeoutError};
use std::time::{Duration, Instant};

use anyhow::{Context, Result, anyhow, bail};
use livepresenter_api::library::Rotation;
use serde::{Deserialize, Serialize};

macro_rules! sound_codecs {
    () => {
        "aac,mp3,mp3float,flac,alac,opus,vorbis,pcm_s16le,pcm_s24le,pcm_s32le,pcm_f32le,\
         pcm_s16be,pcm_s24be,pcm_s32be,pcm_f32be,ac3,eac3"
    };
}

pub const DIR_ENV: &str = "LIVEPRESENTER_FFMPEG_DIR";
/// When set, H.264 and HEVC recording (and H.264 streaming) skip `VideoToolbox` and use software
/// encoders (`libopenh264` / `libkvazaar`), as when the Mac's encoder won't start.
pub const NO_VIDEOTOOLBOX_ENV: &str = "LIVEPRESENTER_NO_VIDEOTOOLBOX";
pub const VIDEO_DEVICES: &str = "AVFoundation video devices:";
const H264_VIDEOTOOLBOX: &str = "h264_videotoolbox";
const H264_SOFTWARE: &str = "libopenh264";
const HEVC_VIDEOTOOLBOX: &str = "hevc_videotoolbox";
const HEVC_SOFTWARE: &str = "libkvazaar";
const ENCODER_PROBE_WITHIN: Duration = Duration::from_secs(15);
const FORMATS: &str =
    "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,png_pipe,jpeg_pipe,webp_pipe,bmp_pipe,tiff_pipe";
/// A video's soundtrack is among them: FFmpeg won't open a file holding a stream it may not decode.
const CODECS: &str = concat!(
    "h264,hevc,prores,vp8,vp9,av1,mpeg4,mpeg2video,png,mjpeg,webp,bmp,tiff,",
    sound_codecs!()
);
pub const IMAGE_CODECS: [&str; 5] = ["png", "mjpeg", "webp", "bmp", "tiff"];
pub const VIDEO_CODECS: [&str; 8] = [
    "h264",
    "hevc",
    "prores",
    "vp8",
    "vp9",
    "av1",
    "mpeg4",
    "mpeg2video",
];
/// Sound is read through its own lists, so a sound file can't pass for a picture.
const SOUND_FORMATS: &str = "mov,mp4,m4a,3gp,3g2,mj2,matroska,webm,mp3,wav,aiff,flac,aac,ogg";
const SOUND_CODECS: &str = sound_codecs!();
/// The mix's samples per second; every decoder and the output run at it, in stereo `f32`.
pub const SOUND_RATE: u32 = 48_000;
/// Starts a video sought to a point with the frame showing there: the last one due by then, or within
/// the millisecond a position is rounded to. An accurate seek gives only the frames after the point,
/// so a still would show the next frame early, and nothing at all past the last one.
const SHOWING: &str = "split[before][after];\
    [before]setpts=PTS-0.001/TB,tpad=stop=-1:stop_mode=clone,fps=1000:start_time=0:round=up,trim=end_frame=1[now];\
    [after]select='gt(t,0.001)'[rest];[now][rest]interleave,";
/// Wider or taller than 8K is refused before any frame is decoded.
pub const MAX_SIDE: u32 = 8192;
const HD_SIDE: u32 = 1280;
const MAX_PIXELS: &str = "67108864";
const PROBE_WITHIN: Duration = Duration::from_secs(20);
const CONVERT_WITHIN: Duration = Duration::from_secs(60);
const PROBE_MAX_BYTES: u64 = 1 << 20;
const LOG_MAX_BYTES: u64 = 64 * 1024;
const SOUND_LIST_QUIET: Duration = Duration::from_millis(750);
const SOUND_LIST_WITHIN: Duration = Duration::from_secs(8);
const SOUND_LIST_HEADER: &str = "CoreAudio devices:";

/// What [`Tools::recorder`] makes of the frames and sound.
#[derive(Debug, Clone, Copy)]
pub enum Encode<'a> {
    /// A movie file, in this format.
    File(livepresenter_api::record::RecordFormat, &'a Path),
    /// H.264 and AAC in FLV on standard output at about `kbps`, with a key frame every 2
    /// seconds, for [`crate::rtmp`] to publish.
    Flv { kbps: u32 },
}

#[derive(Debug, Clone)]
pub struct Tools {
    ffmpeg: PathBuf,
    ffprobe: PathBuf,
    /// FFmpeg `-c:v` name for H.264 record and stream: `VideoToolbox` when it encodes, else software.
    h264: String,
    /// FFmpeg `-c:v` name for HEVC record: `VideoToolbox` when it encodes, else software.
    hevc: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Probe {
    pub format: String,
    pub codec: String,
    pub width: u32,
    pub height: u32,
    pub frame_rate: Option<(u32, u32)>,
    pub frames: Option<u64>,
    pub seconds: Option<f64>,
    /// Whether it has a soundtrack in a codec LivePresenter plays.
    pub sound: bool,
    pub conversion: Conversion,
}

/// What a video's frames need before a screen shows them.
#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct Conversion {
    pub interlaced: bool,
    pub colour: Colour,
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum Colour {
    #[default]
    AsTagged,
    /// HLG or PQ, as phones record.
    Hdr,
    /// HD that doesn't name its matrix, which FFmpeg would read as standard definition.
    UntaggedHd,
}

impl Conversion {
    fn of(stream: &Stream, width: u32, height: u32) -> Self {
        let untagged = matches!(stream.color_space.as_deref(), None | Some("unknown"));
        Self {
            interlaced: matches!(
                stream.field_order.as_deref(),
                Some("tt" | "bb" | "tb" | "bt")
            ),
            colour: match stream.color_transfer.as_deref() {
                Some("arib-std-b67" | "smpte2084") => Colour::Hdr,
                _ if untagged && width.max(height) >= HD_SIDE => Colour::UntaggedHd,
                _ => Colour::AsTagged,
            },
        }
    }

    /// The filter that makes one picture of an interlaced frame's two fields, with its comma.
    fn deinterlace(self) -> &'static str {
        if self.interlaced {
            "bwdif=mode=send_frame:deint=interlaced,"
        } else {
            ""
        }
    }

    /// The filters that scale to `width` x `height` by `flags` as 8-bit RGBA in the screens' colours.
    /// HDR is converted after scaling, as each pixel converted costs far more than one scaled.
    fn scale(self, width: u32, height: u32, flags: &str) -> String {
        let (matrix, convert) = match self.colour {
            Colour::AsTagged => ("", ""),
            Colour::Hdr => (
                "",
                "format=rgba64le,scale=out_primaries=bt709:out_transfer=bt709,",
            ),
            Colour::UntaggedHd => (":in_color_matrix=bt709", ""),
        };
        format!("scale={width}:{height}:flags={flags}{matrix},{convert}format=rgba")
    }
}

impl Tools {
    /// FFmpeg from `LIVEPRESENTER_FFMPEG_DIR`, else beside the engine, as the app bundles it;
    /// never from `PATH`, where a GPL build usually sits. The reason it can't be used otherwise.
    pub fn find() -> Result<Self, String> {
        let dir = match std::env::var_os(DIR_ENV) {
            Some(dir) if Path::new(&dir).is_absolute() => PathBuf::from(dir),
            Some(dir) => {
                return Err(format!(
                    "{DIR_ENV} is {}, not a full path; set it to the folder's full path",
                    Path::new(&dir).display()
                ));
            }
            None => std::env::current_exe()
                .ok()
                .and_then(|exe| exe.parent().map(Path::to_path_buf))
                .ok_or("the engine can't find its own folder to look for FFmpeg in")?,
        };
        let ffmpeg = dir.join("ffmpeg");
        let ffprobe = dir.join("ffprobe");
        for program in [&ffmpeg, &ffprobe] {
            if !program.is_file() {
                return Err(format!(
                    "{} is missing; put LivePresenter's LGPL FFmpeg there or set {DIR_ENV} to its folder",
                    program.display()
                ));
            }
        }
        lgpl_program(&ffmpeg).map_err(|error| format!("{error:#}"))?;
        lgpl_program(&ffprobe).map_err(|error| format!("{error:#}"))?;
        let h264 = choose_h264(&ffmpeg)?;
        let hevc = choose_hevc(&ffmpeg)?;
        Ok(Self {
            ffmpeg,
            ffprobe,
            h264,
            hevc,
        })
    }

    /// FFmpeg's H.264 video encoder for recording and streaming.
    #[must_use]
    pub fn h264_encoder(&self) -> &str {
        &self.h264
    }

    /// FFmpeg's HEVC video encoder for recording.
    #[must_use]
    pub fn hevc_encoder(&self) -> &str {
        &self.hevc
    }

    /// What `file` holds: its container, the codec of its first video stream and its size as
    /// shown, so a phone's portrait video or photo is tall rather than squashed.
    pub fn probe(&self, file: &Path) -> Result<Probe> {
        let mut probe = self.probe_streams(file)?;
        if self.quarter_turned(file)? {
            std::mem::swap(&mut probe.width, &mut probe.height);
        }
        Ok(probe)
    }

    /// Whether the first frame is shown turned a quarter, from the video's display matrix or a
    /// photo's EXIF orientation, which FFmpeg applies when it decodes.
    fn quarter_turned(&self, file: &Path) -> Result<bool> {
        let mut command = quiet(&self.ffprobe);
        command.args(["-loglevel", "error"]).args(input_options());
        command.args([
            "-select_streams",
            "v:0",
            "-read_intervals",
            "%+#1",
            "-show_entries",
            "frame_side_data=rotation",
            "-of",
            "json",
        ]);
        command.arg(file_url(file)?);
        let json = run(command, PROBE_WITHIN, PROBE_MAX_BYTES)?;
        let report: FrameReport =
            serde_json::from_slice(&json).context("ffprobe's report wasn't readable")?;
        Ok(report
            .frames
            .iter()
            .take(1)
            .flat_map(|frame| &frame.side_data_list)
            .filter_map(|side| side.rotation)
            .any(|degrees| degrees.rem_euclid(180) == 90))
    }

    fn probe_streams(&self, file: &Path) -> Result<Probe> {
        let mut command = quiet(&self.ffprobe);
        command.args(["-loglevel", "error"]).args(input_options());
        command.args([
            "-show_entries",
            "format=format_name,duration:stream=codec_type,codec_name,width,height,avg_frame_rate,nb_frames,sample_aspect_ratio,field_order,color_space,color_transfer",
            "-of",
            "json",
        ]);
        command.arg(file_url(file)?);
        let json = run(command, PROBE_WITHIN, PROBE_MAX_BYTES)?;
        let report: Report =
            serde_json::from_slice(&json).context("ffprobe's report wasn't readable")?;
        let sound = report.streams.iter().any(|stream| {
            stream.codec_type.as_deref() == Some("audio")
                && stream
                    .codec_name
                    .as_deref()
                    .is_some_and(|codec| SOUND_CODECS.split(',').any(|known| known == codec))
        });
        let stream = report
            .streams
            .into_iter()
            .find(|stream| stream.codec_type.as_deref() == Some("video"))
            .ok_or_else(|| anyhow!("it holds no picture"))?;
        let (width, height) = match (stream.width, stream.height) {
            (Some(w), Some(h)) if (1..=MAX_SIDE).contains(&w) && (1..=MAX_SIDE).contains(&h) => {
                (w, h)
            }
            _ => bail!("its picture isn't 1 to {MAX_SIDE} pixels on each side"),
        };
        let (width, conversion) = if stream
            .codec_name
            .as_deref()
            .is_some_and(|codec| VIDEO_CODECS.contains(&codec))
        {
            let width = square_width(&stream, width);
            (width, Conversion::of(&stream, width, height))
        } else {
            (width, Conversion::default())
        };
        Ok(Probe {
            format: report.format.format_name.unwrap_or_default(),
            codec: stream.codec_name.unwrap_or_default(),
            width,
            height,
            frame_rate: stream
                .avg_frame_rate
                .as_deref()
                .and_then(|rate| ratio(rate, '/')),
            frames: stream.nb_frames.and_then(|n| n.parse().ok()),
            seconds: report.format.duration.and_then(|s| s.parse().ok()),
            sound,
            conversion,
        })
    }

    /// The first picture in `file`, scaled to `width` x `height`, as 8-bit RGBA rows.
    pub fn picture(&self, file: &Path, width: u32, height: u32) -> Result<Vec<u8>> {
        self.still(file, Duration::ZERO, (width, height), Conversion::default())
    }

    /// The picture `at` a point in `file`, converted as its probe says and scaled to `width` x
    /// `height`, as 8-bit RGBA rows.
    pub fn still(
        &self,
        file: &Path,
        at: Duration,
        (width, height): (u32, u32),
        conversion: Conversion,
    ) -> Result<Vec<u8>> {
        let mut command = quiet(&self.ffmpeg);
        command
            .args(["-nostdin", "-loglevel", "error"])
            .args(input_options());
        if !at.is_zero() {
            command.arg("-ss").arg(format!("{:.3}", at.as_secs_f64()));
        }
        command
            .arg("-i")
            .arg(file_url(file)?)
            .args(["-map", "0:v:0", "-frames:v", "1", "-vf"])
            .arg(format!(
                "{}{}",
                conversion.deinterlace(),
                conversion.scale(width, height, "lanczos")
            ))
            .args(["-f", "rawvideo", "pipe:1"]);
        let size = u64::from(width) * u64::from(height) * 4;
        let rgba = run(command, CONVERT_WITHIN, size)?;
        if rgba.len() as u64 != size {
            bail!("FFmpeg gave back a picture of the wrong size");
        }
        Ok(rgba)
    }

    /// Starts decoding `file`'s first video stream, with `VideoToolbox` where the Mac can, as
    /// `width` x `height` RGBA frames no faster than `rate` on the child's standard output, starting
    /// `from` a point in it with the frame showing there, mirrored left to right when `flip` and then
    /// turned by `rotation`. Before each frame, a line on its standard error says how many microseconds
    /// after `from` it's due.
    pub fn stream(
        &self,
        file: &Path,
        ((width, height), conversion): ((u32, u32), Conversion),
        (rotation, flip): (Rotation, bool),
        rate: (u32, u32),
        from: Duration,
        until: Option<Duration>,
    ) -> Result<Child> {
        let mut command = quiet(&self.ffmpeg);
        let (seek, showing) = if from.is_zero() {
            ("-accurate_seek", "")
        } else {
            ("-noaccurate_seek", SHOWING)
        };
        command
            .args(["-nostdin", "-loglevel", "quiet", "-hwaccel", "videotoolbox"])
            .args(input_options())
            .args([seek, "-ss"])
            .arg(format!("{:.3}", from.as_secs_f64()))
            .arg("-i")
            .arg(file_url(file)?)
            .args(["-map", "0:v:0", "-vf"])
            // Frames that come faster than the rate are dropped, but none are made up: filling a
            // jump in a file's timestamps with copies lets a small file queue gigabytes of frames.
            .arg(format!(
                "{}{showing}select='isnan(prev_selected_t)+gte(t-prev_selected_t,{:.6})',{}{}",
                conversion.deinterlace(),
                0.9 * f64::from(rate.1) / f64::from(rate.0),
                turn_filters(rotation, flip),
                conversion.scale(width, height, "bilinear"),
            ));
        played_until(&mut command, from, until);
        command
            .args(["-fps_mode", "passthrough", "-enc_time_base", "1:1000000"])
            .args(["-stats_enc_pre:v", "pipe:2", "-stats_enc_pre_fmt:v"])
            .args(["{pts}", "-f", "rawvideo", "pipe:1"]);
        command.spawn().context("starting FFmpeg")
    }

    /// FFmpeg's list of the Mac's cameras, capture cards and screens, one
    /// `[index] name  [uid:id]` a line under `AVFoundation video devices:`. Nothing is captured.
    pub fn video_devices(&self) -> Result<String> {
        let mut command = quiet(&self.ffmpeg);
        command.args([
            "-nostdin",
            "-hide_banner",
            "-loglevel",
            "info",
            "-f",
            "avfoundation",
            "-list_devices",
            "true",
            "-i",
            "",
        ]);
        // Listing ends in an error by design, so the log, not the exit status, says it worked.
        let (_, _, log) = finish(command, PROBE_WITHIN, 0)?;
        let log = String::from_utf8_lossy(&log).into_owned();
        if !log.contains(VIDEO_DEVICES) {
            bail!("FFmpeg couldn't list the cameras and capture cards");
        }
        Ok(log)
    }

    /// Starts capturing the camera or capture card macOS knows as `unique_id` at `rate` frames a
    /// second, as `width` x `height` RGBA frames on the child's standard output.
    pub fn camera(&self, unique_id: &str, rate: &str, width: u32, height: u32) -> Result<Child> {
        let mut command = quiet(&self.ffmpeg);
        command
            .args(["-nostdin", "-loglevel", "error", "-f", "avfoundation"])
            .arg("-video_device_id")
            .arg(format!("uid:{unique_id}"))
            .args(["-framerate", rate, "-i", "none"]);
        live_output(&mut command, width, height);
        command.spawn().context("starting FFmpeg")
    }

    /// Takes `width` x `height` BGRA frames on standard input, `rate` a second, and sends them on
    /// fitted inside `out_width` x `out_height` as [`Self::camera`] sends a camera.
    pub fn raw_feed(
        &self,
        (width, height): (u32, u32),
        rate: f64,
        out_width: u32,
        out_height: u32,
    ) -> Result<Child> {
        let mut command = quiet(&self.ffmpeg);
        command
            .stdin(Stdio::piped())
            .args(["-loglevel", "error", "-protocol_whitelist", "pipe"])
            .args(["-f", "rawvideo", "-pix_fmt", "bgra", "-video_size"])
            .arg(format!("{width}x{height}"))
            .arg("-framerate")
            .arg(format!("{rate:.3}"))
            .args(["-i", "pipe:0"]);
        live_output(&mut command, out_width, out_height);
        command.spawn().context("starting FFmpeg")
    }

    /// Encodes `width` x `height` BGRA frames, 30 a second on standard input, with stereo `f32`
    /// sound at [`SOUND_RATE`] from the Unix socket at `sound`, as H.264 or HEVC (`VideoToolbox` or
    /// software) or `ProRes` with AAC sound, as `encode` says. FFmpeg's errors go to `log`.
    pub fn recorder(
        &self,
        (width, height): (u32, u32),
        sound: &Path,
        encode: Encode<'_>,
        log: std::fs::File,
    ) -> Result<Child> {
        use livepresenter_api::record::RecordFormat;
        let mut command = quiet(&self.ffmpeg);
        command
            .stdin(Stdio::piped())
            .stderr(log)
            .args(["-loglevel", "error", "-protocol_whitelist", "pipe"])
            .args(["-f", "rawvideo", "-pix_fmt", "bgra", "-video_size"])
            .arg(format!("{width}x{height}"))
            .args(["-framerate", "30", "-i", "pipe:0"])
            .args([
                "-protocol_whitelist",
                "unix",
                "-f",
                "f32le",
                "-ac",
                "2",
                "-ar",
            ])
            .arg(SOUND_RATE.to_string())
            .arg("-i")
            .arg(format!("unix:{}", sound.display()))
            .args([
                "-map",
                "0:v",
                "-map",
                "1:a",
                "-vf",
                "scale=trunc(iw/2)*2:trunc(ih/2)*2",
            ]);
        let (format, file) = match encode {
            Encode::File(format, file) => (format, file),
            Encode::Flv { kbps } => {
                command.stdout(Stdio::piped());
                h264_video(
                    &mut command,
                    &self.h264,
                    &format!("{kbps}k"),
                    StreamKind::Flv,
                );
                command
                    .args(["-c:a", "aac_at", "-b:a", "160k", "-f", "flv"])
                    .args(["-flvflags", "no_duration_filesize", "pipe:1"]);
                return command.spawn().context("starting FFmpeg to stream");
            }
        };
        command.stdout(Stdio::null());
        match format {
            RecordFormat::H264 => {
                h264_video(&mut command, &self.h264, "8M", StreamKind::File);
            }
            RecordFormat::Hevc => {
                hevc_video(&mut command, &self.hevc, "4M");
            }
            RecordFormat::Prores => {
                command.args([
                    "-c:v",
                    "prores_videotoolbox",
                    "-profile:v",
                    "hq",
                    "-pix_fmt",
                    "nv16",
                ]);
            }
        }
        // A plain mov has no index until it is closed, so a power cut or a full disk would lose all
        // of it. In fragments, two seconds at a time, it plays up to the last one written; closed
        // properly it is an ordinary mov. Unflushed, a still picture's fragments stay in memory;
        // without `delay_moov` the first frame lasts 44 ms longer.
        command
            .args(["-c:a", "aac_at", "-b:a", "192k", "-f", "mov"])
            .args(["-movflags", "+hybrid_fragmented+delay_moov"])
            .args(["-frag_duration", "2000000", "-flush_packets", "1", "-y"])
            .arg(file);
        command.spawn().context("starting FFmpeg to record")
    }

    /// Plays `file` over and over at its own speed as [`Self::camera`] sends a camera, standing in
    /// for one where no camera may be opened.
    pub fn feed(&self, file: &Path, width: u32, height: u32) -> Result<Child> {
        let mut command = quiet(&self.ffmpeg);
        command
            .args(["-nostdin", "-loglevel", "error"])
            .args(input_options())
            .args(["-re", "-stream_loop", "-1", "-i"])
            .arg(file_url(file)?);
        live_output(&mut command, width, height);
        command.spawn().context("starting FFmpeg")
    }

    /// Listens to `channel`, counting from 1, of the sound input macOS knows as `unique_id`, as
    /// 16 kHz mono 16-bit samples on the child's standard output.
    pub fn voice(&self, unique_id: &str, channel: u16) -> Result<Child> {
        let mut command = quiet(&self.ffmpeg);
        command
            .args(["-nostdin", "-loglevel", "error", "-f", "avfoundation"])
            .arg("-audio_device_id")
            .arg(format!("uid:{unique_id}"))
            .args(["-i", "none"]);
        voice_output(&mut command, channel);
        command.spawn().context("starting FFmpeg")
    }

    /// Plays `file`'s sound once at its own speed as [`Self::voice`] sends an input's channel,
    /// standing in for one where no microphone may be opened.
    pub fn voice_file(&self, file: &Path, channel: u16) -> Result<Child> {
        let mut command = quiet(&self.ffmpeg);
        command
            .args(["-nostdin", "-loglevel", "error"])
            .args(input_options())
            .args(["-re", "-i"])
            .arg(file_url(file)?);
        voice_output(&mut command, channel);
        command.spawn().context("starting FFmpeg")
    }

    /// `file` as sound alone in a codec LivePresenter plays: an audio stream and no picture but
    /// cover art. None for anything else, a video with sound included.
    pub fn sound_only(&self, file: &Path) -> Result<Option<SoundFile>> {
        let mut command = quiet(&self.ffprobe);
        command.args(["-loglevel", "error"]).args(sound_options());
        command.args([
            "-show_entries",
            "format=format_name,duration:stream=codec_type,codec_name:stream_disposition=attached_pic",
            "-of",
            "json",
        ]);
        command.arg(file_url(file)?);
        let Ok(json) = run(command, PROBE_WITHIN, PROBE_MAX_BYTES) else {
            return Ok(None);
        };
        let report: Report =
            serde_json::from_slice(&json).context("ffprobe's report wasn't readable")?;
        let picture = report.streams.iter().any(|stream| {
            stream.codec_type.as_deref() == Some("video")
                && stream
                    .disposition
                    .as_ref()
                    .is_none_or(|d| d.attached_pic == 0)
        });
        let sound = report
            .streams
            .iter()
            .find(|stream| stream.codec_type.as_deref() == Some("audio"));
        let Some(sound) = sound.filter(|_| !picture) else {
            return Ok(None);
        };
        let codec = sound.codec_name.as_deref().unwrap_or_default();
        if !SOUND_CODECS.split(',').any(|known| known == codec) {
            return Ok(None);
        }
        Ok(Some(SoundFile {
            length: report
                .format
                .duration
                .and_then(|s| s.parse::<f64>().ok())
                .and_then(|s| Duration::try_from_secs_f64(s).ok()),
        }))
    }

    /// Starts decoding `file`'s first audio stream from a point in it, as stereo `f32` samples
    /// at [`SOUND_RATE`] on the child's standard output.
    pub fn sound(&self, file: &Path, from: Duration) -> Result<Child> {
        self.decode_sound(file, from, None, &sound_options())
    }

    /// Starts decoding a video's soundtrack from a point in it, as [`Self::sound`] does a sound
    /// file's.
    pub fn soundtrack(
        &self,
        file: &Path,
        from: Duration,
        until: Option<Duration>,
    ) -> Result<Child> {
        self.decode_sound(file, from, until, &input_options())
    }

    fn decode_sound(
        &self,
        file: &Path,
        from: Duration,
        until: Option<Duration>,
        options: &[&str],
    ) -> Result<Child> {
        let mut command = quiet(&self.ffmpeg);
        command
            .args(["-nostdin", "-loglevel", "error"])
            .args(options)
            .arg("-ss")
            .arg(format!("{:.3}", from.as_secs_f64()))
            .arg("-i")
            .arg(file_url(file)?)
            .args(["-map", "0:a:0", "-ac", "2", "-ar"])
            .arg(SOUND_RATE.to_string());
        played_until(&mut command, from, until);
        command
            .args(["-f", "f32le", "pipe:1"])
            .stderr(Stdio::null());
        command.spawn().context("starting FFmpeg")
    }

    /// Starts FFmpeg sending `channels` of `f32` samples at [`SOUND_RATE`], written to its
    /// standard input, to the first channels of the sound output at `device` in
    /// [`Self::sound_devices`]' list, or the Mac's default for none. `run` stands in for FFmpeg.
    pub fn speaker(&self, run: Option<&Path>, device: Option<u32>, channels: u16) -> Result<Child> {
        let mut command = quiet(run.unwrap_or(&self.ffmpeg));
        command
            .args(["-loglevel", "error", "-f", "f32le", "-ac"])
            .arg(channels.to_string())
            .arg("-ar")
            .arg(SOUND_RATE.to_string())
            .args(["-i", "pipe:0", "-f", "audiotoolbox"]);
        if let Some(device) = device {
            command.arg("-audio_device_index").arg(device.to_string());
        }
        command
            .arg("-")
            .stdin(Stdio::piped())
            .stdout(Stdio::null())
            .stderr(Stdio::null());
        command.spawn().context("starting FFmpeg's sound output")
    }

    /// FFmpeg's list of the Mac's sound devices, inputs among them, one `[index] name, id` a line.
    /// Nothing is played: the input is empty.
    pub fn sound_devices(&self, within: Duration) -> Result<String> {
        let mut command = quiet(&self.ffmpeg);
        command
            .args([
                "-nostdin",
                "-hide_banner",
                "-loglevel",
                "info",
                "-f",
                "f32le",
                "-ac",
                "2",
            ])
            .args(["-ar", "48000", "-i", "/dev/null", "-f", "audiotoolbox"])
            .args(["-list_devices", "true", "-"]);
        read_sound_list(command, within.min(SOUND_LIST_WITHIN), SOUND_LIST_QUIET)
    }
}

fn sound_list_printed(log: &[u8]) -> bool {
    let text = String::from_utf8_lossy(log);
    text.split_once(SOUND_LIST_HEADER)
        .is_some_and(|(_, devices)| devices.lines().any(|line| line.contains("] [")))
}

/// Reads FFmpeg's sound device list as it is printed and stops FFmpeg once nothing more of it comes
/// for `quiet`. FFmpeg goes on to open the default output, which on some Macs hangs for many
/// seconds before it fails, so waiting for it to exit would outlast the caller.
fn read_sound_list(mut command: Command, within: Duration, quiet: Duration) -> Result<String> {
    let mut child = command.spawn().context("starting FFmpeg")?;
    let Some(mut stderr) = child.stderr.take() else {
        let _ = child.kill();
        let _ = child.wait();
        bail!("FFmpeg's log couldn't be read");
    };
    let (chunks, received) = mpsc::channel::<Vec<u8>>();
    std::thread::spawn(move || {
        let mut buffer = [0_u8; 4096];
        while let Ok(read) = stderr.read(&mut buffer) {
            let Some(bytes) = buffer.get(..read).filter(|bytes| !bytes.is_empty()) else {
                break;
            };
            if chunks.send(bytes.to_vec()).is_err() {
                break;
            }
        }
    });
    let deadline_started = Instant::now();
    let deadline = deadline_started + within;
    let mut log = Vec::new();
    loop {
        if Instant::now() >= deadline {
            break;
        }
        let left = deadline.saturating_duration_since(Instant::now());
        let wait = if sound_list_printed(&log) {
            quiet.min(left)
        } else {
            left
        };
        match received.recv_timeout(wait) {
            Ok(bytes) => {
                if (log.len() as u64) < LOG_MAX_BYTES {
                    log.extend_from_slice(&bytes);
                }
            }
            Err(RecvTimeoutError::Timeout | RecvTimeoutError::Disconnected) => break,
        }
    }
    let _ = child.kill();
    let _ = child.wait();
    if !sound_list_printed(&log) {
        if Instant::now() >= deadline {
            bail!("{}", overrun("FFmpeg", deadline_started.elapsed()));
        }
        bail!("FFmpeg couldn't list the sound devices");
    }
    Ok(String::from_utf8_lossy(&log).into_owned())
}

/// A file that is sound alone.
#[derive(Debug, Clone, Copy)]
pub struct SoundFile {
    /// How long it runs, when the file says.
    pub length: Option<Duration>,
}

/// Options for reading one untrusted local file's sound: nothing but `file:` and the sound
/// containers and codecs.
fn sound_options() -> [&'static str; 6] {
    [
        "-protocol_whitelist",
        "file",
        "-format_whitelist",
        SOUND_FORMATS,
        "-codec_whitelist",
        SOUND_CODECS,
    ]
}

/// Whether H.264 goes through `VideoToolbox` or software (`libopenh264`).
fn choose_h264(ffmpeg: &Path) -> Result<String, String> {
    choose_codec(ffmpeg, "H.264", H264_VIDEOTOOLBOX, H264_SOFTWARE)
}

/// Whether HEVC goes through `VideoToolbox` or software (`libkvazaar`).
fn choose_hevc(ffmpeg: &Path) -> Result<String, String> {
    choose_codec(ffmpeg, "HEVC", HEVC_VIDEOTOOLBOX, HEVC_SOFTWARE)
}

/// Prefer `VideoToolbox` for `kind`, else the LGPL software encoder; names both when neither works.
fn choose_codec(
    ffmpeg: &Path,
    kind: &str,
    videotoolbox: &str,
    software: &str,
) -> Result<String, String> {
    let skip_vt = std::env::var_os(NO_VIDEOTOOLBOX_ENV).is_some();
    if !skip_vt && encoder_works(ffmpeg, videotoolbox) {
        return Ok(videotoolbox.to_owned());
    }
    if encoder_works(ffmpeg, software) {
        if skip_vt {
            tracing::info!(
                encoder = software,
                "{NO_VIDEOTOOLBOX_ENV} is set; encoding {kind} in software"
            );
        } else {
            tracing::warn!(
                encoder = software,
                "VideoToolbox won't encode; falling back to software {kind}"
            );
        }
        return Ok(software.to_owned());
    }
    if skip_vt {
        return Err(format!(
            "VideoToolbox is skipped ({NO_VIDEOTOOLBOX_ENV}) and {software} isn't available for {kind} in {}",
            ffmpeg.display()
        ));
    }
    Err(format!(
        "neither {videotoolbox} nor {software} can encode {kind} with {}",
        ffmpeg.display()
    ))
}

/// Whether `encoder` can write one black frame; used to pick H.264 / HEVC before a recording starts.
fn encoder_works(ffmpeg: &Path, encoder: &str) -> bool {
    let mut command = quiet(ffmpeg);
    command.args([
        "-nostdin",
        "-hide_banner",
        "-loglevel",
        "error",
        "-f",
        "lavfi",
        "-i",
        "color=c=black:s=128x72:r=30:d=0.1",
        "-frames:v",
        "1",
        "-c:v",
        encoder,
        "-f",
        "null",
        "-",
    ]);
    finish(command, ENCODER_PROBE_WITHIN, 0).is_ok_and(|(status, _, _)| status.success())
}

#[derive(Debug, Clone, Copy)]
enum StreamKind {
    File,
    Flv,
}

/// `-c:v` and picture options for H.264: `VideoToolbox` keeps realtime NV12; software uses yuv420p.
fn h264_video(command: &mut Command, encoder: &str, bitrate: &str, kind: StreamKind) {
    command.args(["-c:v", encoder]);
    match kind {
        StreamKind::Flv => {
            command.args(["-profile:v", "high", "-g", "60"]);
            command.args(["-b:v", bitrate, "-maxrate", bitrate]);
        }
        StreamKind::File => {
            command.args(["-b:v", bitrate]);
        }
    }
    if encoder == H264_VIDEOTOOLBOX {
        command.args(["-realtime", "1", "-pix_fmt", "nv12"]);
    } else {
        command.args(["-pix_fmt", "yuv420p"]);
    }
}

/// `-c:v` and picture options for HEVC: `VideoToolbox` keeps realtime NV12; software uses yuv420p
/// with a fast Kvazaar preset so the Mac keeps up at 30 frames a second.
fn hevc_video(command: &mut Command, encoder: &str, bitrate: &str) {
    command.args(["-c:v", encoder, "-b:v", bitrate, "-tag:v", "hvc1"]);
    if encoder == HEVC_VIDEOTOOLBOX {
        command.args(["-realtime", "1", "-pix_fmt", "nv12"]);
    } else {
        command.args(["-pix_fmt", "yuv420p", "-kvazaar-params", "preset=ultrafast"]);
    }
}

/// The FFmpeg `-c:v` name status reports for a recording in `format`, given the encoders in use.
#[must_use]
pub fn record_encoder(
    format: livepresenter_api::record::RecordFormat,
    h264: &str,
    hevc: &str,
) -> String {
    use livepresenter_api::record::RecordFormat;
    match format {
        RecordFormat::H264 => h264.to_owned(),
        RecordFormat::Hevc => hevc.to_owned(),
        RecordFormat::Prores => "prores_videotoolbox".to_owned(),
    }
}

/// Refuses a program with GPL, LGPL 3 or non-free parts: LivePresenter may ship only LGPL 2.1.
fn lgpl_program(program: &Path) -> Result<()> {
    let licence = text(program, &["-hide_banner", "-L"])?;
    let buildconf = text(program, &["-hide_banner", "-buildconf"])?;
    if !licence
        .split_whitespace()
        .collect::<Vec<_>>()
        .join(" ")
        .contains("GNU Lesser General Public License")
    {
        bail!(
            "{} isn't licensed under the LGPL; use LivePresenter's own FFmpeg build",
            program.display()
        );
    }
    for part in ["--enable-gpl", "--enable-nonfree", "--enable-version3"] {
        if buildconf.contains(part) {
            bail!(
                "{} was built with {part}, so LivePresenter can't use it; use LivePresenter's own LGPL build",
                program.display()
            );
        }
    }
    Ok(())
}

fn text(program: &Path, args: &[&str]) -> Result<String> {
    let mut command = quiet(program);
    command.args(args);
    let output = run(command, PROBE_WITHIN, PROBE_MAX_BYTES)?;
    Ok(String::from_utf8_lossy(&output).into_owned())
}

#[derive(Deserialize)]
struct Report {
    #[serde(default)]
    streams: Vec<Stream>,
    #[serde(default)]
    format: Format,
}

#[derive(Deserialize)]
struct Stream {
    codec_type: Option<String>,
    codec_name: Option<String>,
    width: Option<u32>,
    height: Option<u32>,
    avg_frame_rate: Option<String>,
    nb_frames: Option<String>,
    sample_aspect_ratio: Option<String>,
    field_order: Option<String>,
    color_space: Option<String>,
    color_transfer: Option<String>,
    disposition: Option<Disposition>,
}

#[derive(Deserialize)]
struct Disposition {
    #[serde(default)]
    attached_pic: u8,
}

#[derive(Deserialize)]
struct FrameReport {
    #[serde(default)]
    frames: Vec<Frame>,
}

#[derive(Deserialize)]
struct Frame {
    #[serde(default)]
    side_data_list: Vec<SideData>,
}

#[derive(Deserialize)]
struct SideData {
    rotation: Option<i64>,
}

#[derive(Deserialize, Default)]
struct Format {
    format_name: Option<String>,
    duration: Option<String>,
}

/// How wide the picture is once its pixels are square, as a screen's are.
fn square_width(stream: &Stream, width: u32) -> u32 {
    stream
        .sample_aspect_ratio
        .as_deref()
        .and_then(|shape| ratio(shape, ':'))
        .and_then(|(num, den)| {
            let square = (u64::from(width) * u64::from(num)).div_ceil(u64::from(den));
            u32::try_from(square).ok()
        })
        .map_or(width, |square| square.clamp(1, MAX_SIDE))
}

fn ratio(text: &str, between: char) -> Option<(u32, u32)> {
    let (num, den) = text.split_once(between)?;
    let (num, den) = (num.parse().ok()?, den.parse().ok()?);
    (num > 0 && den > 0).then_some((num, den))
}

/// Options for reading one untrusted local file: nothing but `file:`, a short list of containers
/// and codecs, and a cap on a picture's pixels.
fn input_options() -> [&'static str; 8] {
    [
        "-protocol_whitelist",
        "file",
        "-format_whitelist",
        FORMATS,
        "-codec_whitelist",
        CODECS,
        "-max_pixels",
        MAX_PIXELS,
    ]
}

/// One channel of the first sound stream, counting from 1, as 16 kHz mono 16-bit samples on
/// standard output.
fn voice_output(command: &mut Command, channel: u16) {
    command
        .args(["-map", "0:a:0", "-af"])
        .arg(format!(
            "pan=mono|c0=c{},aresample={}",
            channel.saturating_sub(1),
            crate::singer::RATE
        ))
        .args(["-f", "s16le", "-acodec", "pcm_s16le", "pipe:1"]);
}

/// A live picture fitted inside `width` x `height` and bordered in black to fill it, as RGBA
/// frames on standard output.
fn live_output(command: &mut Command, width: u32, height: u32) {
    command
        .args(["-map", "0:v:0", "-vf"])
        .arg(format!(
            "scale={width}:{height}:force_original_aspect_ratio=decrease:flags=bilinear,pad={width}:{height}:(ow-iw)/2:(oh-ih)/2,format=rgba"
        ))
        .args(["-fps_mode", "passthrough", "-f", "rawvideo", "pipe:1"]);
}

/// The filters that mirror a picture left to right when `flip` and then turn it by `rotation`,
/// each followed by a comma.
fn turn_filters(rotation: Rotation, flip: bool) -> String {
    let flip = if flip { "hflip," } else { "" };
    let turn = match rotation {
        Rotation::None => "",
        Rotation::Right => "transpose=clock,",
        Rotation::Half => "hflip,vflip,",
        Rotation::Left => "transpose=cclock,",
    };
    format!("{flip}{turn}")
}

/// Ends the output at `until` in the file, for a decode that started `from` a point in it.
fn played_until(command: &mut Command, from: Duration, until: Option<Duration>) {
    if let Some(until) = until {
        command
            .arg("-t")
            .arg(format!("{:.3}", until.saturating_sub(from).as_secs_f64()));
    }
}

/// A `file:` URL, so a name is never read as another protocol or an option.
fn file_url(file: &Path) -> Result<String> {
    let path = file
        .to_str()
        .filter(|path| path.starts_with('/'))
        .ok_or_else(|| anyhow!("{} isn't an absolute UTF-8 path", file.display()))?;
    Ok(format!("file:{path}"))
}

/// A command with an empty environment and no standard input.
fn quiet(program: &Path) -> Command {
    let mut command = Command::new(program);
    command
        .env_clear()
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped());
    command
}

/// Runs `command` to the end and returns its standard output, killing it once it overruns
/// `within` or writes more than `max_bytes`.
fn run(command: Command, within: Duration, max_bytes: u64) -> Result<Vec<u8>> {
    let (status, stdout, stderr) = finish(command, within, max_bytes)?;
    if stdout.len() as u64 > max_bytes {
        bail!("FFmpeg wrote more than expected");
    }
    if !status.success() {
        let log = String::from_utf8_lossy(&stderr);
        tracing::warn!(log = %log.trim(), "FFmpeg refused a file");
        bail!("FFmpeg couldn't read it");
    }
    Ok(stdout)
}

/// Runs `command` to the end, killing it once it overruns `within`, and returns how it ended with
/// up to `max_bytes` and one more of its standard output and the start of its log.
pub(crate) fn finish(
    command: Command,
    within: Duration,
    max_bytes: u64,
) -> Result<(std::process::ExitStatus, Vec<u8>, Vec<u8>)> {
    finish_named("FFmpeg", command, within, max_bytes)
}

pub(crate) fn finish_named(
    program: &'static str,
    mut command: Command,
    within: Duration,
    max_bytes: u64,
) -> Result<(std::process::ExitStatus, Vec<u8>, Vec<u8>)> {
    let started = Instant::now();
    let deadline = started + within;
    let mut child = command
        .spawn()
        .with_context(|| format!("starting {program}"))?;
    let stdout = child.stdout.take();
    let stderr = child.stderr.take();
    let (out_tx, out_rx) = mpsc::channel();
    std::thread::spawn(move || {
        let mut bytes = Vec::new();
        if let Some(stdout) = stdout {
            let _ = stdout.take(max_bytes + 1).read_to_end(&mut bytes);
        }
        let _ = out_tx.send(bytes);
    });
    let (err_tx, err_rx) = mpsc::channel();
    std::thread::spawn(move || {
        let mut bytes = Vec::new();
        if let Some(stderr) = stderr {
            let _ = stderr.take(LOG_MAX_BYTES).read_to_end(&mut bytes);
        }
        let _ = err_tx.send(bytes);
    });
    let status = wait(
        &mut child,
        deadline.saturating_duration_since(Instant::now()),
    );
    let left = deadline.saturating_duration_since(Instant::now());
    let stdout = out_rx.recv_timeout(left).ok();
    let stderr = err_rx
        .recv_timeout(deadline.saturating_duration_since(Instant::now()))
        .unwrap_or_default();
    let Some(stdout) = stdout else {
        bail!("{}", overrun(program, started.elapsed()));
    };
    Ok((status?, stdout, stderr))
}

fn overrun(program: &str, waited: Duration) -> String {
    let tenths = waited.as_millis().div_ceil(100);
    if tenths.is_multiple_of(10) {
        format!("{program} didn't answer within {} s", tenths / 10)
    } else {
        format!(
            "{program} didn't answer within {}.{} s",
            tenths / 10,
            tenths % 10
        )
    }
}

/// Reads all a running FFmpeg logs, so it never waits to log more, and gives the first line once
/// it ends: the lines after it say less, such as only that the input couldn't be opened.
pub(crate) fn complaint(log: std::process::ChildStderr) -> std::thread::JoinHandle<Option<String>> {
    std::thread::spawn(move || {
        let mut first = None;
        for line in BufReader::new(log).split(b'\n').map_while(Result::ok) {
            let line = String::from_utf8_lossy(&line);
            let said = line
                .rsplit_once("] ")
                .map_or(&*line, |(_, said)| said)
                .trim();
            if first.is_none() && !said.is_empty() {
                first = Some(said.to_owned());
            }
        }
        first
    })
}

pub(crate) fn wait(child: &mut Child, within: Duration) -> Result<std::process::ExitStatus> {
    let started = Instant::now();
    let deadline = started + within;
    loop {
        if let Some(status) = child.try_wait().context("waiting for FFmpeg")? {
            return Ok(status);
        }
        if Instant::now() >= deadline {
            let _ = child.kill();
            let _ = child.wait();
            bail!("{}", overrun("FFmpeg", started.elapsed()));
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}
