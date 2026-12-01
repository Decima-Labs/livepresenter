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
