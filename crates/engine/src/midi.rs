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
    outputs: Mutex<Vec<String>>,
    out: crate::midi_out::Outbox,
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

    pub fn out(&self) -> &crate::midi_out::Outbox {
        &self.out
    }

    pub fn outputs(&self) -> Vec<String> {
        self.outputs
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

    fn found(&self, devices: Vec<String>) {
        *self.devices.lock().unwrap_or_else(PoisonError::into_inner) = devices;
    }

    fn found_outputs(&self, outputs: Vec<String>) {
        *self.outputs.lock().unwrap_or_else(PoisonError::into_inner) = outputs;
    }
}

pub const DEVICE_ENV: &str = "LIVEPRESENTER_MIDI_DEVICE";
pub const IN_ENV: &str = "LIVEPRESENTER_MIDI_IN";

fn decoded(message: &[u8]) -> Option<(MidiKind, u8, u8, u8)> {
    let status = *message.first()?;
    let channel = (status & 0x0f) + 1;
    match status & 0xf0 {
        0x90 => {
            let velocity = *message.get(2)? & 0x7f;
            (velocity > 0).then_some((MidiKind::Note, channel, message.get(1)? & 0x7f, velocity))
        }
        0xc0 => Some((MidiKind::Program, channel, message.get(1)? & 0x7f, 0)),
        _ => None,
    }
}

pub fn listen(heard: UnboundedSender<Heard>, seen: std::sync::Arc<Seen>) {
    let spawned = std::thread::Builder::new()
        .name("midi".into())
        .spawn(move || ports::run(&heard, &seen));
    if let Err(error) = spawned {
        tracing::error!(%error, "couldn't start listening for MIDI");
    }
}

mod ports {
    use std::collections::HashMap;
    use std::fs::File;
    use std::io::{BufRead, BufReader};
    use std::time::Duration;

    use midir::{Ignore, MidiInput, MidiInputConnection};
    use tokio::sync::mpsc::UnboundedSender;

    use super::{DEVICE_ENV, Heard, IN_ENV, Seen, decoded};
    use crate::midi_out;

    const RESCAN: Duration = Duration::from_millis(500);

    pub(super) fn run(heard: &UnboundedSender<Heard>, seen: &Seen) {
        let only = std::env::var(DEVICE_ENV).ok();
        let fake = std::env::var(IN_ENV).ok();
        if let Some(path) = fake.clone() {
            let sink = heard.clone();
            let name = only.clone().unwrap_or_else(|| "MIDI device".to_owned());
            let _ = std::thread::Builder::new()
                .name("midi-fake".into())
                .spawn(move || fake_in(&path, &name, &sink));
        }
        let mut connected: HashMap<String, MidiInputConnection<()>> = HashMap::new();
        loop {
            seen.found_outputs(midi_out::outputs());
            let mut names = Vec::new();
            if fake.is_some()
                && let Some(name) = only
                    .clone()
                    .filter(|name| name != "no MIDI device in loops")
            {
                names.push(name);
            }
            match MidiInput::new("LivePresenter") {
                Ok(mut probe) => {
                    probe.ignore(Ignore::All);
                    for port in probe.ports() {
                        let name = probe
                            .port_name(&port)
                            .unwrap_or_else(|_| "MIDI device".to_owned());
                        if only.as_ref().is_some_and(|only| *only != name) {
                            continue;
                        }
                        if !names.contains(&name) {
                            names.push(name.clone());
                        }
                        if connected.contains_key(&name) {
                            continue;
                        }
                        let Ok(input) = MidiInput::new("LivePresenter") else {
                            continue;
                        };
                        let sink = heard.clone();
                        let device = name.clone();
                        match input.connect(
                            &port,
                            "MIDI in",
                            move |_, message, ()| {
                                if let Some((kind, channel, number, velocity)) = decoded(message) {
                                    let _ = sink.send(Heard {
                                        device: device.clone(),
                                        kind,
                                        channel,
                                        number,
                                        velocity,
                                    });
                                }
                            },
                            (),
                        ) {
                            Ok(connection) => {
                                tracing::info!(device = name, "listening to a MIDI device");
                                connected.insert(name, connection);
                            }
                            Err(error) => {
                                tracing::warn!(device = name, %error, "couldn't listen to a MIDI device");
                            }
                        }
                    }
                }
                Err(error) => {
                    tracing::error!(%error, "MIDI input isn't available");
                }
            }
            connected.retain(|name, _| names.contains(name));
            seen.found(names);
            std::thread::sleep(RESCAN);
        }
    }

    fn fake_in(path: &str, device: &str, heard: &UnboundedSender<Heard>) {
        let mut seen = 0usize;
        loop {
            if let Ok(file) = File::open(path) {
                let lines: Vec<String> =
                    BufReader::new(file).lines().map_while(Result::ok).collect();
                for line in lines.iter().skip(seen) {
                    if let Some(heard_one) = parse_fake(device, line) {
                        let _ = heard.send(heard_one);
                    }
                }
                seen = lines.len();
            }
            std::thread::sleep(Duration::from_millis(50));
        }
    }

    fn parse_fake(device: &str, line: &str) -> Option<Heard> {
        let mut words = line.split_whitespace();
        match words.next()? {
            "note" => Some(Heard {
                device: device.to_owned(),
                kind: livepresenter_api::midi::MidiKind::Note,
                channel: words.next()?.parse().ok()?,
                number: words.next()?.parse().ok()?,
                velocity: words.next()?.parse().ok()?,
            }),
            "program" => Some(Heard {
                device: device.to_owned(),
                kind: livepresenter_api::midi::MidiKind::Program,
                channel: words.next()?.parse().ok()?,
                number: words.next()?.parse().ok()?,
                velocity: 0,
            }),
            _ => None,
        }
    }
}
