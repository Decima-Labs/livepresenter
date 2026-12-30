use schemars::JsonSchema;
use serde::{Deserialize, Serialize};

use crate::layouts::{Item, Items};

pub const BUILD_DELAY_MAX_MS: u16 = 60_000;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum BuildKind {
    Appear,
    Leave,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum BuildStart {
    Click,
    WithPrevious,
    AfterDelay,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Build {
    pub kind: BuildKind,
    pub start: BuildStart,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub delay_ms: Option<u16>,
}

#[derive(Debug, thiserror::Error, PartialEq, Eq)]
pub enum BuildError {
    #[error("an after-delay build needs delay_ms from 1 to {BUILD_DELAY_MAX_MS}")]
    Delay,
    #[error("delay_ms is only for an after-delay build")]
    DelayUnused,
    #[error("a build step is past the last build on this slide")]
    Step,
}

impl Build {
    pub fn check(self) -> Result<Self, BuildError> {
        match (self.start, self.delay_ms) {
            (BuildStart::AfterDelay, Some(ms)) if (1..=BUILD_DELAY_MAX_MS).contains(&ms) => {
                Ok(self)
            }
            (BuildStart::AfterDelay, _) => Err(BuildError::Delay),
            (_, Some(_)) => Err(BuildError::DelayUnused),
            (_, None) => Ok(self),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Group {
    pub step: u16,
    pub delay_ms: Option<u16>,
}

#[must_use]
pub fn groups(items: &Items) -> Vec<Group> {
    let mut groups = Vec::new();
    let mut step = 0_u16;
    for item in items.items() {
        let Some(build) = item.build else {
            continue;
        };
        match build.start {
            BuildStart::WithPrevious if step > 0 => {}
            BuildStart::WithPrevious | BuildStart::Click => {
                step = step.saturating_add(1);
                groups.push(Group {
                    step,
                    delay_ms: None,
                });
            }
            BuildStart::AfterDelay => {
                step = step.saturating_add(1);
                groups.push(Group {
                    step,
                    delay_ms: build.delay_ms,
                });
            }
        }
    }
    groups
}

#[must_use]
pub fn last_step(items: &Items) -> u16 {
    groups(items).last().map_or(0, |group| group.step)
}

#[must_use]
pub fn has_builds(items: &Items) -> bool {
    items.items().iter().any(|item| item.build.is_some())
}

#[must_use]
pub fn shown(item: &Item, items: &Items, step: u16) -> bool {
    let Some(build) = item.build else {
        return true;
    };
    let at = item_step(item, items);
    match build.kind {
        BuildKind::Appear => at <= step,
        BuildKind::Leave => at > step,
    }
}

fn item_step(item: &Item, items: &Items) -> u16 {
    let mut step = 0_u16;
    for current in items.items() {
        let Some(build) = current.build else {
            continue;
        };
        match build.start {
            BuildStart::WithPrevious if step > 0 => {}
            BuildStart::WithPrevious | BuildStart::Click | BuildStart::AfterDelay => {
                step = step.saturating_add(1);
            }
        }
        if std::ptr::eq(current, item) {
            return step;
        }
    }
    0
}

#[must_use]
pub fn delay_after(items: &Items, step: u16) -> Option<u16> {
    groups(items)
        .into_iter()
        .find(|group| group.step == step.saturating_add(1))
        .and_then(|group| group.delay_ms)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct SetBuild {
    pub step: u16,
}
