use std::path::{Path, PathBuf};
use std::time::Duration;

use ureq::http::{Method, Response};
use ureq::{Body, RequestBuilder};

use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};

use crate::bible::{BibleHits, BibleImport, BibleImported, BibleLookup, BibleSearch, BibleVerses};
use crate::layouts::{Layout, LayoutList};
use crate::library::{
    BibleId, BibleList, BibleSummary, Cue, Label, MediaId, MediaList, MediaSummary, Playlist,
    PlaylistId, PlaylistList, SlideList, SongId, SongList, TemplateId,
};
use crate::library::{LayoutId, LookId, MacroId, MessageId, StageLayoutId, TimerId};
use crate::macros::{Macro, MacroList};
use crate::messages::{Message, MessageList};
use crate::playlist_templates::{
    PlaylistTemplate, PlaylistTemplateList, TemplateSave, TemplateUse,
};
use crate::playlists::{PlaylistAdd, PlaylistFolder, PlaylistMove, PlaylistReplace, PlaylistTheme};
use crate::propresenter::ProImport;
use crate::screen_looks::{ScreenLook, ScreenLookList};
use crate::songs::{Song, digest_of};
use crate::songselect::SongImport;
use crate::stage::{StageQuery, StageView};
use crate::stage_layouts::{StageLayout, StageLayoutList};
use crate::timers::{Timer, TimerList};
use crate::{
    AiArm, ArmRequest, Command, EngineFile, Health, Me, MintedToken, NewToken, ProblemCode, State,
    TokenList, home, routes,
};

const FRAME_LIMIT_BYTES: u64 = 64 * 1024 * 1024;

/// A timer id is only letters, digits and dashes, so it needs no escaping in a query.
fn stage_path(route: &str, asked: &StageQuery) -> String {
    let timer = asked.timer.as_ref().map(|timer| format!("timer={timer}"));
    let screen = asked
        .screen
        .map(|screen| format!("screen={}", screen.as_str()));
    let query: Vec<String> = timer.into_iter().chain(screen).collect();
    if query.is_empty() {
        route.to_owned()
    } else {
        format!("{route}?{}", query.join("&"))
    }
}
fn frame_path(route: &str, settled: bool, width: Option<u32>) -> String {
    let width = width.map_or_else(String::new, |width| format!("&width={width}"));
    format!("{route}?settled={settled}{width}")
}

/// Long enough to send a large file and for the engine to check and convert it.
const IMPORT_WITHIN: Duration = Duration::from_secs(600);
/// The engine takes up to 30 seconds to finish a recording's file before it answers.
const RECORD_STOP_WITHIN: Duration = Duration::from_secs(45);

/// An agent for sending a whole file to import, which the engine may take longer than a
/// command's deadline to receive and parse.
fn importer() -> ureq::Agent {
    ureq::Agent::config_builder()
        .timeout_global(Some(IMPORT_WITHIN))
        .http_status_as_error(false)
        .proxy(None)
        .build()
        .into()
}

#[derive(Debug, thiserror::Error)]
pub enum ClientError {
    #[error(
        "no engine is running for {home}: {file} is missing; start the engine with --home {home}"
    )]
    NotRunning { home: PathBuf, file: PathBuf },
    #[error(
        "no engine is running for {home}: {file} was left by an engine that stopped; start the engine with --home {home}"
    )]
    Stale { home: PathBuf, file: PathBuf },
    #[error("couldn't read {path}: {source}")]
    Read {
        path: PathBuf,
        source: std::io::Error,
    },
    #[error("{path} isn't a valid engine file: {source}")]
    EngineFile {
        path: PathBuf,
        source: serde_json::Error,
    },
    #[error(
        "the engine refused the request with HTTP {status}{}: {detail}",
        code.map_or_default(|code| format!(" ({})", <&str>::from(code)))
    )]
    Refused {
        status: u16,
        code: Option<ProblemCode>,
        detail: String,
    },
    #[error(
        "the engine didn't answer in time, so the request may or may not have taken effect; before trying again, read what it would have changed, such as the live status, the playlist, or the sync or recording status"
    )]
    Unanswered,
    #[error(
        "the engine did what was asked, but its answer isn't one this version can read ({0}); don't send it again, read the live status, and update or restart whichever of LivePresenter and this program is older"
    )]
    Unreadable(serde_json::Error),
    #[error("couldn't reach the engine: {0}")]
    Transport(ureq::Error),
}

impl From<ureq::Error> for ClientError {
    fn from(error: ureq::Error) -> Self {
        match error {
            ureq::Error::Timeout(_) => Self::Unanswered,
            ureq::Error::Json(error) if !error.is_io() => Self::Unreadable(error),
            error => Self::Transport(error),
        }
    }
}

/// What `Client::call` sends: the method, and the body of one that takes a body.
#[derive(Debug)]
pub enum Request {
    Get,
    Delete,
    Post(Sent),
    Put(Sent),
    Patch(Sent),
}

#[derive(Debug)]
pub enum Sent {
    Nothing,
    Json(serde_json::Value),
    /// A file's bytes as `media`, given the longer deadline an import needs.
    File {
        media: String,
        file: std::fs::File,
    },
}

/// What an operation answered through `Client::call`.
#[derive(Debug)]
pub enum Answer {
    /// JSON, or `null` for an answer with no body.
    Json(serde_json::Value),
    Bytes {
        media: String,
        bytes: Vec<u8>,
    },
    /// Bytes written to the `save` the call was given.
    Saved {
        media: String,
        size: u64,
    },
}

#[derive(Debug)]
pub struct Client {
    base: String,
    authorization: String,
    agent: ureq::Agent,
    anyway: bool,
}

impl Client {
    /// Deletes stored items even while something names them, and stores songs with a video held still
    /// in a slide's box, both of which the engine otherwise refuses.
    #[must_use]
    pub fn anyway(self, anyway: bool) -> Self {
        Self { anyway, ..self }
    }

    pub fn uses(&self, kind: &str, id: &str) -> Result<crate::library::UsedBy, ClientError> {
        let path = routes::USES.replace("{shelf}", &path_segment(kind));
        self.get_json(&path.replace("{id}", &path_segment(id)))
    }

    pub fn from_home(home_dir: &Path, token: Option<&str>) -> Result<Self, ClientError> {
        let engine_path = home_dir.join(home::ENGINE_FILE);
        if !engine_path.is_file() {
            return Err(ClientError::NotRunning {
                home: home_dir.to_path_buf(),
                file: engine_path,
            });
        }
        if !engine_holds_lock(home_dir)? {
            return Err(ClientError::Stale {
                home: home_dir.to_path_buf(),
                file: engine_path,
            });
        }
        let engine_text = read(&engine_path)?;
        let engine: EngineFile =
            serde_json::from_str(&engine_text).map_err(|source| ClientError::EngineFile {
                path: engine_path,
                source,
            })?;
        match token {
            Some(token) => Ok(Self::new(engine.port, token)),
            None => Ok(Self::new(
                engine.port,
                read(&home_dir.join(home::TOKEN_FILE))?.trim(),
            )),
        }
    }

    #[must_use]
    pub fn new(port: u16, token: &str) -> Self {
        let agent = ureq::Agent::config_builder()
            .timeout_global(Some(Duration::from_secs(10)))
            .http_status_as_error(false)
            .proxy(None)
            .build()
            .into();
        Self {
            base: format!("http://127.0.0.1:{port}"),
            authorization: format!("Bearer {token}"),
            agent,
            anyway: false,
        }
    }

    /// Where the engine answers, such as `http://127.0.0.1:1025`, for a remote to be pointed at.
    #[must_use]
    pub fn base(&self) -> &str {
        &self.base
    }

    pub fn health(&self) -> Result<Health, ClientError> {
        Ok(accept(
            self.agent
                .get(format!("{}{}", self.base, routes::HEALTH))
                .call()?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn state(&self) -> Result<State, ClientError> {
        Ok(accept(
            self.authorized(self.agent.get(format!("{}{}", self.base, routes::LIVE)))
                .call()?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn send(&self, command: &Command) -> Result<State, ClientError> {
        Ok(accept(
            self.authorized(
                self.agent
                    .post(format!("{}{}", self.base, routes::COMMANDS)),
            )
            .send_json(command)?,
        )?
        .body_mut()
        .read_json()?)
    }

    /// The audience screen as it looks now or, with `settled`, only once it has finished moving
    /// to the slide that's live; while it still moves the engine answers `still_moving`.
    pub fn audience_frame(&self, settled: bool, wide: Option<u32>) -> Result<Vec<u8>, ClientError> {
        self.png(&frame_path(routes::AUDIENCE_FRAME, settled, wide))
    }

    /// The stream screen, as `audience_frame` reads the audience screen.
    pub fn stream_frame(&self, settled: bool, wide: Option<u32>) -> Result<Vec<u8>, ClientError> {
        self.png(&frame_path(routes::STREAM_FRAME, settled, wide))
    }

    /// The audience screen once it has finished moving to the live slide, and whether it did before
    /// the longest transition would have ended.
    pub fn audience_frame_settled(&self) -> Result<(Vec<u8>, bool), ClientError> {
        self.settled(routes::AUDIENCE_FRAME)
    }

    /// The stream screen, as `audience_frame_settled` reads the audience screen.
    pub fn stream_frame_settled(&self) -> Result<(Vec<u8>, bool), ClientError> {
        self.settled(routes::STREAM_FRAME)
    }

    /// Puts `pattern` on `screen` in place of what it draws, or takes it off with None.
    pub fn screen_pattern(
        &self,
        screen: crate::screens::ScreenName,
        pattern: Option<crate::screens::Pattern>,
    ) -> Result<State, ClientError> {
        let named = match screen {
            crate::screens::ScreenName::Audience => "audience",
            crate::screens::ScreenName::Stream => "stream",
            crate::screens::ScreenName::Stage => "stage",
        };
        let path = routes::SCREEN_PATTERN.replace("{screen}", named);
        match pattern {
            Some(pattern) => self.post_json(&path, &crate::screens::ShowPattern { pattern }),
            None => self.delete_json(&path),
        }
    }

    pub fn audio_status(&self) -> Result<crate::audio::AudioStatus, ClientError> {
        self.get_json(routes::AUDIO)
    }

    /// Plays sound items in turn, each dissolving into the next.
    pub fn audio_play(
        &self,
        play: &crate::audio::AudioPlay,
    ) -> Result<crate::audio::AudioStatus, ClientError> {
        self.post_json(routes::AUDIO_PLAY, play)
    }

    pub fn audio_stop(
        &self,
        stop: &crate::audio::AudioStop,
    ) -> Result<crate::audio::AudioStatus, ClientError> {
        self.post_json(routes::AUDIO_STOP, stop)
    }

    pub fn audio_pause(
        &self,
        pause: &crate::audio::AudioPause,
    ) -> Result<crate::audio::AudioStatus, ClientError> {
        self.post_json(routes::AUDIO_PAUSE, pause)
    }

    pub fn inputs(&self) -> Result<crate::inputs::VideoInputs, ClientError> {
        self.get_json(routes::INPUTS)
    }

    pub fn input_access(&self) -> Result<crate::inputs::CameraAccess, ClientError> {
        self.get_json(routes::INPUT_ACCESS)
    }

    /// Has macOS ask for the camera, and answers before anyone at the Mac has.
    pub fn input_ask(&self) -> Result<crate::inputs::CameraAccess, ClientError> {
        self.post_json(routes::INPUT_ACCESS, &serde_json::json!({}))
    }

    pub fn screen_displays(&self) -> Result<crate::displays::Displays, ClientError> {
        self.get_json(routes::SCREEN_DISPLAYS)
    }

    /// Puts a screen on a display, in a window, or nowhere, and keeps the choice.
    pub fn screen_display_choose(
        &self,
        choice: &crate::displays::DisplayChoice,
    ) -> Result<crate::displays::Displays, ClientError> {
        Ok(accept(
            self.authorized(
                self.agent
                    .put(format!("{}{}", self.base, routes::SCREEN_DISPLAYS)),
            )
            .send_json(choice)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn audio_outputs(&self) -> Result<crate::audio::AudioOutputs, ClientError> {
        self.get_json(routes::AUDIO_OUTPUT)
    }

    /// Chooses the output walk-in music and video sound play through, or the Mac's default for
    /// none.
    pub fn audio_output_choose(
        &self,
        choice: &crate::audio::AudioOutputChoice,
    ) -> Result<crate::audio::AudioOutputs, ClientError> {
        Ok(accept(
            self.authorized(
                self.agent
                    .put(format!("{}{}", self.base, routes::AUDIO_OUTPUT)),
            )
            .send_json(choice)?,
        )?
        .body_mut()
        .read_json()?)
    }

    /// Puts each output's name on it for a few seconds.
    pub fn screens_identify(&self) -> Result<crate::screens::Identified, ClientError> {
        self.post_json(routes::SCREENS_IDENTIFY, &serde_json::json!({}))
    }

    /// What a stage screen shows, with the asked timer on it rather than the first started one.
    pub fn stage(&self, asked: &StageQuery) -> Result<StageView, ClientError> {
        self.get_json(&stage_path(routes::STAGE, asked))
    }

    pub fn stage_frame(&self, asked: &StageQuery) -> Result<Vec<u8>, ClientError> {
        self.png(&stage_path(routes::STAGE_FRAME, asked))
    }

    pub fn stage_preview(
        &self,
        preview: &crate::stage::StagePreview,
    ) -> Result<Vec<u8>, ClientError> {
        Ok(accept(
            self.authorized(
                self.agent
                    .post(format!("{}{}", self.base, routes::STAGE_PREVIEW)),
            )
            .send_json(preview)?,
        )?
        .body_mut()
        .with_config()
        .limit(FRAME_LIMIT_BYTES)
        .read_to_vec()?)
    }

    fn settled(&self, route: &str) -> Result<(Vec<u8>, bool), ClientError> {
        const EVERY_MS: u16 = 200;
        for _ in 0..=crate::screens::TRANSITION_MAX_MS / EVERY_MS {
            match self.png(&frame_path(route, true, None)) {
                Err(ClientError::Refused {
                    code: Some(ProblemCode::StillMoving),
                    ..
                }) => std::thread::sleep(Duration::from_millis(EVERY_MS.into())),
                outcome => return Ok((outcome?, true)),
            }
        }
        Ok((self.png(route)?, false))
    }

    fn png(&self, path: &str) -> Result<Vec<u8>, ClientError> {
        Ok(accept(
            self.authorized(self.agent.get(format!("{}{path}", self.base)))
                .call()?,
        )?
        .body_mut()
        .with_config()
        .limit(FRAME_LIMIT_BYTES)
        .read_to_vec()?)
    }

    pub fn ai_arm(&self) -> Result<AiArm, ClientError> {
        self.get_json(routes::AI_ARM)
    }

    pub fn arm(&self, seconds: u32) -> Result<AiArm, ClientError> {
        self.post_json(routes::AI_ARM, &ArmRequest { seconds })
    }

    pub fn disarm(&self) -> Result<AiArm, ClientError> {
        self.delete_json(routes::AI_ARM)
    }

    pub fn decklink(&self) -> Result<crate::DeckLinkReport, ClientError> {
        self.get_json(routes::DECKLINK)
    }

    pub fn settings(&self) -> Result<crate::settings::Settings, ClientError> {
        self.get_json(routes::SETTINGS)
    }

    pub fn settings_set(
        &self,
        settings: &crate::settings::Settings,
    ) -> Result<crate::settings::Settings, ClientError> {
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{}", self.base, routes::SETTINGS)))
                .send_json(settings)?,
        )?
        .body_mut()
        .read_json()?)
    }

    /// Changes the settings `change` names and keeps the rest; null clears one.
    pub fn settings_change(
        &self,
        change: &serde_json::Map<String, serde_json::Value>,
    ) -> Result<crate::settings::Settings, ClientError> {
        self.patch_json(routes::SETTINGS, change)
    }

    pub fn remote(&self) -> Result<crate::remote::RemoteStatus, ClientError> {
        self.get_json(routes::REMOTE)
    }

    pub fn remote_on(
        &self,
        on: &crate::remote::RemoteOn,
    ) -> Result<crate::remote::RemoteStatus, ClientError> {
        self.post_json(routes::REMOTE, on)
    }

    pub fn remote_off(&self) -> Result<crate::remote::RemoteStatus, ClientError> {
        self.delete_json(routes::REMOTE)
    }

    pub fn remote_pair(
        &self,
        pair: &crate::remote::PairPhone,
    ) -> Result<crate::remote::PairingPin, ClientError> {
        self.post_json(routes::REMOTE_PAIR, pair)
    }

    pub fn remote_revoke(&self, id: &str) -> Result<crate::remote::RemoteStatus, ClientError> {
        self.delete_json(&routes::REMOTE_PHONE.replace("{id}", &path_segment(id)))
    }

    pub fn network(&self) -> Result<crate::network::NetworkStatus, ClientError> {
        self.get_json(routes::NETWORK)
    }

    pub fn network_on(
        &self,
        on: &crate::network::NetworkOn,
    ) -> Result<crate::network::NetworkStatus, ClientError> {
        self.post_json(routes::NETWORK, on)
    }

    pub fn network_off(&self) -> Result<crate::network::NetworkStatus, ClientError> {
        self.delete_json(routes::NETWORK)
    }

    pub fn singer(&self) -> Result<crate::singer::SingerStatus, ClientError> {
        self.get_json(routes::SINGER)
    }

    pub fn singer_heard(&self) -> Result<crate::singer::SingerHeard, ClientError> {
        self.get_json(routes::SINGER_HEARD)
    }

    pub fn singer_choose(
        &self,
        choice: &crate::singer::SingerChoice,
    ) -> Result<crate::singer::SingerStatus, ClientError> {
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{}", self.base, routes::SINGER)))
                .send_json(choice)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn singer_switch(
        &self,
        switch: &crate::singer::SingerSwitch,
    ) -> Result<crate::singer::SingerStatus, ClientError> {
        Ok(accept(
            self.authorized(
                self.agent
                    .put(format!("{}{}", self.base, routes::SINGER_SWITCH)),
            )
            .send_json(switch)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn midi(&self) -> Result<crate::midi::MidiStatus, ClientError> {
        self.get_json(routes::MIDI)
    }

    pub fn midi_set(
        &self,
        triggers: &crate::midi::MidiTriggers,
    ) -> Result<crate::midi::MidiStatus, ClientError> {
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{}", self.base, routes::MIDI)))
                .send_json(triggers)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn follow(&self) -> Result<crate::follow::FollowStatus, ClientError> {
        self.get_json(routes::FOLLOW)
    }

    pub fn follow_set(
        &self,
        set: &crate::follow::FollowSet,
    ) -> Result<crate::follow::FollowStatus, ClientError> {
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{}", self.base, routes::FOLLOW)))
                .send_json(set)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn follow_stop(&self) -> Result<crate::follow::FollowStatus, ClientError> {
        self.delete_json(routes::FOLLOW)
    }

    pub fn follow_take_over(&self) -> Result<crate::follow::FollowStatus, ClientError> {
        self.post_json(routes::FOLLOW_TAKE_OVER, &serde_json::json!({}))
    }

    pub fn follow_resume(&self) -> Result<crate::follow::FollowStatus, ClientError> {
        self.post_json(routes::FOLLOW_RESUME, &serde_json::json!({}))
    }

    pub fn backups(&self) -> Result<crate::backups::BackupList, ClientError> {
        self.get_json(routes::BACKUPS)
    }

    pub fn backup_take(&self) -> Result<crate::backups::Backup, ClientError> {
        Ok(accept(
            self.authorized(self.agent.post(format!("{}{}", self.base, routes::BACKUPS)))
                .send_json(serde_json::json!({}))?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn backup_restore(
        &self,
        restore: &crate::backups::BackupRestore,
    ) -> Result<crate::backups::BackupRestored, ClientError> {
        Ok(accept(
            self.authorized(
                self.agent
                    .post(format!("{}{}", self.base, routes::BACKUP_RESTORE)),
            )
            .send_json(restore)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn ndi(&self) -> Result<crate::NdiStatus, ClientError> {
        self.get_json(routes::NDI)
    }

    pub fn ndi_choose(&self, choice: &crate::NdiChoice) -> Result<crate::NdiStatus, ClientError> {
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{}", self.base, routes::NDI)))
                .send_json(choice)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn record(&self) -> Result<crate::record::RecordStatus, ClientError> {
        self.get_json(routes::RECORD)
    }

    pub fn record_start(
        &self,
        start: &crate::record::RecordStart,
    ) -> Result<crate::record::RecordStatus, ClientError> {
        self.post_json(routes::RECORD, start)
    }

    pub fn record_stop(&self) -> Result<crate::record::RecordStatus, ClientError> {
        self.delete_json(routes::RECORD)
    }

    pub fn record_folder_set(
        &self,
        choice: &crate::record::RecordFolder,
    ) -> Result<crate::record::RecordStatus, ClientError> {
        Ok(accept(
            self.authorized(
                self.agent
                    .put(format!("{}{}", self.base, routes::RECORD_FOLDER)),
            )
            .send_json(choice)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn stream(&self) -> Result<crate::stream::StreamStatus, ClientError> {
        self.get_json(routes::STREAM)
    }

    pub fn stream_set(
        &self,
        set: &crate::stream::StreamDestination,
    ) -> Result<crate::stream::StreamStatus, ClientError> {
        Ok(accept(
            self.authorized(
                self.agent
                    .put(format!("{}{}", self.base, routes::STREAM_DESTINATION)),
            )
            .send_json(set)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn stream_forget(&self) -> Result<crate::stream::StreamStatus, ClientError> {
        self.delete_json(routes::STREAM_DESTINATION)
    }

    pub fn stream_start(
        &self,
        start: &crate::stream::StreamStart,
    ) -> Result<crate::stream::StreamStatus, ClientError> {
        self.post_json(routes::STREAM, start)
    }

    pub fn stream_stop(&self) -> Result<crate::stream::StreamStatus, ClientError> {
        self.delete_json(routes::STREAM)
    }

    pub fn decklink_status(&self) -> Result<crate::DeckLinkStatus, ClientError> {
        self.get_json(routes::DECKLINK_AUDIENCE)
    }

    pub fn decklink_audience(
        &self,
        choice: &crate::DeckLinkAudienceChoice,
    ) -> Result<crate::DeckLinkStatus, ClientError> {
        self.post_json(routes::DECKLINK_AUDIENCE, choice)
    }

    pub fn decklink_audience_off(&self) -> Result<crate::DeckLinkStatus, ClientError> {
        self.delete_json(routes::DECKLINK_AUDIENCE)
    }

    pub fn decklink_overlay(
        &self,
        choice: &crate::DeckLinkOverlayChoice,
    ) -> Result<crate::DeckLinkStatus, ClientError> {
        self.post_json(routes::DECKLINK_OVERLAY, choice)
    }

    pub fn decklink_profile(
        &self,
        choice: &crate::DeckLinkProfileChoice,
    ) -> Result<crate::DeckLinkReport, ClientError> {
        self.post_json(routes::DECKLINK_PROFILE, choice)
    }

    pub fn decklink_overlay_off(&self) -> Result<crate::DeckLinkStatus, ClientError> {
        self.delete_json(routes::DECKLINK_OVERLAY)
    }

    pub fn sync_status(&self) -> Result<crate::sync::SyncStatus, ClientError> {
        self.get_json(routes::SYNC)
    }

    pub fn sync_create(
        &self,
        create: &crate::sync::SyncCreate,
    ) -> Result<crate::sync::SyncCreated, ClientError> {
        self.post_json(routes::SYNC_CREATE, create)
    }

    pub fn sync_join(
        &self,
        join: &crate::sync::SyncJoin,
    ) -> Result<crate::sync::SyncStatus, ClientError> {
        self.post_json(routes::SYNC_JOIN, join)
    }

    pub fn sync_now(&self) -> Result<crate::sync::SyncPass, ClientError> {
        self.post_json(routes::SYNC_NOW, &serde_json::json!({}))
    }

    pub fn sync_code(&self) -> Result<crate::sync::SyncCode, ClientError> {
        self.get_json(routes::SYNC_CODE)
    }

    pub fn sync_leave(&self) -> Result<crate::sync::SyncStatus, ClientError> {
        self.delete_json(routes::SYNC)
    }

    pub fn planning_center_status(
        &self,
    ) -> Result<crate::planning_center::PlanningCenterStatus, ClientError> {
        self.get_json(routes::PLANNING_CENTER)
    }

    pub fn planning_center_connect(
        &self,
        connect: &crate::planning_center::PlanningCenterConnect,
    ) -> Result<crate::planning_center::PlanningCenterStatus, ClientError> {
        self.post_json(routes::PLANNING_CENTER_CONNECT, connect)
    }

    pub fn planning_center_live(
        &self,
        live: &crate::planning_center::PlanningCenterLive,
    ) -> Result<crate::planning_center::PlanningCenterStatus, ClientError> {
        self.post_json(routes::PLANNING_CENTER_LIVE, live)
    }

    pub fn planning_center_disconnect(
        &self,
    ) -> Result<crate::planning_center::PlanningCenterStatus, ClientError> {
        self.delete_json(routes::PLANNING_CENTER)
    }
    pub fn planning_center_plans(
        &self,
    ) -> Result<crate::planning_center::PlanningCenterPlans, ClientError> {
        self.get_json(routes::PLANNING_CENTER_PLANS)
    }
    pub fn planning_center_import(
        &self,
        import: &crate::planning_center::PlanningCenterImport,
    ) -> Result<crate::planning_center::PlanningCenterImported, ClientError> {
        self.post_json(routes::PLANNING_CENTER_IMPORT, import)
    }

    pub fn planning_center_fill(
        &self,
        fill: &crate::planning_center::PlanningCenterFill,
    ) -> Result<crate::planning_center::PlanningCenterFilled, ClientError> {
        self.post_json(routes::PLANNING_CENTER_FILL, fill)
    }

    pub fn planning_center_links(
        &self,
    ) -> Result<crate::planning_center::PlanningCenterLinks, ClientError> {
        self.get_json(routes::PLANNING_CENTER_LINKS)
    }

    pub fn planning_center_sync(
        &self,
    ) -> Result<crate::planning_center::PlanningCenterLinks, ClientError> {
        self.post_json(routes::PLANNING_CENTER_SYNC, &serde_json::json!({}))
    }

    pub fn fonts(&self) -> Result<crate::FontList, ClientError> {
        self.get_json(routes::FONTS)
    }

    pub fn themes(&self) -> Result<crate::ThemeList, ClientError> {
        self.get_json(routes::THEMES)
    }

    pub fn theme(&self, id: &crate::ThemeId) -> Result<crate::Theme, ClientError> {
        self.get_json(&routes::THEME.replace("{id}", id.as_str()))
    }

    pub fn theme_import(&self, theme: &crate::Theme) -> Result<crate::Theme, ClientError> {
        self.post_json(routes::THEMES, theme)
    }

    pub fn theme_update(&self, theme: &crate::Theme) -> Result<crate::Theme, ClientError> {
        let path = routes::THEME.replace("{id}", theme.id.as_str());
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{path}", self.base)))
                .send_json(theme)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn theme_delete(&self, id: &crate::ThemeId) -> Result<crate::Theme, ClientError> {
        self.delete_json(&routes::THEME.replace("{id}", id.as_str()))
    }

    pub fn songs(&self) -> Result<SongList, ClientError> {
        self.get_json(routes::SONGS)
    }

    pub fn song(&self, id: &SongId) -> Result<Song, ClientError> {
        self.get_json(&routes::SONG.replace("{id}", &id.to_string()))
    }

    pub fn song_find(
        &self,
        find: &crate::song_find::SongFind,
    ) -> Result<crate::song_find::SongHits, ClientError> {
        self.post_json(routes::SONG_FIND, find)
    }

    pub fn song_duplicates(&self) -> Result<crate::duplicates::SongDuplicates, ClientError> {
        self.get_json(routes::SONG_DUPLICATES)
    }

    pub fn song_merge(
        &self,
        merge: &crate::duplicates::SongMerge,
    ) -> Result<crate::duplicates::SongMerged, ClientError> {
        self.post_json(routes::SONG_MERGE, merge)
    }

    pub fn song_merge_undo(
        &self,
        undo: &crate::duplicates::MergeUndo,
    ) -> Result<crate::duplicates::MergeUndone, ClientError> {
        self.post_json(routes::SONG_MERGE_UNDO, undo)
    }

    pub fn song_add(&self, song: &Song) -> Result<Song, ClientError> {
        self.post_json(&format!("{}{}", routes::SONGS, self.asked()), song)
    }

    pub fn song_import(&self, import: &SongImport) -> Result<Song, ClientError> {
        self.post_json(routes::SONGSELECT_IMPORT, import)
    }

    pub fn song_import_pro(&self, about: &ProImport, file: &[u8]) -> Result<Song, ClientError> {
        let mut request = self.authorized(self.agent.post(format!(
            "{}{}",
            self.base,
            routes::PROPRESENTER_IMPORT
        )));
        if let Some(id) = &about.id {
            request = request.query("id", id.to_string());
        }
        if let Some(title) = &about.title {
            request = request.query("title", title);
        }
        Ok(accept(
            request
                .content_type("application/octet-stream")
                .send(file)?,
        )?
        .body_mut()
        .read_json()?)
    }

    /// Replaces the song, refused when `was` is given and the library no longer holds that.
    pub fn song_update(&self, song: &Song, was: Option<&Song>) -> Result<Song, ClientError> {
        let mut request = self.authorized(self.agent.put(format!(
            "{}{}",
            self.base,
            routes::SONG.replace("{id}", &song.id.to_string())
        )));
        if self.anyway {
            request = request.query("anyway", "true");
        }
        if let Some(was) = was {
            request = request.query("was", digest_of(was).map_err(ureq::Error::Json)?);
        }
        Ok(accept(request.send_json(song)?)?.body_mut().read_json()?)
    }

    pub fn song_delete(&self, id: &SongId) -> Result<Song, ClientError> {
        self.delete_json(&routes::SONG.replace("{id}", &id.to_string()))
    }

    pub fn usage(&self) -> Result<crate::usage::UsageList, ClientError> {
        self.get_json(routes::USAGE)
    }

    pub fn messages(&self) -> Result<MessageList, ClientError> {
        self.get_json(routes::MESSAGES)
    }

    pub fn message_add(&self, message: &Message) -> Result<Message, ClientError> {
        self.post_json(routes::MESSAGES, message)
    }

    pub fn message_update(&self, message: &Message) -> Result<Message, ClientError> {
        let path = routes::MESSAGE.replace("{id}", &message.id.to_string());
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{path}", self.base)))
                .send_json(message)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn message_delete(&self, id: &MessageId) -> Result<Message, ClientError> {
        self.delete_json(&routes::MESSAGE.replace("{id}", &id.to_string()))
    }

    pub fn timers(&self) -> Result<TimerList, ClientError> {
        self.get_json(routes::TIMERS)
    }

    pub fn timer_add(&self, timer: &Timer) -> Result<Timer, ClientError> {
        self.post_json(routes::TIMERS, timer)
    }

    pub fn timer_update(&self, timer: &Timer) -> Result<Timer, ClientError> {
        let path = routes::TIMER.replace("{id}", &timer.id.to_string());
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{path}", self.base)))
                .send_json(timer)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn timer_delete(&self, id: &TimerId) -> Result<Timer, ClientError> {
        self.delete_json(&routes::TIMER.replace("{id}", &id.to_string()))
    }

    pub fn macros(&self) -> Result<MacroList, ClientError> {
        self.get_json(routes::MACROS)
    }

    pub fn macro_add(&self, stored: &Macro) -> Result<Macro, ClientError> {
        self.post_json(routes::MACROS, stored)
    }

    pub fn macro_update(&self, stored: &Macro) -> Result<Macro, ClientError> {
        let path = routes::MACRO.replace("{id}", &stored.id.to_string());
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{path}", self.base)))
                .send_json(stored)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn macro_delete(&self, id: &MacroId) -> Result<Macro, ClientError> {
        self.delete_json(&routes::MACRO.replace("{id}", &id.to_string()))
    }

    pub fn layouts(&self) -> Result<LayoutList, ClientError> {
        self.get_json(routes::LAYOUTS)
    }

    pub fn layout(&self, id: &LayoutId) -> Result<Layout, ClientError> {
        self.get_json(&routes::LAYOUT.replace("{id}", &id.to_string()))
    }

    pub fn layout_add(&self, layout: &Layout) -> Result<Layout, ClientError> {
        self.post_json(routes::LAYOUTS, layout)
    }

    pub fn layout_preview(
        &self,
        preview: &crate::layouts::LayoutPreview,
    ) -> Result<Vec<u8>, ClientError> {
        Ok(accept(
            self.authorized(
                self.agent
                    .post(format!("{}{}", self.base, routes::LAYOUT_PREVIEW)),
            )
            .send_json(preview)?,
        )?
        .body_mut()
        .with_config()
        .limit(FRAME_LIMIT_BYTES)
        .read_to_vec()?)
    }

    pub fn layout_update(&self, layout: &Layout) -> Result<Layout, ClientError> {
        let path = routes::LAYOUT.replace("{id}", &layout.id.to_string());
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{path}", self.base)))
                .send_json(layout)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn layout_delete(&self, id: &LayoutId) -> Result<Layout, ClientError> {
        self.delete_json(&routes::LAYOUT.replace("{id}", &id.to_string()))
    }

    pub fn stage_layouts(&self) -> Result<StageLayoutList, ClientError> {
        self.get_json(routes::STAGE_LAYOUTS)
    }

    pub fn stage_layout(&self, id: &StageLayoutId) -> Result<StageLayout, ClientError> {
        self.get_json(&routes::STAGE_LAYOUT.replace("{id}", &id.to_string()))
    }

    pub fn stage_layout_add(&self, layout: &StageLayout) -> Result<StageLayout, ClientError> {
        self.post_json(routes::STAGE_LAYOUTS, layout)
    }

    pub fn stage_layout_update(&self, layout: &StageLayout) -> Result<StageLayout, ClientError> {
        let path = routes::STAGE_LAYOUT.replace("{id}", &layout.id.to_string());
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{path}", self.base)))
                .send_json(layout)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn stage_layout_delete(&self, id: &StageLayoutId) -> Result<StageLayout, ClientError> {
        self.delete_json(&routes::STAGE_LAYOUT.replace("{id}", &id.to_string()))
    }

    pub fn looks(&self) -> Result<ScreenLookList, ClientError> {
        self.get_json(routes::LOOKS)
    }

    pub fn look(&self, id: &LookId) -> Result<ScreenLook, ClientError> {
        self.get_json(&routes::LOOK.replace("{id}", &id.to_string()))
    }

    pub fn look_add(&self, look: &ScreenLook) -> Result<ScreenLook, ClientError> {
        self.post_json(routes::LOOKS, look)
    }

    pub fn look_update(&self, look: &ScreenLook) -> Result<ScreenLook, ClientError> {
        let path = routes::LOOK.replace("{id}", &look.id.to_string());
        Ok(accept(
            self.authorized(self.agent.put(format!("{}{path}", self.base)))
                .send_json(look)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn look_delete(&self, id: &LookId) -> Result<ScreenLook, ClientError> {
        self.delete_json(&routes::LOOK.replace("{id}", &id.to_string()))
    }

    pub fn playlists(&self) -> Result<PlaylistList, ClientError> {
        self.get_json(routes::PLAYLISTS)
    }

    pub fn playlist(&self, id: &PlaylistId) -> Result<Playlist, ClientError> {
        self.get_json(&routes::PLAYLIST.replace("{id}", &id.to_string()))
    }

    pub fn playlist_create(&self, playlist: &Playlist) -> Result<Playlist, ClientError> {
        self.post_json(routes::PLAYLISTS, playlist)
    }

    pub fn playlist_delete(&self, id: &PlaylistId) -> Result<Playlist, ClientError> {
        self.delete_json(&routes::PLAYLIST.replace("{id}", &id.to_string()))
    }

    pub fn playlist_add(
        &self,
        id: &PlaylistId,
        add: &PlaylistAdd,
    ) -> Result<Playlist, ClientError> {
        self.post_json(
            &routes::PLAYLIST_ITEMS.replace("{id}", &id.to_string()),
            add,
        )
    }

    pub fn playlist_theme(
        &self,
        id: &PlaylistId,
        theme: &PlaylistTheme,
    ) -> Result<Playlist, ClientError> {
        self.post_json(
            &routes::PLAYLIST_THEME.replace("{id}", &id.to_string()),
            theme,
        )
    }

    pub fn playlist_replace(
        &self,
        id: &PlaylistId,
        at: u32,
        change: &PlaylistReplace,
    ) -> Result<Playlist, ClientError> {
        let request = self.agent.put(self.playlist_item(id, at));
        Ok(accept(self.authorized(request).send_json(change)?)?
            .body_mut()
            .read_json()?)
    }

    /// Takes out the item at `at`, refused when `was` is given and isn't what that place holds.
    pub fn playlist_remove(
        &self,
        id: &PlaylistId,
        at: u32,
        was: Option<&Cue>,
    ) -> Result<Playlist, ClientError> {
        let mut request = self.authorized(self.agent.delete(self.playlist_item(id, at)));
        if let Some(was) = was {
            request = request.query(
                "was",
                serde_json::to_string(was).map_err(ureq::Error::Json)?,
            );
        }
        Ok(accept(request.call()?)?.body_mut().read_json()?)
    }

    fn playlist_item(&self, id: &PlaylistId, at: u32) -> String {
        let path = routes::PLAYLIST_ITEM
            .replace("{id}", &id.to_string())
            .replace("{at}", &at.to_string());
        format!("{}{path}", self.base)
    }

    pub fn playlist_move(
        &self,
        id: &PlaylistId,
        step: &PlaylistMove,
    ) -> Result<Playlist, ClientError> {
        self.post_json(
            &routes::PLAYLIST_MOVE.replace("{id}", &id.to_string()),
            step,
        )
    }

    pub fn playlist_folder(
        &self,
        id: &PlaylistId,
        folder: &PlaylistFolder,
    ) -> Result<Playlist, ClientError> {
        self.post_json(
            &routes::PLAYLIST_FOLDER.replace("{id}", &id.to_string()),
            folder,
        )
    }

    pub fn playlist_rename(
        &self,
        id: &PlaylistId,
        name: &crate::playlists::PlaylistName,
    ) -> Result<Playlist, ClientError> {
        self.post_json(
            &routes::PLAYLIST_NAME.replace("{id}", &id.to_string()),
            name,
        )
    }

    pub fn playlist_templates(&self) -> Result<PlaylistTemplateList, ClientError> {
        self.get_json(routes::PLAYLIST_TEMPLATES)
    }

    pub fn playlist_template(&self, id: &TemplateId) -> Result<PlaylistTemplate, ClientError> {
        self.get_json(&routes::PLAYLIST_TEMPLATE.replace("{id}", &id.to_string()))
    }

    pub fn playlist_template_create(
        &self,
        template: &PlaylistTemplate,
    ) -> Result<PlaylistTemplate, ClientError> {
        self.post_json(routes::PLAYLIST_TEMPLATES, template)
    }

    pub fn playlist_template_delete(
        &self,
        id: &TemplateId,
    ) -> Result<PlaylistTemplate, ClientError> {
        self.delete_json(&routes::PLAYLIST_TEMPLATE.replace("{id}", &id.to_string()))
    }

    pub fn playlist_template_save(
        &self,
        playlist: &PlaylistId,
        save: &TemplateSave,
    ) -> Result<PlaylistTemplate, ClientError> {
        self.post_json(
            &routes::PLAYLIST_TEMPLATE_SAVE.replace("{id}", &playlist.to_string()),
            save,
        )
    }

    pub fn playlist_template_use(
        &self,
        template: &TemplateId,
        used: &TemplateUse,
    ) -> Result<Playlist, ClientError> {
        self.post_json(
            &routes::PLAYLIST_TEMPLATE_USE.replace("{id}", &template.to_string()),
            used,
        )
    }

    pub fn bibles(&self) -> Result<BibleList, ClientError> {
        self.get_json(routes::BIBLES)
    }

    pub fn bible_lookup(
        &self,
        id: &BibleId,
        lookup: &BibleLookup,
    ) -> Result<BibleVerses, ClientError> {
        self.post_json(
            &routes::BIBLE_LOOKUP.replace("{id}", &id.to_string()),
            lookup,
        )
    }

    pub fn bible_search(
        &self,
        id: &BibleId,
        search: &BibleSearch,
    ) -> Result<BibleHits, ClientError> {
        self.post_json(
            &routes::BIBLE_SEARCH.replace("{id}", &id.to_string()),
            search,
        )
    }

    pub fn bible_delete(&self, id: &BibleId) -> Result<BibleSummary, ClientError> {
        self.delete_json(&routes::BIBLE.replace("{id}", &id.to_string()))
    }

    pub fn bible_import(
        &self,
        about: &BibleImport,
        file: &[u8],
    ) -> Result<BibleImported, ClientError> {
        Ok(accept(
            self.authorized(importer().post(format!("{}{}", self.base, routes::BIBLES)))
                .query("id", about.id.to_string())
                .query("name", about.name.as_str())
                .query("license", about.license.as_str())
                .content_type("application/octet-stream")
                .send(file)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn media(&self) -> Result<MediaList, ClientError> {
        self.get_json(routes::MEDIA)
    }

    /// Sends `file` to the media library as `id`. It may take minutes for a large video, so this
    /// waits longer than other requests.
    pub fn media_import(
        &self,
        id: &MediaId,
        name: &Label,
        file: std::fs::File,
    ) -> Result<MediaSummary, ClientError> {
        self.media_send(id, name, file)
    }

    /// Sends the pictures a folder holds, as [`crate::picture_folder::pictures`] lists them, as
    /// one presentation of a page per picture.
    pub fn media_import_pictures(
        &self,
        id: &MediaId,
        name: &Label,
        pictures: Vec<PathBuf>,
    ) -> Result<MediaSummary, ClientError> {
        self.media_send(
            id,
            name,
            ureq::SendBody::from_owned_reader(crate::picture_folder::pack(pictures)),
        )
    }

    fn media_send(
        &self,
        id: &MediaId,
        name: &Label,
        file: impl ureq::AsSendBody,
    ) -> Result<MediaSummary, ClientError> {
        let url = format!(
            "{}{}",
            self.base,
            routes::MEDIA_ITEM.replace("{id}", &id.to_string())
        );
        Ok(accept(
            self.authorized(importer().post(url))
                .query("name", String::from(name.clone()))
                .header("Content-Type", "application/octet-stream")
                .send(file)?,
        )?
        .body_mut()
        .read_json()?)
    }

    /// A picture's or presentation's first page, fitted inside 640 by 360, as a PNG.
    pub fn media_thumbnail(&self, id: &MediaId) -> Result<Vec<u8>, ClientError> {
        self.png(&routes::MEDIA_THUMBNAIL.replace("{id}", &id.to_string()))
    }

    pub fn media_delete(&self, id: &MediaId) -> Result<MediaSummary, ClientError> {
        self.delete_json(&routes::MEDIA_ITEM.replace("{id}", &id.to_string()))
    }

    pub fn media_volume(
        &self,
        id: &MediaId,
        volume: &crate::library::MediaVolume,
    ) -> Result<MediaSummary, ClientError> {
        self.post_json(
            &routes::MEDIA_VOLUME.replace("{id}", &id.to_string()),
            volume,
        )
    }

    pub fn media_folder(
        &self,
        id: &MediaId,
        folder: &crate::library::MediaFolder,
    ) -> Result<MediaSummary, ClientError> {
        self.post_json(
            &routes::MEDIA_FOLDER.replace("{id}", &id.to_string()),
            folder,
        )
    }

    pub fn media_rename(
        &self,
        id: &MediaId,
        name: &crate::library::MediaName,
    ) -> Result<MediaSummary, ClientError> {
        self.post_json(&routes::MEDIA_NAME.replace("{id}", &id.to_string()), name)
    }

    pub fn media_swap(
        &self,
        id: &MediaId,
        swap: &crate::library::MediaSwap,
    ) -> Result<MediaSummary, ClientError> {
        self.post_json(&routes::MEDIA_SWAP.replace("{id}", &id.to_string()), swap)
    }

    pub fn media_settings(
        &self,
        id: &MediaId,
        settings: &crate::library::MediaSettings,
    ) -> Result<MediaSummary, ClientError> {
        self.post_json(
            &routes::MEDIA_SETTINGS.replace("{id}", &id.to_string()),
            settings,
        )
    }

    /// Changes the settings `change` names and keeps the rest; null clears one.
    pub fn media_settings_change(
        &self,
        id: &MediaId,
        change: &serde_json::Map<String, serde_json::Value>,
    ) -> Result<MediaSummary, ClientError> {
        self.patch_json(
            &routes::MEDIA_SETTINGS.replace("{id}", &id.to_string()),
            change,
        )
    }

    pub fn missing_media(&self) -> Result<crate::library::MissingMediaList, ClientError> {
        self.get_json(routes::MISSING_MEDIA)
    }

    pub fn media_relink(
        &self,
        relink: &crate::library::MediaRelink,
    ) -> Result<crate::library::MediaRelinked, ClientError> {
        self.post_json(routes::MEDIA_RELINK, relink)
    }

    /// Writes the playlist's bundle into `out` as the engine sends it, answering with its size
    /// and what the playlist uses that it doesn't carry.
    ///
    /// # Errors
    /// The engine refused, or the bundle stopped before its end or couldn't be written.
    pub fn playlist_export(
        &self,
        id: &PlaylistId,
        out: &mut impl std::io::Write,
    ) -> Result<(u64, Vec<crate::bundles::LeftOut>), ClientError> {
        let url = format!(
            "{}{}",
            self.base,
            routes::PLAYLIST_BUNDLE.replace("{id}", &id.to_string())
        );
        let mut response = accept(self.authorized(importer().get(url)).call()?)?;
        let left_out = response.headers().get(crate::bundles::LEFT_OUT_HEADER);
        let left_out = left_out
            .and_then(|list| serde_json::from_slice(list.as_bytes()).ok())
            .unwrap_or_default();
        let mut body = response
            .body_mut()
            .with_config()
            .limit(crate::bundles::BUNDLE_MAX_BYTES)
            .reader();
        let bytes = std::io::copy(&mut body, out).map_err(ureq::Error::Io)?;
        Ok((bytes, left_out))
    }

    /// Sends a bundle file to import; waits longer than other requests.
    ///
    /// # Errors
    /// The engine refused the bundle, or it couldn't be sent.
    pub fn playlist_import(
        &self,
        file: std::fs::File,
    ) -> Result<crate::bundles::BundleImported, ClientError> {
        Ok(accept(
            self.authorized(importer().post(format!("{}{}", self.base, routes::BUNDLES)))
                .header("Content-Type", "application/zip")
                .send(file)?,
        )?
        .body_mut()
        .read_json()?)
    }

    pub fn slides(&self, cue: &Cue) -> Result<SlideList, ClientError> {
        self.post_json(routes::SLIDES, cue)
    }

    pub fn me(&self) -> Result<Me, ClientError> {
        self.get_json(routes::ME)
    }

    pub fn tokens(&self) -> Result<TokenList, ClientError> {
        self.get_json(routes::TOKENS)
    }

    pub fn mint(&self, new: &NewToken) -> Result<MintedToken, ClientError> {
        self.post_json(routes::TOKENS, new)
    }

    pub fn revoke(&self, id: &str) -> Result<TokenList, ClientError> {
        self.delete_json(&routes::TOKEN.replace("{id}", &path_segment(id)))
    }

    /// Sends any operation in the API document by its path, query and body, and reads whatever
    /// it answers: JSON, or another media type's bytes such as a PNG. Bytes of a type other
    /// than a PNG go to `save` when one is given, since a bundle may be gigabytes.
    ///
    /// # Errors
    /// The engine refused, or couldn't be reached, or its answer couldn't be read or saved.
    pub fn call(
        &self,
        path_and_query: &str,
        request: Request,
        save: Option<&mut dyn std::io::Write>,
    ) -> Result<Answer, ClientError> {
        let url = format!("{}{path_and_query}", self.base);
        let long = save.is_some()
            || matches!(
                request,
                Request::Post(Sent::File { .. })
                    | Request::Put(Sent::File { .. })
                    | Request::Patch(Sent::File { .. })
            );
        let agent = if long { importer() } else { self.agent.clone() };
        let response = match request {
            Request::Get => self.authorized(agent.get(url)).call()?,
            Request::Delete => self.authorized(agent.delete(url)).call()?,
            Request::Post(sent) => self.sent(agent.post(url), sent)?,
            Request::Put(sent) => self.sent(agent.put(url), sent)?,
            Request::Patch(sent) => self.sent(agent.patch(url), sent)?,
        };
        let mut response = accept(response)?;
        let media = response
            .headers()
            .get("content-type")
            .and_then(|value| value.to_str().ok())
            .unwrap_or_default()
            .to_owned();
        if media.starts_with("application/json") {
            return Ok(Answer::Json(response.body_mut().read_json()?));
        }
        if media.starts_with("image/png") {
            let bytes = response
                .body_mut()
                .with_config()
                .limit(FRAME_LIMIT_BYTES)
                .read_to_vec()?;
            return Ok(Answer::Bytes { media, bytes });
        }
        if let Some(out) = save {
            let mut body = response
                .body_mut()
                .with_config()
                .limit(crate::bundles::BUNDLE_MAX_BYTES)
                .reader();
            let size = std::io::copy(&mut body, out)
                .map_err(|error| ClientError::from(ureq::Error::Io(error)))?;
            return Ok(Answer::Saved { media, size });
        }
        let bytes = response
            .body_mut()
            .with_config()
            .limit(FRAME_LIMIT_BYTES)
            .read_to_vec()?;
        if bytes.is_empty() {
            Ok(Answer::Json(serde_json::Value::Null))
        } else {
            Ok(Answer::Bytes { media, bytes })
        }
    }

    fn sent(
        &self,
        request: RequestBuilder<ureq::typestate::WithBody>,
        sent: Sent,
    ) -> Result<Response<Body>, ureq::Error> {
        match sent {
            Sent::Nothing => self.authorized(request).send_empty(),
            Sent::Json(value) => self.authorized(request).send_json(&value),
            Sent::File { media, file } => self
                .authorized(request)
                .header("Content-Type", &media)
                .send(file),
        }
    }

    fn get_json<T: DeserializeOwned>(&self, path: &str) -> Result<T, ClientError> {
        Ok(accept(
            self.authorized(self.agent.get(format!("{}{path}", self.base)))
                .call()?,
        )?
        .body_mut()
        .read_json()?)
    }

    fn post_json<T: DeserializeOwned>(
        &self,
        path: &str,
        body: &impl Serialize,
    ) -> Result<T, ClientError> {
        Ok(accept(
            self.authorized(self.agent.post(format!("{}{path}", self.base)))
                .send_json(body)?,
        )?
        .body_mut()
        .read_json()?)
    }

    fn patch_json<T: DeserializeOwned>(
        &self,
        path: &str,
        body: &impl Serialize,
    ) -> Result<T, ClientError> {
        Ok(accept(
            self.authorized(self.agent.patch(format!("{}{path}", self.base)))
                .send_json(body)?,
        )?
        .body_mut()
        .read_json()?)
    }

    /// The query that carries `anyway`.
    fn asked(&self) -> &'static str {
        if self.anyway { "?anyway=true" } else { "" }
    }

    fn delete_json<T: DeserializeOwned>(&self, path: &str) -> Result<T, ClientError> {
        let anyway = self.asked();
        Ok(accept(
            self.authorized(self.agent.delete(format!("{}{path}{anyway}", self.base)))
                .call()?,
        )?
        .body_mut()
        .read_json()?)
    }

    fn authorized<B>(&self, request: RequestBuilder<B>) -> RequestBuilder<B> {
        let path = request.uri_ref().map(ureq::http::Uri::path);
        let within = match request.method_ref() {
            Some(&Method::POST) if path == Some(routes::SYNC_NOW) => Some(IMPORT_WITHIN),
            Some(&Method::DELETE) if path == Some(routes::RECORD) => Some(RECORD_STOP_WITHIN),
            _ => None,
        };
        let request = match within {
            Some(within) => request.config().timeout_global(Some(within)).build(),
            None => request,
        };
        request.header("Authorization", &self.authorization)
    }
}

fn accept(mut response: Response<Body>) -> Result<Response<Body>, ClientError> {
    if response.status().is_success() {
        return Ok(response);
    }
    let status = response.status().as_u16();
    let problem = response
        .body_mut()
        .read_json::<serde_json::Value>()
        .unwrap_or_default();
    let code = problem
        .get("code")
        .and_then(|code| ProblemCode::deserialize(code).ok());
    let detail = problem
        .get("detail")
        .and_then(serde_json::Value::as_str)
        .unwrap_or("no problem details")
        .to_owned();
    Err(ClientError::Refused {
        status,
        code,
        detail,
    })
}

fn engine_holds_lock(home_dir: &Path) -> Result<bool, ClientError> {
    let path = home_dir.join(home::LOCK_FILE);
    let file = match std::fs::File::open(&path) {
        Ok(file) => file,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => return Ok(false),
        Err(source) => return Err(ClientError::Read { path, source }),
    };
    match file.try_lock_shared() {
        Ok(()) => Ok(false),
        Err(std::fs::TryLockError::WouldBlock) => Ok(true),
        Err(std::fs::TryLockError::Error(source)) => Err(ClientError::Read { path, source }),
    }
}

fn read(path: &Path) -> Result<String, ClientError> {
    std::fs::read_to_string(path).map_err(|source| ClientError::Read {
        path: path.to_path_buf(),
        source,
    })
}

/// `id` as one segment of a path or a query value, every byte but a letter, digit, `_` or `-`
/// escaped.
#[must_use]
pub fn path_segment(id: &str) -> String {
    id.bytes()
        .map(|b| {
            if b.is_ascii_alphanumeric() || b == b'_' || b == b'-' {
                char::from(b).to_string()
            } else {
                format!("%{b:02X}")
            }
        })
        .collect()
}
