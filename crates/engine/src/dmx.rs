use std::net::{SocketAddr, ToSocketAddrs, UdpSocket};
use std::sync::mpsc::{self, Receiver, SyncSender, TrySendError};
use std::sync::{Mutex, PoisonError};
use std::thread;
use std::time::Duration;

use livepresenter_api::dmx::{CHANNELS_MAX, DmxChannel, DmxProtocol, DmxSettings, SendDmx};

const QUEUE_MAX: usize = 32;
const SEND_WITHIN: Duration = Duration::from_millis(200);

pub const HANG_ENV: &str = "LIVEPRESENTER_DMX_HANG";

#[derive(Debug)]
struct Job {
    settings: DmxSettings,
    send: SendDmx,
}

#[derive(Debug)]
pub struct Outbox {
    tx: Mutex<SyncSender<Job>>,
}

impl Default for Outbox {
    fn default() -> Self {
        let (tx, rx) = mpsc::sync_channel(QUEUE_MAX);
        let spawned = thread::Builder::new()
            .name("dmx-out".into())
            .spawn(move || run(&rx));
        if let Err(error) = spawned {
            tracing::error!(%error, "couldn't start sending DMX");
        }
        Self { tx: Mutex::new(tx) }
    }
}

impl Outbox {
    pub fn enqueue(&self, settings: &DmxSettings, send: SendDmx) -> Result<(), String> {
        if let Some(fault) = send.fault() {
            return Err(fault);
        }
        if settings.host.as_ref().or(send.host.as_ref()).is_none() {
            return Err("choose a DMX host first".into());
        }
        match self
            .tx
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .try_send(Job {
                settings: settings.clone(),
                send,
            }) {
            Ok(()) => Ok(()),
            Err(TrySendError::Full(_)) => Err("the DMX output queue is full".into()),
            Err(TrySendError::Disconnected(_)) => Err("DMX send isn't running".into()),
        }
    }

    pub fn offer(&self, settings: &DmxSettings, send: SendDmx) {
        if let Err(why) = self.enqueue(settings, send) {
            tracing::warn!(why, "a slide's DMX send was dropped");
        }
    }
}

fn run(rx: &Receiver<Job>) {
    let mut frame = [0u8; CHANNELS_MAX as usize];
    while let Ok(job) = rx.recv() {
        if let Err(why) = send_one(&mut frame, &job) {
            tracing::warn!(why, "couldn't send DMX");
        }
    }
}

fn send_one(frame: &mut [u8; CHANNELS_MAX as usize], job: &Job) -> Result<(), String> {
    if std::env::var_os(HANG_ENV).is_some() {
        thread::sleep(Duration::from_secs(2));
    }
    for channel in &job.send.channels {
        if let Some(slot) = frame.get_mut(usize::from(channel.channel.saturating_sub(1))) {
            *slot = channel.value;
        }
    }
    let protocol = job
        .send
        .protocol
        .or(job.settings.protocol)
        .unwrap_or(DmxProtocol::Artnet);
    let host = job
        .send
        .host
        .clone()
        .or_else(|| job.settings.host.clone())
        .ok_or_else(|| "choose a DMX host first".to_owned())?;
    let universe = job.send.universe.or(job.settings.universe).unwrap_or(0);
    let port = job
        .send
        .port
        .or(job.settings.port)
        .unwrap_or(match protocol {
            DmxProtocol::Artnet => 6454,
            DmxProtocol::Sacn => 5568,
        });
    let packet = match protocol {
        DmxProtocol::Artnet => artnet(universe, frame),
        DmxProtocol::Sacn => sacn(universe, frame),
    };
    let address = resolve(&host, port)?;
    let socket = UdpSocket::bind("0.0.0.0:0").map_err(|error| error.to_string())?;
    socket
        .set_write_timeout(Some(SEND_WITHIN))
        .map_err(|error| error.to_string())?;
    socket
        .send_to(&packet, address)
        .map_err(|error| error.to_string())?;
    Ok(())
}

fn resolve(host: &str, port: u16) -> Result<SocketAddr, String> {
    (host, port)
        .to_socket_addrs()
        .map_err(|error| error.to_string())?
        .next()
        .ok_or_else(|| format!("no address for {host}"))
}

fn artnet(universe: u16, frame: &[u8; CHANNELS_MAX as usize]) -> Vec<u8> {
    let mut packet = Vec::with_capacity(18 + CHANNELS_MAX as usize);
    packet.extend_from_slice(b"Art-Net\0");
    packet.extend_from_slice(&0x5000u16.to_le_bytes());
    packet.extend_from_slice(&14u16.to_be_bytes());
    packet.push(0);
    packet.push(0);
    packet.extend_from_slice(&universe.to_le_bytes());
    packet.extend_from_slice(&CHANNELS_MAX.to_be_bytes());
    packet.extend_from_slice(frame);
    packet
}

fn put(packet: &mut [u8], at: usize, bytes: &[u8]) {
    if let Some(slot) = packet.get_mut(at..at.saturating_add(bytes.len())) {
        slot.copy_from_slice(bytes);
    }
}

fn sacn(universe: u16, frame: &[u8; CHANNELS_MAX as usize]) -> Vec<u8> {
    let mut packet = vec![0u8; 126 + CHANNELS_MAX as usize];
    put(&mut packet, 0, &0x0010u16.to_be_bytes());
    put(&mut packet, 4, b"ASC-E1.17\0\0\0");
    put(
        &mut packet,
        16,
        &(0x7000 | (110 + CHANNELS_MAX)).to_be_bytes(),
    );
    put(&mut packet, 18, &4u32.to_be_bytes());
    put(&mut packet, 22, b"LivePresenter\0\0\0");
    put(
        &mut packet,
        38,
        &(0x7000 | (88 + CHANNELS_MAX)).to_be_bytes(),
    );
    put(&mut packet, 40, &2u32.to_be_bytes());
    put(&mut packet, 44, b"LivePresenter\0");
    if let Some(priority) = packet.get_mut(108) {
        *priority = 100;
    }
    put(&mut packet, 113, &universe.to_be_bytes());
    put(
        &mut packet,
        115,
        &(0x7000 | (11 + CHANNELS_MAX)).to_be_bytes(),
    );
    if let Some(vector) = packet.get_mut(117) {
        *vector = 0x02;
    }
    if let Some(addr) = packet.get_mut(118) {
        *addr = 0xa1;
    }
    put(&mut packet, 123, &(1 + CHANNELS_MAX).to_be_bytes());
    put(&mut packet, 126, frame);
    packet
}

pub fn look_send(settings: &DmxSettings, id: &str) -> Result<SendDmx, String> {
    let look = settings
        .looks
        .iter()
        .find(|look| look.id.as_str() == id)
        .ok_or_else(|| format!("no lighting look is called {id}"))?;
    Ok(SendDmx {
        protocol: None,
        host: None,
        port: None,
        universe: None,
        channels: look.channels.clone(),
    })
}

pub fn channels_from(channels: &[DmxChannel]) -> SendDmx {
    SendDmx {
        protocol: None,
        host: None,
        port: None,
        universe: None,
        channels: channels.to_vec(),
    }
}
