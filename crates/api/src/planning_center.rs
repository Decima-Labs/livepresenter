//! Pulling a service plan from Planning Center Services into a playlist. The engine signs in with
//! a personal access token kept in the macOS Keychain; its secret is never written to a file or
//! a log, and never answered back.

use schemars::{JsonSchema, SchemaGenerator};
use serde::{Deserialize, Serialize};
use serde_json::{Map, Value, json};

use crate::library::{Label, Playlist, PlaylistId, SongId};
use crate::routes;

/// Whether this engine can reach a church's Planning Center account.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "state", rename_all = "snake_case", deny_unknown_fields)]
pub enum PlanningCenterStatus {
    Off,
    On {
        /// The church's name, as Planning Center gave it when the token was checked.
        organization: Label,
        /// Whether taking a pulled plan's item live moves Planning Center Services LIVE to it.
        #[serde(default)]
        advance_live: bool,
        /// Why Services LIVE didn't move the last time an item went live, when it didn't.
        #[serde(default, skip_serializing_if = "Option::is_none")]
        live_problem: Option<String>,
    },
}

/// Whether taking a pulled plan's item live moves Planning Center Services LIVE to that item.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterLive {
    pub advance: bool,
}

/// A personal access token, made at api.planningcenteronline.com under Personal Access Tokens.
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterConnect {
    /// The token's application id.
    pub app_id: String,
    /// The token's secret. It goes into the Keychain and is never shown again.
    pub secret: String,
}

impl std::fmt::Debug for PlanningCenterConnect {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("PlanningCenterConnect")
            .field("app_id", &self.app_id)
            .finish_non_exhaustive()
    }
}

/// A service plan that hasn't happened yet.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterPlan {
    /// The service type's id in Planning Center, such as 123456.
    pub service_type: String,
    /// The service type's name, such as "Sunday Morning".
    pub service_type_name: Label,
    /// The plan's id in Planning Center.
    pub plan: String,
    /// Its dates as Planning Center writes them, with its title when it has one.
    pub name: Label,
    /// When it starts, as an RFC 3339 time, for sorting.
    pub sort_date: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterPlans {
    /// Soonest first: the next few plans of each service type.
    pub plans: Vec<PlanningCenterPlan>,
    /// The service types whose plans Planning Center didn't give this time, by name.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub missing: Vec<Label>,
}

/// Which plan to pull into a playlist.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterImport {
    pub service_type: String,
    pub plan: String,
}

/// How a plan item found its song in the library.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum PlanningCenterMatch {
    /// The song's CCLI number.
    Ccli,
    /// The song's title, ignoring case and punctuation.
    Title,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterMatched {
    /// The item's title in the plan.
    pub item: Label,
    pub song: SongId,
    pub by: PlanningCenterMatch,
}

/// The playlist a plan became.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterImported {
    pub playlist: Playlist,
    /// True when the plan had been pulled before and its playlist was replaced.
    pub replaced: bool,
    /// The items that found their song in the library.
    pub matched: Vec<PlanningCenterMatched>,
    /// The items that are placeholders in the playlist: songs not in the library, and
    /// everything else in the plan apart from headers, which become the playlist's headers.
    pub placeholders: Vec<Label>,
}

/// Fills a playlist's placeholders from the library in one step, matching each as the plan it
/// was pulled from has it: a song by CCLI number, then by title; anything else by name.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterFill {
    pub playlist: PlaylistId,
    /// Fill them; left out, only say what would fill each.
    #[serde(default)]
    pub apply: bool,
    /// Make a song from the plan's lyrics for each song the library hasn't got.
    #[serde(default)]
    pub lyrics: bool,
}

/// How a placeholder found what fills it.
#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum PlanningCenterFillBy {
    /// The song's CCLI number, as the plan has it.
    Ccli,
    /// The song's title, ignoring case and punctuation.
    Title,
    /// The name of a video, picture, sound, presentation or timer in the library.
    Name,
    /// The Bible passage its title names, such as John 3:16-17.
    Passage,
    /// A new song made from the lyrics the plan has for it.
    Lyrics,
    /// The file attached to the plan's item, brought into the library from Planning Center.
    Attachment,
}

/// One placeholder, and what fills it or would.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterFilling {
    /// Where it stands in the playlist, counting from 0.
    pub at: u32,
    pub title: Label,
    /// How it found what fills it; left out, nothing in the library does and the operator chooses.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub by: Option<PlanningCenterFillBy>,
    /// The name of what fills it, such as a video's or a song's.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub with: Option<Label>,
    /// True once it's filled.
    #[serde(default, skip_serializing_if = "std::ops::Not::not")]
    pub filled: bool,
}

/// A playlist's placeholders, and what fills each.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterFilled {
    pub playlist: Playlist,
    pub placeholders: Vec<PlanningCenterFilling>,
    /// What Planning Center couldn't say this time, when that may have left a placeholder with
    /// nothing to fill it.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub problem: Option<String>,
}

/// A playlist pulled from a plan, which the engine keeps in step with the plan: it reads the plan
/// again every 30 seconds while Planning Center is connected, until a day after the plan ends.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterLink {
    pub playlist: PlaylistId,
    pub service_type: String,
    pub plan: String,
    /// When the engine began its last read of the plan, as an RFC 3339 time.
    pub checked: String,
    /// The last change the plan brought to the playlist, if it has changed since it was pulled.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub change: Option<PlanningCenterChange>,
    /// Why the last read of the plan failed, when it did; the playlist stays as it was.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub problem: Option<String>,
    /// The placeholders whose attached file was asked for and didn't come in.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub files: Vec<PlanningCenterFileProblem>,
}

/// A placeholder still waiting for the file attached to its plan item, and why it didn't come in.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterFileProblem {
    /// The plan item's id in Planning Center.
    pub item: String,
    /// The placeholder's title.
    pub title: Label,
    pub problem: String,
}

/// What changed in a plan, as the playlist took it.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterChange {
    /// When the playlist took the change, as an RFC 3339 time.
    pub at: String,
    /// Items the plan gained, by their titles in the plan.
    pub added: Vec<Label>,
    /// Items the plan lost.
    pub removed: Vec<Label>,
    /// Items still in the plan whose song, arrangement or kind changed.
    pub changed: Vec<Label>,
    /// True when items still in the plan moved.
    pub moved: bool,
    /// The live item, when the plan dropped it: it stays in the playlist, as it was, until it's off
    /// the screens.
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub held: Option<Label>,
    /// Songs whose new order in the plan was left off, because the library's arrangement of that
    /// name was edited here.
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub kept: Vec<Label>,
}

#[derive(Debug, Clone, PartialEq, Eq, Default, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct PlanningCenterLinks {
    /// The playlists kept in step with their plans, the latest pulled first.
    pub links: Vec<PlanningCenterLink>,
}

pub(crate) fn add_paths(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    let ok = |description: &str, schema: Value| {
        json!({
            "200": { "description": description, "content": { "application/json": { "schema": schema } } },
            "default": problems,
        })
    };
    let body = |schema: Value| json!({ "required": true, "content": { "application/json": { "schema": schema } } });
    let status = generator.subschema_for::<PlanningCenterStatus>().to_value();
    let people_only = "Only a person's admin token may call this";
    paths.insert(
        routes::PLANNING_CENTER.into(),
        json!({
            "get": {
                "operationId": "planning_center_status",
                "summary": "Say whether this engine can reach a Planning Center account, and whose",
                "x-scope": "library:read",
                "x-cli": "planning-center status",
                "responses": ok("Whether it's connected", status.clone()),
            },
            "delete": {
                "operationId": "planning_center_disconnect",
                "summary": "Forget the Planning Center token, taking its secret out of the Keychain; playlists already pulled stay",
                "description": people_only,
                "x-scope": "admin",
                "x-people-only": true,
                "x-cli": "planning-center disconnect",
                "responses": ok("Whether it's connected", status.clone()),
            },
        }),
    );
    paths.insert(
        routes::PLANNING_CENTER_CONNECT.into(),
        json!({ "post": {
            "operationId": "planning_center_connect",
            "summary": "Check a Planning Center personal access token and keep it, its secret in the macOS Keychain",
            "description": people_only,
            "x-scope": "admin",
            "x-people-only": true,
            "x-cli": "planning-center connect",
            "requestBody": body(generator.subschema_for::<PlanningCenterConnect>().to_value()),
            "responses": ok("Whether it's connected", status.clone()),
        }}),
    );
    paths.insert(
        routes::PLANNING_CENTER_LIVE.into(),
        json!({ "post": {
            "operationId": "planning_center_live",
            "summary": "Turn on or off moving Planning Center Services LIVE to each pulled plan's item as it goes live; it takes control of Services LIVE when nobody has it, and never takes it from someone who does",
            "description": people_only,
            "x-scope": "admin",
            "x-people-only": true,
            "x-cli": "planning-center live",
            "requestBody": body(generator.subschema_for::<PlanningCenterLive>().to_value()),
            "responses": ok("Whether it's connected, and whether it moves Services LIVE", status.clone()),
        }}),
    );
    paths.insert(
        routes::PLANNING_CENTER_PLANS.into(),
        json!({ "get": {
            "operationId": "planning_center_plans",
            "summary": "List the next plans of each service type in Planning Center",
            "x-scope": "library:read",
            "x-cli": "planning-center plans",
            "responses": ok("The plans, soonest first", generator.subschema_for::<PlanningCenterPlans>().to_value()),
        }}),
    );
    paths.insert(
        routes::PLANNING_CENTER_IMPORT.into(),
        json!({ "post": {
            "operationId": "planning_center_import",
            "summary": "Pull a plan into a playlist: songs match the library by CCLI number, then by title, headers become playlist headers, and every other item becomes a placeholder; pulling it again replaces that playlist",
            "x-scope": "library:write",
            "x-cli": "planning-center import",
            "requestBody": body(generator.subschema_for::<PlanningCenterImport>().to_value()),
            "responses": ok("The playlist, and how each item matched", generator.subschema_for::<PlanningCenterImported>().to_value()),
        }}),
    );
    add_fill_path(paths, generator, problems);
    let links = generator.subschema_for::<PlanningCenterLinks>().to_value();
    paths.insert(
        routes::PLANNING_CENTER_LINKS.into(),
        json!({ "get": {
            "operationId": "planning_center_links",
            "summary": "List the playlists kept in step with their plans: when each plan was last read, and what last changed",
            "x-scope": "library:read",
            "x-cli": "planning-center links",
            "responses": ok("The linked playlists", links.clone()),
        }}),
    );
    paths.insert(
        routes::PLANNING_CENTER_SYNC.into(),
        json!({ "post": {
            "operationId": "planning_center_sync",
            "summary": "Read every linked plan now, ended ones too, rather than at the next 30-second check; a changed plan changes its playlist, keeping the live item in it as it is",
            "x-scope": "library:write",
            "x-cli": "planning-center sync",
            "responses": ok("The linked playlists", links),
        }}),
    );
}

fn add_fill_path(
    paths: &mut Map<String, Value>,
    generator: &mut SchemaGenerator,
    problems: &Value,
) {
    paths.insert(
        routes::PLANNING_CENTER_FILL.into(),
        json!({ "post": {
            "operationId": "planning_center_fill",
            "summary": "Fill a pulled playlist's placeholders from the library in one step: a song by the plan's CCLI number, then by title, or from the plan's lyrics when asked; a Bible reading by its passage; anything else by the name of a video, picture, sound, presentation or timer. Without apply it only says what would fill each",
            "x-scope": "library:write",
            "x-cli": "planning-center fill",
            "requestBody": { "required": true, "content": { "application/json": { "schema": generator.subschema_for::<PlanningCenterFill>().to_value() } } },
            "responses": {
                "200": { "description": "The playlist, and what fills each placeholder", "content": { "application/json": { "schema": generator.subschema_for::<PlanningCenterFilled>().to_value() } } },
                "default": problems,
            },
        }}),
    );
}
