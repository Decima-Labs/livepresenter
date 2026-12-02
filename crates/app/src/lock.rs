//! The volunteer lock: a password that hides editing and Setup in this app. It guards against
//! accidents, not people, so the CLI and remote keys still work while it's on.
#![expect(
    clippy::needless_pass_by_value,
    reason = "tauri hands commands their arguments by value"
)]

use std::fmt::Write as _;
use std::io::Write as _;
use std::path::{Path, PathBuf};

use hmac::{Hmac, KeyInit, Mac};
use serde::{Deserialize, Serialize};
use sha2::Sha256;

use crate::engine::{Engine, Fault};

const FILE: &str = "volunteer-lock.json";
const ROUNDS: u32 = 200_000;

#[derive(Serialize, Deserialize)]
struct Stored {
    salt: String,
    hash: String,
    rounds: u32,
}

fn path(engine: &Engine) -> Result<PathBuf, Fault> {
    Ok(engine.home().ok_or(Fault::NoHome)?.join(FILE))
}

fn store_fault(error: impl std::fmt::Display) -> Fault {
    Fault::LockStore {
        detail: error.to_string(),
    }
}

/// PBKDF2-HMAC-SHA256 with one 32-byte block, which is all a SHA-256 key needs.
fn derive(password: &str, salt: &[u8], rounds: u32) -> Result<[u8; 32], Fault> {
    let mac =
        <Hmac<Sha256> as KeyInit>::new_from_slice(password.as_bytes()).map_err(store_fault)?;
    let mut block = mac.clone();
    block.update(salt);
    block.update(&1u32.to_be_bytes());
    let mut u: [u8; 32] = block.finalize().into_bytes().into();
    let mut out = u;
    for _ in 1..rounds {
        let mut next = mac.clone();
        next.update(&u);
        u = next.finalize().into_bytes().into();
        for (o, b) in out.iter_mut().zip(u) {
            *o ^= b;
        }
    }
    Ok(out)
}

fn hex(bytes: &[u8]) -> String {
    bytes.iter().fold(String::new(), |mut text, b| {
        let _ = write!(text, "{b:02x}");
        text
    })
}

fn unhex(text: &str) -> Option<Vec<u8>> {
    (0..text.len())
        .step_by(2)
        .map(|at| u8::from_str_radix(text.get(at..at + 2)?, 16).ok())
        .collect()
}

fn read(path: &Path) -> Result<Option<Stored>, Fault> {
    match std::fs::read(path) {
        Ok(bytes) => serde_json::from_slice(&bytes)
            .map(Some)
            .map_err(store_fault),
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => Ok(None),
        Err(error) => Err(store_fault(error)),
    }
}

/// Whether the app is locked now.
#[tauri::command(async)]
pub fn lock_state(engine: tauri::State<'_, Engine>) -> Result<bool, Fault> {
    Ok(read(&path(&engine)?)?.is_some())
}

/// Locks the app behind `password`, keeping only its salted hash, readable by this user alone.
#[tauri::command(async)]
pub fn lock_set(engine: tauri::State<'_, Engine>, password: String) -> Result<(), Fault> {
    if password.is_empty() {
        return Err(Fault::LockStore {
            detail: "type a password to unlock with".into(),
        });
    }
    let mut salt = [0u8; 16];
    getrandom::fill(&mut salt).map_err(store_fault)?;
    let stored = Stored {
        salt: hex(&salt),
        hash: hex(&derive(&password, &salt, ROUNDS)?),
        rounds: ROUNDS,
    };
    let path = path(&engine)?;
    let fresh = path.with_extension("json.new");
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create(true).truncate(true);
    std::os::unix::fs::OpenOptionsExt::mode(&mut options, 0o600);
    let mut file = options.open(&fresh).map_err(store_fault)?;
    file.write_all(&serde_json::to_vec(&stored).map_err(store_fault)?)
        .and_then(|()| file.sync_all())
        .map_err(store_fault)?;
    std::fs::rename(&fresh, &path).map_err(store_fault)
}

/// Unlocks the app if `password` is the one it was locked with, and says whether it did.
#[tauri::command(async)]
pub fn lock_open(engine: tauri::State<'_, Engine>, password: String) -> Result<bool, Fault> {
    let path = path(&engine)?;
    let Some(stored) = read(&path)? else {
        return Ok(true);
    };
    let salt = unhex(&stored.salt).ok_or_else(|| store_fault("the lock file is damaged"))?;
    let tried = hex(&derive(&password, &salt, stored.rounds)?);
    let same = tried.len() == stored.hash.len()
        && tried
            .bytes()
            .zip(stored.hash.bytes())
            .fold(0u8, |acc, (a, b)| acc | (a ^ b))
            == 0;
    if !same {
        return Ok(false);
    }
    match std::fs::remove_file(&path) {
        Err(error) if error.kind() != std::io::ErrorKind::NotFound => Err(store_fault(error)),
        _ => Ok(true),
    }
}
