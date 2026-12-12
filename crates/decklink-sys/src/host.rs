//! The shim runs in a child process, the engine's own program started with [`HOST_FLAG`], so a
//! driver that crashes takes down only the child. The engine reaches it through an unnamed
//! socket pair on the child's stdin and hands it frames through shared memory on its stdout;
//! nothing else can reach either. The engine keeps every check of what the shim says, so the
//! child sends the ABI's raw answers back and is trusted no more than the shim is.

use std::ffi::OsStr;
#[cfg(unix)]
use std::io::{Read, Write};
#[cfg(unix)]
use std::os::fd::{AsRawFd, FromRawFd, OwnedFd};
#[cfg(unix)]
use std::os::unix::net::UnixStream;
use std::path::Path;
#[cfg(unix)]
use std::path::PathBuf;
#[cfg(unix)]
use std::process::{Child, Command, Stdio};
use std::time::Duration;
#[cfg(unix)]
use std::time::Instant;

#[cfg(unix)]
use super::{ERR_OUT_OF_RANGE, ERR_UNSUPPORTED, MAX_HEIGHT, MAX_WIDTH, OK, Shim};
use super::{LoadError, RawEndpoint, RawHealth, RawMode, RawProfile};

pub const HOST_FLAG: &str = "--decklink-host";
/// One frame of the largest size any card sends, in 8-bit BGRA.
#[cfg(unix)]
const FRAME_BYTES: usize = MAX_WIDTH as usize * MAX_HEIGHT as usize * 4;
/// Longer than the engine waits for an answer, so a slow card is reported as slow first.
#[cfg(unix)]
const ANSWER_WITHIN: Duration = Duration::from_secs(20);
#[cfg(unix)]
const LONGEST_WAIT: Duration = Duration::from_secs(300);
#[cfg(unix)]
const REQUEST_BYTES: usize = 48;

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Op {
    Count = 1,
    Get,
    ModeCount,
    ModeGet,
    Start,
    Frame,
    Stop,
    ProfileCount,
    ProfileGet,
    Activate,
    Health,
    Sound,
}

#[cfg(unix)]
impl Op {
    const ALL: [Self; 12] = [
        Self::Count,
        Self::Get,
        Self::ModeCount,
        Self::ModeGet,
        Self::Start,
        Self::Frame,
        Self::Stop,
        Self::ProfileCount,
        Self::ProfileGet,
        Self::Activate,
        Self::Health,
        Self::Sound,
    ];

    /// The bytes of the raw answer that comes with a successful call.
    const fn answer_bytes(self) -> usize {
        match self {
            Self::Get => ENDPOINT_BYTES,
            Self::ModeGet => MODE_BYTES,
            Self::ProfileGet => 8,
            Self::Health => 32,
            _ => 0,
        }
    }
}

/// The driver crashed, hung or broke the protocol, and how many times that has happened.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Crash {
    pub crashes: u32,
    pub retry_in: Duration,
}

impl std::fmt::Display for Crash {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(
            f,
            "the DeckLink driver crashed ({} so far); LivePresenter starts it again in {}s",
            self.crashes,
            self.retry_in.as_millis().div_ceil(1000).max(1)
        )
    }
}

/// The engine's side: the child, started again after a crash once its wait is over. The wait
/// doubles with each crash, so a driver that crashes every time can't spin the CPU.
#[cfg(unix)]
#[derive(Debug)]
pub(crate) struct Host {
    program: PathBuf,
    shim: PathBuf,
    frames: Shared,
    child: Option<(Child, UnixStream)>,
    crashes: u32,
    retry_at: Instant,
}

#[cfg(unix)]
fn allowed(program: &Path, _mac: super::MacOnly) -> &Path {
    program
}

#[cfg(unix)]
impl Host {
    pub(crate) fn start(shim: &Path) -> Result<Self, LoadError> {
        let failed = |why: String| LoadError::Host {
            path: shim.to_path_buf(),
            why,
        };
        let program =
            std::env::current_exe().map_err(|error| failed(format!("has no program: {error}")))?;
        let frames = Shared::create().map_err(failed)?;
        let mut host = Self {
            program,
            shim: shim.to_path_buf(),
            frames,
            child: None,
            crashes: 0,
            retry_at: Instant::now(),
        };
        host.launch()?;
        Ok(host)
    }

    pub(crate) const fn crashes(&self) -> u32 {
        self.crashes
    }

    fn launch(&mut self) -> Result<(), LoadError> {
        let mac = super::mac_only().map_err(|why| LoadError::Host {
            path: self.shim.clone(),
            why: why.to_owned(),
        })?;
        let failed = |why: String| LoadError::Host {
            path: self.shim.clone(),
            why,
        };
        if super::hardened_runtime() {
            let program = super::trusted_path(&self.program)
                .map_err(|error| failed(format!("can't start: {error}")))?;
            super::signer::signed_like_this_process(&program)
                .map_err(|why| failed(format!("can't start its program, as {why}")))?;
        }
        let (ours, theirs) = UnixStream::pair().map_err(|e| failed(e.to_string()))?;
        let frames = self
            .frames
            .fd
            .try_clone()
            .map_err(|e| failed(e.to_string()))?;
        let child = Command::new(allowed(&self.program, mac))
            .arg(HOST_FLAG)
            .arg(&self.shim)
            .stdin(Stdio::from(OwnedFd::from(theirs)))
            .stdout(Stdio::from(frames))
            .stderr(Stdio::inherit())
            .spawn()
            .map_err(|e| failed(format!("couldn't start: {e}")))?;
        let mut running = (child, ours);
        let ready = running
            .1
            .set_read_timeout(Some(ANSWER_WITHIN))
            .and_then(|()| running.1.set_write_timeout(Some(ANSWER_WITHIN)))
            .ok()
            .and_then(|()| answer(&mut running.1));
        match ready {
            Some((OK, _)) => {
                self.child = Some(running);
                Ok(())
            }
            Some((_, said)) => {
                stop(&mut running.0);
                Err(refusal(&self.shim, &said))
            }
            None => {
                stop(&mut running.0);
                Err(failed(format!(
                    "didn't finish loading within {}s",
                    ANSWER_WITHIN.as_secs()
                )))
            }
        }
    }

    pub(crate) fn call(
        &mut self,
        op: Op,
        args: [u64; 5],
        frame: &[u8],
    ) -> Result<(i32, Vec<u8>), Crash> {
        if self.child.is_none() {
            if Instant::now() < self.retry_at {
                return Err(self.crashed());
            }
            if let Err(error) = self.launch() {
                let _ = writeln!(std::io::stderr(), "DeckLink output: {error}");
                return Err(self.crashed());
            }
        }
        if matches!(op, Op::Frame | Op::Sound) {
            let Some(room) = self
                .frames
                .writable()
                .and_then(|room| room.get_mut(..frame.len()))
            else {
                return Ok((ERR_UNSUPPORTED, Vec::new()));
            };
            room.copy_from_slice(frame);
        }
        let exchanged = self.child.as_mut().and_then(|(_, socket)| {
            let mut request = Vec::with_capacity(REQUEST_BYTES);
            request.extend_from_slice(&(op as u64).to_le_bytes());
            for arg in args {
                request.extend_from_slice(&arg.to_le_bytes());
            }
            socket.write_all(&request).ok()?;
            let (code, raw) = answer(socket)?;
            let expected = if code == OK { op.answer_bytes() } else { 0 };
            (raw.len() == expected).then_some((code, raw))
        });
        exchanged.ok_or_else(|| self.crashed())
    }

    fn crashed(&mut self) -> Crash {
        let died = self.child.take().map(|(mut child, _)| stop(&mut child));
        if died.is_some() || Instant::now() >= self.retry_at {
            self.crashes = self.crashes.saturating_add(1);
            let doublings = self.crashes.saturating_sub(1).min(9);
            self.retry_at = Instant::now() + Duration::from_secs(1 << doublings).min(LONGEST_WAIT);
        }
        Crash {
            crashes: self.crashes,
            retry_in: self.retry_at.saturating_duration_since(Instant::now()),
        }
    }
}

#[cfg(unix)]
impl Drop for Host {
    fn drop(&mut self) {
        if let Some((mut child, _)) = self.child.take() {
            stop(&mut child);
        }
    }
}

#[cfg(unix)]
fn stop(child: &mut Child) {
    let _ = child.kill();
    let _ = child.wait();
}

/// A load the child refused, said as the child said it, kept to one plain line.
#[cfg(unix)]
fn refusal(shim: &Path, said: &[u8]) -> LoadError {
    let (missing, text) = said
        .split_first()
        .map_or((false, &[][..]), |(&m, t)| (m == 1, t));
    if missing {
        return LoadError::Missing(shim.to_path_buf());
    }
    let why: String = String::from_utf8_lossy(text)
        .chars()
        .filter(|c| !c.is_control())
        .take(600)
        .collect();
    LoadError::Child(why)
}

/// One answer: a code, then the raw bytes that go with it.
#[cfg(unix)]
fn answer(socket: &mut UnixStream) -> Option<(i32, Vec<u8>)> {
    let mut head = [0_u8; 8];
    socket.read_exact(&mut head).ok()?;
    let (code, size) = head.split_at(4);
    let code = i32::from_le_bytes(code.try_into().ok()?);
    let size = usize::try_from(u32::from_le_bytes(size.try_into().ok()?)).ok()?;
    if size > 1024 {
        return None;
    }
    let mut raw = vec![0; size];
    socket.read_exact(&mut raw).ok()?;
    Some((code, raw))
}

#[cfg(unix)]
fn send(socket: &mut UnixStream, code: i32, raw: &[u8]) -> std::io::Result<()> {
    let size = u32::try_from(raw.len()).unwrap_or(u32::MAX);
    let mut message = Vec::with_capacity(8 + raw.len());
    message.extend_from_slice(&code.to_le_bytes());
    message.extend_from_slice(&size.to_le_bytes());
    message.extend_from_slice(raw);
    socket.write_all(&message)
}

/// Whether the engine asked this process to be the DeckLink host, and for which shim.
#[must_use]
pub fn requested() -> Option<std::ffi::OsString> {
    let mut args = std::env::args_os().skip(1);
    let (Some(flag), Some(shim), None) = (args.next(), args.next(), args.next()) else {
        return None;
    };
    (flag == HOST_FLAG).then_some(shim)
}

/// Runs this process as the DeckLink host for the engine that started it, until the engine
/// closes the socket or goes away.
#[cfg(unix)]
pub fn serve(shim: &OsStr) -> Result<(), String> {
    let path = Path::new(shim);
    let parent = std::os::unix::process::parent_id();
    let mut socket = parents_socket(parent)?;
    let frames = Shared::inherited()?;
    exit_on_fault();
    std::thread::Builder::new()
        .name("orphan-watch".into())
        .spawn(move || {
            while std::os::unix::process::parent_id() == parent {
                std::thread::sleep(Duration::from_secs(1));
            }
            quit_now();
        })
        .map_err(|e| e.to_string())?;
    let mut shim = match Shim::load(path) {
        Ok(shim) => {
            send(&mut socket, OK, &[]).map_err(|e| e.to_string())?;
            shim
        }
        Err(error) => {
            let mut said = vec![u8::from(matches!(error, LoadError::Missing(_)))];
            said.extend_from_slice(error.to_string().as_bytes());
            send(&mut socket, 1, &said).map_err(|e| e.to_string())?;
            return Ok(());
        }
    };
    let mut request = [0_u8; REQUEST_BYTES];
    loop {
        if socket.read_exact(&mut request).is_err() {
            return Ok(());
        }
        let mut words = request
            .as_chunks::<8>()
            .0
            .iter()
            .map(|word| u64::from_le_bytes(*word));
        let op = words.next().unwrap_or(0);
        let mut args = [0_u64; 5];
        for (arg, word) in args.iter_mut().zip(words) {
            *arg = word;
        }
        let (code, raw) = match Op::ALL.into_iter().find(|known| *known as u64 == op) {
            Some(op) => shim
                .call(op, args, frames.readable())
                .unwrap_or((ERR_UNSUPPORTED, Vec::new())),
            None => (ERR_OUT_OF_RANGE, Vec::new()),
        };
        send(&mut socket, code, &raw).map_err(|e| e.to_string())?;
    }
}

/// The socket on stdin, refused unless it is one end of a pair the parent made.
#[cfg(unix)]
#[allow(unsafe_code)]
fn parents_socket(parent: u32) -> Result<UnixStream, String> {
    const SOL_LOCAL: libc::c_int = 0;
    const LOCAL_PEERPID: libc::c_int = 2;
    let mut peer: libc::pid_t = 0;
    let mut size = libc::socklen_t::try_from(size_of::<libc::pid_t>()).unwrap_or(4);
    // SAFETY: `peer` and `size` are live and writable, and size says how much `peer` holds.
    let found = unsafe {
        libc::getsockopt(
            0,
            SOL_LOCAL,
            LOCAL_PEERPID,
            std::ptr::from_mut(&mut peer).cast(),
            &raw mut size,
        )
    };
    if found != 0 || u32::try_from(peer).ok() != Some(parent) {
        return Err("stdin isn't the socket of the engine that started this host".into());
    }
    // SAFETY: fd 0 is an open socket this process owns from here on; nothing else uses fd 0.
    Ok(unsafe { UnixStream::from_raw_fd(0) })
}

/// A driver's fault ends the host at once. Left to macOS, the faulting host stays suspended
/// while the crash reporter writes its report, which can take longer than the engine waits,
/// so the engine would call the crash a shim that isn't answering. A Mach exception handler
/// inherited from whatever started the engine holds the faulting thread the same way before
/// any signal is raised, so the host drops those handlers first.
#[cfg(unix)]
#[allow(unsafe_code)]
fn exit_on_fault() {
    extern "C" fn on_fault(signal: libc::c_int) {
        // SAFETY: _exit is async-signal-safe and ends the process without running anything else.
        unsafe { libc::_exit(128 + signal) }
    }
    #[cfg(target_os = "macos")]
    drop_inherited_exception_handlers();
    let handler: extern "C" fn(libc::c_int) = on_fault;
    for signal in [
        libc::SIGSEGV,
        libc::SIGBUS,
        libc::SIGILL,
        libc::SIGFPE,
        libc::SIGTRAP,
        libc::SIGABRT,
        libc::SIGSYS,
    ] {
        // SAFETY: the handler only calls _exit, so it is safe to run on any thread at any time.
        unsafe { libc::signal(signal, handler as libc::sighandler_t) };
    }
}

#[cfg(target_os = "macos")]
#[allow(unsafe_code)]
fn drop_inherited_exception_handlers() {
    unsafe extern "C" {
        static mach_task_self_: libc::mach_port_t;
        fn task_set_exception_ports(
            task: libc::mach_port_t,
            mask: u32,
            port: libc::mach_port_t,
            behavior: libc::c_int,
            flavor: libc::c_int,
        ) -> libc::c_int;
    }
    const EXCEPTION_DEFAULT: libc::c_int = 1;
    #[cfg(target_arch = "aarch64")]
    const THREAD_STATE_NONE: libc::c_int = 5;
    #[cfg(target_arch = "x86_64")]
    const THREAD_STATE_NONE: libc::c_int = 13;
    const FAULTS: u32 = 1 << 1 | 1 << 2 | 1 << 3 | 1 << 5 | 1 << 6 | 1 << 10;
    // SAFETY: the kernel sets this port before main runs and never changes it.
    let task = unsafe { mach_task_self_ };
    // SAFETY: this only changes where this process's own fault exceptions go. If it fails, the
    // inherited handler stays and a fault is only slower to end the host, so the result is unused.
    let _ =
        unsafe { task_set_exception_ports(task, FAULTS, 0, EXCEPTION_DEFAULT, THREAD_STATE_NONE) };
}

#[cfg(unix)]
#[allow(unsafe_code)]
fn quit_now() -> ! {
    // SAFETY: _exit ends the process at once; a driver stuck in a call can't hold it up.
    unsafe { libc::_exit(0) }
}

/// Shared memory for one frame: unnamed once made, so only the engine and its host hold it.
#[cfg(unix)]
#[derive(Debug)]
struct Shared {
    fd: OwnedFd,
    base: std::ptr::NonNull<u8>,
    writable: bool,
}

// SAFETY: the mapping is plain memory owned by this value; it moves with the Shim to the
// thread that runs it, and only &mut self writes to it.
#[cfg(unix)]
#[allow(unsafe_code)]
unsafe impl Send for Shared {}

#[cfg(unix)]
impl Shared {
    #[allow(unsafe_code)]
    fn create() -> Result<Self, String> {
        let stamp = std::time::SystemTime::now()
            .duration_since(std::time::UNIX_EPOCH)
            .map_or(0, |since| since.subsec_nanos());
        let name = std::ffi::CString::new(format!("/lpdl{}.{stamp}", std::process::id()))
            .map_err(|e| e.to_string())?;
        // SAFETY: `name` is a NUL-terminated string that outlives the call.
        let fd = unsafe {
            libc::shm_open(
                name.as_ptr(),
                libc::O_RDWR | libc::O_CREAT | libc::O_EXCL,
                0o600,
            )
        };
        if fd < 0 {
            return Err(format!(
                "has no shared memory for frames: {}",
                std::io::Error::last_os_error()
            ));
        }
        // SAFETY: shm_open just returned this descriptor and nothing else owns it.
        let fd = unsafe { OwnedFd::from_raw_fd(fd) };
        // SAFETY: sets a flag on the descriptor made above; shm_open takes no O_CLOEXEC on macOS.
        unsafe { libc::fcntl(fd.as_raw_fd(), libc::F_SETFD, libc::FD_CLOEXEC) };
        // SAFETY: `name` is a NUL-terminated string; unlinking leaves only our descriptor.
        unsafe { libc::shm_unlink(name.as_ptr()) };
        let size = libc::off_t::try_from(FRAME_BYTES).map_err(|e| e.to_string())?;
        // SAFETY: `fd` is the shared memory object made above.
        if unsafe { libc::ftruncate(fd.as_raw_fd(), size) } != 0 {
            return Err(format!(
                "couldn't size shared memory for frames: {}",
                std::io::Error::last_os_error()
            ));
        }
        Self::map(fd, true)
    }

    /// The frames the engine shares, on this host's stdout.
    #[allow(unsafe_code)]
    fn inherited() -> Result<Self, String> {
        // SAFETY: fcntl duplicates fd 1 to a new descriptor this process then owns.
        let fd = unsafe { libc::fcntl(1, libc::F_DUPFD_CLOEXEC, 3) };
        if fd < 0 {
            return Err("stdout isn't the engine's shared frames".into());
        }
        // SAFETY: fcntl just returned this descriptor and nothing else owns it.
        let fd = unsafe { OwnedFd::from_raw_fd(fd) };
        let mut stat = std::mem::MaybeUninit::<libc::stat>::uninit();
        // SAFETY: `stat` is writable and the size fstat fills.
        if unsafe { libc::fstat(fd.as_raw_fd(), stat.as_mut_ptr()) } != 0 {
            return Err("stdout isn't the engine's shared frames".into());
        }
        // SAFETY: fstat succeeded, so it filled `stat`.
        let stat = unsafe { stat.assume_init() };
        if usize::try_from(stat.st_size).ok() != Some(FRAME_BYTES) {
            return Err("stdout isn't the engine's shared frames".into());
        }
        Self::map(fd, false)
    }

    #[allow(unsafe_code)]
    fn map(fd: OwnedFd, writable: bool) -> Result<Self, String> {
        let protection = if writable {
            libc::PROT_READ | libc::PROT_WRITE
        } else {
            libc::PROT_READ
        };
        // SAFETY: maps FRAME_BYTES of an object at least that size; the mapping is ours until
        // Drop unmaps it.
        let base = unsafe {
            libc::mmap(
                std::ptr::null_mut(),
                FRAME_BYTES,
                protection,
                libc::MAP_SHARED,
                fd.as_raw_fd(),
                0,
            )
        };
        if base == libc::MAP_FAILED {
            return Err(format!(
                "couldn't map shared memory for frames: {}",
                std::io::Error::last_os_error()
            ));
        }
        let base = std::ptr::NonNull::new(base.cast()).ok_or("mapped shared memory at null")?;
        Ok(Self { fd, base, writable })
    }

    #[allow(unsafe_code)]
    fn readable(&self) -> &[u8] {
        // SAFETY: the mapping holds FRAME_BYTES readable bytes for as long as self lives. The
        // engine writes only while it waits for no answer, so nothing changes during a call.
        unsafe { std::slice::from_raw_parts(self.base.as_ptr(), FRAME_BYTES) }
    }

    #[allow(unsafe_code)]
    fn writable(&mut self) -> Option<&mut [u8]> {
        // SAFETY: a writable mapping holds FRAME_BYTES bytes for as long as self lives, and
        // &mut self makes this the only borrow.
        self.writable
            .then(|| unsafe { std::slice::from_raw_parts_mut(self.base.as_ptr(), FRAME_BYTES) })
    }
}

#[cfg(unix)]
impl Drop for Shared {
    #[allow(unsafe_code)]
    fn drop(&mut self) {
        // SAFETY: unmaps exactly the mapping made in map, which nothing borrows any more.
        unsafe { libc::munmap(self.base.as_ptr().cast(), FRAME_BYTES) };
    }
}

pub(crate) const ENDPOINT_BYTES: usize = 2 * super::NAME_BYTES + 16 + 20;
pub(crate) const MODE_BYTES: usize = super::NAME_BYTES + 16 + 16 + 8;

struct Reader<'a>(&'a [u8]);

impl Reader<'_> {
    fn take<const N: usize>(&mut self) -> Option<[u8; N]> {
        let (head, rest) = self.0.split_first_chunk::<N>()?;
        self.0 = rest;
        Some(*head)
    }
    fn u32(&mut self) -> Option<u32> {
        self.take().map(u32::from_le_bytes)
    }
    fn u64(&mut self) -> Option<u64> {
        self.take().map(u64::from_le_bytes)
    }
    fn i64(&mut self) -> Option<i64> {
        self.take().map(i64::from_le_bytes)
    }
    fn end<T>(&self, value: T) -> Option<T> {
        self.0.is_empty().then_some(value)
    }
}

pub(crate) fn put_endpoint(raw: &RawEndpoint) -> Vec<u8> {
    let mut out = Vec::with_capacity(ENDPOINT_BYTES);
    out.extend_from_slice(&raw.model_name);
    out.extend_from_slice(&raw.display_name);
    for word in [raw.persistent_id, raw.group_id] {
        out.extend_from_slice(&word.to_le_bytes());
    }
    for word in [
        raw.sub_device_index,
        raw.sub_device_count,
        raw.output_connections,
        raw.duplex,
        raw.keying,
    ] {
        out.extend_from_slice(&word.to_le_bytes());
    }
    out
}

pub(crate) fn take_endpoint(bytes: &[u8]) -> Option<RawEndpoint> {
    let mut r = Reader(bytes);
    let raw = RawEndpoint {
        model_name: r.take()?,
        display_name: r.take()?,
        persistent_id: r.u64()?,
        group_id: r.u64()?,
        sub_device_index: r.u32()?,
        sub_device_count: r.u32()?,
        output_connections: r.u32()?,
        duplex: r.u32()?,
        keying: r.u32()?,
    };
    r.end(raw)
}

pub(crate) fn put_mode(raw: &RawMode) -> Vec<u8> {
    let mut out = Vec::with_capacity(MODE_BYTES);
    out.extend_from_slice(&raw.name);
    for word in [raw.display_mode, raw.width, raw.height, raw.flags] {
        out.extend_from_slice(&word.to_le_bytes());
    }
    for word in [raw.frame_duration, raw.time_scale] {
        out.extend_from_slice(&word.to_le_bytes());
    }
    for word in [raw.connections, raw.pixel_formats] {
        out.extend_from_slice(&word.to_le_bytes());
    }
    out
}

pub(crate) fn take_mode(bytes: &[u8]) -> Option<RawMode> {
    let mut r = Reader(bytes);
    let raw = RawMode {
        name: r.take()?,
        display_mode: r.u32()?,
        width: r.u32()?,
        height: r.u32()?,
        flags: r.u32()?,
        frame_duration: r.i64()?,
        time_scale: r.i64()?,
        connections: r.u32()?,
        pixel_formats: r.u32()?,
    };
    r.end(raw)
}

pub(crate) fn put_profile(raw: &RawProfile) -> Vec<u8> {
    [raw.profile_id, raw.active]
        .iter()
        .flat_map(|word| word.to_le_bytes())
        .collect()
}

pub(crate) fn take_profile(bytes: &[u8]) -> Option<RawProfile> {
    let mut r = Reader(bytes);
    let raw = RawProfile {
        profile_id: r.u32()?,
        active: r.u32()?,
    };
    r.end(raw)
}

pub(crate) fn put_health(raw: &RawHealth) -> Vec<u8> {
    let mut out = Vec::with_capacity(32);
    for word in [raw.reference, raw.reference_mode] {
        out.extend_from_slice(&word.to_le_bytes());
    }
    for word in [raw.completed, raw.late, raw.dropped] {
        out.extend_from_slice(&word.to_le_bytes());
    }
    out
}

pub(crate) fn take_health(bytes: &[u8]) -> Option<RawHealth> {
    let mut r = Reader(bytes);
    let raw = RawHealth {
        reference: r.u32()?,
        reference_mode: r.u32()?,
        completed: r.u64()?,
        late: r.u64()?,
        dropped: r.u64()?,
    };
    r.end(raw)
}

/// On Windows the shim never loads, so there is never a host to start or to be.
#[cfg(windows)]
#[derive(Debug)]
pub(crate) struct Host(std::convert::Infallible);

#[cfg(windows)]
impl Host {
    pub(crate) fn start(shim: &Path) -> Result<Self, LoadError> {
        Err(LoadError::Host {
            path: shim.to_path_buf(),
            why: "isn't started on Windows, where DeckLink isn't loaded".to_owned(),
        })
    }

    pub(crate) const fn crashes(&self) -> u32 {
        match self.0 {}
    }

    pub(crate) fn call(
        &mut self,
        _op: Op,
        _args: [u64; 5],
        _frame: &[u8],
    ) -> Result<(i32, Vec<u8>), Crash> {
        match self.0 {}
    }
}

#[cfg(windows)]
pub fn serve(_shim: &OsStr) -> Result<(), String> {
    Err("DeckLink isn't loaded on Windows".to_owned())
}
