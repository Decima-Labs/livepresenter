//! A lower third: a name over a second line in a band low on the left, set in the lower-third
//! theme. It shows on the stream and the Words Overlay, and on the audience screen only when asked.

use anyhow::{Context, Result};
use glyphon::{Attrs, Color, Family, Metrics, Shaping, TextArea, TextBounds};
use livepresenter_api::lower_thirds::{LowerThirdOn, ShowLowerThird};
use livepresenter_api::screens::MovingScreen;
use livepresenter_api::theme::{FontFamily, LINE_SPACING, Rgb, Theme};

use super::{
    MONOSPACE, Page, Picture, Renderer, SANS, SERIF, bold, canvas_height, canvas_width, pixel,
    place_bytes, text_height,
};

/// The band sits this far in from the left edge and up from the bottom, inside a broadcast's
/// title-safe area.
const INSET: f32 = 120.0;
const PAD: f32 = 28.0;
/// A theme made for full-screen words would make a name too big for a lower third.
const NAME_MAX: f32 = 72.0;
/// Without a translation style in the theme, the second line is this much smaller than the name.
const SECOND: f32 = 0.6;
/// The band lets a little of the picture through, as a message's does.
const BAND_ALPHA: u8 = 224;

pub(super) struct Lower {
    band: Page,
    /// The band's left, top, right and bottom edges on the canvas.
    edges: [f32; 4],
    top: f32,
    audience: bool,
}

impl Lower {
    /// Puts the band where its edges are on the canvas as it is now shaped.
    pub(super) fn replace(&self, queue: &wgpu::Queue) {
        queue.write_buffer(&self.band.place, 0, &place_bytes(clip(self.edges), 1.0));
    }
}

/// A box's left, top, right and bottom edges on the canvas, in clip space.
fn clip([left, top, right, bottom]: [f32; 4]) -> [f32; 4] {
    let x = |at: f32| 2.0 * at / canvas_width() - 1.0;
    let y = |at: f32| 1.0 - 2.0 * at / canvas_height();
    [x(left), y(top), x(right), y(bottom)]
}

fn color(Rgb([red, green, blue]): Rgb) -> Color {
    Color::rgb(red, green, blue)
}

impl Renderer {
    /// Lays out a lower third in `theme`; None takes it down.
    pub fn set_lower_third(&mut self, shown: Option<(&ShowLowerThird, &Theme)>) {
        let Some((shown, theme)) = shown else {
            self.lower = None;
            return;
        };
        let style = &theme.text;
        let size = f32::from(style.size.get()).min(NAME_MAX);
        let (second, second_color) =
            theme
                .translation
                .map_or((size * SECOND, style.color), |translation| {
                    (
                        f32::from(translation.size.get()).min(size),
                        translation.color,
                    )
                });
        let name = match style.font {
            FontFamily::Sans => SANS,
            FontFamily::Serif => SERIF,
            FontFamily::Monospace => MONOSPACE,
        };
        let plain = Attrs::new().family(Family::Name(name));
        let mut spans = vec![(
            shown.name.as_str(),
            plain.clone().weight(bold(name)).color(color(style.color)),
        )];
        if let Some(line) = &shown.second {
            spans.push(("\n", plain.clone()));
            spans.push((
                line.as_str(),
                plain
                    .clone()
                    .color(color(second_color))
                    .metrics(Metrics::new(second, second * LINE_SPACING)),
            ));
        }
        let text = &mut self.lower_text;
        text.set_metrics(Metrics::new(size, size * LINE_SPACING));
        text.set_size(Some(canvas_width() - 2.0 * (INSET + PAD)), None);
        text.set_rich_text(
            spans,
            &plain,
            Shaping::Advanced,
            Some(glyphon::cosmic_text::Align::Left),
        );
        text.shape_until_scroll(&mut self.font_system, false);
        let wide = text
            .layout_runs()
            .map(|run| run.line_w)
            .fold(0.0_f32, f32::max);
        let bottom = canvas_height() - INSET;
        let top = (bottom - text_height(text) - 2.0 * PAD).max(0.0);
        let right = INSET + wide + 2.0 * PAD;
        let Rgb([red, green, blue]) = theme.background;
        let band = Picture {
            width: 1,
            height: 1,
            rgba: vec![red, green, blue, BAND_ALPHA],
        };
        let edges = [INSET, top, right, bottom];
        let band = self
            .pages
            .upload_at(&self.device, &self.queue, &band, clip(edges));
        self.lower = Some(Lower {
            band,
            edges,
            top: top + PAD,
            audience: shown.on == LowerThirdOn::StreamAndAudience,
        });
    }

    /// Whether the feed of `screen` shows the lower third: the stream always, the audience screen,
    /// and the stage showing it, only when the operator put it on both.
    pub(super) fn lower_shows(&self, screen: Option<MovingScreen>) -> bool {
        self.lower
            .as_ref()
            .is_some_and(|lower| lower.audience || screen == Some(MovingScreen::Stream))
    }

    pub(super) fn prepare_lower(&mut self, scale: f32, width: u32, height: u32) -> Result<()> {
        let Some(lower) = &self.lower else {
            return Ok(());
        };
        self.lowering
            .prepare(
                &self.device,
                &self.queue,
                &mut self.font_system,
                &mut self.atlas,
                &self.viewport,
                [TextArea {
                    buffer: &self.lower_text,
                    left: (INSET + PAD) * scale,
                    top: lower.top * scale,
                    scale,
                    bounds: TextBounds {
                        left: 0,
                        top: 0,
                        right: i32::try_from(width).unwrap_or(i32::MAX),
                        bottom: pixel((canvas_height() - INSET) * scale)
                            .min(i32::try_from(height).unwrap_or(i32::MAX)),
                    },
                    default_color: Color::rgb(255, 255, 255),
                    custom_glyphs: &[],
                }],
                &mut self.swash_cache,
            )
            .context("preparing the lower third")
    }

    pub(super) fn draw_lower(&self, pass: &mut wgpu::RenderPass<'_>) -> Result<()> {
        let Some(lower) = &self.lower else {
            return Ok(());
        };
        pass.set_pipeline(&self.pages.pipeline);
        pass.set_bind_group(0, &lower.band.bind, &[]);
        pass.draw(0..4, 0..1);
        self.lowering
            .render(&self.atlas, &self.viewport, pass)
            .context("drawing the lower third")
    }
}
