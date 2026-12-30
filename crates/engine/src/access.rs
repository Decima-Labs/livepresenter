//! Whether macOS lets LivePresenter use the camera and the microphone, and having it ask. Each
//! goes through a child process, the engine's own program started with [`FLAG`]: macOS ends a
//! program that asks when nothing says why it wants them, and that must never be the engine.

use std::path::PathBuf;
use std::process::{Command, ExitCode, Stdio};
use std::sync::atomic::{AtomicU8, Ordering};
use std::time::Duration;

use livepresenter_api::inputs::Access;
use livepresenter_decklink_sys::access::{Answer, Device};

const FLAG: &str = "--device-access";
const ASK: &str = "ask";
const ALLOWED: u8 = 20;
const UNDECIDED: u8 = 21;
const BLOCKED: u8 = 22;
const ANSWER_WITHIN: Duration = Duration::from_secs(5);
const PARENT_EVERY: Duration = Duration::from_millis(250);

const QUIET: u8 = 0;
const ASKING: u8 = 1;
/// macOS wouldn't ask for this copy of the engine, so the device is opened as if allowed and its
/// own failure is the one told.
const CANNOT_ASK: u8 = 2;
static CAMERA: AtomicU8 = AtomicU8::new(QUIET);
static MICROPHONE: AtomicU8 = AtomicU8::new(QUIET);

#[derive(Debug, Clone, Copy, PartialEq, Eq, thiserror::Error)]
pub enum Refused {
    #[error(
        "macOS is blocking the {name}; turn on LivePresenter in System Settings › Privacy & Security › {pane}",
        name = name(*.0),
        pane = names(*.0).1
    )]
    Blocked(Device),
    #[error(
        "macOS is asking whether LivePresenter may use the {}; click Allow on the Mac that runs the screens",
        name(*.0)
    )]
    Asking(Device),
}

/// What a sentence calls the device, and the name of its page in System Settings.
const fn names(device: Device) -> (&'static str, &'static str) {
    match device {
        Device::Camera => ("camera", "Camera"),
        Device::Microphone => ("microphone", "Microphone"),
    }
}

const fn name(device: Device) -> &'static str {
    names(device).0
}

/// The device this process was started to answer for, and whether to have macOS ask first.
pub fn requested() -> Option<(Device, bool)> {
    let mut args = std::env::args_os().skip(1);
    if args.next()? != FLAG {
        return None;
    }
    let wanted = args.next()?;
    let device = [Device::Camera, Device::Microphone]
        .into_iter()
        .find(|device| wanted == name(*device))?;
    Some((device, args.next().is_some_and(|arg| arg == ASK)))
}

/// Answers for the device, for this process to end with.
pub fn serve(device: Device, ask: bool) -> ExitCode {
    if livepresenter_decklink_sys::close_inherited().is_err() {
        return ExitCode::FAILURE;
    }
    if livepresenter_decklink_sys::end_with_parent(PARENT_EVERY).is_err() {
        return ExitCode::FAILURE;
    }
    if ask {
        device.ask();
    }
    ExitCode::from(match device.answer() {
        Answer::Allowed => ALLOWED,
        Answer::Undecided => UNDECIDED,
        Answer::Blocked => BLOCKED,
    })
}

/// What macOS says about `device` now. One it can't answer for counts as allowed.
pub fn status(device: Device) -> Access {
    if let Some(dir) = seam(device) {
        let said = std::fs::read_to_string(dir.join("access")).unwrap_or_default();
        return match said.trim() {
            "blocked" => Access::Blocked,
            "undecided" => Access::Undecided,
            _ => Access::Allowed,
        };
    }
    if headless() || asking(device).load(Ordering::Acquire) == CANNOT_ASK {
        return Access::Allowed;
    }
    let ended = child(device, false)
        .and_then(|command| crate::ffmpeg::finish(command, ANSWER_WITHIN, 0))
        .map(|(ended, _, _)| ended.code());
    match ended {
        Ok(Some(code)) if code == i32::from(BLOCKED) => Access::Blocked,
        Ok(Some(code)) if code == i32::from(UNDECIDED) => Access::Undecided,
        Ok(Some(code)) if code == i32::from(ALLOWED) => Access::Allowed,
        other => {
            tracing::warn!(device = name(device), ?other, "macOS gave no answer");
            Access::Allowed
        }
    }
}

/// Refuses a device macOS doesn't allow, having it ask when nobody has been asked yet.
///
/// # Errors
/// macOS blocks the device, or is asking about it now.
pub fn check(device: Device) -> Result<(), Refused> {
    match status(device) {
        Access::Allowed => Ok(()),
        Access::Blocked => Err(Refused::Blocked(device)),
        Access::Undecided => {
            ask(device);
            Err(Refused::Asking(device))
        }
    }
}

/// Has macOS ask whoever is at the Mac about `device`, unless it is asking already, and doesn't
/// wait for the answer. macOS shows nothing once it has one.
pub fn ask(device: Device) {
    if let Some(dir) = seam(device) {
        let _ = std::fs::write(dir.join("asked"), name(device));
        return;
    }
    let state = asking(device);
    if headless()
        || state
            .compare_exchange(QUIET, ASKING, Ordering::AcqRel, Ordering::Acquire)
            .is_err()
    {
        return;
    }
    tracing::info!(device = name(device), "having macOS ask for access");
    let asked = std::thread::Builder::new()
        .name("device access".into())
        .spawn(move || {
            let ended = child(device, true).and_then(|mut command| Ok(command.status()?.code()));
            let answered = matches!(ended, Ok(Some(code)) if [ALLOWED, BLOCKED].map(i32::from).contains(&code));
            if !answered {
                tracing::warn!(device = name(device), ?ended, "macOS couldn't ask for access");
            }
            state.store(if answered { QUIET } else { CANNOT_ASK }, Ordering::Release);
        });
    if asked.is_err() {
        state.store(QUIET, Ordering::Release);
    }
}

fn child(device: Device, ask: bool) -> anyhow::Result<Command> {
    let mut command = Command::new(std::env::current_exe()?);
    command
        .arg(FLAG)
        .arg(name(device))
        .args(ask.then_some(ASK))
        .env_clear()
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null());
    Ok(command)
}

const fn asking(device: Device) -> &'static AtomicU8 {
    match device {
        Device::Camera => &CAMERA,
        Device::Microphone => &MICROPHONE,
    }
}

/// The loops' stand-in inputs: a file `access` there answers for macOS, and `asked` is written
/// where macOS would have asked.
fn seam(device: Device) -> Option<PathBuf> {
    let inputs = match device {
        Device::Camera => crate::inputs::INPUTS_ENV,
        Device::Microphone => crate::singer::INPUTS_ENV,
    };
    std::env::var_os(inputs).map(PathBuf::from)
}

fn headless() -> bool {
    std::env::var_os(livepresenter_api::HEADLESS_ENV)
        .is_some_and(|value| !value.is_empty() && value != "0")
}
