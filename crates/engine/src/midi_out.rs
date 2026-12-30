use std::fs::OpenOptions;
use std::io::Write;
use std::sync::mpsc::{self, Receiver, SyncSender, TrySendError};
use std::sync::{Mutex, PoisonError};
use std::thread;
use std::time::{Duration, Instant};

use livepresenter_api::midi_send::SendMidi;
use midir::{MidiOutput, MidiOutputConnection};

const QUEUE_MAX: usize = 32;
const SEND_WITHIN: Duration = Duration::from_millis(200);

pub const SINK_ENV: &str = "LIVEPRESENTER_MIDI_SINK";
pub const HANG_ENV: &str = "LIVEPRESENTER_MIDI_HANG";
pub const FAKE_OUT_ENV: &str = "LIVEPRESENTER_MIDI_FAKE_OUT";

#[derive(Debug)]
struct Job {
    device: String,
    bytes: Vec<u8>,
}

#[derive(Debug)]
pub struct Outbox {
    tx: Mutex<SyncSender<Job>>,
}

impl Default for Outbox {
    fn default() -> Self {
        let (tx, rx) = mpsc::sync_channel(QUEUE_MAX);
        let spawned = thread::Builder::new()
            .name("midi-out".into())
            .spawn(move || run(&rx));
        if let Err(error) = spawned {
            tracing::error!(%error, "couldn't start sending MIDI");
        }
        Self { tx: Mutex::new(tx) }
    }
}

impl Outbox {
    pub fn enqueue(&self, send: &SendMidi, fallback: Option<&str>) -> Result<(), String> {
        if let Some(fault) = send.fault() {
            return Err(fault);
        }
        let device = send
            .device
            .clone()
            .or_else(|| fallback.map(str::to_owned))
            .filter(|name| !name.is_empty())
            .ok_or_else(|| "choose a MIDI output first".to_owned())?;
        let bytes = send
            .bytes()
            .ok_or_else(|| "that MIDI message can't be sent".to_owned())?;
        match self
            .tx
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .try_send(Job { device, bytes })
        {
            Ok(()) => Ok(()),
            Err(TrySendError::Full(_)) => Err("the MIDI output queue is full".into()),
            Err(TrySendError::Disconnected(_)) => Err("MIDI send isn't running".into()),
        }
    }

    pub fn offer(&self, send: &SendMidi, fallback: Option<&str>) {
        if let Err(why) = self.enqueue(send, fallback) {
            tracing::warn!(why, "a slide's MIDI send was dropped");
        }
    }
}

fn run(rx: &Receiver<Job>) {
    let mut open: Option<(String, MidiOutputConnection)> = None;
    while let Ok(job) = rx.recv() {
        if let Err(why) = send_one(&mut open, &job) {
            tracing::warn!(device = job.device, why, "couldn't send MIDI");
            open = None;
        }
    }
}

fn send_one(open: &mut Option<(String, MidiOutputConnection)>, job: &Job) -> Result<(), String> {
    if std::env::var_os(HANG_ENV).is_some() {
        thread::sleep(Duration::from_secs(2));
    }
    if let Some(path) = std::env::var_os(SINK_ENV) {
        let mut hex = String::new();
        for byte in &job.bytes {
            use std::fmt::Write as _;
            let _ = write!(hex, "{byte:02x}");
        }
        let line = format!("{} {hex}\n", job.device);
        let mut file = OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
            .map_err(|error| error.to_string())?;
        file.write_all(line.as_bytes())
            .map_err(|error| error.to_string())?;
        return Ok(());
    }
    if open.as_ref().is_none_or(|(name, _)| name != &job.device) {
        *open = Some((job.device.clone(), connect(&job.device)?));
    }
    let started = Instant::now();
    let Some((_, port)) = open.as_mut() else {
        return Err("the MIDI output closed".into());
    };
    port.send(&job.bytes).map_err(|error| error.to_string())?;
    if started.elapsed() > SEND_WITHIN {
        return Err("the MIDI output took too long".into());
    }
    Ok(())
}

fn connect(name: &str) -> Result<MidiOutputConnection, String> {
    let output = MidiOutput::new("LivePresenter").map_err(|error| error.to_string())?;
    let ports = output.ports();
    let port = ports
        .iter()
        .find(|port| output.port_name(port).ok().as_deref() == Some(name))
        .ok_or_else(|| format!("no MIDI output is called {name}"))?;
    output
        .connect(port, "LivePresenter out")
        .map_err(|error| error.to_string())
}

pub fn outputs() -> Vec<String> {
    let mut names = Vec::new();
    if let Some(fake) = std::env::var_os(FAKE_OUT_ENV) {
        names.push(fake.to_string_lossy().into_owned());
    }
    if let Ok(output) = MidiOutput::new("LivePresenter list") {
        for port in output.ports() {
            if let Ok(name) = output.port_name(&port)
                && !names.contains(&name)
            {
                names.push(name);
            }
        }
    }
    names
}
