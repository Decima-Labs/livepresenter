use std::sync::Arc;
use std::sync::atomic::{AtomicBool, AtomicU8, AtomicU64, Ordering};

use std::time::{Duration, Instant};

use anyhow::Result;
use livepresenter_api::NdiFeed;
use livepresenter_api::ProblemCode;
use livepresenter_api::SlideText;
use livepresenter_api::displays::{
    Canvas, Display, DisplayChoice, DisplayScreen, Displays, Placement,
};
use livepresenter_api::layouts::{Content, Items};
use livepresenter_api::library::{
    MacroId, MediaId, PlaylistPlace, Scaling, Slide, StageLayoutId, TimerId,
};
use livepresenter_api::lower_thirds::ShowLowerThird;
use livepresenter_api::macros::MacroStopped;
use livepresenter_api::messages::ShownMessage;
use livepresenter_api::props::{PROPS_MAX, ShownProp};
use livepresenter_api::screen_looks::ScreenLook;
use livepresenter_api::screens::{
    Layers, Look, MovingScreen, NoteText, OutputFit, OutputName, Pattern, Patterns, ScreenName,
    SetLook, SetTransition, StageShows, Transition, Transitions, WordsCleared,
};
use livepresenter_api::stage::{PerStage, StageScreen, StageView};
use livepresenter_api::theme::Theme;
use livepresenter_api::timers::Timer;
use livepresenter_api::{
    AllLayers, Back, Clear, ClearLayers, Live, LiveCmd, Next, Playback, ShowCue, State,
};
use tokio::sync::mpsc::UnboundedSender;
use tokio::sync::oneshot;
use winit::application::ApplicationHandler;
use winit::event::{ElementState, KeyEvent, WindowEvent};
use winit::event_loop::{ActiveEventLoop, ControlFlow};
use winit::keyboard::{Key, NamedKey};
use winit::window::{Window, WindowId};

use crate::decklink::{Feed, Frame, Role};
use crate::displays::{Kept, Listed, Plan};
use crate::ndi::Ndi;
use crate::output_window;
use crate::render::{
    Capture, Draw, Levels, OnWindow, Picture, Placed, Renderer, Scene, pattern_bgra, straighten,
};
use crate::timers::{Clocks, Outcome};
use crate::video::{Looping, Sent};
use livepresenter_api::record::RecordFeed;

#[derive(Debug)]
pub enum UserEvent {
    Show(Live, Scene, Ticket, oneshot::Sender<State>),
    /// Draws a slide offscreen as a PNG, leaving the screens as they are.
    /// Skipped once its caller has given up waiting.
    Preview(
        Live,
        Scene,
        Ticket,
        oneshot::Sender<Result<Capture, String>>,
    ),
    State(oneshot::Sender<State>),
    /// Plays or holds the live video, or leaves it as it is.
    Playback(Option<bool>, Rewind, oneshot::Sender<State>),
    /// Puts a message over what is live, or takes it down.
    Message(Option<ShownMessage>, Ticket, oneshot::Sender<State>),
    /// Puts a lower third up in its theme, or takes it down.
    LowerThird(
        Option<Box<(ShowLowerThird, Theme)>>,
        Ticket,
        oneshot::Sender<State>,
    ),
    /// Starts, stops or resets a timer on the stage.
    Timer(TimerOp, Ticket, oneshot::Sender<(Outcome, State)>),
    /// A video session's frame and how far into the video it is, in milliseconds.
    VideoFrame(u64, Picture, u64, Sent),
    /// How far into the video a session is while its frame holds still, in milliseconds.
    VideoAt(u64, u64),
    VideoEnded(u64),
    /// The live input never started. One that was going back up is still looked for.
    InputFailed(Ticket, oneshot::Sender<State>),
    /// A frame of the video playing on an output's back wall, from its session.
    WallFrame(OutputName, u64, Picture, Sent),
    /// A step landed on a playlist's sound item and played it, with what is live left up.
    Landed(PlaylistPlace),
    /// A macro an item or slide set off didn't finish, and why.
    MacroStopped(MacroId, String),
    /// A soft-looping video session went back to its first frame.
    VideoLooped(u64),
    /// A picture or video's settings changed, which the screens take at once if it is live, with
    /// the live page read again so a turn or flip shows too.
    Rescale(MediaId, Scaling, Option<Picture>),
    /// Where else the screens show a media item: behind the live words, in a box of the live
    /// layout, or as a prop.
    Showing(MediaId, oneshot::Sender<Showing>),
    /// A turned item's pictures read again for each place `Showing` found it, which the screens
    /// take at once.
    Turned(Box<Turned>),
    /// Freezes or unfreezes the screens, changes what they show, or sets the stage's note.
    Screens(ScreenOp, Ticket, oneshot::Sender<State>),
    /// Captures a screen as its look has it now, near the width asked for.
    Frame(Shot, Option<u32>, oneshot::Sender<Result<Capture, String>>),
    /// Puts each output's name on it, or takes the names of that identify off; a later one's
    /// names stay up.
    Identify(Option<Names>, u64, oneshot::Sender<()>),
    /// A DeckLink output started or changed size and wants a frame now.
    DeckLinkStarted,
    /// Lists the displays and where each screen goes, after putting a screen where `DisplayChoice`
    /// says and keeping that.
    Displays(
        Option<DisplayChoice>,
        oneshot::Sender<Result<Displays, Refused>>,
    ),
    AudienceScreen(AudienceScreenOp, oneshot::Sender<Result<State, Refused>>),
    /// The screens sent over NDI changed and want a frame now.
    NdiChosen,
    /// A recording or a stream started, and wants a frame now, or stopped.
    Record,
    /// What a stage screen shows now, to draw in its window.
    StageView(StageScreen, Box<StageView>),
    /// The theme the stream screen's words and the Words Overlay are drawn in; None gives the
    /// stream the room's words.
    StreamTheme(Option<Box<Theme>>),
    LookThemes(Vec<(livepresenter_api::theme::ThemeId, Theme)>),
    /// Where each output's picture sits and its back wall, with the wall's picture if it has one.
    Outputs(Box<[(OutputName, OutputFit, Option<Picture>); 4]>),
    /// A message's words filled in again, taken only while the message still shows the first.
    Retext(SlideText, ShownMessage),
    /// A live timer item's words as its timer reads now, over what was live when they were read.
    Recount(Box<(Live, Live)>),
    Shutdown,
    Fail(anyhow::Error),
}

impl UserEvent {
    /// Whether it can change what a stage screen's view holds, besides the clock.
    const fn changes_stage(&self) -> bool {
        matches!(
            self,
            Self::Show(..)
                | Self::Screens(..)
                | Self::Timer(..)
                | Self::Landed(_)
                | Self::Playback(..)
                | Self::VideoEnded(_)
                | Self::InputFailed(..)
                | Self::Recount(_)
        )
    }
}

/// Where the screens show a media item other than as the live page or video itself, with what was
/// live when they were asked.
#[derive(Debug)]
pub struct Showing {
    pub live: Live,
    /// It's the still behind the live slide's words.
    pub background: bool,
    /// The live layout's boxes, when one of them shows it.
    pub layout: Option<Items>,
    /// It's up as a prop.
    pub prop: bool,
}

/// A turned item's pictures read again, each taken only while it still shows there.
#[derive(Debug)]
pub struct Turned {
    pub media: MediaId,
    /// What was live when the places were found.
    pub live: Live,
    pub background: Option<Picture>,
    pub placed: Option<Placed>,
    pub prop: Option<Levels>,
}

#[derive(Debug)]
pub enum ScreenOp {
    Freeze,
    Unfreeze,
    Look(SetLook),
    /// One of the church's own looks: the layers each screen draws and each stage screen's layout.
    OwnLook(Box<ScreenLook>),
    Transition(SetTransition),
    Note(Option<NoteText>),
    /// Chooses the stage layout a stage screen uses, or its own arrangement.
    StageLayout(StageScreen, Option<StageLayoutId>),
    /// A stage layout was deleted; each stage screen leaves it if it used it.
    StageLayoutGone(StageLayoutId),
    Pattern(ScreenName, Option<Pattern>),
    /// Puts a prop above the slides and any props up, or moves one already up.
    ShowProp(ShownProp, Levels),
    /// Takes one prop down, or all of them.
    ClearProps(Option<MediaId>),
    /// Puts a background behind the live words in place of the slide's own, or brings the slide's own
    /// back, with the first picture of whichever then shows.
    Background(Option<MediaId>, Option<Picture>),
}

#[derive(Debug)]
pub enum AudienceScreenOp {
    Add(livepresenter_api::screens::AddAudienceScreen),
    Choose(livepresenter_api::displays::AudienceScreenChoice),
    Remove(livepresenter_api::library::ScreenId),
}

/// Why a display choice was refused, and what to say.
pub type Refused = (ProblemCode, String);

/// How often the displays are looked at while a screen is set to go to one, so an unplugged
/// display's screen comes off the operator's display at once and goes back when it returns.
const DISPLAY_LOOK: Duration = Duration::from_millis(500);

/// How often a moving screen is drawn while it goes from one slide to the next, unless a DeckLink
/// output or NDI runs faster. A window asks for its own frames at its display's pace.
const TRANSITION_FRAME: Duration = Duration::from_millis(33);

/// How often one is drawn while a screen goes out over NDI, which takes frames at any pace.
const NDI_FRAME: Duration = Duration::from_micros(16_683);

/// Two presses of Escape within this clear the screens, as in the operator app.
const ESCAPE_TWICE: Duration = Duration::from_millis(1500);
/// The verify loops make the screen this many milliseconds slow to take each video frame, up to a
/// second, to see a video skip frames rather than pile them up while the screen is busy.
const SLOW_SCREEN_ENV: &str = "LIVEPRESENTER_SLOW_SCREEN_MS";

/// Waits as long as a verify loop asked the screen to on each video frame; no time otherwise.
fn slow_screen() {
    static SLOW: std::sync::OnceLock<Option<Duration>> = std::sync::OnceLock::new();
    let slow = SLOW.get_or_init(|| {
        std::env::var(SLOW_SCREEN_ENV)
            .ok()
            .and_then(|ms| ms.parse::<u64>().ok())
            .filter(|ms| (1..=1000).contains(ms))
            .map(Duration::from_millis)
    });
    if let Some(slow) = *slow {
        std::thread::sleep(slow);
    }
}

/// The screen to capture; the stage's comes with what it would show on its slides or notes.
#[derive(Debug)]
pub enum Shot {
    Audience,
    Stream,
    Stage(Box<StageView>),
    AudienceScreen(livepresenter_api::library::ScreenId),
}

/// What each output that goes out to other gear is called, for identify to put on it.
#[derive(Debug, Clone, Default)]
pub struct Names {
    pub decklink_audience: Option<String>,
    pub decklink_overlay: Option<String>,
    pub ndi: Vec<(NdiFeed, String)>,
}

const AUDIENCE: &str = "Audience";
const STREAM: &str = "Stream";
const STAGE: &str = "Stage";
const STAGE_TWO: &str = "Stage 2";

/// A stage screen's name, as on its window and as identify shows it.
const fn stage_name(stage: StageScreen) -> &'static str {
    match stage {
        StageScreen::Stage => STAGE,
        StageScreen::StageTwo => STAGE_TWO,
    }
}

/// What the task that sends the stage screens their views goes by.
#[derive(Debug, Default)]
pub struct Staging {
    /// Set while a stage screen is in a window, so its view is sent to be drawn there.
    pub up: PerStage<AtomicBool>,
    /// Told when something a view is made of changes, so the views are sent at once.
    pub changed: tokio::sync::Notify,
}
const OVERLAY: &str = "Words overlay";

impl Names {
    fn decklink(&self, role: Role) -> Option<String> {
        match role {
            Role::Audience => self
                .decklink_audience
                .as_ref()
                .map(|card| format!("{AUDIENCE} · DeckLink {card}")),
            Role::Overlay => self
                .decklink_overlay
                .as_ref()
                .map(|card| format!("{OVERLAY} · DeckLink {card}")),
        }
    }

    fn ndi(&self, feed: NdiFeed) -> Option<String> {
        let (_, name) = self.ndi.iter().find(|(sent, _)| *sent == feed)?;
        let screen = match feed {
            NdiFeed::Audience => AUDIENCE,
            NdiFeed::Stream => STREAM,
            NdiFeed::Overlay => OVERLAY,
        };
        Some(format!("{screen} · NDI {name}"))
    }

    /// Every name shown: the three screens', then each DeckLink output's and NDI sender's.
    #[must_use]
    pub fn all(&self) -> Vec<String> {
        [AUDIENCE, STREAM, STAGE]
            .map(str::to_owned)
            .into_iter()
            .chain(Role::ALL.into_iter().filter_map(|role| self.decklink(role)))
            .chain(NdiFeed::ALL.into_iter().filter_map(|feed| self.ndi(feed)))
            .collect()
    }
}

#[derive(Debug)]
pub enum TimerOp {
    Start(Timer),
    Stop(TimerId),
    Reset(TimerId),
    /// Reads as the main Mac's timer reads, on a backup following it.
    Set {
        timer: Timer,
        seconds: i64,
        running: bool,
    },
}

/// Whether playback goes back to the start of the video, showing its first frame when it could
/// be read.
#[derive(Debug)]
pub enum Rewind {
    Hold,
    /// To where the video starts, in milliseconds, which skips the opening of a trimmed one.
    ToStart(Option<Picture>, u64),
    /// To a point in the video, in milliseconds, whose frame is on its way.
    To(u64),
}

#[derive(Debug, Clone, Default)]
pub struct Ticket(Arc<AtomicU8>);

const WAITING: u8 = 0;
const TAKEN: u8 = 1;
const ABANDONED: u8 = 2;

impl Ticket {
    pub fn take(&self) -> bool {
        self.settle(TAKEN)
    }

    pub fn abandon(&self) -> bool {
        self.settle(ABANDONED)
    }

    fn settle(&self, to: u8) -> bool {
        self.0
            .compare_exchange(WAITING, to, Ordering::AcqRel, Ordering::Acquire)
            .is_ok()
    }
}

#[derive(Debug)]
pub struct App {
    ready: Option<oneshot::Sender<()>>,
    audience_window: bool,
    /// Cuts between slides whatever each screen's transition says.
    cut: bool,
    screen: Option<Screen>,
    state: State,
    clocks: Clocks,
    failure: Option<anyhow::Error>,
    video: Arc<AtomicU64>,
    decklink: Arc<Feed>,
    ndi: Ndi,
    taps: Option<crate::stream::Taps>,
    looping: Arc<Looping>,
    /// What the meter reads.
    levels: Arc<crate::audio::Levels>,
    walls: Option<Arc<crate::video::Walls>>,
    /// Present while frozen: what went live since, drawn once the screens are let go.
    held: Option<Held>,
    /// What the screens last laid out, without its picture, to lay out again in other languages.
    shown: Option<Scene>,
    /// Draws previews, made the first time one is asked for, so they never touch the screens.
    preview: Option<Renderer>,
    /// The latest identify's number and names, while they are up.
    naming: Option<(u64, Names)>,
    /// The latest frame of a video playing behind the words, so the next slide with the same
    /// background carries on from it rather than from the video's first frame.
    behind: Option<Picture>,
    look_themes: Vec<(
        livepresenter_api::theme::ThemeId,
        livepresenter_api::theme::Theme,
    )>,
    /// The home's displays.json.
    displays: Option<crate::settings::Store<Kept>>,
    /// Where each screen goes, as last kept.
    kept: Kept,
    /// The displays as last looked at, each with its monitor when it's a real one.
    listed: Vec<Listed>,
    /// The input that stopped while live, while it is the live cue again and may not start.
    returning: Option<ShowCue>,
    /// The display the audience screen fills while none is chosen for it, for as long as the
    /// engine runs.
    filled: Option<crate::displays::Filled>,
    /// Where the audience screen was last put.
    placed: Option<Plan>,
    /// Where the stream screen was last put.
    stream_placed: Option<Plan>,
    /// Where each stage screen was last put.
    stage_placed: PerStage<Option<Plan>>,
    /// What each stage screen shows, as last sent, for its window.
    stage_view: PerStage<Option<StageView>>,
    /// Set while a stage screen is in a window, so its view is sent here.
    staging: Arc<Staging>,
    next_look: Instant,
    pointer: crate::pointer::Pointer,
    /// When a moving screen's next frame goes to the outputs that aren't windows.
    next_frame: Instant,
    /// Where a key pressed in an output's window goes.
    presses: Option<UnboundedSender<LiveCmd>>,
    /// When Escape was last pressed in one, as only two in a row clear the screens.
    escaped: Option<Instant>,
    /// Holds the Mac awake while a screen is up.
    awake: crate::awake::Awake,
}

#[derive(Debug, Default)]
struct Held {
    shown: Option<Scene>,
    /// The words cleared off the frame that froze, which stay off it though the next slide shows its
    /// own once unfrozen.
    words_cleared: WordsCleared,
    frame: Option<Picture>,
    /// Pictures of items turned while frozen, behind the words or in the layout that froze, which
    /// the screens take when unfrozen.
    turned: Vec<Turned>,
}

#[derive(Debug)]
struct Screen {
    window: Option<Arc<Window>>,
    /// The stream screen's window, made the first time it's put on a display.
    stream: Option<Arc<Window>>,
    /// Each stage screen's window, made the first time it's put on a display.
    stages: PerStage<Option<Arc<Window>>>,
    renderer: Renderer,
    taps: Option<crate::stream::Taps>,
}

impl App {
    pub fn new(
        ready: oneshot::Sender<()>,
        audience_window: bool,
        video: Arc<AtomicU64>,
        decklink: Arc<Feed>,
        ndi: Ndi,
        looping: Arc<Looping>,
        cut: bool,
    ) -> Self {
        Self {
            ready: Some(ready),
            audience_window,
            cut,
            screen: None,
            state: State::default(),
            clocks: Clocks::default(),
            failure: None,
            video,
            held: None,
            shown: None,
            preview: None,
            naming: None,
            behind: None,
            decklink,
            ndi,
            taps: None,
            looping,
            levels: Arc::default(),
            walls: None,
            look_themes: Vec::new(),
            displays: None,
            kept: Kept::default(),
            listed: Vec::new(),
            returning: None,
            filled: None,
            placed: None,
            stream_placed: None,
            stage_placed: PerStage::default(),
            stage_view: PerStage::default(),
            staging: Arc::default(),
            next_look: Instant::now(),
            pointer: crate::pointer::Pointer::default(),
            next_frame: Instant::now(),
            presses: None,
            escaped: None,
            awake: crate::awake::Awake::default(),
        }
    }

    /// Reads the sound meter from the mixers that share `levels`.
    #[must_use]
    pub fn metering(mut self, levels: Arc<crate::audio::Levels>) -> Self {
        self.levels = levels;
        self
    }

    /// Draws the recorded and streamed screens for `taps` while they go.
    #[must_use]
    pub fn recording(mut self, taps: crate::stream::Taps) -> Self {
        self.taps = Some(taps);
        self
    }

    /// Sends what a key pressed in an output's window asks for to `presses`.
    #[must_use]
    pub fn pressing(mut self, presses: UnboundedSender<LiveCmd>) -> Self {
        self.presses = Some(presses);
        self
    }

    #[must_use]
    pub fn walling(mut self, walls: Arc<crate::video::Walls>) -> Self {
        self.walls = Some(walls);
        self
    }

    /// Puts each screen on the display kept in `displays`.
    #[must_use]
    /// Keeps where each screen goes in `displays`, and sets `staging` while a stage screen is
    /// in a window.
    pub fn placing(
        mut self,
        displays: crate::settings::Store<Kept>,
        staging: Arc<Staging>,
    ) -> Self {
        self.kept = displays.get();
        if self.state.screens.audience_screens.is_empty() {
            for extra in &self.kept.audience_screens {
                self.state.screens.audience_screens.push(
                    livepresenter_api::screens::AudienceScreen {
                        id: extra.id.clone(),
                        name: extra.name.clone(),
                        layers: livepresenter_api::screens::Layers::default(),
                        theme: None,
                    },
                );
            }
        }
        self.displays = Some(displays);
        self.staging = staging;
        self
    }

    pub fn into_result(self) -> Result<()> {
        self.failure.map_or(Ok(()), Err)
    }

    fn open_screen(&mut self, event_loop: &ActiveEventLoop) -> Result<()> {
        let window = if self.audience_window {
            let attributes = Window::default_attributes()
                .with_title(format!("{} · Audience", livepresenter_api::PRODUCT_NAME))
                .with_inner_size(output_window::SIZE)
                .with_visible(false);
            Some(Arc::new(event_loop.create_window(attributes)?))
        } else {
            None
        };
        let renderer = pollster::block_on(Renderer::new(window.clone()))?;
        self.screen = Some(Screen {
            window,
            stream: None,
            stages: PerStage::default(),
            renderer,
            taps: self.taps.clone(),
        });
        Ok(())
    }

    /// Looks at the displays again and puts the audience screen where its choice says, if that
    /// changed. A display that can't be listed leaves the screens where they are.
    fn place(&mut self, event_loop: &ActiveEventLoop) {
        let before = self.shown_displays();
        match crate::displays::list(event_loop) {
            Ok(listed) => self.listed = listed,
            Err(error) => tracing::warn!("the displays couldn't be listed: {error:#}"),
        }
        self.next_look = Instant::now() + DISPLAY_LOOK;
        let displays = self.shown_displays();
        self.note_displays(&before, &displays);
        let kept = self
            .kept
            .clone()
            .filling(&mut self.filled, &before, &displays);
        let plan = kept.plan(DisplayScreen::Audience, &displays);
        if self.placed.as_ref() != Some(&plan) {
            tracing::info!(screen = "audience", plan = ?plan, "screen placed");
            let window = self
                .screen
                .as_ref()
                .and_then(|screen| screen.window.as_ref());
            if let Some(window) = window {
                output_window::put(window, &plan, &self.listed);
            }
            self.placed = Some(plan.clone());
        }
        // A display keeps its number when its resolution changes.
        self.shape_canvas(&plan);
        let plan = kept.plan(DisplayScreen::Stream, &displays);
        if self.stream_placed.as_ref() != Some(&plan) {
            tracing::info!(screen = "stream", plan = ?plan, "screen placed");
            self.put_stream(event_loop, &plan);
            self.stream_placed = Some(plan);
        }
        for (stage, screen) in StageScreen::ALL
            .into_iter()
            .zip([DisplayScreen::Stage, DisplayScreen::StageTwo])
        {
            let plan = kept.plan(screen, &displays);
            if self.stage_placed.of(stage).as_ref() != Some(&plan) {
                tracing::info!(screen = stage.as_str(), plan = ?plan, "screen placed");
                self.put_stage(event_loop, stage, &plan);
                *self.stage_placed.of_mut(stage) = Some(plan);
            }
        }
    }

    /// Puts back each window that isn't where its plan says any more, and a pointer left on one.
    fn settle(&mut self) {
        let Some(screen) = &self.screen else {
            return;
        };
        let stages = screen.stages.iter().zip(self.stage_placed.iter());
        let audience = (&screen.window, &self.placed);
        let stream = (&screen.stream, &self.stream_placed);
        let mut covered = Vec::new();
        for (window, plan) in [audience, stream].into_iter().chain(stages) {
            let Some(plan) = plan else {
                continue;
            };
            if let Some(window) = window {
                output_window::settle(window, plan, &self.listed);
            }
            covered.extend(output_window::covers(window.as_deref(), plan, &self.listed));
        }
        self.pointer.look(&covered, &self.listed);
    }

    /// Keeps the Mac awake for whatever goes out now, so an output that starts or stops anywhere is
    /// counted.
    fn stay_awake(&mut self) {
        let up = |plan: &Option<Plan>| match plan {
            Some(Plan::On { .. }) => true,
            Some(Plan::Window) => self.audience_window,
            Some(Plan::Hidden) | None => false,
        };
        let need =
            if up(&self.placed) || up(&self.stream_placed) || self.stage_placed.iter().any(up) {
                Some(crate::awake::Need::MacAndDisplays)
            } else {
                let sending = Role::ALL
                    .into_iter()
                    .any(|role| self.decklink.size(role).is_some())
                    || !self.ndi.wanted().is_empty()
                    || self
                        .taps
                        .as_ref()
                        .is_some_and(|taps| !taps.wanted().is_empty());
                sending.then_some(crate::awake::Need::Mac)
            };
        self.awake.hold(need);
    }

    /// Gives the audience canvas the shape of the display `plan` fills, or 16:9 in a window, and
    /// draws what is live again at that shape. With the audience screen nowhere it keeps its
    /// shape, so a projector unplugged for a moment doesn't move every box.
    fn shape_canvas(&mut self, plan: &Plan) {
        let display = match plan {
            Plan::Hidden => return,
            Plan::Window => None,
            Plan::On { display, .. } => self
                .listed
                .iter()
                .find(|listed| listed.display.id == *display)
                .map(|listed| (listed.display.width, listed.display.height)),
        };
        if !crate::render::shape_canvas(display) {
            return;
        }
        let (width, height) = crate::render::canvas();
        tracing::info!(width, height, "canvas shaped");
        if let Some(screen) = &mut self.screen {
            screen.renderer.reshape();
            if self.held.is_none()
                && let Some(scene) = &self.shown
            {
                screen.renderer.lay_out_words(&self.state.live, scene);
            }
            let text = self.state.message.as_ref().map(|shown| shown.text.as_str());
            screen.renderer.set_message(text);
        }
        self.redraw();
    }

    /// Puts the stream screen's window where `plan` says, making it the first time it's shown.
    /// An engine that opens no windows only notes the plan.
    fn put_stream(&mut self, event_loop: &ActiveEventLoop, plan: &Plan) {
        let Some(screen) = self.screen.as_mut().filter(|_| self.audience_window) else {
            return;
        };
        if screen.stream.is_none() && *plan != Plan::Hidden {
            let attributes = Window::default_attributes()
                .with_title(format!("{} · {STREAM}", livepresenter_api::PRODUCT_NAME))
                .with_inner_size(output_window::SIZE)
                .with_visible(false);
            let opened = event_loop
                .create_window(attributes)
                .map_err(anyhow::Error::from)
                .map(Arc::new)
                .and_then(|window| {
                    screen.renderer.attach_stream(Some(Arc::clone(&window)))?;
                    Ok(window)
                });
            match opened {
                Ok(window) => screen.stream = Some(window),
                Err(error) => tracing::error!("couldn't open the stream screen: {error:#}"),
            }
        }
        if let Some(window) = &screen.stream {
            output_window::put(window, plan, &self.listed);
            window.request_redraw();
        }
    }

    /// Puts a stage screen's window where `plan` says, making it the first time it's shown.
    /// An engine that opens no windows still takes the views, so a loop can time them.
    fn put_stage(&mut self, event_loop: &ActiveEventLoop, stage: StageScreen, plan: &Plan) {
        let Some(screen) = self.screen.as_mut() else {
            return;
        };
        if self.audience_window && screen.stages.of(stage).is_none() && *plan != Plan::Hidden {
            let attributes = Window::default_attributes()
                .with_title(format!(
                    "{} · {}",
                    livepresenter_api::PRODUCT_NAME,
                    stage_name(stage)
                ))
                .with_inner_size(output_window::SIZE)
                .with_visible(false);
            let opened = event_loop
                .create_window(attributes)
                .map_err(anyhow::Error::from)
                .map(Arc::new)
                .and_then(|window| {
                    screen
                        .renderer
                        .attach_stage(stage, Some(Arc::clone(&window)))?;
                    Ok(window)
                });
            match opened {
                Ok(window) => *screen.stages.of_mut(stage) = Some(window),
                Err(error) => tracing::error!(
                    screen = stage.as_str(),
                    "couldn't open a stage screen: {error:#}"
                ),
            }
        }
        if let Some(window) = screen.stages.of(stage) {
            output_window::put(window, plan, &self.listed);
            window.request_redraw();
        }
        self.staging.up.of(stage).store(
            (screen.stages.of(stage).is_some() || !self.audience_window) && *plan != Plan::Hidden,
            Ordering::Relaxed,
        );
        self.staging.changed.notify_one();
    }

    /// Notes which displays are plugged in beside each screen's own, and keeps that for after a
    /// restart. What can't be written still holds for as long as the engine runs.
    fn note_displays(&mut self, before: &[Display], displays: &[Display]) {
        let kept = self.kept.clone().named(&self.listed);
        let noted = kept.noted(before, displays);
        if noted == self.kept {
            return;
        }
        self.kept = noted;
        if let Some(store) = &self.displays
            && let Err(error) = store.set(self.kept.clone())
        {
            tracing::warn!("the displays seen couldn't be kept: {error:#}");
        }
    }

    fn shown_displays(&self) -> Vec<Display> {
        self.listed
            .iter()
            .map(|listed| listed.display.clone())
            .collect()
    }

    fn watches_displays(&self) -> bool {
        if self.audience_window {
            return true;
        }
        DisplayScreen::ALL.into_iter().any(|screen| {
            matches!(
                self.kept.of(screen),
                crate::displays::KeptPlacement::Display { .. }
                    | crate::displays::KeptPlacement::Unchosen
            )
        })
    }

    fn choose_display(
        &mut self,
        event_loop: &ActiveEventLoop,
        choice: Option<DisplayChoice>,
    ) -> Result<Displays, Refused> {
        self.place(event_loop);
        if let Some(choice) = choice {
            let Some(kept) = self.kept.with(&choice, &self.shown_displays()) else {
                return Err((
                    ProblemCode::DisplayNotFound,
                    "choose a display from livepresenter screens displays".to_owned(),
                ));
            };
            self.displays
                .as_ref()
                .ok_or_else(|| anyhow::anyhow!("this engine keeps no display choices"))
                .and_then(|store| store.set(kept.clone()))
                .map_err(|error| (ProblemCode::SettingsStoreFailed, format!("{error:#}")))?;
            self.kept = kept;
            tracing::info!(screen = ?choice.screen, "screen's display chosen");
            self.place(event_loop);
        }
        let displays = self.shown_displays();
        let kept = self
            .kept
            .clone()
            .filling(&mut self.filled, &displays, &displays);
        Ok(Displays {
            screens: DisplayScreen::ALL
                .into_iter()
                .map(|screen| kept.report(screen, &displays))
                .collect(),
            displays,
            windows: self.audience_window,
            canvas: {
                let (width, height) = crate::render::canvas();
                Canvas { width, height }
            },
            audience_screens: kept
                .audience_screens
                .iter()
                .map(|extra| kept.extra_report(extra, &displays))
                .collect(),
        })
    }

    fn audience_screen(
        &mut self,
        event_loop: &ActiveEventLoop,
        op: AudienceScreenOp,
    ) -> Result<State, Refused> {
        match op {
            AudienceScreenOp::Add(add) => {
                if self.kept.audience_screens.len()
                    >= livepresenter_api::screens::AUDIENCE_SCREENS_MAX
                {
                    return Err((
                        ProblemCode::InvalidRequest,
                        format!(
                            "at most {} audience screens besides the room and the stream",
                            livepresenter_api::screens::AUDIENCE_SCREENS_MAX
                        ),
                    ));
                }
                if matches!(
                    add.id.as_str(),
                    "audience" | "stream" | "stage" | "stage-two" | "stage_two"
                ) || self
                    .kept
                    .audience_screens
                    .iter()
                    .any(|screen| screen.id == add.id)
                {
                    return Err((
                        ProblemCode::InvalidRequest,
                        format!("{} is already a screen", add.id),
                    ));
                }
                self.kept.audience_screens.push(crate::displays::ExtraKept {
                    id: add.id.clone(),
                    name: add.name.clone(),
                    placement: crate::displays::KeptPlacement::Off,
                });
                self.state.screens.audience_screens.push(
                    livepresenter_api::screens::AudienceScreen {
                        id: add.id,
                        name: add.name,
                        layers: self.state.screens.look.audience,
                        theme: self.state.screens.audience_theme.clone(),
                    },
                );
            }
            AudienceScreenOp::Choose(choice) => {
                let Some(extra) = self
                    .kept
                    .audience_screens
                    .iter_mut()
                    .find(|screen| screen.id == choice.id)
                else {
                    return Err((
                        ProblemCode::InvalidRequest,
                        format!("no audience screen is called {}", choice.id),
                    ));
                };
                extra.placement = match choice.placement {
                    livepresenter_api::displays::Placement::Window => {
                        crate::displays::KeptPlacement::Window
                    }
                    livepresenter_api::displays::Placement::Off => {
                        crate::displays::KeptPlacement::Off
                    }
                    livepresenter_api::displays::Placement::Display {
                        display,
                        full_screen,
                    } => {
                        let Some(found) = self
                            .listed
                            .iter()
                            .find(|listed| listed.display.id == display)
                        else {
                            return Err((
                                ProblemCode::InvalidRequest,
                                "choose a display from livepresenter screens displays".to_owned(),
                            ));
                        };
                        crate::displays::KeptPlacement::Display {
                            display: (&found.display).into(),
                            full_screen,
                        }
                    }
                };
            }
            AudienceScreenOp::Remove(id) => {
                self.kept.audience_screens.retain(|screen| screen.id != id);
                self.state
                    .screens
                    .audience_screens
                    .retain(|screen| screen.id != id);
            }
        }
        if let Some(store) = &self.displays {
            store
                .set(self.kept.clone())
                .map_err(|error| (ProblemCode::SettingsStoreFailed, format!("{error:#}")))?;
        }
        self.place(event_loop);
        self.redraw();
        Ok(self.state.clone())
    }

    fn apply(&mut self, live: Live, mut scene: Scene) {
        let was = self.state.backdrop().cloned();
        self.state.live = live;
        self.state.background.clone_from(&scene.background);
        let carried = was.is_some() && was.as_ref() == self.state.backdrop();
        match self.behind.take() {
            Some(frame) if carried => scene.picture = Some(frame),
            _ => {}
        }
        let video = matches!(
            self.state.live,
            Live::Cue {
                slide: Slide::Video { .. },
                ..
            }
        );
        self.state.video = video.then(|| Playback {
            position_ms: scene.start_ms,
            ..Playback::default()
        });
        let lost = self.state.lost_input.take();
        self.returning = lost.filter(|lost| self.state.live.show_cue().as_ref() == Some(lost));
        self.state.landed = None;
        let leaving = self.drawn();
        let cleared = std::mem::take(&mut self.state.screens.look.words_cleared);
        if let Some(held) = &mut self.held {
            held.words_cleared = held.words_cleared.or(cleared);
            held.shown = Some(scene);
            held.frame = None;
            return;
        }
        if let Some(screen) = &mut self.screen {
            let moving = (!self.cut).then(|| {
                let transitions = moved_by(self.state.screens.transitions, &self.state.live);
                (leaving, transitions)
            });
            screen.renderer.set_live(&self.state.live, &scene, moving);
            self.shown = Some(Scene {
                picture: None,
                ..scene
            });
        }
        self.redraw();
    }

    fn rescale(&mut self, media: &MediaId, scaling: Scaling, page: Option<Picture>) {
        let shows = matches!(
            &self.state.live,
            Live::Cue {
                slide: Slide::Video { media: live } | Slide::Page { media: live, .. },
                ..
            } if live == media
        );
        if !shows {
            return;
        }
        if let Some(held) = &mut self.held {
            if let Some(scene) = &mut held.shown {
                scene.scaling = scaling;
                if page.is_some() {
                    scene.picture = page;
                }
            }
            return;
        }
        if let Some(screen) = &mut self.screen {
            screen.renderer.set_scaling(scaling);
            if let Some(page) = &page {
                screen.renderer.show_picture(page);
            }
        }
        if let Some(shown) = &mut self.shown {
            shown.scaling = scaling;
            if page.is_some() {
                shown.picture = page;
            }
        }
        self.redraw();
    }

    /// The scene the screens show now, or the one they take once unfrozen.
    fn scene(&self) -> Option<&Scene> {
        match &self.held {
            Some(held) => held.shown.as_ref().or(self.shown.as_ref()),
            None => self.shown.as_ref(),
        }
    }

    fn showing(&self, media: &MediaId) -> Showing {
        let layout = self
            .scene()
            .and_then(|scene| scene.placed.as_ref())
            .map(|placed| &placed.items)
            .filter(|items| {
                items.items().iter().any(
                    |item| matches!(&item.content, Content::Media { media: boxed, .. } if boxed == media),
                )
            })
            .cloned();
        Showing {
            live: self.state.live.clone(),
            background: self.state.backdrop() == Some(media),
            layout,
            prop: self.state.props.iter().any(|up| up.media == *media),
        }
    }

    /// Shows a turned item's pictures again where it still shows. Frozen screens keep what they
    /// show and take the new pictures when unfrozen; props sit above them and change at once.
    fn turned(&mut self, turned: Turned) {
        let Turned {
            media,
            live,
            background,
            placed,
            prop,
        } = turned;
        if let Some(levels) = &prop
            && let Some(up) = self.state.props.iter().find(|up| up.media == media)
            && let Some(screen) = &mut self.screen
        {
            screen.renderer.show_prop(up, levels);
        }
        if self.state.live == live {
            if let Some(held) = &mut self.held {
                match &mut held.shown {
                    Some(scene) => {
                        if background.is_some() {
                            scene.picture = background;
                        }
                        if placed.is_some() {
                            scene.placed = placed;
                        }
                    }
                    None => held.turned.push(Turned {
                        media,
                        live,
                        background,
                        placed,
                        prop: None,
                    }),
                }
            } else if let Some(screen) = &mut self.screen {
                take_turned(
                    &mut screen.renderer,
                    &self.state.live,
                    &mut self.shown,
                    background.as_ref(),
                    placed,
                );
            }
        }
        self.redraw();
    }

    fn preview(&mut self, live: &Live, scene: &Scene) -> Result<Capture, String> {
        self.preview.take_if(|preview| preview.again().is_err());
        if self.preview.is_none() {
            let renderer = pollster::block_on(Renderer::new(None)).map_err(|e| format!("{e:#}"))?;
            self.preview = Some(renderer);
        }
        let Some(renderer) = &mut self.preview else {
            return Err("the preview renderer isn't there".to_owned());
        };
        renderer.set_live(live, scene, None);
        renderer
            .capture(
                Draw::Feed(
                    Layers {
                        slide: true,
                        media: true,
                        message: false,
                        props: false,
                        lower_third: false,
                        announcements: false,
                    },
                    None,
                ),
                None,
                None,
                None,
            )
            .map_err(|e| format!("{e:#}"))
    }

    /// Puts a prop on top, or changes one already up where it is, dropping the bottom one past
    /// the most that can be up.
    fn show_prop(&mut self, shown: &ShownProp, levels: &Levels) {
        let look = self.drawn();
        let props = &mut self.state.props;
        match props.iter_mut().find(|up| up.media == shown.media) {
            Some(up) => *up = shown.clone(),
            None => props.push(shown.clone()),
        }
        if props.len() > PROPS_MAX {
            let gone = props.remove(0);
            if let Some(screen) = &mut self.screen {
                screen.renderer.clear_props(Some(&gone.media));
            }
        }
        self.state.prop = props.last().cloned();
        if let Some(screen) = &mut self.screen {
            if !self.cut {
                screen.renderer.overlays_changing(
                    look,
                    self.state.screens.transitions,
                    shown.transition,
                );
            }
            screen.renderer.show_prop(shown, levels);
        }
    }

    /// Takes one prop down in its own transition, or all of them in each screen's.
    fn clear_props(&mut self, media: Option<&MediaId>) {
        let look = self.drawn();
        let props = &mut self.state.props;
        let own = media.and_then(|media| {
            props
                .iter()
                .find(|up| up.media == *media)
                .map(|up| up.transition)
        });
        let fading = !self.cut && (own.is_some() || (media.is_none() && !props.is_empty()));
        props.retain(|up| media.is_some_and(|media| *media != up.media));
        self.state.prop = props.last().cloned();
        if let Some(screen) = &mut self.screen {
            if fading {
                screen.renderer.overlays_changing(
                    look,
                    self.state.screens.transitions,
                    own.flatten(),
                );
            }
            screen.renderer.clear_props(media);
        }
    }

    /// Changes what is behind the live words, dissolving to it while the words stay as they are.
    /// Frozen screens take it when unfrozen.
    fn set_background(&mut self, background: Option<MediaId>, picture: Option<Picture>) {
        let look = self.drawn();
        self.state.background.clone_from(&background);
        self.behind = None;
        let frozen = self.held.as_mut();
        let Some(shown) = frozen
            .and_then(|held| held.shown.take())
            .or_else(|| self.shown.take())
        else {
            return;
        };
        let scene = Scene {
            picture,
            background,
            ..shown
        };
        if let Some(held) = &mut self.held {
            held.shown = Some(scene);
            held.frame = None;
        } else if let Some(screen) = &mut self.screen {
            let moving = (!self.cut).then(|| (look, self.state.screens.transitions.dissolving()));
            screen.renderer.set_live(&self.state.live, &scene, moving);
            self.shown = Some(Scene {
                picture: None,
                ..scene
            });
        }
    }

    fn change_screens(&mut self, op: ScreenOp) {
        let held_look = self.drawn();
        let screens = &mut self.state.screens;
        match op {
            ScreenOp::Freeze => {
                self.held.get_or_insert_default();
            }
            ScreenOp::Unfreeze => {
                if let Some(held) = self.held.take()
                    && let Some(screen) = &mut self.screen
                {
                    if let Some(scene) = held.shown {
                        let moving = (!self.cut)
                            .then(|| (held_look, moved_by(screens.transitions, &self.state.live)));
                        screen.renderer.set_live(&self.state.live, &scene, moving);
                        self.shown = Some(Scene {
                            picture: None,
                            ..scene
                        });
                    } else {
                        for turned in held.turned {
                            if turned.live == self.state.live {
                                take_turned(
                                    &mut screen.renderer,
                                    &self.state.live,
                                    &mut self.shown,
                                    turned.background.as_ref(),
                                    turned.placed,
                                );
                            }
                        }
                        if let Some(scene) = &self.shown {
                            screen.renderer.lay_out_words(&self.state.live, scene);
                        }
                    }
                    if let Some(frame) = held.frame {
                        screen.renderer.show_picture(&frame);
                    }
                }
            }
            ScreenOp::Look(change) => {
                apply_screen_look(screens, &change);
                screens.look = screens.look.with(change);
                if let Some(screen) = &mut self.screen
                    && screen
                        .renderer
                        .set_languages(screens.look.audience_languages)
                    && self.held.is_none()
                    && let Some(scene) = &self.shown
                {
                    screen.renderer.lay_out_words(&self.state.live, scene);
                }
            }
            ScreenOp::OwnLook(look) => {
                let change = look.change();
                apply_screen_look(screens, &change);
                screens.look = screens.look.with(change);
                screens.stage_layout = look.stage_layout;
                screens.stage_two_layout = look.stage_two_layout;
            }
            ScreenOp::Transition(change) => {
                let transition = Transition {
                    kind: change.kind,
                    ms: change.ms.unwrap_or_default(),
                };
                screens.transitions = screens.transitions.with(change.screen, transition);
            }
            ScreenOp::Note(note) => screens.note = note,
            ScreenOp::StageLayout(StageScreen::Stage, layout) => screens.stage_layout = layout,
            ScreenOp::StageLayout(StageScreen::StageTwo, layout) => {
                screens.stage_two_layout = layout;
            }
            ScreenOp::StageLayoutGone(gone) => {
                for layout in [&mut screens.stage_layout, &mut screens.stage_two_layout] {
                    if layout.as_ref() == Some(&gone) {
                        *layout = None;
                    }
                }
            }
            ScreenOp::Pattern(screen, pattern) => screens.patterns.set(screen, pattern),
            ScreenOp::ShowProp(shown, levels) => self.show_prop(&shown, &levels),
            ScreenOp::ClearProps(media) => self.clear_props(media.as_ref()),
            ScreenOp::Background(media, picture) => self.set_background(media, picture),
        }
        self.state.screens.frozen = self.held.is_some();
        self.redraw();
    }

    fn capture(&mut self, shot: &Shot, width: Option<u32>) -> Result<Capture, String> {
        let look = self.drawn();
        let named = self.naming.is_some().then_some(match shot {
            Shot::Audience | Shot::AudienceScreen(_) => AUDIENCE,
            Shot::Stream => STREAM,
            Shot::Stage(_) => STAGE,
        });
        if let Shot::AudienceScreen(id) = shot {
            return self.capture_audience_screen(id, named, width);
        }
        let Some(screen) = &mut self.screen else {
            return Err("the audience screen isn't open".to_owned());
        };
        let which = match shot {
            Shot::Audience => ScreenName::Audience,
            Shot::Stream => ScreenName::Stream,
            Shot::Stage(_) => ScreenName::Stage,
            Shot::AudienceScreen(_) => ScreenName::Audience,
        };
        if let Some(pattern) = self.state.screens.patterns.on(which) {
            return Ok(Capture::pattern(pattern, matches!(shot, Shot::Stage(_))));
        }
        let (draw, output) = match shot {
            Shot::Audience => (
                Draw::Feed(look.audience, Some(MovingScreen::Audience)),
                Some(OutputName::Audience),
            ),
            Shot::Stream => (Draw::Feed(look.stream, Some(MovingScreen::Stream)), None),
            Shot::Stage(view) => (stage_draw(look, view), Some(OutputName::Stage)),
            Shot::AudienceScreen(_) => {
                return Err("the audience screen isn't open".to_owned());
            }
        };
        screen
            .renderer
            .capture(draw, output, named, width)
            .map_err(|e| format!("{e:#}"))
    }

    fn capture_audience_screen(
        &mut self,
        id: &livepresenter_api::library::ScreenId,
        named: Option<&str>,
        width: Option<u32>,
    ) -> Result<Capture, String> {
        let extra = self
            .state
            .screens
            .audience_screens
            .iter()
            .find(|screen| screen.id == *id)
            .cloned()
            .ok_or_else(|| format!("no audience screen is called {id}"))?;
        let layers = Layers {
            slide: extra.layers.slide && !self.drawn().words_cleared.audience,
            ..extra.layers
        };
        let theme_id = extra
            .theme
            .clone()
            .or_else(|| self.state.screens.audience_theme.clone());
        let theme = theme_id.as_ref().and_then(|id| {
            self.look_themes
                .iter()
                .find(|(held, _)| held == id)
                .map(|(_, theme)| theme.clone())
        });
        let Some(screen) = &mut self.screen else {
            return Err("the audience screen isn't open".to_owned());
        };
        let held = screen.renderer.stream_theme();
        if let Some(theme) = theme.clone() {
            screen.renderer.set_stream(Some(theme));
        }
        let draw = if theme.is_some() {
            Draw::Feed(layers, Some(MovingScreen::Stream))
        } else {
            Draw::Feed(layers, None)
        };
        let captured = screen
            .renderer
            .capture(draw, None, named, width)
            .map_err(|e| format!("{e:#}"));
        screen.renderer.set_stream(held);
        captured
    }

    /// Takes a message's new words only while it still shows `was`, so a message cleared or
    /// shown again since they were filled stays as it was put.
    fn retext(&mut self, was: &SlideText, shown: ShownMessage) {
        if self
            .state
            .message
            .as_ref()
            .is_some_and(|now| now.message == shown.message && now.text == *was)
        {
            self.set_message(Some(shown), false);
        }
    }

    /// Changes a live timer item's words as it counts, with no transition, unless something else
    /// went live meanwhile. Frozen screens keep what they show.
    fn recount(&mut self, was: &Live, now: Live) {
        if self.state.live != *was {
            return;
        }
        self.state.live = now;
        if self.held.is_some() {
            return;
        }
        if let Some(screen) = &mut self.screen
            && let Some(scene) = &self.shown
        {
            screen.renderer.lay_out_words(&self.state.live, scene);
        }
        self.redraw();
    }

    /// Puts up, changes or takes down the message; `put` says the operator did it, so it
    /// dissolves, where a timer's words filled in again each second must not.
    fn set_message(&mut self, shown: Option<ShownMessage>, put: bool) {
        let look = self.drawn();
        let fading = put && !self.cut && (shown.is_some() || self.state.message.is_some());
        self.state.message = shown;
        if let Some(screen) = &mut self.screen {
            if fading {
                screen
                    .renderer
                    .overlays_changing(look, self.state.screens.transitions, None);
            }
            let text = self.state.message.as_ref().map(|shown| shown.text.as_str());
            screen.renderer.set_message(text);
        }
        self.redraw();
    }

    fn lower_third(
        &mut self,
        shown: Option<&(ShowLowerThird, Theme)>,
        ticket: &Ticket,
        reply: oneshot::Sender<State>,
    ) {
        if !ticket.take() {
            return;
        }
        let look = self.drawn();
        let fading = !self.cut && (shown.is_some() || self.state.lower_third.is_some());
        self.state.lower_third = shown.map(|shown| shown.0.clone());
        if let Some(screen) = &mut self.screen {
            if fading {
                screen
                    .renderer
                    .overlays_changing(look, self.state.screens.transitions, None);
            }
            screen
                .renderer
                .set_lower_third(shown.map(|(shown, theme)| (shown, theme)));
        }
        self.redraw();
        let _ = reply.send(self.snapshot());
    }

    fn set_outputs(&mut self, fits: &[(OutputName, OutputFit, Option<Picture>); 4]) {
        if let Some(screen) = &mut self.screen {
            for (output, fit, wall) in fits {
                screen.renderer.set_output(*output, fit, wall.as_ref());
            }
        }
        self.redraw();
    }

    /// Shows a video wall's frame if its session is still the one playing there.
    fn wall_frame(&mut self, output: OutputName, session: u64, picture: &Picture) {
        if self
            .walls
            .as_ref()
            .is_some_and(|walls| walls.on_screen(output, session))
            && let Some(screen) = &mut self.screen
        {
            screen.renderer.wall_frame(output, picture);
            self.redraw();
        }
    }

    fn show_picture(&mut self, picture: Picture) {
        slow_screen();
        if let Some(held) = &mut self.held {
            held.frame = Some(picture);
            return;
        }
        if let Some(screen) = &mut self.screen {
            screen.renderer.show_picture(&picture);
        }
        self.redraw();
        if self.state.backdrop().is_some() {
            self.behind = Some(picture);
        }
    }

    /// The state with each started timer read now.
    fn snapshot(&self) -> State {
        State {
            timers: self
                .clocks
                .readings(Instant::now(), &jiff::ZonedDateTime::now()),
            video: self.state.video.map(|video| Playback {
                looping: self.looping.on.load(Ordering::Acquire),
                soft_loop: self.looping.soft.load(Ordering::Acquire),
                ..video
            }),
            sound: self.levels.reading(),
            ..self.state.clone()
        }
    }

    fn on_screen(&self, session: u64) -> bool {
        let input = matches!(
            self.state.live,
            Live::Cue {
                slide: Slide::Input { .. },
                ..
            }
        );
        (self.state.video.is_some() || input || self.state.backdrop().is_some())
            && self.video.load(Ordering::Acquire) == session
    }

    fn playback(&mut self, playing: Option<bool>, rewind: Rewind, reply: oneshot::Sender<State>) {
        if let Some(video) = &mut self.state.video {
            if let Some(playing) = playing {
                video.playing = playing;
            }
            match rewind {
                Rewind::Hold => {}
                Rewind::To(position_ms) => video.position_ms = position_ms,
                Rewind::ToStart(first, start_ms) => {
                    video.position_ms = start_ms;
                    if let Some(first) = first {
                        self.show_picture(first);
                    }
                }
            }
        }
        let _ = reply.send(self.snapshot());
    }

    fn identify(&mut self, names: Option<Names>, number: u64, reply: oneshot::Sender<()>) {
        match names {
            Some(names) => self.naming = Some((number, names)),
            None if self.naming.as_ref().is_some_and(|(up, _)| *up == number) => {
                self.naming = None;
            }
            None => return,
        }
        self.redraw();
        let _ = reply.send(());
    }
}

impl App {
    /// The look as the screens draw it now.
    fn drawn(&self) -> Look {
        let look = self.state.screens.look;
        let held = self.held.as_ref();
        let held = held.map_or_else(WordsCleared::default, |held| held.words_cleared);
        Look {
            words_cleared: look.words_cleared.or(held),
            ..look
        }
        .drawn()
    }

    /// Draws every screen and output again as things stand.
    fn redraw(&mut self) {
        let look = self.drawn();
        let extra = &self.state.screens.audience_screens;
        if extra.len() >= 2 {
            let mut keys: Vec<_> = extra
                .iter()
                .map(|screen| (screen.layers, screen.theme.clone()))
                .collect();
            keys.sort_by(|a, b| format!("{a:?}").cmp(&format!("{b:?}")));
            keys.dedup();
            tracing::info!("drew {} picture for {} screens", keys.len(), extra.len());
        }
        if let Some(screen) = &mut self.screen {
            screen.redraw(
                &self.decklink,
                &self.ndi,
                look,
                self.state.screens.patterns,
                self.naming.as_ref().map(|(_, names)| names),
            );
        }
    }

    fn macro_stopped(&mut self, r#macro: MacroId, detail: String) {
        let before = self.state.macro_stopped.as_ref().map_or(0, |was| was.count);
        self.state.macro_stopped = Some(MacroStopped {
            r#macro,
            detail,
            count: before.saturating_add(1),
        });
    }

    fn show_stage_view(&mut self, stage: StageScreen, view: StageView) {
        if self.stage_view.of(stage).as_ref() == Some(&view) {
            return;
        }
        tracing::debug!(screen = stage.as_str(), words = ?view.current, "stage view taken");
        *self.stage_view.of_mut(stage) = Some(view);
        if let Some(window) = self
            .screen
            .as_ref()
            .and_then(|it| it.stages.of(stage).as_ref())
        {
            window.request_redraw();
        }
    }

    /// Steps or clears the screens for a key pressed in an output's window, as the operator app
    /// does, so a click on an output doesn't take the keys and the clicker away.
    fn press(&mut self, key: &KeyEvent) {
        let Key::Named(named) = &key.logical_key else {
            return;
        };
        if key.state != ElementState::Pressed || key.repeat {
            return;
        }
        let escaped = self.escaped.take();
        let all = LiveCmd::Clear(Clear {
            layers: Some(ClearLayers::All(AllLayers::All)),
        });
        let command = match named {
            NamedKey::ArrowRight | NamedKey::PageDown | NamedKey::Space => {
                LiveCmd::Next(Next::default())
            }
            NamedKey::ArrowLeft | NamedKey::PageUp => LiveCmd::Back(Back::default()),
            NamedKey::F1 => all,
            NamedKey::Escape if escaped.is_some_and(|at| at.elapsed() < ESCAPE_TWICE) => all,
            NamedKey::Escape => {
                self.escaped = Some(Instant::now());
                return;
            }
            _ => return,
        };
        if let Some(presses) = &self.presses {
            let _ = presses.send(command);
        }
    }

    /// Takes one screen off the displays, as closing its window does.
    fn turn_off(&mut self, event_loop: &ActiveEventLoop, screen: DisplayScreen) {
        let off = DisplayChoice {
            screen,
            placement: Placement::Off,
        };
        if let Err((_, detail)) = self.choose_display(event_loop, Some(off)) {
            tracing::warn!(?screen, "couldn't take a screen off: {detail}");
        }
    }

    /// The stream screen's window: closing it takes the stream screen off the displays.
    fn stream_event(&mut self, event_loop: &ActiveEventLoop, event: &WindowEvent) {
        let look = self.drawn();
        let Some(screen) = &mut self.screen else {
            return;
        };
        match event {
            WindowEvent::CloseRequested => {
                self.turn_off(event_loop, DisplayScreen::Stream);
            }
            WindowEvent::Resized(size) => {
                screen
                    .renderer
                    .resize(OnWindow::Stream, size.width, size.height);
                if let Some(window) = &screen.stream {
                    window.request_redraw();
                }
            }
            WindowEvent::RedrawRequested => {
                let named = self.naming.is_some().then_some(STREAM);
                if let Err(error) = screen.renderer.present(
                    OnWindow::Stream,
                    Draw::Feed(look.stream, Some(MovingScreen::Stream)),
                    self.state.screens.patterns.stream,
                    named,
                ) {
                    tracing::warn!(%error, "couldn't present a stream frame");
                }
            }
            _ => {}
        }
    }

    /// A stage screen's window: closing it takes that stage screen off the displays.
    fn stage_event(
        &mut self,
        event_loop: &ActiveEventLoop,
        stage: StageScreen,
        event: &WindowEvent,
    ) {
        let look = self.drawn();
        let Some(screen) = &mut self.screen else {
            return;
        };
        match event {
            WindowEvent::CloseRequested => {
                let screen = match stage {
                    StageScreen::Stage => DisplayScreen::Stage,
                    StageScreen::StageTwo => DisplayScreen::StageTwo,
                };
                self.turn_off(event_loop, screen);
            }
            WindowEvent::Resized(size) => {
                screen
                    .renderer
                    .resize(OnWindow::Stage(stage), size.width, size.height);
                if let Some(window) = screen.stages.of(stage) {
                    window.request_redraw();
                }
            }
            WindowEvent::RedrawRequested => {
                let Some(view) = self.stage_view.of(stage) else {
                    return;
                };
                let named = self.naming.is_some().then_some(stage_name(stage));
                if let Err(error) = screen.renderer.present(
                    OnWindow::Stage(stage),
                    stage_draw(look, view),
                    self.state.screens.patterns.on(ScreenName::Stage),
                    named,
                ) {
                    tracing::warn!(%error, "couldn't present a stage frame");
                }
            }
            _ => {}
        }
    }
}

impl Screen {
    /// Draws window `id` again at once, as when macOS says it can be seen again.
    fn redraw_window(&self, id: WindowId) {
        if let Some(window) = self
            .window
            .iter()
            .chain(self.stream.iter())
            .chain(self.stages.iter().flatten())
            .find(|window| window.id() == id)
        {
            window.request_redraw();
        }
    }

    /// Draws the change in the window, if there is one, and on each DeckLink output that runs:
    /// the audience screen, and the Words Overlay keyed from the stream screen's words.
    fn redraw(
        &mut self,
        decklink: &Feed,
        ndi: &Ndi,
        look: Look,
        patterns: Patterns,
        naming: Option<&Names>,
    ) {
        self.redraw_windows();
        self.send(decklink, ndi, look, patterns, naming);
    }

    fn redraw_windows(&mut self) {
        let stages = StageScreen::ALL
            .into_iter()
            .filter_map(|stage| Some((self.stages.of(stage).as_ref()?, OnWindow::Stage(stage))));
        let windows = self
            .window
            .iter()
            .map(|window| (window, OnWindow::Audience))
            .chain(self.stream.iter().map(|window| (window, OnWindow::Stream)))
            .chain(stages);
        for (window, on) in windows {
            if self.renderer.wants_frame(on) {
                window.request_redraw();
            }
        }
    }

    /// Draws the change for each output that isn't a window, and the recording.
    fn send(
        &mut self,
        decklink: &Feed,
        ndi: &Ndi,
        look: Look,
        patterns: Patterns,
        naming: Option<&Names>,
    ) {
        self.renderer.card = decklink.size(Role::Audience);
        let mut drawn = DrawnFrames::default();
        self.send_decklink(decklink, look, patterns, naming, &mut drawn);
        self.send_ndi(ndi, look, patterns, naming, &mut drawn);
        self.record(look, patterns, &mut drawn);
    }

    fn send_decklink(
        &mut self,
        decklink: &Feed,
        look: Look,
        patterns: Patterns,
        naming: Option<&Names>,
        drawn: &mut DrawnFrames,
    ) {
        for role in Role::ALL {
            let Some((width, height)) = decklink.size(role) else {
                continue;
            };
            let label = naming.and_then(|it| it.decklink(role));
            let named = label.as_deref();
            let frame = match (role, patterns.audience, patterns.stream) {
                (Role::Audience, Some(pattern), _) | (Role::Overlay, _, Some(pattern)) => {
                    Ok(pattern_bgra(pattern, width, height))
                }
                (Role::Audience, None, _) => drawn.feed(
                    &mut self.renderer,
                    (width, height),
                    look.audience,
                    MovingScreen::Audience,
                    OutputName::Decklink,
                    named,
                ),
                (Role::Overlay, _, None) => drawn.overlay(
                    &mut self.renderer,
                    (width, height),
                    look.stream,
                    OutputName::Decklink,
                    named,
                ),
            };
            match frame {
                Ok(bgra) => decklink.send(
                    role,
                    Frame {
                        bgra,
                        width,
                        height,
                    },
                ),
                Err(error) => tracing::warn!(%error, "couldn't draw a frame for DeckLink"),
            }
        }
    }

    fn send_ndi(
        &mut self,
        ndi: &Ndi,
        look: Look,
        patterns: Patterns,
        naming: Option<&Names>,
        drawn: &mut DrawnFrames,
    ) {
        for feed in ndi.wanted() {
            let (width, height) = crate::render::canvas();
            let label = naming.and_then(|it| it.ndi(feed));
            let named = label.as_deref();
            let pattern = match feed {
                NdiFeed::Audience => patterns.audience,
                NdiFeed::Stream | NdiFeed::Overlay => patterns.stream,
            };
            let frame = match (feed, pattern) {
                (_, Some(pattern)) => Ok(pattern_bgra(pattern, width, height)),
                (NdiFeed::Audience, None) => drawn.feed(
                    &mut self.renderer,
                    (width, height),
                    look.audience,
                    MovingScreen::Audience,
                    OutputName::Ndi,
                    named,
                ),
                (NdiFeed::Stream, None) => drawn.feed(
                    &mut self.renderer,
                    (width, height),
                    look.stream,
                    MovingScreen::Stream,
                    OutputName::Ndi,
                    named,
                ),
                (NdiFeed::Overlay, None) => drawn.overlay(
                    &mut self.renderer,
                    (width, height),
                    look.stream,
                    OutputName::Ndi,
                    named,
                ),
            };
            let straight = frame.map(|bgra| match feed {
                NdiFeed::Overlay => straighten(bgra),
                NdiFeed::Audience | NdiFeed::Stream => bgra,
            });
            match straight {
                Ok(bgra) => ndi.send(
                    feed,
                    crate::ndi::Frame {
                        bgra,
                        width,
                        height,
                    },
                ),
                Err(error) => tracing::warn!(%error, "couldn't draw a frame for NDI"),
            }
        }
    }

    /// Draws the screens the recording and the stream take, while either is going.
    fn record(&mut self, look: Look, patterns: Patterns, drawn: &mut DrawnFrames) {
        let Some(taps) = self.taps.clone() else {
            return;
        };
        for (feed, size) in taps.wanted() {
            self.record_one(&taps, feed, size, look, patterns, drawn);
        }
    }

    /// Draws `feed` whole at `size`, which a recording or stream keeps until it ends, whatever
    /// shape the canvas has taken since it started.
    fn record_one(
        &mut self,
        taps: &crate::stream::Taps,
        feed: RecordFeed,
        size: (u32, u32),
        look: Look,
        patterns: Patterns,
        drawn: &mut DrawnFrames,
    ) {
        let (width, height) = size;
        let (pattern, look, moving) = match feed {
            RecordFeed::Audience => (patterns.audience, look.audience, MovingScreen::Audience),
            RecordFeed::Stream => (patterns.stream, look.stream, MovingScreen::Stream),
        };
        let frame = match pattern {
            Some(pattern) => Ok(pattern_bgra(pattern, width, height)),
            None => drawn.feed(
                &mut self.renderer,
                (width, height),
                look,
                moving,
                OutputName::Ndi,
                None,
            ),
        };
        match frame {
            Ok(bgra) => taps.send(feed, bgra, size),
            Err(error) => tracing::warn!(%error, "couldn't draw a frame to record"),
        }
    }
}

/// One offscreen draw reused for every output that wants the same picture this tick.
#[derive(Debug, Default)]
struct DrawnFrames {
    frames: Vec<(DrawnKey, Vec<u8>)>,
}

#[derive(Debug, PartialEq, Eq)]
struct DrawnKey {
    width: u32,
    height: u32,
    keyed: bool,
    layers: Layers,
    screen: Option<MovingScreen>,
    output: OutputName,
    name: Option<String>,
}

impl DrawnFrames {
    fn feed(
        &mut self,
        renderer: &mut Renderer,
        (width, height): (u32, u32),
        layers: Layers,
        screen: MovingScreen,
        output: OutputName,
        name: Option<&str>,
    ) -> Result<Vec<u8>> {
        self.take(
            renderer,
            DrawnKey {
                width,
                height,
                keyed: false,
                layers,
                screen: Some(screen),
                output,
                name: name.map(str::to_owned),
            },
        )
    }

    fn overlay(
        &mut self,
        renderer: &mut Renderer,
        (width, height): (u32, u32),
        layers: Layers,
        output: OutputName,
        name: Option<&str>,
    ) -> Result<Vec<u8>> {
        self.take(
            renderer,
            DrawnKey {
                width,
                height,
                keyed: true,
                layers,
                screen: None,
                output,
                name: name.map(str::to_owned),
            },
        )
    }

    fn take(&mut self, renderer: &mut Renderer, key: DrawnKey) -> Result<Vec<u8>> {
        if let Some((_, bgra)) = self.frames.iter().find(|(held, _)| held == &key) {
            return Ok(bgra.clone());
        }
        let bgra = if key.keyed {
            renderer.capture_overlay(
                key.width,
                key.height,
                key.layers,
                key.output,
                key.name.as_deref(),
            )?
        } else if let Some(screen) = key.screen {
            renderer.capture_bgra(
                key.width,
                key.height,
                key.layers,
                screen,
                key.output,
                key.name.as_deref(),
            )?
        } else {
            anyhow::bail!("a feed capture names its screen");
        };
        self.frames.push((key, bgra.clone()));
        Ok(bgra)
    }
}

impl App {
    /// Notes how far the live video is, if `session` is the one up. Whether it is.
    fn video_at(&mut self, session: u64, position_ms: u64) -> bool {
        let up = self.on_screen(session);
        if up && let Some(video) = &mut self.state.video {
            video.position_ms = position_ms;
        }
        up
    }

    fn video_ended(&mut self) {
        if let Some(video) = &mut self.state.video {
            video.playing = false;
        } else if matches!(
            self.state.live,
            Live::Cue {
                slide: Slide::Input { .. },
                ..
            }
        ) {
            tracing::warn!("the live input stopped sending, so it's taken off the screens");
            self.input_gone(self.state.live.show_cue());
        }
    }

    fn input_failed(&mut self, ticket: &Ticket, reply: oneshot::Sender<State>) {
        if ticket.take() {
            let returning = self.returning.take();
            self.input_gone(returning);
            let _ = reply.send(self.snapshot());
        }
    }

    /// Takes the live input off the screens, and puts `lost` back up once it sends again.
    fn input_gone(&mut self, lost: Option<ShowCue>) {
        self.apply(Live::Nothing, Scene::default());
        self.state.lost_input = lost;
    }
}

impl ApplicationHandler<UserEvent> for App {
    fn about_to_wait(&mut self, event_loop: &ActiveEventLoop) {
        let watching = self.screen.is_some() && self.watches_displays();
        if watching && Instant::now() >= self.next_look {
            self.place(event_loop);
            self.settle();
        }
        self.stay_awake();
        let Some(screen) = &mut self.screen else {
            return;
        };
        let (due, next) = match screen.renderer.again() {
            Ok(again) => again,
            Err(error) => {
                tracing::error!(%error, "the screens can't be drawn, so the engine ends to start afresh");
                self.failure = Some(error);
                event_loop.exit();
                return;
            }
        };
        if due {
            self.redraw();
        }
        let look = watching.then_some(self.next_look);
        let look = look.into_iter().chain(next).min();
        let drawn = self.drawn();
        let Some(screen) = &mut self.screen else {
            return;
        };
        if screen.renderer.moving() {
            screen.redraw_windows();
            let ndi = (!self.ndi.wanted().is_empty()).then_some(NDI_FRAME);
            let every = [self.decklink.every(), ndi]
                .into_iter()
                .flatten()
                .fold(TRANSITION_FRAME, Duration::min);
            let now = Instant::now();
            if now >= self.next_frame || screen.renderer.still() {
                self.next_frame = (self.next_frame + every).max(now);
                screen.send(
                    &self.decklink,
                    &self.ndi,
                    drawn,
                    self.state.screens.patterns,
                    self.naming.as_ref().map(|(_, names)| names),
                );
            }
            let frame = self.next_frame;
            event_loop.set_control_flow(ControlFlow::WaitUntil(
                look.map_or(frame, |at| at.min(frame)),
            ));
        } else {
            event_loop.set_control_flow(look.map_or(ControlFlow::Wait, ControlFlow::WaitUntil));
        }
    }

    fn resumed(&mut self, event_loop: &ActiveEventLoop) {
        if self.screen.is_some() {
            return;
        }
        if let Err(error) = self.open_screen(event_loop) {
            tracing::error!(%error, "couldn't open the audience screen");
            self.failure = Some(error);
            event_loop.exit();
            return;
        }
        tracing::info!(window = self.audience_window, "audience screen ready");
        self.place(event_loop);
        self.redraw();
        if let Some(ready) = self.ready.take() {
            let _ = ready.send(());
        }
    }

    fn window_event(&mut self, event_loop: &ActiveEventLoop, id: WindowId, event: WindowEvent) {
        if matches!(event, WindowEvent::Moved(_)) && self.watches_displays() {
            self.place(event_loop);
            return;
        }
        let look = self.drawn();
        let Some(screen) = &mut self.screen else {
            return;
        };
        if let WindowEvent::KeyboardInput {
            event,
            is_synthetic: false,
            ..
        } = &event
        {
            self.press(event);
            return;
        }
        if matches!(event, WindowEvent::Occluded(false)) {
            screen.redraw_window(id);
            return;
        }
        if screen
            .stream
            .as_ref()
            .is_some_and(|window| window.id() == id)
        {
            self.stream_event(event_loop, &event);
            return;
        }
        let stage = StageScreen::ALL.into_iter().find(|stage| {
            screen
                .stages
                .of(*stage)
                .as_ref()
                .is_some_and(|window| window.id() == id)
        });
        if let Some(stage) = stage {
            self.stage_event(event_loop, stage, &event);
            return;
        }
        match event {
            WindowEvent::CloseRequested => self.turn_off(event_loop, DisplayScreen::Audience),
            WindowEvent::Resized(size) => {
                screen
                    .renderer
                    .resize(OnWindow::Audience, size.width, size.height);
                if let Some(window) = &screen.window {
                    window.request_redraw();
                }
            }
            WindowEvent::RedrawRequested => {
                let named = self.naming.is_some().then_some(AUDIENCE);
                if let Err(error) = screen.renderer.present(
                    OnWindow::Audience,
                    Draw::Feed(look.audience, Some(MovingScreen::Audience)),
                    self.state.screens.patterns.audience,
                    named,
                ) {
                    tracing::warn!(%error, "couldn't present a frame");
                }
            }
            _ => {}
        }
    }

    fn user_event(&mut self, event_loop: &ActiveEventLoop, event: UserEvent) {
        let on_stage = event.changes_stage();
        match event {
            UserEvent::Show(live, scene, ticket, reply) => {
                if ticket.take() {
                    self.apply(live, scene);
                    let _ = reply.send(self.snapshot());
                } else {
                    tracing::warn!("skipped a command its caller had already given up on");
                }
            }
            UserEvent::InputFailed(ticket, reply) => self.input_failed(&ticket, reply),
            UserEvent::Message(shown, ticket, reply) => {
                if ticket.take() {
                    self.set_message(shown, true);
                    let _ = reply.send(self.snapshot());
                }
            }
            UserEvent::LowerThird(up, at, reply) => self.lower_third(up.as_deref(), &at, reply),
            UserEvent::Screens(op, ticket, reply) => {
                if ticket.take() {
                    self.change_screens(op);
                    let _ = reply.send(self.snapshot());
                }
            }
            UserEvent::Timer(op, ticket, reply) => {
                if ticket.take() {
                    let now = Instant::now();
                    let outcome = self.clocks.run(op, now, &jiff::ZonedDateTime::now());
                    let _ = reply.send((outcome, self.snapshot()));
                }
            }
            UserEvent::Landed(place) => self.state.landed = Some(place),
            UserEvent::MacroStopped(id, detail) => self.macro_stopped(id, detail),
            UserEvent::State(reply) => {
                let _ = reply.send(self.snapshot());
            }
            UserEvent::Playback(playing, rewind, reply) => self.playback(playing, rewind, reply),
            UserEvent::VideoFrame(session, picture, position_ms, _sent) => {
                if self.video_at(session, position_ms) {
                    self.show_picture(picture);
                }
            }
            UserEvent::VideoAt(session, position_ms) => {
                self.video_at(session, position_ms);
            }
            UserEvent::Rescale(media, scaling, page) => self.rescale(&media, scaling, page),
            UserEvent::Showing(media, reply) => {
                let _ = reply.send(self.showing(&media));
            }
            UserEvent::Turned(turned) => self.turned(*turned),
            UserEvent::VideoLooped(session) => {
                let look = self.drawn();
                if self.on_screen(session)
                    && self.held.is_none()
                    && !self.cut
                    && let Some(screen) = &mut self.screen
                {
                    screen.renderer.soften(look);
                }
            }
            UserEvent::VideoEnded(session) if !self.on_screen(session) => {}
            UserEvent::VideoEnded(_) => self.video_ended(),
            UserEvent::Preview(live, scene, ticket, reply) => {
                if ticket.take() {
                    let _ = reply.send(self.preview(&live, &scene));
                }
            }
            UserEvent::Frame(shot, width, reply) => {
                let _ = reply.send(self.capture(&shot, width));
            }
            UserEvent::AudienceScreen(op, reply) => {
                let _ = reply.send(self.audience_screen(event_loop, op));
            }
            UserEvent::LookThemes(themes) => {
                self.look_themes = themes;
            }
            UserEvent::Identify(names, number, reply) => self.identify(names, number, reply),
            UserEvent::Displays(choice, reply) => {
                let _ = reply.send(self.choose_display(event_loop, choice));
            }
            UserEvent::DeckLinkStarted | UserEvent::NdiChosen | UserEvent::Record => self.redraw(),
            UserEvent::StageView(stage, view) => self.show_stage_view(stage, *view),
            UserEvent::Retext(was, shown) => self.retext(&was, shown),
            UserEvent::Recount(change) => self.recount(&change.0, change.1),
            UserEvent::StreamTheme(theme) => {
                if let Some(screen) = &mut self.screen {
                    screen.renderer.set_stream(theme.map(|theme| *theme));
                }
                self.redraw();
            }
            UserEvent::WallFrame(output, session, picture, _sent) => {
                self.wall_frame(output, session, &picture);
            }
            UserEvent::Outputs(fits) => self.set_outputs(&fits),
            UserEvent::Shutdown => event_loop.exit(),
            UserEvent::Fail(error) => {
                self.failure = Some(error);
                event_loop.exit();
            }
        }
        if on_stage {
            self.staging.changed.notify_one();
        }
    }
}

fn apply_screen_look(screens: &mut livepresenter_api::screens::Screens, change: &SetLook) {
    if let Some(extra) = &change.audience_screens {
        for screen in extra {
            if let Some(held) = screens
                .audience_screens
                .iter_mut()
                .find(|held| held.id == screen.id)
            {
                held.layers = screen.layers;
                held.theme.clone_from(&screen.theme);
                held.name = screen.name.clone();
            }
        }
    }
    if change.audience_theme.is_some() {
        screens.audience_theme.clone_from(&change.audience_theme);
    }
    if change.stream_theme.is_some() {
        screens.stream_theme.clone_from(&change.stream_theme);
    }
}

/// What the stage screen draws of `view`, as its look says.
fn stage_draw(look: Look, view: &StageView) -> Draw<'_> {
    match look.stage {
        StageShows::Slides | StageShows::Chords | StageShows::Notes => Draw::Stage(view),
        StageShows::Audience => Draw::Feed(look.audience, None),
        StageShows::Blank => Draw::Feed(
            Layers {
                slide: false,
                media: false,
                message: false,
                props: false,
                lower_third: false,
                announcements: false,
            },
            None,
        ),
    }
}

/// Each screen's transition as the live item moves it: the item's own, when it asks for one, on
/// every moving screen in place of each screen's, and Clear's own when nothing comes next.
fn moved_by(transitions: Transitions, live: &Live) -> Transitions {
    let both = match live {
        Live::Cue {
            slide:
                Slide::Text {
                    transition: Some(own),
                    ..
                },
            ..
        } => Some(*own),
        Live::Cue { cue, .. } => cue.transition(),
        Live::Nothing => Some(transitions.clear),
        Live::Text { .. } => None,
    };
    both.map_or(transitions, |transition| Transitions {
        audience: transition,
        stream: transition,
        ..transitions
    })
}

/// Puts a turned item's picture behind the live words, and its layout's boxes, on the screens.
fn take_turned(
    renderer: &mut Renderer,
    live: &Live,
    shown: &mut Option<Scene>,
    background: Option<&Picture>,
    placed: Option<Placed>,
) {
    if let Some(picture) = background {
        renderer.show_picture(picture);
    }
    if let Some(placed) = placed
        && let Some(shown) = shown
    {
        shown.placed = Some(placed);
        renderer.lay_out_words(live, shown);
    }
}
