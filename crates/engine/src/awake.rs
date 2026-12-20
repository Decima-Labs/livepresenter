//! Keeps the computer and its displays awake while a screen is up, so a projector doesn't go dark in a
//! long sermon that nobody touches the computer through, as ProPresenter keeps it awake. The system's own
//! `caffeinate` holds the power assertions, since the engine has no `unsafe` to call `IOKit` with,
//! and it watches the engine's pid, so a crashed engine leaves nothing holding the computer awake.
use std::process::{Child, Command, Stdio};

const CAFFEINATE: &str = "/usr/bin/caffeinate";

/// The `caffeinate` holding the computer awake, while one does.
#[derive(Debug, Default)]
pub struct Awake {
    held: Option<Child>,
}

impl Awake {
    /// Holds the computer awake when `on`, starting `caffeinate` again if it has stopped, and lets it
    /// sleep again when not.
    pub fn hold(&mut self, on: bool) {
        if self
            .held
            .as_mut()
            .is_some_and(|child| !matches!(child.try_wait(), Ok(None)))
        {
            self.held = None;
        }
        match (on, self.held.is_some()) {
            (true, false) => {
                let started = Command::new(CAFFEINATE)
                    .args(["-d", "-i", "-w"])
                    .arg(std::process::id().to_string())
                    .stdin(Stdio::null())
                    .stdout(Stdio::null())
                    .stderr(Stdio::null())
                    .spawn();
                match started {
                    Ok(child) => {
                        tracing::info!(
                            pid = child.id(),
                            "keeping the computer awake while a screen is up"
                        );
                        self.held = Some(child);
                    }
                    Err(error) => tracing::warn!(%error, "couldn't keep the computer awake"),
                }
            }
            (false, true) => self.release(),
            _ => {}
        }
    }

    fn release(&mut self) {
        if let Some(mut child) = self.held.take() {
            let _ = child.kill();
            let _ = child.wait();
            tracing::info!("the computer may sleep again: no screen is up");
        }
    }
}

impl Drop for Awake {
    fn drop(&mut self) {
        self.release();
    }
}
