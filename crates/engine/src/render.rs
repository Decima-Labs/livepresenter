mod fade;
mod faults;
mod fit;
mod levels;
mod lower;
mod mask;
mod pattern;
mod placed;
mod trouble;

use std::sync::atomic::{AtomicU32, Ordering};
use std::sync::{Arc, OnceLock};
use std::time::Instant;

use anyhow::{Context, Result, anyhow, bail, ensure};
use glyphon::cosmic_text::skrifa::{self, MetadataProvider as _};
use glyphon::{
    Attrs, Buffer, Cache, Color, Family, FontSystem, Metrics, Resolution, Shaping, SwashCache,
    TextArea, TextAtlas, TextBounds, TextRenderer, Viewport, Weight,
};
use livepresenter_api::Live;
use livepresenter_api::SlideText;
use livepresenter_api::layouts::{BoxStyle, Content, Frame};
use livepresenter_api::library::{MediaId, Scaling, Slide};
use livepresenter_api::props::{Corner, PropPlace, ShownProp};
use livepresenter_api::screens::{
    Languages, Layers, Look, MovingScreen, NoteText, OutputFit, OutputName, Pattern, StageShows,
    Transition, TransitionKind, TransitionMs, Transitions,
};
use livepresenter_api::stage::{PerStage, StageScreen, StageView};
use livepresenter_api::stage_layouts::{PreviewScreen, StageBoxes, StageFit, StagePart as Part};

/// How long a soft loop dissolves into the video's first frame.
const SOFT_LOOP_MS: u16 = 400;
use livepresenter_api::theme::{
    Align, CANVAS_HEIGHT, CANVAS_WIDTH, FontSize, LINE_SPACING, Position, Rgb, TextStyle, Theme,
    canvas_width_for,
};
use winit::window::Window;

use fade::{FULL, Fade};
pub use levels::Levels;
pub use placed::Placed;
use placed::TextBox;
use trouble::Trouble;

/// What a Mac's window surface offers first, so headless frames match windowed ones.
const OFFSCREEN_FORMAT: wgpu::TextureFormat = wgpu::TextureFormat::Bgra8UnormSrgb;
const BLANK: Rgb = Rgb([0, 0, 0]);
/// The starter theme whose text style the Words Overlay uses until a stream theme is chosen, so
/// a stream's lower third stays put whatever theme the audience screen has.
const OVERLAY_THEME: &str = "lower-third";
/// A message sits in a band along the bottom of the screen, dark enough to read over any slide.
const BAND: [u8; 4] = [16, 18, 24, 224];
const MESSAGE_SIZE: f32 = 52.0;
const MESSAGE_PAD: f32 = 28.0;
/// A long message shrinks to this size before it loses lines, so the live words stay readable
/// above a band that never takes more than a quarter of the screen.
const MESSAGE_MIN_SIZE: f32 = 28.0;
/// A two-line message, such as a name over a title, sets its second line this much smaller.
const MESSAGE_SECOND: f32 = 0.7;
/// Identify puts an output's name in a band across the middle, over whatever it shows.
const NAME_SIZE: f32 = 80.0;
/// A song's copyright line: small, centred, this far above the bottom edge of the canvas.
const COPYRIGHT_SIZE: u16 = 30;
const COPYRIGHT_GAP: f32 = 28.0;
const NAME_BAND: [f32; 4] = [-1.0, 0.2, 1.0, -0.2];
/// The stage screen keeps a 16:9 canvas whatever the audience display's shape.
const STAGE_SIZE: (u32, u32) = (CANVAS_WIDTH, CANVAS_HEIGHT);
/// DeckLink and NDI refuse a frame larger than this; a bigger capture would also ask the GPU
/// for a buffer a 32-bit row size can't describe.
const CAPTURE_MAX_WIDTH: u32 = 8192;
const CAPTURE_MAX_HEIGHT: u32 = 4320;
const STAGE_MARGIN: f32 = 60.0;
const STAGE_CORNER: f32 = 72.0;
const STAGE_WORDS: f32 = 80.0;
const STAGE_NEXT: f32 = 48.0;
const STAGE_MESSAGE_SIZE: f32 = 64.0;
const STAGE_WORDS_TOP: f32 = 180.0;
const STAGE_NEXT_TOP: f32 = 760.0;
const STAGE_GAP: f32 = 20.0;
/// The small copy of a live page drawn above its speaker notes: left, top, width and height.
const STAGE_PAGE: [f32; 4] = [STAGE_MARGIN, STAGE_WORDS_TOP, 640.0, 360.0];
const STAGE_NOTES_TOP: f32 = STAGE_PAGE[1] + STAGE_PAGE[3] + 2.0 * STAGE_GAP;
const STAGE_LIGHT: [u8; 3] = [255, 255, 255];
const STAGE_TIMER: [u8; 3] = [255, 196, 64];
const STAGE_OVER: [u8; 3] = [255, 80, 64];
const STAGE_DIM: [u8; 3] = [140, 146, 160];
const STAGE_CHORD: [u8; 3] = [120, 200, 255];
const STAGE_MESSAGE: [u8; 3] = [110, 231, 140];
/// A chord is drawn at this share of the words' size, small enough to sit in the gap above them.
const CHORD_SCALE: f32 = 0.6;
/// The smallest a stage layout's box shrinks its text, so a crowded box still reads from the stage.
const STAGE_SMALLEST: f32 = 24.0;
pub(crate) const SANS: &str = "Mona Sans";
const SERIF: &str = "Source Serif 4";
const MONOSPACE: &str = "DM Mono";
/// Each family carries the faces bold and italic ask for, because a family missing the face asked
/// for is passed over for a system font, or drawn as a slanted upright, and the words would show
/// in another family. Mona Sans is variable; DM Mono has no bold, so its bold is Medium (see
/// [`bold`]).
const FONTS: [&[u8]; 7] = [
    include_bytes!("../fonts/MonaSans.ttf"),
    include_bytes!("../fonts/SourceSerif4-Regular.ttf"),
    include_bytes!("../fonts/SourceSerif4-Bold.ttf"),
    include_bytes!("../fonts/SourceSerif4-It.ttf"),
    include_bytes!("../fonts/DMMono-Regular.ttf"),
    include_bytes!("../fonts/DMMono-Medium.ttf"),
    include_bytes!("../fonts/DMMono-Italic.ttf"),
];

/// The weight nearest bold that `family` has, as words in one it lacks show in another family.
fn bold(fs: &FontSystem, family: &str) -> Weight {
    let any_weight = |data: &[u8], index| {
        let font = skrifa::FontRef::from_index(data, index).ok()?;
        font.axes().get_by_tag(skrifa::Tag::new(b"wght"))
    };
    let faces = fs.db().faces();
    faces
        .filter(|face| face.families.iter().any(|(name, _)| name == family))
        .map(|face| match fs.db().with_face_data(face.id, any_weight) {
            Some(Some(axis)) if axis.max_value() >= f32::from(Weight::BOLD.0) => Weight::BOLD,
            _ => face.weight,
        })
        .min_by_key(|weight| weight.0.abs_diff(Weight::BOLD.0))
        .unwrap_or(Weight::BOLD)
}

pub struct Renderer {
    device: wgpu::Device,
    trouble: Arc<Trouble>,
    queue: wgpu::Queue,
    format: wgpu::TextureFormat,
    instance: wgpu::Instance,
    adapter: wgpu::Adapter,
    window: Option<WindowTarget>,
    /// The stream screen's window, while it's on a lobby or back-wall display.
    stream_window: Option<WindowTarget>,
    /// Each stage screen's window, while it's on one of the Mac's displays.
    stages: PerStage<Option<WindowTarget>>,
    font_system: FontSystem,
    swash_cache: SwashCache,
    viewport: Viewport,
    atlas: TextAtlas,
    glyphs: TextRenderer,
    words: TextBox,
    /// A layout's fixed text, drawn with the words.
    boxes: Vec<TextBox>,
    background: Rgb,
    pages: PageDrawing,
    page: Option<Page>,
    /// A layout's shapes and pictures, drawn in order under the words.
    extras: Vec<Page>,
    /// The words in the stream's style, for the Words Overlay and a stream with its own theme.
    keyed: TextBox,
    lower_third: TextStyle,
    /// The stream theme, drawing the stream screen's words apart from the room's.
    stream: Option<Theme>,
    languages: Languages,
    /// The live words, kept to lay out again when the stream theme changes.
    keyed_text: Option<String>,
    /// The live slide's copyright line, for the stream theme to show under its words.
    credit_line: Option<String>,
    keyed_credit: Option<TextBox>,
    overlay: TextRenderer,
    message: Buffer,
    band: Option<Page>,
    /// The props above the slides, bottom to top, each with its corner and size, or None when it
    /// fills the screen.
    props: Vec<(MediaId, Page, Option<PropPlace>)>,
    lower: Option<lower::Lower>,
    lowering: TextRenderer,
    lower_text: Buffer,
    naming: TextRenderer,
    name: Buffer,
    name_band: Page,
    /// The audience and stream screens still moving to what went live last.
    fades: Vec<Fade>,
    /// The size of the audience screen's DeckLink output, while it runs.
    pub card: Option<(u32, u32)>,
    /// Each output whose picture is resized, moved or cut, or has a back wall.
    fits: Vec<fit::Fitting>,
    scaling: Scaling,
    /// The offscreen target a screen is drawn into for an output of another shape or with a fit,
    /// kept while its size holds.
    fitted: Option<LayerScratch>,
    /// The offscreen target a transition draws the next slide into, kept while its size holds.
    next_slide: Option<LayerScratch>,
    /// The texture and readback buffer a capture uses, kept while its size holds.
    capture: Option<CaptureScratch>,
    /// The last test pattern uploaded for a window, kept while the pattern and size hold.
    pattern_page: Option<(Pattern, Page)>,
    /// The last output name laid out for identify, so a still name isn't shaped again.
    named: Option<(String, u32, u32, u32, u32)>,
}

/// An offscreen colour target reused across frames of the same size.
struct LayerScratch {
    width: u32,
    height: u32,
    texture: wgpu::Texture,
}

/// A capture's render target and the buffer its pixels are read back through.
struct CaptureScratch {
    width: u32,
    height: u32,
    texture: wgpu::Texture,
    view: wgpu::TextureView,
    readback: wgpu::Buffer,
    padded_row_bytes: u32,
}

/// The picture on screen, kept so a video's next frame of the same size reuses its texture.
struct Page {
    bind: wgpu::BindGroup,
    texture: wgpu::Texture,
    place: wgpu::Buffer,
}

/// Which words a feed draws.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum Words {
    /// The live slide's, in its own theme and layout.
    Room,
    /// The stream theme's, on the stream screen.
    Stream,
    /// The stream's style alone over a clear background, for the Words Overlay.
    Keyed,
}

/// What a capture draws: a feed showing some layers of what is live, or the stage's own view.
#[derive(Debug, Clone, Copy)]
pub enum Draw<'a> {
    /// Some layers of what is live, as the moving screen named, if any, shows them part way
    /// through its transition.
    Feed(Layers, Option<MovingScreen>),
    /// The Words Overlay: the slide's words alone in the lower-third style over a clear
    /// background, so their alpha can key them over other video.
    Keyed(Layers),
    Stage(&'a StageView),
}

/// What a live slide is drawn with besides itself: the theme its words are shown in, the media
/// page it shows, and the layout that places its words.
#[derive(Debug, Default)]
pub struct Scene {
    pub look: Option<Theme>,
    pub picture: Option<Picture>,
    pub placed: Option<Placed>,
    /// How the picture fills the screen.
    pub scaling: Scaling,
    /// Where a live video starts, in milliseconds, for one set to skip its opening.
    pub start_ms: u64,
    /// The background put behind the words in place of the slide's own.
    pub background: Option<MediaId>,
}

/// A still picture to show full screen, as RGBA with 8 bits a channel.
#[derive(Debug, Clone)]
pub struct Picture {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

struct PageDrawing {
    pipeline: wgpu::RenderPipeline,
    /// Draws a mask on a keyed output, clearing what it hides so the key hides it too.
    cut: wgpu::RenderPipeline,
    /// Draws a page over whatever is there, its alpha too, so a keyed screen keeps its key.
    over: wgpu::RenderPipeline,
    layout: wgpu::BindGroupLayout,
    sampler: wgpu::Sampler,
}

/// Which window a frame goes to.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OnWindow {
    Audience,
    /// The stream screen, when it fills a lobby or back-wall display.
    Stream,
    Stage(StageScreen),
}

struct WindowTarget {
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
    /// When macOS last said the window can't be seen, as one hidden, covered or on a display that's off.
    unseen: Option<Instant>,
    /// Set while the window has had no frame ready to draw into.
    missed: Option<Missed>,
}

#[derive(Debug, Clone, Copy)]
struct Missed {
    wait: std::time::Duration,
    again: Instant,
}

/// How long a window with no frame ready first waits to be tried again. The wait doubles up to the
/// longest, as each try can hold the engine up for a second.
const MISSED_FIRST: std::time::Duration = std::time::Duration::from_millis(50);
const MISSED_MOST: std::time::Duration = std::time::Duration::from_millis(1600);

/// How long a window macOS says can't be seen waits before a moving screen tries it again, so its
/// redraws don't spin the event loop while it stays hidden.
const UNSEEN_RETRY: std::time::Duration = std::time::Duration::from_millis(500);

impl std::fmt::Debug for Renderer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Renderer")
            .field("format", &self.format)
            .field(
                "window",
                &self
                    .window
                    .as_ref()
                    .map(|w| (w.config.width, w.config.height)),
            )
            .finish_non_exhaustive()
    }
}

/// The words to draw, any words beside them and any translation of them; a layout slide draws
/// its layout with an empty words box, and a picture, video or input draws no words.
fn live_words(
    live: &Live,
    languages: Languages,
) -> (Option<&str>, Option<&SlideText>, Option<&SlideText>) {
    let (text, beside, translation) = match live {
        Live::Text { text, .. } => (Some(text.as_str()), None, None),
        Live::Cue {
            slide:
                Slide::Text {
                    text,
                    beside,
                    translation,
                    ..
                },
            ..
        } => (Some(text.as_str()), beside.as_ref(), translation.as_ref()),
        Live::Cue {
            slide: Slide::Layout { .. },
            ..
        } => (Some(""), None, None),
        Live::Cue { .. } | Live::Nothing => (None, None, None),
    };
    match (languages, translation) {
        (Languages::First, _) => (text, beside, None),
        (Languages::Second, Some(second)) => (Some(second.as_str()), beside, None),
        (_, translation) => (text, beside, translation),
    }
}

fn overlay_text() -> Result<TextStyle> {
    Ok(livepresenter_api::theme::starter_pack()
        .into_iter()
        .find(|theme| theme.id.as_str() == OVERLAY_THEME)
        .ok_or_else(|| anyhow!("the starter pack has no {OVERLAY_THEME} theme"))?
        .text)
}

impl Renderer {
    /// Draws into `window` when given; without one it renders only offscreen, for `frame`.
    pub async fn new(window: Option<Arc<Window>>) -> Result<Self> {
        let (instance, adapter, device, queue, format, window) = open_gpu(window).await?;
        let trouble = Trouble::watch(&device);
        let mut font_system = bundled_fonts();
        let cache = Cache::new(&device);
        let viewport = Viewport::new(&device, &cache);
        let mut atlas = TextAtlas::new(&device, &queue, &cache, format);
        let glyphs =
            TextRenderer::new(&mut atlas, &device, wgpu::MultisampleState::default(), None);
        let words = TextBox::new(&mut font_system);
        let overlay =
            TextRenderer::new(&mut atlas, &device, wgpu::MultisampleState::default(), None);
        let message = Buffer::new(&mut font_system, Metrics::new(16.0, 20.0));
        let lowering =
            TextRenderer::new(&mut atlas, &device, wgpu::MultisampleState::default(), None);
        let lower_text = Buffer::new(&mut font_system, Metrics::new(16.0, 20.0));
        let keyed = TextBox::new(&mut font_system);
        let lower_third = overlay_text()?;
        let pages = PageDrawing::new(&device, format);
        let naming =
            TextRenderer::new(&mut atlas, &device, wgpu::MultisampleState::default(), None);
        let name = Buffer::new(
            &mut font_system,
            Metrics::new(NAME_SIZE, NAME_SIZE * LINE_SPACING),
        );
        let name_band = pages.upload_at(
            &device,
            &queue,
            &Picture {
                width: 1,
                height: 1,
                rgba: BAND.to_vec(),
            },
            NAME_BAND,
        );
        Ok(Self {
            device,
            trouble,
            queue,
            format,
            instance,
            adapter,
            window,
            stream_window: None,
            stages: PerStage::default(),
            font_system,
            swash_cache: SwashCache::new(),
            viewport,
            atlas,
            glyphs,
            words,
            boxes: Vec::new(),
            background: BLANK,
            pages,
            page: None,
            extras: Vec::new(),
            keyed,
            lower_third,
            stream: None,
            languages: Languages::Both,
            keyed_text: None,
            credit_line: None,
            keyed_credit: None,
            overlay,
            message,
            lower: None,
            lowering,
            lower_text,
            band: None,
            props: Vec::new(),
            naming,
            name,
            name_band,
            fades: Vec::new(),
            card: None,
            fits: Vec::new(),
            scaling: Scaling::Fit,
            fitted: None,
            next_slide: None,
            capture: None,
            pattern_page: None,
            named: None,
        })
    }

    /// Sizes, moves and cuts `output`'s picture as `fit` says, over its back wall; `wall` is the
    /// wall's picture when it has one.
    pub fn set_output(&mut self, output: OutputName, fit: &OutputFit, wall: Option<&Picture>) {
        self.fits.retain(|fitting| fitting.output != output);
        if fit.is_plain() {
            return;
        }
        let picture = wall.map(|wall| self.pages.upload(&self.device, &self.queue, wall));
        self.fits.push(fit::Fitting {
            output,
            fit: fit.clone(),
            picture,
            mask: None,
        });
    }

    /// Puts a video wall's next frame behind `output`'s picture.
    pub fn wall_frame(&mut self, output: OutputName, picture: &Picture) {
        let Some(fitting) = self
            .fits
            .iter_mut()
            .find(|fitting| fitting.output == output)
        else {
            return;
        };
        match &fitting.picture {
            Some(page)
                if page.texture.width() == picture.width
                    && page.texture.height() == picture.height =>
            {
                write_picture(&self.queue, &page.texture, picture);
            }
            _ => fitting.picture = Some(self.pages.upload(&self.device, &self.queue, picture)),
        }
        self.queue.submit([]);
        let _ = self.device.poll(wgpu::PollType::Poll);
    }

    /// Lays out a message in a band along the bottom of the screen, over whatever is live; None
    /// takes it down.
    pub fn set_message(&mut self, text: Option<&str>) {
        let Some(text) = text else {
            self.band = None;
            return;
        };
        let fs = &mut self.font_system;
        let mut size = MESSAGE_SIZE;
        loop {
            self.message
                .set_metrics(Metrics::new(size, size * LINE_SPACING));
            self.message
                .set_size(Some(canvas_width() - 2.0 * MESSAGE_PAD), None);
            let plain = Attrs::new().family(Family::Name(SANS));
            let second = size * MESSAGE_SECOND;
            let spans = match text.split_once('\n') {
                Some((first, rest)) => vec![
                    (first, plain.clone().weight(Weight::BOLD)),
                    ("\n", plain.clone()),
                    (
                        rest,
                        plain
                            .clone()
                            .metrics(Metrics::new(second, second * LINE_SPACING)),
                    ),
                ],
                None => vec![(text, plain.clone())],
            };
            self.message.set_rich_text(
                spans,
                &plain,
                Shaping::Advanced,
                Some(glyphon::cosmic_text::Align::Center),
            );
            self.message.shape_until_scroll(fs, false);
            if text_height(&self.message) <= message_room() || size <= MESSAGE_MIN_SIZE {
                break;
            }
            size = (size - 4.0).max(MESSAGE_MIN_SIZE);
        }
        let height = shown_height(&self.message) + 2.0 * MESSAGE_PAD;
        let band = Picture {
            width: 1,
            height: 1,
            rgba: BAND.to_vec(),
        };
        let edge = 2.0 * height / canvas_height() - 1.0;
        self.band =
            Some(
                self.pages
                    .upload_at(&self.device, &self.queue, &band, [-1.0, edge, 1.0, -1.0]),
            );
    }

    /// Puts a picture above the slides and the props up, fitted to the screen or set in a corner;
    /// one already up keeps its place in the order.
    pub fn show_prop(&mut self, shown: &ShownProp, levels: &Levels) {
        let Some(picture) = levels.0.first() else {
            return;
        };
        let at = prop_at(picture.width, picture.height, shown.place);
        let page = self
            .pages
            .upload_levels(&self.device, &self.queue, &levels.0, at);
        let prop = (shown.media.clone(), page, shown.place);
        match self
            .props
            .iter_mut()
            .find(|(media, ..)| *media == shown.media)
        {
            Some(up) => *up = prop,
            None => self.props.push(prop),
        }
    }

    /// Takes one prop down, or all of them.
    pub fn clear_props(&mut self, media: Option<&MediaId>) {
        self.props
            .retain(|(up, ..)| media.is_some_and(|media| media != up));
    }

    /// Places the pictures again on a canvas whose shape changed, and ends any transition part
    /// way, as the slide it moves from was drawn at the old shape. The words are laid out again
    /// by `lay_out_words`, and a message by `set_message`.
    pub fn reshape(&mut self) {
        self.fades.clear();
        self.set_scaling(self.scaling);
        for (_, prop, place) in &self.props {
            let size = prop.texture.size();
            let at = prop_at(size.width, size.height, *place);
            self.queue
                .write_buffer(&prop.place, 0, &place_bytes(at, 1.0));
        }
        if let Some(lower) = &self.lower {
            lower.replace(&self.queue);
        }
    }

    /// Lays out what is live in its theme and layout, or the scene's picture fitted to the screen
    /// on black. With nothing live, or no theme, the screen is black. Given the look the screens
    /// were drawn in and their transitions, each moving screen that doesn't cut keeps what it
    /// showed to move from.
    pub fn set_live(&mut self, live: &Live, scene: &Scene, moving: Option<(Look, Transitions)>) {
        self.fades = moving.map_or_else(Vec::new, |(look, transitions)| {
            self.leaving(look, |screen| transitions.of(screen), false)
        });
        self.scaling = scene.scaling;
        self.page = scene.picture.as_ref().map(|picture| {
            let at = scaled(self.scaling, picture.width, picture.height);
            self.pages.upload_at(&self.device, &self.queue, picture, at)
        });
        self.lay_out_words(live, scene);
    }

    /// Lays out the words of what is live, and the layout's pictures, leaving the picture behind
    /// them as it is.
    pub fn lay_out_words(&mut self, live: &Live, scene: &Scene) {
        self.extras.clear();
        self.boxes.clear();
        let (text, beside, translation) = live_words(live, self.languages);
        let (Some(text), Some(look)) = (text, scene.look.as_ref()) else {
            self.background = BLANK;
            self.words.clear();
            self.keyed_text = None;
            self.credit_line = None;
            self.lay_out_keyed();
            return;
        };
        self.keyed_text = Some(text.to_owned());
        self.credit_line = match live {
            Live::Cue {
                slide: Slide::Text { copyright, .. },
                ..
            } => copyright.as_ref().map(|line| line.as_str().to_owned()),
            _ => None,
        };
        self.lay_out_keyed();
        let style = &look.text;
        self.background = look.background;
        let fs = &mut self.font_system;
        if let Some(line) = &self.credit_line {
            self.boxes.push(credit(fs, line, style));
        }
        let translated = translation.zip(look.translation);
        let Some(placed) = &scene.placed else {
            let rect = placed::margins(style);
            let over = BoxStyle::default();
            if let Some((second, shown)) = translated {
                let under =
                    self.words
                        .stack(fs, (text, second.as_str()), style, (&over, shown), rect);
                self.boxes.push(under);
            } else if let Some(beside) = beside {
                let right = self.words.beside(fs, (text, beside.as_str()), style, rect);
                self.boxes.push(right);
            } else {
                self.words.lay_out(fs, text, style, &over, rect);
            }
            return;
        };
        self.words.clear();
        // A layout has one box for the slide's words, so a second column joins them there.
        let words = beside.map_or_else(
            || text.to_owned(),
            |beside| format!("{text}\n\n{}", beside.as_str()),
        );
        for item in placed.items.items() {
            let rect = placed::rect(item.frame);
            match &item.content {
                Content::Words { style: over } => match translated {
                    Some((second, shown)) => {
                        let under = self.words.stack(
                            fs,
                            (&words, second.as_str()),
                            style,
                            (over, shown),
                            rect,
                        );
                        self.boxes.push(under);
                    }
                    None => self.words.lay_out(fs, &words, style, over, rect),
                },
                Content::Text { text, style: over } => {
                    let mut fixed = TextBox::new(fs);
                    fixed.lay_out(fs, text.as_str(), style, over, rect);
                    self.boxes.push(fixed);
                }
                Content::Shape { .. } | Content::Media { .. } => {}
            }
        }
        // An imported slide's own backdrop is a box filling the slide, which would hide the
        // background put behind its words.
        self.extras = placed
            .drawn
            .iter()
            .skip_while(|drawn| scene.background.is_some() && placed::hides_all(drawn))
            .map(|(picture, place)| {
                self.pages
                    .upload_at(&self.device, &self.queue, picture, placed::clip(*place))
            })
            .collect();
    }

    /// Chooses which of a song's languages the audience and stream screens draw from the next
    /// `set_live` on, and says whether that changed.
    pub fn set_languages(&mut self, languages: Languages) -> bool {
        std::mem::replace(&mut self.languages, languages) != languages
    }

    /// Draws the stream screen's words, and the Words Overlay's, in `theme`; None gives the
    /// stream the room's words again and the overlay the starter lower third.
    pub fn set_stream(&mut self, theme: Option<Theme>) {
        self.stream = theme;
        self.lay_out_keyed();
    }

    fn lay_out_keyed(&mut self) {
        let style = self
            .stream
            .as_ref()
            .map_or(&self.lower_third, |theme| &theme.text);
        match &self.keyed_text {
            Some(text) => self.keyed.fill(&mut self.font_system, text, style),
            None => self.keyed.clear(),
        }
        self.keyed_credit = self
            .credit_line
            .as_ref()
            .map(|line| credit(&mut self.font_system, line, style));
    }

    /// Whose words a feed draws: the stream screen's own while a stream theme is chosen.
    fn words_of(&self, screen: Option<MovingScreen>) -> Words {
        if screen == Some(MovingScreen::Stream) && self.stream.is_some() {
            Words::Stream
        } else {
            Words::Room
        }
    }

    /// Dissolves the audience and stream screens from what they show now into a looping video's
    /// first frame, which comes next.
    pub fn soften(&mut self, look: Look) {
        let soft = Transition {
            kind: TransitionKind::Dissolve,
            ms: TransitionMs::try_from(SOFT_LOOP_MS).unwrap_or_default(),
        };
        let fades = self.leaving(look, |_| soft, false);
        self.fades
            .retain(|fade| fades.iter().all(|soft| soft.screen != fade.screen));
        self.fades.extend(fades);
    }

    /// Each moving screen that doesn't cut, drawn whole as it looks now, so a message or prop
    /// going up or coming down dissolves in the screen's time rather than popping. A push
    /// dissolves too, since the slide under it stays where it is. A prop's own transition, when
    /// given, stands in for every screen's, and may wipe.
    pub fn overlays_changing(
        &mut self,
        look: Look,
        transitions: Transitions,
        own: Option<Transition>,
    ) {
        let fades = self.leaving(
            look,
            |screen| {
                let transition = own.unwrap_or_else(|| transitions.of(screen));
                Transition {
                    kind: if transition.cuts()
                        || (own.is_some() && transition.kind == TransitionKind::Wipe)
                    {
                        transition.kind
                    } else {
                        TransitionKind::Dissolve
                    },
                    ..transition
                }
            },
            true,
        );
        self.fades
            .retain(|fade| fades.iter().all(|whole| whole.screen != fade.screen));
        self.fades.extend(fades);
    }

    /// The size the biggest output showing `screen` draws it at, and at least the canvas's, so words
    /// leaving are as sharp as they stood.
    fn largest(&self, screen: MovingScreen) -> (u32, u32) {
        let (window, card) = match screen {
            MovingScreen::Audience => (&self.window, self.card),
            MovingScreen::Stream => (&self.stream_window, None),
        };
        let window = window.as_ref().map(|target| &target.config);
        let window = window.map(|config| (config.width, config.height));
        let outputs = window.into_iter().chain(card);
        outputs
            .map(|(width, height)| inside(canvas(), width, height))
            .chain([canvas()])
            .max_by_key(|(_, high)| *high)
            .unwrap_or_else(canvas)
    }

    /// Each moving screen that doesn't cut, drawn as it looks now for its transition to start from.
    fn leaving(
        &mut self,
        look: Look,
        transition: impl Fn(MovingScreen) -> Transition,
        whole: bool,
    ) -> Vec<Fade> {
        let now = Instant::now();
        let mut fades = Vec::new();
        for (screen, layers) in [
            (MovingScreen::Audience, look.audience),
            (MovingScreen::Stream, look.stream),
        ] {
            let transition = transition(screen);
            if transition.cuts() {
                continue;
            }
            let (width, height) = self.largest(screen);
            let texture = self.layer_texture(width, height, "last slide");
            let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
            let without_message = Layers {
                message: layers.message && whole,
                props: layers.props && whole,
                lower_third: layers.lower_third && whole,
                ..layers
            };
            match self.draw(&view, width, height, without_message, Some(screen), None) {
                Ok(()) => {
                    let page = self.pages.page(&self.device, &self.queue, texture, FULL);
                    fades.push(Fade::new(screen, page, now, transition, whole));
                }
                Err(error) => tracing::warn!(%error, "couldn't keep the last slide to move from"),
            }
        }
        fades
    }

    /// Whether to draw the screens again, as after a frame the GPU refused or a window that had none
    /// ready, and when to ask next.
    ///
    /// # Errors
    /// The GPU went away or goes on refusing frames, so this renderer draws nothing more.
    pub fn again(&mut self) -> Result<(bool, Option<Instant>)> {
        faults::cause(&self.device);
        if let Some(why) = self.trouble.broken() {
            bail!(why);
        }
        let now = Instant::now();
        let (mut due, mut next) = self.trouble.again(now);
        for on in [OnWindow::Audience, OnWindow::Stream]
            .into_iter()
            .chain(StageScreen::ALL.into_iter().map(OnWindow::Stage))
        {
            if let Some(missed) = self.target_of(on).and_then(|target| target.missed) {
                due |= now >= missed.again;
                let at = missed.again.max(now + MISSED_FIRST);
                next = Some(next.map_or(at, |next| next.min(at)));
            }
        }
        Ok((due, next))
    }

    /// Whether a screen was still moving to the next slide, so it wants drawing again soon. It
    /// answers yes once more after the last transition ends, for the frame that finishes it.
    pub fn moving(&mut self) -> bool {
        let was = !self.fades.is_empty();
        let now = Instant::now();
        self.fades.retain(|fade| fade.progress(now).is_some());
        was
    }

    /// Whether every screen has reached its next slide.
    pub const fn still(&self) -> bool {
        self.fades.is_empty()
    }

    fn layer_texture(&self, width: u32, height: u32, label: &str) -> wgpu::Texture {
        self.device.create_texture(&wgpu::TextureDescriptor {
            label: Some(label),
            size: wgpu::Extent3d {
                width,
                height,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: self.format,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::TEXTURE_BINDING,
            view_formats: &[],
        })
    }

    /// A layer target of `width` by `height`, reusing `slot` while that size holds.
    fn reused_layer(
        &mut self,
        slot: fn(&mut Self) -> &mut Option<LayerScratch>,
        width: u32,
        height: u32,
        label: &str,
    ) -> wgpu::Texture {
        let held = slot(self)
            .take()
            .filter(|held| held.width == width && held.height == height);
        let texture = held.map_or_else(
            || self.layer_texture(width, height, label),
            |held| held.texture,
        );
        *slot(self) = Some(LayerScratch {
            width,
            height,
            texture: texture.clone(),
        });
        texture
    }

    /// Makes or reuses the capture target and readback buffer for `width` by `height`.
    fn capture_scratch(&mut self, width: u32, height: u32) -> Result<()> {
        ensure!(
            (1..=CAPTURE_MAX_WIDTH).contains(&width) && (1..=CAPTURE_MAX_HEIGHT).contains(&height),
            "a capture is 1 to {CAPTURE_MAX_WIDTH} by 1 to {CAPTURE_MAX_HEIGHT} pixels"
        );
        if self
            .capture
            .as_ref()
            .is_some_and(|held| held.width == width && held.height == height)
        {
            return Ok(());
        }
        let row_bytes = width
            .checked_mul(4)
            .context("a capture's row is wider than a texture allows")?;
        let padded_row_bytes = row_bytes.next_multiple_of(wgpu::COPY_BYTES_PER_ROW_ALIGNMENT);
        let texture = self.device.create_texture(&wgpu::TextureDescriptor {
            label: Some("audience capture"),
            size: wgpu::Extent3d {
                width,
                height,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: self.format,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
        });
        let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
        let size = u64::from(padded_row_bytes)
            .checked_mul(u64::from(height))
            .context("a capture is larger than a buffer allows")?;
        let readback = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("audience readback"),
            size,
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
        self.capture = Some(CaptureScratch {
            width,
            height,
            texture,
            view,
            readback,
            padded_row_bytes,
        });
        Ok(())
    }

    /// Sizes the picture on screen again, as the live picture or video's setting changed.
    pub fn set_scaling(&mut self, scaling: Scaling) {
        self.scaling = scaling;
        if let Some(page) = &self.page {
            let size = page.texture.size();
            let at = scaled(scaling, size.width, size.height);
            self.queue
                .write_buffer(&page.place, 0, &place_bytes(at, 1.0));
        }
    }

    /// Swaps the picture on screen for `picture`, such as a video's next frame, leaving the rest.
    pub fn show_picture(&mut self, picture: &Picture) {
        match &self.page {
            Some(page)
                if page.texture.width() == picture.width
                    && page.texture.height() == picture.height =>
            {
                write_picture(&self.queue, &page.texture, picture);
            }
            _ => {
                let at = scaled(self.scaling, picture.width, picture.height);
                self.page = Some(self.pages.upload_at(&self.device, &self.queue, picture, at));
            }
        }
        // A written texture's staging copy is freed only once a submission carries it, and with
        // no window nothing else submits, so each video frame would otherwise pile up.
        self.queue.submit([]);
        let _ = self.device.poll(wgpu::PollType::Poll);
    }

    pub fn resize(&mut self, on: OnWindow, width: u32, height: u32) {
        let device = self.device.clone();
        if let Some(target) = self.target_of(on) {
            let most = device.limits().max_texture_dimension_2d;
            target.config.width = width.clamp(1, most);
            target.config.height = height.clamp(1, most);
            target.surface.configure(&device, &target.config);
        }
    }

    /// Whether a moving screen should ask `on` for a frame: not while macOS says it can't be seen,
    /// except every half second to find out whether it can again, nor while one with no frame
    /// ready waits to be tried again.
    pub fn wants_frame(&mut self, on: OnWindow) -> bool {
        self.target_of(on).is_some_and(|target| {
            target
                .missed
                .is_none_or(|missed| Instant::now() >= missed.again)
                && target
                    .unseen
                    .is_none_or(|since| since.elapsed() >= UNSEEN_RETRY)
        })
    }

    fn target_of(&mut self, on: OnWindow) -> Option<&mut WindowTarget> {
        match on {
            OnWindow::Audience => self.window.as_mut(),
            OnWindow::Stream => self.stream_window.as_mut(),
            OnWindow::Stage(screen) => self.stages.of_mut(screen).as_mut(),
        }
    }

    /// Draws the stream screen into `window` from now on, or into nothing with None.
    ///
    /// # Errors
    /// The window's surface couldn't be made, or can't take the audience screen's colours.
    pub fn attach_stream(&mut self, window: Option<Arc<Window>>) -> Result<()> {
        let Some(window) = window else {
            self.stream_window = None;
            return Ok(());
        };
        let size = window.inner_size();
        let surface = self
            .instance
            .create_surface(window)
            .context("creating the stream window's surface")?;
        let (format, stream) = target(Some((surface, size)), &self.adapter, &self.device)?;
        if format != self.format {
            bail!("the stream window can't show {:?}", self.format);
        }
        self.stream_window = stream;
        Ok(())
    }

    /// Draws stage screen `screen` into `window` from now on, or into nothing with None.
    ///
    /// # Errors
    /// The window's surface couldn't be made, or can't take the audience screen's colours.
    pub fn attach_stage(&mut self, screen: StageScreen, window: Option<Arc<Window>>) -> Result<()> {
        let Some(window) = window else {
            *self.stages.of_mut(screen) = None;
            return Ok(());
        };
        let size = window.inner_size();
        let surface = self
            .instance
            .create_surface(window)
            .context("creating the stage window's surface")?;
        let (format, stage) = target(Some((surface, size)), &self.adapter, &self.device)?;
        if format != self.format {
            bail!("the stage window can't show {:?}", self.format);
        }
        *self.stages.of_mut(screen) = stage;
        Ok(())
    }

    /// Draws `what` in a window, or `pattern` in its place.
    pub fn present(
        &mut self,
        on: OnWindow,
        what: Draw<'_>,
        pattern: Option<Pattern>,
        name: Option<&str>,
    ) -> Result<()> {
        let device = self.device.clone();
        let Some(target) = self.target_of(on) else {
            return Ok(());
        };
        let ready = if faults::meets("missed") {
            wgpu::CurrentSurfaceTexture::Timeout
        } else {
            target.surface.get_current_texture()
        };
        let frame = match ready {
            wgpu::CurrentSurfaceTexture::Success(frame)
            | wgpu::CurrentSurfaceTexture::Suboptimal(frame) => {
                if target.unseen.take().is_some() {
                    tracing::info!(window = ?on, "the window can be seen again, so it's drawn again");
                }
                frame
            }
            wgpu::CurrentSurfaceTexture::Occluded => {
                target.missed = None;
                if target.unseen.replace(Instant::now()).is_none() {
                    tracing::info!(window = ?on, "the window can't be seen, so it isn't drawn until it can");
                }
                return Ok(());
            }
            other => {
                target.surface.configure(&device, &target.config);
                if target.missed.is_none() {
                    tracing::warn!(window = ?on, why = ?other, "the window had no frame ready, so it's tried again");
                }
                let wait = target
                    .missed
                    .map_or(MISSED_FIRST, |missed| (missed.wait * 2).min(MISSED_MOST));
                let again = Instant::now() + wait;
                target.missed = Some(Missed { wait, again });
                return Ok(());
            }
        };
        if target.missed.take().is_some() {
            tracing::info!(window = ?on, "the window is ready again");
        }
        let view = frame
            .texture
            .create_view(&wgpu::TextureViewDescriptor::default());
        let (width, height) = (target.config.width, target.config.height);
        // The stream window shows the stream look as drawn for NDI and recording, with no
        // output fit of its own.
        let output = match on {
            OnWindow::Audience => Some(OutputName::Audience),
            OnWindow::Stream => None,
            OnWindow::Stage(_) => Some(OutputName::Stage),
        };
        match pattern {
            Some(pattern) => self.draw_pattern(&view, pattern, width, height)?,
            None => self.draw_fitted(&view, (width, height), what, output, name)?,
        }
        self.queue.present(frame);
        Ok(())
    }

    /// Draws `what` over the whole of a target of its own shape.
    fn draw_shaped(
        &mut self,
        view: &wgpu::TextureView,
        width: u32,
        height: u32,
        what: Draw<'_>,
        name: Option<&str>,
    ) -> Result<()> {
        match what {
            Draw::Stage(stage) => self.draw_stage(view, (width, height), stage, name),
            Draw::Feed(layers, screen) => self.draw(view, width, height, layers, screen, name),
            Draw::Keyed(layers) => {
                let layers = Layers {
                    lower_third: layers.lower_third && self.lower_shows(Some(MovingScreen::Stream)),
                    ..layers
                };
                self.draw_layers(view, width, height, layers, Words::Keyed, name)
            }
        }
    }

    fn draw_pattern(
        &mut self,
        view: &wgpu::TextureView,
        pattern: Pattern,
        width: u32,
        height: u32,
    ) -> Result<()> {
        let reuse = self.pattern_page.as_ref().is_some_and(|(held, page)| {
            *held == pattern && page.texture.width() == width && page.texture.height() == height
        });
        if !reuse {
            let picture = Picture {
                width,
                height,
                rgba: pattern::rgba(pattern, width, height),
            };
            self.pattern_page = Some((
                pattern,
                self.pages.upload(&self.device, &self.queue, &picture),
            ));
        }
        let Some((_, page)) = &self.pattern_page else {
            bail!("the test pattern wasn't uploaded");
        };
        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor::default());
        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("test pattern"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            pass.set_pipeline(&self.pages.pipeline);
            pass.set_bind_group(0, &page.bind, &[]);
            pass.draw(0..4, 0..1);
        }
        self.queue.submit([encoder.finish()]);
        Ok(())
    }

    /// Draws `what` near `width` pixels wide, or at its whole size with None. A dissolve or a fitted
    /// output keeps its whole size, since it draws through textures the live screen holds at that size.
    pub fn capture(
        &mut self,
        what: Draw<'_>,
        output: Option<OutputName>,
        name: Option<&str>,
        width: Option<u32>,
    ) -> Result<Capture> {
        let size = match what {
            Draw::Stage(_) => stage_frame(),
            Draw::Feed(..) | Draw::Keyed(_) => canvas(),
        };
        let moving = match what {
            Draw::Feed(_, Some(screen)) => self.moves(screen),
            Draw::Feed(_, None) | Draw::Stage(_) | Draw::Keyed(_) => false,
        };
        let whole = moving || self.fits.iter().any(|fit| Some(fit.output) == output);
        let width = width.filter(|_| !whole);
        let size = width.map_or(size, |width| narrowed(size, width));
        let (pixels, bgra) = self.render_offscreen(size, what, output, name)?;
        Ok(Capture {
            pixels,
            bgra,
            size,
            moving,
        })
    }

    /// Whether `screen` is part way from one slide to the next now, so a picture of it holds both.
    fn moves(&self, screen: MovingScreen) -> bool {
        let now = Instant::now();
        self.fades
            .iter()
            .any(|fade| fade.screen == screen && fade.progress(now).is_some())
    }

    /// The audience screen drawn at `width` by `height`, as 8-bit BGRA rows with no padding.
    pub fn capture_bgra(
        &mut self,
        width: u32,
        height: u32,
        layers: Layers,
        screen: MovingScreen,
        output: OutputName,
        name: Option<&str>,
    ) -> Result<Vec<u8>> {
        let what = Draw::Feed(layers, Some(screen));
        let (pixels, bgra) = self.render_offscreen((width, height), what, Some(output), name)?;
        Ok(if bgra { pixels } else { swap_red_blue(pixels) })
    }

    /// The Words Overlay drawn at `width` by `height`, as 8-bit BGRA rows with no padding whose
    /// alpha is the key: clear where there are no words.
    pub fn capture_overlay(
        &mut self,
        width: u32,
        height: u32,
        layers: Layers,
        output: OutputName,
        name: Option<&str>,
    ) -> Result<Vec<u8>> {
        let what = Draw::Keyed(layers);
        let (pixels, bgra) = self.render_offscreen((width, height), what, Some(output), name)?;
        Ok(if bgra { pixels } else { swap_red_blue(pixels) })
    }

    /// Draws `what` offscreen and reads the pixels back in the texture's own order, saying
    /// whether that is BGRA rather than RGBA.
    fn render_offscreen(
        &mut self,
        (width, height): (u32, u32),
        what: Draw<'_>,
        output: Option<OutputName>,
        name: Option<&str>,
    ) -> Result<(Vec<u8>, bool)> {
        let format = self.format;
        self.capture_scratch(width, height)?;
        let Some(held) = self.capture.as_ref() else {
            bail!("the capture target wasn't made");
        };
        let view = held.view.clone();
        let texture = held.texture.clone();
        let readback = held.readback.clone();
        let padded_row_bytes = held.padded_row_bytes;
        let row_bytes = width
            .checked_mul(4)
            .context("a capture's row is wider than a texture allows")?;
        self.draw_fitted(&view, (width, height), what, output, name)?;

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor::default());
        encoder.copy_texture_to_buffer(
            texture.as_image_copy(),
            wgpu::TexelCopyBufferInfo {
                buffer: &readback,
                layout: wgpu::TexelCopyBufferLayout {
                    offset: 0,
                    bytes_per_row: Some(padded_row_bytes),
                    rows_per_image: Some(height),
                },
            },
            texture.size(),
        );
        self.queue.submit([encoder.finish()]);

        let slice = readback.slice(..);
        let (mapped_tx, mapped_rx) = std::sync::mpsc::channel();
        slice.map_async(wgpu::MapMode::Read, move |mapped| {
            let _ = mapped_tx.send(mapped);
        });
        self.device
            .poll(wgpu::PollType::wait_indefinitely())
            .context("waiting for the GPU")?;
        mapped_rx
            .recv()
            .context("the GPU dropped the readback")?
            .context("mapping the readback")?;
        let padded = slice
            .get_mapped_range()
            .map_err(|e| anyhow!("reading the readback: {e:?}"))?;
        let bgra = matches!(
            format,
            wgpu::TextureFormat::Bgra8Unorm | wgpu::TextureFormat::Bgra8UnormSrgb
        );
        let row_bytes = usize::try_from(row_bytes).unwrap_or(usize::MAX);
        let height = usize::try_from(height).unwrap_or(usize::MAX);
        let mut pixels = Vec::with_capacity(row_bytes.checked_mul(height).unwrap_or(0));
        for row in padded.chunks_exact(padded_row_bytes as usize) {
            pixels.extend_from_slice(row.get(..row_bytes).unwrap_or_default());
        }
        drop(padded);
        readback.unmap();
        Ok((pixels, bgra))
    }

    /// Draws `what` as `output` shows it: whole at its own shape and centred, then sized, moved and
    /// cut by the output's fit when it has one, with its back wall, or black, around it.
    fn draw_fitted(
        &mut self,
        view: &wgpu::TextureView,
        (width, height): (u32, u32),
        what: Draw<'_>,
        output: Option<OutputName>,
        name: Option<&str>,
    ) -> Result<()> {
        let at = output.and_then(|output| self.fits.iter().position(|f| f.output == output));
        let shape = match what {
            Draw::Stage(_) => STAGE_SIZE,
            Draw::Feed(..) | Draw::Keyed(_) => canvas(),
        };
        let (wide, high) = inside(shape, width, height);
        if at.is_none() && (wide, high) == (width, height) {
            return self.draw_shaped(view, width, height, what, name);
        }
        let texture = self.reused_layer(|r| &mut r.fitted, wide, high, "fitted output");
        let inner = texture.create_view(&wgpu::TextureViewDescriptor::default());
        self.draw_shaped(&inner, wide, high, what, name)?;
        if let Some(at) = at {
            self.mask_for(at, width, height);
        }
        let fitting = at.and_then(|at| self.fits.get(at));
        let plain = OutputFit::default();
        let fit = fitting.map_or(&plain, |fitting| &fitting.fit);
        let (place, shown) = fit::placed(fit, shape, (wide, high), (width, height));
        let page = self.pages.page(&self.device, &self.queue, texture, place);
        let adjust = fit::adjust(fit.colour);
        self.queue
            .write_buffer(&page.place, 0, &adjusted_bytes(place, shown, adjust));
        // A keyed output's clear is its key, so it keeps no wall.
        let keyed = matches!(what, Draw::Keyed(_));
        let wall = fitting
            .and_then(|fitting| fitting.picture.as_ref())
            .filter(|_| !keyed);
        if let Some(wall) = wall {
            let size = wall.texture.size();
            let cover = fit::covering(size.width, size.height, width, height);
            self.queue
                .write_buffer(&wall.place, 0, &place_bytes(cover, 1.0));
        }
        let clear = if keyed {
            wgpu::Color::TRANSPARENT
        } else {
            clear_color(fitting.map_or(BLANK, fit::Fitting::colour), self.format)
        };
        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor::default());
        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("fitted output"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(clear),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            pass.set_pipeline(&self.pages.pipeline);
            if let Some(wall) = wall {
                pass.set_bind_group(0, &wall.bind, &[]);
                pass.draw(0..4, 0..1);
            }
            pass.set_pipeline(&self.pages.over);
            pass.set_bind_group(0, &page.bind, &[]);
            pass.draw(0..4, 0..1);
            if let Some(mask) = fitting.and_then(|fitting| fitting.mask.as_ref()) {
                pass.set_pipeline(if keyed {
                    &self.pages.cut
                } else {
                    &self.pages.pipeline
                });
                pass.set_bind_group(0, &mask.bind, &[]);
                pass.draw(0..4, 0..1);
            }
        }
        self.queue.submit([encoder.finish()]);
        Ok(())
    }

    /// Draws the mask and edge blend of the fit at `at` for an output `width` by `height`, once for
    /// each size.
    fn mask_for(&mut self, at: usize, width: u32, height: u32) {
        let Some(fitting) = self.fits.get(at) else {
            return;
        };
        if fitting.fit.mask.is_none() && fitting.fit.blend.is_none() {
            return;
        }
        let drawn = fitting
            .mask
            .as_ref()
            .is_some_and(|page| page.texture.width() == width && page.texture.height() == height);
        if drawn {
            return;
        }
        let picture = mask::picture(fitting.fit.mask.as_ref(), fitting.fit.blend, width, height);
        let page = self
            .pages
            .upload_at(&self.device, &self.queue, &picture, fit::WHOLE_OUTPUT);
        if let Some(fitting) = self.fits.get_mut(at) {
            fitting.mask = Some(page);
        }
    }

    /// Draws a feed, part way from the last slide to the next while `screen` is moving.
    fn draw(
        &mut self,
        view: &wgpu::TextureView,
        width: u32,
        height: u32,
        layers: Layers,
        screen: Option<MovingScreen>,
        name: Option<&str>,
    ) -> Result<()> {
        let layers = Layers {
            lower_third: layers.lower_third && self.lower_shows(screen),
            ..layers
        };
        let now = Instant::now();
        let moving = screen.and_then(|screen| {
            let at = self.fades.iter().position(|fade| fade.screen == screen)?;
            Some((at, self.fades.get(at)?.progress(now)?))
        });
        let words = self.words_of(screen);
        let Some((at, progress)) = moving else {
            return self.draw_layers(view, width, height, layers, words, name);
        };
        let whole = self.fades.get(at).is_some_and(|fade| fade.whole);
        let next = self.reused_layer(|r| &mut r.next_slide, width, height, "next slide");
        let next_view = next.create_view(&wgpu::TextureViewDescriptor::default());
        self.draw_layers(
            &next_view,
            width,
            height,
            Layers {
                message: layers.message && whole,
                props: layers.props && whole,
                lower_third: layers.lower_third && whole,
                ..layers
            },
            words,
            None,
        )?;
        let message = layers.message && self.band.is_some() && !whole;
        let lower = layers.lower_third && !whole;
        let scale = f32_from(width) / canvas_width();
        if message {
            self.prepare_message(scale, width, height)?;
        }
        if lower {
            self.prepare_lower(scale, width, height)?;
        }
        if let Some(name) = name {
            self.prepare_name(name, scale, width, height)?;
        }
        let Some(fade) = self.fades.get(at) else {
            return Ok(());
        };
        let step = fade.step(progress);
        let next = self.pages.page(&self.device, &self.queue, next, step.next);
        self.queue
            .write_buffer(&next.place, 0, &place_bytes(step.next, step.next_opacity));
        self.queue.write_buffer(
            &fade.from.place,
            0,
            &place_bytes(step.from, step.from_opacity),
        );
        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor::default());
        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("transition"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(clear_color(BLANK, self.format)),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            pass.set_pipeline(&self.pages.pipeline);
            let props = if layers.props && !whole {
                self.props.as_slice()
            } else {
                &[]
            };
            pass.set_bind_group(0, &next.bind, &[]);
            pass.draw(0..4, 0..1);
            draw_from(&mut pass, &fade.from, step.uncovered, (width, height));
            for (_, prop, _) in props {
                pass.set_bind_group(0, &prop.bind, &[]);
                pass.draw(0..4, 0..1);
            }
            if lower {
                self.draw_lower(&mut pass)?;
            }
            if let Some(band) = self.band.as_ref().filter(|_| message) {
                pass.set_bind_group(0, &band.bind, &[]);
                pass.draw(0..4, 0..1);
                self.overlay
                    .render(&self.atlas, &self.viewport, &mut pass)
                    .context("drawing the message")?;
            }
            if name.is_some() {
                self.draw_name(&mut pass)?;
            }
        }
        self.queue.submit([encoder.finish()]);
        Ok(())
    }

    fn draw_layers(
        &mut self,
        view: &wgpu::TextureView,
        width: u32,
        height: u32,
        layers: Layers,
        words: Words,
        name: Option<&str>,
    ) -> Result<()> {
        let keyed = words == Words::Keyed;
        let own = words != Words::Room;
        let scale = f32_from(width) / canvas_width();
        let boxes = match words {
            Words::Room => self.boxes.as_slice(),
            Words::Stream => self.keyed_credit.as_slice(),
            Words::Keyed => &[],
        };
        self.viewport
            .update(&self.queue, Resolution { width, height });
        self.glyphs
            .prepare(
                &self.device,
                &self.queue,
                &mut self.font_system,
                &mut self.atlas,
                &self.viewport,
                std::iter::once(if own { &self.keyed } else { &self.words })
                    .chain(boxes)
                    .flat_map(|words| words.areas(scale, width, height)),
                &mut self.swash_cache,
            )
            .context("preparing the slide text")?;
        let message = layers.message && !keyed;
        if message {
            self.prepare_message(scale, width, height)?;
        }
        let lower = layers.lower_third && self.lower.is_some();
        if lower {
            self.prepare_lower(scale, width, height)?;
        }
        if let Some(name) = name {
            self.prepare_name(name, scale, width, height)?;
        }
        let clear = if keyed {
            wgpu::Color::TRANSPARENT
        } else {
            let background = match (&self.stream, words) {
                (Some(theme), Words::Stream) => theme.background,
                _ => self.background,
            };
            clear_color(if layers.slide { background } else { BLANK }, self.format)
        };
        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor::default());
        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("audience"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(clear),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            if let Some(page) = self.page.as_ref().filter(|_| layers.media && !keyed) {
                pass.set_pipeline(&self.pages.pipeline);
                pass.set_bind_group(0, &page.bind, &[]);
                pass.draw(0..4, 0..1);
            }
            if layers.slide {
                for extra in self.extras.iter().filter(|_| !own) {
                    pass.set_pipeline(&self.pages.pipeline);
                    pass.set_bind_group(0, &extra.bind, &[]);
                    pass.draw(0..4, 0..1);
                }
                self.glyphs
                    .render(&self.atlas, &self.viewport, &mut pass)
                    .context("drawing the slide text")?;
            }
            if layers.props && !keyed && !self.props.is_empty() {
                pass.set_pipeline(&self.pages.pipeline);
                for (_, prop, _) in &self.props {
                    pass.set_bind_group(0, &prop.bind, &[]);
                    pass.draw(0..4, 0..1);
                }
            }
            if lower {
                self.draw_lower(&mut pass)?;
            }
            if let Some(band) = self.band.as_ref().filter(|_| message) {
                pass.set_pipeline(&self.pages.pipeline);
                pass.set_bind_group(0, &band.bind, &[]);
                pass.draw(0..4, 0..1);
                self.overlay
                    .render(&self.atlas, &self.viewport, &mut pass)
                    .context("drawing the message")?;
            }
            if name.is_some() {
                self.draw_name(&mut pass)?;
            }
        }
        self.queue.submit([encoder.finish()]);
        self.atlas.trim();
        Ok(())
    }
}

impl Renderer {
    /// Lays out an output's name to sit centred in its band.
    fn prepare_name(&mut self, name: &str, scale: f32, width: u32, height: u32) -> Result<()> {
        let canvas = canvas_width().to_bits();
        let same = self
            .named
            .as_ref()
            .is_some_and(|(held, bits, wide, high, laid_canvas)| {
                held == name
                    && *bits == scale.to_bits()
                    && *wide == width
                    && *high == height
                    && *laid_canvas == canvas
            });
        if !same {
            let fs = &mut self.font_system;
            self.name
                .set_size(Some(canvas_width() - 2.0 * MESSAGE_PAD), None);
            self.name.set_text(
                name,
                &Attrs::new().family(Family::Name(SANS)),
                Shaping::Advanced,
                Some(glyphon::cosmic_text::Align::Center),
            );
            self.name.shape_until_scroll(fs, false);
            self.named = Some((name.to_owned(), scale.to_bits(), width, height, canvas));
        }
        let top = (canvas_height() - text_height(&self.name)) / 2.0;
        self.naming
            .prepare(
                &self.device,
                &self.queue,
                &mut self.font_system,
                &mut self.atlas,
                &self.viewport,
                [TextArea {
                    buffer: &self.name,
                    left: MESSAGE_PAD * scale,
                    top: top * scale,
                    scale,
                    bounds: TextBounds {
                        left: 0,
                        top: 0,
                        right: i32::try_from(width).unwrap_or(i32::MAX),
                        bottom: i32::try_from(height).unwrap_or(i32::MAX),
                    },
                    default_color: Color::rgb(255, 255, 255),
                    custom_glyphs: &[],
                }],
                &mut self.swash_cache,
            )
            .context("preparing the output's name")
    }

    fn draw_name(&self, pass: &mut wgpu::RenderPass<'_>) -> Result<()> {
        pass.set_pipeline(&self.pages.pipeline);
        pass.set_bind_group(0, &self.name_band.bind, &[]);
        pass.draw(0..4, 0..1);
        self.naming
            .render(&self.atlas, &self.viewport, pass)
            .context("drawing the output's name")
    }

    fn prepare_message(&mut self, scale: f32, width: u32, height: u32) -> Result<()> {
        if self.band.is_none() {
            return Ok(());
        }
        let shown = shown_height(&self.message);
        let top = canvas_height() - shown - MESSAGE_PAD;
        self.overlay
            .prepare(
                &self.device,
                &self.queue,
                &mut self.font_system,
                &mut self.atlas,
                &self.viewport,
                [TextArea {
                    buffer: &self.message,
                    left: MESSAGE_PAD * scale,
                    top: top * scale,
                    scale,
                    bounds: TextBounds {
                        left: 0,
                        top: pixel(top * scale),
                        right: i32::try_from(width).unwrap_or(i32::MAX),
                        bottom: pixel((top + shown) * scale)
                            .min(i32::try_from(height).unwrap_or(i32::MAX)),
                    },
                    default_color: Color::rgb(255, 255, 255),
                    custom_glyphs: &[],
                }],
                &mut self.swash_cache,
            )
            .context("preparing the message")
    }
}

impl Renderer {
    /// Draws the stage screen: the clock and a timer along the top, the live words large under
    /// them, and the next slide's words dimmed along the foot. A live page with speaker notes
    /// shows small with its notes under it instead.
    fn draw_stage(
        &mut self,
        target: &wgpu::TextureView,
        size: (u32, u32),
        stage: &StageView,
        name: Option<&str>,
    ) -> Result<()> {
        let (stage_width, stage_height) = STAGE_SIZE;
        let scale = f32_from(size.0) / f32_from(stage_width);
        let width = f32_from(stage_width) - 2.0 * STAGE_MARGIN;
        let previews = self.stage_previews(stage, scale)?;
        let fs = &mut self.font_system;
        let laid = match &stage.boxes {
            Some(boxes) => stage_boxed(fs, stage, boxes, width),
            None => stage_arranged(fs, stage, width, stage_height),
        };
        self.viewport.update(
            &self.queue,
            Resolution {
                width: size.0,
                height: size.1,
            },
        );
        self.glyphs
            .prepare(
                &self.device,
                &self.queue,
                &mut self.font_system,
                &mut self.atlas,
                &self.viewport,
                laid.iter()
                    .map(|(buffer, left, top, bottom, [red, green, blue])| TextArea {
                        buffer,
                        left: left * scale,
                        top: top * scale,
                        scale,
                        bounds: TextBounds {
                            left: 0,
                            top: pixel(top * scale),
                            right: i32::try_from(size.0).unwrap_or(i32::MAX),
                            bottom: pixel(bottom * scale),
                        },
                        default_color: Color::rgb(*red, *green, *blue),
                        custom_glyphs: &[],
                    }),
                &mut self.swash_cache,
            )
            .context("preparing the stage text")?;
        if let Some(name) = name {
            self.prepare_name(name, scale, size.0, size.1)?;
        }
        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor::default());
        {
            let mut pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("stage"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: target,
                    depth_slice: None,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(clear_color(BLANK, self.format)),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            if stage.boxes.is_none() && stage_notes(stage).is_some() {
                self.draw_stage_page(&mut pass, size);
            }
            for (page, left, top, width, height) in &previews {
                pass.set_viewport(*left, *top, *width, *height, 0.0, 1.0);
                pass.set_pipeline(&self.pages.pipeline);
                pass.set_bind_group(0, &page.bind, &[]);
                pass.draw(0..4, 0..1);
            }
            if !previews.is_empty() {
                pass.set_viewport(0.0, 0.0, f32_from(size.0), f32_from(size.1), 0.0, 1.0);
            }
            self.glyphs
                .render(&self.atlas, &self.viewport, &mut pass)
                .context("drawing the stage text")?;
            if name.is_some() {
                self.draw_name(&mut pass)?;
            }
        }
        self.queue.submit([encoder.finish()]);
        self.atlas.trim();
        Ok(())
    }
}

impl Renderer {
    fn stage_previews(
        &mut self,
        stage: &StageView,
        scale: f32,
    ) -> Result<Vec<(Page, f32, f32, f32, f32)>> {
        let Some(boxes) = &stage.boxes else {
            return Ok(Vec::new());
        };
        let mut shots: PerStagePreview = PerStagePreview::default();
        let mut drawn = Vec::new();
        for placed in boxes.boxes() {
            if placed.part != Part::Preview {
                continue;
            }
            let screen = placed.screen.unwrap_or_default();
            let picture = match screen {
                PreviewScreen::Audience => {
                    if shots.audience.is_none() {
                        shots.audience = Some(self.feed_picture(MovingScreen::Audience)?);
                    }
                    shots.audience.clone()
                }
                PreviewScreen::Stream => {
                    if shots.stream.is_none() {
                        shots.stream = Some(self.feed_picture(MovingScreen::Stream)?);
                    }
                    shots.stream.clone()
                }
            };
            let Some(picture) = picture else {
                continue;
            };
            let frame = placed.frame;
            let fit = placed.fit.unwrap_or(StageFit::Fit);
            let (left, top, width, height) =
                preview_place(frame, picture.width, picture.height, fit, scale);
            let page = self.pages.upload(&self.device, &self.queue, &picture);
            drawn.push((page, left, top, width, height));
        }
        Ok(drawn)
    }

    fn feed_picture(&mut self, screen: MovingScreen) -> Result<Picture> {
        let output = match screen {
            MovingScreen::Audience => Some(OutputName::Audience),
            MovingScreen::Stream => None,
        };
        let (pixels, bgra) = self.render_offscreen(
            STAGE_SIZE,
            Draw::Feed(Layers::default(), Some(screen)),
            output,
            None,
        )?;
        Ok(Picture {
            width: STAGE_SIZE.0,
            height: STAGE_SIZE.1,
            rgba: if bgra { swap_red_blue(pixels) } else { pixels },
        })
    }

    /// The live page, small in the stage screen's corner above its notes.
    fn draw_stage_page(&self, pass: &mut wgpu::RenderPass<'_>, size: (u32, u32)) {
        let Some(page) = &self.page else {
            return;
        };
        let scale = f32_from(size.0) / f32_from(STAGE_SIZE.0);
        let [left, top, width, height] = STAGE_PAGE.map(|edge| edge * scale);
        pass.set_viewport(left, top, width, height, 0.0, 1.0);
        pass.set_pipeline(&self.pages.pipeline);
        pass.set_bind_group(0, &page.bind, &[]);
        pass.draw(0..4, 0..1);
        pass.set_viewport(0.0, 0.0, f32_from(size.0), f32_from(size.1), 0.0, 1.0);
    }
}

/// A piece of the stage screen's text laid out: its left, top, bottom and colour.
type Laid = (Buffer, f32, f32, f32, [u8; 3]);

/// The stage screen's own arrangement: the clock and timer along the top, the words under them
/// and the next slide's along the foot, each shrunk until it fits its place.
fn stage_arranged(fs: &mut FontSystem, stage: &StageView, width: f32, height: u32) -> Vec<Laid> {
    let mut laid: Vec<Laid> = stage_parts(stage)
        .into_iter()
        .zip([
            STAGE_WORDS_TOP,
            STAGE_WORDS_TOP,
            STAGE_NEXT_TOP - STAGE_GAP,
            f32_from(height) - STAGE_MARGIN,
        ])
        .map(|((text, size, font, align, top, color), bottom)| {
            let buffer = fit_box(fs, text, font, Some(align), size, [width, bottom - top]);
            (buffer, STAGE_MARGIN, top, bottom, color)
        })
        .collect();
    laid.extend(stage_message(stage).map(|message| stage_message_laid(fs, message, width)));
    if let Some(chords) = stage_chords(stage) {
        let room = [
            STAGE_MARGIN,
            STAGE_WORDS_TOP,
            width,
            STAGE_NEXT_TOP - STAGE_GAP,
        ];
        laid.extend(chord_sheet(fs, chords, room));
    }
    laid
}

fn stage_boxed(
    fs: &mut FontSystem,
    stage: &StageView,
    boxes: &StageBoxes,
    width: f32,
) -> Vec<Laid> {
    let mut laid = Vec::new();
    let up_next = stage
        .up_next
        .as_ref()
        .map(|name| format!("Up next: {name}"));
    let slides_left = stage.slides_left.map(|left| format!("{left} left"));
    if !boxes.has(Part::Message) {
        laid.extend(
            stage
                .note
                .as_ref()
                .map(|note| stage_message_laid(fs, note.as_str(), width)),
        );
    }
    for placed in boxes.boxes() {
        if placed.part == Part::Preview {
            continue;
        }
        let frame = placed.frame;
        let [left, top, width, height] =
            [frame.x, frame.y, frame.width, frame.height].map(f32::from);
        let (text, most, font, mut color) = match placed.part {
            Part::Current => {
                if let Some(chords) = stage_chords(stage) {
                    laid.extend(chord_sheet(fs, chords, [left, top, width, top + height]));
                    continue;
                }
                (
                    stage
                        .current
                        .as_ref()
                        .map_or("", SlideText::as_str)
                        .to_owned(),
                    STAGE_WORDS,
                    SANS,
                    STAGE_LIGHT,
                )
            }
            Part::Next => (
                stage.next.as_ref().map_or("", SlideText::as_str).to_owned(),
                STAGE_NEXT,
                SANS,
                STAGE_DIM,
            ),
            Part::Clock => (stage.clock.clone(), height, MONOSPACE, STAGE_LIGHT),
            Part::Timer => timer_text(stage, placed.timer.as_ref(), height),
            Part::Notes => (
                stage.notes.as_ref().map_or("", NoteText::as_str).to_owned(),
                STAGE_NEXT,
                SANS,
                STAGE_LIGHT,
            ),
            Part::Message => (
                stage.note.as_ref().map_or("", NoteText::as_str).to_owned(),
                STAGE_WORDS,
                SANS,
                STAGE_MESSAGE,
            ),
            Part::UpNext => (
                up_next.clone().unwrap_or_default(),
                STAGE_NEXT,
                SANS,
                STAGE_LIGHT,
            ),
            Part::VideoLeft => (
                stage.video_left.clone().unwrap_or_default(),
                height,
                MONOSPACE,
                STAGE_TIMER,
            ),
            Part::Chords => (
                stage
                    .chords
                    .as_ref()
                    .map_or("", SlideText::as_str)
                    .to_owned(),
                STAGE_WORDS,
                SANS,
                STAGE_CHORD,
            ),
            Part::Group => (
                stage.group.clone().unwrap_or_default(),
                STAGE_NEXT,
                SANS,
                STAGE_LIGHT,
            ),
            Part::SlidesLeft => (
                slides_left.clone().unwrap_or_default(),
                STAGE_NEXT,
                MONOSPACE,
                STAGE_LIGHT,
            ),
            Part::Text => (
                placed
                    .text
                    .as_ref()
                    .map_or("", SlideText::as_str)
                    .to_owned(),
                STAGE_NEXT,
                SANS,
                STAGE_LIGHT,
            ),
            Part::Preview => continue,
            Part::PcoTimer => match (stage.pco_timer.as_deref(), stage.pco_seconds) {
                (Some(text), Some(seconds)) if seconds < 0 => {
                    (text.to_owned(), height, MONOSPACE, STAGE_OVER)
                }
                (Some(text), _) => (text.to_owned(), height, MONOSPACE, STAGE_TIMER),
                _ => (String::new(), height, MONOSPACE, STAGE_TIMER),
            },
        };
        if let Some(own) = placed.color {
            color = own.0;
        }
        let size = placed.size.map_or(most, |size| f32::from(size.get()));
        let align = placed.align.map(stage_align);
        let fit = placed.fit.unwrap_or(StageFit::Shrink);
        let buffer = lay_stage(fs, &text, font, align, size, [width, height], fit);
        laid.push((buffer, left, top, top + height, color));
    }
    laid
}

fn timer_text(
    stage: &StageView,
    named: Option<&livepresenter_api::library::TimerId>,
    height: f32,
) -> (String, f32, &'static str, [u8; 3]) {
    let reading = named
        .and_then(|id| stage.timers.iter().find(|reading| reading.timer == *id))
        .or(stage.timer.as_ref());
    match reading {
        Some(timer) if timer.seconds < 0 => (timer.text.clone(), height, MONOSPACE, STAGE_OVER),
        Some(timer) => (timer.text.clone(), height, MONOSPACE, STAGE_TIMER),
        None => (String::new(), height, MONOSPACE, STAGE_TIMER),
    }
}

fn stage_align(align: livepresenter_api::theme::Align) -> glyphon::cosmic_text::Align {
    match align {
        livepresenter_api::theme::Align::Left => glyphon::cosmic_text::Align::Left,
        livepresenter_api::theme::Align::Center => glyphon::cosmic_text::Align::Center,
        livepresenter_api::theme::Align::Right => glyphon::cosmic_text::Align::Right,
    }
}

fn lay_stage(
    fs: &mut FontSystem,
    text: &str,
    font: &str,
    align: Option<glyphon::cosmic_text::Align>,
    size: f32,
    room: [f32; 2],
    fit: StageFit,
) -> Buffer {
    match fit {
        StageFit::Shrink | StageFit::Fit | StageFit::Fill => {
            fit_box(fs, text, font, align, size, room)
        }
        StageFit::Wrap | StageFit::Clip => {
            let mut buffer = Buffer::new(fs, Metrics::new(size, size * LINE_SPACING));
            buffer.set_size(Some(room[0]), Some(room[1]));
            buffer.set_text(
                text,
                &Attrs::new().family(Family::Name(font)),
                Shaping::Advanced,
                align,
            );
            buffer.shape_until_scroll(fs, false);
            buffer
        }
    }
}

#[derive(Default)]
struct PerStagePreview {
    audience: Option<Picture>,
    stream: Option<Picture>,
}

fn preview_place(
    frame: livepresenter_api::layouts::Frame,
    picture_width: u32,
    picture_height: u32,
    fit: StageFit,
    scale: f32,
) -> (f32, f32, f32, f32) {
    let left = f32::from(frame.x) * scale;
    let top = f32::from(frame.y) * scale;
    let width = f32::from(frame.width) * scale;
    let height = f32::from(frame.height) * scale;
    if !matches!(fit, StageFit::Fit) {
        return (left, top, width, height);
    }
    let picture_width = f32_from(picture_width).max(1.0);
    let picture_height = f32_from(picture_height).max(1.0);
    let fit_scale = (width / picture_width).min(height / picture_height);
    let fitted_width = picture_width * fit_scale;
    let fitted_height = picture_height * fit_scale;
    (
        left + (width - fitted_width) / 2.0,
        top + (height - fitted_height) / 2.0,
        fitted_width,
        fitted_height,
    )
}

/// `text` wrapped to its room's width at the largest size up to `most` whose lines fit its height.
fn fit_box(
    fs: &mut FontSystem,
    text: &str,
    font: &str,
    align: Option<glyphon::cosmic_text::Align>,
    most: f32,
    [width, height]: [f32; 2],
) -> Buffer {
    let mut size = most;
    loop {
        let mut buffer = Buffer::new(fs, Metrics::new(size, size * LINE_SPACING));
        buffer.set_size(Some(width), None);
        buffer.set_text(
            text,
            &Attrs::new().family(Family::Name(font)),
            Shaping::Advanced,
            align,
        );
        buffer.shape_until_scroll(fs, false);
        let lines = buffer.layout_runs().count();
        let tall = f32::from(u16::try_from(lines).unwrap_or(u16::MAX)) * size * LINE_SPACING;
        if tall <= height || size <= STAGE_SMALLEST {
            return buffer;
        }
        size *= 0.9;
    }
}

/// The live page's speaker notes, when the stage shows the slides. A song slide's own notes have
/// words beside them, so only a stage layout's Notes box shows them.
fn stage_notes(stage: &StageView) -> Option<&str> {
    (matches!(stage.shows, StageShows::Slides | StageShows::Chords) && stage.current.is_none())
        .then_some(stage.notes.as_ref())
        .flatten()
        .map(NoteText::as_str)
}

/// The note for the stage over the words, between the clock and the timer, so a message reaches
/// the stage whatever it shows; the notes look has it in place of the words instead.
fn stage_message(stage: &StageView) -> Option<&str> {
    matches!(stage.shows, StageShows::Slides | StageShows::Chords)
        .then_some(stage.note.as_ref())
        .flatten()
        .map(NoteText::as_str)
}

/// Lays the stage message out centred between the clock and the timer, in its own colour.
fn stage_message_laid(fs: &mut FontSystem, message: &str, width: f32) -> Laid {
    let buffer = fit_box(
        fs,
        message,
        SANS,
        Some(glyphon::cosmic_text::Align::Center),
        STAGE_MESSAGE_SIZE,
        [width / 2.0, STAGE_WORDS_TOP - STAGE_MARGIN],
    );
    (
        buffer,
        STAGE_MARGIN + width / 4.0,
        STAGE_MARGIN,
        STAGE_WORDS_TOP,
        STAGE_MESSAGE,
    )
}

/// The live words with their chords, when the stage shows chords and the slide has them.
fn stage_chords(stage: &StageView) -> Option<&str> {
    (stage.shows == StageShows::Chords)
        .then_some(stage.chords.as_ref())
        .flatten()
        .map(SlideText::as_str)
}

/// The words with each chord above the syllable it falls on. A line never wraps, which would part
/// a chord from its syllable; the whole sheet shrinks instead until its widest line and every
/// line fit, as a printed chord chart does.
fn chord_sheet(fs: &mut FontSystem, chorded: &str, room: [f32; 4]) -> Vec<Laid> {
    let [left_edge, top, width, bottom] = room;
    let lines = chord_lines(chorded);
    let widest = lines
        .iter()
        .map(|(words, _)| line_width(&one_line(fs, words, STAGE_WORDS)))
        .fold(1.0_f32, f32::max);
    let rows = f32::from(u16::try_from(lines.len()).unwrap_or(u16::MAX));
    let tall = rows * (1.0 + CHORD_SCALE) * STAGE_WORDS * LINE_SPACING;
    let size = STAGE_WORDS
        * (width / widest)
            .min((bottom - top) / tall.max(1.0))
            .min(1.0);
    let chord_size = size * CHORD_SCALE;
    let mut laid = Vec::new();
    let mut y = top;
    for (words, chords) in lines {
        let buffer = one_line(fs, &words, size);
        let mut free = 0.0_f32;
        for (at, chord) in chords {
            let x = buffer
                .layout_runs()
                .flat_map(|run| run.glyphs.iter())
                .find(|glyph| glyph.start >= at)
                .map_or_else(|| line_width(&buffer), |glyph| glyph.x);
            let left = x.max(free);
            let chord = one_line(fs, &chord, chord_size);
            free = left + line_width(&chord) + chord_size / 2.0;
            laid.push((chord, left_edge + left, y, bottom, STAGE_CHORD));
        }
        let words_top = y + chord_size * LINE_SPACING;
        laid.push((buffer, left_edge, words_top, bottom, STAGE_LIGHT));
        y = words_top + size * LINE_SPACING;
    }
    laid
}

/// Each line's words with its chords taken out, beside each chord and the byte of the words it
/// stands before.
fn chord_lines(chorded: &str) -> Vec<(String, Vec<(usize, String)>)> {
    chorded
        .split('\n')
        .map(|line| {
            let mut words = String::new();
            let mut chords = Vec::new();
            let mut rest = line;
            while let Some((before, after)) = rest.split_once('[') {
                let Some((chord, next)) = after.split_once(']') else {
                    break;
                };
                words.push_str(before);
                chords.push((words.len(), chord.to_owned()));
                rest = next;
            }
            words.push_str(rest);
            (words, chords)
        })
        .collect()
}

fn one_line(fs: &mut FontSystem, text: &str, size: f32) -> Buffer {
    let mut buffer = Buffer::new(fs, Metrics::new(size, size * LINE_SPACING));
    buffer.set_size(None, None);
    buffer.set_text(
        text,
        &Attrs::new().family(Family::Name(SANS)),
        Shaping::Advanced,
        None,
    );
    buffer.shape_until_scroll(fs, false);
    buffer
}

fn line_width(buffer: &Buffer) -> f32 {
    buffer
        .layout_runs()
        .map(|run| run.line_w)
        .fold(0.0_f32, f32::max)
}

/// The stage screen's four pieces of text: words, size, font, alignment, top and colour.
type StagePart<'a> = (
    &'a str,
    f32,
    &'static str,
    glyphon::cosmic_text::Align,
    f32,
    [u8; 3],
);

fn stage_parts(stage: &StageView) -> [StagePart<'_>; 4] {
    let timer = stage.timer.as_ref();
    let notes = stage_notes(stage);
    let (words, next) = match stage.shows {
        _ if notes.is_some() => ("", notes.unwrap_or_default()),
        StageShows::Notes => (stage.note.as_ref().map_or("", NoteText::as_str), ""),
        StageShows::Chords if stage_chords(stage).is_some() => {
            ("", stage.next.as_ref().map_or("", SlideText::as_str))
        }
        StageShows::Slides | StageShows::Chords | StageShows::Audience | StageShows::Blank => (
            stage.current.as_ref().map_or("", SlideText::as_str),
            stage.next.as_ref().map_or("", SlideText::as_str),
        ),
    };
    [
        (
            stage.clock.as_str(),
            STAGE_CORNER,
            MONOSPACE,
            glyphon::cosmic_text::Align::Left,
            STAGE_MARGIN,
            STAGE_LIGHT,
        ),
        (
            timer.map_or("", |timer| timer.text.as_str()),
            STAGE_CORNER,
            MONOSPACE,
            glyphon::cosmic_text::Align::Right,
            STAGE_MARGIN,
            if timer.is_some_and(|timer| timer.seconds < 0) {
                STAGE_OVER
            } else {
                STAGE_TIMER
            },
        ),
        (
            words,
            STAGE_WORDS,
            SANS,
            glyphon::cosmic_text::Align::Left,
            STAGE_WORDS_TOP,
            STAGE_LIGHT,
        ),
        (
            next,
            STAGE_NEXT,
            SANS,
            glyphon::cosmic_text::Align::Left,
            if notes.is_some() {
                STAGE_NOTES_TOP
            } else {
                STAGE_NEXT_TOP
            },
            if notes.is_some() {
                STAGE_LIGHT
            } else {
                STAGE_DIM
            },
        ),
    ]
}

fn message_room() -> f32 {
    canvas_height() / 4.0 - 2.0 * MESSAGE_PAD
}

/// The whole lines of a message that fit its band; the rest are cut rather than half drawn.
fn shown_height(buffer: &Buffer) -> f32 {
    let line = buffer.metrics().line_height;
    text_height(buffer).min((message_room() / line).floor() * line)
}

#[allow(clippy::cast_possible_truncation)]
fn pixel(at: f32) -> i32 {
    at.round() as i32
}

fn text_height(buffer: &Buffer) -> f32 {
    buffer
        .layout_runs()
        .map(|run| run.line_top + run.line_height)
        .fold(0.0_f32, f32::max)
}

impl PageDrawing {
    fn new(device: &wgpu::Device, format: wgpu::TextureFormat) -> Self {
        let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("page shader"),
            source: wgpu::ShaderSource::Wgsl(include_str!("page.wgsl").into()),
        });
        let layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("page layout"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::VERTEX_FRAGMENT,
                    ty: wgpu::BindingType::Buffer {
                        ty: wgpu::BufferBindingType::Uniform,
                        has_dynamic_offset: false,
                        min_binding_size: wgpu::BufferSize::new(PLACE_BYTES),
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        multisampled: false,
                        view_dimension: wgpu::TextureViewDimension::D2,
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 2,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: None,
                },
            ],
        });
        let pipeline_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("page pipeline layout"),
            bind_group_layouts: &[Some(&layout)],
            ..Default::default()
        });
        let make = |label, blend| {
            device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
                label: Some(label),
                layout: Some(&pipeline_layout),
                vertex: wgpu::VertexState {
                    module: &shader,
                    entry_point: Some("vs_main"),
                    buffers: &[],
                    compilation_options: wgpu::PipelineCompilationOptions::default(),
                },
                fragment: Some(wgpu::FragmentState {
                    module: &shader,
                    entry_point: Some("fs_main"),
                    targets: &[Some(wgpu::ColorTargetState {
                        format,
                        blend: Some(blend),
                        write_mask: wgpu::ColorWrites::default(),
                    })],
                    compilation_options: wgpu::PipelineCompilationOptions {
                        constants: &[("srgb", if format.is_srgb() { 1.0 } else { 0.0 })],
                        ..Default::default()
                    },
                }),
                primitive: wgpu::PrimitiveState {
                    topology: wgpu::PrimitiveTopology::TriangleStrip,
                    ..Default::default()
                },
                depth_stencil: None,
                multisample: wgpu::MultisampleState::default(),
                cache: None,
                multiview_mask: None,
            })
        };
        let pipeline = make("page pipeline", wgpu::BlendState::ALPHA_BLENDING);
        let clearing = wgpu::BlendComponent {
            src_factor: wgpu::BlendFactor::Zero,
            dst_factor: wgpu::BlendFactor::OneMinusSrcAlpha,
            operation: wgpu::BlendOperation::Add,
        };
        let cut = make(
            "mask cut pipeline",
            wgpu::BlendState {
                color: clearing,
                alpha: clearing,
            },
        );
        let sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            label: Some("page sampler"),
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            mipmap_filter: wgpu::MipmapFilterMode::Linear,
            ..Default::default()
        });
        Self {
            pipeline,
            cut,
            over: make("page copy pipeline", wgpu::BlendState::REPLACE),
            layout,
            sampler,
        }
    }

    fn upload(&self, device: &wgpu::Device, queue: &wgpu::Queue, picture: &Picture) -> Page {
        let place = fitted(picture.width, picture.height);
        self.upload_at(device, queue, picture, place)
    }

    /// Uploads `picture` to draw stretched over `place`: its left, top, right and bottom edges
    /// in clip space.
    fn upload_at(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        picture: &Picture,
        place: [f32; 4],
    ) -> Page {
        self.upload_levels(device, queue, std::slice::from_ref(picture), place)
    }

    /// As [`Self::upload_at`], with each halving of the picture after it.
    fn upload_levels(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        levels: &[Picture],
        place: [f32; 4],
    ) -> Page {
        let size = levels.first().map_or_else(wgpu::Extent3d::default, size_of);
        let texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("page"),
            size,
            mip_level_count: u32::try_from(levels.len()).unwrap_or(1),
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8UnormSrgb,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
        });
        for (level, picture) in (0..).zip(levels) {
            write_level(queue, &texture, level, picture);
        }
        self.page(device, queue, texture, place)
    }

    /// Binds `texture` to draw stretched over `place`, fully opaque.
    fn page(
        &self,
        device: &wgpu::Device,
        queue: &wgpu::Queue,
        texture: wgpu::Texture,
        place: [f32; 4],
    ) -> Page {
        let buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("page place"),
            size: PLACE_BYTES,
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });
        queue.write_buffer(&buffer, 0, &place_bytes(place, 1.0));
        let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
        let bind = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("page"),
            layout: &self.layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: buffer.as_entire_binding(),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: wgpu::BindingResource::TextureView(&view),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: wgpu::BindingResource::Sampler(&self.sampler),
                },
            ],
        });
        Page {
            bind,
            texture,
            place: buffer,
        }
    }
}

/// A page's place and opacity as its uniform holds them, showing all of its texture.
fn place_bytes(place: [f32; 4], opacity: f32) -> [u8; 48] {
    crop_bytes(place, opacity, fit::WHOLE)
}

/// A page's place and opacity as its uniform holds them, showing the `shown` part of its texture.
fn crop_bytes(place: [f32; 4], opacity: f32, shown: [f32; 4]) -> [u8; 48] {
    uniform_bytes(place, [opacity, 0.0, 0.0, 0.0], shown)
}

/// A fitted output's picture, whole and opaque, its colour changed by `adjust`.
fn adjusted_bytes(
    place: [f32; 4],
    shown: [f32; 4],
    [brightness, contrast, saturation]: [f32; 3],
) -> [u8; 48] {
    uniform_bytes(place, [1.0, brightness, contrast, saturation], shown)
}

fn uniform_bytes(place: [f32; 4], shade: [f32; 4], shown: [f32; 4]) -> [u8; 48] {
    let mut bytes = [0; 48];
    for (slot, value) in bytes
        .as_chunks_mut::<4>()
        .0
        .iter_mut()
        .zip(place.iter().chain(&shade).chain(&shown))
    {
        *slot = value.to_ne_bytes();
    }
    bytes
}

fn write_picture(queue: &wgpu::Queue, texture: &wgpu::Texture, picture: &Picture) {
    write_level(queue, texture, 0, picture);
}

const fn size_of(picture: &Picture) -> wgpu::Extent3d {
    wgpu::Extent3d {
        width: picture.width,
        height: picture.height,
        depth_or_array_layers: 1,
    }
}

fn write_level(queue: &wgpu::Queue, texture: &wgpu::Texture, level: u32, picture: &Picture) {
    queue.write_texture(
        wgpu::TexelCopyTextureInfo {
            mip_level: level,
            ..texture.as_image_copy()
        },
        &picture.rgba,
        wgpu::TexelCopyBufferLayout {
            offset: 0,
            bytes_per_row: Some(picture.width * 4),
            rows_per_image: Some(picture.height),
        },
        size_of(picture),
    );
}

const PLACE_BYTES: u64 = 48;

/// The left, top, right and bottom edges, in clip space, of a picture `width` by `height`
/// filling the canvas as `scaling` says.
fn scaled(scaling: Scaling, width: u32, height: u32) -> [f32; 4] {
    match scaling {
        Scaling::Fit => fitted(width, height),
        Scaling::Fill => {
            let scale = (canvas_width() / f32_from(width)).max(canvas_height() / f32_from(height));
            let across = f32_from(width) * scale / canvas_width();
            let down = f32_from(height) * scale / canvas_height();
            [-across, down, across, -down]
        }
        Scaling::Stretch => [-1.0, 1.0, 1.0, -1.0],
    }
}

/// The left, top, right and bottom edges, in clip space, of a picture as large as the canvas
/// holds it with its shape kept.
fn fitted(width: u32, height: u32) -> [f32; 4] {
    let scale = (canvas_width() / f32_from(width)).min(canvas_height() / f32_from(height));
    let across = f32_from(width) * scale / canvas_width();
    let down = f32_from(height) * scale / canvas_height();
    [-across, down, across, -down]
}

/// The family names of the fonts installed on this computer, each by its first (English) name,
/// without the bundled ones or the system's hidden ones, whose names start with a dot.
pub(crate) fn installed_fonts() -> livepresenter_api::FontList {
    let mut db = glyphon::cosmic_text::fontdb::Database::new();
    db.load_system_fonts();
    let mut fonts: Vec<_> = db
        .faces()
        .filter_map(|face| face.families.first().map(|(name, _)| name.clone()))
        .filter(|name| !name.starts_with('.') && ![SANS, SERIF, MONOSPACE].contains(&name.as_str()))
        .filter_map(|name| livepresenter_api::FontName::try_from(name).ok())
        .collect();
    fonts.sort();
    fonts.dedup();
    livepresenter_api::FontList { fonts }
}

/// Where a prop goes: in its corner at its size, else as large as the canvas holds it.
fn prop_at(width: u32, height: u32, place: Option<PropPlace>) -> [f32; 4] {
    place.map_or_else(
        || fitted(width, height),
        |place| cornered(width, height, place),
    )
}

/// Far enough in from the screen's edges that a corner prop clears a projector's overscan.
const PROP_INSET: f32 = 48.0;

/// The left, top, right and bottom edges, in clip space, of a picture set in a corner at a
/// share of the canvas's width with its shape kept.
fn cornered(width: u32, height: u32, place: PropPlace) -> [f32; 4] {
    let wide = canvas_width() * f32::from(place.width.get()) / 100.0;
    let tall = wide * f32_from(height) / f32_from(width);
    let (across, down) = (2.0 * wide / canvas_width(), 2.0 * tall / canvas_height());
    let (inset_x, inset_y) = (
        2.0 * PROP_INSET / canvas_width(),
        2.0 * PROP_INSET / canvas_height(),
    );
    let left = match place.corner {
        Corner::TopLeft | Corner::BottomLeft => -1.0 + inset_x,
        Corner::TopRight | Corner::BottomRight => 1.0 - inset_x - across,
    };
    let top = match place.corner {
        Corner::TopLeft | Corner::TopRight => 1.0 - inset_y,
        Corner::BottomLeft | Corner::BottomRight => -1.0 + inset_y + down,
    };
    [left, top, left + across, top - down]
}

/// The system's fonts stay loaded so words in a script the bundled fonts lack still show.
pub(crate) fn bundled_fonts() -> FontSystem {
    let mut fonts = FontSystem::new();
    for font in FONTS {
        fonts.db_mut().load_font_data(font.to_vec());
    }
    fonts
}

/// A render pass clears in linear light when the target is sRGB, so a theme's sRGB colour is
/// decoded first; otherwise the screen would show a lighter shade than the theme names.
/// Draws the last slide over the next, except the `uncovered` share of the screen from its left
/// edge that a wipe has reached.
#[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
fn draw_from(pass: &mut wgpu::RenderPass<'_>, from: &Page, uncovered: f32, size: (u32, u32)) {
    let (width, height) = size;
    let left = width.min((uncovered.clamp(0.0, 1.0) * f32_from(width)).round() as u32);
    if left == width {
        return;
    }
    pass.set_scissor_rect(left, 0, width - left, height);
    pass.set_bind_group(0, &from.bind, &[]);
    pass.draw(0..4, 0..1);
    pass.set_scissor_rect(0, 0, width, height);
}

/// How much light an sRGB `value` gives.
fn linear(value: f64) -> f64 {
    if value <= 0.040_45 {
        value / 12.92
    } else {
        ((value + 0.055) / 1.055).powf(2.4)
    }
}

/// `bgra`'s colour with the alpha multiplied into it, in linear light, taken out: a receiver of
/// NDI multiplies it in itself.
pub fn straighten(mut bgra: Vec<u8>) -> Vec<u8> {
    static STRAIGHT: OnceLock<Vec<Vec<u8>>> = OnceLock::new();
    #[allow(clippy::cast_possible_truncation, clippy::cast_sign_loss)]
    let straight = |value: u8, alpha: u8| {
        let light = (linear(f64::from(value) / 255.0) * 255.0 / f64::from(alpha.max(1))).min(1.0);
        let shown = if light <= 0.003_130_8 {
            light * 12.92
        } else {
            1.055 * light.powf(1.0 / 2.4) - 0.055
        };
        (shown * 255.0).round() as u8
    };
    let table = STRAIGHT.get_or_init(|| {
        (0..=u8::MAX)
            .map(|alpha| (0..=u8::MAX).map(|value| straight(value, alpha)).collect())
            .collect()
    });
    for pixel in bgra.as_chunks_mut::<4>().0 {
        if let [blue, green, red, alpha @ 1..=254] = pixel
            && let Some(row) = table.get(usize::from(*alpha))
        {
            for colour in [blue, green, red] {
                *colour = row.get(usize::from(*colour)).copied().unwrap_or(*colour);
            }
        }
    }
    bgra
}

fn clear_color(Rgb(channels): Rgb, format: wgpu::TextureFormat) -> wgpu::Color {
    let decode = |channel: u8| {
        let value = f64::from(channel) / 255.0;
        if format.is_srgb() {
            linear(value)
        } else {
            value
        }
    };
    let [red, green, blue] = channels;
    wgpu::Color {
        r: decode(red),
        g: decode(green),
        b: decode(blue),
        a: 1.0,
    }
}

/// The audience canvas's width now. One engine draws every audience slide at one shape.
static CANVAS_WIDE: AtomicU32 = AtomicU32::new(CANVAS_WIDTH);

/// The audience canvas's width and height in pixels.
pub fn canvas() -> (u32, u32) {
    (CANVAS_WIDE.load(Ordering::Relaxed), CANVAS_HEIGHT)
}

/// At least `width` wide in the shape of `wide` by `high`: never larger than that, nor so small
/// that whole pixels lose the shape.
fn narrowed((wide, high): (u32, u32), width: u32) -> (u32, u32) {
    let height = (width.min(wide) * high)
        .div_ceil(wide)
        .clamp(high / 4, high);
    ((height * wide).div_ceil(high), height)
}

/// The largest size of the canvas's shape that fits in `width` by `height`. The canvas's width is
/// rounded to whole pixels, so a target within two of them has the canvas's own shape.
fn inside((wide, high): (u32, u32), width: u32, height: u32) -> (u32, u32) {
    let (across, down) = (width * high, wide * height);
    if across.abs_diff(down) <= 2 * height {
        (width, height)
    } else if across > down {
        ((down / high).max(1), height)
    } else {
        (width, (across / wide).max(1))
    }
}

/// Gives the audience canvas the shape of a `width` by `height` display, or 16:9 with None,
/// saying whether its width changed.
pub fn shape_canvas(display: Option<(u32, u32)>) -> bool {
    let wide = display.map_or(CANVAS_WIDTH, |(width, height)| {
        canvas_width_for(width, height)
    });
    CANVAS_WIDE.swap(wide, Ordering::Relaxed) != wide
}

/// The verify loops capture the stage at this size, such as `3840x2160`, to see it as a display of
/// that size shows it; `STAGE_SIZE` otherwise.
const STAGE_FRAME_ENV: &str = "LIVEPRESENTER_STAGE_FRAME";

fn stage_frame() -> (u32, u32) {
    std::env::var(STAGE_FRAME_ENV)
        .ok()
        .and_then(|size| {
            let (width, height) = size.split_once('x')?;
            Some((width.parse().ok()?, height.parse().ok()?))
        })
        .unwrap_or(STAGE_SIZE)
}

fn canvas_width() -> f32 {
    f32_from(canvas().0)
}

/// Whether the box covers the whole screen.
pub fn fills_canvas(frame: Frame) -> bool {
    let (width, height) = canvas();
    (frame.x, frame.y) == (0, 0)
        && u32::from(frame.width) >= width
        && u32::from(frame.height) >= height
}

fn canvas_height() -> f32 {
    f32_from(CANVAS_HEIGHT)
}

#[allow(clippy::cast_precision_loss)]
fn f32_from(pixels: u32) -> f32 {
    pixels as f32
}

/// A canvas read back from the GPU. It is made a PNG away from the event loop: on a busy Mac that
/// takes seconds, and every other request to the screens would wait behind it and time out.
pub struct Capture {
    pixels: Vec<u8>,
    bgra: bool,
    size: (u32, u32),
    moving: bool,
}

impl std::fmt::Debug for Capture {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        write!(f, "Capture({} bytes)", self.pixels.len())
    }
}

impl Capture {
    /// The pattern as large as the stage canvas or, with `stage` false, the audience one.
    pub fn pattern(pattern: Pattern, stage: bool) -> Self {
        let size = if stage { STAGE_SIZE } else { canvas() };
        Self {
            pixels: pattern::rgba(pattern, size.0, size.1),
            bgra: false,
            size,
            moving: false,
        }
    }

    /// Whether the screen was still moving to the next slide when it was drawn.
    pub const fn moving(&self) -> bool {
        self.moving
    }

    pub fn png(self) -> Result<Vec<u8>> {
        let rgba = if self.bgra {
            swap_red_blue(self.pixels)
        } else {
            self.pixels
        };
        encode_png(&rgba, self.size.0, self.size.1)
    }
}

pub(crate) fn encode_png(rgba: &[u8], width: u32, height: u32) -> Result<Vec<u8>> {
    let mut png_bytes = Vec::new();
    let mut encoder = png::Encoder::new(&mut png_bytes, width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    // fdeflate's fast mode: a phone photo's page in a tenth of the time, and no bigger.
    encoder.set_compression(png::Compression::Fast);
    encoder
        .write_header()
        .and_then(|mut writer| writer.write_image_data(rgba))
        .context("encoding the frame as PNG")?;
    Ok(png_bytes)
}

/// `pattern` drawn at `width` by `height`, as 8-bit BGRA rows with no padding.
pub fn pattern_bgra(pattern: Pattern, width: u32, height: u32) -> Vec<u8> {
    swap_red_blue(pattern::rgba(pattern, width, height))
}

fn swap_red_blue(mut pixels: Vec<u8>) -> Vec<u8> {
    for pixel in pixels.as_chunks_mut::<4>().0 {
        pixel.swap(0, 2);
    }
    pixels
}

async fn open_gpu(
    window: Option<Arc<Window>>,
) -> Result<(
    wgpu::Instance,
    wgpu::Adapter,
    wgpu::Device,
    wgpu::Queue,
    wgpu::TextureFormat,
    Option<WindowTarget>,
)> {
    let instance =
        wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle_from_env());
    let surface = match &window {
        Some(window) => Some((
            instance
                .create_surface(Arc::clone(window))
                .context("creating the window surface")?,
            window.inner_size(),
        )),
        None => None,
    };
    let adapter = instance
        .request_adapter(&wgpu::RequestAdapterOptions {
            compatible_surface: surface.as_ref().map(|(surface, _)| surface),
            ..Default::default()
        })
        .await
        .context("no GPU adapter can draw the audience screen")?;
    tracing::info!(adapter = ?adapter.get_info(), "GPU adapter chosen");
    let (device, queue) = adapter
        .request_device(&wgpu::DeviceDescriptor {
            required_limits: wgpu::Limits {
                max_texture_dimension_2d: adapter.limits().max_texture_dimension_2d,
                ..wgpu::Limits::default()
            },
            ..Default::default()
        })
        .await
        .context("opening the GPU device")?;
    let (format, window) = target(surface, &adapter, &device)?;
    Ok((instance, adapter, device, queue, format, window))
}

/// The window's surface, set up in a format it offers, or the offscreen format without one.
fn target(
    surface: Option<(wgpu::Surface<'static>, winit::dpi::PhysicalSize<u32>)>,
    adapter: &wgpu::Adapter,
    device: &wgpu::Device,
) -> Result<(wgpu::TextureFormat, Option<WindowTarget>)> {
    Ok(match surface {
        Some((surface, size)) => {
            let capabilities = surface.get_capabilities(adapter);
            let format = capabilities
                .formats
                .iter()
                .copied()
                .find(wgpu::TextureFormat::is_srgb)
                .or_else(|| capabilities.formats.first().copied())
                .ok_or_else(|| anyhow!("the window surface offers no texture format"))?;
            let most = device.limits().max_texture_dimension_2d;
            let config = wgpu::SurfaceConfiguration {
                usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
                format,
                color_space: wgpu::SurfaceColorSpace::Auto,
                width: size.width.clamp(1, most),
                height: size.height.clamp(1, most),
                present_mode: wgpu::PresentMode::AutoVsync,
                desired_maximum_frame_latency: 2,
                alpha_mode: wgpu::CompositeAlphaMode::Auto,
                view_formats: vec![],
            };
            surface.configure(device, &config);
            (
                format,
                Some(WindowTarget {
                    surface,
                    config,
                    unseen: None,
                    missed: None,
                }),
            )
        }
        None => (OFFSCREEN_FORMAT, None),
    })
}

/// The slide's copyright line, small and centred along the bottom of the screen.
fn credit(fs: &mut FontSystem, line: &str, style: &TextStyle) -> TextBox {
    let small = BoxStyle {
        size: FontSize::try_from(COPYRIGHT_SIZE).ok(),
        align: Some(Align::Center),
        position: Some(Position::Bottom),
        ..BoxStyle::default()
    };
    let rect = [
        COPYRIGHT_GAP,
        0.0,
        canvas_width() - 2.0 * COPYRIGHT_GAP,
        canvas_height() - COPYRIGHT_GAP,
    ];
    let mut credit = TextBox::new(fs);
    credit.lay_out(fs, line, style, &small, rect);
    credit
}
