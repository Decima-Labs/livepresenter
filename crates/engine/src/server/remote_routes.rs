//! The phone remote: its switch and pairing on this Mac's API, and the page phones on the
//! church's network pair with. That page has its own small listener, apart from the API's, so a
//! paired phone can step the live cue on and back, put up a playlist's item, switch the screens
//! to a look and clear them, or only watch the live slide, its notes and the clock, and nothing else.

use std::net::{IpAddr, Ipv4Addr, SocketAddr};
use std::pin::Pin;
use std::sync::{Arc, OnceLock};
use std::task::{Context, Poll};
use std::time::Duration;

use axum::body::HttpBody;
use axum::extract::rejection::{JsonRejection, QueryRejection};
use axum::extract::{ConnectInfo, DefaultBodyLimit, Extension, Path, Query, Request, State};
use axum::http::{HeaderMap, HeaderValue, Method, StatusCode, header};
use axum::middleware::Next;
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post};
use axum::serve::ListenerExt;
use axum::{Json, Router};
use http_body_util::BodyExt;
use livepresenter_api::library::{
    Cue, MediaId, MediaKind, Playlist, PlaylistId, PlaylistPlace, Slide,
};
use livepresenter_api::props::{ClearProp, ShowProp};
use livepresenter_api::remote::{
    DEFAULT_PORT, LABEL_MAX_CHARS, PAIRED_FOR_DAYS, PairPhone, PhoneRole, RemoteOn, RemoteStatus,
};
use livepresenter_api::screen_looks::UseLook;
use livepresenter_api::stage::StageScreen;
use livepresenter_api::timers::TimerReading;
use livepresenter_api::{Clear, Command, Live, LiveCmd, ProblemCode, Scope, ShowCue, routes};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::io::{AsyncRead, AsyncWrite, ReadBuf};
use tokio::net::{TcpListener, TcpStream};
use tokio::sync::{OwnedSemaphorePermit, Semaphore, oneshot};
use tokio::time::{Instant, Sleep};

use super::{
    Access, Shared, Step, ask, cue_slides, end_on, guarded, holding, landed_on, look_routes,
    next_within, object_body, perform, placed, problem, sound, stage_routes,
};
use crate::app::UserEvent;
use crate::remote::Login;
use crate::tokens::{Caller, hex};

const COOKIE: &str = "lp_remote";
const COOKIE_LASTS_S: u32 = PAIRED_FOR_DAYS * 24 * 60 * 60;
/// Every open connection holds a file the engine shares with its own API, so a flood of idle
/// connections from the network could otherwise leave this Mac's apps unable to reach it.
const CONNECTIONS_MAX: usize = 32;
/// One computer trickling bytes can hold a connection open for good, so each may hold only a
/// few of them and the rest stay free for everyone else.
const PEER_CONNECTIONS_MAX: usize = 6;
/// A phone polls every 1.5 s, so a connection quiet for this long has been left behind.
const IDLE_FOR: Duration = Duration::from_secs(20);
const BODY_MAX_BYTES: usize = 1024;
const PAGE: &str = include_str!("remote/index.html");
const SCRIPT: &str = include_str!("remote/remote.js");
const STYLE: &str = include_str!("remote/remote.css");
const LOCKED_DOWN: &str = "default-src 'none'; script-src 'self'; style-src 'self'; connect-src 'self'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'";

#[derive(Debug)]
pub(super) struct Lan {
    port: u16,
    stop: oneshot::Sender<()>,
}

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;

pub(super) fn routes() -> Router<Shared> {
    Router::new()
        .route(
            routes::REMOTE,
            guarded(Access::Scope(Scope::Admin), get(status)).merge(guarded(
                Access::Person(Scope::Admin),
                post(turn_on).delete(turn_off),
            )),
        )
        .route(
            routes::REMOTE_PAIR,
            guarded(Access::Person(Scope::Admin), post(pair)),
        )
        .route(
            routes::REMOTE_PHONE,
            guarded(Access::Person(Scope::Admin), axum::routing::delete(revoke)),
        )
}

/// Opens the page to phones again after a restart, when the remote was left on.
pub(super) async fn open_kept(shared: &Shared) {
    let Some(port) = shared.remote.port() else {
        return;
    };
    if let Ok(listener) = bind(port).await {
        *shared.lan.lock().await = Some(start(shared, listener, port));
    } else {
        tracing::error!(
            port,
            "another program holds the phone remote's port; phones can't reach the screens until it is turned on again"
        );
    }
}

async fn status(State(shared): State<Shared>) -> Json<RemoteStatus> {
    Json(described(&shared).await)
}

async fn described(shared: &Shared) -> RemoteStatus {
    let Some(port) = shared.lan.lock().await.as_ref().map(|lan| lan.port) else {
        return RemoteStatus::Off;
    };
    RemoteStatus::On {
        port,
        address: format!("http://{}:{port}", mac_name().await),
        phones: shared.remote.phones(),
        pairing: shared.remote.pairing(),
    }
}

async fn turn_on(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let on = match object_body::<RemoteOn>(body) {
        Ok(on) => on,
        Err(response) => return *response,
    };
    let port = on.port.unwrap_or(DEFAULT_PORT);
    if port == 0 {
        return problem(ProblemCode::InvalidRequest, "the port must be 1 to 65535");
    }
    let mut lan = shared.lan.lock().await;
    let fresh = if lan.as_ref().is_some_and(|lan| lan.port == port) {
        None
    } else {
        match bind(port).await {
            Ok(listener) => Some(listener),
            Err(response) => return response,
        }
    };
    let remote = Arc::clone(&shared.remote);
    match tokio::task::spawn_blocking(move || remote.turn_on(port)).await {
        Ok(Ok(())) => {}
        Ok(Err(error)) => return store_failed(&error),
        Err(error) => return store_failed(&error.into()),
    }
    if let Some(listener) = fresh {
        if let Some(old) = lan.take() {
            let _ = old.stop.send(());
        }
        *lan = Some(start(&shared, listener, port));
    }
    drop(lan);
    tracing::info!(by = caller.id, port, "turned the phone remote on");
    Json(described(&shared).await).into_response()
}

async fn turn_off(State(shared): State<Shared>, Extension(caller): Extension<Caller>) -> Response {
    let mut lan = shared.lan.lock().await;
    if let Some(old) = lan.take() {
        let _ = old.stop.send(());
    }
    let remote = Arc::clone(&shared.remote);
    let forgot = tokio::task::spawn_blocking(move || remote.turn_off()).await;
    drop(lan);
    match forgot {
        Ok(Ok(())) => {}
        Ok(Err(error)) => return store_failed(&error),
        Err(error) => return store_failed(&error.into()),
    }
    tracing::info!(by = caller.id, "turned the phone remote off");
    Json(RemoteStatus::Off).into_response()
}

fn store_failed(error: &anyhow::Error) -> Response {
    tracing::error!(
        error = format!("{error:#}"),
        "couldn't keep the phone remote's settings"
    );
    problem(ProblemCode::RemoteStoreFailed, "see the engine log")
}

async fn pair(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    let ask = match object_body::<PairPhone>(body) {
        Ok(ask) => ask,
        Err(response) => return *response,
    };
    if ask
        .label
        .as_ref()
        .is_some_and(|label| label.chars().count() > LABEL_MAX_CHARS)
    {
        return problem(
            ProblemCode::InvalidRequest,
            &format!("the label must be {LABEL_MAX_CHARS} characters or fewer"),
        );
    }
    match shared.remote.pair(ask.label.as_deref(), ask.role) {
        Ok(Some(pin)) => {
            tracing::info!(by = caller.id, role = ?pin.role, "showed a PIN to pair a phone");
            Json(pin).into_response()
        }
        Ok(None) => problem(ProblemCode::RemoteOff, "turn the phone remote on first"),
        Err(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't make a pairing PIN");
            problem(ProblemCode::RemoteStoreFailed, "see the engine log")
        }
    }
}

async fn revoke(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    Path(id): Path<String>,
) -> Response {
    let remote = Arc::clone(&shared.remote);
    let gone = {
        let id = id.clone();
        tokio::task::spawn_blocking(move || remote.revoke(&id)).await
    };
    match gone {
        Ok(Ok(true)) => {}
        Ok(Ok(false)) => {
            return problem(ProblemCode::PhoneNotFound, "it may already be unpaired");
        }
        Ok(Err(error)) => return store_failed(&error),
        Err(error) => return store_failed(&error.into()),
    }
    tracing::info!(
        by = caller.id,
        phone = id,
        "unpaired a phone from the remote"
    );
    Json(described(&shared).await).into_response()
}

async fn bind(port: u16) -> Result<TcpListener, Response> {
    TcpListener::bind(SocketAddr::from((Ipv4Addr::UNSPECIFIED, port)))
        .await
        .map_err(|error| {
            if error.kind() == std::io::ErrorKind::AddrInUse {
                problem(
                    ProblemCode::RemotePortTaken,
                    &format!("port {port} is in use"),
                )
            } else {
                problem(
                    ProblemCode::InvalidRequest,
                    &format!("the remote can't listen on port {port}: {error}"),
                )
            }
        })
}

fn start(shared: &Shared, listener: TcpListener, port: u16) -> Lan {
    let (stop, stopped) = oneshot::channel::<()>();
    let app = lan_router(shared.clone()).into_make_service_with_connect_info::<SocketAddr>();
    // axum gives peer addresses only to its own listeners and to tapped ones.
    let listener = capped(listener).tap_io(|_| {});
    tokio::spawn(async move {
        let served = axum::serve(listener, app)
            .with_graceful_shutdown(async move {
                let _ = stopped.await;
            })
            .await;
        if let Err(error) = served {
            tracing::error!(%error, "the phone remote stopped");
        }
    });
    tracing::info!(port, "the phone remote is listening on this Mac's network");
    Lan { port, stop }
}

/// This Mac's Bonjour name, which phones on the same network resolve.
pub(super) async fn mac_name() -> String {
    static NAME: OnceLock<String> = OnceLock::new();
    if let Some(name) = NAME.get() {
        return name.clone();
    }
    let found = tokio::task::spawn_blocking(|| {
        let out = std::process::Command::new("/usr/sbin/scutil")
            .args(["--get", "LocalHostName"])
            .output()
            .ok()
            .filter(|out| out.status.success())?;
        let name = String::from_utf8(out.stdout).ok()?.trim().to_owned();
        (!name.is_empty() && name.chars().all(|c| c.is_ascii_alphanumeric() || c == '-'))
            .then_some(name)
    })
    .await
    .ok()
    .flatten();
    let name = found.map_or_else(
        || "this-mac.local".to_owned(),
        |name| format!("{name}.local"),
    );
    NAME.get_or_init(|| name).clone()
}

fn lan_router(shared: Shared) -> Router {
    type Phone = ConnectInfo<SocketAddr>;
    Router::new()
        .route(
            "/",
            get(|| async { file(PAGE, "text/html; charset=utf-8") }),
        )
        .route(
            "/remote.js",
            get(|| async { file(SCRIPT, "text/javascript; charset=utf-8") }),
        )
        .route(
            "/remote.css",
            get(|| async { file(STYLE, "text/css; charset=utf-8") }),
        )
        .route("/login", post(login))
        .route("/logout", post(logout))
        .route("/state", get(now))
        .route(
            "/next",
            post(|State(shared): State<Shared>, ConnectInfo(peer): Phone| {
                step(shared, peer, LiveCmd::Next(livepresenter_api::Next {}))
            }),
        )
        .route(
            "/back",
            post(|State(shared): State<Shared>, ConnectInfo(peer): Phone| {
                step(shared, peer, LiveCmd::Back(livepresenter_api::Back {}))
            }),
        )
        .route("/clear", post(clear))
        .route("/playlists", get(playlists))
        .route("/playlist", get(playlist))
        .route("/go", post(go))
        .route("/looks", get(looks))
        .route("/look", post(use_look))
        .route("/props", get(props))
        .route("/prop", post(toggle_prop))
        .layer(DefaultBodyLimit::max(BODY_MAX_BYTES))
        .layer(axum::middleware::from_fn_with_state(
            shared.clone(),
            lan_guard,
        ))
        .with_state(shared)
}

fn file(body: &'static str, kind: &'static str) -> Response {
    ([(header::CONTENT_TYPE, kind)], body).into_response()
}

fn refused(status: StatusCode, why: &str) -> Response {
    (status, Json(serde_json::json!({ "error": why }))).into_response()
}

async fn lan_guard(
    State(shared): State<Shared>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    request: Request,
    next: Next,
) -> Response {
    let mut response = match guarded_whole(&shared, peer.ip(), request).await {
        Err(response) => response,
        Ok(request) => next.run(request).await,
    };
    let headers = response.headers_mut();
    for (name, value) in [
        (header::CACHE_CONTROL, "no-store"),
        (header::X_CONTENT_TYPE_OPTIONS, "nosniff"),
        (header::X_FRAME_OPTIONS, "DENY"),
        (header::REFERRER_POLICY, "no-referrer"),
        (header::CONTENT_SECURITY_POLICY, LOCKED_DOWN),
    ] {
        headers.insert(name, HeaderValue::from_static(value));
    }
    response
}

/// The request with its whole body read, checked before the body is read and again after, so a
/// phone unpaired while its body trickles in is refused.
async fn guarded_whole(
    shared: &Shared,
    peer: IpAddr,
    request: Request,
) -> Result<Request, Response> {
    let check = |request: &Request| {
        lan_refusal(
            shared,
            peer,
            request.method(),
            request.uri().path(),
            request.headers(),
        )
    };
    check(&request)?;
    let (parts, body) = request.into_parts();
    let Ok(bytes) = axum::body::to_bytes(body, BODY_MAX_BYTES).await else {
        return Err(refused(
            StatusCode::PAYLOAD_TOO_LARGE,
            "that request is too big",
        ));
    };
    let mut request = Request::from_parts(parts, axum::body::Body::from(bytes));
    if let Some(role) = check(&request)? {
        request.extensions_mut().insert(role);
    }
    Ok(request)
}

/// The paired phone's role once every guard passes, or None for the page and pairing, which
/// need no phone.
fn lan_refusal(
    shared: &Shared,
    peer: IpAddr,
    method: &Method,
    path: &str,
    headers: &HeaderMap,
) -> Result<Option<PhoneRole>, Response> {
    if !nearby(peer) {
        tracing::warn!(%peer, "refused the phone remote to a device outside this network");
        return Err(refused(
            StatusCode::FORBIDDEN,
            "only devices on this network may use the remote",
        ));
    }
    let Some(host) = headers
        .get(header::HOST)
        .and_then(|host| host.to_str().ok())
        .filter(|host| own_name(host))
    else {
        return Err(refused(
            StatusCode::MISDIRECTED_REQUEST,
            "open the remote by this Mac's .local name or its address",
        ));
    };
    if headers
        .get(header::ORIGIN)
        .is_some_and(|origin| origin.as_bytes() != format!("http://{host}").as_bytes())
    {
        return Err(refused(
            StatusCode::FORBIDDEN,
            "another site can't use the remote",
        ));
    }
    let json = headers
        .get(header::CONTENT_TYPE)
        .and_then(|kind| kind.to_str().ok())
        .and_then(|kind| kind.split(';').next())
        .is_some_and(|kind| kind.trim().eq_ignore_ascii_case("application/json"));
    if method == Method::POST && !json {
        return Err(refused(
            StatusCode::UNSUPPORTED_MEDIA_TYPE,
            "send the body as JSON",
        ));
    }
    if matches!(path, "/" | "/remote.js" | "/remote.css" | "/login") {
        return Ok(None);
    }
    let Some(role) = cookies(headers).find_map(|cookie| shared.remote.phone(cookie)) else {
        return Err(refused(StatusCode::UNAUTHORIZED, "pair this phone first"));
    };
    if role == PhoneRole::View && method == Method::POST && path != "/logout" {
        return Err(refused(
            StatusCode::FORBIDDEN,
            "this phone only watches; it can't change the screens",
        ));
    }
    Ok(Some(role))
}

/// A device on this Mac's own network: a private or link-local address, or this Mac itself.
pub(super) fn nearby(peer: IpAddr) -> bool {
    match peer {
        IpAddr::V4(v4) => v4.is_private() || v4.is_link_local() || v4.is_loopback(),
        IpAddr::V6(v6) => v6.is_loopback(),
    }
}

/// A Host a phone sends when it opened this Mac by address or .local name. Any other name is a
/// web page that pointed its own domain at this Mac, so it is refused.
pub(super) fn own_name(host: &str) -> bool {
    let name = host
        .rsplit_once(':')
        .filter(|(_, port)| port.parse::<u16>().is_ok())
        .map_or(host, |(name, _)| name);
    name.parse::<Ipv4Addr>().is_ok()
        || name.eq_ignore_ascii_case("localhost")
        || name.len() <= 253
            && name.strip_suffix(".local").is_some_and(|label| {
                !label.is_empty()
                    && label
                        .chars()
                        .all(|c| c.is_ascii_alphanumeric() || c == '-' || c == '.')
            })
}

/// Every value the request sends under the remote's cookie name, since a page on another port of
/// this Mac can set one of its own ahead of the phone's.
fn cookies(headers: &HeaderMap) -> impl Iterator<Item = &str> {
    headers
        .get_all(header::COOKIE)
        .iter()
        .filter_map(|value| value.to_str().ok())
        .flat_map(|value| value.split(';'))
        .filter_map(|pair| pair.trim().strip_prefix(COOKIE)?.strip_prefix('='))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PinTyped {
    pin: String,
}

async fn login(
    State(shared): State<Shared>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    body: Result<Json<PinTyped>, JsonRejection>,
) -> Response {
    let pin = match body {
        Ok(Json(PinTyped { pin })) => pin,
        Err(rejection) => return refused(rejection.status(), "send the PIN as JSON"),
    };
    match shared.remote.login(peer.ip(), pin.trim()) {
        Ok(Login::In { cookie, label }) => {
            tracing::info!(peer = %peer.ip(), label, "a phone paired with the remote");
            let set = format!(
                "{COOKIE}={cookie}; HttpOnly; SameSite=Strict; Path=/; Max-Age={COOKIE_LASTS_S}"
            );
            (StatusCode::NO_CONTENT, [(header::SET_COOKIE, set)]).into_response()
        }
        Ok(Login::Wrong) => {
            tracing::warn!(peer = %peer.ip(), "a wrong PIN for the phone remote");
            refused(
                StatusCode::UNAUTHORIZED,
                "that isn't the PIN, or it has run out; ask for a new one in Setup",
            )
        }
        Ok(Login::Locked(wait)) => {
            let seconds = wait.as_secs().max(1);
            tracing::warn!(peer = %peer.ip(), seconds, "refused a phone that guessed wrong too often");
            let mut response = refused(
                StatusCode::TOO_MANY_REQUESTS,
                &format!("too many wrong PINs; try again in {seconds} seconds"),
            );
            response
                .headers_mut()
                .insert(header::RETRY_AFTER, HeaderValue::from(seconds));
            response
        }
        Err(error) => {
            tracing::error!(error = format!("{error:#}"), "couldn't pair a phone");
            refused(
                StatusCode::INTERNAL_SERVER_ERROR,
                "the remote couldn't pair this phone",
            )
        }
    }
}

async fn logout(State(shared): State<Shared>, headers: HeaderMap) -> Response {
    if let Some(error) = cookies(&headers).find_map(|session| shared.remote.sign_out(session).err())
    {
        tracing::error!(
            error = format!("{error:#}"),
            "couldn't unpair a phone that asked to"
        );
        return refused(
            StatusCode::INTERNAL_SERVER_ERROR,
            "the remote couldn't unpair this phone",
        );
    }
    let gone = format!("{COOKIE}=; HttpOnly; SameSite=Strict; Path=/; Max-Age=0");
    (StatusCode::NO_CONTENT, [(header::SET_COOKIE, gone)]).into_response()
}

/// What the phone shows: what it may do, the live slide's words, the next slide's, where in the
/// item it is, where the item it went up from now is in its playlist, that playlist's
/// [`list_mark`] or the one the phone asks about, the slide's notes, the look the screens show and
/// this Mac's clock, and the props up. For the band, it carries what the stage screen does
/// too: the words with their chords, the stage message, the timer, the item up next and the
/// video's time left.
#[derive(Debug, Default, Serialize)]
struct Showing {
    props: Vec<MediaId>,
    chords: Option<String>,
    message: Option<String>,
    timer: Option<TimerReading>,
    up_next: Option<String>,
    video_left: Option<String>,
    role: Option<PhoneRole>,
    live: Option<String>,
    next: Option<String>,
    slide: Option<u32>,
    slides: Option<u32>,
    from: Option<PlaylistPlace>,
    list: Option<String>,
    notes: Option<String>,
    look: Option<String>,
    clock: String,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Listed {
    playlist: Option<PlaylistId>,
}

async fn now(
    State(shared): State<Shared>,
    Extension(role): Extension<PhoneRole>,
    listed: Result<Query<Listed>, QueryRejection>,
) -> Response {
    let Ok(Query(Listed { playlist })) = listed else {
        return refused(
            StatusCode::BAD_REQUEST,
            "name the playlist shown as ?playlist=<id>",
        );
    };
    shown_to(&shared, role, playlist).await
}

async fn shown_to(shared: &Shared, role: PhoneRole, listed: Option<PlaylistId>) -> Response {
    let showing = match showing(shared).await {
        Ok(showing) => showing,
        Err(response) => return response,
    };
    let list = listed
        .as_ref()
        .or_else(|| showing.from.as_ref().map(|from| &from.playlist))
        .and_then(|id| shared.songs.playlist(id))
        .map(|playlist| list_mark(&playlist));
    Json(Showing {
        role: Some(role),
        list,
        ..showing
    })
    .into_response()
}

async fn showing(shared: &Shared) -> Result<Showing, Response> {
    let band = stage_routes::view(shared, StageScreen::Stage, None, None).await?;
    let state = ask(&shared.proxy, None, UserEvent::State).await?;
    let clock = jiff::ZonedDateTime::now().strftime("%-I:%M %p").to_string();
    let look = look_routes::showing(shared, &state.screens).map(|(id, _)| id);
    Ok(Showing {
        props: state.props.into_iter().map(|prop| prop.media).collect(),
        look,
        clock,
        chords: band.chords.map(|chords| chords.as_str().to_owned()),
        message: band.note.map(|note| note.as_str().to_owned()),
        timer: band.timer,
        up_next: band.up_next,
        video_left: band.video_left,
        ..match state.live {
            Live::Nothing => Showing::default(),
            Live::Text { text, .. } => Showing {
                live: Some(text.as_str().to_owned()),
                ..Showing::default()
            },
            Live::Cue {
                cue,
                index,
                slide,
                from,
            } => {
                let count = cue_slides(shared, &cue).ok().map(|slides| slides.len());
                let within =
                    count.is_some_and(|count| usize::try_from(index).is_ok_and(|at| at < count));
                Showing {
                    live: Some(words(&slide)),
                    next: next_within(shared, &cue, index).as_ref().map(words),
                    slide: within.then_some(index),
                    slides: count.map(|count| u32::try_from(count).unwrap_or(u32::MAX)),
                    from: from.and_then(|from| live_place(shared, &from, &cue)),
                    notes: match &slide {
                        Slide::Page { notes, .. } | Slide::Text { notes, .. } => {
                            notes.as_ref().map(|notes| notes.as_str().to_owned())
                        }
                        _ => None,
                    },
                    ..Showing::default()
                }
            }
        }
    })
}

fn words(slide: &Slide) -> String {
    match slide {
        Slide::Text { text, .. } => text.as_str().to_owned(),
        Slide::Page {
            title: Some(title), ..
        } => title.as_str().to_owned(),
        Slide::Page { page, .. } => format!("Page {}", page.saturating_add(1)),
        Slide::Video { .. } => "A video".to_owned(),
        Slide::Input { .. } => "A camera or capture input".to_owned(),
        Slide::Layout { layout } => format!("The layout {layout}"),
    }
}

async fn step(shared: Shared, peer: SocketAddr, step: LiveCmd) -> Response {
    let turn = Arc::clone(&shared.live).lock_owned().await;
    tracing::info!(peer = %peer.ip(), ?step, "the phone remote stepped the live cue");
    let mut shown = perform(&shared, Command::Live(step), holding(turn)).await;
    if shown.status() == StatusCode::NOT_FOUND {
        *shown.status_mut() = StatusCode::CONFLICT;
    }
    answered(&shared, shown).await
}

/// Clears what the body names, as `livepresenter live clear` does: `{}` or `{"layers":"all"}`
/// for everything, or a list of the slide, media, message and props layers.
async fn clear(
    State(shared): State<Shared>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    body: Body,
) -> Response {
    let clear = match object_body::<Clear>(body) {
        Ok(clear) => clear,
        Err(response) => return *response,
    };
    let turn = Arc::clone(&shared.live).lock_owned().await;
    tracing::info!(peer = %peer.ip(), layers = ?clear.layers, "the phone remote cleared the screens");
    let shown = perform(&shared, Command::Live(LiveCmd::Clear(clear)), holding(turn)).await;
    answered(&shared, shown).await
}

/// A playlist by its id and name, for the phone's list of them.
#[derive(Debug, Serialize)]
struct PlaylistName {
    id: PlaylistId,
    name: String,
}

async fn playlists(State(shared): State<Shared>) -> Response {
    let playlists: Vec<PlaylistName> = shared
        .songs
        .playlists()
        .playlists
        .into_iter()
        .map(|playlist| PlaylistName {
            id: playlist.id,
            name: playlist.name.as_str().to_owned(),
        })
        .collect();
    Json(serde_json::json!({ "playlists": playlists })).into_response()
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Which {
    playlist: PlaylistId,
}

/// One playlist's items, and the mark that changes when they do.
#[derive(Debug, Serialize)]
struct PlaylistItems {
    id: PlaylistId,
    name: String,
    list: String,
    items: Vec<PlaylistItem>,
}

/// An item by the name the operator sees, and the one a tap on it sends back.
#[derive(Debug, Serialize)]
struct PlaylistItem {
    title: String,
    /// `header` or `placeholder`, which a tap can't put up.
    #[serde(skip_serializing_if = "Option::is_none")]
    inert: Option<&'static str>,
    item: Tapped,
}

/// Which of a playlist's items a phone means, told apart from the others in the list it read.
#[derive(Debug, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Tapped {
    /// The [`exactly`] of the item, and which of the list's copies of it this is.
    same: String,
    copy: usize,
    copies: usize,
    /// Its [`identity`], when nothing else in the list has it.
    only: Option<String>,
}

/// What an item shows, whatever place, arrangement, look or timing the operator gives it, so a
/// phone's list read before a change still names the item its finger is on.
fn identity(cue: &Cue) -> String {
    let named = match cue {
        Cue::Song { song, .. } => format!("song {song}"),
        Cue::Scripture { bible, passage, .. } => {
            format!(
                "scripture {bible} {}",
                crate::bibles::write_passage(passage)
            )
        }
        Cue::Media { media, .. } => format!("media {media}"),
        Cue::Input { input, .. } => format!("input {input}"),
        Cue::Layout { layout, .. } => format!("layout {layout}"),
        Cue::Timer { timer, .. } => format!("timer {timer}"),
        Cue::Placeholder { title } => format!("placeholder {}", title.as_str()),
        Cue::Header { title, .. } => format!("header {}", title.as_str()),
    };
    hex(&Sha256::digest(named.as_bytes()))
}

/// An item with its arrangement and look, so a song and its reprise in another are told apart.
fn exactly(cue: &Cue) -> String {
    hex(&Sha256::digest(format!("{:?}", cue.bare()).as_bytes()))
}

/// Changes whenever the playlist's items or their order do, so a phone knows to read them again.
fn list_mark(playlist: &Playlist) -> String {
    let mut mark = Sha256::new_with_prefix(playlist.id.to_string());
    for cue in &playlist.items {
        mark.update(exactly(cue));
    }
    hex(&mark.finalize())
}

/// Each item as a phone names it.
fn tappable(items: &[Cue]) -> Vec<Tapped> {
    let same: Vec<String> = items.iter().map(exactly).collect();
    let shows: Vec<String> = items.iter().map(identity).collect();
    same.iter()
        .zip(&shows)
        .enumerate()
        .map(|(at, (this, shown))| Tapped {
            same: this.clone(),
            copy: same.iter().take(at).filter(|other| *other == this).count(),
            copies: same.iter().filter(|other| *other == this).count(),
            only: (shows.iter().filter(|other| *other == shown).count() == 1)
                .then(|| shown.clone()),
        })
        .collect()
}

/// The item a phone means, wherever it is now: the same copy of it, or the nearest when copies came
/// or went, or else the one item that shows the same, if the phone's list had only one too.
fn found(items: &[Cue], at: u32, item: &Tapped) -> Option<(u32, Cue)> {
    let now = tappable(items);
    let nearest = |means: &dyn Fn(&Tapped) -> bool| {
        (0..)
            .zip(&now)
            .filter(|(_, one)| means(one))
            .map(|(place, _)| place)
            .min_by_key(|place| at.abs_diff(*place))
    };
    let place =
        nearest(&|one| one.same == item.same && one.copy == item.copy && one.copies == item.copies)
            .or_else(|| nearest(&|one| one.same == item.same))
            .or_else(|| nearest(&|one| item.only.is_some() && one.only == item.only))?;
    let cue = items.get(usize::try_from(place).ok()?)?;
    Some((place, cue.clone()))
}

/// Where the live item now is in its playlist, still found when it has been given another
/// arrangement or look since, as long as nothing else there shows the same.
fn live_place(shared: &Shared, from: &PlaylistPlace, cue: &Cue) -> Option<PlaylistPlace> {
    if let Some(place) = placed(shared, from.clone(), cue) {
        return Some(place);
    }
    let items = shared.songs.playlist(&from.playlist)?.items;
    let shown = identity(cue);
    let mut alike = (0..)
        .zip(&items)
        .filter(|(_, item)| identity(item) == shown);
    let (at, _) = alike.next()?;
    alike
        .next()
        .is_none()
        .then(|| PlaylistPlace { at, ..from.clone() })
}

async fn playlist(
    State(shared): State<Shared>,
    which: Result<Query<Which>, QueryRejection>,
) -> Response {
    let Ok(Query(Which { playlist })) = which else {
        return refused(
            StatusCode::BAD_REQUEST,
            "name the playlist as ?playlist=<id>",
        );
    };
    let Some(found) = shared.songs.playlist(&playlist) else {
        return refused(StatusCode::NOT_FOUND, "no playlist has that id");
    };
    let items = found
        .items
        .iter()
        .zip(tappable(&found.items))
        .map(|(cue, item)| PlaylistItem {
            title: titled(&shared, cue),
            inert: match cue {
                Cue::Header { .. } => Some("header"),
                Cue::Placeholder { .. } => Some("placeholder"),
                _ => None,
            },
            item,
        })
        .collect();
    Json(PlaylistItems {
        list: list_mark(&found),
        id: found.id,
        name: found.name.as_str().to_owned(),
        items,
    })
    .into_response()
}

/// What the operator's playlist calls an item.
pub(super) fn titled(shared: &Shared, cue: &Cue) -> String {
    match cue {
        Cue::Song { song, .. } => shared
            .songs
            .find(song)
            .map_or_else(|| song.to_string(), |found| found.title.as_str().to_owned()),
        Cue::Scripture { passage, .. } => crate::bibles::write_passage(passage),
        Cue::Media { media, .. } => shared
            .media
            .list()
            .media
            .into_iter()
            .find(|found| found.id == *media)
            .map_or_else(|| media.to_string(), |found| found.name.as_str().to_owned()),
        Cue::Input { input, .. } => format!("Camera {input}"),
        Cue::Layout { layout, .. } => format!("Layout {layout}"),
        Cue::Placeholder { title } | Cue::Header { title, .. } => title.as_str().to_owned(),
        Cue::Timer { timer, .. } => shared
            .timers
            .find(timer)
            .map_or_else(|| timer.to_string(), |found| found.name.as_str().to_owned()),
    }
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Go {
    playlist: PlaylistId,
    at: u32,
    item: Tapped,
}

/// Puts a playlist's item up from its first slide, as tapping it in the operator's playlist does,
/// so Next and Back then run on through that playlist.
async fn go(
    State(shared): State<Shared>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    body: Body,
) -> Response {
    let Go { playlist, at, item } = match object_body::<Go>(body) {
        Ok(go) => go,
        Err(response) => return *response,
    };
    let Some((at, cue)) = shared
        .songs
        .playlist(&playlist)
        .and_then(|playlist| found(&playlist.items, at, &item))
    else {
        return refused(StatusCode::NOT_FOUND, "that playlist has no such item");
    };
    let turn = Arc::clone(&shared.live).lock_owned().await;
    tracing::info!(peer = %peer.ip(), %playlist, at, "the phone remote put up a playlist item");
    if let Some(media) = sound(&shared, &cue) {
        let played = landed_on(&shared, Some(PlaylistPlace { playlist, at }), media).await;
        drop(turn);
        return answered(&shared, played).await;
    }
    let show = ShowCue {
        slide: end_on(&shared, &cue, Step::Next).unwrap_or(0),
        cue,
        from: Some(PlaylistPlace { playlist, at }),
    };
    let shown = perform(
        &shared,
        Command::Live(LiveCmd::ShowCue(show)),
        holding(turn),
    )
    .await;
    answered(&shared, shown).await
}

/// The four built-in looks, then the church's own in its order, each by id and name.
async fn looks(State(shared): State<Shared>) -> Response {
    let looks: Vec<serde_json::Value> = look_routes::every(&shared)
        .into_iter()
        .map(|(id, name)| serde_json::json!({ "id": id, "name": name }))
        .collect();
    Json(serde_json::json!({ "looks": looks })).into_response()
}

/// Switches the screens to a look, as `livepresenter look use` does.
async fn use_look(
    State(shared): State<Shared>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    body: Body,
) -> Response {
    let chosen = match object_body::<UseLook>(body) {
        Ok(chosen) => chosen,
        Err(response) => return *response,
    };
    let turn = Arc::clone(&shared.live).lock_owned().await;
    tracing::info!(peer = %peer.ip(), look = %chosen.look, "the phone remote switched the look");
    let shown = perform(
        &shared,
        Command::Live(LiveCmd::UseLook(chosen)),
        holding(turn),
    )
    .await;
    answered(&shared, shown).await
}

/// The most pictures the phone lists to put up as props, so a large library stays one short list.
const PHONE_PROPS_MAX: usize = 60;

/// The pictures in Media the phone can put up as props.
async fn props(State(shared): State<Shared>) -> Response {
    let props: Vec<serde_json::Value> = shared
        .media
        .list()
        .media
        .into_iter()
        .filter(|item| item.kind == MediaKind::Image)
        .take(PHONE_PROPS_MAX)
        .map(|item| serde_json::json!({ "id": item.id, "name": item.name }))
        .collect();
    Json(serde_json::json!({ "props": props })).into_response()
}

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
struct PhoneProp {
    media: MediaId,
}

/// Puts a prop up above the others, or takes that one prop down when it is already up.
async fn toggle_prop(
    State(shared): State<Shared>,
    ConnectInfo(peer): ConnectInfo<SocketAddr>,
    body: Body,
) -> Response {
    let chosen = match object_body::<PhoneProp>(body) {
        Ok(chosen) => chosen,
        Err(response) => return *response,
    };
    let state = match ask(&shared.proxy, None, UserEvent::State).await {
        Ok(state) => state,
        Err(response) => return response,
    };
    let up = state.props.iter().any(|prop| prop.media == chosen.media);
    let command = if up {
        LiveCmd::ClearProp(ClearProp {
            media: Some(chosen.media.clone()),
        })
    } else {
        LiveCmd::ShowProp(ShowProp {
            media: chosen.media.clone(),
            place: None,
            transition: None,
        })
    };
    let turn = Arc::clone(&shared.live).lock_owned().await;
    tracing::info!(peer = %peer.ip(), prop = %chosen.media, up = !up, "the phone remote changed a prop");
    let shown = perform(&shared, Command::Live(command), holding(turn)).await;
    answered(&shared, shown).await
}

async fn answered(shared: &Shared, shown: Response) -> Response {
    if !shown.status().is_success() {
        return shown;
    }
    shown_to(shared, PhoneRole::Control, None).await
}

pub(super) fn capped(listener: TcpListener) -> Capped {
    Capped {
        listener,
        open: Arc::new(Semaphore::new(CONNECTIONS_MAX)),
        peers: Arc::default(),
        waiting: Waiting::default(),
    }
}

/// The connections waiting on an answer, by their peer's address and port. The peer has nothing
/// more to send until it gets one, so its silence doesn't mean it was left behind.
pub(super) type Waiting = Arc<std::sync::Mutex<std::collections::HashSet<SocketAddr>>>;

fn held(waiting: &Waiting) -> std::sync::MutexGuard<'_, std::collections::HashSet<SocketAddr>> {
    waiting
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
}

/// One connection's wait, over once this is dropped.
pub(super) struct Wait(Waiting, SocketAddr);

impl Drop for Wait {
    fn drop(&mut self) {
        held(&self.0).remove(&self.1);
    }
}

/// The request, its peer waiting from when its body has all arrived.
pub(super) fn awaited(
    waiting: Waiting,
    peer: SocketAddr,
    request: Request,
) -> (Request, Arc<Wait>) {
    let wait = Arc::new(Wait(waiting, peer));
    if request.body().is_end_stream() {
        held(&wait.0).insert(peer);
        return (request, wait);
    }
    let arriving = Arc::clone(&wait);
    let arrived = std::future::poll_fn(move |_| {
        held(&arriving.0).insert(peer);
        Poll::Ready(None)
    });
    let request = request.map(|body| axum::body::Body::new(body.with_trailers(arrived)));
    (request, wait)
}

/// A LAN listener, holding at most [`CONNECTIONS_MAX`] connections open at once, and
/// [`PEER_CONNECTIONS_MAX`] from any one computer, and closing any more.
pub(super) struct Capped {
    listener: TcpListener,
    open: Arc<Semaphore>,
    peers: Arc<std::sync::Mutex<std::collections::HashMap<IpAddr, usize>>>,
    pub(super) waiting: Waiting,
}

/// One of a computer's connections, given back when the connection closes.
struct PeerSlot {
    peers: Arc<std::sync::Mutex<std::collections::HashMap<IpAddr, usize>>>,
    ip: IpAddr,
}

impl PeerSlot {
    fn take(
        peers: &Arc<std::sync::Mutex<std::collections::HashMap<IpAddr, usize>>>,
        ip: IpAddr,
    ) -> Option<Self> {
        let mut held = peers
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        let count = held.entry(ip).or_default();
        if *count >= PEER_CONNECTIONS_MAX {
            return None;
        }
        *count += 1;
        Some(Self {
            peers: Arc::clone(peers),
            ip,
        })
    }
}

impl Drop for PeerSlot {
    fn drop(&mut self) {
        let mut held = self
            .peers
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        if let Some(count) = held.get_mut(&self.ip) {
            *count -= 1;
            if *count == 0 {
                held.remove(&self.ip);
            }
        }
    }
}

impl axum::serve::Listener for Capped {
    type Io = Quiet;
    type Addr = SocketAddr;

    async fn accept(&mut self) -> (Quiet, SocketAddr) {
        loop {
            let (stream, peer) = axum::serve::Listener::accept(&mut self.listener).await;
            // Closed at once rather than queued, so a phone gets in as soon as idle ones are dropped.
            let Some(slot) = PeerSlot::take(&self.peers, peer.ip()) else {
                continue;
            };
            let Ok(held) = Arc::clone(&self.open).try_acquire_owned() else {
                continue;
            };
            let quiet = Quiet {
                stream,
                deadline: Box::pin(tokio::time::sleep(IDLE_FOR)),
                peer,
                waiting: Arc::clone(&self.waiting),
                _held: (held, slot),
            };
            return (quiet, peer);
        }
    }

    fn local_addr(&self) -> std::io::Result<SocketAddr> {
        self.listener.local_addr()
    }
}

/// A connection that ends once its peer has sent and taken nothing for [`IDLE_FOR`], unless it is
/// waiting on an answer.
pub(super) struct Quiet {
    stream: TcpStream,
    deadline: Pin<Box<Sleep>>,
    peer: SocketAddr,
    waiting: Waiting,
    _held: (OwnedSemaphorePermit, PeerSlot),
}

impl AsyncRead for Quiet {
    fn poll_read(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &mut ReadBuf<'_>,
    ) -> Poll<std::io::Result<()>> {
        let filled = buf.filled().len();
        match Pin::new(&mut self.stream).poll_read(cx, buf) {
            Poll::Ready(Ok(())) if buf.filled().len() > filled => {
                self.deadline.as_mut().reset(Instant::now() + IDLE_FOR);
                Poll::Ready(Ok(()))
            }
            Poll::Pending if self.deadline.as_mut().poll(cx).is_ready() => {
                if held(&self.waiting).contains(&self.peer) {
                    self.deadline.as_mut().reset(Instant::now() + IDLE_FOR);
                    return self.deadline.as_mut().poll(cx).map(Ok);
                }
                Poll::Ready(Err(std::io::Error::from(std::io::ErrorKind::TimedOut)))
            }
            read => read,
        }
    }
}

impl AsyncWrite for Quiet {
    fn poll_write(
        mut self: Pin<&mut Self>,
        cx: &mut Context<'_>,
        buf: &[u8],
    ) -> Poll<std::io::Result<usize>> {
        let wrote = Pin::new(&mut self.stream).poll_write(cx, buf);
        if wrote.is_ready() {
            self.deadline.as_mut().reset(Instant::now() + IDLE_FOR);
        }
        wrote
    }

    fn poll_flush(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.stream).poll_flush(cx)
    }

    fn poll_shutdown(mut self: Pin<&mut Self>, cx: &mut Context<'_>) -> Poll<std::io::Result<()>> {
        Pin::new(&mut self.stream).poll_shutdown(cx)
    }
}
