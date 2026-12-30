use std::collections::BTreeSet;

use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

use crate::Scope;

#[derive(
    Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize, JsonSchema,
)]
pub enum AgentScope {
    #[serde(rename = "library:read")]
    LibraryRead,
    #[serde(rename = "library:write")]
    LibraryWrite,
    #[serde(rename = "live:view")]
    LiveView,
    #[serde(rename = "live:cue")]
    LiveCue,
    #[serde(rename = "live:control")]
    LiveControl,
    #[serde(rename = "outputs:admin")]
    OutputsAdmin,
}

impl From<AgentScope> for Scope {
    fn from(scope: AgentScope) -> Self {
        match scope {
            AgentScope::LibraryRead => Self::LibraryRead,
            AgentScope::LibraryWrite => Self::LibraryWrite,
            AgentScope::LiveView => Self::LiveView,
            AgentScope::LiveCue => Self::LiveCue,
            AgentScope::LiveControl => Self::LiveControl,
            AgentScope::OutputsAdmin => Self::OutputsAdmin,
        }
    }
}

/// How every agent's token starts.
pub const AGENT_TOKEN: &str = "lp_agt_";

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum TokenKind {
    Human,
    Device,
    Agent,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum Grant {
    Human { scopes: BTreeSet<Scope> },
    Device { scopes: BTreeSet<Scope> },
    Agent { scopes: BTreeSet<AgentScope> },
}

impl Grant {
    #[must_use]
    pub fn kind(&self) -> TokenKind {
        match self {
            Self::Human { .. } => TokenKind::Human,
            Self::Device { .. } => TokenKind::Device,
            Self::Agent { .. } => TokenKind::Agent,
        }
    }

    #[must_use]
    pub fn scopes(&self) -> BTreeSet<Scope> {
        match self {
            Self::Human { scopes } | Self::Device { scopes } => scopes.clone(),
            Self::Agent { scopes } => scopes.iter().copied().map(Scope::from).collect(),
        }
    }

    #[must_use]
    pub fn allows(&self, scope: Scope) -> bool {
        let held = self.scopes();
        held.contains(&scope) || held.contains(&Scope::Admin)
    }
}

pub const TOKEN_NAME_MAX_CHARS: usize = 64;

pub(crate) const INVISIBLE_LETTERS: [char; 4] = ['\u{115F}', '\u{1160}', '\u{3164}', '\u{FFA0}'];

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(try_from = "String", into = "String")]
pub struct TokenName(String);

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum TokenNameError {
    #[error("a token name needs 1 to {TOKEN_NAME_MAX_CHARS} characters")]
    Length,
    #[error("a token name holds only letters, digits, spaces and . _ ' -")]
    Character,
}

impl TokenName {
    #[must_use]
    pub fn as_str(&self) -> &str {
        &self.0
    }
}

impl TryFrom<String> for TokenName {
    type Error = TokenNameError;

    fn try_from(name: String) -> Result<Self, Self::Error> {
        let count = name.chars().count();
        if count == 0 || count > TOKEN_NAME_MAX_CHARS || name.trim() != name {
            return Err(TokenNameError::Length);
        }
        if !name.chars().all(|c| {
            (c.is_alphanumeric() && !INVISIBLE_LETTERS.contains(&c))
                || matches!(c, ' ' | '.' | '_' | '\'' | '-')
        }) {
            return Err(TokenNameError::Character);
        }
        Ok(Self(name))
    }
}

impl From<TokenName> for String {
    fn from(name: TokenName) -> Self {
        name.0
    }
}

impl JsonSchema for TokenName {
    fn schema_name() -> std::borrow::Cow<'static, str> {
        "TokenName".into()
    }

    fn json_schema(_: &mut schemars::SchemaGenerator) -> schemars::Schema {
        schemars::json_schema!({
            "type": "string",
            "minLength": 1,
            "maxLength": TOKEN_NAME_MAX_CHARS,
            "pattern": "^(?! )(?!.*[\\u115F\\u1160\\u3164\\uFFA0])[\\p{Alphabetic}\\p{N}._' -]+(?<! )$",
            "description": "Who holds the token, such as \"Worship leader's phone\""
        })
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct NewToken {
    pub name: TokenName,
    pub grant: Grant,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TokenInfo {
    pub id: String,
    pub name: TokenName,
    pub grant: Grant,
    pub created_unix: u64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct MintedToken {
    pub token: String,
    pub info: TokenInfo,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct TokenList {
    pub tokens: Vec<TokenInfo>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Me {
    pub id: String,
    pub grant: Grant,
}

pub const AI_ARM_MAX_SECONDS: u32 = 4 * 60 * 60;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ArmRequest {
    #[schemars(range(min = 1, max = 14400))]
    pub seconds: u32,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct AiArm {
    pub armed: bool,
    pub seconds_left: u64,
    pub by: Option<String>,
}
