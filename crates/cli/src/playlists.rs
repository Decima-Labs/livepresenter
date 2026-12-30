use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use clap::Subcommand;
use livepresenter_api::ThemeId;
use livepresenter_api::client::Client;
use livepresenter_api::command::{Command, LiveCmd, ShowCue};
use livepresenter_api::library::{Cue, Label, Playlist, PlaylistId, PlaylistPlace, TemplateId};
use livepresenter_api::playlist_templates::{PlaylistTemplate, TemplateSave, TemplateUse};
use livepresenter_api::playlists::{
    PlaylistAdd, PlaylistFolder, PlaylistMove, PlaylistName, PlaylistReplace, PlaylistTheme,
};

#[derive(Debug, Subcommand)]
pub enum PlaylistAction {
    /// List the playlists as JSON
    List,
    /// Print one playlist as JSON
    Show { id: String },
    /// Create an empty playlist, such as `playlist create sunday-0900 "Sunday 9am"`
    Create {
        id: String,
        name: String,
        /// The folder the Playlists shelf groups it under, such as "Sunday AM"
        #[arg(long)]
        folder: Option<String>,
    },
    /// Put a cue in a playlist, such as '{"kind":"song","song":"amazing-grace"}'
    Add {
        id: String,
        cue: String,
        /// Where it goes, counting from 0; the end when left out
        #[arg(long)]
        at: Option<u32>,
    },
    /// Put a cue in place of the one at a place, counting from 0
    Replace {
        id: String,
        at: u32,
        cue: String,
        /// The cue expected there; the change is refused when that place holds another
        #[arg(long)]
        was: Option<String>,
    },
    /// Put the cue at a place, counting from 0, on every audience screen from the playlist, so
    /// Next runs on into the playlist's next item
    Go {
        id: String,
        at: u32,
        /// Which slide, counting from 0
        #[arg(long, default_value_t = 0)]
        slide: u32,
    },
    /// Take the cue at a place, counting from 0, out of a playlist
    Remove { id: String, at: u32 },
    /// Move the cue at one place to another, counting from 0
    Move { id: String, from: u32, to: u32 },
    /// Put a playlist in a folder, such as `playlist folder sunday-0900 "Sunday AM"`, or take it
    /// out of the one it's in when no folder is given
    Folder { id: String, folder: Option<String> },
    /// Give a playlist a new name, such as `playlist rename sunday-0900 "Sunday 9 AM"`; its id stays
    Rename { id: String, name: String },
    /// Set every song and passage in a playlist in one theme, such as `playlist theme sunday-0900
    /// lyrics`, or give each its own back when no theme is given
    Theme { id: String, theme: Option<String> },
    /// Sing the song at a place, counting from 0, in one of its named arrangements, such as
    /// `playlist arrangement sunday-0900 2 Sunday`, or in its own order when no name is given
    Arrangement {
        id: String,
        at: u32,
        name: Option<String>,
    },
    /// Delete a playlist; the songs and media it names stay in the library
    Delete { id: String },
    /// Save a playlist with its songs, imported themes and media as one .lpbundle file, to
    /// import on another Mac. Timers, macros and imported Bibles aren't carried; it names those the
    /// playlist uses
    Export {
        id: String,
        #[arg(long)]
        out: PathBuf,
    },
    /// Import a .lpbundle file: its playlist, and the songs, themes and media it carries that
    /// the library lacks; what the library already holds is kept as it is. It names the timers,
    /// macros and Bibles the playlist uses that this Mac lacks
    Import { file: PathBuf },
    /// Playlist templates: save a service's running order and start a new playlist from it
    #[command(subcommand)]
    Template(TemplateAction),
}

#[derive(Debug, Subcommand)]
pub enum TemplateAction {
    /// List the playlist templates as JSON
    List,
    /// Print one playlist template as JSON
    Show { id: String },
    /// Save a template from a JSON file, such as one `playlist template show` printed
    Create { file: PathBuf },
    /// Save a playlist as a template, copying its items
    Save {
        playlist: String,
        id: String,
        /// The template's name; the playlist's name when left out
        name: Option<String>,
    },
    /// Start a new playlist from a template, copying its items
    Use {
        template: String,
        id: String,
        name: String,
        /// The folder the Playlists shelf groups the new playlist under
        #[arg(long)]
        folder: Option<String>,
    },
    /// Delete a playlist template; playlists made from it stay
    Delete { id: String },
}

pub fn run(action: PlaylistAction, client: &Client) -> Result<String> {
    let id = |id: String| PlaylistId::try_from(id).map_err(anyhow::Error::from);
    if let PlaylistAction::Export { id: name, out } = action {
        return export(client, &id(name)?, &out);
    }
    Ok(serde_json::to_string(&match action {
        PlaylistAction::List => return Ok(serde_json::to_string(&client.playlists()?)?),
        PlaylistAction::Show { id: name } => client.playlist(&id(name)?)?,
        PlaylistAction::Create {
            id: name,
            name: label,
            folder,
        } => client.playlist_create(&Playlist {
            id: id(name)?,
            name: Label::try_from(label)?,
            items: Vec::new(),
            folder: folder.map(Label::try_from).transpose()?,
        })?,
        PlaylistAction::Add { id: name, cue, at } => {
            let cue = read_cue(&cue)?;
            client.playlist_add(&id(name)?, &PlaylistAdd { cue, at })?
        }
        PlaylistAction::Replace {
            id: name,
            at,
            cue,
            was,
        } => {
            let cue = read_cue(&cue)?;
            let was = was.as_deref().map(read_cue).transpose()?;
            client.playlist_replace(&id(name)?, at, &PlaylistReplace { cue, was })?
        }
        PlaylistAction::Go {
            id: name,
            at,
            slide,
        } => {
            let playlist = id(name)?;
            let cue = client
                .playlist(&playlist)?
                .items
                .get(usize::try_from(at)?)
                .cloned()
                .with_context(|| format!("{playlist} has no item at {at}"))?;
            let command = Command::Live(LiveCmd::ShowCue(ShowCue {
                cue,
                slide,
                from: Some(PlaylistPlace { playlist, at }),
            }));
            return Ok(serde_json::to_string(&client.send(&command)?)?);
        }
        PlaylistAction::Remove { id: name, at } => client.playlist_remove(&id(name)?, at, None)?,
        PlaylistAction::Move { id: name, from, to } => client.playlist_move(
            &id(name)?,
            &PlaylistMove {
                from,
                to,
                was: None,
            },
        )?,
        PlaylistAction::Folder { id: name, folder } => client.playlist_folder(
            &id(name)?,
            &PlaylistFolder {
                folder: folder.map(Label::try_from).transpose()?,
            },
        )?,
        PlaylistAction::Rename { id: playlist, name } => client.playlist_rename(
            &id(playlist)?,
            &PlaylistName {
                name: Label::try_from(name)?,
            },
        )?,
        PlaylistAction::Theme { id: name, theme } => client.playlist_theme(
            &id(name)?,
            &PlaylistTheme {
                theme: theme.map(ThemeId::try_from).transpose()?,
            },
        )?,
        PlaylistAction::Arrangement {
            id: name,
            at,
            name: arrangement,
        } => sing_in(client, &id(name)?, at, arrangement)?,
        PlaylistAction::Delete { id: name } => client.playlist_delete(&id(name)?)?,
        PlaylistAction::Import { file } => {
            let opened = std::fs::File::open(&file)
                .with_context(|| format!("opening {}", file.display()))?;
            return Ok(serde_json::to_string(&client.playlist_import(opened)?)?);
        }
        PlaylistAction::Export { .. } => unreachable!("exported above"),
        PlaylistAction::Template(action) => return template(action, client),
    })?)
}

fn template(action: TemplateAction, client: &Client) -> Result<String> {
    let id = |id: String| TemplateId::try_from(id).map_err(anyhow::Error::from);
    let playlist = |id: String| PlaylistId::try_from(id).map_err(anyhow::Error::from);
    Ok(serde_json::to_string(&match action {
        TemplateAction::List => return Ok(serde_json::to_string(&client.playlist_templates()?)?),
        TemplateAction::Show { id: name } => client.playlist_template(&id(name)?)?,
        TemplateAction::Create { file } => {
            let bytes =
                std::fs::read(&file).with_context(|| format!("reading {}", file.display()))?;
            let template: PlaylistTemplate = serde_json::from_slice(&bytes)
                .context("the file isn't a playlist template LivePresenter can keep")?;
            client.playlist_template_create(&template)?
        }
        TemplateAction::Save {
            playlist: from,
            id: name,
            name: title,
        } => client.playlist_template_save(
            &playlist(from)?,
            &TemplateSave {
                id: id(name)?,
                name: title.map(Label::try_from).transpose()?,
            },
        )?,
        TemplateAction::Use {
            template,
            id: name,
            name: title,
            folder,
        } => {
            return Ok(serde_json::to_string(&client.playlist_template_use(
                &id(template)?,
                &TemplateUse {
                    id: playlist(name)?,
                    name: Label::try_from(title)?,
                    folder: folder.map(Label::try_from).transpose()?,
                },
            )?)?);
        }
        TemplateAction::Delete { id: name } => client.playlist_template_delete(&id(name)?)?,
    })?)
}

fn read_cue(cue: &str) -> Result<Cue> {
    serde_json::from_str(cue).context("the cue isn't one LivePresenter knows")
}

/// Has the song at `at` sung in its named arrangement `name`, or its own order when none is given.
fn sing_in(
    client: &Client,
    playlist: &PlaylistId,
    at: u32,
    name: Option<String>,
) -> Result<Playlist> {
    let was = client
        .playlist(playlist)?
        .items
        .get(usize::try_from(at)?)
        .cloned()
        .with_context(|| format!("{playlist} has no item at {at}"))?;
    let mut cue = was.clone();
    let Cue::Song {
        song,
        arrangement: picked,
        ..
    } = &mut cue
    else {
        bail!("the item at {at} in {playlist} isn't a song");
    };
    *picked = match name {
        None => None,
        Some(wanted) => {
            let kept = client.song(song)?.arrangements;
            let found = kept
                .iter()
                .find(|named| named.name.as_str().to_lowercase() == wanted.trim().to_lowercase());
            let Some(found) = found else {
                let names: Vec<&str> = kept.iter().map(|n| n.name.as_str()).collect();
                let has = if names.is_empty() {
                    "it has none".to_owned()
                } else {
                    format!("it has {}", names.join(", "))
                };
                bail!("{song} has no arrangement named {wanted}; {has}");
            };
            Some(found.name.clone())
        }
    };
    let was = Some(was);
    Ok(client.playlist_replace(playlist, at, &PlaylistReplace { cue, was })?)
}

/// Writes the bundle beside `out` first, so a bundle cut short never takes the name of a whole one.
fn export(client: &Client, id: &PlaylistId, out: &Path) -> Result<String> {
    let mut part = out.as_os_str().to_owned();
    part.push(".part");
    let part = PathBuf::from(part);
    let written = std::fs::File::create(&part)
        .with_context(|| format!("writing {}", part.display()))
        .and_then(|mut file| {
            let sent = client.playlist_export(id, &mut file)?;
            file.sync_all()?;
            Ok(sent)
        })
        .and_then(|sent| {
            std::fs::rename(&part, out).with_context(|| format!("writing {}", out.display()))?;
            Ok(sent)
        });
    match written {
        Ok((bytes, left_out)) => Ok(serde_json::to_string(
            &serde_json::json!({ "path": out, "bytes": bytes, "left_out": left_out }),
        )?),
        Err(error) => {
            let _ = std::fs::remove_file(&part);
            Err(error)
        }
    }
}
