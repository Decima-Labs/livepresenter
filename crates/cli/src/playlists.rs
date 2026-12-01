use anyhow::{Context, Result};
use clap::Subcommand;
use livepresenter_api::client::Client;
use livepresenter_api::library::{Cue, Label, Playlist, PlaylistId};
use livepresenter_api::playlists::{PlaylistAdd, PlaylistMove};

#[derive(Debug, Subcommand)]
pub enum PlaylistAction {
    /// List the playlists as JSON
    List,
    /// Print one playlist as JSON
    Show { id: String },
    /// Create an empty playlist, such as `playlist create sunday-0900 "Sunday 9am"`
    Create { id: String, name: String },
    /// Put a cue in a playlist, such as '{"kind":"song","song":"amazing-grace"}'
    Add {
        id: String,
        cue: String,
        /// Where it goes, counting from 0; the end when left out
        #[arg(long)]
        at: Option<u32>,
    },
    /// Take the cue at a place, counting from 0, out of a playlist
    Remove { id: String, at: u32 },
    /// Move the cue at one place to another, counting from 0
    Move { id: String, from: u32, to: u32 },
    /// Delete a playlist; the songs and media it names stay in the library
    Delete { id: String },
}

pub fn run(action: PlaylistAction, client: &Client) -> Result<String> {
    let id = |id: String| PlaylistId::try_from(id).map_err(anyhow::Error::from);
    Ok(serde_json::to_string(&match action {
        PlaylistAction::List => return Ok(serde_json::to_string(&client.playlists()?)?),
        PlaylistAction::Show { id: name } => client.playlist(&id(name)?)?,
        PlaylistAction::Create {
            id: name,
            name: label,
        } => client.playlist_create(&Playlist {
            id: id(name)?,
            name: Label::try_from(label)?,
            items: Vec::new(),
        })?,
        PlaylistAction::Add { id: name, cue, at } => {
            let cue: Cue =
                serde_json::from_str(&cue).context("the cue isn't one LivePresenter knows")?;
            client.playlist_add(&id(name)?, &PlaylistAdd { cue, at })?
        }
        PlaylistAction::Remove { id: name, at } => client.playlist_remove(&id(name)?, at)?,
        PlaylistAction::Move { id: name, from, to } => {
            client.playlist_move(&id(name)?, PlaylistMove { from, to })?
        }
        PlaylistAction::Delete { id: name } => client.playlist_delete(&id(name)?)?,
    })?)
}
