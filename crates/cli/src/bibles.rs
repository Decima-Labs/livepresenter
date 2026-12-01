use std::io::Read;
use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use clap::Subcommand;
use livepresenter_api::bible::{BIBLE_FILE_MAX_BYTES, BibleImport};
use livepresenter_api::client::Client;
use livepresenter_api::library::{BibleId, Label};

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
        BibleAction::Delete { id } => {
            serde_json::to_string(&client.bible_delete(&BibleId::try_from(id)?)?)?
        }
    })
}

/// Joins the files into one, the way eBible.org and others publish a translation as one USFM
/// file per book.
fn read_files(paths: &[PathBuf]) -> Result<Vec<u8>> {
    let mut bytes = Vec::new();
    for path in paths {
        read_into(&mut bytes, path)?;
        bytes.push(b'\n');
    }
    Ok(bytes)
}

fn read_into(bytes: &mut Vec<u8>, path: &Path) -> Result<()> {
    let limit = BIBLE_FILE_MAX_BYTES as u64;
    let file = std::fs::File::open(path).with_context(|| format!("opening {}", path.display()))?;
    file.take(limit + 1)
        .read_to_end(bytes)
        .with_context(|| format!("reading {}", path.display()))?;
    if bytes.len() as u64 > limit {
        bail!("the files add up to more than a Bible file can be ({limit} bytes)");
    }
    Ok(())
}
