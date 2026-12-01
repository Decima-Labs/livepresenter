//! The stored messages, kept in their own file in the home.

use livepresenter_api::library::MessageId;
use livepresenter_api::messages::{MESSAGES_MAX, Message};

use crate::shelf::{Shelf, Shelved};

pub type Messages = Shelf<Message>;

impl Shelved for Message {
    type Id = MessageId;
    const NOUN: &'static str = "message";
    const KEY: &'static str = "messages";
    const MAX: usize = MESSAGES_MAX;

    fn id(&self) -> MessageId {
        self.id.clone()
    }
}
