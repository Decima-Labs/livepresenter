//! What the screens, the stream, the speakers and a running timer use now or put up next by
//! themselves, so an assistant nobody armed can't change it by writing to the library. Every
//! library write says at its route what it touches, and is refused here.

use std::collections::{BTreeMap, BTreeSet};
use std::fmt;

use axum::response::Response;
use livepresenter_api::command::{Command, LiveCmd, ShowCue};
use livepresenter_api::library::{
    BibleId, Cue, LayoutId, LookId, MacroId, MediaId, MessageId, PlaylistId, PlaylistPlace, Slide,
    SongId, StageLayoutId, TimerId,
};
use livepresenter_api::macros::Macro;
use livepresenter_api::screens::{OutputName, Wall};
use livepresenter_api::settings::Settings;
use livepresenter_api::{ArmedScope, Live, ProblemCode, State, ThemeId};

use super::at_zero::going_up;
use super::{
    ARM_FIRST, Reached, Shared, Step, UserEvent, ask, beyond, first_from, problem, trusted,
};
use crate::tokens::Caller;
use crate::uses::Uses;

/// What a library write may change that is in use, said where its route is mounted.
#[derive(Debug, Clone, Copy)]
pub(super) enum Touches {
    /// It only files, names or copies, adds what nothing can be using yet, or asks now for a sync the
    /// engine makes by itself.
    Nothing,
    /// The item its path names, checked before its handler runs.
    Named(Stored),
    /// What its body names, which its handler gives to [`refusal`].
    Body,
}

#[derive(Debug, Clone, Copy)]
pub(super) enum Stored {
    Song,
    Theme,
    Layout,
    Media,
    Timer,
    Bible,
    Playlist,
    StageLayout,
    Message,
    Macro,
    Look,
}

impl Stored {
    /// The item of this kind called `id`; None for an id nothing can have, which the route refuses.
    pub(super) fn item(self, id: String) -> Option<Item> {
        match self {
            Self::Song => id.try_into().ok().map(Item::Song),
            Self::Theme => id.try_into().ok().map(Item::Theme),
            Self::Layout => id.try_into().ok().map(Item::Layout),
            Self::Media => id.try_into().ok().map(Item::Media),
            Self::Timer => id.try_into().ok().map(Item::Timer),
            Self::Bible => id.try_into().ok().map(Item::Bible),
            Self::Playlist => id.try_into().ok().map(Item::Playlist),
            Self::StageLayout => id.try_into().ok().map(Item::StageLayout),
            Self::Message => id.try_into().ok().map(Item::Message),
            Self::Macro => id.try_into().ok().map(Item::Macro),
            Self::Look => id.try_into().ok().map(Item::Look),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
pub(super) enum Item {
    Song(SongId),
    Theme(ThemeId),
    Layout(LayoutId),
    Media(MediaId),
    Timer(TimerId),
    Bible(BibleId),
    /// A playlist's items, in use while they go up by themselves.
    Playlist(PlaylistId),
    /// The playlist the live item came from, even while a person steps through it: an item put in
    /// it that goes on by itself would take the screens over.
    LivePlaylist(PlaylistId),
    StageLayout(StageLayoutId),
    Message(MessageId),
    Macro(MacroId),
    Look(LookId),
    /// Which theme the settings give songs.
    SongTheme,
    /// Which theme the settings give lower thirds.
    LowerThirdTheme,
}

impl fmt::Display for Item {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::Song(id) => write!(f, "the song {id}"),
            Self::Theme(id) => write!(f, "the theme {}", id.as_str()),
            Self::Layout(id) => write!(f, "the layout {id}"),
            Self::Media(id) => write!(f, "the media item {id}"),
            Self::Timer(id) => write!(f, "the timer {id}"),
            Self::Bible(id) => write!(f, "the Bible {id}"),
            Self::Playlist(id) | Self::LivePlaylist(id) => write!(f, "the playlist {id}"),
            Self::StageLayout(id) => write!(f, "the stage layout {id}"),
            Self::Message(id) => write!(f, "the message {id}"),
            Self::Macro(id) => write!(f, "the macro {id}"),
            Self::Look(id) => write!(f, "the look {id}"),
            Self::SongTheme => f.write_str("the settings' song theme"),
            Self::LowerThirdTheme => f.write_str("the settings' lower-third theme"),
        }
    }
}

const LIVE: &str = "live on the screens";
const BY_ITSELF: &str = "going up by itself, item after item";
const AT_ZERO: &str = "what a started timer puts up at zero";
const RUN: &str = "run by an item in use";
const STEP: &str = "in a macro an item in use runs";

/// What goes up by itself after the items found so far.
#[derive(Debug, Clone, PartialEq, Eq, PartialOrd, Ord)]
enum Ahead {
    Playlist(PlaylistId),
    /// What the timer puts up at zero, with the playlist its item goes up from, if one does.
    Zero(TimerId, Option<PlaylistId>),
}

/// Each item in use, with where.
pub(super) struct InUse<'a> {
    shared: &'a Shared,
    settings: Settings,
    items: BTreeMap<Item, &'static str>,
    ahead: Vec<(Ahead, &'static str)>,
}

/// Refuses an agent a change to `items` when one is in use, unless it may run the screens now.
pub(super) async fn refusal(
    shared: &Shared,
    caller: &Caller,
    items: impl IntoIterator<Item = Item>,
) -> Option<Response> {
    let mut items = items.into_iter().peekable();
    if trusted(shared, caller, ArmedScope::LiveControl) || items.peek().is_none() {
        return None;
    }
    match InUse::now(shared).await {
        Ok(used) => items.find_map(|item| used.refuses(caller, &item)),
        Err(response) => Some(response),
    }
}

/// Refuses an agent `what`, unless it holds `scope` and a person has armed AI, and says what a
/// person can do about it.
pub(super) fn unless_armed(
    shared: &Shared,
    caller: &Caller,
    scope: ArmedScope,
    what: &str,
) -> Option<Response> {
    if trusted(shared, caller, scope) {
        return None;
    }
    tracing::warn!(token = caller.id, what, "refused an assistant nobody armed");
    if caller.grant.allows(scope.into()) {
        return Some(problem(
            ProblemCode::AiNotArmed,
            &format!("{what}; {ARM_FIRST}"),
        ));
    }
    let (name, flag) = match scope {
        ArmedScope::LiveControl => ("live:control", "--allow-live"),
        ArmedScope::OutputsAdmin => ("outputs:admin", "--allow-outputs"),
    };
    Some(problem(
        ProblemCode::ScopeMissing,
        &format!(
            "{what}; changing that needs the {name} scope, which the token doesn't hold: a person can give one with livepresenter mcp install {flag}, then livepresenter mcp arm --minutes <n>"
        ),
    ))
}

/// Whether the next item goes up by itself after this one.
pub(super) fn goes_on(cue: &Cue) -> bool {
    cue.advance().is_some()
        || matches!(
            cue,
            Cue::Media {
                then_next: true,
                ..
            }
        )
}

/// The items from the one a countdown is set to put up through the one that would go up now, since an
/// edit to one passed over could put that up instead. An input may not be ready by then, so the
/// item after it counts too.
async fn up_at_zero(shared: &Shared, named: &PlaylistPlace, item: Option<&Cue>) -> Vec<Cue> {
    let held = shared.songs.playlist(&named.playlist);
    let (Some(held), Some(mut place)) = (held, going_up(shared, named, item)) else {
        return Vec::new();
    };
    let (mut items, first) = (held.items, usize::try_from(place.at).unwrap_or(usize::MAX));
    let mut reached = first_from(shared, &place, Step::Next).await;
    while let Some(Reached::Slide(ShowCue { from: Some(at), .. }) | Reached::Sound(at, _)) = reached
    {
        place = at;
        let last = usize::try_from(place.at).unwrap_or(usize::MAX);
        if !matches!(items.get(last), Some(Cue::Input { .. })) {
            items.truncate(last.saturating_add(1));
            break;
        }
        reached = beyond(shared, &place, Step::Next).await;
    }
    items.into_iter().skip(first).collect()
}

impl<'a> InUse<'a> {
    pub(super) async fn now(shared: &'a Shared) -> Result<Self, Response> {
        let state = ask(&shared.proxy, None, UserEvent::State).await?;
        let mut used = Self {
            shared,
            settings: shared.settings.get(),
            items: BTreeMap::new(),
            ahead: Vec::new(),
        };
        used.live(&state);
        used.over_the_slide(&state);
        used.timers(&state);
        used.outputs();
        // A chain of timers and playlists can come round to one it started from.
        let mut followed = BTreeSet::new();
        while let Some((ahead, place)) = used.ahead.pop() {
            if !followed.insert(ahead.clone()) {
                continue;
            }
            match ahead {
                Ahead::Playlist(id) => used.playlist(&id, place),
                Ahead::Zero(timer, from) => used.zero(&timer, from).await,
            }
        }
        Ok(used)
    }

    pub(super) fn refuses(&self, caller: &Caller, item: &Item) -> Option<Response> {
        let runs = |media| self.shared.player.runs(media) || self.shared.walls.runs(media);
        let place = match (self.items.get(item), item) {
            (Some(place), _) => place,
            (None, Item::Media(media)) if runs(media) => LIVE,
            (None, _) => return None,
        };
        let what = format!("{item} is {place}");
        unless_armed(self.shared, caller, ArmedScope::LiveControl, &what)
    }

    fn note(&mut self, item: Item, place: &'static str) {
        self.items.entry(item).or_insert(place);
    }

    fn goes_up(&mut self, id: &PlaylistId, place: &'static str) {
        self.ahead.push((Ahead::Playlist(id.clone()), place));
    }

    fn live(&mut self, state: &State) {
        let mut shown = Uses::default();
        shown.media.extend(state.backdrop().cloned());
        match &state.live {
            Live::Nothing => {}
            Live::Text { theme, layout, .. } => {
                shown.themes.insert(theme.clone());
                shown.layouts.extend(layout.clone());
            }
            Live::Cue {
                cue, slide, from, ..
            } => {
                match slide {
                    Slide::Text { theme, items, .. } => {
                        shown.themes.insert(theme.clone());
                        if let Some(items) = items {
                            shown.items(items);
                        }
                    }
                    Slide::Page { media, .. } | Slide::Video { media } => {
                        shown.media.insert(media.clone());
                    }
                    Slide::Layout { layout } => {
                        shown.layouts.insert(layout.clone());
                    }
                    Slide::Input { .. } => {}
                }
                let from = from.as_ref().map(|from| &from.playlist);
                self.cue(cue, from, LIVE);
                if let Some(from) = from {
                    self.note(Item::LivePlaylist(from.clone()), LIVE);
                    // Any of them, since an edit can leave another of its items standing for the
                    // live one.
                    let held = self.shared.songs.playlist(from);
                    let goes = held.is_some_and(|held| held.items.iter().any(goes_on));
                    if goes || self.shared.singer.get().switch {
                        self.goes_up(from, BY_ITSELF);
                    }
                }
            }
        }
        self.uses(shown, LIVE);
    }

    /// The props, message, lower third, stage layouts and walk-in music.
    fn over_the_slide(&mut self, state: &State) {
        for prop in &state.props {
            self.note(Item::Media(prop.media.clone()), "a prop on the screens");
        }
        if let Some(shown) = &state.message {
            self.note(Item::Message(shown.message.clone()), LIVE);
        }
        if state.lower_third.is_some() {
            self.note(Item::LowerThirdTheme, "the one the live lower third is in");
            self.theme(self.settings.lower_third_theme.clone(), LIVE);
        }
        let screens = &state.screens;
        let stages = [&screens.stage_layout, &screens.stage_two_layout];
        for layout in stages.into_iter().flatten() {
            self.note(Item::StageLayout(layout.clone()), "on a stage screen");
        }
        for media in self.shared.audio.status().media {
            self.note(Item::Media(media), "playing as walk-in music");
        }
    }

    fn timers(&mut self, state: &State) {
        for reading in &state.timers {
            self.note(Item::Timer(reading.timer.clone()), "started");
            self.ahead
                .push((Ahead::Zero(reading.timer.clone(), None), AT_ZERO));
        }
    }

    async fn zero(&mut self, timer: &TimerId, from: Option<PlaylistId>) {
        let timer = self.shared.timers.find(timer);
        let Some(at_zero) = timer.and_then(|timer| timer.at_zero) else {
            return;
        };
        if let Some(from) = from.filter(|_| at_zero.next) {
            self.goes_up(&from, AT_ZERO);
        }
        let Some(place) = at_zero.go else { return };
        self.note(Item::Playlist(place.playlist.clone()), AT_ZERO);
        self.note(Item::LivePlaylist(place.playlist.clone()), AT_ZERO);
        for cue in up_at_zero(self.shared, &place, at_zero.item.as_ref()).await {
            if goes_on(&cue) {
                self.goes_up(&place.playlist, AT_ZERO);
            }
            self.cue(&cue, Some(&place.playlist), AT_ZERO);
        }
    }

    /// The back walls, and the stream's theme, which goes up again whenever a person saves the
    /// settings and as the engine starts.
    fn outputs(&mut self) {
        for output in OutputName::ALL {
            if let Some(Wall::Media { media }) = self.settings.outputs.of(output).wall.clone() {
                self.note(Item::Media(media), "an output's back wall");
            }
        }
        self.theme(self.settings.stream_theme.clone(), "the stream's theme");
    }

    /// A playlist whose items go up by themselves, with everything they show.
    fn playlist(&mut self, id: &PlaylistId, place: &'static str) {
        self.note(Item::Playlist(id.clone()), place);
        self.note(Item::LivePlaylist(id.clone()), place);
        let items = self.shared.songs.playlist(id).map(|held| held.items);
        for cue in items.iter().flatten() {
            self.cue(cue, Some(id), place);
        }
    }

    fn cue(&mut self, cue: &Cue, from: Option<&PlaylistId>, place: &'static str) {
        let mut uses = Uses::default();
        self.shown(cue, from, &mut uses);
        self.uses(uses, place);
    }

    /// What `cue` shows, into `uses`, and the timer it starts.
    fn shown(&mut self, cue: &Cue, from: Option<&PlaylistId>, uses: &mut Uses) {
        uses.cue(cue);
        if matches!(cue, Cue::Song { theme: None, .. } | Cue::Timer { .. }) {
            self.note(Item::SongTheme, "what an item in use is shown in");
            uses.themes.extend(self.settings.song_theme.clone());
        }
        if let Cue::Timer { timer, .. } = cue {
            self.ahead
                .push((Ahead::Zero(timer.clone(), from.cloned()), AT_ZERO));
        }
    }

    /// What a macro's steps name, and what they set going.
    fn steps(&mut self, stored: &Macro) -> Uses {
        let mut uses = Uses::default();
        for command in stored.commands.commands() {
            uses.command(command);
            let Command::Live(command) = command;
            match command {
                LiveCmd::ShowCue(show) => {
                    let from = show.from.as_ref().map(|from| &from.playlist);
                    self.shown(&show.cue, from, &mut uses);
                    if let Some(from) = from {
                        self.note(Item::LivePlaylist(from.clone()), STEP);
                        if goes_on(&show.cue) {
                            self.goes_up(from, STEP);
                        }
                    }
                }
                LiveCmd::StartTimer(on) => {
                    self.ahead
                        .push((Ahead::Zero(on.timer.clone(), None), AT_ZERO));
                }
                LiveCmd::ShowLowerThird(_) => {
                    self.note(Item::LowerThirdTheme, STEP);
                    uses.themes.extend(self.settings.lower_third_theme.clone());
                }
                _ => {}
            }
        }
        uses
    }

    fn theme(&mut self, theme: Option<ThemeId>, place: &'static str) {
        let mut uses = Uses::default();
        uses.themes.extend(theme);
        self.uses(uses, place);
    }

    /// Everything `uses` names, with what those songs, macros, layouts, looks and themes use in turn.
    fn uses(&mut self, uses: Uses, place: &'static str) {
        let mut left = vec![(uses, place)];
        while let Some((mut uses, place)) = left.pop() {
            for id in std::mem::take(&mut uses.songs) {
                if let Some(song) = self.shared.songs.find(&id) {
                    uses.song(&song);
                }
                self.note(Item::Song(id), place);
            }
            for id in std::mem::take(&mut uses.macros) {
                let named = Item::Macro(id.clone());
                if self.items.contains_key(&named) {
                    continue;
                }
                self.note(named, RUN);
                if let Some(stored) = self.shared.macros.find(&id) {
                    left.push((self.steps(&stored), STEP));
                }
            }
            for id in std::mem::take(&mut uses.layouts) {
                if let Some(layout) = self.shared.layouts.find(&id) {
                    uses.items(&layout.items);
                }
                self.note(Item::Layout(id), place);
            }
            for id in std::mem::take(&mut uses.looks) {
                if let Some(look) = self.shared.looks.find(&id) {
                    uses.stage_layouts.extend(look.stage_layout);
                    uses.stage_layouts.extend(look.stage_two_layout);
                }
                self.note(Item::Look(id), place);
            }
            for id in std::mem::take(&mut uses.themes) {
                if let Some(theme) = self.shared.themes.find(&id) {
                    uses.theme(&theme);
                }
                self.note(Item::Theme(id), place);
            }
            let media = uses.media.into_iter().map(Item::Media);
            let timers = uses.timers.into_iter().map(Item::Timer);
            let bibles = uses.bibles.into_iter().map(Item::Bible);
            let playlists = uses.playlists.into_iter().map(Item::Playlist);
            let stages = uses.stage_layouts.into_iter().map(Item::StageLayout);
            let messages = uses.messages.into_iter().map(Item::Message);
            media
                .chain(timers)
                .chain(bibles)
                .chain(playlists)
                .chain(stages)
                .chain(messages)
                .for_each(|item| self.note(item, place));
        }
    }
}
