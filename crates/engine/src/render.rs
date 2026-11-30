use std::sync::Arc;

use anyhow::{Context, Result, anyhow};
use glyphon::{
    Attrs, Buffer, Cache, Color, Family, FontSystem, Metrics, Resolution, Shaping, SwashCache,
    TextArea, TextAtlas, TextBounds, TextRenderer, Viewport,
};
use livepresenter_api::Live;
use winit::window::Window;

const CANVAS_WIDTH: u32 = 1920;
const CANVAS_HEIGHT: u32 = 1080;
const MARGIN: f32 = 120.0;
const FONT_SIZE: f32 = 88.0;
const LINE_HEIGHT: f32 = 112.0;

pub struct Renderer {
    device: wgpu::Device,
    queue: wgpu::Queue,
    surface: wgpu::Surface<'static>,
    surface_config: wgpu::SurfaceConfiguration,
    font_system: FontSystem,
    swash_cache: SwashCache,
    viewport: Viewport,
    atlas: TextAtlas,
    glyphs: TextRenderer,
    words: Buffer,
}

impl std::fmt::Debug for Renderer {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("Renderer")
            .field("format", &self.surface_config.format)
            .field("width", &self.surface_config.width)
            .field("height", &self.surface_config.height)
            .finish_non_exhaustive()
    }
}

impl Renderer {
    pub async fn new(window: Arc<Window>, live: &Live) -> Result<Self> {
        let size = window.inner_size();
        let instance =
            wgpu::Instance::new(wgpu::InstanceDescriptor::new_without_display_handle_from_env());
        let surface = instance
            .create_surface(window)
            .context("creating the window surface")?;
        let adapter = instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                compatible_surface: Some(&surface),
                ..Default::default()
            })
            .await
            .context("no GPU adapter can draw to this window")?;
        tracing::info!(adapter = ?adapter.get_info(), "GPU adapter chosen");
        let (device, queue) = adapter
            .request_device(&wgpu::DeviceDescriptor::default())
            .await
            .context("opening the GPU device")?;
        let capabilities = surface.get_capabilities(&adapter);
        let format = capabilities
            .formats
            .iter()
            .copied()
            .find(wgpu::TextureFormat::is_srgb)
            .or_else(|| capabilities.formats.first().copied())
            .ok_or_else(|| anyhow!("the window surface offers no texture format"))?;
        let surface_config = wgpu::SurfaceConfiguration {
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
        surface.configure(&device, &surface_config);

        let mut font_system = FontSystem::new();
        let cache = Cache::new(&device);
        let viewport = Viewport::new(&device, &cache);
        let mut atlas = TextAtlas::new(&device, &queue, &cache, format);
        let glyphs =
            TextRenderer::new(&mut atlas, &device, wgpu::MultisampleState::default(), None);
        let words = Buffer::new(&mut font_system, Metrics::new(FONT_SIZE, LINE_HEIGHT));
        let mut renderer = Self {
            device,
            queue,
            surface,
            surface_config,
            font_system,
            swash_cache: SwashCache::new(),
            viewport,
            atlas,
            glyphs,
            words,
        };
        renderer.set_live(live);
        Ok(renderer)
    }

    pub fn set_live(&mut self, live: &Live) {
        let text = match live {
            Live::Nothing => "",
            Live::Text { text } => text.as_str(),
        };
        let fs = &mut self.font_system;
        self.words
            .set_size(Some(canvas_width() - 2.0 * MARGIN), Some(canvas_height()));
        self.words.set_text(
            text,
            &Attrs::new().family(Family::SansSerif),
            Shaping::Advanced,
            Some(glyphon::cosmic_text::Align::Center),
        );
        self.words.shape_until_scroll(fs, false);
    }

    pub fn resize(&mut self, width: u32, height: u32) {
        self.surface_config.width = width.max(1);
        self.surface_config.height = height.max(1);
        self.surface.configure(&self.device, &self.surface_config);
    }

    pub fn present(&mut self) -> Result<()> {
        let frame = match self.surface.get_current_texture() {
            wgpu::CurrentSurfaceTexture::Success(frame)
            | wgpu::CurrentSurfaceTexture::Suboptimal(frame) => frame,
            other => {
                self.surface.configure(&self.device, &self.surface_config);
                return Err(anyhow!("the window surface wasn't ready: {other:?}"));
            }
        };
        let view = frame
            .texture
            .create_view(&wgpu::TextureViewDescriptor::default());
        let (width, height) = (self.surface_config.width, self.surface_config.height);
        self.draw(&view, width, height)?;
        self.queue.present(frame);
        Ok(())
    }

    pub fn capture_png(&mut self) -> Result<Vec<u8>> {
        let format = self.surface_config.format;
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
                    left: MARGIN * scale,
                    top: (canvas_height() - text_height) / 2.0 * scale,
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
                        load: wgpu::LoadOp::Clear(wgpu::Color::BLACK),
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

fn encode_png(rgba: &[u8], width: u32, height: u32) -> Result<Vec<u8>> {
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
