//! What playlists, songs, themes, layouts and commands name, found in one place so a bundle, the
//! shared folder, a delete and the guard on what is in use go by the same.

use std::collections::BTreeSet;

use livepresenter_api::command::{Command, LiveCmd};
use livepresenter_api::layouts::{Content, Items};
use livepresenter_api::library::{
    BibleId, Cue, LayoutId, LookId, MacroId, MediaId, MessageId, PlaylistId, SongId, StageLayoutId,
    TimerId,
};
use livepresenter_api::songs::Song;
use livepresenter_api::theme::{Theme, ThemeId};

#[derive(Debug, Default)]
pub struct Uses {
    pub songs: BTreeSet<SongId>,
    pub themes: BTreeSet<ThemeId>,
    pub layouts: BTreeSet<LayoutId>,
    pub media: BTreeSet<MediaId>,
    pub playlists: BTreeSet<PlaylistId>,
    pub stage_layouts: BTreeSet<StageLayoutId>,
    pub looks: BTreeSet<LookId>,
    pub messages: BTreeSet<MessageId>,
    pub timers: BTreeSet<TimerId>,
    pub macros: BTreeSet<MacroId>,
    pub bibles: BTreeSet<BibleId>,
}

impl Uses {
    /// Names a song's every field, so one added later has to be placed here to compile.
    pub fn cue(&mut self, cue: &Cue) {
        self.macros.extend(cue.cue_macro().cloned());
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
            Cue::Scripture {
                bible,
                theme,
                parallel,
                background,
                ..
            } => {
                self.bibles.insert(bible.clone());
                self.bibles
                    .extend(parallel.as_ref().map(|parallel| parallel.bible.clone()));
                self.themes.extend(theme.clone());
                self.media.extend(background.clone());
            }
            Cue::Media { media, .. } => {
                self.media.insert(media.clone());
            }
            Cue::Timer {
                timer, background, ..
            } => {
                self.timers.insert(timer.clone());
                self.media.extend(background.clone());
            }
            Cue::Layout { layout, .. } => {
                self.layouts.insert(layout.clone());
            }
            Cue::Input { .. } | Cue::Placeholder { .. } | Cue::Header { .. } => {}
        }
    }

    pub fn song(&mut self, song: &Song) {
        self.themes.extend(song.theme.clone());
        self.media.extend(song.background.clone());
        if let Some(timeline) = &song.timeline {
            if let livepresenter_api::timelines::TimelineClock::Audio { media } = &timeline.clock {
                self.media.insert(media.clone());
            }
            for cue in &timeline.cues {
                if let Some(action) = &cue.action {
                    self.command(action);
                }
            }
        }
        for section in &song.sections {
            self.themes.extend(section.theme.clone());
            self.macros
                .extend(section.macros.iter().map(|on| on.r#macro.clone()));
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

    pub fn command(&mut self, command: &Command) {
        let Command::Live(command) = command;
        match command {
            LiveCmd::ShowText(show) => {
                self.themes.extend(show.theme.clone());
                self.layouts.extend(show.layout.clone());
            }
            LiveCmd::ShowCue(show) => {
                self.cue(&show.cue);
                self.playlists
                    .extend(show.from.as_ref().map(|from| from.playlist.clone()));
            }
            LiveCmd::SetBackground(set) => self.media.extend(set.media.clone()),
            LiveCmd::ShowMessage(show) => self.messages.extend([show.message.clone()]),
            LiveCmd::ShowProp(show) => self.media.extend([show.media.clone()]),
            LiveCmd::ClearProp(clear) => self.media.extend(clear.media.clone()),
            LiveCmd::StartTimer(on) | LiveCmd::StopTimer(on) | LiveCmd::ResetTimer(on) => {
                self.timers.extend([on.timer.clone()]);
            }
            LiveCmd::RunMacro(run) => self.macros.extend([run.r#macro.clone()]),
            LiveCmd::SetStageLayout(set) => self.stage_layouts.extend(set.layout.clone()),
            LiveCmd::UseLook(on) => self.looks.extend([on.look.clone()]),
            _ => {}
        }
    }
}
