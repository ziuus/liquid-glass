use bytemuck::{Pod, Zeroable};
use raw_window_handle::{HasDisplayHandle, HasWindowHandle};
use std::sync::Arc;
use std::time::Instant;

#[repr(C)]
#[derive(Copy, Clone, Debug, Pod, Zeroable)]
struct GlassUniforms {
    bounds: [f32; 4],
    tint: [f32; 4],
    ior: f32,
    roughness: f32,
    refraction_strength: f32,
    dispersion: f32,
    fresnel_strength: f32,
    specular_strength: f32,
    blur_radius: f32,
    curvature: f32,
    bevel: f32,
    time: f32,
    deformation: f32,
    corner_radius: f32,
    pointer_pos: [f32; 2],
    surface_size: [f32; 2],
    is_light: f32,
    padding: f32,
    _pad: [f32; 2],
    contrast_mode: f32,
    rim_boost: f32,
    inner_glow: f32,
    luminance_threshold: f32,
    pointer_vel: [f32; 2],
    premul_srgb: f32,
    _pad2: f32,
}

static COMPOSITOR_BACKDROP: std::sync::atomic::AtomicBool =
    std::sync::atomic::AtomicBool::new(false);

/// Leave panels see-through so the compositor can refract whatever is behind them.
pub fn set_compositor_backdrop(enabled: bool) {
    COMPOSITOR_BACKDROP.store(enabled, std::sync::atomic::Ordering::Relaxed);
}

pub fn compositor_backdrop() -> bool {
    COMPOSITOR_BACKDROP.load(std::sync::atomic::Ordering::Relaxed)
}

// Keep the shader's velocity in normalized units per nominal 60 Hz frame.
// A time constant gives the same response on high refresh and idle desktops.
fn filtered_velocity(previous: f32, delta: f32, dt: f32) -> f32 {
    if dt <= 0.0 || dt >= 0.15 {
        return 0.0;
    }
    let decay = (-dt / 0.035).exp();
    let velocity = delta.clamp(-0.15, 0.15) / (60.0 * dt);
    previous * decay + velocity * (1.0 - decay)
}

pub struct GlassRenderer {
    device: Arc<wgpu::Device>,
    queue: Arc<wgpu::Queue>,
    surface: wgpu::Surface<'static>,
    surface_config: wgpu::SurfaceConfiguration,
    render_pipeline: wgpu::RenderPipeline,
    uniform_buffer: wgpu::Buffer,
    params_bind_group: wgpu::BindGroup,
    base_bg_texture: wgpu::Texture,
    background_dirty: bool,
    uniform_data: Vec<u8>,
    bg_texture: wgpu::Texture,
    overlay_texture: wgpu::Texture,
    last_overlay: Vec<u8>,
    bg_bind_group: wgpu::BindGroup,
    bg_sampler: wgpu::Sampler,
    start_time: Instant,
    query_set: Option<wgpu::QuerySet>,
    query_resolve_buffer: Option<wgpu::Buffer>,
    query_destination_buffer: Option<wgpu::Buffer>,
    frame_count: u32,
    power_save: bool,
    pointer_pos: [f32; 2],
    last_pointer_pos: Option<([f32; 2], Instant)>,
    pointer_vel: [f32; 2],
    /// Eases the liquid hover in and out so it never snaps off at an edge.
    hover_strength: f32,
    hover_hold: Option<(usize, [f32; 2])>,
    hover_tick: Instant,
}

/// Quick to rise, slower to let go, like surface tension releasing.
fn ease_hover(strength: f32, hovering: bool, dt: f32) -> f32 {
    let (target, rate) = if hovering { (1.0, 16.0) } else { (0.0, 6.0) };
    let next = strength + (target - strength) * (1.0 - (-rate * dt).exp());
    match hovering {
        true if next > 0.995 => 1.0,
        false if next < 0.01 => 0.0,
        _ => next,
    }
}

impl GlassRenderer {
    pub async fn new<W>(
        window: Arc<W>,
        width: u32,
        height: u32,
    ) -> Result<Self, Box<dyn std::error::Error>>
    where
        W: HasWindowHandle + HasDisplayHandle + Send + Sync + 'static,
    {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor {
            backends: wgpu::Backends::VULKAN,
            ..Default::default()
        });

        let surface = instance.create_surface(window.clone())?;

        let adapter = instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                power_preference: wgpu::PowerPreference::LowPower,
                compatible_surface: Some(&surface),
                force_fallback_adapter: false,
            })
            .await
            .ok_or("Failed to find suitable GPU adapter")?;

        let (device, queue) = adapter
            .request_device(
                &wgpu::DeviceDescriptor {
                    label: Some("Liquid Glass Device"),
                    required_features: wgpu::Features::empty(),
                    required_limits: wgpu::Limits::default(),
                },
                None,
            )
            .await?;

        Self::new_with_gpu(
            &adapter,
            Arc::new(device),
            Arc::new(queue),
            surface,
            width,
            height,
        )
    }

    pub fn new_with_gpu(
        adapter: &wgpu::Adapter,
        device: Arc<wgpu::Device>,
        queue: Arc<wgpu::Queue>,
        surface: wgpu::Surface<'static>,
        width: u32,
        height: u32,
    ) -> Result<Self, Box<dyn std::error::Error>> {
        let surface_caps = surface.get_capabilities(adapter);
        let surface_format = surface_caps
            .formats
            .iter()
            .copied()
            .find(|f| f.is_srgb())
            .unwrap_or(surface_caps.formats[0]);

        let surface_config = wgpu::SurfaceConfiguration {
            usage: wgpu::TextureUsages::RENDER_ATTACHMENT | wgpu::TextureUsages::COPY_SRC,
            format: surface_format,
            width,
            height,
            present_mode: wgpu::PresentMode::AutoNoVsync,
            alpha_mode: if surface_caps
                .alpha_modes
                .contains(&wgpu::CompositeAlphaMode::PreMultiplied)
            {
                wgpu::CompositeAlphaMode::PreMultiplied
            } else if surface_caps
                .alpha_modes
                .contains(&wgpu::CompositeAlphaMode::PostMultiplied)
            {
                wgpu::CompositeAlphaMode::PostMultiplied
            } else {
                surface_caps.alpha_modes[0]
            },
            view_formats: vec![],
            desired_maximum_frame_latency: 2,
        };
        surface.configure(&device, &surface_config);

        let shader = device.create_shader_module(wgpu::ShaderModuleDescriptor {
            label: Some("Glass Shader"),
            source: wgpu::ShaderSource::Wgsl(include_str!("glass.wgsl").into()),
        });

        let alignment = device.limits().min_uniform_buffer_offset_alignment as wgpu::BufferAddress;
        let padded_size = (std::mem::size_of::<GlassUniforms>() as wgpu::BufferAddress + alignment
            - 1)
            & !(alignment - 1);

        let uniform_buffer = device.create_buffer(&wgpu::BufferDescriptor {
            label: Some("Glass Uniform Buffer"),
            size: padded_size * 1024, // Support up to 1024 surfaces
            usage: wgpu::BufferUsages::UNIFORM | wgpu::BufferUsages::COPY_DST,
            mapped_at_creation: false,
        });

        let params_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("Params Layout"),
            entries: &[wgpu::BindGroupLayoutEntry {
                binding: 0,
                visibility: wgpu::ShaderStages::VERTEX | wgpu::ShaderStages::FRAGMENT,
                ty: wgpu::BindingType::Buffer {
                    ty: wgpu::BufferBindingType::Uniform,
                    has_dynamic_offset: true,
                    min_binding_size: Some(
                        std::num::NonZeroU64::new(std::mem::size_of::<GlassUniforms>() as _)
                            .unwrap(),
                    ),
                },
                count: None,
            }],
        });

        let params_bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("Params Bind Group"),
            layout: &params_layout,
            entries: &[wgpu::BindGroupEntry {
                binding: 0,
                resource: wgpu::BindingResource::Buffer(wgpu::BufferBinding {
                    buffer: &uniform_buffer,
                    offset: 0,
                    size: Some(
                        std::num::NonZeroU64::new(std::mem::size_of::<GlassUniforms>() as _)
                            .unwrap(),
                    ),
                }),
            }],
        });

        let bg_texture_size = wgpu::Extent3d {
            width: 512,
            height: 512,
            depth_or_array_layers: 1,
        };

        let mut bg_data = vec![0u8; 512 * 512 * 4];
        for y in 0..512 {
            for x in 0..512 {
                let i = (y * 512 + x) * 4;
                // Clean neutral dark obsidian / slate glass backdrop
                let v = 22.0 + (y as f32 / 512.0) * 12.0;
                bg_data[i] = v as u8;
                bg_data[i + 1] = (v * 1.05) as u8;
                bg_data[i + 2] = (v * 1.15) as u8;
                bg_data[i + 3] = 255;
            }
        }

        let base_bg_texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("Base Background Texture"),
            size: bg_texture_size,
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8UnormSrgb,
            usage: wgpu::TextureUsages::COPY_SRC
                | wgpu::TextureUsages::COPY_DST
                | wgpu::TextureUsages::TEXTURE_BINDING,
            view_formats: &[],
        });

        let bg_texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("Background Texture"),
            size: bg_texture_size,
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8UnormSrgb,
            usage: wgpu::TextureUsages::TEXTURE_BINDING
                | wgpu::TextureUsages::COPY_DST
                | wgpu::TextureUsages::COPY_SRC,
            view_formats: &[],
        });

        queue.write_texture(
            wgpu::ImageCopyTexture {
                texture: &base_bg_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            &bg_data,
            wgpu::ImageDataLayout {
                offset: 0,
                bytes_per_row: Some(4 * 512),
                rows_per_image: Some(512),
            },
            bg_texture_size,
        );

        let bg_sampler = device.create_sampler(&wgpu::SamplerDescriptor {
            label: Some("Background Sampler"),
            address_mode_u: wgpu::AddressMode::ClampToEdge,
            address_mode_v: wgpu::AddressMode::ClampToEdge,
            address_mode_w: wgpu::AddressMode::ClampToEdge,
            mag_filter: wgpu::FilterMode::Linear,
            min_filter: wgpu::FilterMode::Linear,
            mipmap_filter: wgpu::FilterMode::Linear,
            ..Default::default()
        });

        let overlay_texture = device.create_texture(&wgpu::TextureDescriptor {
            label: Some("Overlay Texture"),
            size: bg_texture_size,
            mip_level_count: 1,
            sample_count: 1,
            dimension: wgpu::TextureDimension::D2,
            format: wgpu::TextureFormat::Rgba8Unorm,
            usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
            view_formats: &[],
        });

        // Initialize with 100% transparent pixels
        let empty_overlay =
            vec![0u8; (bg_texture_size.width * bg_texture_size.height * 4) as usize];
        queue.write_texture(
            wgpu::ImageCopyTexture {
                texture: &overlay_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            &empty_overlay,
            wgpu::ImageDataLayout {
                offset: 0,
                bytes_per_row: Some(4 * bg_texture_size.width),
                rows_per_image: Some(bg_texture_size.height),
            },
            bg_texture_size,
        );

        let (bg_layout, bg_bind_group) =
            Self::make_bg_bind_group(&device, &bg_texture, &bg_sampler, &overlay_texture);

        let pipeline_layout = device.create_pipeline_layout(&wgpu::PipelineLayoutDescriptor {
            label: Some("Glass Pipeline Layout"),
            bind_group_layouts: &[&params_layout, &bg_layout],
            push_constant_ranges: &[],
        });

        let render_pipeline = device.create_render_pipeline(&wgpu::RenderPipelineDescriptor {
            label: Some("Glass Render Pipeline"),
            layout: Some(&pipeline_layout),
            vertex: wgpu::VertexState {
                module: &shader,
                entry_point: "vs_main",
                buffers: &[],
            },
            fragment: Some(wgpu::FragmentState {
                module: &shader,
                entry_point: "fs_main",
                targets: &[Some(wgpu::ColorTargetState {
                    format: surface_config.format,
                    blend: Some(wgpu::BlendState::PREMULTIPLIED_ALPHA_BLENDING),
                    write_mask: wgpu::ColorWrites::ALL,
                })],
            }),
            primitive: wgpu::PrimitiveState {
                topology: wgpu::PrimitiveTopology::TriangleList,
                strip_index_format: None,
                front_face: wgpu::FrontFace::Ccw,
                cull_mode: Some(wgpu::Face::Back),
                polygon_mode: wgpu::PolygonMode::Fill,
                unclipped_depth: false,
                conservative: false,
            },
            depth_stencil: None,
            multisample: wgpu::MultisampleState {
                count: 1,
                mask: !0,
                alpha_to_coverage_enabled: false,
            },
            multiview: None,
        });

        let mut query_set = None;
        let mut query_resolve_buffer = None;
        let mut query_destination_buffer = None;

        if device.features().contains(wgpu::Features::TIMESTAMP_QUERY) {
            query_set = Some(device.create_query_set(&wgpu::QuerySetDescriptor {
                label: Some("Render Timestamp Query Set"),
                ty: wgpu::QueryType::Timestamp,
                count: 2,
            }));

            query_resolve_buffer = Some(device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("Query Resolve Buffer"),
                size: 16, // 2 u64s
                usage: wgpu::BufferUsages::QUERY_RESOLVE | wgpu::BufferUsages::COPY_SRC,
                mapped_at_creation: false,
            }));

            query_destination_buffer = Some(device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("Query Destination Buffer"),
                size: 16,
                usage: wgpu::BufferUsages::COPY_DST | wgpu::BufferUsages::MAP_READ,
                mapped_at_creation: false,
            }));
        }

        Ok(Self {
            device,
            queue,
            surface,
            surface_config,
            render_pipeline,
            uniform_buffer,
            params_bind_group,
            base_bg_texture,
            background_dirty: true,
            uniform_data: Vec::new(),
            bg_texture,
            overlay_texture,
            last_overlay: Vec::new(),
            bg_bind_group,
            bg_sampler,
            start_time: Instant::now(),
            query_set,
            query_resolve_buffer,
            query_destination_buffer,
            frame_count: 0,
            power_save: false,
            pointer_pos: [-10.0, -10.0],
            last_pointer_pos: None,
            pointer_vel: [0.0, 0.0],
            hover_strength: 0.0,
            hover_hold: None,
            hover_tick: Instant::now(),
        })
    }

    pub fn set_power_save(&mut self, enabled: bool) {
        self.power_save = enabled;
    }

    pub fn is_power_save(&self) -> bool {
        self.power_save
    }

    /// Set the live pointer position in normalized surface coordinates.
    /// Pass an out-of-bounds position such as `[-10.0, -10.0]` when the
    /// pointer leaves the glass surface.
    pub fn set_pointer_position(&mut self, pointer_pos: [f32; 2]) {
        self.pointer_pos = pointer_pos;
    }

    /// Event-driven clients should redraw while the last pointer impulse
    /// decays. Ignore stale frames if a window has been hidden or suspended.
    pub fn pointer_in_motion(&self) -> bool {
        let [vx, vy] = self.pointer_vel;
        let speed =
            (vx * self.surface_config.width as f32).hypot(vy * self.surface_config.height as f32);
        let easing = self.hover_strength > 0.0
            && (self.hover_strength < 1.0 || self.last_pointer_pos.is_none());
        !self.power_save && easing
            || !self.power_save
                && speed > 0.08
                && self
                    .last_pointer_pos
                    .is_some_and(|(_, at)| at.elapsed().as_secs_f32() < 0.15)
    }

    pub fn device(&self) -> &wgpu::Device {
        &self.device
    }

    pub fn queue(&self) -> &wgpu::Queue {
        &self.queue
    }

    pub fn resize(&mut self, width: u32, height: u32) {
        if width > 0 && height > 0 {
            self.surface_config.width = width;
            self.surface_config.height = height;
            self.surface.configure(&self.device, &self.surface_config);

            self.background_dirty = true;
            // Recreate background textures to match the new size
            let size = wgpu::Extent3d {
                width,
                height,
                depth_or_array_layers: 1,
            };

            self.base_bg_texture = self.device.create_texture(&wgpu::TextureDescriptor {
                label: Some("Base Background Texture"),
                size,
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba8UnormSrgb,
                usage: wgpu::TextureUsages::COPY_SRC
                    | wgpu::TextureUsages::COPY_DST
                    | wgpu::TextureUsages::TEXTURE_BINDING,
                view_formats: &[],
            });

            self.bg_texture = self.device.create_texture(&wgpu::TextureDescriptor {
                label: Some("Background Texture"),
                size,
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba8UnormSrgb,
                usage: wgpu::TextureUsages::TEXTURE_BINDING
                    | wgpu::TextureUsages::COPY_DST
                    | wgpu::TextureUsages::COPY_SRC,
                view_formats: &[],
            });

            let (_, bg_bind_group) = Self::make_bg_bind_group(
                &self.device,
                &self.bg_texture,
                &self.bg_sampler,
                &self.overlay_texture,
            );
            self.bg_bind_group = bg_bind_group;
        }
    }

    pub fn render(
        &mut self,
        surfaces: &[crate::geometry::GlassSurface],
    ) -> Result<(), wgpu::SurfaceError> {
        let output = self.surface.get_current_texture()?;
        let view = output
            .texture
            .create_view(&wgpu::TextureViewDescriptor::default());

        let time = self.start_time.elapsed().as_secs_f32();

        let has_pointer = |[x, y]: [f32; 2]| x > -0.5 && x < 1.5 && y > -0.5 && y < 1.5;
        let active_ptr = surfaces
            .iter()
            .find(|g| has_pointer(g.pointer_pos))
            .map(|g| g.pointer_pos)
            .or_else(|| has_pointer(self.pointer_pos).then_some(self.pointer_pos));
        let now = Instant::now();
        self.pointer_vel = match (self.last_pointer_pos, active_ptr) {
            (Some((last, when)), Some(pos)) if !self.power_save => {
                let dt = now.duration_since(when).as_secs_f32();
                std::array::from_fn(|i| {
                    filtered_velocity(self.pointer_vel[i], pos[i] - last[i], dt)
                })
            }
            _ => [0.0; 2],
        };
        self.last_pointer_pos = active_ptr.map(|pos| (pos, now));

        // A renderer that slept with a resting pointer must not jump on its next frame.
        let dt = now
            .duration_since(self.hover_tick)
            .as_secs_f32()
            .min(1.0 / 30.0);
        self.hover_tick = now;
        if let Some(pos) = active_ptr {
            let index = surfaces
                .iter()
                .position(|g| has_pointer(g.pointer_pos))
                .unwrap_or(usize::MAX);
            self.hover_hold = Some((index, pos));
        }
        self.hover_strength = ease_hover(self.hover_strength, active_ptr.is_some(), dt);
        if self.power_save || self.hover_strength == 0.0 {
            self.hover_hold = None;
        }
        let fading = active_ptr.is_none();

        let alignment =
            self.device.limits().min_uniform_buffer_offset_alignment as wgpu::BufferAddress;
        let padded_size = (std::mem::size_of::<GlassUniforms>() as wgpu::BufferAddress + alignment
            - 1)
            & !(alignment - 1);

        let uniform_data = &mut self.uniform_data;
        uniform_data.clear();
        uniform_data.reserve(surfaces.len() * padded_size as usize);

        for (surface_index, glass) in surfaces.iter().enumerate() {
            let params = glass
                .custom_params
                .unwrap_or_else(|| glass.material.default_params());
            let corner_radius = match glass.shape {
                crate::geometry::Shape::RoundedRectangle { radius } => radius,
                crate::geometry::Shape::Capsule => {
                    (glass.bounds[2] * self.surface_config.width as f32)
                        .min(glass.bounds[3] * self.surface_config.height as f32)
                        * 0.5
                }
                crate::geometry::Shape::Circle => {
                    (glass.bounds[2] * self.surface_config.width as f32) * 0.5
                }
                _ => 16.0,
            };

            let ps = self.power_save;
            let uniforms = GlassUniforms {
                bounds: glass.bounds,
                tint: params.tint,
                ior: params.ior,
                roughness: params.roughness,
                refraction_strength: if ps { 0.0 } else { params.refraction_strength },
                dispersion: if ps { 0.0 } else { params.dispersion },
                fresnel_strength: if ps { 0.0 } else { params.fresnel_strength },
                specular_strength: if ps { 0.0 } else { params.specular_strength },
                blur_radius: if ps { 0.0 } else { params.blur_radius },
                curvature: glass.curvature,
                bevel: glass.bevel,
                time,
                deformation: if glass.deformation != 0.0 {
                    glass.deformation
                } else if let crate::material::Material::LiquidGlass = glass.material {
                    0.02
                } else {
                    0.0
                },
                corner_radius,
                // While fading, keep the effect where the pointer last was.
                pointer_pos: match self.hover_hold {
                    Some((index, held))
                        if fading && (index == surface_index || index == usize::MAX) =>
                    {
                        held
                    }
                    _ if has_pointer(glass.pointer_pos) => glass.pointer_pos,
                    _ => self.pointer_pos,
                },
                surface_size: [
                    self.surface_config.width as f32,
                    self.surface_config.height as f32,
                ],
                is_light: params.tint[3].max(0.0),
                padding: glass.element_type,
                _pad: [glass.style_mode, self.hover_strength],
                contrast_mode: glass.contrast_mode,
                rim_boost: if glass.rim_boost != 0.0 {
                    glass.rim_boost
                } else {
                    1.0
                },
                inner_glow: glass.inner_glow,
                luminance_threshold: if glass.luminance_threshold != 0.0 {
                    glass.luminance_threshold
                } else {
                    0.35
                },
                pointer_vel: self.pointer_vel,
                premul_srgb: if self.surface_config.format.is_srgb()
                    && self.surface_config.alpha_mode == wgpu::CompositeAlphaMode::PreMultiplied
                {
                    1.0
                } else {
                    0.0
                },
                _pad2: if compositor_backdrop() { 1.0 } else { 0.0 },
            };

            let bytes = bytemuck::bytes_of(&uniforms);
            uniform_data.extend_from_slice(bytes);
            // Pad to alignment
            uniform_data.resize(uniform_data.len() + (padded_size as usize - bytes.len()), 0);
        }

        if !uniform_data.is_empty() {
            self.queue
                .write_buffer(&self.uniform_buffer, 0, uniform_data);
        }

        let mut encoder = self
            .device
            .create_command_encoder(&wgpu::CommandEncoderDescriptor {
                label: Some("Render Encoder"),
            });

        // Single-layer draws leave the sampled background intact. Empty clears
        // do not sample it, so defer a pending restore until the next draw.
        if self.background_dirty && !surfaces.is_empty() {
            self.background_dirty = false;
            encoder.copy_texture_to_texture(
                wgpu::ImageCopyTexture {
                    texture: &self.base_bg_texture,
                    mip_level: 0,
                    origin: wgpu::Origin3d::ZERO,
                    aspect: wgpu::TextureAspect::All,
                },
                wgpu::ImageCopyTexture {
                    texture: &self.bg_texture,
                    mip_level: 0,
                    origin: wgpu::Origin3d::ZERO,
                    aspect: wgpu::TextureAspect::All,
                },
                wgpu::Extent3d {
                    width: self.bg_texture.width(),
                    height: self.bg_texture.height(),
                    depth_or_array_layers: 1,
                },
            );
        }

        let layers = crate::geometry::overlap::find_non_overlapping_layers(surfaces);

        if surfaces.is_empty() {
            let render_pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                label: Some("Empty Clear Pass"),
                color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                    view: &view,
                    resolve_target: None,
                    ops: wgpu::Operations {
                        load: wgpu::LoadOp::Clear(wgpu::Color {
                            r: 0.0,
                            g: 0.0,
                            b: 0.0,
                            a: 0.0,
                        }),
                        store: wgpu::StoreOp::Store,
                    },
                })],
                depth_stencil_attachment: None,
                timestamp_writes: None,
                occlusion_query_set: None,
            });
            drop(render_pass);
        } else {
            for (layer_idx, layer) in layers.iter().enumerate() {
                if layer_idx > 0 && output.texture.format() == self.bg_texture.format() {
                    self.background_dirty = true;
                    // Copy swapchain content to background texture so the next layer refracts it
                    encoder.copy_texture_to_texture(
                        wgpu::ImageCopyTexture {
                            texture: &output.texture,
                            mip_level: 0,
                            origin: wgpu::Origin3d::ZERO,
                            aspect: wgpu::TextureAspect::All,
                        },
                        wgpu::ImageCopyTexture {
                            texture: &self.bg_texture,
                            mip_level: 0,
                            origin: wgpu::Origin3d::ZERO,
                            aspect: wgpu::TextureAspect::All,
                        },
                        wgpu::Extent3d {
                            width: self.surface_config.width,
                            height: self.surface_config.height,
                            depth_or_array_layers: 1,
                        },
                    );
                }

                // Note: we only measure the first pass if there are multiple layers for simplicity
                let timestamp_writes = if layer_idx == 0 {
                    self.query_set
                        .as_ref()
                        .map(|qs| wgpu::RenderPassTimestampWrites {
                            query_set: qs,
                            beginning_of_pass_write_index: Some(0),
                            end_of_pass_write_index: Some(1),
                        })
                } else {
                    None
                };

                let mut render_pass = encoder.begin_render_pass(&wgpu::RenderPassDescriptor {
                    label: Some("Layer Render Pass"),
                    color_attachments: &[Some(wgpu::RenderPassColorAttachment {
                        view: &view,
                        resolve_target: None,
                        ops: wgpu::Operations {
                            load: if layer_idx == 0 {
                                wgpu::LoadOp::Clear(wgpu::Color {
                                    r: 0.0,
                                    g: 0.0,
                                    b: 0.0,
                                    a: 0.0,
                                })
                            } else {
                                wgpu::LoadOp::Load
                            },
                            store: wgpu::StoreOp::Store,
                        },
                    })],
                    depth_stencil_attachment: None,
                    timestamp_writes,
                    occlusion_query_set: None,
                });

                render_pass.set_pipeline(&self.render_pipeline);
                render_pass.set_bind_group(1, &self.bg_bind_group, &[]);

                for &surface_idx in layer.iter() {
                    let offset = surface_idx as u32 * padded_size as u32;
                    render_pass.set_bind_group(0, &self.params_bind_group, &[offset]);
                    render_pass.draw(0..6, 0..1);
                }
            }
        }

        if let Some(query_set) = &self.query_set {
            if let Some(resolve_buffer) = &self.query_resolve_buffer {
                encoder.resolve_query_set(query_set, 0..2, resolve_buffer, 0);
                if let Some(destination_buffer) = &self.query_destination_buffer {
                    encoder.copy_buffer_to_buffer(resolve_buffer, 0, destination_buffer, 0, 16);
                }
            }
        }

        let should_capture = if let Ok(path) = std::env::var("GLASS_SNAPSHOT") {
            let target_frame: u32 = std::env::var("GLASS_SNAPSHOT_FRAME")
                .ok()
                .and_then(|s| s.parse().ok())
                .unwrap_or(1);
            if self.frame_count + 1 >= target_frame {
                std::env::remove_var("GLASS_SNAPSHOT");
                Some(path)
            } else {
                None
            }
        } else {
            None
        };

        let capture_info = if let Some(path) = should_capture {
            let unpadded = self.surface_config.width * 4;
            let align = wgpu::COPY_BYTES_PER_ROW_ALIGNMENT;
            let padded = unpadded.div_ceil(align) * align;
            let size = (padded * self.surface_config.height) as u64;
            let cap_buf = self.device.create_buffer(&wgpu::BufferDescriptor {
                label: Some("Frame Capture Buffer"),
                size,
                usage: wgpu::BufferUsages::MAP_READ | wgpu::BufferUsages::COPY_DST,
                mapped_at_creation: false,
            });
            encoder.copy_texture_to_buffer(
                wgpu::ImageCopyTexture {
                    texture: &output.texture,
                    mip_level: 0,
                    origin: wgpu::Origin3d::ZERO,
                    aspect: wgpu::TextureAspect::All,
                },
                wgpu::ImageCopyBuffer {
                    buffer: &cap_buf,
                    layout: wgpu::ImageDataLayout {
                        offset: 0,
                        bytes_per_row: Some(padded),
                        rows_per_image: Some(self.surface_config.height),
                    },
                },
                wgpu::Extent3d {
                    width: self.surface_config.width,
                    height: self.surface_config.height,
                    depth_or_array_layers: 1,
                },
            );
            Some((path, cap_buf, padded, unpadded))
        } else {
            None
        };

        self.queue.submit(std::iter::once(encoder.finish()));
        self.frame_count += 1;

        if let Some((path, cap_buf, padded, unpadded)) = capture_info {
            let slice = cap_buf.slice(..);
            let (tx, rx) = std::sync::mpsc::channel();
            slice.map_async(wgpu::MapMode::Read, move |v| tx.send(v).unwrap());
            self.device.poll(wgpu::Maintain::Wait);
            if rx.recv().unwrap().is_ok() {
                let mapped = slice.get_mapped_range();
                let mut rgba = Vec::with_capacity(
                    (self.surface_config.width * self.surface_config.height * 4) as usize,
                );
                for chunk in mapped.chunks(padded as usize) {
                    rgba.extend_from_slice(&chunk[..unpadded as usize]);
                }
                drop(mapped);
                cap_buf.unmap();

                if matches!(
                    self.surface_config.format,
                    wgpu::TextureFormat::Bgra8Unorm | wgpu::TextureFormat::Bgra8UnormSrgb
                ) {
                    for pixel in rgba.as_chunks_mut::<4>().0 {
                        pixel.swap(0, 2);
                    }
                }
                let _ = image::save_buffer(
                    &path,
                    &rgba,
                    self.surface_config.width,
                    self.surface_config.height,
                    image::ExtendedColorType::Rgba8,
                );
                println!("Saved liquid glass snapshot to {}", path);
            }
        }

        if self.frame_count.is_multiple_of(60) && std::env::var("GLASS_BENCHMARK").is_ok() {
            if let Some(destination_buffer) = &self.query_destination_buffer {
                let buffer_slice = destination_buffer.slice(..);
                let (tx, rx) = std::sync::mpsc::channel();
                buffer_slice.map_async(wgpu::MapMode::Read, move |v| tx.send(v).unwrap());
                self.device.poll(wgpu::Maintain::Wait);

                if rx.recv().unwrap().is_ok() {
                    let data = buffer_slice.get_mapped_range();
                    let timestamps: &[u64] = bytemuck::cast_slice(&data);
                    if timestamps[0] != 0 && timestamps[1] != 0 && timestamps[1] > timestamps[0] {
                        let duration_ns = timestamps[1] - timestamps[0];
                        // Get period from queue
                        let period = self.queue.get_timestamp_period();
                        let duration_ms = (duration_ns as f32 * period) / 1_000_000.0;
                        println!("GPU Frame Time: {:.3} ms", duration_ms);
                    }
                }
                destination_buffer.unmap();
            }
        }
        output.present();

        Ok(())
    }

    pub fn update_background(&mut self, width: u32, height: u32, rgba_data: &[u8]) {
        self.background_dirty = true;
        let size = wgpu::Extent3d {
            width,
            height,
            depth_or_array_layers: 1,
        };

        if self.base_bg_texture.width() != width || self.base_bg_texture.height() != height {
            self.base_bg_texture = self.device.create_texture(&wgpu::TextureDescriptor {
                label: Some("Base Background Texture"),
                size,
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba8UnormSrgb,
                usage: wgpu::TextureUsages::COPY_SRC | wgpu::TextureUsages::COPY_DST,
                view_formats: &[],
            });

            self.bg_texture = self.device.create_texture(&wgpu::TextureDescriptor {
                label: Some("Background Texture"),
                size,
                mip_level_count: 1,
                sample_count: 1,
                dimension: wgpu::TextureDimension::D2,
                format: wgpu::TextureFormat::Rgba8UnormSrgb,
                usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
                view_formats: &[],
            });

            let (_, bg_bind_group) = Self::make_bg_bind_group(
                &self.device,
                &self.bg_texture,
                &self.bg_sampler,
                &self.overlay_texture,
            );
            self.bg_bind_group = bg_bind_group;
        }

        self.queue.write_texture(
            wgpu::ImageCopyTexture {
                texture: &self.base_bg_texture,
                mip_level: 0,
                origin: wgpu::Origin3d::ZERO,
                aspect: wgpu::TextureAspect::All,
            },
            rgba_data,
            wgpu::ImageDataLayout {
                offset: 0,
                bytes_per_row: Some(4 * width),
                rows_per_image: Some(height),
            },
            size,
        );
    }

    /// Update dynamic interactive UI overlay (Inter typography, live text inputs, widgets)
    pub fn update_overlay(&mut self, width: u32, height: u32, rgba_data: &[u8]) {
        let expected_len = (width * height * 4) as usize;
        if rgba_data.len() != expected_len {
            return;
        }
        if width > 0 && height > 0 {
            // Glass often animates while its text does not: skip the unchanged upload.
            if self.overlay_texture.width() == width
                && self.overlay_texture.height() == height
                && self.last_overlay == rgba_data
            {
                return;
            }
            self.last_overlay.clear();
            self.last_overlay.extend_from_slice(rgba_data);
            if self.overlay_texture.width() != width || self.overlay_texture.height() != height {
                let size = wgpu::Extent3d {
                    width,
                    height,
                    depth_or_array_layers: 1,
                };
                self.overlay_texture = self.device.create_texture(&wgpu::TextureDescriptor {
                    label: Some("Overlay Texture"),
                    size,
                    mip_level_count: 1,
                    sample_count: 1,
                    dimension: wgpu::TextureDimension::D2,
                    format: wgpu::TextureFormat::Rgba8Unorm,
                    usage: wgpu::TextureUsages::TEXTURE_BINDING | wgpu::TextureUsages::COPY_DST,
                    view_formats: &[],
                });
                let (_, bg_bind_group) = Self::make_bg_bind_group(
                    &self.device,
                    &self.bg_texture,
                    &self.bg_sampler,
                    &self.overlay_texture,
                );
                self.bg_bind_group = bg_bind_group;
            }

            self.queue.write_texture(
                wgpu::ImageCopyTexture {
                    texture: &self.overlay_texture,
                    mip_level: 0,
                    origin: wgpu::Origin3d::ZERO,
                    aspect: wgpu::TextureAspect::All,
                },
                rgba_data,
                wgpu::ImageDataLayout {
                    offset: 0,
                    bytes_per_row: Some(4 * width),
                    rows_per_image: Some(height),
                },
                wgpu::Extent3d {
                    width,
                    height,
                    depth_or_array_layers: 1,
                },
            );
        }
    }

    fn make_bg_bind_group(
        device: &wgpu::Device,
        bg_texture: &wgpu::Texture,
        bg_sampler: &wgpu::Sampler,
        overlay_texture: &wgpu::Texture,
    ) -> (wgpu::BindGroupLayout, wgpu::BindGroup) {
        let bg_layout = device.create_bind_group_layout(&wgpu::BindGroupLayoutDescriptor {
            label: Some("Background Layout"),
            entries: &[
                wgpu::BindGroupLayoutEntry {
                    binding: 0,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 1,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Sampler(wgpu::SamplerBindingType::Filtering),
                    count: None,
                },
                wgpu::BindGroupLayoutEntry {
                    binding: 2,
                    visibility: wgpu::ShaderStages::FRAGMENT,
                    ty: wgpu::BindingType::Texture {
                        sample_type: wgpu::TextureSampleType::Float { filterable: true },
                        view_dimension: wgpu::TextureViewDimension::D2,
                        multisampled: false,
                    },
                    count: None,
                },
            ],
        });

        let bg_bind_group = device.create_bind_group(&wgpu::BindGroupDescriptor {
            label: Some("Background Bind Group"),
            layout: &bg_layout,
            entries: &[
                wgpu::BindGroupEntry {
                    binding: 0,
                    resource: wgpu::BindingResource::TextureView(
                        &bg_texture.create_view(&wgpu::TextureViewDescriptor::default()),
                    ),
                },
                wgpu::BindGroupEntry {
                    binding: 1,
                    resource: wgpu::BindingResource::Sampler(bg_sampler),
                },
                wgpu::BindGroupEntry {
                    binding: 2,
                    resource: wgpu::BindingResource::TextureView(
                        &overlay_texture.create_view(&wgpu::TextureViewDescriptor::default()),
                    ),
                },
            ],
        });

        (bg_layout, bg_bind_group)
    }
}

/// Shared GPU context for multi-surface desktop shell applications (e.g. liquid-shell).
/// Manages a single Vulkan instance, adapter, device, and queue across multiple Wayland surfaces.
#[derive(Clone)]
pub struct SharedGpu {
    pub instance: Arc<wgpu::Instance>,
    pub adapter: Arc<wgpu::Adapter>,
    pub device: Arc<wgpu::Device>,
    pub queue: Arc<wgpu::Queue>,
}

impl SharedGpu {
    pub async fn new() -> Result<Self, Box<dyn std::error::Error>> {
        let instance = wgpu::Instance::new(wgpu::InstanceDescriptor {
            backends: wgpu::Backends::VULKAN,
            ..Default::default()
        });

        let adapter = instance
            .request_adapter(&wgpu::RequestAdapterOptions {
                power_preference: wgpu::PowerPreference::LowPower,
                compatible_surface: None,
                force_fallback_adapter: false,
            })
            .await
            .ok_or("Failed to find suitable GPU adapter for SharedGpu")?;

        let (device, queue) = adapter
            .request_device(
                &wgpu::DeviceDescriptor {
                    label: Some("Liquid Glass Shared Device"),
                    required_features: wgpu::Features::empty(),
                    required_limits: wgpu::Limits::default(),
                },
                None,
            )
            .await?;

        Ok(Self {
            instance: Arc::new(instance),
            adapter: Arc::new(adapter),
            device: Arc::new(device),
            queue: Arc::new(queue),
        })
    }

    pub fn create_renderer<W>(
        &self,
        window: Arc<W>,
        width: u32,
        height: u32,
    ) -> Result<GlassRenderer, Box<dyn std::error::Error>>
    where
        W: HasWindowHandle + HasDisplayHandle + Send + Sync + 'static,
    {
        let surface = self.instance.create_surface(window)?;
        GlassRenderer::new_with_gpu(
            &self.adapter,
            self.device.clone(),
            self.queue.clone(),
            surface,
            width,
            height,
        )
    }
}

#[cfg(test)]
mod motion_tests {
    use super::filtered_velocity;

    #[test]
    fn pointer_response_is_independent_of_frame_rate() {
        let simulate = |hz: u32| {
            let dt = 1.0 / hz as f32;
            (0..hz / 10).fold(0.0, |v, _| filtered_velocity(v, 0.4 * dt, dt))
        };
        assert!((simulate(60) - simulate(120)).abs() < 1e-6);
        assert!(simulate(60) > 0.006);
    }

    #[test]
    fn pointer_response_settles_and_resets_after_idle() {
        let velocity = filtered_velocity(0.0, -0.06, 0.016);
        assert!(velocity < 0.0);
        assert!(filtered_velocity(velocity, 0.0, 0.1).abs() < velocity.abs() * 0.06);
        assert_eq!(filtered_velocity(velocity, 0.12, 1.0), 0.0);
        assert_eq!(filtered_velocity(velocity, 0.12, 0.0), 0.0);
    }
}

#[cfg(test)]
mod hover_tests {
    use super::ease_hover;

    #[test]
    fn hover_releases_gradually_and_settles() {
        let mut s = 1.0;
        s = ease_hover(s, false, 1.0 / 60.0);
        assert!(s > 0.85 && s < 1.0);
        for _ in 0..120 {
            s = ease_hover(s, false, 1.0 / 60.0);
        }
        assert_eq!(s, 0.0);
    }
}
