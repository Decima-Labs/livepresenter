//! Bitfocus Companion's ProPresenter connection, which a church booth's Stream Deck already runs:
//! it opens a WebSocket at `/remote`, signs in with a controller password and sends ProPresenter's
//! remote messages. The password is a device key that runs the screens, made in Setup › Remote &
//! Companion, so a key taken back there stops working here. Each message becomes the command the
//! API runs for it, under that key; a message this engine has no command for is left unanswered,
//! as ProPresenter leaves one it doesn't know, and logged once.

use std::collections::{BTreeMap, BTreeSet};
use std::net::{IpAddr, SocketAddr};
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{Mutex, PoisonError};
use std::time::{Duration, Instant};

use axum::Router;
use axum::body::Bytes;
use axum::extract::ws::{
    Message, WebSocket, WebSocketUpgrade, rejection::WebSocketUpgradeRejection,
};
use axum::extract::{ConnectInfo, Extension, State};
use axum::http::request::Parts;
use axum::response::Response;
use axum::routing::get;
use livepresenter_api::auth::TokenKind;
use livepresenter_api::library::{Cue, PlaylistPlace};
use livepresenter_api::macros::Macro;
use livepresenter_api::{Command, Live, ProblemCode, Scope};
use serde_json::{Value, json};

use super::remote_routes::titled;
use super::{
    Door, Shared, UserEvent, ask, cue_slides, look_routes, network_routes, placed, pro_midi,
    problem, refusal_logged,
};
use crate::tokens::{Caller, LOCAL_ID};

pub(super) const PATH: &str = "/remote";
/// ProPresenter's remote messages are a few hundred bytes; a stage message is the longest.
const MESSAGE_MAX_BYTES: usize = 16 * 1024;
/// How many kinds of message this engine has nothing for a connection logs, once each.
const UNKNOWN_MAX: usize = 32;
const SIGN_IN_WITHIN: Duration = Duration::from_secs(10);
/// How often an open connection checks that its key and its door still stand, so taking either
/// back ends it even while Companion sends nothing, and whether another slide is live.
const RECHECK_EVERY: Duration = Duration::from_millis(250);
/// How often an open connection is pinged. Companion answers by itself, so the network port,
/// which ends a connection that has said nothing for 20 seconds, keeps one whose buttons nobody
/// is pressing and still ends one whose computer has gone.
const PING_EVERY: Duration = Duration::from_secs(5);
/// A booth runs one Companion, or two; more is a program holding connections open.
const BRIDGES_MAX: usize = 8;
/// What Companion's module reads to know it reached ProPresenter 7.
const MAJOR_VERSION: u8 = 7;
/// The presentation path of something put up on its own, which has no `playlist:item`.
const ON_ITS_OWN: &str = "live";

/// Connections that have signed in, which the cap counts.
static SIGNED_IN: AtomicUsize = AtomicUsize::new(0);
/// Connections not yet signed in, by the address they came from, so a computer without a key
/// can't hold every place and lock Companion out.
static SIGNING_IN: Mutex<BTreeMap<Option<IpAddr>, usize>> = Mutex::new(BTreeMap::new());
/// Companion opens one connection and signs in at once; a second covers a reconnect.
const SIGNING_IN_PER_PEER: usize = 2;

/// A signed-in connection, counted until it is dropped.
struct SignedIn;

impl SignedIn {
    fn take() -> Option<Self> {
        if SIGNED_IN.fetch_add(1, Ordering::SeqCst) < BRIDGES_MAX {
            Some(Self)
        } else {
            SIGNED_IN.fetch_sub(1, Ordering::SeqCst);
            None
        }
    }
}

impl Drop for SignedIn {
    fn drop(&mut self) {
        SIGNED_IN.fetch_sub(1, Ordering::SeqCst);
    }
}

/// A connection still signing in from one address, counted until it is dropped, whether or not
/// the WebSocket opened.
struct SigningIn(Option<IpAddr>);

impl SigningIn {
    fn take(peer: Option<IpAddr>) -> Option<Self> {
        let mut signing_in = SIGNING_IN.lock().unwrap_or_else(PoisonError::into_inner);
        let count = signing_in.entry(peer).or_default();
        if *count >= SIGNING_IN_PER_PEER {
            return None;
        }
        *count += 1;
        Some(Self(peer))
    }
}

impl Drop for SigningIn {
    fn drop(&mut self) {
        let mut signing_in = SIGNING_IN.lock().unwrap_or_else(PoisonError::into_inner);
        if let Some(count) = signing_in.get_mut(&self.0) {
            *count -= 1;
            if *count == 0 {
                signing_in.remove(&self.0);
            }
        }
    }
}

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(PATH, get(upgrade))
}

async fn upgrade(
    State(shared): State<Shared>,
    Extension(door): Extension<Door>,
    parts: Parts,
    upgrade: Result<WebSocketUpgrade, WebSocketUpgradeRejection>,
) -> Response {
    let Ok(upgrade) = upgrade else {
        return problem(
            ProblemCode::InvalidRequest,
            "this address takes Companion's ProPresenter connection, over a WebSocket",
        );
    };
    let peer = parts
        .extensions
        .get::<ConnectInfo<SocketAddr>>()
        .map(|ConnectInfo(address)| address.ip());
    let Some(signing_in) = SigningIn::take(peer) else {
        return problem(
            ProblemCode::ProPresenterBusy,
            "this computer already has ProPresenter connections waiting to sign in",
        );
    };
    upgrade
        .max_message_size(MESSAGE_MAX_BYTES)
        .max_frame_size(MESSAGE_MAX_BYTES)
        .on_upgrade(move |socket| bridge(shared, door, socket, signing_in))
}

async fn bridge(shared: Shared, door: Door, mut socket: WebSocket, signing_in: SigningIn) {
    let signed_in = tokio::time::timeout(SIGN_IN_WITHIN, sign_in(&shared, door, &mut socket)).await;
    drop(signing_in);
    let Ok(Some((caller, _signed_in))) = signed_in else {
        let _ = socket.send(Message::Close(None)).await;
        return;
    };
    let shared = &shared;
    tracing::info!(
        token = caller.id,
        ?door,
        "Companion's ProPresenter connection signed in"
    );
    let mut pinged = Instant::now();
    let mut unknown = BTreeSet::new();
    let watches = caller.grant.allows(Scope::LiveView);
    let mut told = None;
    loop {
        if watches {
            let now = up(shared).await.map(|(path, _, slide)| (path, slide));
            if now != told
                && let Some((path, slide)) = &now
                && tell(&mut socket, json!({ "action": "presentationTriggerIndex", "slideIndex": slide, "presentationPath": path, "presentationDestination": 0 })).await.is_err()
            {
                break;
            }
            told = now;
        }
        if pinged.elapsed() >= PING_EVERY {
            if socket.send(Message::Ping(Bytes::new())).await.is_err() {
                break;
            }
            pinged = Instant::now();
        }
        let heard = tokio::time::timeout(RECHECK_EVERY, socket.recv()).await;
        if network_routes::closed(shared, door).await.is_some() || !shared.tokens.holds(&caller.id)
        {
            break;
        }
        let message = match heard {
            Err(_) => continue,
            Ok(Some(Ok(message))) => message,
            Ok(_) => break,
        };
        let Message::Text(text) = message else {
            continue;
        };
        let Ok(request) = serde_json::from_str::<Value>(text.as_str()) else {
            continue;
        };
        let action = request
            .get("action")
            .and_then(Value::as_str)
            .unwrap_or_default();
        let outcome = match answered(shared, &caller, &mut socket, action, &request).await {
            Some(outcome) => outcome,
            None if unknown.len() < UNKNOWN_MAX && unknown.insert(shown(action).to_owned()) => {
                Err("LivePresenter has nothing for it to do".into())
            }
            None => Ok(()),
        };
        if let Err(why) = outcome
            && refusal_logged()
        {
            tracing::warn!(
                token = caller.id,
                action = shown(action),
                why,
                "refused a ProPresenter message"
            );
        }
    }
    let _ = socket.send(Message::Close(None)).await;
}

/// Answers or carries out one message; `None` for one this engine has nothing for.
async fn answered(
    shared: &Shared,
    caller: &Caller,
    socket: &mut WebSocket,
    action: &str,
    request: &Value,
) -> Option<Result<(), String>> {
    let path = request.get("presentationPath").and_then(Value::as_str);
    Some(match action {
        "looksRequest"
        | "macrosRequest"
        | "presentationCurrent"
        | "presentationRequest"
        | "presentationSlideIndex"
            if !caller.grant.allows(Scope::LiveView) =>
        {
            Err("the key can't watch the screens, so it isn't told what they show".into())
        }
        "macrosRequest" => tell(socket, macros(shared)).await,
        "looksRequest" => match looks(shared).await {
            Some(answer) => tell(socket, answer).await,
            None => Err("the screens didn't say what they show".into()),
        },
        "presentationSlideIndex" => match up(shared).await {
            Some((_, _, slide)) => {
                tell(
                    socket,
                    json!({ "action": action, "slideIndex": slide.to_string() }),
                )
                .await
            }
            None => Ok(()),
        },
        "presentationCurrent" | "presentationRequest" => {
            match presentation(shared, path.filter(|_| action == "presentationRequest")).await {
                Some(answer) => tell(socket, answer).await,
                None => Ok(()),
            }
        }
        "presentationTriggerIndex" if path == Some(ON_ITS_OWN) => {
            match on_its_own(shared, request).await {
                Ok(command) => run(shared, caller, command).await,
                Err(why) => Err(why),
            }
        }
        _ => match command(shared, action, request)? {
            Ok(command) => run(shared, caller, command).await,
            Err(why) => Err(why),
        },
    })
}

/// The first message must sign in, with a key of a device's own that runs the screens; a wrong
/// one is told so and the connection closed, as ProPresenter does.
async fn sign_in(
    shared: &Shared,
    door: Door,
    socket: &mut WebSocket,
) -> Option<(Caller, SignedIn)> {
    let text = loop {
        match socket.recv().await {
            Some(Ok(Message::Text(text))) => break text,
            Some(Ok(Message::Ping(_) | Message::Pong(_))) => {}
            _ => return None,
        }
    };
    let refused =
        |error: &str| json!({ "action": "authenticate", "authenticated": 0, "error": error });
    let Ok(request) = serde_json::from_str::<Value>(text.as_str()) else {
        let _ = socket
            .send(Message::Text(
                refused("the sign-in isn't JSON").to_string().into(),
            ))
            .await;
        return None;
    };
    let answer = if network_routes::closed(shared, door).await.is_some() {
        Err(refused("the network is closed to remotes"))
    } else if request.get("action").and_then(Value::as_str) == Some("authenticate") {
        let password = request
            .get("password")
            .and_then(Value::as_str)
            .unwrap_or_default();
        match shared
            .tokens
            .resolve(format!("Bearer {password}").as_bytes())
            .filter(|caller| caller.id != LOCAL_ID)
        {
            None => Err(refused("the password isn't a LivePresenter key")),
            Some(caller) if caller.grant.kind() != TokenKind::Device => Err(refused(
                "the password must be a remote's key, made in Setup › Remote & Companion",
            )),
            Some(caller) if !caller.grant.allows(Scope::LiveControl) => Err(refused(
                "this key only watches; make one that runs the screens",
            )),
            Some(caller) => match SignedIn::take() {
                Some(signed_in) => Ok((caller, signed_in)),
                None => Err(refused(
                    "too many ProPresenter connections are open; close one in Companion",
                )),
            },
        }
    } else {
        Err(refused("sign in first"))
    };
    let (reply, caller) = match answer {
        Ok(signed_in) => (
            json!({ "action": "authenticate", "authenticated": 1, "error": "", "controller": 1, "majorVersion": MAJOR_VERSION, "minorVersion": 0 }),
            Some(signed_in),
        ),
        Err(reply) => {
            if refusal_logged() {
                tracing::warn!("refused a ProPresenter sign-in");
            }
            (reply, None)
        }
    };
    socket
        .send(Message::Text(reply.to_string().into()))
        .await
        .ok()?;
    caller
}

async fn tell(socket: &mut WebSocket, answer: Value) -> Result<(), String> {
    socket
        .send(Message::Text(answer.to_string().into()))
        .await
        .map_err(|error| error.to_string())
}

/// The command a ProPresenter message asks for; `None` for one this engine has none for.
fn command(shared: &Shared, action: &str, request: &Value) -> Option<Result<Command, String>> {
    let live = |kind: &str, rest: Value| {
        let mut body = json!({ "area": "live", "type": kind });
        if let (Some(body), Value::Object(rest)) = (body.as_object_mut(), rest) {
            body.extend(rest);
        }
        serde_json::from_value::<Command>(body).map_err(|error| error.to_string())
    };
    let clear = |layers: Value| live("clear", json!({ "layers": layers }));
    Some(match action {
        "presentationTriggerNext" => live("next", json!({})),
        "presentationTriggerPrevious" => live("back", json!({})),
        "clearAll" => clear(json!("all")),
        "clearText" => clear(json!(["slide"])),
        "clearVideo" => clear(json!(["media"])),
        "clearProps" => clear(json!(["props"])),
        "clearMessages" => clear(json!(["message"])),
        "clearAudio" => clear(json!(["audio"])),
        "clearToLogo" => {
            pro_midi::logo(shared).and_then(|logo| live("show_prop", json!({ "media": logo })))
        }
        "macrosTrigger" => {
            let id = request.get("macroID").and_then(Value::as_str);
            live("run_macro", json!({ "macro": id.unwrap_or_default() }))
        }
        "presentationTriggerIndex" => {
            playlist_item(shared, request).and_then(|cue| live("show_cue", cue))
        }
        "looksTrigger" => {
            let id = request
                .get("lookID")
                .and_then(Value::as_str)
                .unwrap_or_default();
            live("use_look", json!({ "look": id }))
        }
        "clockStart" | "clockStop" | "clockReset" => {
            let kind = match action {
                "clockStart" => "start_timer",
                "clockStop" => "stop_timer",
                _ => "reset_timer",
            };
            index(request, "clockIndex")
                .and_then(|at| shared.timers.all().into_iter().nth(at))
                .ok_or_else(|| "no timer is at this clock number".to_owned())
                .and_then(|timer| live(kind, json!({ "timer": timer.id })))
        }
        "stageDisplaySendMessage" => {
            let text = request
                .get("stageDisplayMessage")
                .and_then(Value::as_str)
                .unwrap_or_default();
            live("stage_note", json!({ "text": text }))
        }
        "stageDisplayHideMessage" => live("clear_stage_note", json!({})),
        _ => return None,
    })
}

/// A playlist item's slide by ProPresenter's path, and its slide index counting from 0.
fn playlist_item(shared: &Shared, request: &Value) -> Result<Value, String> {
    let path = request
        .get("presentationPath")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let (place, cue) = item_at(shared, path)?;
    let slide = index(request, "slideIndex").ok_or("the slide index must be a whole number")?;
    Ok(json!({ "cue": cue, "slide": slide, "from": place }))
}

/// The playlist item at ProPresenter's path, `playlist:item`, each counting from 0 in the
/// Playlists shelf's order.
fn item_at(shared: &Shared, path: &str) -> Result<(PlaylistPlace, Cue), String> {
    let (playlist, at) = path
        .split_once(':')
        .and_then(|(playlist, item)| {
            Some((playlist.parse::<usize>().ok()?, item.parse::<u32>().ok()?))
        })
        .ok_or("the presentation path must be playlist:item, such as 0:2")?;
    let playlist = shared
        .songs
        .playlists()
        .playlists
        .into_iter()
        .nth(playlist)
        .ok_or("no playlist is at this number")?;
    let place = PlaylistPlace {
        playlist: playlist.id,
        at,
    };
    let cue = playlist
        .items
        .into_iter()
        .nth(at as usize)
        .ok_or("the playlist has no item at this number")?;
    Ok((place, cue))
}

/// The presentation path of what is live, what it is and its slide, counting from 0.
async fn up(shared: &Shared) -> Option<(String, Cue, u32)> {
    let state = ask(&shared.proxy, None, UserEvent::State).await.ok()?;
    let Live::Cue {
        cue, index, from, ..
    } = state.live
    else {
        return None;
    };
    let path = from
        .and_then(|from| placed(shared, *from, &cue))
        .and_then(|place| {
            let playlists = shared.songs.playlists().playlists;
            let playlist = playlists.iter().position(|p| p.id == place.playlist)?;
            Some(format!("{playlist}:{}", place.at))
        });
    Some((path.unwrap_or_else(|| ON_ITS_OWN.to_owned()), cue, index))
}

/// A numbered slide of what is live on its own.
async fn on_its_own(shared: &Shared, request: &Value) -> Result<Command, String> {
    let slide = index(request, "slideIndex").ok_or("the slide index must be a whole number")?;
    match up(shared).await {
        Some((path, cue, _)) if path == ON_ITS_OWN => serde_json::from_value(
            json!({ "area": "live", "type": "show_cue", "cue": cue, "slide": slide }),
        )
        .map_err(|error| error.to_string()),
        _ => Err("nothing put up on its own is live".into()),
    }
}

/// The presentation at `path`, or the live one when `path` names no playlist item, with its slides
/// grouped by song section in the order they are sung; None when there is none.
async fn presentation(shared: &Shared, path: Option<&str>) -> Option<Value> {
    let (path, cue) = match path.filter(|path| path.contains(':')) {
        Some(path) => (path.to_owned(), item_at(shared, path).ok()?.1),
        None => up(shared).await.map(|(path, cue, _)| (path, cue))?,
    };
    let sections = match &cue {
        Cue::Song {
            song, arrangement, ..
        } => shared.songs.sung_sections(song, arrangement.as_ref()),
        _ => vec![String::new(); cue_slides(shared, &cue).map_or(0, |slides| slides.len())],
    };
    let groups: Vec<Value> = sections
        .chunk_by(|one, next| one == next)
        .map(|group| {
            let slides = vec![json!({ "slideLabel": "" }); group.len()];
            json!({ "groupName": group.first(), "groupSlides": slides })
        })
        .collect();
    Some(json!({
        "action": "presentationCurrent",
        "presentationPath": path,
        "presentation": {
            "presentationName": titled(shared, &cue),
            "presentationCurrentLocation": path,
            "presentationSlideGroups": groups,
        },
    }))
}

/// ProPresenter sends its numbers as strings, and some modules as numbers.
fn index(request: &Value, field: &str) -> Option<usize> {
    match request.get(field)? {
        Value::String(text) => text.trim().parse().ok(),
        number => usize::try_from(number.as_u64()?).ok(),
    }
}

/// The macros Companion offers on a button.
fn macros(shared: &Shared) -> Value {
    let named = |one: Macro| json!({ "macroID": one.id, "macroName": one.name });
    let macros: Vec<Value> = shared.macros.all().into_iter().map(named).collect();
    json!({ "action": "macrosRequest", "macros": macros })
}

/// The looks Companion offers on a button, and which one the screens show now.
async fn looks(shared: &Shared) -> Option<Value> {
    let state = ask(&shared.proxy, None, UserEvent::State).await.ok()?;
    let active = look_routes::showing(shared, &state.screens).map_or(
        json!({ "lookID": "", "lookName": "Custom" }),
        |(id, name)| json!({ "lookID": id, "lookName": name }),
    );
    let looks: Vec<Value> = look_routes::every(shared)
        .into_iter()
        .map(|(id, name)| json!({ "lookID": id, "lookName": name }))
        .collect();
    Some(json!({ "action": "looksRequest", "looks": looks, "activeLook": active }))
}

async fn run(shared: &Shared, caller: &Caller, command: Command) -> Result<(), String> {
    let id = command.kind().operation().id;
    let response = super::run_on(State(shared.clone()), Extension(caller.clone()), command).await;
    if response.status().is_success() {
        Ok(())
    } else {
        Err(format!("{id} was refused with {}", response.status()))
    }
}

/// An action as the log shows it: a short name of letters, or a mark that it wasn't one.
fn shown(action: &str) -> &str {
    if action.len() <= 40 && action.chars().all(|c| c.is_ascii_alphabetic()) {
        action
    } else {
        "(not an action name)"
    }
}
