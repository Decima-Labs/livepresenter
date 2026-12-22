//! What playlists, songs, themes and layouts show and play, found in one place so a bundle and the
//! shared folder carry the same.

use std::collections::BTreeSet;

use livepresenter_api::layouts::{Content, Items};
use livepresenter_api::library::{Cue, LayoutId, MediaId, SongId};
use livepresenter_api::songs::Song;
use livepresenter_api::theme::{Theme, ThemeId};

#[derive(Debug, Default)]
pub struct Uses {
    pub songs: BTreeSet<SongId>,
    pub themes: BTreeSet<ThemeId>,
    pub layouts: BTreeSet<LayoutId>,
    pub media: BTreeSet<MediaId>,
}

impl Uses {
    /// Names a song's every field, so one added later has to be placed here to compile.
    pub fn cue(&mut self, cue: &Cue) {
        match cue {
            Cue::Song {
                song,
                theme,
                background,
                track,
                arrangement: _,
                transition: _,
                r#macro: _,
                advance_s: _,
            } => {
                self.songs.insert(song.clone());
                self.themes.extend(theme.clone());
                self.media.extend(background.clone());
                self.media
                    .extend(track.as_ref().map(|track| track.media.clone()));
            }
            Cue::Scripture { theme, .. } => self.themes.extend(theme.clone()),
            Cue::Media { media, .. } => {
                self.media.insert(media.clone());
            }
            Cue::Timer { background, .. } => self.media.extend(background.clone()),
            Cue::Layout { layout, .. } => {
                self.layouts.insert(layout.clone());
            }
            Cue::Input { .. } | Cue::Placeholder { .. } | Cue::Header { .. } => {}
        }
    }

    pub fn song(&mut self, song: &Song) {
        self.themes.extend(song.theme.clone());
        self.media.extend(song.background.clone());
        for section in &song.sections {
            self.themes.extend(section.theme.clone());
            let looks = section.looks.iter();
            looks.for_each(|look| self.items(&look.items));
        }
    }

    pub fn theme(&mut self, theme: &Theme) {
        theme.items.iter().for_each(|items| self.items(items));
    }

    pub fn items(&mut self, items: &Items) {
        for item in items.items() {
            if let Content::Media { media, .. } = &item.content {
                self.media.insert(media.clone());
            }
        }
    }
}
