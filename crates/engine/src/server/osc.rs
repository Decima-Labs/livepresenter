//! OSC from a lighting desk or show controller, over UDP on the network API's port while it is
//! open. A message's address is a command's route, such as `/v1/live/next`, or `/v1/commands`; its
//! first argument is a token of the desk's own, as on the network API, and an optional second
//! argument is the command's JSON body. Nothing is sent back, so each refusal goes to the log.

use std::net::{IpAddr, SocketAddr};

use axum::extract::{Extension, State};
use livepresenter_api::problem::json_fault;
use livepresenter_api::{Command, Kind, routes};
use tokio::net::UdpSocket;
use tokio::task::AbortHandle;

use super::remote_routes::nearby;
use super::{Door, Shared, network_routes, refusal_logged, shown_path};
use crate::tokens::{Caller, LOCAL_ID};

/// The largest UDP datagram, so no message is cut short.
const DATAGRAM_MAX_BYTES: usize = 65_536;

pub(super) fn listen(shared: Shared, socket: UdpSocket, number: u64) -> AbortHandle {
    tokio::spawn(async move {
        let mut datagram = vec![0; DATAGRAM_MAX_BYTES];
        loop {
            let (length, peer) = match socket.recv_from(&mut datagram).await {
                Ok(received) => received,
                Err(error) => {
                    tracing::warn!(%error, "couldn't read an OSC message");
                    continue;
                }
            };
            let message = datagram.get(..length).unwrap_or_default();
            if let Err(why) = take(&shared, number, peer, message).await
                && refusal_logged()
            {
                tracing::warn!(?peer, why, "refused an OSC message");
            }
        }
    })
    .abort_handle()
}

async fn take(
    shared: &Shared,
    number: u64,
    peer: SocketAddr,
    message: &[u8],
) -> Result<(), String> {
    if !nearby(peer.ip()) {
        return Err("it came from outside this Mac's own network".into());
    }
    if network_routes::closed(shared, Door::Network(number))
        .await
        .is_some()
    {
        return Err("the API is no longer open to the network".into());
    }
    let (address, strings) =
        parse(message).ok_or("it isn't an OSC message whose arguments are all strings")?;
    let caller = strings
        .first()
        .and_then(|token| shared.tokens.resolve(format!("Bearer {token}").as_bytes()))
        .filter(|caller| caller.id != LOCAL_ID)
        .ok_or("its first argument isn't a valid token of the sender's own")?;
    let command = command(address, strings.get(1).copied())
        .map_err(|why| format!("{}: {why}", shown_path(address)))?;
    run(shared, caller, command, peer.ip()).await
}

fn command(address: &str, body: Option<&str>) -> Result<Command, String> {
    if let Some(body) = body
        && body.len() > livepresenter_api::BODY_MAX_BYTES
    {
        return Err(format!(
            "the command is larger than {} bytes",
            livepresenter_api::BODY_MAX_BYTES
        ));
    }
    if address == routes::COMMANDS {
        let body = body.ok_or("/v1/commands needs the command as its second argument")?;
        return serde_json::from_str(body).map_err(|error| json_fault(&error));
    }
    let kind = Kind::all()
        .into_iter()
        .find(|kind| kind.operation().path == address)
        .ok_or("no command has this address")?;
    kind.parse(body.unwrap_or("{}"))
        .map_err(|error| json_fault(&error))
}

async fn run(
    shared: &Shared,
    caller: Caller,
    command: Command,
    peer: IpAddr,
) -> Result<(), String> {
    let id = command.kind().operation().id;
    let response = super::run_on(State(shared.clone()), Extension(caller), command).await;
    if response.status().is_success() {
        tracing::info!(command = id, %peer, "ran an OSC command");
        Ok(())
    } else {
        Err(format!("{id} was refused with {}", response.status()))
    }
}

/// The address and string arguments of an OSC 1.0 message; `None` for a bundle, a message with
/// no type tags or one with an argument of another type.
fn parse(message: &[u8]) -> Option<(&str, Vec<&str>)> {
    let (address, rest) = padded(message)?;
    if !address.starts_with('/') {
        return None;
    }
    let (tags, mut rest) = padded(rest)?;
    let mut strings = Vec::new();
    for tag in tags.strip_prefix(',')?.chars() {
        if tag != 's' {
            return None;
        }
        let (string, after) = padded(rest)?;
        strings.push(string);
        rest = after;
    }
    Some((address, strings))
}

/// An OSC string ends with a zero byte and is padded with more to a multiple of four bytes.
fn padded(bytes: &[u8]) -> Option<(&str, &[u8])> {
    let end = bytes.iter().position(|&byte| byte == 0)?;
    let string = std::str::from_utf8(bytes.get(..end)?).ok()?;
    let rest = bytes.get((end / 4 + 1) * 4..).unwrap_or_default();
    Some((string, rest))
}
