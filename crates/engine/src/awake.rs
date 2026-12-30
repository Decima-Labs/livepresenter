//! Keeps the Mac awake while anything goes out, so nothing stops in a long sermon that nobody
//! touches the Mac through, as ProPresenter keeps it awake: with its displays while a screen is up,
//! and the Mac alone while only `DeckLink`, NDI, a recording or a stream goes. macOS's own
//! `caffeinate` holds the power assertions, since the engine has no `unsafe` to call `IOKit` with,
//! and it watches the engine's pid, so a crashed engine leaves nothing holding the Mac awake.
use std::process::{Child, Command, Stdio};

const CAFFEINATE: &str = "/usr/bin/caffeinate";

/// What has to stay awake for what goes out.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Need {
    Mac,
    MacAndDisplays,
}

/// The `caffeinate` holding the Mac awake, while one does.
#[derive(Debug, Default)]
pub struct Awake {
    held: Option<(Need, Child)>,
}

impl Awake {
    /// Holds awake what `need` says, starting `caffeinate` again if it has stopped, and lets the
    /// Mac sleep again when there is no need.
    pub fn hold(&mut self, need: Option<Need>) {
        if self
            .held
            .as_mut()
            .is_some_and(|(_, child)| !matches!(child.try_wait(), Ok(None)))
        {
            self.held = None;
        }
        if self.held.as_ref().map(|(held, _)| *held) == need {
            return;
        }
        let Some(need) = need else {
            self.release();
            tracing::info!("the Mac may sleep again: nothing goes out");
            return;
        };
        let started = Command::new(CAFFEINATE)
            .args((need == Need::MacAndDisplays).then_some("-d"))
            .args(["-i", "-w"])
            .arg(std::process::id().to_string())
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .spawn();
        match started {
            Ok(child) => {
                tracing::info!(pid = child.id(), ?need, "keeping the Mac awake");
                self.release();
                self.held = Some((need, child));
            }
            Err(error) => tracing::warn!(%error, "couldn't keep the Mac awake"),
        }
    }

    fn release(&mut self) {
        if let Some((_, mut child)) = self.held.take() {
            let _ = child.kill();
            let _ = child.wait();
        }
    }
}

impl Drop for Awake {
    fn drop(&mut self) {
        self.release();
    }
}
