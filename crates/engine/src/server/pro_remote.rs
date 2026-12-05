//! Bitfocus Companion's ProPresenter connection, which a church booth's Stream Deck already runs:
//! it opens a WebSocket at `/remote`, signs in with a controller password and sends ProPresenter's
//! remote messages. The password is a device key that runs the screens, made in Setup › Remote &
//! Companion, so a key taken back there stops working here. Each message becomes the command the
//! API runs for it, under that key; a message this engine has no command for is left unanswered,
//! as ProPresenter leaves one it doesn't know.

use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use axum::Router;
use axum::extract::ws::{
    Message, WebSocket, WebSocketUpgrade, rejection::WebSocketUpgradeRejection,
};
use axum::extract::{Extension, State};
use axum::response::Response;
use axum::routing::get;
use livepresenter_api::{Command, ProblemCode, Scope};
use serde_json::{Value, json};

use super::{Door, Shared, UserEvent, ask, network_routes, problem, refusal_logged};
use crate::tokens::{Caller, LOCAL_ID};

pub(super) const PATH: &str = "/remote";
/// ProPresenter's remote messages are a few hundred bytes; a stage message is the longest.
const MESSAGE_MAX_BYTES: usize = 16 * 1024;
const SIGN_IN_WITHIN: Duration = Duration::from_secs(10);
/// A booth runs one Companion, or two; more is a program holding connections open.
const BRIDGES_MAX: usize = 8;
/// What Companion's module reads to know it reached ProPresenter 7.
const MAJOR_VERSION: u8 = 7;

static OPEN: AtomicUsize = AtomicUsize::new(0);

/// One of the open connections, counted until it is dropped, whether or not the WebSocket opened.
struct Held;

impl Held {
    fn take() -> Option<Self> {
        if OPEN.fetch_add(1, Ordering::SeqCst) < BRIDGES_MAX {
            Some(Self)
        } else {
            OPEN.fetch_sub(1, Ordering::SeqCst);
            None
        }
    }
}

impl Drop for Held {
    fn drop(&mut self) {
        OPEN.fetch_sub(1, Ordering::SeqCst);
    }
}

/// The Looks row's presets, as the operator app names them, by the layers the audience and
/// stream screens each show.
const LOOKS: [(&str, &str, Layers, Layers); 4] = [
    ("everything", "Everything", EVERY, EVERY),
    ("words", "Words only", WORDS, WORDS),
    ("room", "Room only", EVERY, NONE),
    ("stream", "Stream only", NONE, EVERY),
];
/// Slide, media, message, props and lower third.
type Layers = [bool; 5];
const EVERY: Layers = [true; 5];
const WORDS: Layers = [true, false, true, false, true];
const NONE: Layers = [false; 5];

pub(super) fn routes() -> Router<Shared> {
    Router::new().route(PATH, get(upgrade))
}

async fn upgrade(
    State(shared): State<Shared>,
    Extension(door): Extension<Door>,
    upgrade: Result<WebSocketUpgrade, WebSocketUpgradeRejection>,
) -> Response {
    let Ok(upgrade) = upgrade else {
        return problem(
            ProblemCode::InvalidRequest,
            "this address takes Companion's ProPresenter connection, over a WebSocket",
        );
    };
    let Some(held) = Held::take() else {
        return problem(
            ProblemCode::ProPresenterBusy,
            "too many ProPresenter connections are open; close one in Companion",
        );
    };
    upgrade
        .max_message_size(MESSAGE_MAX_BYTES)
        .max_frame_size(MESSAGE_MAX_BYTES)
        .on_upgrade(move |socket| async move {
            bridge(&shared, door, socket).await;
            drop(held);
        })
}

async fn bridge(shared: &Shared, door: Door, mut socket: WebSocket) {
    let Ok(Some(caller)) = tokio::time::timeout(SIGN_IN_WITHIN, sign_in(shared, &mut socket)).await
    else {
        let _ = socket.send(Message::Close(None)).await;
        return;
    };
    tracing::info!(
        token = caller.id,
        ?door,
        "Companion's ProPresenter connection signed in"
    );
    while let Some(Ok(message)) = socket.recv().await {
        if network_routes::closed(shared, door).await.is_some() {
            break;
        }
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
        let outcome = match action {
            "looksRequest" => match looks(shared).await {
                Some(answer) => socket
                    .send(Message::Text(answer.to_string().into()))
                    .await
                    .map_err(|error| error.to_string()),
                None => Err("the screens didn't say what they show".into()),
            },
            _ => match command(shared, action, &request) {
                Some(Ok(command)) => run(shared, &caller, command).await,
                Some(Err(why)) => Err(why),
                None => Ok(()),
            },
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

/// The first message must sign in, with a key of a device's own that runs the screens; a wrong
/// one is told so and the connection closed, as ProPresenter does.
async fn sign_in(shared: &Shared, socket: &mut WebSocket) -> Option<Caller> {
    let Some(Ok(Message::Text(text))) = socket.recv().await else {
        return None;
    };
    let request = serde_json::from_str::<Value>(text.as_str()).unwrap_or_default();
    let refused =
        |error: &str| json!({ "action": "authenticate", "authenticated": 0, "error": error });
    let answer = if request.get("action").and_then(Value::as_str) == Some("authenticate") {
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
            Some(caller) if !caller.grant.allows(Scope::LiveControl) => Err(refused(
                "this key only watches; make one that runs the screens",
            )),
            Some(caller) => Ok(caller),
        }
    } else {
        Err(refused("sign in first"))
    };
    let (reply, caller) = match answer {
        Ok(caller) => (
            json!({ "action": "authenticate", "authenticated": 1, "error": "", "controller": 1, "majorVersion": MAJOR_VERSION, "minorVersion": 0 }),
            Some(caller),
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
        "presentationTriggerIndex" => {
            playlist_item(shared, request).and_then(|cue| live("show_cue", cue))
        }
        "looksTrigger" => {
            let id = request
                .get("lookID")
                .and_then(Value::as_str)
                .unwrap_or_default();
            LOOKS
                .iter()
                .find(|look| look.0 == id)
                .ok_or_else(|| "no look has this id".to_owned())
                .and_then(|&(_, _, audience, stream)| {
                    live(
                        "set_look",
                        json!({ "audience": layers(audience), "stream": layers(stream) }),
                    )
                })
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

/// A playlist item's slide by ProPresenter's path, `playlist:item`, each counting from 0 in the
/// Playlists shelf's order, and its slide index counting from 0.
fn playlist_item(shared: &Shared, request: &Value) -> Result<Value, String> {
    let path = request
        .get("presentationPath")
        .and_then(Value::as_str)
        .unwrap_or_default();
    let (playlist, item) = path
        .split_once(':')
        .and_then(|(playlist, item)| {
            Some((playlist.parse::<usize>().ok()?, item.parse::<usize>().ok()?))
        })
        .ok_or("the presentation path must be playlist:item, such as 0:2")?;
    let slide = index(request, "slideIndex").ok_or("the slide index must be a whole number")?;
    let playlist = shared
        .songs
        .playlists()
        .playlists
        .into_iter()
        .nth(playlist)
        .ok_or("no playlist is at this number")?;
    let cue = playlist
        .items
        .get(item)
        .ok_or("the playlist has no item at this number")?;
    Ok(json!({ "cue": cue, "slide": slide, "from": { "playlist": playlist.id, "at": item } }))
}

/// ProPresenter sends its numbers as strings, and some modules as numbers.
fn index(request: &Value, field: &str) -> Option<usize> {
    match request.get(field)? {
        Value::String(text) => text.trim().parse().ok(),
        number => usize::try_from(number.as_u64()?).ok(),
    }
}

fn layers([slide, media, message, props, lower_third]: Layers) -> Value {
    json!({ "slide": slide, "media": media, "message": message, "props": props, "lower_third": lower_third })
}

/// The looks Companion offers on a button, and which one the screens show now.
async fn looks(shared: &Shared) -> Option<Value> {
    let state = ask(&shared.proxy, None, UserEvent::State).await.ok()?;
    let look = serde_json::to_value(state.screens.look).ok()?;
    let active = LOOKS
        .iter()
        .find(|&&(_, _, audience, stream)| {
            look.get("audience") == Some(&layers(audience))
                && look.get("stream") == Some(&layers(stream))
        })
        .map_or(
            json!({ "lookID": "", "lookName": "Custom" }),
            |look| json!({ "lookID": look.0, "lookName": look.1 }),
        );
    let looks: Vec<Value> = LOOKS
        .iter()
        .map(|look| json!({ "lookID": look.0, "lookName": look.1 }))
        .collect();
    Some(json!({ "action": "looksRequest", "looks": looks, "activeLook": active }))
}

async fn run(shared: &Shared, caller: &Caller, command: Command) -> Result<(), String> {
    let id = command.kind().operation().id;
    let response = super::run(State(shared.clone()), Extension(caller.clone()), command).await;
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
