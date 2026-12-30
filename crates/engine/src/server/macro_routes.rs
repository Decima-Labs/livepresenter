//! The stored macros' routes, and running one, which is a live command; see `run` in the server.

use std::collections::BTreeSet;
use std::pin::Pin;
use std::sync::{Arc, Mutex, PoisonError};

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::library::MacroId;
use livepresenter_api::macros::{Macro, MacroList, MacroRef};
use livepresenter_api::{Problem, ProblemCode, Scope, routes};
use tokio::sync::OwnedMutexGuard;

use super::song_routes::refused;
use super::touches::{self, Item, Stored, Touches};
use super::{
    Access, Shared, Turn, cue_macros, forbidden, guarded, holding, object_body, performed, problem,
    reclaim,
};
use crate::shelf::StoreError;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;

/// The most of a refused step's problem that is read back to say which step it was.
const STEP_PROBLEM_BYTES: usize = 64 * 1024;

static RUNNING: Mutex<BTreeSet<MacroId>> = Mutex::new(BTreeSet::new());

fn enter(id: &MacroId) -> bool {
    RUNNING
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .insert(id.clone())
}

fn leave(id: &MacroId) {
    RUNNING
        .lock()
        .unwrap_or_else(PoisonError::into_inner)
        .remove(id);
}

struct Held(MacroId);

impl Drop for Held {
    fn drop(&mut self) {
        leave(&self.0);
    }
}

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    let write = |touches, route| guarded(Access::Library(touches), route);
    router
        .route(
            routes::MACROS,
            guarded(Access::Scope(Scope::LibraryRead), get(list))
                .merge(write(Touches::Body, post(add))),
        )
        .route(
            routes::MACRO,
            write(Touches::Named(Stored::Macro), put(update).delete(remove)),
        )
}

/// Runs a stored macro's commands in order with the turn held throughout, so no other command
/// lands between them. A refused step is reported and the remaining steps still run. Every step
/// is checked against the caller's token before the first runs, so a missing scope runs none of
/// them. A step that shows a camera, or starts or stops a recording or the stream, lets the turn
/// go meanwhile, then takes it again for any steps after. A macro already running is refused, so
/// it can't start itself.
pub(super) async fn run(
    shared: Shared,
    caller: &Caller,
    id: &MacroId,
    turn: OwnedMutexGuard<()>,
) -> Response {
    let Some(stored) = shared.macros.find(id) else {
        return not_found(id);
    };
    if let Some(response) = unrunnable(&shared, caller, &stored) {
        return response;
    }
    let token = caller.id.clone();
    let turn = holding(turn);
    let task = tokio::spawn(async move { steps(&shared, &stored, &token, turn).await });
    task.await.unwrap_or_else(|error| {
        tracing::error!(%error, "a macro stopped");
        problem(ProblemCode::MacroStopped, "see the engine log")
    })
}

/// Why the caller may not run every step of `stored`, if it may not.
fn unrunnable(shared: &Shared, caller: &Caller, stored: &Macro) -> Option<Response> {
    let mut steps = stored.commands.commands().iter();
    steps.find_map(|command| forbidden(shared, caller, command))
}

/// Why the caller may not point a song, an item or a trigger at `named`, if it may not: each runs
/// for whoever goes live next, so storing it takes what running it would. Those in `standing` are
/// pointed at already, so an edit that keeps them passes.
pub(super) fn unpointable(
    shared: &Shared,
    caller: &Caller,
    named: &BTreeSet<MacroId>,
    standing: &BTreeSet<MacroId>,
) -> Option<Response> {
    named.difference(standing).find_map(|id| {
        if let Some(stored) = shared.macros.find(id) {
            return unrunnable(shared, caller, &stored);
        }
        let run = MacroRef {
            r#macro: id.clone(),
        };
        forbidden(shared, caller, &Command::Live(LiveCmd::RunMacro(run)))
    })
}

/// Runs a macro's commands in order, for `by`. A refused step is kept and the rest still run.
/// The slides they put up run no macros of their own. `turn` is shared so a camera start can let it go.
pub(super) fn steps<'a>(
    shared: &'a Shared,
    stored: &'a Macro,
    by: &'a str,
    turn: Turn,
) -> Pin<Box<dyn Future<Output = Response> + Send + 'a>> {
    Box::pin(cue_macros::stepping(async move {
        if !enter(&stored.id) {
            return problem(ProblemCode::InvalidRequest, "a macro can't run itself");
        }
        let _held = Held(stored.id.clone());
        let steps = stored.commands.commands();
        let mut last = None;
        let mut failed = Vec::new();
        for (index, command) in steps.iter().enumerate() {
            let operation = command.kind().operation().id;
            tracing::info!(r#macro = %stored.id, step = index + 1, command = operation, token = by, "macro step");
            if matches!(command, Command::Live(LiveCmd::RunMacro(_))) {
                failed.push(format!(
                    "step {} of {} ({operation}) was refused: a macro can't run a macro",
                    index + 1,
                    steps.len()
                ));
                continue;
            }
            let response = performed(shared, command.clone(), Arc::clone(&turn)).await;
            if response.status().is_success() {
                reclaim(shared, &turn).await;
                last = Some(response);
            } else {
                failed.push(step_detail(response, index + 1, steps.len(), operation).await);
            }
        }
        if failed.is_empty() {
            last.unwrap_or_else(|| problem(ProblemCode::MacroStopped, "the macro has no commands"))
        } else {
            problem(ProblemCode::MacroStopped, &failed.join("; "))
        }
    }))
}

/// Why a macro's answer says it stopped.
pub(super) async fn refusal(response: Response) -> String {
    let bytes = axum::body::to_bytes(response.into_body(), STEP_PROBLEM_BYTES).await;
    bytes
        .ok()
        .and_then(|bytes| serde_json::from_slice::<Problem>(&bytes).ok())
        .map_or_else(|| "see the engine log".to_owned(), |problem| problem.detail)
}

async fn step_detail(response: Response, step: usize, steps: usize, operation: &str) -> String {
    let detail = refusal(response).await;
    format!("step {step} of {steps} ({operation}) was refused: {detail}")
}

fn not_found(id: &MacroId) -> Response {
    problem(
        ProblemCode::MacroNotFound,
        &format!("no macro is called {id}; see livepresenter macro list"),
    )
}

fn macro_id(id: Id) -> Result<MacroId, Box<Response>> {
    let Ok(Path(id)) = id else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the macro id isn't readable",
        )));
    };
    MacroId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

async fn list(State(shared): State<Shared>) -> Json<MacroList> {
    Json(MacroList {
        macros: shared.macros.all(),
    })
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match object_body::<Macro>(body) {
        Ok(stored) => unrunnable(&shared, &caller, &stored)
            .or(touches::refusal(&shared, &caller, [Item::Macro(stored.id.clone())]).await)
            .unwrap_or_else(|| logged(&caller, "added", shared.macros.add(stored))),
        Err(response) => *response,
    }
}

async fn update(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match macro_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<Macro>(body) {
        Ok(stored) if stored.id != id => problem(
            ProblemCode::InvalidRequest,
            "the id in the body must be the one in the path",
        ),
        Ok(stored) => unrunnable(&shared, &caller, &stored)
            .unwrap_or_else(|| logged(&caller, "updated", shared.macros.update(stored))),
        Err(response) => *response,
    }
}

async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    _: super::in_use::Unused,
    id: Id,
) -> Response {
    match macro_id(id) {
        Ok(id) => logged(&caller, "deleted", shared.macros.delete(&id)),
        Err(response) => *response,
    }
}

fn logged(caller: &Caller, what: &str, outcome: Result<Macro, StoreError>) -> Response {
    match outcome {
        Ok(stored) => {
            tracing::info!(by = caller.id, r#macro = %stored.id, "{what} a macro");
            Json(stored).into_response()
        }
        Err(error) => refused(
            &error,
            [
                ProblemCode::MacroExists,
                ProblemCode::MacroNotFound,
                ProblemCode::MacroLibraryFull,
                ProblemCode::MacroStoreFailed,
            ],
        ),
    }
}
