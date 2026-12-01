use std::sync::Arc;

use anyhow::{Context, Result, anyhow};
use glyphon::{
    Attrs, Buffer, Cache, Color, Family, FontSystem, Metrics, Resolution, Shaping, SwashCache,
    TextArea, TextAtlas, TextBounds, TextRenderer, Viewport,
};
use livepresenter_api::Live;
use livepresenter_api::library::Slide;
use livepresenter_api::theme::{
    Align, CANVAS_HEIGHT, CANVAS_WIDTH, FontFamily, LINE_SPACING, Position, Rgb, Theme,
};
use winit::window::Window;

/// What a Mac's window surface offers first, so headless frames match windowed ones.
const OFFSCREEN_FORMAT: wgpu::TextureFormat = wgpu::TextureFormat::Bgra8UnormSrgb;
const BLANK: Rgb = Rgb([0, 0, 0]);
const SANS: &str = "Mona Sans";
const SERIF: &str = "Source Serif 4";
const MONOSPACE: &str = "DM Mono";
const FONTS: [&[u8]; 3] = [
    include_bytes!("../fonts/MonaSans.ttf"),
    include_bytes!("../fonts/SourceSerif4-Regular.ttf"),
    include_bytes!("../fonts/DMMono-Regular.ttf"),
];

pub struct Renderer {
    device: wgpu::Device,
    queue: wgpu::Queue,
    format: wgpu::TextureFormat,
    window: Option<WindowTarget>,
    font_system: FontSystem,
    swash_cache: SwashCache,
    viewport: Viewport,
    atlas: TextAtlas,
    glyphs: TextRenderer,
    words: Buffer,
    background: Rgb,
    text_color: Rgb,
    position: Position,
    margin: f32,
}

struct WindowTarget {
    surface: wgpu::Surface<'static>,
    config: wgpu::SurfaceConfiguration,
}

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

impl Renderer {
    /// Draws into `window` when given; without one it renders only offscreen, for `frame`.
    pub async fn new(window: Option<Arc<Window>>) -> Result<Self> {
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
            .request_device(&wgpu::DeviceDescriptor::default())
            .await
            .context("opening the GPU device")?;
        let (format, window) = match surface {
            Some((surface, size)) => {
                let capabilities = surface.get_capabilities(&adapter);
                let format = capabilities
                    .formats
                    .iter()
                    .copied()
                    .find(wgpu::TextureFormat::is_srgb)
                    .or_else(|| capabilities.formats.first().copied())
                    .ok_or_else(|| anyhow!("the window surface offers no texture format"))?;
                let config = wgpu::SurfaceConfiguration {
                    usage: wgpu::TextureUsages::RENDER_ATTACHMENT,
                    format,
                    color_space: wgpu::SurfaceColorSpace::Auto,
                    width: size.width.max(1),
                    height: size.height.max(1),
                    present_mode: wgpu::PresentMode::AutoVsync,
                    desired_maximum_frame_latency: 2,
                    alpha_mode: wgpu::CompositeAlphaMode::Auto,
                    view_formats: vec![],
                };
                surface.configure(&device, &config);
                (format, Some(WindowTarget { surface, config }))
            }
            None => (OFFSCREEN_FORMAT, None),
        };

        let mut font_system = bundled_fonts();
        let cache = Cache::new(&device);
        let viewport = Viewport::new(&device, &cache);
        let mut atlas = TextAtlas::new(&device, &queue, &cache, format);
        let glyphs =
            TextRenderer::new(&mut atlas, &device, wgpu::MultisampleState::default(), None);
        let words = Buffer::new(&mut font_system, Metrics::new(16.0, 20.0));
        Ok(Self {
            device,
            queue,
            format,
            window,
            font_system,
            swash_cache: SwashCache::new(),
            viewport,
            atlas,
            glyphs,
            words,
            background: BLANK,
            text_color: BLANK,
            position: Position::Middle,
            margin: 0.0,
        })
    }

    /// Lays out what is live in its theme. With nothing live, or no theme, the screen is black.
    pub fn set_live(&mut self, live: &Live, look: Option<&Theme>) {
        let text = match live {
            Live::Text { text, .. }
            | Live::Cue {
                slide: Slide::Text { text, .. },
                ..
            } => Some(text),
            Live::Cue { .. } | Live::Nothing => None,
        };
        let (Some(text), Some(look)) = (text, look) else {
            self.background = BLANK;
            self.words
                .set_text("", &Attrs::new(), Shaping::Advanced, None);
            return;
        };
        let text = text.as_str();
        let style = &look.text;
        let size = f32::from(style.size.get());
        let margin = f32::from(style.margin.get());
        self.background = look.background;
        self.text_color = style.color;
        self.position = style.position;
        self.margin = margin;
        let fs = &mut self.font_system;
        self.words
            .set_metrics(Metrics::new(size, size * LINE_SPACING));
        self.words.set_size(
            Some((canvas_width() - 2.0 * margin).max(size)),
            Some((canvas_height() - 2.0 * margin).max(size * LINE_SPACING)),
        );
        let family = Family::Name(match style.font {
            FontFamily::Sans => SANS,
            FontFamily::Serif => SERIF,
            FontFamily::Monospace => MONOSPACE,
        });
        let align = match style.align {
            Align::Left => glyphon::cosmic_text::Align::Left,
            Align::Center => glyphon::cosmic_text::Align::Center,
            Align::Right => glyphon::cosmic_text::Align::Right,
        };
        self.words.set_text(
            text,
            &Attrs::new().family(family),
            Shaping::Advanced,
            Some(align),
        );
        self.words.shape_until_scroll(fs, false);
    }

    pub fn resize(&mut self, width: u32, height: u32) {
        if let Some(target) = &mut self.window {
            target.config.width = width.max(1);
            target.config.height = height.max(1);
            target.surface.configure(&self.device, &target.config);
        }
    }

    pub fn present(&mut self) -> Result<()> {
        let Some(target) = &self.window else {
            return Ok(());
        };
        let frame = match target.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(frame)
            | wgpu::CurrentSurfaceTexture::Suboptimal(frame) => frame,
            other => {
                target.surface.configure(&self.device, &target.config);
                return Err(anyhow!("the window surface wasn't ready: {other:?}"));
            }
        };
        let view = frame
            .texture
            .create_view(&wgpu::TextureViewDescriptor::default());
        let (width, height) = (target.config.width, target.config.height);
        self.draw(&view, width, height)?;
        self.queue.present(frame);
        Ok(())
    }

    pub fn capture_png(&mut self) -> Result<Vec<u8>> {
        let format = self.format;
        let texture = self.device.create_texture(&wgpu::TextureDescriptor {
            label: Some("audience capture"),
            size: wgpu::Extent3d {
                width: CANVAS_WIDTH,
                height: CANVAS_HEIGHT,
                depth_or_array_layers: 1,
            },
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format,
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
        });
        let view = texture.create_view(&wgpu::TextureViewDescriptor::default());
        self.draw(&view, CANVAS_WIDTH, CANVAS_HEIGHT)?;

        let row_bytes = CANVAS_WIDTH * 4;
        let padded_row_bytes = row_bytes.next_multiple_of(wgpu::COPY_BYTES_PER_ROW_ALIGNMENT);
        let readback = self.device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("audience readback"),
            size: u64::from(padded_row_bytes) * u64::from(CANVAS_HEIGHT),
            usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
            mapped_at_creation: false,
        });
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
                    rows_per_image: Some(CANVAS_HEIGHT),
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
        let mut rgba = Vec::with_capacity((row_bytes * CANVAS_HEIGHT) as usize);
        for row in padded.chunks_exact(padded_row_bytes as usize) {
            for pixel in row
                .get(..row_bytes as usize)
                .unwrap_or_default()
                .chunks_exact(4)
            {
                if let [a, b, c, alpha] = *pixel {
                    if bgra {
                        rgba.extend_from_slice(&[c, b, a, alpha]);
                    } else {
                        rgba.extend_from_slice(&[a, b, c, alpha]);
                    }
                }
            }
        }
        drop(padded);
        readback.unmap();
        encode_png(&rgba, CANVAS_WIDTH, CANVAS_HEIGHT)
    }

    fn draw(&mut self, view: &wgpu::TextureView, width: u32, height: u32) -> Result<()> {
        let scale = f32_from(width) / canvas_width();
        let text_height = self
            .words
            .layout_runs()
            .map(|run| run.line_top + run.line_height)
            .fold(0.0_f32, f32::max);
        let top = match self.position {
            Position::Top => self.margin,
            Position::Middle => (canvas_height() - text_height) / 2.0,
            Position::Bottom => canvas_height() - self.margin - text_height,
        };
        let Rgb([red, green, blue]) = self.text_color;
        self.viewport
            .update(&self.queue, Resolution { width, height });
        self.glyphs
            .prepare(
                &self.device,
                &self.queue,
                &mut self.font_system,
                &mut self.atlas,
                &self.viewport,
                [TextArea {
                    buffer: &self.words,
                    left: self.margin * scale,
                    top: top * scale,
                    scale,
                    bounds: TextBounds {
                        left: 0,
                        top: 0,
                        right: i32::try_from(width).unwrap_or(i32::MAX),
                        bottom: i32::try_from(height).unwrap_or(i32::MAX),
                    },
                    default_color: Color::rgb(red, green, blue),
                    custom_glyphs: &[],
                }],
                &mut self.swash_cache,
            )
            .context("preparing the slide text")?;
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
                        load: wgpu::LoadOp::Clear(clear_color(self.background, self.format)),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                ..Default::default()
            });
            self.glyphs
                .render(&self.atlas, &self.viewport, &mut pass)
                .context("drawing the slide text")?;
        }
        self.queue.submit([encoder.finish()]);
        self.atlas.trim();
        Ok(())
    }
}

/// The system's fonts stay loaded so words in a script the bundled fonts lack still show.
fn bundled_fonts() -> FontSystem {
    let mut fonts = FontSystem::new();
    for font in FONTS {
        fonts.db_mut().load_font_data(font.to_vec());
    }
    fonts
}

/// A render pass clears in linear light when the target is sRGB, so a theme's sRGB colour is
/// decoded first; otherwise the screen would show a lighter shade than the theme names.
fn clear_color(Rgb(channels): Rgb, format: wgpu::TextureFormat) -> wgpu::Color {
    let decode = |channel: u8| {
        let value = f64::from(channel) / 255.0;
        if !format.is_srgb() {
            value
        } else if value <= 0.040_45 {
            value / 12.92
        } else {
            ((value + 0.055) / 1.055).powf(2.4)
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

fn canvas_width() -> f32 {
    f32_from(CANVAS_WIDTH)
}

fn canvas_height() -> f32 {
    f32_from(CANVAS_HEIGHT)
}

#[allow(clippy::cast_precision_loss)]
fn f32_from(pixels: u32) -> f32 {
    pixels as f32
}

pub(crate) fn encode_png(rgba: &[u8], width: u32, height: u32) -> Result<Vec<u8>> {
    let mut png_bytes = Vec::new();
    let mut encoder = png::Encoder::new(&mut png_bytes, width, height);
    encoder.set_color(png::ColorType::Rgba);
    encoder.set_depth(png::BitDepth::Eight);
    encoder
        .write_header()
        .and_then(|mut writer| writer.write_image_data(rgba))
        .context("encoding the frame as PNG")?;
    Ok(png_bytes)
}
