//! Files attached to a plan's items, brought into the media library. Only Planning Center's own
//! API is asked for a file; the address it answers, and every redirect after it, must be https on
//! one of Planning Center's file hosts and resolve to a public address, which is the one connected
//! to. A file is capped in size and time, and must start as a picture, video, PDF or presentation.

use std::io::{Read, Write};
use std::net::IpAddr;
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::{Duration, Instant};

use serde::Deserialize;
use ureq::http::Uri;
use ureq::unversioned::resolver::{DefaultResolver, ResolvedSocketAddrs, Resolver};
use ureq::unversioned::transport::{DefaultConnector, NextTimeout};

use super::{CALL_LIMIT, HOST, List, One, PlanningCenter, Refusal, numeric};

/// Lets a verify loop name more file hosts than its stand-in's own; read only with a stand-in.
const FILE_HOSTS_ENV: &str = "LIVEPRESENTER_PLANNING_CENTER_FILE_HOSTS";
/// Lets a verify loop cap a file at `bytes,seconds`; read only with a stand-in.
const FILE_LIMITS_ENV: &str = "LIVEPRESENTER_PLANNING_CENTER_FILE_LIMITS";
/// Planning Center's own file hosts, each with its subdomains. The S3 storage its signed file
/// links point at is matched by `s3_host`.
const FILE_HOSTS: [&str; 2] = ["planningcenteronline.com", "planningcenterusercontent.com"];
const FILE_MAX_BYTES: u64 = 2 << 30;
const FILE_WITHIN: Duration = Duration::from_mins(10);
const REDIRECTS_MAX: usize = 3;
const EXTENSIONS: [&str; 10] = [
    "png", "jpg", "jpeg", "heic", "heif", "mp4", "mov", "m4v", "pdf", "pptx",
];

/// A file attached to a plan's item that the library could take.
#[derive(Debug, Clone)]
pub struct Attachment {
    pub id: String,
    pub name: String,
}

#[derive(Deserialize)]
struct AttachmentAttributes {
    filename: Option<String>,
    file_size: Option<u64>,
    linked_url: Option<String>,
    downloadable: Option<bool>,
}

#[derive(Deserialize)]
struct Opened {
    attachment_url: Option<String>,
}

impl PlanningCenter {
    /// The first file attached to a plan's item that the library could take: one stored on
    /// Planning Center, not a link elsewhere, named as a picture, video, PDF or presentation.
    ///
    /// # Errors
    /// Not connected, or Planning Center refused or couldn't be reached.
    pub fn attachment(
        &self,
        service_type: &str,
        plan: &str,
        item: &str,
        deadline: Instant,
    ) -> Result<Option<Attachment>, Refusal> {
        let credential = self.credential()?;
        let path = format!(
            "/services/v2/service_types/{}/plans/{}/items/{}/attachments?per_page=25",
            numeric(service_type)?,
            numeric(plan)?,
            numeric(item)?
        );
        let found: List<AttachmentAttributes> = self.get(&credential, &path, deadline)?;
        let max = self.file_limits().0;
        Ok(found.data.into_iter().find_map(|file| {
            let a = file.attributes;
            let name = a.filename?;
            let taken = a.linked_url.is_none_or(|url| url.trim().is_empty())
                && a.downloadable != Some(false)
                && a.file_size.is_none_or(|size| size <= max)
                && numeric(&file.id).is_ok()
                && name.rsplit_once('.').is_some_and(|(_, extension)| {
                    EXTENSIONS.contains(&extension.to_ascii_lowercase().as_str())
                });
            taken.then_some(Attachment { id: file.id, name })
        }))
    }

    /// Writes the attached file into `into`, asking Planning Center's API for its address and
    /// following that only to Planning Center's file hosts.
    ///
    /// # Errors
    /// Not connected, Planning Center refused, the address or a redirect went somewhere other
    /// than its file hosts, the file was too large or too slow, or it isn't a picture, video,
    /// PDF or presentation.
    pub fn download(
        &self,
        service_type: &str,
        plan: &str,
        item: &str,
        attachment: &str,
        into: &mut impl Write,
    ) -> Result<u64, Refusal> {
        let credential = self.credential()?;
        let path = format!(
            "/services/v2/service_types/{}/plans/{}/items/{}/attachments/{}/open",
            numeric(service_type)?,
            numeric(plan)?,
            numeric(item)?,
            numeric(attachment)?
        );
        let opened: One<Opened> = self.call(
            &credential,
            &path,
            Instant::now() + CALL_LIMIT,
            Some("Planning Center wouldn't open that file for this token"),
        )?;
        let mut url = opened.data.attributes.attachment_url.ok_or_else(|| {
            Refusal::NotFound("Planning Center gave no address for that file".into())
        })?;
        let (max, within) = self.file_limits();
        let deadline = Instant::now() + within;
        for _ in 0..=REDIRECTS_MAX {
            match self.fetch(&url, deadline, max, into)? {
                Fetched::Wrote(bytes) => return Ok(bytes),
                Fetched::Moved(to) => url = to,
            }
        }
        Err(Refusal::Refused(format!(
            "the file moved more than {REDIRECTS_MAX} times"
        )))
    }

    fn stand_in(&self) -> bool {
        self.host != HOST
    }

    fn file_limits(&self) -> (u64, Duration) {
        let asked = || {
            let text = std::env::var(FILE_LIMITS_ENV).ok()?;
            let (bytes, seconds) = text.split_once(',')?;
            Some((
                bytes.parse::<u64>().ok()?.min(FILE_MAX_BYTES),
                Duration::from_secs(seconds.parse::<u64>().ok()?).min(FILE_WITHIN),
            ))
        };
        self.stand_in()
            .then(asked)
            .flatten()
            .unwrap_or((FILE_MAX_BYTES, FILE_WITHIN))
    }

    /// The hosts a file may come from: Planning Center's and S3's, and with a stand-in, its own
    /// and the loop's too.
    fn allowed_host(&self, host: &str) -> bool {
        if self.stand_in()
            && (host == "127.0.0.1"
                || std::env::var(FILE_HOSTS_ENV)
                    .is_ok_and(|hosts| hosts.split(',').any(|named| named == host)))
        {
            return true;
        }
        s3_host(host)
            || FILE_HOSTS.iter().any(|own| {
                host == *own || host.strip_suffix(own).is_some_and(|sub| sub.ends_with('.'))
            })
    }

    fn fetch(
        &self,
        url: &str,
        deadline: Instant,
        max: u64,
        into: &mut impl Write,
    ) -> Result<Fetched, Refusal> {
        let uri: Uri = url.parse().map_err(|_| {
            Refusal::Refused("Planning Center gave a file address that isn't one".into())
        })?;
        let (scheme, authority) = (uri.scheme_str().unwrap_or(""), uri.authority());
        let host = authority.map_or_else(String::new, |a| a.host().to_ascii_lowercase());
        let secure = scheme == "https" || (self.stand_in() && scheme == "http");
        if !secure
            || authority.is_none_or(|a| a.as_str().contains('@'))
            || (!self.stand_in()
                && authority
                    .and_then(ureq::http::uri::Authority::port_u16)
                    .is_some_and(|port| port != 443))
            || !self.allowed_host(host.trim_start_matches('[').trim_end_matches(']'))
        {
            tracing::warn!(
                host,
                scheme,
                "refused a Planning Center file address off its file hosts"
            );
            return Err(Refusal::Refused(format!(
                "the file's address isn't on Planning Center's file hosts ({host})"
            )));
        }
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(too_slow());
        }
        let blocked = Arc::new(AtomicBool::new(false));
        let agent = file_agent(left, self.stand_in(), Arc::clone(&blocked));
        let mut response = agent.get(url).call().map_err(|error| {
            if blocked.load(Ordering::Relaxed) {
                tracing::warn!(
                    host,
                    "refused a Planning Center file host on a private address"
                );
                Refusal::Refused(format!("the file's host {host} is on a private address"))
            } else if matches!(error, ureq::Error::Timeout(_)) {
                too_slow()
            } else {
                tracing::warn!(host, %error, "couldn't fetch a Planning Center file");
                Refusal::Unreachable(format!("the file couldn't be fetched from {host}"))
            }
        })?;
        let code = response.status().as_u16();
        if matches!(code, 301 | 302 | 303 | 307 | 308) {
            let to = response
                .headers()
                .get("Location")
                .and_then(|v| v.to_str().ok())
                .ok_or_else(|| {
                    Refusal::Unreachable("the file moved without saying where".into())
                })?;
            return Ok(Fetched::Moved(if to.starts_with('/') {
                format!("{scheme}://{}{to}", authority.map_or("", |a| a.as_str()))
            } else {
                to.to_owned()
            }));
        }
        if code != 200 {
            tracing::warn!(
                host,
                status = code,
                "a Planning Center file host answered an error"
            );
            return Err(Refusal::Unreachable(format!(
                "the file's host answered {code}"
            )));
        }
        copy_capped(response.body_mut().as_reader(), into, max).map(Fetched::Wrote)
    }
}

enum Fetched {
    Wrote(u64),
    Moved(String),
}

fn too_slow() -> Refusal {
    Refusal::Unreachable("the file took too long to arrive".into())
}

/// Copies at most `max` bytes, refusing a file that doesn't start as one the library takes.
fn copy_capped(mut from: impl Read, into: &mut impl Write, max: u64) -> Result<u64, Refusal> {
    let mut buffer = vec![0_u8; 64 * 1024];
    let (mut total, mut head) = (0_u64, Vec::with_capacity(16));
    loop {
        let read = from.read(&mut buffer).map_err(|error| {
            if error.kind() == std::io::ErrorKind::TimedOut || error.to_string().contains("timeout")
            {
                too_slow()
            } else {
                Refusal::Unreachable("the file broke off before it all arrived".into())
            }
        })?;
        let chunk = buffer.get(..read).unwrap_or_default();
        if head.len() < 16 {
            head.extend(chunk.iter().take(16 - head.len()));
            if (head.len() == 16 || read == 0) && !sniffed(&head) {
                return Err(Refusal::Refused(
                    "the file isn't a picture, video, PDF or presentation".into(),
                ));
            }
        }
        if read == 0 {
            return Ok(total);
        }
        total += read as u64;
        if total > max {
            return Err(Refusal::TooLong(format!(
                "the file is larger than the {max} bytes the engine brings in"
            )));
        }
        into.write_all(chunk).map_err(|error| {
            Refusal::Store(anyhow::Error::from(error).context("writing a file"))
        })?;
    }
}

/// Whether a file's first bytes are a PNG, JPEG, PDF, zip (a presentation), or an ISO media file
/// (MP4, MOV or HEIF).
fn sniffed(head: &[u8]) -> bool {
    head.starts_with(b"\x89PNG\r\n\x1a\n")
        || head.starts_with(b"\xff\xd8\xff")
        || head.starts_with(b"%PDF-")
        || head.starts_with(b"PK\x03\x04")
        || head.get(4..8) == Some(b"ftyp")
}

/// Whether a host is an S3 endpoint, with or without a bucket in front: `s3`, `s3.<region>`,
/// `s3-<region>` or `s3.dualstack.<region>` under amazonaws.com, and no other Amazon host.
fn s3_host(host: &str) -> bool {
    let Some(rest) = host.strip_suffix(".amazonaws.com") else {
        return false;
    };
    let mut labels = rest.rsplit('.');
    let last = labels.next().unwrap_or_default();
    let bucket: Vec<&str> = if last == "s3" || last.strip_prefix("s3-").is_some_and(region) {
        labels.collect()
    } else if !region(last) {
        return false;
    } else {
        match (labels.next(), labels.clone().next()) {
            (Some("s3"), _) => labels.collect(),
            (Some("dualstack"), Some("s3")) => labels.skip(1).collect(),
            _ => return false,
        }
    };
    bucket.iter().all(|label| !label.is_empty())
}

/// Whether a label is an AWS region's name, such as us-east-1 or us-gov-west-1.
fn region(label: &str) -> bool {
    label.contains('-')
        && label.starts_with(|c: char| c.is_ascii_lowercase())
        && label.ends_with(|c: char| c.is_ascii_digit())
        && label
            .chars()
            .all(|c| c.is_ascii_lowercase() || c.is_ascii_digit() || c == '-')
}

fn file_agent(left: Duration, stand_in: bool, blocked: Arc<AtomicBool>) -> ureq::Agent {
    let config = ureq::Agent::config_builder()
        .tls_config(
            ureq::tls::TlsConfig::builder()
                .provider(ureq::tls::TlsProvider::NativeTls)
                .root_certs(ureq::tls::RootCerts::PlatformVerifier)
                .build(),
        )
        .https_only(!stand_in)
        .proxy(None)
        .max_redirects(0)
        .http_status_as_error(false)
        .timeout_global(Some(left))
        .user_agent(format!(
            "LivePresenter/{} (Decima Labs)",
            env!("CARGO_PKG_VERSION")
        ))
        .build();
    ureq::Agent::with_parts(
        config,
        DefaultConnector::default(),
        PublicOnly { stand_in, blocked },
    )
}

/// Resolves a host and keeps only its public addresses, so the connection goes only to an address
/// that was checked. With a stand-in, loopback is kept too, and every host name resolves to it,
/// so a loop serves Planning Center's and S3's host names itself.
#[derive(Debug)]
struct PublicOnly {
    stand_in: bool,
    blocked: Arc<AtomicBool>,
}

impl Resolver for PublicOnly {
    fn resolve(
        &self,
        uri: &Uri,
        config: &ureq::config::Config,
        timeout: NextTimeout,
    ) -> Result<ResolvedSocketAddrs, ureq::Error> {
        let named = uri
            .host()
            .is_some_and(|host| host.parse::<IpAddr>().is_err() && !host.starts_with('['));
        if self.stand_in && named {
            let port = uri.port_u16().unwrap_or(80);
            let mut kept = self.empty();
            kept.push(std::net::SocketAddr::from(([127, 0, 0, 1], port)));
            return Ok(kept);
        }
        let found = DefaultResolver::default().resolve(uri, config, timeout)?;
        let mut kept = self.empty();
        for address in found.iter().filter(|a| public(a.ip(), self.stand_in)) {
            kept.push(*address);
        }
        if kept.is_empty() {
            self.blocked.store(true, Ordering::Relaxed);
            return Err(ureq::Error::HostNotFound);
        }
        Ok(kept)
    }
}

/// Whether an address is one on the internet: not private, loopback, link-local, shared,
/// multicast, reserved or unspecified, nor an IPv4 one of those inside IPv6.
fn public(ip: IpAddr, loopback_too: bool) -> bool {
    match ip {
        IpAddr::V4(v4) => {
            let [a, b, ..] = v4.octets();
            if v4.is_loopback() {
                return loopback_too;
            }
            !(v4.is_private()
                || v4.is_link_local()
                || v4.is_broadcast()
                || v4.is_documentation()
                || v4.is_unspecified()
                || v4.is_multicast()
                || a == 0
                || a >= 240
                || (a == 100 && (64..128).contains(&b))
                || (a == 192 && b == 0)
                || (a == 198 && (18..20).contains(&b)))
        }
        IpAddr::V6(v6) => {
            if let Some(v4) = v6.to_ipv4_mapped() {
                return public(IpAddr::V4(v4), loopback_too);
            }
            let [first, second, ..] = v6.segments();
            if v6.is_loopback() {
                return loopback_too;
            }
            !(v6.is_unspecified()
                || v6.is_multicast()
                || v6.is_unique_local()
                || v6.is_unicast_link_local()
                || (first == 0x2001 && second == 0x0db8)
                || (first == 0x0064 && second == 0xff9b)
                || first == 0)
        }
    }
}
