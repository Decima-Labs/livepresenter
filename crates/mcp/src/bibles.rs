//! The Bible translations' tools: listing them, and finding verses by reference or by words.

use livepresenter_api::bible::{BibleLookup, BibleSearch};
use livepresenter_api::client::Client;
use livepresenter_api::library::{BibleId, Cue, Label, Parallel};
use livepresenter_api::{Command, LiveCmd, ShowCue};
use schemars::JsonSchema;
use schemars::generate::SchemaSettings;
use serde::Deserialize;
use serde_json::{Value, json};

use super::{as_text, refused};

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum BibleTool {
    List,
    Lookup,
    Search,
    Show,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Lookup {
    /// The translation, such as kjv; see the bibles tool.
    bible: BibleId,
    /// Verses in one chapter, such as "John 3:16-18", "1 Cor 13", "Ps 23:1" or "Jude 3".
    reference: Label,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Show {
    /// The translation, such as kjv; see the bibles tool.
    bible: BibleId,
    /// Verses in one chapter, such as "John 3:16-18", "1 Cor 13", "Ps 23:1" or "Jude 3".
    reference: Label,
    /// Which of the passage's slides, counting from 0; the first unless given.
    #[serde(default)]
    slide: u32,
    /// At most this many verses on a slide; as many as fit unless given.
    #[serde(default)]
    verses_per_slide: Option<std::num::NonZeroU8>,
    /// The theme to set the slides in, such as bible-large; bible-verse unless given.
    #[serde(default)]
    theme: Option<livepresenter_api::ThemeId>,
    /// A second translation of the same verses on each slide, side by side unless the layout
    /// is stacked.
    #[serde(default)]
    parallel: Option<Parallel>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Search {
    /// The translation, such as kjv; see the bibles tool.
    bible: BibleId,
    /// Up to 8 words a verse must all have, in any order and any case. Each matches a word
    /// that starts with it, so "love" finds "loved" and "loveth".
    words: Label,
    /// How many verses to answer with, 1 to 200; 50 unless given.
    #[serde(default)]
    #[schemars(range(min = 1, max = 200))]
    limit: Option<u16>,
}

impl BibleTool {
    pub(crate) const ALL: [Self; 4] = [Self::List, Self::Lookup, Self::Search, Self::Show];

    pub(crate) fn name(self) -> &'static str {
        match self {
            Self::List => "bibles",
            Self::Lookup => "bible_lookup",
            Self::Search => "bible_search",
            Self::Show => "bible_show",
        }
    }

    pub(crate) fn describe(self) -> Value {
        let mut generator = SchemaSettings::draft2020_12()
            .with(|settings| {
                settings.inline_subschemas = true;
                settings.meta_schema = None;
            })
            .into_generator();
        let (description, schema) = match self {
            Self::List => (
                "List the Bible translations: id, name, licence and how many verses each holds",
                json!({ "type": "object", "properties": {}, "additionalProperties": false }),
            ),
            Self::Lookup => (
                "Read the verses a reference such as John 3:16-18 names, with the passage that cues them as a scripture cue",
                generator.root_schema_for::<Lookup>().to_value(),
            ),
            Self::Search => (
                "Find the verses, in canon order, that have every one of some words, each with its reference and passage",
                generator.root_schema_for::<Search>().to_value(),
            ),
            Self::Show => (
                "Put the verses a reference such as John 3:16-18 names on the audience screens, labelled with the reference and translation. This changes what the congregation sees, so it works only while a person in the booth has let AI run the screens",
                generator.root_schema_for::<Show>().to_value(),
            ),
        };
        let read_only = self != Self::Show;
        json!({
            "name": self.name(),
            "description": description,
            "inputSchema": schema,
            "annotations": { "readOnlyHint": read_only, "destructiveHint": false, "openWorldHint": false },
        })
    }

    pub(crate) fn call(self, client: &Client, arguments: &Value) -> Value {
        let text = arguments.to_string();
        let wrong = |failure: serde_json::Error| {
            refused(&format!(
                "those aren't {}'s arguments: {}",
                self.name(),
                livepresenter_api::problem::json_fault(&failure)
            ))
        };
        match self {
            Self::List => {
                if arguments.as_object().is_some_and(|given| !given.is_empty()) {
                    return refused("bibles takes no arguments");
                }
                as_text(client.bibles())
            }
            Self::Lookup => match serde_json::from_str::<Lookup>(&text) {
                Ok(Lookup { bible, reference }) => {
                    as_text(client.bible_lookup(&bible, &BibleLookup { reference }))
                }
                Err(failure) => wrong(failure),
            },
            Self::Search => match serde_json::from_str::<Search>(&text) {
                Ok(Search {
                    bible,
                    words,
                    limit,
                }) => as_text(client.bible_search(&bible, &BibleSearch { words, limit })),
                Err(failure) => wrong(failure),
            },
            Self::Show => match serde_json::from_str::<Show>(&text) {
                Ok(Show {
                    bible,
                    reference,
                    slide,
                    verses_per_slide,
                    theme,
                    parallel,
                }) => as_text(
                    client
                        .bible_lookup(&bible, &BibleLookup { reference })
                        .and_then(|found| {
                            let cue = Cue::Scripture {
                                r#macro: None,
                                bible,
                                passage: found.passage,
                                verses_per_slide,
                                theme,
                                parallel,
                                background: None,
                                transition: None,
                                advance_s: None,
                            };
                            client.send(&Command::Live(LiveCmd::ShowCue(ShowCue {
                                cue,
                                slide,
                                from: None,
                                build: 0,
                            })))
                        }),
                ),
                Err(failure) => wrong(failure),
            },
        }
    }
}
