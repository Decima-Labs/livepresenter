use std::io::Read;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use clap::Subcommand;
use livepresenter_api::bible::{BIBLE_FILE_MAX_BYTES, BibleImport, BibleLookup, BibleSearch};
use livepresenter_api::client::Client;
use livepresenter_api::library::{BibleId, Cue, Label, Parallel, ParallelLayout};
use livepresenter_api::{Command, LiveCmd, ShowCue};

#[derive(Debug, Subcommand)]
pub enum BibleAction {
    /// List the translations as JSON
    List,
    /// Import a translation from an OSIS or Zefania file, or one or more USFM files that make one translation
    Import {
        /// Short id the translation is cued by, such as kjv
        #[arg(long)]
        id: String,
        /// Its full name, such as "King James Version"
        #[arg(long)]
        name: String,
        /// Who may copy it, such as "Public domain"
        #[arg(long)]
        license: String,
        #[arg(required = true)]
        files: Vec<PathBuf>,
    },
    /// Delete a translation
    Delete { id: String },
    /// Print the verses a reference such as John 3:16-18 names, with the passage that cues them, as JSON
    Lookup {
        /// The translation, such as kjv
        id: String,
        /// Such as John 3:16-18, 1 Cor 13 or Jude 3; quotes are optional
        #[arg(required = true)]
        reference: Vec<String>,
    },
    /// Put the verses a reference such as John 3:16-18 names on every audience screen
    Show {
        /// The translation, such as kjv
        id: String,
        /// Such as John 3:16-18, 1 Cor 13 or Jude 3; quotes are optional
        #[arg(required = true)]
        reference: Vec<String>,
        /// Which of the passage's slides, counting from 0
        #[arg(long, default_value_t = 0)]
        slide: u32,
        /// At most this many verses on a slide; without it, as many as fit
        #[arg(long)]
        verses_per_slide: Option<std::num::NonZeroU8>,
        /// The theme to set the slides in, such as bible-large; bible-verse without it
        #[arg(long)]
        theme: Option<String>,
        /// A second translation of the same verses on each slide, beside the first
        #[arg(long)]
        with: Option<String>,
        /// Put the second translation under the first rather than beside it
        #[arg(long, requires = "with")]
        stacked: bool,
    },
    /// Print the verses, in canon order, that have every one of some words, as JSON
    Search {
        /// The translation, such as kjv
        id: String,
        /// Up to 8 words, in any order and case; each matches words starting with it
        #[arg(required = true)]
        words: Vec<String>,
        /// How many verses to print, 1 to 200
        #[arg(long, default_value_t = livepresenter_api::bible::SEARCH_HITS_DEFAULT)]
        limit: u16,
    },
}

pub fn run(action: BibleAction, client: &Client) -> Result<String> {
    Ok(match action {
        BibleAction::List => serde_json::to_string(&client.bibles()?)?,
        BibleAction::Import {
            id,
            name,
            license,
            files,
        } => {
            let about = BibleImport {
                id: BibleId::try_from(id)?,
                name: Label::try_from(name)?,
                license: Label::try_from(license)?,
            };
            serde_json::to_string(&client.bible_import(&about, &read_files(&files)?)?)?
        }
        BibleAction::Lookup { id, reference } => serde_json::to_string(&client.bible_lookup(
            &BibleId::try_from(id)?,
            &BibleLookup {
                reference: Label::try_from(reference.join(" "))?,
            },
        )?)?,
        BibleAction::Show {
            id,
            reference,
            slide,
            verses_per_slide,
            theme,
            with,
            stacked,
        } => {
            let bible = BibleId::try_from(id)?;
            let parallel = with
                .map(|second| -> Result<Parallel> {
                    Ok(Parallel {
                        bible: BibleId::try_from(second)?,
                        layout: if stacked {
                            ParallelLayout::Stacked
                        } else {
                            ParallelLayout::SideBySide
                        },
                    })
                })
                .transpose()?;
            let theme = theme
                .map(livepresenter_api::ThemeId::try_from)
                .transpose()?;
            let found = client.bible_lookup(
                &bible,
                &BibleLookup {
                    reference: Label::try_from(reference.join(" "))?,
                },
            )?;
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
            serde_json::to_string(&client.send(&Command::Live(LiveCmd::ShowCue(ShowCue {
                cue,
                slide,
                from: None,
                build: 0,
            })))?)?
        }
        BibleAction::Search { id, words, limit } => serde_json::to_string(&client.bible_search(
            &BibleId::try_from(id)?,
            &BibleSearch {
                words: Label::try_from(words.join(" "))?,
                limit: Some(limit),
            },
        )?)?,
        BibleAction::Delete { id } => {
            serde_json::to_string(&client.bible_delete(&BibleId::try_from(id)?)?)?
        }
    })
}

/// Joins the files into one, the way eBible.org and others publish a translation as one USFM
/// file per book.
fn read_files(paths: &[PathBuf]) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    for (n, path) in paths.iter().enumerate() {
        if n > 0 {
            bytes.push(b'\n');
        }
        let start = bytes.len();
        read_into(&mut bytes, path)?;
        // An OSIS or Zefania file holds a whole translation in one root element, so only USFM
        // books join.
        if paths.len() > 1 && !is_usfm(bytes.get(start..).unwrap_or_default()) {
            bail!(
                "{} isn't USFM: only USFM books, one file each, are joined into one translation, so import an OSIS or Zefania file on its own",
                path.display()
            );
        }
    }
    Ok(bytes)
}

fn is_usfm(bytes: &[u8]) -> bool {
    String::from_utf8_lossy(bytes)
        .trim_start_matches(|c: char| c.is_whitespace() || c == '\u{FEFF}')
        .starts_with('\\')
}

fn read_into(bytes: &mut Vec<u8>, path: &Path) -> Result<()> {
    let limit = BIBLE_FILE_MAX_BYTES as u64;
    let room = limit.saturating_sub(bytes.len() as u64);
    let file = std::fs::File::open(path).with_context(|| format!("opening {}", path.display()))?;
    file.take(room + 1)
        .read_to_end(bytes)
        .with_context(|| format!("reading {}", path.display()))?;
    if bytes.len() as u64 > limit {
        bail!("the files add up to more than a Bible file can be ({limit} bytes)");
    }
    Ok(())
}
