//! The stored messages' routes. Showing one is a live command; see `run`.

use axum::extract::rejection::{JsonRejection, PathRejection};
use axum::extract::{Extension, Path, State};
use axum::response::{IntoResponse, Response};
use axum::routing::{get, post, put};
use axum::{Json, Router};
use livepresenter_api::library::MessageId;
use livepresenter_api::messages::{Message, MessageList};
use livepresenter_api::{ProblemCode, Scope, routes};

use super::song_routes::refused;
use super::{Access, Shared, guarded, object_body, problem};
use crate::shelf::StoreError;
use crate::tokens::Caller;

type Body = Result<Json<Box<serde_json::value::RawValue>>, JsonRejection>;
type Id = Result<Path<String>, PathRejection>;

pub(super) fn routes(router: Router<Shared>) -> Router<Shared> {
    let write = |route| guarded(Access::Scope(Scope::LibraryWrite), route);
    router
        .route(
            routes::MESSAGES,
            guarded(Access::Scope(Scope::LibraryRead), get(list)).merge(write(post(add))),
        )
        .route(routes::MESSAGE, write(put(update).delete(remove)))
}

fn message_id(id: Id) -> Result<MessageId, Box<Response>> {
    let Ok(Path(id)) = id else {
        return Err(Box::new(problem(
            ProblemCode::InvalidRequest,
            "the message id isn't readable",
        )));
    };
    MessageId::try_from(id)
        .map_err(|error| Box::new(problem(ProblemCode::InvalidRequest, &error.to_string())))
}

async fn list(State(shared): State<Shared>) -> Json<MessageList> {
    Json(MessageList {
        messages: shared.messages.all(),
    })
}

async fn add(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    body: Body,
) -> Response {
    match object_body::<Message>(body) {
        Ok(message) => logged(&caller, "added", shared.messages.add(message)),
        Err(response) => *response,
    }
}

async fn update(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
    body: Body,
) -> Response {
    let id = match message_id(id) {
        Ok(id) => id,
        Err(response) => return *response,
    };
    match object_body::<Message>(body) {
        Ok(message) if message.id != id => problem(
            ProblemCode::InvalidRequest,
            "the id in the body must be the one in the path",
        ),
        Ok(message) => logged(&caller, "updated", shared.messages.update(message)),
        Err(response) => *response,
    }
}

async fn remove(
    State(shared): State<Shared>,
    Extension(caller): Extension<Caller>,
    id: Id,
) -> Response {
    match message_id(id) {
        Ok(id) => logged(&caller, "deleted", shared.messages.delete(&id)),
        Err(response) => *response,
    }
}

fn logged(caller: &Caller, what: &str, outcome: Result<Message, StoreError>) -> Response {
    match outcome {
        Ok(message) => {
            tracing::info!(by = caller.id, message = %message.id, "{what} a message");
            Json(message).into_response()
        }
        Err(error) => refused(
            &error,
            [
                ProblemCode::MessageExists,
                ProblemCode::MessageNotFound,
                ProblemCode::MessageLibraryFull,
                ProblemCode::MessageStoreFailed,
            ],
        ),
    }
}
