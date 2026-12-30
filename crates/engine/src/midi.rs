//! MIDI from every device on this Mac: each note on and program change is handed to the API,
//! which runs the macro a trigger names, or ProPresenter's MIDI Map for a note none takes
//! (`server::midi_routes`).

use std::sync::{Mutex, PoisonError};

use livepresenter_api::library::{Cue, PlaylistId, PlaylistPlace};
use livepresenter_api::midi::{MidiHeard, MidiKind};
use tokio::sync::mpsc::UnboundedSender;

/// A note on or program change, and the device it came from.
#[derive(Debug, Clone)]
pub struct Heard {
    pub device: String,
    pub kind: MidiKind,
    /// 1 to 16.
    pub channel: u8,
    pub number: u8,
    /// A note's velocity, 1 to 127; 0 for a program change.
    pub velocity: u8,
}

/// What ProPresenter's Select Playlist and Select Item last picked: an item with its cue, so it is
/// found again once the playlist is changed.
#[derive(Debug, Clone, Default)]
pub enum Picked {
    #[default]
    Nothing,
    Playlist(PlaylistId),
    Item(PlaylistPlace, Cue),
}

/// The MIDI devices this Mac has now, the last message heard, and the playlist and item
/// ProPresenter's MIDI Map last picked.
#[derive(Debug, Default)]
pub struct Seen {
    devices: Mutex<Vec<String>>,
    heard: Mutex<Option<MidiHeard>>,
    cue: Mutex<Option<MidiHeard>>,
    picked: Mutex<Picked>,
}

impl Seen {
    pub fn devices(&self) -> Vec<String> {
        self.devices
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    pub fn heard(&self) -> Option<MidiHeard> {
        self.heard
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    /// The last note ProPresenter's MIDI Map ran.
    pub fn cue(&self) -> Option<MidiHeard> {
        self.cue
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    pub fn hear(&self, heard: MidiHeard) {
        if heard.propresenter.is_some() {
            *self.cue.lock().unwrap_or_else(PoisonError::into_inner) = Some(heard.clone());
        }
        *self.heard.lock().unwrap_or_else(PoisonError::into_inner) = Some(heard);
    }

    /// The playlist and the item in it the MIDI Map's Select Playlist and Select Item picked.
    pub fn picked(&self) -> Picked {
        self.picked
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    pub fn pick(&self, picked: Picked) {
        *self.picked.lock().unwrap_or_else(PoisonError::into_inner) = picked;
    }

    #[cfg_attr(not(target_os = "macos"), allow(dead_code))]
    fn found(&self, devices: Vec<String>) {
        *self.devices.lock().unwrap_or_else(PoisonError::into_inner) = devices;
    }
}

/// The one MIDI device the engine lists and hears, by its name, in place of every device on the
/// Mac: a loop names its made-up device, so a note from a real one never reaches it. Unset, as the
/// app starts it, the engine hears every device.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
pub const DEVICE_ENV: &str = "LIVEPRESENTER_MIDI_DEVICE";

/// A MIDI 1.0 channel voice message as one universal MIDI packet word: its kind, channel (1 to
/// 16), number and velocity (0 for a program change), when it is a note on or a program change.
#[cfg_attr(not(target_os = "macos"), allow(dead_code))]
fn decoded(word: u32) -> Option<(MidiKind, u8, u8, u8)> {
    let [kind_group, status, first, second] = word.to_be_bytes();
    if kind_group >> 4 != 2 {
        return None;
    }
    let channel = (status & 0x0f) + 1;
    match status & 0xf0 {
        0x90 if second & 0x7f > 0 => Some((MidiKind::Note, channel, first & 0x7f, second & 0x7f)),
        0xc0 => Some((MidiKind::Program, channel, first & 0x7f, 0)),
        _ => None,
    }
}

/// Listens on a thread of its own, for as long as the engine runs.
#[cfg(target_os = "macos")]
pub fn listen(heard: UnboundedSender<Heard>, seen: std::sync::Arc<Seen>) {
    let spawned = std::thread::Builder::new()
        .name("midi".into())
        .spawn(move || mac::run(&heard, &seen));
    if let Err(error) = spawned {
        tracing::error!(%error, "couldn't start listening for MIDI");
    }
}

#[cfg(not(target_os = "macos"))]
pub fn listen(_heard: UnboundedSender<Heard>, _seen: std::sync::Arc<Seen>) {}

#[cfg(target_os = "macos")]
mod mac {
    use std::collections::HashSet;
    use std::time::{Duration, Instant};

    use core_foundation::base::TCFType;
    use core_foundation::runloop::CFRunLoop;
    use core_foundation::string::CFString;
    use coremidi::{Client, EventList, Protocol, Sources};
    use tokio::sync::mpsc::UnboundedSender;

    use super::{DEVICE_ENV, Heard, Seen, decoded};

    /// How often the devices are listed again, so one plugged in later is heard.
    const RESCAN: Duration = Duration::from_millis(500);

    pub(super) fn run(heard: &UnboundedSender<Heard>, seen: &Seen) {
        let client = match Client::new("LivePresenter") {
            Ok(client) => client,
            Err(status) => {
                tracing::error!(status, "macOS refused a MIDI client, so no MIDI is heard");
                return;
            }
        };
        let sink = heard.clone();
        let port = client.input_port_with_protocol(
            "MIDI in",
            Protocol::Midi10,
            move |events: &EventList, device: &mut String| {
                for packet in events {
                    for &word in packet.data() {
                        if let Some((kind, channel, number, velocity)) = decoded(word) {
                            let _ = sink.send(Heard {
                                device: device.clone(),
                                kind,
                                channel,
                                number,
                                velocity,
                            });
                        }
                    }
                }
            },
        );
        let mut port = match port {
            Ok(port) => port,
            Err(status) => {
                tracing::error!(status, "macOS refused a MIDI input, so no MIDI is heard");
                return;
            }
        };
        // macOS tells a client about devices added after it started through this thread's run
        // loop, so the loop runs between scans; the mode is named by its string, which is safe to
        // build, unlike reading the framework's constant.
        let mode = CFString::from_static_string("kCFRunLoopDefaultMode");
        let only = std::env::var(DEVICE_ENV).ok();
        let mut connected = HashSet::new();
        loop {
            let mut names = Vec::new();
            let mut present = HashSet::new();
            for source in Sources {
                let Some(id) = source.unique_id() else {
                    continue;
                };
                let name = source
                    .display_name()
                    .unwrap_or_else(|| "MIDI device".to_owned());
                if only.as_ref().is_some_and(|only| *only != name) {
                    continue;
                }
                present.insert(id);
                if !connected.contains(&id) {
                    match port.connect_source(&source, name.clone()) {
                        Ok(()) => {
                            connected.insert(id);
                            tracing::info!(device = name, "listening to a MIDI device");
                        }
                        Err(status) => {
                            tracing::warn!(
                                device = name,
                                status,
                                "couldn't listen to a MIDI device"
                            );
                        }
                    }
                }
                names.push(name);
            }
            connected.retain(|id| present.contains(id));
            seen.found(names);
            let started = Instant::now();
            CFRunLoop::run_in_mode(mode.as_concrete_TypeRef(), RESCAN, false);
            if let Some(rest) = RESCAN.checked_sub(started.elapsed()) {
                std::thread::sleep(rest);
            }
        }
    }
}
