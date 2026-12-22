//! Planning Center Services LIVE, moved from the booth. Services LIVE has no way to jump to an
//! item, so the engine steps it forward or back one item at a time until it reaches the one that
//! went live. It takes control of Services LIVE only when nobody has it.

use std::time::Instant;

use serde::Deserialize;
use serde_json::{Map, Value};

use super::{CALL_LIMIT, PlanningCenter, Refusal, numeric};

impl PlanningCenter {
    /// Moves a plan's Services LIVE to its item at `at`, in the plan's order. `items` is how many
    /// items the plan had when last read; when Services LIVE has another number, the plan changed
    /// since and nothing moves.
    ///
    /// # Errors
    /// Not connected, someone else is running Services LIVE, the plan changed since it was read,
    /// Services LIVE skips that item, or Planning Center refused or couldn't be reached.
    pub fn advance(
        &self,
        service_type: &str,
        plan: &str,
        at: usize,
        items: usize,
    ) -> Result<(), Refusal> {
        let credential = self.credential()?;
        let (service_type, plan) = (numeric(service_type)?, numeric(plan)?);
        let base = format!("/services/v2/service_types/{service_type}/plans/{plan}/live");
        let read = |action: Option<&str>| -> Result<Standing, Refusal> {
            let deadline = Instant::now() + CALL_LIMIT;
            let found: LiveDoc = match action {
                None => self.get(
                    &credential,
                    &format!("{base}?include=items,current_item_time"),
                    deadline,
                )?,
                Some(action) => self.post(
                    &credential,
                    &format!("{base}/{action}?include=items,current_item_time"),
                    deadline,
                )?,
            };
            Ok(found.standing())
        };
        let mut now = read(None)?;
        if now.items != items {
            return Err(Refusal::Unreachable(
                "the plan changed since it was last read; Services LIVE moves once the next check reads it".into(),
            ));
        }
        if !now.controlled {
            now = read(Some("toggle_control"))?;
        }
        for _ in 0..=items {
            let forward = match now.at {
                Some(here) if here == at => return Ok(()),
                Some(here) => here < at,
                None => true,
            };
            let next = read(Some(if forward {
                "go_to_next_item"
            } else {
                "go_to_previous_item"
            }))?;
            if next.at == Some(at) {
                return Ok(());
            }
            let passed = next.at.is_none_or(|there| (there > at) == forward);
            if next.at == now.at || passed {
                return Err(Refusal::NotFound(
                    "Services LIVE skips that item, so it stays where it was".into(),
                ));
            }
            now = next;
        }
        Err(Refusal::Unreachable(
            "Services LIVE didn't reach the item".into(),
        ))
    }
}

/// Where Services LIVE stands: how many items the plan has, which is current, and whether anyone
/// has control.
struct Standing {
    items: usize,
    at: Option<usize>,
    controlled: bool,
}

#[derive(Deserialize)]
struct LiveDoc {
    data: LiveData,
    #[serde(default)]
    included: Vec<LiveIncluded>,
}

#[derive(Deserialize)]
struct LiveData {
    #[serde(default)]
    links: Option<Map<String, Value>>,
    #[serde(default)]
    relationships: Option<Map<String, Value>>,
}

#[derive(Deserialize)]
struct LiveIncluded {
    #[serde(rename = "type")]
    kind: String,
    id: String,
    #[serde(default)]
    attributes: Value,
    #[serde(default)]
    relationships: Option<Map<String, Value>>,
}

fn linked(relationships: Option<&Map<String, Value>>, name: &str) -> Option<String> {
    relationships?
        .get(name)?
        .get("data")?
        .get("id")?
        .as_str()
        .map(str::to_owned)
}

impl LiveDoc {
    fn standing(&self) -> Standing {
        let mut items: Vec<(i64, &str)> = self
            .included
            .iter()
            .filter(|inc| inc.kind == "Item")
            .map(|inc| {
                let sequence = inc.attributes.get("sequence").and_then(Value::as_i64);
                (sequence.unwrap_or(0), inc.id.as_str())
            })
            .collect();
        items.sort_by_key(|(sequence, _)| *sequence);
        let relationships = self.data.relationships.as_ref();
        let current = linked(relationships, "current_item_time")
            .and_then(|time| {
                self.included
                    .iter()
                    .find(|inc| inc.kind == "ItemTime" && inc.id == time)
            })
            .and_then(|time| linked(time.relationships.as_ref(), "item"));
        // Planning Center names the controller as a link, or as a relationship in some answers;
        // either one set means someone has it.
        let controller_link = self
            .data
            .links
            .as_ref()
            .and_then(|links| links.get("controller"))
            .is_some_and(|controller| !controller.is_null());
        let controller_related = relationships
            .and_then(|r| r.get("controller"))
            .and_then(|controller| controller.get("data"))
            .is_some_and(|data| !data.is_null());
        Standing {
            items: items.len(),
            at: current.and_then(|item| items.iter().position(|(_, id)| *id == item)),
            controlled: controller_link || controller_related,
        }
    }
}
