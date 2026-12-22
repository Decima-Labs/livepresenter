//! Messages shown over whatever is live, such as a page calling a child's parent: a stored line
//! with blanks like {Child} and {Room} that the operator fills in each time it goes up.

use std::borrow::Cow;
use std::collections::BTreeMap;
use std::fmt;

use schemars::{JsonSchema, Schema, SchemaGenerator, json_schema};
use serde::de::{self, MapAccess, Visitor};
use serde::{Deserialize, Deserializer, Serialize};
use serde_json::{Map, Value, json};

use crate::SlideText;
use crate::library::{Label, MessageId};
use crate::lower_thirds::HideAfter;
use crate::routes;

pub const MESSAGES_MAX: usize = 100;
pub const MESSAGE_TEXT_MAX_CHARS: usize = 200;
/// The most blanks one message holds, counting a blank used twice twice.
pub const MESSAGE_BLANKS_MAX: usize = 8;
pub const BLANK_NAME_MAX_CHARS: usize = 32;
pub const BLANK_VALUE_MAX_CHARS: usize = 60;

/// A stored message, such as "Parent of {Child}, please come to {Room}".
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Message {
    pub id: MessageId,
    pub name: Label,
    pub text: MessageText,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MessageList {
    pub messages: Vec<Message>,
}

/// A message's words on one line, with each blank written as its name in braces.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct MessageText(String);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum MessageError {
    #[error(
        "a message is 1 to {MESSAGE_TEXT_MAX_CHARS} characters on one line, or two such as a name over a title, with no control or invisible characters"
    )]
    Text,
    #[error(
        "a blank is a name in braces, such as {{Child}}: 1 to {BLANK_NAME_MAX_CHARS} letters, digits, spaces or underscores, starting with a letter; a brace can't appear any other way"
    )]
    Blank,
    #[error("a message holds at most {MESSAGE_BLANKS_MAX} blanks")]
    TooManyBlanks,
    #[error("each value fills a blank by its name, and a name can be given only once")]
    ValueName,
    #[error(
        "a value is 1 to {BLANK_VALUE_MAX_CHARS} characters on one line, with no control or invisible characters"
    )]
    Value,
    #[error("the message needs a value for each of its blanks: {0}")]
    Missing(String),
    #[error("values were given for blanks the message doesn't have; it has {0}")]
    Unknown(String),
    #[error("the filled-in message isn't text the screens can show")]
    Filled,
}

/// A piece of a message: its own words, or a blank named in braces.
enum Part<'a> {
    Words(&'a str),
    Blank(&'a str),
}

fn parts(text: &str) -> Result<Vec<Part<'_>>, MessageError> {
    let mut parts = Vec::new();
    let mut rest = text;
    while !rest.is_empty() {
        let open = rest.find('{').unwrap_or(rest.len());
        let (words, after) = rest.split_at(open);
        if words.contains('}') {
            return Err(MessageError::Blank);
        }
        if !words.is_empty() {
            parts.push(Part::Words(words));
        }
        let Some(after) = after.strip_prefix('{') else {
            break;
        };
        let (name, after) = after.split_once('}').ok_or(MessageError::Blank)?;
        if !is_blank_name(name) {
            return Err(MessageError::Blank);
        }
        parts.push(Part::Blank(name));
        rest = after;
    }
    Ok(parts)
}

fn is_blank_name(name: &str) -> bool {
    name.chars().next().is_some_and(char::is_alphabetic)
        && name.chars().count() <= BLANK_NAME_MAX_CHARS
        && name == name.trim_end()
        && name
            .chars()
            .all(|c| c.is_alphanumeric() || c == ' ' || c == '_')
}

impl TryFrom<String> for MessageText {
    type Error = MessageError;

    fn try_from(text: String) -> Result<Self, MessageError> {
        let lines = text.split('\n').collect::<Vec<_>>();
        if text.chars().count() > MESSAGE_TEXT_MAX_CHARS
            || lines.len() > 2
            || lines
                .iter()
                .any(|line| Label::try_from((*line).to_owned()).is_err())
        {
            return Err(MessageError::Text);
        }
        let blanks = parts(&text)?
            .iter()
            .filter(|part| matches!(part, Part::Blank(_)))
            .count();
        if blanks > MESSAGE_BLANKS_MAX {
            return Err(MessageError::TooManyBlanks);
        }
        Ok(Self(text))
    }
}

impl MessageText {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }

    /// The names of the message's blanks, each once, in the order they first appear.
    #[must_use]
    pub fn blanks(&self) -> Vec<&str> {
        let mut names: Vec<&str> = Vec::new();
        for part in parts(&self.0).unwrap_or_default() {
            if let Part::Blank(name) = part
                && !names.contains(&name)
            {
                names.push(name);
            }
        }
        names
    }

    /// The words with each blank filled in. Every blank needs a value and every value a blank.
    ///
    /// # Errors
    /// A blank has no value, a value has no blank, or the result isn't showable text.
    pub fn fill(&self, values: &Values) -> Result<SlideText, MessageError> {
        let blanks = self.blanks();
        let listed = || {
            if blanks.is_empty() {
                return "no blanks".to_owned();
            }
            blanks
                .iter()
                .map(|name| format!("{{{name}}}"))
                .collect::<Vec<_>>()
                .join(", ")
        };
        if values.0.keys().any(|name| !blanks.contains(&name.as_str())) {
            return Err(MessageError::Unknown(listed()));
        }
        if blanks.iter().any(|name| !values.0.contains_key(*name)) {
            return Err(MessageError::Missing(listed()));
        }
        let mut filled = String::new();
        for part in parts(&self.0).unwrap_or_default() {
            match part {
                Part::Words(words) => filled.push_str(words),
                Part::Blank(name) => filled.push_str(values.0.get(name).map_or("", String::as_str)),
            }
        }
        SlideText::try_from(filled).map_err(|_| MessageError::Filled)
    }
}

impl From<MessageText> for String {
    fn from(text: MessageText) -> Self {
        text.0
    }
}

impl JsonSchema for MessageText {
    fn schema_name() -> Cow<'static, str> {
        "MessageText".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "string",
            "minLength": 1,
            "maxLength": MESSAGE_TEXT_MAX_CHARS,
            "description": "One line, or two for a name over a title such as \"{Name}\\n{Title}\", with each blank written as its name in braces, such as \"Parent of {Child}, please come to {Room}\". The second line shows smaller under the first, which is bold. A name is letters, digits, spaces or underscores, starting with a letter; braces appear only around blanks, and no control or invisible characters are allowed.",
        })
    }
}

/// What fills each blank, by the blank's name. A name given twice is refused rather than the
/// last one silently winning.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize)]
pub struct Values(BTreeMap<String, String>);

impl TryFrom<BTreeMap<String, String>> for Values {
    type Error = MessageError;

    fn try_from(values: BTreeMap<String, String>) -> Result<Self, MessageError> {
        if values.len() > MESSAGE_BLANKS_MAX {
            return Err(MessageError::TooManyBlanks);
        }
        for (name, value) in &values {
            if !is_blank_name(name) {
                return Err(MessageError::ValueName);
            }
            if value.chars().count() > BLANK_VALUE_MAX_CHARS
                || Label::try_from(value.clone()).is_err()
            {
                return Err(MessageError::Value);
            }
        }
        Ok(Self(values))
    }
}

impl Values {
    #[must_use]
    pub fn is_empty(&self) -> bool {
        self.0.is_empty()
    }

    #[must_use]
    pub fn has(&self, name: &str) -> bool {
        self.0.contains_key(name)
    }

    /// These values with `name` filled by `value` as well, such as a timer as it reads now.
    ///
    /// # Errors
    /// The name isn't a blank's name, the value isn't one showable line, or there are too many.
    pub fn and(&self, name: &str, value: String) -> Result<Self, MessageError> {
        let mut values = self.0.clone();
        values.insert(name.to_owned(), value);
        Self::try_from(values)
    }
}

impl<'de> Deserialize<'de> for Values {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        deserializer.deserialize_map(ValuesVisitor)
    }
}

struct ValuesVisitor;

impl<'de> Visitor<'de> for ValuesVisitor {
    type Value = Values;

    fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        write!(f, "an object naming each blank's value")
    }

    fn visit_map<A: MapAccess<'de>>(self, mut map: A) -> Result<Values, A::Error> {
        let mut values = BTreeMap::new();
        while let Some((name, value)) = map.next_entry::<String, String>()? {
            if values.len() >= MESSAGE_BLANKS_MAX {
                return Err(de::Error::custom(MessageError::TooManyBlanks));
            }
            if values.insert(name, value).is_some() {
                return Err(de::Error::custom(MessageError::ValueName));
            }
        }
        Values::try_from(values).map_err(de::Error::custom)
    }
}

impl JsonSchema for Values {
    fn schema_name() -> Cow<'static, str> {
        "MessageValues".into()
    }

    fn json_schema(_: &mut SchemaGenerator) -> Schema {
        json_schema!({
            "type": "object",
            "maxProperties": MESSAGE_BLANKS_MAX,
            "additionalProperties": { "type": "string", "minLength": 1, "maxLength": BLANK_VALUE_MAX_CHARS },
            "description": "Each blank's value by its name, such as {\"Child\": \"Sam B\", \"Room\": \"Nursery\"}; one line each, with no control or invisible characters",
        })
    }
}

/// Puts a stored message over whatever the audience screens show, with its blanks filled in.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShowMessage {
    pub message: MessageId,
    #[serde(default)]
    pub values: Values,
    /// Left out, it stays up until cleared.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hide_after_s: Option<HideAfter>,
}

/// Takes the message down, leaving what is live under it.
#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ClearMessage {}

/// The message on the audience screens, as filled in.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ShownMessage {
    pub message: MessageId,
    pub text: SlideText,
    /// The values it was shown with, so a backup Mac can show it the same way.
    #[serde(default, skip_serializing_if = "Values::is_empty")]
    pub values: Values,
    /// The seconds it was given, so one put up again hides itself too.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub hide_after_s: Option<HideAfter>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let message = generator.subschema_for::<Message>().to_value();
    let ok = |description: &str, schema: &Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let body =
        json!({ "required": true, "content": { "application/json": { "schema": message } } });
    let id = json!([{ "name": "id", "in": "path", "required": true, "schema": generator.subschema_for::<MessageId>().to_value() }]);
    let write = |name: &str, summary: &str, leaf: &str, stored: &str| {
        json!({
            "operationId": name,
            "summary": summary,
            "x-scope": "library:write",
            "x-cli": format!("message {leaf}"),
            "responses": ok(stored, &message),
        })
    };
    let with = |mut operation: Value, key: &str, value: &Value| {
        if let Value::Object(fields) = &mut operation {
            fields.insert(key.into(), value.clone());
        }
        operation
    };
    paths.insert(
        routes::MESSAGES.into(),
        json!({
            "get": {
                "operationId": "messages",
                "summary": "List the messages that can be shown over the audience screens",
                "x-scope": "library:read",
                "x-cli": "message list",
                "responses": ok("The messages", &generator.subschema_for::<MessageList>().to_value()),
            },
            "post": with(
                write("message_add", "Add a message; one with the id of a message already there is refused", "add", "The message as stored"),
                "requestBody",
                &body,
            ),
        }),
    );
    paths.insert(
        routes::MESSAGE.into(),
        json!({
            "put": with(
                with(
                    write("message_update", "Replace a message; the id in the body must be the one in the path", "update", "The message as stored"),
                    "requestBody",
                    &body,
                ),
                "parameters",
                &id,
            ),
            "delete": with(
                write("message_delete", "Delete a message; one on the screens stays up until cleared", "delete", "The message that was deleted"),
                "parameters",
                &id,
            ),
        }),
    );
}
