//! An RTMP or RTMPS server to stream to, and its stream key, checked before either is kept.

const URL_MAX: usize = 512;
const KEY_MAX: usize = 512;

/// Where to publish: a server's address and the stream key.
#[derive(Clone)]
#[expect(dead_code, reason = "the publisher that reads them comes next")]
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
}
