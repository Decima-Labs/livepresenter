//! Publishing FFmpeg's FLV to an RTMP or RTMPS server from the engine itself, so the stream key
//! never reaches a command line or a log. When the server is lost it is reached again, waiting
//! longer each time up to 8 seconds, and the picture starts again at the next key frame; frames
//! the network can't take are dropped and counted rather than held up.

use std::collections::HashMap;
use std::io::{self, BufReader, Read, Write};
use std::net::{TcpStream, ToSocketAddrs as _};
use std::sync::atomic::{AtomicBool, AtomicU32, AtomicU64, Ordering::Relaxed};
use std::sync::mpsc::{Receiver, RecvTimeoutError, SyncSender, TrySendError, sync_channel};
use std::sync::{Arc, Mutex, PoisonError};
use std::time::{Duration, Instant};

const WAIT: Duration = Duration::from_secs(10);
const RETRY_FIRST: Duration = Duration::from_secs(1);
const RETRY_MOST: Duration = Duration::from_secs(8);
const CHUNK: u32 = 4096;
/// The largest message the server may send while the stream is set up.
const MESSAGE_MAX: usize = 1 << 20;
/// Tags waiting for the network: about three seconds of picture and sound.
const QUEUE: usize = 240;
const URL_MAX: usize = 512;
const KEY_MAX: usize = 512;
const AUDIO: u8 = 8;
const VIDEO: u8 = 9;
const DATA: u8 = 18;
const COMMAND: u8 = 20;
/// The deepest the server's answers may nest objects; real ones nest one or two.
const DEPTH_MAX: u8 = 16;

/// Where to publish: a server's address and the stream key.
#[derive(Clone)]
pub struct Target {
    tls: bool,
    host: String,
    port: u16,
    app: String,
    tc_url: String,
    key: String,
}

impl std::fmt::Debug for Target {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Target")
            .field("url", &self.tc_url)
            .finish_non_exhaustive()
    }
}

impl Target {
    /// # Errors
    /// Says what is wrong with the address or the key, never quoting the key.
    pub fn parse(url: &str, key: &str) -> Result<Self, String> {
        if url.len() > URL_MAX || url.chars().any(|c| c.is_whitespace() || c.is_control()) {
            return Err(format!(
                "the address must be under {URL_MAX} characters, with no spaces"
            ));
        }
        let (tls, rest, port) = if let Some(rest) = url.strip_prefix("rtmps://") {
            (true, rest, 443)
        } else if let Some(rest) = url.strip_prefix("rtmp://") {
            (false, rest, 1935)
        } else {
            return Err("the address must start with rtmp:// or rtmps://".to_owned());
        };
        let no_app =
            "the address needs the server's app after its name, such as /live2, and no ? or #";
        let (authority, app) = rest.split_once('/').ok_or(no_app)?;
        let app = app.trim_end_matches('/');
        let (host, port) = match authority.split_once(':') {
            Some((host, port)) => (
                host,
                port.parse::<u16>()
                    .ok()
                    .filter(|port| *port > 0)
                    .ok_or("the address's port must be a number from 1 to 65535")?,
            ),
            None => (authority, port),
        };
        let named = |c: char| c.is_ascii_alphanumeric() || c == '.' || c == '-';
        if host.is_empty() || !host.chars().all(named) {
            return Err(
                "the server's name may hold only letters, digits, dots and dashes".to_owned(),
            );
        }
        if app.is_empty() || app.contains(['?', '#']) {
            return Err(no_app.to_owned());
        }
        if key.is_empty() || key.len() > KEY_MAX || !key.chars().all(|c| c.is_ascii_graphic()) {
            return Err(format!(
                "the stream key must be 1 to {KEY_MAX} letters, digits or symbols, with no spaces"
            ));
        }
        let scheme = if tls { "rtmps" } else { "rtmp" };
        Ok(Self {
            tls,
            host: host.to_owned(),
            port,
            app: app.to_owned(),
            tc_url: format!("{scheme}://{authority}/{app}"),
            key: key.to_owned(),
        })
    }

    /// `text` with the key taken out, for a server's words that may quote it.
    fn scrub(&self, text: &str) -> String {
        text.replace(&self.key, "(the stream key)")
    }
}

/// How the stream is going, read by the status while the publisher writes it.
#[derive(Debug, Default)]
pub struct Health {
    pub live: AtomicBool,
    pub was_live: AtomicBool,
    pub kbps: AtomicU32,
    pub dropped: AtomicU64,
    pub reconnects: AtomicU64,
    pub problem: Mutex<Option<String>>,
}

impl Health {
    pub fn problem(&self) -> Option<String> {
        self.problem
            .lock()
            .unwrap_or_else(PoisonError::into_inner)
            .clone()
    }

    fn says(&self, problem: Option<String>) {
        *self.problem.lock().unwrap_or_else(PoisonError::into_inner) = problem;
    }
}

/// One FLV tag: its kind, time in milliseconds and body.
#[derive(Debug, Clone)]
struct Tag {
    kind: u8,
    time: u32,
    body: Vec<u8>,
}

impl Tag {
    fn key(&self) -> bool {
        self.kind == VIDEO && self.body.first().is_some_and(|first| first >> 4 == 1)
    }

    /// The stream's description or a codec's setup, which the server needs before any frame.
    fn header(&self) -> bool {
        self.kind == DATA || (matches!(self.kind, AUDIO | VIDEO) && self.body.get(1) == Some(&0))
    }

    fn frame(&self) -> bool {
        self.kind == VIDEO && !self.header()
    }
}

/// Publishes the FLV `flv` gives to `target` until it ends, reaching the server again when lost.
pub fn publish(target: &Target, flv: impl Read + Send + 'static, health: &Arc<Health>) {
    let (tx, rx) = sync_channel(QUEUE);
    let reading = Arc::clone(health);
    let reader = std::thread::Builder::new()
        .name("stream-read".into())
        .spawn(move || read_tags(BufReader::new(flv), &tx, &reading));
    if let Err(error) = reader {
        health.says(Some(format!("no thread to read the stream on: {error}")));
        return;
    }
    let mut headers: Vec<Tag> = Vec::new();
    let mut retry = RETRY_FIRST;
    loop {
        match Session::open(target) {
            Ok(mut session) => {
                retry = RETRY_FIRST;
                if health.was_live.swap(true, Relaxed) {
                    health.reconnects.fetch_add(1, Relaxed);
                }
                health.live.store(true, Relaxed);
                health.says(None);
                let lost = session.send_all(&rx, &mut headers, health);
                health.live.store(false, Relaxed);
                health.kbps.store(0, Relaxed);
                let Some(lost) = lost else {
                    return;
                };
                tracing::warn!(url = %target.tc_url, why = %target.scrub(&lost), "the stream's server was lost");
                health.says(Some(target.scrub(&lost)));
            }
            Err(why) => {
                tracing::warn!(url = %target.tc_url, why = %target.scrub(&why), "the stream's server couldn't be reached");
                health.says(Some(target.scrub(&why)));
            }
        }
        if !drain(&rx, retry, &mut headers, health) {
            return;
        }
        retry = (retry * 2).min(RETRY_MOST);
    }
}

/// Reads FFmpeg's tags into the queue, dropping frames up to the next key frame when it's full.
fn read_tags(mut flv: impl Read, tx: &SyncSender<Tag>, health: &Health) {
    let mut start = [0u8; 13];
    if flv.read_exact(&mut start).is_err() || !start.starts_with(b"FLV") {
        return;
    }
    let mut skipping = false;
    loop {
        let mut head = [0u8; 11];
        if flv.read_exact(&mut head).is_err() {
            return;
        }
        let size = usize::from(head[1]) << 16 | usize::from(head[2]) << 8 | usize::from(head[3]);
        let mut body = vec![0; size + 4];
        if flv.read_exact(&mut body).is_err() {
            return;
        }
        body.truncate(size);
        let tag = Tag {
            kind: head[0] & 0x1f,
            time: u32::from_be_bytes([head[7], head[4], head[5], head[6]]),
            body,
        };
        if tag.frame() {
            skipping &= !tag.key();
            if skipping {
                health.dropped.fetch_add(1, Relaxed);
                continue;
            }
        }
        match tx.try_send(tag) {
            Ok(()) => {}
            Err(TrySendError::Full(tag)) if tag.header() => {
                if tx.send(tag).is_err() {
                    return;
                }
            }
            Err(TrySendError::Full(tag)) => {
                if tag.kind == VIDEO {
                    health.dropped.fetch_add(1, Relaxed);
                    skipping = true;
                }
            }
            Err(TrySendError::Disconnected(_)) => return,
        }
    }
}

/// Waits `time` before reaching the server again, dropping what comes; false once FFmpeg ends.
fn drain(rx: &Receiver<Tag>, time: Duration, headers: &mut Vec<Tag>, health: &Health) -> bool {
    let until = Instant::now() + time;
    loop {
        match rx.recv_timeout(until.saturating_duration_since(Instant::now())) {
            Ok(tag) if tag.header() => keep(headers, tag),
            Ok(tag) if tag.kind == VIDEO => _ = health.dropped.fetch_add(1, Relaxed),
            Ok(_) => {}
            Err(RecvTimeoutError::Timeout) => return true,
            Err(RecvTimeoutError::Disconnected) => return false,
        }
    }
}

fn keep(headers: &mut Vec<Tag>, tag: Tag) {
    headers.retain(|kept| kept.kind != tag.kind);
    headers.push(tag);
}

trait Wire: Read + Write + Send {}
impl<T: Read + Write + Send> Wire for T {}

struct Session {
    wire: Box<dyn Wire>,
    incoming: Incoming,
    stream: u32,
    sent: u64,
}

impl Session {
    /// Reaches the server, shakes hands and asks to publish under the key.
    fn open(target: &Target) -> Result<Self, String> {
        let mut wire = connect(target)?;
        handshake(&mut wire).map_err(|error| format!("the server didn't shake hands: {error}"))?;
        let mut session = Self {
            wire,
            incoming: Incoming::default(),
            stream: 0,
            sent: 0,
        };
        session
            .message(2, 1, 0, 0, &CHUNK.to_be_bytes())
            .map_err(|error| format!("the server was lost while setting up: {error}"))?;
        let text = |text: &str| Amf::Str(text.to_owned());
        let connect = Amf::Obj(vec![
            ("app".to_owned(), text(&target.app)),
            ("type".to_owned(), text("nonprivate")),
            ("flashVer".to_owned(), text("FMLE/3.0")),
            ("tcUrl".to_owned(), text(&target.tc_url)),
        ]);
        session.command(0, "connect", 1.0, &[connect])?;
        session.answer(|name, txn, _| (name == "_result" && is(txn, 1.0)).then_some(Ok(())))?;
        let key = text(&target.key);
        session.command(0, "releaseStream", 2.0, &[Amf::Null, key.clone()])?;
        session.command(0, "FCPublish", 3.0, &[Amf::Null, key.clone()])?;
        session.command(0, "createStream", 4.0, &[Amf::Null])?;
        session.stream = session.answer(|name, txn, args| {
            (name == "_result" && is(txn, 4.0)).then(|| {
                args.iter()
                    .find_map(Amf::stream_id)
                    .ok_or_else(|| "the server made no stream to publish on".to_owned())
            })
        })?;
        let stream = session.stream;
        session.command(stream, "publish", 5.0, &[Amf::Null, key, text("live")])?;
        session.answer(|name, _, args| {
            (name == "onStatus" && describe(args).starts_with("NetStream.Publish.Start"))
                .then_some(Ok(()))
        })?;
        Ok(session)
    }

    /// Sends the headers, then each tag as it comes; says why it stopped, or None once FFmpeg ends.
    fn send_all(
        &mut self,
        rx: &Receiver<Tag>,
        headers: &mut Vec<Tag>,
        health: &Health,
    ) -> Option<String> {
        for tag in headers.iter() {
            if let Err(error) = self.tag(tag) {
                return Some(format!("the server was lost: {error}"));
            }
        }
        let mut skipping = !headers.is_empty();
        let mut counted = (Instant::now(), self.sent);
        loop {
            let next = rx.recv_timeout(Duration::from_secs(1));
            let elapsed = counted.0.elapsed();
            if elapsed >= Duration::from_secs(1) {
                let bits = (self.sent - counted.1) * 8;
                let kbps = u128::from(bits) / elapsed.as_millis().max(1);
                health
                    .kbps
                    .store(u32::try_from(kbps).unwrap_or(u32::MAX), Relaxed);
                counted = (Instant::now(), self.sent);
            }
            let tag = match next {
                Ok(tag) => tag,
                Err(RecvTimeoutError::Timeout) => continue,
                Err(RecvTimeoutError::Disconnected) => return None,
            };
            if tag.header() {
                keep(headers, tag.clone());
            } else if tag.frame() {
                skipping &= !tag.key();
                if skipping {
                    health.dropped.fetch_add(1, Relaxed);
                    continue;
                }
            }
            if let Err(error) = self.tag(&tag) {
                return Some(format!("the server was lost: {error}"));
            }
        }
    }

    fn tag(&mut self, tag: &Tag) -> io::Result<()> {
        match tag.kind {
            AUDIO => self.message(4, AUDIO, self.stream, tag.time, &tag.body),
            VIDEO => self.message(6, VIDEO, self.stream, tag.time, &tag.body),
            DATA => {
                let mut body = Vec::with_capacity(tag.body.len() + 16);
                put(&mut body, &Amf::Str("@setDataFrame".to_owned()));
                body.extend_from_slice(&tag.body);
                self.message(8, DATA, self.stream, tag.time, &body)
            }
            _ => Ok(()),
        }
    }

    fn command(&mut self, stream: u32, name: &str, txn: f64, args: &[Amf]) -> Result<(), String> {
        let mut body = Vec::new();
        put(&mut body, &Amf::Str(name.to_owned()));
        put(&mut body, &Amf::Num(txn));
        for arg in args {
            put(&mut body, arg);
        }
        self.message(if stream == 0 { 3 } else { 8 }, COMMAND, stream, 0, &body)
            .map_err(|error| format!("the server was lost while setting up: {error}"))
    }

    /// One message, in chunks under a full header each time.
    fn message(
        &mut self,
        chunk_stream: u8,
        kind: u8,
        stream: u32,
        time: u32,
        body: &[u8],
    ) -> io::Result<()> {
        let extended = time >= 0xFF_FFFF;
        let length = u32::try_from(body.len()).map_err(io::Error::other)?;
        let mut out = Vec::with_capacity(body.len() + 16 + body.len() / 512);
        out.push(chunk_stream);
        out.extend_from_slice(&time.min(0xFF_FFFF).to_be_bytes()[1..]);
        out.extend_from_slice(&length.to_be_bytes()[1..]);
        out.push(kind);
        out.extend_from_slice(&stream.to_le_bytes());
        for (n, piece) in body.chunks(CHUNK as usize).enumerate() {
            if n > 0 {
                out.push(0xC0 | chunk_stream);
            }
            if extended {
                out.extend_from_slice(&time.to_be_bytes());
            }
            out.extend_from_slice(piece);
        }
        self.wire.write_all(&out)?;
        self.sent += out.len() as u64;
        Ok(())
    }

    /// Reads what the server says until `want` takes it, or it refuses.
    fn answer<T>(
        &mut self,
        mut want: impl FnMut(&str, f64, &[Amf]) -> Option<Result<T, String>>,
    ) -> Result<T, String> {
        let deadline = Instant::now() + WAIT;
        while Instant::now() < deadline {
            let (kind, body) = self
                .incoming
                .next(&mut self.wire)
                .map_err(|error| format!("the server stopped answering: {error}"))?;
            if kind != COMMAND {
                continue;
            }
            let mut rest = body.as_slice();
            let (Some(Amf::Str(name)), Some(Amf::Num(txn))) = (take(&mut rest), take(&mut rest))
            else {
                continue;
            };
            let args: Vec<Amf> = std::iter::from_fn(|| take(&mut rest)).collect();
            let level = args
                .iter()
                .find_map(|arg| arg.field("level").and_then(Amf::text));
            if name == "_error" || level == Some("error") {
                return Err(format!(
                    "the server refused the stream: {}",
                    describe(&args)
                ));
            }
            if let Some(found) = want(&name, txn, &args) {
                return found;
            }
        }
        Err("the server didn't answer in time".to_owned())
    }
}

fn is(txn: f64, n: f64) -> bool {
    (txn - n).abs() < 0.5
}

fn describe(args: &[Amf]) -> String {
    args.iter()
        .find_map(|arg| {
            let code = arg.field("code").and_then(Amf::text)?;
            let what = arg.field("description").and_then(Amf::text).unwrap_or("");
            Some(format!("{code} {what}").trim().to_owned())
        })
        .unwrap_or_else(|| "no reason given".to_owned())
}

fn connect(target: &Target) -> Result<Box<dyn Wire>, String> {
    let host = &target.host;
    let address = (host.as_str(), target.port)
        .to_socket_addrs()
        .map_err(|error| format!("{host} couldn't be found: {error}"))?
        .next()
        .ok_or_else(|| format!("{host} couldn't be found"))?;
    let tcp = TcpStream::connect_timeout(&address, WAIT)
        .map_err(|error| format!("{host} couldn't be reached: {error}"))?;
    let _ = tcp.set_nodelay(true);
    tcp.set_read_timeout(Some(WAIT))
        .and_then(|()| tcp.set_write_timeout(Some(WAIT)))
        .map_err(|error| format!("{host} couldn't be reached: {error}"))?;
    if !target.tls {
        return Ok(Box::new(tcp));
    }
    let tls = native_tls::TlsConnector::new()
        .map_err(|error| format!("no secure connection could be made: {error}"))?;
    match tls.connect(host, tcp) {
        Ok(secure) => Ok(Box::new(secure)),
        Err(error) => Err(format!("{host} refused a secure connection: {error}")),
    }
}

fn handshake(wire: &mut dyn Wire) -> io::Result<()> {
    let mut random = [0u8; 1528];
    getrandom::fill(&mut random).map_err(|error| io::Error::other(error.to_string()))?;
    let hello: Vec<u8> = [3u8].into_iter().chain([0u8; 8]).chain(random).collect();
    wire.write_all(&hello)?;
    wire.flush()?;
    let mut reply = vec![0u8; 1 + 1536 * 2];
    wire.read_exact(&mut reply)?;
    wire.write_all(reply.get(1..1537).unwrap_or_default())?;
    wire.flush()
}

/// Messages from the server, put back together from its chunks.
#[derive(Default)]
struct Incoming {
    chunk: Option<usize>,
    heads: HashMap<u32, Head>,
}

#[derive(Default)]
struct Head {
    length: usize,
    kind: u8,
    extended: bool,
    body: Vec<u8>,
}

impl Incoming {
    fn next(&mut self, wire: &mut dyn Wire) -> io::Result<(u8, Vec<u8>)> {
        loop {
            let [first] = bytes::<1>(wire)?;
            let chunk_stream = match first & 0x3f {
                0 => 64 + u32::from(bytes::<1>(wire)?[0]),
                1 => {
                    let [low, high] = bytes::<2>(wire)?;
                    64 + u32::from(low) + 256 * u32::from(high)
                }
                n => u32::from(n),
            };
            if self.heads.len() > 64 && !self.heads.contains_key(&chunk_stream) {
                return Err(io::Error::other("the server used too many chunk streams"));
            }
            let head = self.heads.entry(chunk_stream).or_default();
            let form = first >> 6;
            if form < 3 {
                head.extended = bytes::<3>(wire)? == [0xff; 3];
                if form < 2 {
                    let [a, b, c, kind] = bytes::<4>(wire)?;
                    head.length = usize::from(a) << 16 | usize::from(b) << 8 | usize::from(c);
                    head.kind = kind;
                }
                if form == 0 {
                    bytes::<4>(wire)?;
                }
            }
            if head.extended {
                bytes::<4>(wire)?;
            }
            if head.length > MESSAGE_MAX || head.body.len() > head.length {
                return Err(io::Error::other("the server sent a message too large"));
            }
            let at = head.body.len();
            let want = (head.length - at).min(self.chunk.unwrap_or(128));
            let mut more = vec![0u8; want];
            wire.read_exact(&mut more)?;
            head.body.extend_from_slice(&more);
            if head.body.len() == head.length {
                let body = std::mem::take(&mut head.body);
                if head.kind == 1
                    && let Some(size) = body.first_chunk::<4>()
                {
                    let size = u32::from_be_bytes(*size) & 0x7fff_ffff;
                    self.chunk = Some(
                        usize::try_from(size)
                            .unwrap_or(MESSAGE_MAX)
                            .clamp(1, MESSAGE_MAX),
                    );
                }
                return Ok((head.kind, body));
            }
        }
    }
}

fn bytes<const N: usize>(wire: &mut dyn Wire) -> io::Result<[u8; N]> {
    let mut out = [0u8; N];
    wire.read_exact(&mut out)?;
    Ok(out)
}

/// The few AMF0 values RTMP's commands use.
#[derive(Debug, Clone)]
enum Amf {
    Num(f64),
    Str(String),
    Obj(Vec<(String, Amf)>),
    Null,
}

impl Amf {
    fn field(&self, name: &str) -> Option<&Self> {
        match self {
            Self::Obj(pairs) => pairs
                .iter()
                .find(|(key, _)| key == name)
                .map(|(_, value)| value),
            _ => None,
        }
    }

    fn text(&self) -> Option<&str> {
        if let Self::Str(text) = self {
            Some(text)
        } else {
            None
        }
    }

    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    fn stream_id(&self) -> Option<u32> {
        match self {
            Self::Num(n) if (0.0..=f64::from(u32::MAX)).contains(n) => Some(n.round() as u32),
            _ => None,
        }
    }
}

fn put(out: &mut Vec<u8>, value: &Amf) {
    match value {
        Amf::Num(n) => {
            out.push(0);
            out.extend_from_slice(&n.to_be_bytes());
        }
        Amf::Str(text) => {
            out.push(2);
            put_name(out, text);
        }
        Amf::Obj(pairs) => {
            out.push(3);
            for (name, value) in pairs {
                put_name(out, name);
                put(out, value);
            }
            out.extend_from_slice(&[0, 0, 9]);
        }
        Amf::Null => out.push(5),
    }
}

fn put_name(out: &mut Vec<u8>, text: &str) {
    let length = u16::try_from(text.len()).unwrap_or(u16::MAX);
    out.extend_from_slice(&length.to_be_bytes());
    out.extend(text.bytes().take(usize::from(length)));
}

fn take(bytes: &mut &[u8]) -> Option<Amf> {
    take_within(bytes, DEPTH_MAX)
}

/// One value nested no more than `depth` objects deep, so a hostile server can't exhaust the stack.
fn take_within(bytes: &mut &[u8], depth: u8) -> Option<Amf> {
    let (&kind, rest) = bytes.split_first()?;
    *bytes = rest;
    Some(match kind {
        0 => Amf::Num(f64::from_be_bytes(take_n::<8>(bytes)?)),
        1 => Amf::Num(f64::from(take_n::<1>(bytes)?[0])),
        2 => Amf::Str(take_name(bytes)?),
        3 | 8 => {
            let inner = depth.checked_sub(1)?;
            if kind == 8 {
                take_n::<4>(bytes)?;
            }
            let mut pairs = Vec::new();
            loop {
                let name = take_name(bytes)?;
                if name.is_empty() && bytes.first() == Some(&9) {
                    *bytes = bytes.get(1..).unwrap_or_default();
                    break Amf::Obj(pairs);
                }
                pairs.push((name, take_within(bytes, inner)?));
            }
        }
        5 | 6 => Amf::Null,
        _ => return None,
    })
}

fn take_n<const N: usize>(bytes: &mut &[u8]) -> Option<[u8; N]> {
    let (head, rest) = bytes.split_first_chunk::<N>()?;
    *bytes = rest;
    Some(*head)
}

fn take_name(bytes: &mut &[u8]) -> Option<String> {
    let length = usize::from(u16::from_be_bytes(take_n::<2>(bytes)?));
    let (head, rest) = bytes.split_at_checked(length)?;
    *bytes = rest;
    Some(String::from_utf8_lossy(head).into_owned())
}
