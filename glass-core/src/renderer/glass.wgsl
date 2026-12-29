// Liquid Glass WGSL Shader
// True Physical Liquid Droplet & Convex Lensing Engine:
//   - Convex squircle dome + meniscus height-field: continuous non-flat normal gradient
//   - Plano-convex optical magnification: genuine optical zoom under droplets
//   - Directional illumination only: no fake 360° white outlines
//   - Caustic rim refraction & bottom ambient occlusion
//   - Dual-source Blinn-Phong specular glints
//   - Dynamic fluid ripple advection with surface tension
//   - Procedural etched glass iconography (equalizer, gauges, play/pause, scrubbers)
//   - Contact drop shadows for multi-layer depth

struct VertexOutput {
    @builtin(position) clip_position: vec4<f32>,
    @location(0) uv: vec2<f32>,
};

struct GlassUniforms {
    bounds: vec4<f32>,
    tint: vec4<f32>,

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

    pointer_pos: vec2<f32>,

    surface_size: vec2<f32>,
    is_light: f32,
    padding: f32, // element_type (0=base, 1=header, 2=wave, 3=gauge, 4=disc, 5=prev, 6=play, 7=next, 8=slider)
    _pad: vec2<f32>,

    contrast_mode: f32, // 0.0=Auto, 1.0=HighContrast, 2.0=Subtle, 3.0=Crystalline
    rim_boost: f32,     // specular multiplier (0.5 - 2.5)
    inner_glow: f32,    // luminous core intensity for dark wallpapers (0.0 - 2.0)
    luminance_threshold: f32, // contrast threshold (default 0.35)
    pointer_vel: vec2<f32>,
    premul_srgb: f32,
    _pad2: f32,
}

@group(0) @binding(0) var<uniform> params: GlassUniforms;
@group(1) @binding(0) var background_texture: texture_2d<f32>;
@group(1) @binding(1) var background_sampler: sampler;
@group(1) @binding(2) var overlay_texture: texture_2d<f32>;

fn decode_srgb(srgb: vec3<f32>) -> vec3<f32> {
    let lo = srgb / 12.92;
    let hi = pow((srgb + 0.055) / 1.055, vec3<f32>(2.4));
    return select(lo, hi, srgb > vec3<f32>(0.04045));
}

// Decode premultiplied sRGB UI overlay pixels to premultiplied linear without bilinear smearing.
fn sample_overlay_linear(uv: vec2<f32>) -> vec4<f32> {
    let max_coord = max(vec2<i32>(params.surface_size) - vec2<i32>(1), vec2<i32>(0));
    let at = clamp(vec2<i32>(uv * params.surface_size), vec2<i32>(0), max_coord);
    let c = textureLoad(overlay_texture, at, 0);
    if c.a <= 0.0001 {
        return vec4<f32>(0.0);
    }
    let srgb = clamp(c.rgb / c.a, vec3<f32>(0.0), vec3<f32>(1.0));
    return vec4<f32>(decode_srgb(srgb) * c.a, c.a);
}

fn ripple_scale() -> f32 {
    return length(params.surface_size) / 2203.0;
}

fn ripple_front(age: f32) -> f32 {
    return age * 1600.0;
}

const RIPPLE_LEAD: f32 = 128.0;

@vertex
fn vs_main(@builtin(vertex_index) in_vertex_index: u32) -> VertexOutput {
    var out: VertexOutput;
    
    var local_uv = vec2<f32>(0.0);
    switch in_vertex_index {
        case 0u: { local_uv = vec2<f32>(0.0, 0.0); }
        case 1u: { local_uv = vec2<f32>(0.0, 1.0); }
        case 2u: { local_uv = vec2<f32>(1.0, 0.0); }
        case 3u: { local_uv = vec2<f32>(1.0, 0.0); }
        case 4u: { local_uv = vec2<f32>(0.0, 1.0); }
        case 5u: { local_uv = vec2<f32>(1.0, 1.0); }
        default: {}
    }
    
    // Dilation padding in normalized coordinates: 64x48 for curved notch wings / liquid text,
    // 16x16 for standard panels and tiles (covers 12px contact shadow without 2x overdraw).
    let needs_wide_pad = params.deformation >= 1.5 || params.padding >= 39.5;
    let pad_px = select(vec2<f32>(16.0, 16.0), vec2<f32>(64.0, 48.0), needs_wide_pad);
    let quad_pad = pad_px / params.surface_size;
    var min_bounds = max(params.bounds.xy - quad_pad, vec2<f32>(0.0));
    var max_bounds = min(params.bounds.xy + params.bounds.zw + quad_pad, vec2<f32>(1.0));
    if params.padding >= 28.5 && params.padding <= 29.5 {
        let radius = (ripple_front(max(params.tint.x, 0.0)) + RIPPLE_LEAD) * ripple_scale() / params.surface_size;
        min_bounds = max(min_bounds, params.pointer_pos - radius);
        max_bounds = min(max_bounds, params.pointer_pos + radius);
    }
    let quad_size = max_bounds - min_bounds;

    let bounds_uv = min_bounds + local_uv * quad_size;
    
    out.uv = bounds_uv;
    out.clip_position = vec4<f32>(bounds_uv.x * 2.0 - 1.0, 1.0 - bounds_uv.y * 2.0, 0.0, 1.0);
    return out;
}

// ── Apple G2-Continuous Squircle Rounded-Rect Signed Distance Field ──
// Smoothly transitions from a pure L2 circle on full capsules (r ≈ min(b))
// to a continuous-curvature superellipse corner on rounded cards/panels.
fn rr_sdf(p: vec2<f32>, b: vec2<f32>, r: f32) -> f32 {
    let min_b = max(min(b.x, b.y), 1.0);
    let cr = clamp(r, 0.0, min_b);
    let cap_blend = smoothstep(0.68, 0.96, cr / min_b);
    let q = abs(p) - b + vec2<f32>(cr);
    let q_pos = max(q, vec2<f32>(0.0));
    let l2 = length(q_pos);
    // Superellipse corner norm (n = 3.2) removes curvature hinge at tangents
    let n = 3.2;
    let qn = pow(pow(q_pos.x, n) + pow(q_pos.y, n) + 1e-6, 1.0 / n);
    let corner = mix(qn, l2, cap_blend);
    return min(max(q.x, q.y), 0.0) + corner - cr;
}

fn rr_sdf_docked(p: vec2<f32>, b: vec2<f32>, r_top: f32, r_bottom: f32) -> f32 {
    let cur_r = select(r_bottom, r_top, p.y < 0.0);
    let q = vec2<f32>(abs(p.x) - b.x + cur_r, abs(p.y) - b.y + cur_r);
    return min(max(q.x, q.y), 0.0) + length(max(q, vec2<f32>(0.0))) - cur_r;
}

fn rr_normal_fd_docked(p: vec2<f32>, b: vec2<f32>, r_top: f32, r_bottom: f32) -> vec2<f32> {
    let e = 0.5;
    let dx = rr_sdf_docked(p + vec2<f32>(e, 0.0), b, r_top, r_bottom) - rr_sdf_docked(p - vec2<f32>(e, 0.0), b, r_top, r_bottom);
    let dy = rr_sdf_docked(p + vec2<f32>(0.0, e), b, r_top, r_bottom) - rr_sdf_docked(p - vec2<f32>(0.0, e), b, r_top, r_bottom);
    return normalize(vec2<f32>(dx, dy) + vec2<f32>(1e-6, 1e-6));
}

fn rr_sdf_notched(p: vec2<f32>, b: vec2<f32>, r_bottom: f32, r_fillet: f32) -> f32 {
    let x = abs(p.x);
    let y = p.y;
    let hx = b.x;
    let hy = b.y;
    let rb = min(r_bottom, min(hx, hy));
    let rf = max(r_fillet, 4.0);

    let cx = hx + rf;
    let cy = -hy + rf;

    if y < cy {
        if y < -hy {
            // Above screen top edge
            if x > cx {
                return length(vec2<f32>(x - cx, -hy - y));
            } else {
                return -hy - y;
            }
        }
        if x > cx {
            // To the right of the fillet tip
            return length(vec2<f32>(x - cx, y - (-hy)));
        }
        let dx = x - cx;
        let dy = y - cy;
        let dist_c = length(vec2<f32>(dx, dy));
        let d_arc = rf - dist_c;
        if d_arc > 0.0 {
            // Outside the glass wing
            return d_arc;
        } else {
            // Inside the glass
            return max(d_arc, -(y + hy));
        }
    } else {
        // Lower body: sides at hx, bottom at hy with rb rounded corners
        let q = vec2<f32>(x - (hx - rb), y - (hy - rb));
        if q.x > 0.0 && q.y > 0.0 {
            return length(q) - rb;
        } else {
            return max(x - hx, y - hy);
        }
    }
}

fn rr_normal_fd(p: vec2<f32>, b: vec2<f32>, r: f32) -> vec2<f32> {
    let e = 0.5;
    let dx = rr_sdf(p + vec2<f32>(e, 0.0), b, r) - rr_sdf(p - vec2<f32>(e, 0.0), b, r);
    let dy = rr_sdf(p + vec2<f32>(0.0, e), b, r) - rr_sdf(p - vec2<f32>(0.0, e), b, r);
    return normalize(vec2<f32>(dx, dy) + vec2<f32>(1e-6, 1e-6));
}

fn rr_normal_fd_notched(p: vec2<f32>, b: vec2<f32>, r_bottom: f32, r_fillet: f32) -> vec2<f32> {
    // Wider epsilon smooths the tangent join where concave top fillet wings meet vertical walls.
    let e = 2.0;
    let dx = rr_sdf_notched(p + vec2<f32>(e, 0.0), b, r_bottom, r_fillet) - rr_sdf_notched(p - vec2<f32>(e, 0.0), b, r_bottom, r_fillet);
    let dy = rr_sdf_notched(p + vec2<f32>(0.0, e), b, r_bottom, r_fillet) - rr_sdf_notched(p - vec2<f32>(0.0, e), b, r_bottom, r_fillet);
    return normalize(vec2<f32>(dx, dy) + vec2<f32>(1e-6, 1e-6));
}

fn rr_normal(p: vec2<f32>, b: vec2<f32>, r: f32) -> vec2<f32> {
    return rr_normal_fd(p, b, r);
}

// ── Authentic Physical Planar Glass Lens with Perimeter Meniscus ──
fn droplet_height(p: vec2<f32>, b: vec2<f32>, r: f32, z_radius: f32, cur_px: vec2<f32>, cur_vel: vec2<f32>, time: f32, cur_active: f32) -> f32 {
    let d = -rr_sdf(p, b, r);
    if d <= 0.0 {
        return 0.0;
    }

    let bevel_w = clamp(z_radius * 1.5, 6.0, 16.0);
    if d >= bevel_w {
        // Planar interior face: constant height, zero tilt!
        var h = z_radius;
        if cur_active > 0.5 {
            let to_cur = cur_px - p;
            let dist = length(to_cur);
            let pull = exp(-(dist * dist) / (2.0 * 50.0 * 50.0)) * (z_radius * 0.15);
            h += pull;
        }
        return h;
    }

    // Cylindrical quadrant meniscus bevel at the perimeter
    let t = clamp(d / bevel_w, 0.0, 1.0);
    let h_bevel = z_radius * sqrt(clamp(1.0 - (1.0 - t) * (1.0 - t), 0.0, 1.0));
    return h_bevel;
}

// ── Smooth Phased-Ring Gaussian Diffusion Blur (zero diamond lattice, zero noise) ──
fn sample_bg_mirror(raw_uv: vec2<f32>) -> vec3<f32> {
    let mx = select(raw_uv.x, -raw_uv.x, raw_uv.x < 0.0);
    let my = select(raw_uv.y, -raw_uv.y, raw_uv.y < 0.0);
    let sample_uv = clamp(
        vec2<f32>(select(mx, 2.0 - mx, mx > 1.0), select(my, 2.0 - my, my > 1.0)),
        vec2<f32>(0.001),
        vec2<f32>(0.999),
    );
    return textureSampleLevel(background_texture, background_sampler, sample_uv, 0.0).rgb;
}

fn sample_frost_ring(uv: vec2<f32>, rad_uv: vec2<f32>, r: f32, count: f32, phase: f32) -> vec4<f32> {
    let w = exp(-r * r * 2.6);
    let step = 6.2831853 / count;
    let r_uv = rad_uv * r;
    var acc = vec3<f32>(0.0);
    for (var i = 0.0; i < count; i += 1.0) {
        let theta = phase + i * step;
        acc += sample_bg_mirror(uv + vec2<f32>(cos(theta), sin(theta)) * r_uv);
    }
    return vec4<f32>(acc * w, count * w);
}

fn sample_frost_blur(uv: vec2<f32>, radius: f32) -> vec3<f32> {
    let center_rgb = sample_bg_mirror(uv);
    if radius <= 0.5 {
        return center_rgb;
    }
    let rad_uv = radius / params.surface_size;
    // 4 phased concentric Gaussian rings (6 + 12 + 18 + 24 = 60 smooth taps)
    // eliminates the discrete golden-angle lattice / diamond grid on crisp foliage.
    var sum = vec4<f32>(center_rgb, 1.0);
    sum += sample_frost_ring(uv, rad_uv, 0.24, 6.0, 0.0);
    sum += sample_frost_ring(uv, rad_uv, 0.48, 12.0, 0.2617994);
    sum += sample_frost_ring(uv, rad_uv, 0.73, 18.0, 0.1745329);
    sum += sample_frost_ring(uv, rad_uv, 0.98, 24.0, 0.1308997);
    return sum.rgb / sum.w;
}

// Isotropic 4x4 Gaussian grid (16 unrolled hardware-bilinear taps — faster than 19-tap polar
// rings, valid in Naga 0.19, and completely free of crosshatch/diamond ringing on sharp foliage).
fn sample_soft_bokeh(uv: vec2<f32>, radius: f32) -> vec3<f32> {
    let r = radius / params.surface_size;
    let ox0 = -0.82 * r.x; let ox1 = -0.27 * r.x; let ox2 = 0.27 * r.x; let ox3 = 0.82 * r.x;
    let oy0 = -0.82 * r.y; let oy1 = -0.27 * r.y; let oy2 = 0.27 * r.y; let oy3 = 0.82 * r.y;
    let row0 = (sample_bg_mirror(uv + vec2<f32>(ox0, oy0)) + sample_bg_mirror(uv + vec2<f32>(ox3, oy0))) * 0.145
        + (sample_bg_mirror(uv + vec2<f32>(ox1, oy0)) + sample_bg_mirror(uv + vec2<f32>(ox2, oy0))) * 0.355;
    let row1 = (sample_bg_mirror(uv + vec2<f32>(ox0, oy1)) + sample_bg_mirror(uv + vec2<f32>(ox3, oy1))) * 0.145
        + (sample_bg_mirror(uv + vec2<f32>(ox1, oy1)) + sample_bg_mirror(uv + vec2<f32>(ox2, oy1))) * 0.355;
    let row2 = (sample_bg_mirror(uv + vec2<f32>(ox0, oy2)) + sample_bg_mirror(uv + vec2<f32>(ox3, oy2))) * 0.145
        + (sample_bg_mirror(uv + vec2<f32>(ox1, oy2)) + sample_bg_mirror(uv + vec2<f32>(ox2, oy2))) * 0.355;
    let row3 = (sample_bg_mirror(uv + vec2<f32>(ox0, oy3)) + sample_bg_mirror(uv + vec2<f32>(ox3, oy3))) * 0.145
        + (sample_bg_mirror(uv + vec2<f32>(ox1, oy3)) + sample_bg_mirror(uv + vec2<f32>(ox2, oy3))) * 0.355;
    return (row0 + row3) * 0.145 + (row1 + row2) * 0.355;
}

// ── Struct for Clean Minimalist Element Appearance ──
struct ElementAppearance {
    glyph_mask: f32,
    glyph_color: vec3<f32>,
    fill_mask: f32,
    rim_mask: f32,
    pill_mask: f32,
    fluid_color: vec3<f32>,
    fluid_glow: f32,
};

// ── Segment distance helper for crisp vector icons ──
fn dist_segment(p: vec2<f32>, a: vec2<f32>, b: vec2<f32>) -> f32 {
    let pa = p - a;
    let ba = b - a;
    let h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
    return length(pa - ba * h);
}

// ── Precision circular arc SDF helper (exact Lipschitz-1 distance, continuous normals) ──
fn dist_arc(p: vec2<f32>, c: vec2<f32>, r: f32, a0: f32, a1: f32) -> f32 {
    let d = p - c;
    var ang = atan2(d.y, d.x);
    if ang < a0 {
        ang += 6.2831853;
    }
    let ang_c = clamp(ang, a0, a1);
    let closest = c + vec2<f32>(cos(ang_c), sin(ang_c)) * r;
    return length(p - closest);
}

// ── Precision Vector Letter SDFs for Authentic Camera Toolbar Typography ──
fn draw_letter(p: vec2<f32>, ch: u32, scale: f32) -> f32 {
    let q = p / scale;
    var d = 999.0;
    switch ch {
        // 'C'
        case 67u: {
            let ang = atan2(q.y, q.x);
            if abs(ang) < 0.85 {
                let end_top = vec2<f32>(3.4 * cos(0.85), -3.4 * sin(0.85));
                let end_bot = vec2<f32>(3.4 * cos(0.85),  3.4 * sin(0.85));
                d = min(length(q - end_top), length(q - end_bot));
            } else {
                d = abs(length(q) - 3.4);
            }
        }
        // 'I'
        case 73u: {
            d = dist_segment(q, vec2<f32>(0.0, -4.2), vec2<f32>(0.0, 4.2));
        }
        // 'N'
        case 78u: {
            d = min(dist_segment(q, vec2<f32>(-2.6, -4.2), vec2<f32>(-2.6, 4.2)),
                min(dist_segment(q, vec2<f32>(-2.6, -4.2), vec2<f32>(2.6, 4.2)),
                    dist_segment(q, vec2<f32>(2.6, -4.2), vec2<f32>(2.6, 4.2))));
        }
        // 'E'
        case 69u: {
            d = min(dist_segment(q, vec2<f32>(-2.4, -4.2), vec2<f32>(-2.4, 4.2)),
                min(dist_segment(q, vec2<f32>(-2.4, -4.2), vec2<f32>(2.2, -4.2)),
                min(dist_segment(q, vec2<f32>(-2.4, 0.0),  vec2<f32>(1.6, 0.0)),
                    dist_segment(q, vec2<f32>(-2.4, 4.2),  vec2<f32>(2.2, 4.2)))));
        }
        // 'M'
        case 77u: {
            d = min(dist_segment(q, vec2<f32>(-3.2, 4.2), vec2<f32>(-3.2, -4.2)),
                min(dist_segment(q, vec2<f32>(-3.2, -4.2), vec2<f32>(0.0, 0.5)),
                min(dist_segment(q, vec2<f32>(0.0, 0.5), vec2<f32>(3.2, -4.2)),
                    dist_segment(q, vec2<f32>(3.2, -4.2), vec2<f32>(3.2, 4.2)))));
        }
        // 'A'
        case 65u: {
            d = min(dist_segment(q, vec2<f32>(-2.6, 4.2), vec2<f32>(0.0, -4.2)),
                min(dist_segment(q, vec2<f32>(0.0, -4.2), vec2<f32>(2.6, 4.2)),
                    dist_segment(q, vec2<f32>(-1.4, 1.0), vec2<f32>(1.4, 1.0))));
        }
        // 'T'
        case 84u: {
            d = min(dist_segment(q, vec2<f32>(-2.8, -4.2), vec2<f32>(2.8, -4.2)),
                    dist_segment(q, vec2<f32>(0.0, -4.2), vec2<f32>(0.0, 4.2)));
        }
        // 'P'
        case 80u: {
            let stem = dist_segment(q, vec2<f32>(-2.4, 4.2), vec2<f32>(-2.4, -4.2));
            let loop_top = dist_segment(q, vec2<f32>(-2.4, -4.2), vec2<f32>(0.8, -4.2));
            let loop_bot = dist_segment(q, vec2<f32>(-2.4, -0.2), vec2<f32>(0.8, -0.2));
            let loop_side = dist_segment(q, vec2<f32>(0.8, -4.2), vec2<f32>(0.8, -0.2));
            d = min(stem, min(loop_top, min(loop_bot, loop_side)));
        }
        // 'H'
        case 72u: {
            d = min(dist_segment(q, vec2<f32>(-2.4, -4.2), vec2<f32>(-2.4, 4.2)),
                min(dist_segment(q, vec2<f32>(2.4, -4.2), vec2<f32>(2.4, 4.2)),
                    dist_segment(q, vec2<f32>(-2.4, 0.0), vec2<f32>(2.4, 0.0))));
        }
        // 'O'
        case 79u: {
            d = abs(length(q) - 3.4);
        }
        // 'V'
        case 86u: {
            d = min(dist_segment(q, vec2<f32>(-2.6, -4.2), vec2<f32>(0.0, 4.2)),
                    dist_segment(q, vec2<f32>(0.0, 4.2), vec2<f32>(2.6, -4.2)));
        }
        // 'D'
        case 68u: {
            let stem = dist_segment(q, vec2<f32>(-2.4, -4.2), vec2<f32>(-2.4, 4.2));
            let top_b = dist_segment(q, vec2<f32>(-2.4, -4.2), vec2<f32>(0.4, -4.2));
            let bot_b = dist_segment(q, vec2<f32>(-2.4, 4.2), vec2<f32>(0.4, 4.2));
            let arc_b = abs(length(q - vec2<f32>(0.4, 0.0)) - 4.2);
            let curve = select(999.0, arc_b, q.x >= 0.4);
            d = min(stem, min(top_b, min(bot_b, curve)));
        }
        default: {}
    }
    return d * scale;
}

fn draw_word_cinematic(p: vec2<f32>, scale: f32) -> f32 {
    let sp = 8.4 * scale;
    let d0 = draw_letter(p - vec2<f32>(-4.0 * sp, 0.0), 67u, scale);
    let d1 = draw_letter(p - vec2<f32>(-3.0 * sp, 0.0), 73u, scale);
    let d2 = draw_letter(p - vec2<f32>(-2.0 * sp, 0.0), 78u, scale);
    let d3 = draw_letter(p - vec2<f32>(-1.0 * sp, 0.0), 69u, scale);
    let d4 = draw_letter(p - vec2<f32>( 0.0 * sp, 0.0), 77u, scale);
    let d5 = draw_letter(p - vec2<f32>( 1.0 * sp, 0.0), 65u, scale);
    let d6 = draw_letter(p - vec2<f32>( 2.0 * sp, 0.0), 84u, scale);
    let d7 = draw_letter(p - vec2<f32>( 3.0 * sp, 0.0), 73u, scale);
    let d8 = draw_letter(p - vec2<f32>( 4.0 * sp, 0.0), 67u, scale);
    return min(d0, min(d1, min(d2, min(d3, min(d4, min(d5, min(d6, min(d7, d8))))))));
}

fn draw_word_photo(p: vec2<f32>, scale: f32) -> f32 {
    let sp = 8.2 * scale;
    let d0 = draw_letter(p - vec2<f32>(-2.0 * sp, 0.0), 80u, scale);
    let d1 = draw_letter(p - vec2<f32>(-1.0 * sp, 0.0), 72u, scale);
    let d2 = draw_letter(p - vec2<f32>( 0.0 * sp, 0.0), 79u, scale);
    let d3 = draw_letter(p - vec2<f32>( 1.0 * sp, 0.0), 84u, scale);
    let d4 = draw_letter(p - vec2<f32>( 2.0 * sp, 0.0), 79u, scale);
    return min(d0, min(d1, min(d2, min(d3, d4))));
}

// ── Precision Vector Digit SDFs for High-Resolution Liquid Glass Clock Typography ──
fn draw_digit(p: vec2<f32>, dig: u32, scale: f32) -> f32 {
    let q = p / scale;
    var d = 999.0;
    switch dig {
        case 0u: {
            let outer = rr_sdf(q, vec2<f32>(3.0, 5.0), 2.2);
            d = abs(outer);
        }
        case 1u: {
            let stem = dist_segment(q, vec2<f32>(0.0, -5.0), vec2<f32>(0.0, 5.0));
            let serif = dist_segment(q, vec2<f32>(-2.0, -3.2), vec2<f32>(0.0, -5.0));
            d = min(stem, serif);
        }
        case 2u: {
            let base = dist_segment(q, vec2<f32>(-2.8, 5.0), vec2<f32>(2.8, 5.0));
            let diag = dist_segment(q, vec2<f32>(2.6, -1.8), vec2<f32>(-2.8, 5.0));
            // Semi-circular arch for top of '2' centered at (0.0, -2.4) with radius 2.6
            let arch = abs(length(q - vec2<f32>(0.0, -2.4)) - 2.6);
            let arch_clipped = select(999.0, arch, q.y <= -1.8 || (q.x >= 0.0 && q.y <= -0.5));
            let hook = dist_segment(q, vec2<f32>(-2.6, -2.4), vec2<f32>(-2.6, -1.6));
            d = min(min(base, diag), min(arch_clipped, hook));
        }
        case 3u: {
            let top_arch = abs(length(q - vec2<f32>(0.2, -2.6)) - 2.4);
            let top_clipped = select(999.0, top_arch, q.x >= -0.2 && q.y <= -0.2);
            let top_bar = dist_segment(q, vec2<f32>(-2.6, -5.0), vec2<f32>(0.2, -5.0));
            let bot_arch = abs(length(q - vec2<f32>(0.2, 2.5)) - 2.5);
            let bot_clipped = select(999.0, bot_arch, q.x >= -0.8 && q.y >= 0.0);
            let bot_end = dist_segment(q, vec2<f32>(-2.6, 5.0), vec2<f32>(0.2, 5.0));
            let mid_link = dist_segment(q, vec2<f32>(-0.4, 0.0), vec2<f32>(1.8, 0.0));
            d = min(min(top_bar, top_clipped), min(min(bot_clipped, bot_end), mid_link));
        }
        case 4u: {
            let v_stem = dist_segment(q, vec2<f32>(1.6, -5.0), vec2<f32>(1.6, 5.0));
            let diag = dist_segment(q, vec2<f32>(1.6, -5.0), vec2<f32>(-2.8, 1.5));
            let h_bar = dist_segment(q, vec2<f32>(-2.8, 1.5), vec2<f32>(2.8, 1.5));
            d = min(v_stem, min(diag, h_bar));
        }
        case 5u: {
            let top = dist_segment(q, vec2<f32>(2.8, -5.0), vec2<f32>(-2.6, -5.0));
            let v_upper = dist_segment(q, vec2<f32>(-2.6, -5.0), vec2<f32>(-2.6, -0.5));
            let mid = dist_segment(q, vec2<f32>(-2.6, -0.5), vec2<f32>(0.2, -0.5));
            let bot_arch = abs(length(q - vec2<f32>(0.2, 2.4)) - 2.6);
            let bot_clipped = select(999.0, bot_arch, q.x >= -0.8 && q.y >= -0.5);
            let bot_end = dist_segment(q, vec2<f32>(-2.6, 5.0), vec2<f32>(0.2, 5.0));
            d = min(min(top, v_upper), min(mid, min(bot_clipped, bot_end)));
        }
        case 6u: {
            let bot_loop = abs(length(q - vec2<f32>(0.0, 1.8)) - 2.8);
            let spine = dist_segment(q, vec2<f32>(1.6, -5.0), vec2<f32>(-2.8, 1.8));
            d = min(bot_loop, spine);
        }
        case 7u: {
            let top = dist_segment(q, vec2<f32>(-2.8, -5.0), vec2<f32>(2.8, -5.0));
            let diag = dist_segment(q, vec2<f32>(2.8, -5.0), vec2<f32>(-1.2, 5.0));
            d = min(top, diag);
        }
        case 8u: {
            let top_ring = abs(length(q - vec2<f32>(0.0, -2.4)) - 2.4);
            let bot_ring = abs(length(q - vec2<f32>(0.0, 2.4)) - 2.5);
            d = min(top_ring, bot_ring);
        }
        case 9u: {
            let top_loop = abs(length(q - vec2<f32>(0.0, -1.8)) - 2.8);
            let spine = dist_segment(q, vec2<f32>(-1.6, 5.0), vec2<f32>(2.8, -1.8));
            d = min(top_loop, spine);
        }
        default: {}
    }
    return d * scale;
}

// ── Soft Glowing Pulsing Colon SDF ──
fn draw_colon(p: vec2<f32>, scale: f32) -> f32 {
    let q = p / scale;
    let d_top = length(q - vec2<f32>(0.0, -1.15));
    let d_bot = length(q - vec2<f32>(0.0, 1.15));
    return min(d_top, d_bot) * scale;
}

// ── Precision Percentage Symbol SDF for Battery Percentage ──
fn draw_percent(p: vec2<f32>, scale: f32) -> f32 {
    let q = p / scale;
    let slash = dist_segment(q, vec2<f32>(-2.0, 3.2), vec2<f32>(2.0, -3.2));
    let dot1 = length(q - vec2<f32>(-1.4, -1.8)) - 0.85;
    let dot2 = length(q - vec2<f32>(1.4, 1.8)) - 0.85;
    return min(slash, min(dot1, dot2)) * scale;
}

// ── Extended Letters for Date & Clock Display ──
fn draw_clock_letter(p: vec2<f32>, ch: u32, scale: f32) -> f32 {
    let q = p / scale;
    var d = 999.0;
    switch ch {
        // 'S'
        case 83u: {
            let top = dist_segment(q, vec2<f32>(2.2, -4.2), vec2<f32>(-1.8, -4.2));
            let side_top = dist_segment(q, vec2<f32>(-1.8, -4.2), vec2<f32>(-1.8, -0.5));
            let mid = dist_segment(q, vec2<f32>(-1.8, -0.5), vec2<f32>(1.8, 0.5));
            let side_bot = dist_segment(q, vec2<f32>(1.8, 0.5), vec2<f32>(1.8, 4.2));
            let bot = dist_segment(q, vec2<f32>(1.8, 4.2), vec2<f32>(-2.2, 4.2));
            d = min(min(top, side_top), min(mid, min(side_bot, bot)));
        }
        // 'U'
        case 85u: {
            let left = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(-2.2, 2.2));
            let right = dist_segment(q, vec2<f32>(2.2, -4.2), vec2<f32>(2.2, 2.2));
            let bot = dist_segment(q, vec2<f32>(-2.2, 4.2), vec2<f32>(2.2, 4.2));
            let c_l = dist_segment(q, vec2<f32>(-2.2, 2.2), vec2<f32>(-2.2, 4.2));
            let c_r = dist_segment(q, vec2<f32>(2.2, 2.2), vec2<f32>(2.2, 4.2));
            d = min(min(left, right), min(bot, min(c_l, c_r)));
        }
        // 'N'
        case 78u: {
            d = min(dist_segment(q, vec2<f32>(-2.4, -4.2), vec2<f32>(-2.4, 4.2)),
                min(dist_segment(q, vec2<f32>(-2.4, -4.2), vec2<f32>(2.4, 4.2)),
                    dist_segment(q, vec2<f32>(2.4, -4.2), vec2<f32>(2.4, 4.2))));
        }
        // 'M'
        case 77u: {
            d = min(dist_segment(q, vec2<f32>(-2.8, 4.2), vec2<f32>(-2.8, -4.2)),
                min(dist_segment(q, vec2<f32>(-2.8, -4.2), vec2<f32>(0.0, 0.5)),
                min(dist_segment(q, vec2<f32>(0.0, 0.5), vec2<f32>(2.8, -4.2)),
                    dist_segment(q, vec2<f32>(2.8, -4.2), vec2<f32>(2.8, 4.2)))));
        }
        // 'T'
        case 84u: {
            d = min(dist_segment(q, vec2<f32>(-2.5, -4.2), vec2<f32>(2.5, -4.2)),
                    dist_segment(q, vec2<f32>(0.0, -4.2), vec2<f32>(0.0, 4.2)));
        }
        // 'W'
        case 87u: {
            d = min(dist_segment(q, vec2<f32>(-2.8, -4.2), vec2<f32>(-1.5, 4.2)),
                min(dist_segment(q, vec2<f32>(-1.5, 4.2), vec2<f32>(0.0, -0.5)),
                min(dist_segment(q, vec2<f32>(0.0, -0.5), vec2<f32>(1.5, 4.2)),
                    dist_segment(q, vec2<f32>(1.5, 4.2), vec2<f32>(2.8, -4.2)))));
        }
        // 'F'
        case 70u: {
            d = min(dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(-2.2, 4.2)),
                min(dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(2.2, -4.2)),
                    dist_segment(q, vec2<f32>(-2.2, 0.0), vec2<f32>(1.5, 0.0))));
        }
        // 'R'
        case 82u: {
            let stem = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(-2.2, 4.2));
            let top = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(1.5, -4.2));
            let mid = dist_segment(q, vec2<f32>(-2.2, 0.0), vec2<f32>(1.5, 0.0));
            let side = dist_segment(q, vec2<f32>(1.5, -4.2), vec2<f32>(1.5, 0.0));
            let leg = dist_segment(q, vec2<f32>(-0.5, 0.0), vec2<f32>(2.2, 4.2));
            d = min(min(stem, top), min(mid, min(side, leg)));
        }
        // 'A'
        case 65u: {
            d = min(dist_segment(q, vec2<f32>(-2.4, 4.2), vec2<f32>(0.0, -4.2)),
                min(dist_segment(q, vec2<f32>(0.0, -4.2), vec2<f32>(2.4, 4.2)),
                    dist_segment(q, vec2<f32>(-1.3, 1.0), vec2<f32>(1.3, 1.0))));
        }
        // 'H'
        case 72u: {
            d = min(dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(-2.2, 4.2)),
                min(dist_segment(q, vec2<f32>(2.2, -4.2), vec2<f32>(2.2, 4.2)),
                    dist_segment(q, vec2<f32>(-2.2, 0.0), vec2<f32>(2.2, 0.0))));
        }
        // 'O'
        case 79u: {
            d = abs(length(q) - 3.2);
        }
        // 'C'
        case 67u: {
            let ang = atan2(q.y, q.x);
            if abs(ang) < 0.85 {
                let end_top = vec2<f32>(3.2 * cos(0.85), -3.2 * sin(0.85));
                let end_bot = vec2<f32>(3.2 * cos(0.85),  3.2 * sin(0.85));
                d = min(length(q - end_top), length(q - end_bot));
            } else {
                d = abs(length(q) - 3.2);
            }
        }
        // 'E'
        case 69u: {
            d = min(dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(-2.2, 4.2)),
                min(dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(2.0, -4.2)),
                min(dist_segment(q, vec2<f32>(-2.2, 0.0),  vec2<f32>(1.4, 0.0)),
                    dist_segment(q, vec2<f32>(-2.2, 4.2),  vec2<f32>(2.0, 4.2)))));
        }
        // 'P'
        case 80u: {
            let stem = dist_segment(q, vec2<f32>(-2.2, 4.2), vec2<f32>(-2.2, -4.2));
            let loop_top = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(1.5, -4.2));
            let loop_bot = dist_segment(q, vec2<f32>(-2.2, -0.2), vec2<f32>(1.5, -0.2));
            let loop_side = dist_segment(q, vec2<f32>(1.5, -4.2), vec2<f32>(1.5, -0.2));
            d = min(stem, min(loop_top, min(loop_bot, loop_side)));
        }
        // 'J'
        case 74u: {
            let stem = dist_segment(q, vec2<f32>(1.8, -4.2), vec2<f32>(1.8, 2.2));
            let curve = dist_segment(q, vec2<f32>(1.8, 2.2), vec2<f32>(-1.8, 4.2));
            let hook = dist_segment(q, vec2<f32>(-1.8, 4.2), vec2<f32>(-1.8, 2.0));
            d = min(stem, min(curve, hook));
        }
        // 'B'
        case 66u: {
            let stem = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(-2.2, 4.2));
            let top = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(1.4, -4.2));
            let mid = dist_segment(q, vec2<f32>(-2.2, 0.0), vec2<f32>(1.4, 0.0));
            let bot = dist_segment(q, vec2<f32>(-2.2, 4.2), vec2<f32>(1.4, 4.2));
            let s1 = dist_segment(q, vec2<f32>(1.4, -4.2), vec2<f32>(1.4, 0.0));
            let s2 = dist_segment(q, vec2<f32>(1.4, 0.0), vec2<f32>(1.4, 4.2));
            d = min(min(stem, top), min(min(mid, bot), min(s1, s2)));
        }
        // 'Y'
        case 89u: {
            let l = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(0.0, -0.5));
            let r = dist_segment(q, vec2<f32>(2.2, -4.2), vec2<f32>(0.0, -0.5));
            let stem = dist_segment(q, vec2<f32>(0.0, -0.5), vec2<f32>(0.0, 4.2));
            d = min(min(l, r), stem);
        }
        // 'L'
        case 76u: {
            let stem = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(-2.2, 4.2));
            let bot = dist_segment(q, vec2<f32>(-2.2, 4.2), vec2<f32>(2.0, 4.2));
            d = min(stem, bot);
        }
        // 'G'
        case 71u: {
            let top = dist_segment(q, vec2<f32>(2.0, -4.2), vec2<f32>(-2.2, -4.2));
            let stem = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(-2.2, 4.2));
            let bot = dist_segment(q, vec2<f32>(-2.2, 4.2), vec2<f32>(2.0, 4.2));
            let up = dist_segment(q, vec2<f32>(2.0, 4.2), vec2<f32>(2.0, 0.0));
            let bar = dist_segment(q, vec2<f32>(0.0, 0.0), vec2<f32>(2.0, 0.0));
            d = min(min(top, stem), min(bot, min(up, bar)));
        }
        // 'V'
        case 86u: {
            let l = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(0.0, 4.2));
            let r = dist_segment(q, vec2<f32>(2.2, -4.2), vec2<f32>(0.0, 4.2));
            d = min(l, r);
        }
        // 'D'
        case 68u: {
            let stem = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(-2.2, 4.2));
            let top = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(0.8, -4.2));
            let bot = dist_segment(q, vec2<f32>(-2.2, 4.2), vec2<f32>(0.8, 4.2));
            let diag = dist_segment(q, vec2<f32>(0.8, -4.2), vec2<f32>(2.2, 0.0));
            let diag2 = dist_segment(q, vec2<f32>(2.2, 0.0), vec2<f32>(0.8, 4.2));
            d = min(stem, min(top, min(bot, min(diag, diag2))));
        }
        // 'I'
        case 73u: {
            d = dist_segment(q, vec2<f32>(0.0, -4.2), vec2<f32>(0.0, 4.2));
        }
        // '('
        case 40u: {
            let top = dist_segment(q, vec2<f32>(1.0, -4.2), vec2<f32>(-1.0, 0.0));
            let bot = dist_segment(q, vec2<f32>(-1.0, 0.0), vec2<f32>(1.0, 4.2));
            d = min(top, bot);
        }
        // ')'
        case 41u: {
            let top = dist_segment(q, vec2<f32>(-1.0, -4.2), vec2<f32>(1.0, 0.0));
            let bot = dist_segment(q, vec2<f32>(1.0, 0.0), vec2<f32>(-1.0, 4.2));
            d = min(top, bot);
        }
        // 'K'
        case 75u: {
            let stem = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(-2.2, 4.2));
            let top = dist_segment(q, vec2<f32>(-2.2, 0.0), vec2<f32>(2.0, -4.2));
            let bot = dist_segment(q, vec2<f32>(-1.0, -1.2), vec2<f32>(2.0, 4.2));
            d = min(stem, min(top, bot));
        }
        // 'X'
        case 88u: {
            let d1 = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(2.2, 4.2));
            let d2 = dist_segment(q, vec2<f32>(2.2, -4.2), vec2<f32>(-2.2, 4.2));
            d = min(d1, d2);
        }
        // 'Z'
        case 90u: {
            let top = dist_segment(q, vec2<f32>(-2.2, -4.2), vec2<f32>(2.2, -4.2));
            let diag = dist_segment(q, vec2<f32>(2.2, -4.2), vec2<f32>(-2.2, 4.2));
            let bot = dist_segment(q, vec2<f32>(-2.2, 4.2), vec2<f32>(2.2, 4.2));
            d = min(min(top, diag), bot);
        }
        // '&'
        case 38u: {
            let l_top = abs(length(q - vec2<f32>(0.0, -1.8)) - 1.8);
            let l_bot = abs(length(q - vec2<f32>(0.2, 1.8)) - 2.2);
            let tail = dist_segment(q, vec2<f32>(-1.4, 0.0), vec2<f32>(2.4, 4.0));
            d = min(min(l_top, l_bot), tail);
        }
        default: {}
    }
    return d * scale;
}

// ── Precision Checkmark SDF ──
fn draw_checkmark(p: vec2<f32>, scale: f32) -> f32 {
    let q = p / scale;
    let leg1 = dist_segment(q, vec2<f32>(-3.2, 0.2), vec2<f32>(-1.0, 3.2));
    let leg2 = dist_segment(q, vec2<f32>(-1.0, 3.2), vec2<f32>(3.6, -3.2));
    return (min(leg1, leg2) - 0.75) * scale;
}

// ── Apple SF Pro Rounded Style Liquid Glass Digit SDF ──
fn draw_apple_digit(p: vec2<f32>, dig: u32, scale: f32) -> f32 {
    let q = p / scale;
    var d = 999.0;
    switch dig {
        case 0u: {
            // Smooth rounded stadium squircle with standard optical aspect ratio
            let outer = rr_sdf(q, vec2<f32>(2.4, 5.0), 2.4);
            d = abs(outer);
        }
        case 1u: {
            // Vertical rounded column with curved top beak
            let stem = dist_segment(q, vec2<f32>(0.5, -5.0), vec2<f32>(0.5, 5.0));
            let beak = dist_segment(q, vec2<f32>(-1.3, -3.2), vec2<f32>(0.5, -5.0));
            d = min(stem, beak);
        }
        case 2u: {
            // Top circular arch, diagonal sweep, bottom bar
            let base = dist_segment(q, vec2<f32>(-2.4, 5.0), vec2<f32>(2.4, 5.0));
            // End the arc at the tangent to the diagonal. The adjacent
            // segments supply round caps beyond the angular range.
            let v = q - vec2<f32>(0.0, -2.4);
            let tangent = vec2<f32>(0.80968, 0.5868);
            let diag = dist_segment(q, 2.4 * tangent - vec2<f32>(0.0, 2.4), vec2<f32>(-2.4, 5.0));
            let on_arc = v.y <= 0.0 || v.x * tangent.y >= v.y * tangent.x;
            let arch = select(999.0, abs(length(v) - 2.4), on_arc);
            let hook = dist_segment(q, vec2<f32>(-2.4, -2.4), vec2<f32>(-2.4, -1.6));
            d = min(min(base, diag), min(arch, hook));
        }
        case 3u: {
            // Clamping x gives both half-circles rounded endpoints.
            let bowl = abs(length(vec2<f32>(max(q.x, 0.0), abs(q.y) - 2.5)) - 2.5);
            let arc = length(vec2<f32>(min(q.x, 0.0), bowl));
            let bars = dist_segment(vec2<f32>(q.x, abs(q.y)), vec2<f32>(-2.4, 5.0), vec2<f32>(0.0, 5.0));
            let middle = dist_segment(q, vec2<f32>(-0.6, 0.0), vec2<f32>(0.0, 0.0));
            d = min(arc, min(bars, middle));
        }
        case 4u: {
            // Vertical stem, crossbar, diagonal shoulder
            let v_stem = dist_segment(q, vec2<f32>(1.5, -5.0), vec2<f32>(1.5, 5.0));
            let diag = dist_segment(q, vec2<f32>(1.5, -5.0), vec2<f32>(-2.4, 1.6));
            let h_bar = dist_segment(q, vec2<f32>(-2.4, 1.6), vec2<f32>(2.5, 1.6));
            d = min(v_stem, min(diag, h_bar));
        }
        case 5u: {
            // Top bar, upper drop, flowing into generous circular bowl
            let top = dist_segment(q, vec2<f32>(2.4, -5.0), vec2<f32>(-2.4, -5.0));
            let v_upper = dist_segment(q, vec2<f32>(-2.4, -5.0), vec2<f32>(-2.4, 0.0));
            let mid = dist_segment(q, vec2<f32>(-2.4, 0.0), vec2<f32>(0.0, 0.0));
            let bot_arch = abs(length(q - vec2<f32>(0.0, 2.5)) - 2.5);
            let bot_clipped = select(999.0, bot_arch, q.x >= 0.0);
            let bot_end = dist_segment(q, vec2<f32>(-2.4, 5.0), vec2<f32>(0.0, 5.0));
            d = min(min(top, v_upper), min(mid, min(bot_clipped, bot_end)));
        }
        case 6u: {
            // Sweeping curved back into full circular lower loop
            let bot_loop = abs(length(q - vec2<f32>(0.0, 2.3)) - 2.5);
            let spine = dist_segment(q, vec2<f32>(1.4, -5.0), vec2<f32>(-2.15, 1.02));
            d = min(bot_loop, spine);
        }
        case 7u: {
            // Horizontal bar with rounded corner and sweeping leg
            let top = dist_segment(q, vec2<f32>(-2.4, -5.0), vec2<f32>(2.4, -5.0));
            let diag = dist_segment(q, vec2<f32>(2.4, -5.0), vec2<f32>(-0.8, 5.0));
            d = min(top, diag);
        }
        case 8u: {
            // Two tangent smooth circular loops
            let top_ring = abs(length(q - vec2<f32>(0.0, -2.5)) - 2.3);
            let bot_ring = abs(length(q - vec2<f32>(0.0, 2.5)) - 2.4);
            d = min(top_ring, bot_ring);
        }
        case 9u: {
            // Precise 180-degree typographic rotational counterpart to digit 6
            // Generous circular upper bowl tangent to sweeping diagonal spine
            let top_loop = abs(length(q - vec2<f32>(0.0, -2.3)) - 2.5);
            let spine = dist_segment(q, vec2<f32>(-1.4, 5.0), vec2<f32>(2.15, -1.02));
            d = min(top_loop, spine);
        }
        default: {}
    }
    return d * scale;
}

// ── Physical Liquid Glass 3D Text SDF (Pure 3D Snell Refraction Numerals) ──
fn get_liquid_digit_bounds(dig: u32) -> vec2<f32> {
    if dig == 1u {
        return vec2<f32>(-1.3, 1.3);
    }
    return vec2<f32>(-2.5, 2.5);
}

const CLOCK_STROKE_RADIUS: f32 = 8.5;

fn eval_liquid_text_sdf(p: vec2<f32>, tint: vec4<f32>) -> f32 {
    let hr = tint.x;
    let mn = tint.y;
    let sec = tint.z;

    let h_u = u32(hr) % 12u;
    let h_12 = select(h_u, 12u, h_u == 0u);
    let h_tens = h_12 / 10u;
    let h_ones = h_12 % 10u;
    let m_u = u32(mn) % 60u;
    let m_tens = m_u / 10u;
    let m_ones = m_u % 10u;

    // Scale 12.0 produces heroic Apple OS lockscreen proportions (~120px tall digits)
    let scale = 12.0;
    let cyl_r = CLOCK_STROKE_RADIUS;
    let gap = 10.0;
    let gap_col = 14.0;
    let col_r = 8.0;
    let y_off = 50.0;

    // m0 (tens of minutes)
    let b_m0 = get_liquid_digit_bounds(m_tens);
    let m0_x = col_r + gap_col + cyl_r - (b_m0.x * scale);
    let m0_right = m0_x + b_m0.y * scale + cyl_r;

    // m1 (ones of minutes)
    let b_m1 = get_liquid_digit_bounds(m_ones);
    let m1_x = m0_right + gap + cyl_r - (b_m1.x * scale);
    let m1_right = m1_x + b_m1.y * scale + cyl_r;

    // h1 (ones of hours)
    let b_h1 = get_liquid_digit_bounds(h_ones);
    let h1_x = -col_r - gap_col - cyl_r - (b_h1.y * scale);
    let h1_left = h1_x + b_h1.x * scale - cyl_r;

    // h0 (tens of hours)
    let b_h0 = get_liquid_digit_bounds(h_tens);
    let h0_x = h1_left - gap - cyl_r - (b_h0.y * scale);
    let h0_left = h0_x + b_h0.x * scale - cyl_r;

    // Optical centering for entire time glyph block under date header
    let h_left = select(h1_left, h0_left, h_tens > 0u);
    let x_shift = (m1_right + h_left) * 0.5;

    let p_c = vec2<f32>(p.x + x_shift, p.y - y_off);

    let d_h0 = select(999.0, draw_apple_digit(p_c - vec2<f32>(h0_x, 0.0), h_tens, scale), h_tens > 0u);
    let d_h1 = draw_apple_digit(p_c - vec2<f32>(h1_x, 0.0), h_ones, scale);
    let d_col = draw_colon(p_c - vec2<f32>(0.0, 0.0), scale * 0.85);
    let d_m0 = draw_apple_digit(p_c - vec2<f32>(m0_x, 0.0), m_tens, scale);
    let d_m1 = draw_apple_digit(p_c - vec2<f32>(m1_x, 0.0), m_ones, scale);

    let d_time = min(min(d_h0, d_h1), min(d_col, min(d_m0, d_m1))) - cyl_r;
    return d_time;
}

fn eval_liquid_text_normal(p: vec2<f32>, tint: vec4<f32>) -> vec2<f32> {
    let e = 0.5;
    let dx = eval_liquid_text_sdf(p + vec2<f32>(e, 0.0), tint) - eval_liquid_text_sdf(p - vec2<f32>(e, 0.0), tint);
    let dy = eval_liquid_text_sdf(p + vec2<f32>(0.0, e), tint) - eval_liquid_text_sdf(p - vec2<f32>(0.0, e), tint);
    return normalize(vec2<f32>(dx, dy) + vec2<f32>(1e-6, 1e-6));
}

// ── Evaluator for Todo Row Typography ──
fn eval_todo_row_text(p: vec2<f32>, row_idx: u32) -> f32 {
    let row_y = -105.0 + f32(row_idx) * 44.0;
    let tx_start = -112.0;
    let tx_scale = 1.05;
    let sp = 8.2;
    var d = 999.0;
    if row_idx == 0u {
        // LEETCODE
        let l0 = draw_clock_letter(p - vec2<f32>(tx_start + 0.0 * sp, row_y), 76u, tx_scale); // L
        let l1 = draw_clock_letter(p - vec2<f32>(tx_start + 1.0 * sp, row_y), 69u, tx_scale); // E
        let l2 = draw_clock_letter(p - vec2<f32>(tx_start + 2.0 * sp, row_y), 69u, tx_scale); // E
        let l3 = draw_clock_letter(p - vec2<f32>(tx_start + 3.0 * sp, row_y), 84u, tx_scale); // T
        let l4 = draw_clock_letter(p - vec2<f32>(tx_start + 4.0 * sp, row_y), 67u, tx_scale); // C
        let l5 = draw_clock_letter(p - vec2<f32>(tx_start + 5.0 * sp, row_y), 79u, tx_scale); // O
        let l6 = draw_clock_letter(p - vec2<f32>(tx_start + 6.0 * sp, row_y), 68u, tx_scale); // D
        let l7 = draw_clock_letter(p - vec2<f32>(tx_start + 7.0 * sp, row_y), 69u, tx_scale); // E
        d = min(min(min(l0, l1), min(l2, l3)), min(min(l4, l5), min(l6, l7)));
    } else if row_idx == 1u {
        // LEARN
        let l0 = draw_clock_letter(p - vec2<f32>(tx_start + 0.0 * sp, row_y), 76u, tx_scale); // L
        let l1 = draw_clock_letter(p - vec2<f32>(tx_start + 1.0 * sp, row_y), 69u, tx_scale); // E
        let l2 = draw_clock_letter(p - vec2<f32>(tx_start + 2.0 * sp, row_y), 65u, tx_scale); // A
        let l3 = draw_clock_letter(p - vec2<f32>(tx_start + 3.0 * sp, row_y), 82u, tx_scale); // R
        let l4 = draw_clock_letter(p - vec2<f32>(tx_start + 4.0 * sp, row_y), 78u, tx_scale); // N
        d = min(min(min(l0, l1), min(l2, l3)), l4);
    } else if row_idx == 2u {
        // CERT
        let l0 = draw_clock_letter(p - vec2<f32>(tx_start + 0.0 * sp, row_y), 67u, tx_scale); // C
        let l1 = draw_clock_letter(p - vec2<f32>(tx_start + 1.0 * sp, row_y), 69u, tx_scale); // E
        let l2 = draw_clock_letter(p - vec2<f32>(tx_start + 2.0 * sp, row_y), 82u, tx_scale); // R
        let l3 = draw_clock_letter(p - vec2<f32>(tx_start + 3.0 * sp, row_y), 84u, tx_scale); // T
        d = min(min(l0, l1), min(l2, l3));
    } else if row_idx == 3u {
        // CAREER
        let l0 = draw_clock_letter(p - vec2<f32>(tx_start + 0.0 * sp, row_y), 67u, tx_scale); // C
        let l1 = draw_clock_letter(p - vec2<f32>(tx_start + 1.0 * sp, row_y), 65u, tx_scale); // A
        let l2 = draw_clock_letter(p - vec2<f32>(tx_start + 2.0 * sp, row_y), 82u, tx_scale); // R
        let l3 = draw_clock_letter(p - vec2<f32>(tx_start + 3.0 * sp, row_y), 69u, tx_scale); // E
        let l4 = draw_clock_letter(p - vec2<f32>(tx_start + 4.0 * sp, row_y), 69u, tx_scale); // E
        let l5 = draw_clock_letter(p - vec2<f32>(tx_start + 5.0 * sp, row_y), 82u, tx_scale); // R
        d = min(min(min(l0, l1), min(l2, l3)), min(l4, l5));
    } else if row_idx == 4u {
        // HACKERRANK
        let l0 = draw_clock_letter(p - vec2<f32>(tx_start + 0.0 * sp, row_y), 72u, tx_scale); // H
        let l1 = draw_clock_letter(p - vec2<f32>(tx_start + 0.9 * sp, row_y), 65u, tx_scale); // A
        let l2 = draw_clock_letter(p - vec2<f32>(tx_start + 1.8 * sp, row_y), 67u, tx_scale); // C
        let l3 = draw_clock_letter(p - vec2<f32>(tx_start + 2.7 * sp, row_y), 75u, tx_scale); // K
        let l4 = draw_clock_letter(p - vec2<f32>(tx_start + 3.6 * sp, row_y), 69u, tx_scale); // E
        let l5 = draw_clock_letter(p - vec2<f32>(tx_start + 4.5 * sp, row_y), 82u, tx_scale); // R
        let l6 = draw_clock_letter(p - vec2<f32>(tx_start + 5.4 * sp, row_y), 82u, tx_scale); // R
        let l7 = draw_clock_letter(p - vec2<f32>(tx_start + 6.3 * sp, row_y), 65u, tx_scale); // A
        let l8 = draw_clock_letter(p - vec2<f32>(tx_start + 7.2 * sp, row_y), 78u, tx_scale); // N
        let l9 = draw_clock_letter(p - vec2<f32>(tx_start + 8.1 * sp, row_y), 75u, tx_scale); // K
        d = min(min(min(min(l0, l1), min(l2, l3)), min(l4, l5)), min(min(l6, l7), min(l8, l9)));
    } else if row_idx == 5u {
        // AI & ML
        let l0 = draw_clock_letter(p - vec2<f32>(tx_start + 0.0 * sp, row_y), 65u, tx_scale); // A
        let l1 = draw_clock_letter(p - vec2<f32>(tx_start + 1.1 * sp, row_y), 73u, tx_scale); // I
        let l2 = draw_clock_letter(p - vec2<f32>(tx_start + 2.5 * sp, row_y), 38u, tx_scale); // &
        let l3 = draw_clock_letter(p - vec2<f32>(tx_start + 4.0 * sp, row_y), 77u, tx_scale); // M
        let l4 = draw_clock_letter(p - vec2<f32>(tx_start + 5.2 * sp, row_y), 76u, tx_scale); // L
        d = min(min(min(l0, l1), l2), min(l3, l4));
    }
    return d;
}

// ── Evaluator for Agenda Schedule Row Typography ──
fn eval_agenda_row_text(p: vec2<f32>, row_idx: u32) -> f32 {
    let row_y = -105.0 + f32(row_idx) * 44.0;
    let tm_start = -135.0;
    let tm_sp = 6.8;
    var d_time = 999.0;
    
    // Time badges: 09:00, 11:30, 14:00, 16:30, 18:00, 20:00
    if row_idx == 0u {
        // 09:00
        let t0 = draw_digit(p - vec2<f32>(tm_start + 0.0 * tm_sp, row_y), 0u, 0.75);
        let t1 = draw_digit(p - vec2<f32>(tm_start + 1.0 * tm_sp, row_y), 9u, 0.75);
        let col = draw_colon(p - vec2<f32>(tm_start + 1.8 * tm_sp, row_y), 0.75);
        let t2 = draw_digit(p - vec2<f32>(tm_start + 2.6 * tm_sp, row_y), 0u, 0.75);
        let t3 = draw_digit(p - vec2<f32>(tm_start + 3.6 * tm_sp, row_y), 0u, 0.75);
        d_time = min(min(min(t0, t1), col), min(t2, t3));
    } else if row_idx == 1u {
        // 11:30
        let t0 = draw_digit(p - vec2<f32>(tm_start + 0.0 * tm_sp, row_y), 1u, 0.75);
        let t1 = draw_digit(p - vec2<f32>(tm_start + 1.0 * tm_sp, row_y), 1u, 0.75);
        let col = draw_colon(p - vec2<f32>(tm_start + 1.8 * tm_sp, row_y), 0.75);
        let t2 = draw_digit(p - vec2<f32>(tm_start + 2.6 * tm_sp, row_y), 3u, 0.75);
        let t3 = draw_digit(p - vec2<f32>(tm_start + 3.6 * tm_sp, row_y), 0u, 0.75);
        d_time = min(min(min(t0, t1), col), min(t2, t3));
    } else if row_idx == 2u {
        // 14:00
        let t0 = draw_digit(p - vec2<f32>(tm_start + 0.0 * tm_sp, row_y), 1u, 0.75);
        let t1 = draw_digit(p - vec2<f32>(tm_start + 1.0 * tm_sp, row_y), 4u, 0.75);
        let col = draw_colon(p - vec2<f32>(tm_start + 1.8 * tm_sp, row_y), 0.75);
        let t2 = draw_digit(p - vec2<f32>(tm_start + 2.6 * tm_sp, row_y), 0u, 0.75);
        let t3 = draw_digit(p - vec2<f32>(tm_start + 3.6 * tm_sp, row_y), 0u, 0.75);
        d_time = min(min(min(t0, t1), col), min(t2, t3));
    } else if row_idx == 3u {
        // 16:30
        let t0 = draw_digit(p - vec2<f32>(tm_start + 0.0 * tm_sp, row_y), 1u, 0.75);
        let t1 = draw_digit(p - vec2<f32>(tm_start + 1.0 * tm_sp, row_y), 6u, 0.75);
        let col = draw_colon(p - vec2<f32>(tm_start + 1.8 * tm_sp, row_y), 0.75);
        let t2 = draw_digit(p - vec2<f32>(tm_start + 2.6 * tm_sp, row_y), 3u, 0.75);
        let t3 = draw_digit(p - vec2<f32>(tm_start + 3.6 * tm_sp, row_y), 0u, 0.75);
        d_time = min(min(min(t0, t1), col), min(t2, t3));
    } else if row_idx == 4u {
        // 18:00
        let t0 = draw_digit(p - vec2<f32>(tm_start + 0.0 * tm_sp, row_y), 1u, 0.75);
        let t1 = draw_digit(p - vec2<f32>(tm_start + 1.0 * tm_sp, row_y), 8u, 0.75);
        let col = draw_colon(p - vec2<f32>(tm_start + 1.8 * tm_sp, row_y), 0.75);
        let t2 = draw_digit(p - vec2<f32>(tm_start + 2.6 * tm_sp, row_y), 0u, 0.75);
        let t3 = draw_digit(p - vec2<f32>(tm_start + 3.6 * tm_sp, row_y), 0u, 0.75);
        d_time = min(min(min(t0, t1), col), min(t2, t3));
    } else if row_idx == 5u {
        // 20:00
        let t0 = draw_digit(p - vec2<f32>(tm_start + 0.0 * tm_sp, row_y), 2u, 0.75);
        let t1 = draw_digit(p - vec2<f32>(tm_start + 1.0 * tm_sp, row_y), 0u, 0.75);
        let col = draw_colon(p - vec2<f32>(tm_start + 1.8 * tm_sp, row_y), 0.75);
        let t2 = draw_digit(p - vec2<f32>(tm_start + 2.6 * tm_sp, row_y), 0u, 0.75);
        let t3 = draw_digit(p - vec2<f32>(tm_start + 3.6 * tm_sp, row_y), 0u, 0.75);
        d_time = min(min(min(t0, t1), col), min(t2, t3));
    }

    let ev_start = -92.0;
    let ev_sp = 8.0;
    let sc = 0.95;
    var d_title = 999.0;
    if row_idx == 0u {
        // STANDUP
        let c0 = draw_clock_letter(p - vec2<f32>(ev_start + 0.0 * ev_sp, row_y), 83u, sc);
        let c1 = draw_clock_letter(p - vec2<f32>(ev_start + 1.0 * ev_sp, row_y), 84u, sc);
        let c2 = draw_clock_letter(p - vec2<f32>(ev_start + 2.0 * ev_sp, row_y), 65u, sc);
        let c3 = draw_clock_letter(p - vec2<f32>(ev_start + 3.0 * ev_sp, row_y), 78u, sc);
        let c4 = draw_clock_letter(p - vec2<f32>(ev_start + 4.0 * ev_sp, row_y), 68u, sc);
        let c5 = draw_clock_letter(p - vec2<f32>(ev_start + 5.0 * ev_sp, row_y), 85u, sc);
        let c6 = draw_clock_letter(p - vec2<f32>(ev_start + 6.0 * ev_sp, row_y), 80u, sc);
        d_title = min(min(min(c0, c1), min(c2, c3)), min(min(c4, c5), c6));
    } else if row_idx == 1u {
        // CODE REV
        let c0 = draw_clock_letter(p - vec2<f32>(ev_start + 0.0 * ev_sp, row_y), 67u, sc);
        let c1 = draw_clock_letter(p - vec2<f32>(ev_start + 1.0 * ev_sp, row_y), 79u, sc);
        let c2 = draw_clock_letter(p - vec2<f32>(ev_start + 2.0 * ev_sp, row_y), 68u, sc);
        let c3 = draw_clock_letter(p - vec2<f32>(ev_start + 3.0 * ev_sp, row_y), 69u, sc);
        let c4 = draw_clock_letter(p - vec2<f32>(ev_start + 4.6 * ev_sp, row_y), 82u, sc);
        let c5 = draw_clock_letter(p - vec2<f32>(ev_start + 5.6 * ev_sp, row_y), 69u, sc);
        let c6 = draw_clock_letter(p - vec2<f32>(ev_start + 6.6 * ev_sp, row_y), 86u, sc);
        d_title = min(min(min(c0, c1), min(c2, c3)), min(min(c4, c5), c6));
    } else if row_idx == 2u {
        // DEEP WORK
        let c0 = draw_clock_letter(p - vec2<f32>(ev_start + 0.0 * ev_sp, row_y), 68u, sc);
        let c1 = draw_clock_letter(p - vec2<f32>(ev_start + 1.0 * ev_sp, row_y), 69u, sc);
        let c2 = draw_clock_letter(p - vec2<f32>(ev_start + 2.0 * ev_sp, row_y), 69u, sc);
        let c3 = draw_clock_letter(p - vec2<f32>(ev_start + 3.0 * ev_sp, row_y), 80u, sc);
        let c4 = draw_clock_letter(p - vec2<f32>(ev_start + 4.6 * ev_sp, row_y), 87u, sc);
        let c5 = draw_clock_letter(p - vec2<f32>(ev_start + 5.6 * ev_sp, row_y), 79u, sc);
        let c6 = draw_clock_letter(p - vec2<f32>(ev_start + 6.6 * ev_sp, row_y), 82u, sc);
        let c7 = draw_clock_letter(p - vec2<f32>(ev_start + 7.6 * ev_sp, row_y), 75u, sc);
        d_title = min(min(min(c0, c1), min(c2, c3)), min(min(c4, c5), min(c6, c7)));
    } else if row_idx == 3u {
        // PLANNING
        let c0 = draw_clock_letter(p - vec2<f32>(ev_start + 0.0 * ev_sp, row_y), 80u, sc);
        let c1 = draw_clock_letter(p - vec2<f32>(ev_start + 1.0 * ev_sp, row_y), 76u, sc);
        let c2 = draw_clock_letter(p - vec2<f32>(ev_start + 2.0 * ev_sp, row_y), 65u, sc);
        let c3 = draw_clock_letter(p - vec2<f32>(ev_start + 3.0 * ev_sp, row_y), 78u, sc);
        let c4 = draw_clock_letter(p - vec2<f32>(ev_start + 4.0 * ev_sp, row_y), 78u, sc);
        let c5 = draw_clock_letter(p - vec2<f32>(ev_start + 5.0 * ev_sp, row_y), 73u, sc);
        let c6 = draw_clock_letter(p - vec2<f32>(ev_start + 6.0 * ev_sp, row_y), 78u, sc);
        let c7 = draw_clock_letter(p - vec2<f32>(ev_start + 7.0 * ev_sp, row_y), 71u, sc);
        d_title = min(min(min(c0, c1), min(c2, c3)), min(min(c4, c5), min(c6, c7)));
    } else if row_idx == 4u {
        // WRAP UP
        let c0 = draw_clock_letter(p - vec2<f32>(ev_start + 0.0 * ev_sp, row_y), 87u, sc);
        let c1 = draw_clock_letter(p - vec2<f32>(ev_start + 1.0 * ev_sp, row_y), 82u, sc);
        let c2 = draw_clock_letter(p - vec2<f32>(ev_start + 2.0 * ev_sp, row_y), 65u, sc);
        let c3 = draw_clock_letter(p - vec2<f32>(ev_start + 3.0 * ev_sp, row_y), 80u, sc);
        let c4 = draw_clock_letter(p - vec2<f32>(ev_start + 4.6 * ev_sp, row_y), 85u, sc);
        let c5 = draw_clock_letter(p - vec2<f32>(ev_start + 5.6 * ev_sp, row_y), 80u, sc);
        d_title = min(min(min(c0, c1), min(c2, c3)), min(c4, c5));
    } else if row_idx == 5u {
        // WORKOUT
        let c0 = draw_clock_letter(p - vec2<f32>(ev_start + 0.0 * ev_sp, row_y), 87u, sc);
        let c1 = draw_clock_letter(p - vec2<f32>(ev_start + 1.0 * ev_sp, row_y), 79u, sc);
        let c2 = draw_clock_letter(p - vec2<f32>(ev_start + 2.0 * ev_sp, row_y), 82u, sc);
        let c3 = draw_clock_letter(p - vec2<f32>(ev_start + 3.0 * ev_sp, row_y), 75u, sc);
        let c4 = draw_clock_letter(p - vec2<f32>(ev_start + 4.0 * ev_sp, row_y), 79u, sc);
        let c5 = draw_clock_letter(p - vec2<f32>(ev_start + 5.0 * ev_sp, row_y), 85u, sc);
        let c6 = draw_clock_letter(p - vec2<f32>(ev_start + 6.0 * ev_sp, row_y), 84u, sc);
        d_title = min(min(min(c0, c1), min(c2, c3)), min(min(c4, c5), c6));
    }

    return min(d_time, d_title);
}

// ── Serene Liquid Glass Clock Appearance ──
fn render_element_appearance(local_p: vec2<f32>, half: vec2<f32>, el_type: f32, progress: f32, time: f32, tint: vec4<f32>, is_light: f32) -> ElementAppearance {
    var app: ElementAppearance;
    app.glyph_mask = 0.0;
    app.glyph_color = mix(vec3<f32>(1.0, 1.0, 1.0), vec3<f32>(0.11, 0.14, 0.18), is_light);
    app.fill_mask = 0.0;
    app.rim_mask = 0.0;
    app.pill_mask = 0.0;
    app.fluid_color = vec3<f32>(1.0, 1.0, 1.0);
    app.fluid_glow = 0.0;
    
    if el_type <= 0.0 {
        return app;
    }

    // ─────────────────────────────────────────────────────────────
    // 20. Left Element: Swiss Minimalist Precision Analog Dial (120px)
    // ─────────────────────────────────────────────────────────────
    if el_type >= 19.9 && el_type <= 20.1 {
        let r_p = length(local_p);
        let ang = atan2(local_p.y, local_p.x); // [-pi, pi]
        
        let hr = tint.x;
        let mn = tint.y;
        let sec = tint.z;
        
        // 1. Subtle crystalline dark obsidian tint dial backing (r <= 54px) for 100% contrast against bright backgrounds
        let dial_disk = smoothstep(54.0, 52.0, r_p);
        let dial_backing_mask = dial_disk * 0.40;
        
        // 12 Minimalist Precision Hour Ticks (Scale tuned for 120px diameter, r_outer = 50px)
        let mod_ang = (ang + 3.14159265 / 12.0) % (3.14159265 / 6.0) - (3.14159265 / 12.0);
        let tick_dist = abs(mod_ang) * r_p;
        // Cardinal ticks (12, 3, 6, 9) are solid Swiss batons
        let mod_card = (ang + 3.14159265 / 4.0) % (3.14159265 / 2.0) - (3.14159265 / 4.0);
        let is_cardinal = (abs(mod_card) * r_p < 3.2);
        let tick_inner = select(44.0, 36.0, is_cardinal);
        let tick_rad = (r_p >= tick_inner && r_p <= 49.5);
        var tick_mask = 0.0;
        if tick_rad {
            let tick_w = select(0.9, 1.6, is_cardinal);
            tick_mask = 1.0 - smoothstep(tick_w, tick_w + 0.50, tick_dist);
        }
        
        // Analog Hands angles (clockwise from 12 o'clock = -pi/2)
        let hour_angle = (hr % 12.0 + mn / 60.0 + sec / 3600.0) * (3.14159265 / 6.0) - 1.5707963;
        let min_angle = (mn + sec / 60.0) * (3.14159265 / 30.0) - 1.5707963;
        let sec_angle = sec * (3.14159265 / 30.0) - 1.5707963;
        
        let p_hour = vec2<f32>(cos(hour_angle), sin(hour_angle));
        let p_min = vec2<f32>(cos(min_angle), sin(min_angle));
        let p_sec = vec2<f32>(cos(sec_angle), sin(sec_angle));
        
        // Hour hand: sculpted baton (4.2px width), length 29px, counter-weight 6px
        let d_hour = dist_segment(local_p, -p_hour * 6.0, p_hour * 29.0) - 2.1;
        let mask_hour = 1.0 - smoothstep(-0.4, 0.4, d_hour);
        
        // Minute hand: sleek baton (3.0px width), length 43px, counter-weight 7px
        let d_min = dist_segment(local_p, -p_min * 7.0, p_min * 43.0) - 1.5;
        let mask_min = 1.0 - smoothstep(-0.4, 0.4, d_min);
        
        // Center Pin: double-ring jeweled pivot
        let d_pin = length(local_p) - 4.5;
        let mask_pin = 1.0 - smoothstep(-0.35, 0.35, d_pin);
        let d_pin_core = length(local_p) - 2.2;
        let mask_pin_core = 1.0 - smoothstep(-0.35, 0.35, d_pin_core);
        
        // Second hand: signature radiant lemon-gold #DCF842, length 50px with counter-weight
        let d_sec = dist_segment(local_p, -p_sec * 12.0, p_sec * 50.0) - 0.85;
        let mask_sec = 1.0 - smoothstep(-0.35, 0.35, d_sec);
        
        let gold = vec3<f32>(0.86, 0.97, 0.26);
        let white = vec3<f32>(0.98, 0.99, 1.0);
        
        // Outer aesthetic perimeter glint ring at r = 52.5
        let outer_ring = abs(r_p - 52.5) - 0.75;
        let mask_ring = (1.0 - smoothstep(-0.35, 0.35, outer_ring)) * 0.65;
        
        let white_mask = max(max(tick_mask, mask_hour), max(mask_min, mask_pin));
        
        if mask_sec > 0.05 {
            app.glyph_mask = mask_sec;
            app.glyph_color = gold;
            app.fluid_color = gold;
            app.fluid_glow = exp(-max(d_sec, 0.0) * 0.8) * 0.45;
        } else if mask_pin_core > 0.05 {
            app.glyph_mask = mask_pin_core;
            app.glyph_color = gold;
        } else if white_mask > 0.05 || mask_ring > 0.05 {
            app.glyph_mask = max(white_mask, mask_ring);
            app.glyph_color = white;
        }
        return app;
    }

    // ─────────────────────────────────────────────────────────────
    // 21. Center/Right Element: Digital Liquid Glass Clock + Battery Capsule
    // ─────────────────────────────────────────────────────────────
    if el_type >= 20.9 && el_type <= 21.1 {
        let is_12h = (tint.w > 0.5);
        var hr = tint.x;
        if is_12h {
            if hr == 0.0 {
                hr = 12.0;
            } else if hr > 12.0 {
                hr = hr - 12.0;
            }
        }
        let mn = tint.y;
        let sec = tint.z;
        
        let h_tens = u32(hr / 10.0);
        let h_ones = u32(hr % 10.0);
        let m_tens = u32(mn / 10.0);
        let m_ones = u32(mn % 10.0);
        
        // Digital Clock Row: Centered at center_x = -36.0, y = -10.0
        let center_x = -36.0;
        let clock_y = -10.0;
        let num_scale = 3.0;
        let sp = 20.5;
        
        let d_h0 = draw_digit(local_p - vec2<f32>(center_x - 2.1 * sp, clock_y), h_tens, num_scale);
        let d_h1 = draw_digit(local_p - vec2<f32>(center_x - 1.1 * sp, clock_y), h_ones, num_scale);
        let d_colon = draw_colon(local_p - vec2<f32>(center_x, clock_y), num_scale);
        let d_m0 = draw_digit(local_p - vec2<f32>(center_x + 1.1 * sp, clock_y), m_tens, num_scale);
        let d_m1 = draw_digit(local_p - vec2<f32>(center_x + 2.1 * sp, clock_y), m_ones, num_scale);
        
        // Pulse colon gently with fractional seconds
        let colon_pulse = 0.55 + 0.45 * sin(sec * 3.14159265);
        
        let d_digits = min(min(d_h0, d_h1), min(d_m0, d_m1)) - 0.85;
        let mask_digits = 1.0 - smoothstep(-0.4, 0.4, d_digits);
        let mask_colon = (1.0 - smoothstep(-0.35, 0.35, d_colon)) * colon_pulse;
        
        // Date / Day Row: Elegant sub-row (y = 22.0)
        // Decoded from progress: wday * 10000 + mday * 100 + (bat / 10)
        let wday_code = u32(progress / 10000.0);
        let rem_date = progress % 10000.0;
        let mday_code = u32(rem_date / 100.0);
        let bat_val = (rem_date % 100.0); // 0.0 - 100.0
        
        let d_tens = mday_code / 10u;
        let d_ones = mday_code % 10u;
        
        let date_y = 22.0;
        let date_scale = 1.15;
        let dsp = 9.8;
        let date_cx = center_x;
        
        // Weekday 3 letters: e.g. SUN, MON, TUE, WED, THU, FRI, SAT
        var w0 = 83u; var w1 = 85u; var w2 = 78u; // SUN
        if wday_code == 1u { w0 = 77u; w1 = 79u; w2 = 78u; } // MON
        else if wday_code == 2u { w0 = 84u; w1 = 85u; w2 = 69u; } // TUE
        else if wday_code == 3u { w0 = 87u; w1 = 69u; w2 = 68u; } // WED
        else if wday_code == 4u { w0 = 84u; w1 = 72u; w2 = 85u; } // THU
        else if wday_code == 5u { w0 = 70u; w1 = 82u; w2 = 73u; } // FRI
        else if wday_code == 6u { w0 = 83u; w1 = 65u; w2 = 84u; } // SAT
        
        let dw0 = draw_clock_letter(local_p - vec2<f32>(date_cx - 2.8 * dsp, date_y), w0, date_scale);
        let dw1 = draw_clock_letter(local_p - vec2<f32>(date_cx - 1.8 * dsp, date_y), w1, date_scale);
        let dw2 = draw_clock_letter(local_p - vec2<f32>(date_cx - 0.8 * dsp, date_y), w2, date_scale);
        
        // Date day number
        let dd0 = draw_digit(local_p - vec2<f32>(date_cx + 1.0 * dsp, date_y), d_tens, date_scale);
        let dd1 = draw_digit(local_p - vec2<f32>(date_cx + 2.0 * dsp, date_y), d_ones, date_scale);
        
        let d_date = min(min(dw0, min(dw1, dw2)), min(dd0, dd1)) - 0.52;
        let mask_date = (1.0 - smoothstep(-0.35, 0.35, d_date)) * 0.82;

        // ── Sleek Compact Liquid Glass Battery Pill (Apple-style horizontal battery icon) ──
        let bat_cx = 124.0;
        let bat_cy = 0.0;
        let p_bat = local_p - vec2<f32>(bat_cx, bat_cy);
        
        // Compact Battery Housing: 40px width x 20px height, corner radius 5px
        let bat_half = vec2<f32>(20.0, 10.0);
        let d_shell = rr_sdf(p_bat, bat_half, 5.0);
        // Outer housing stroke (1.4px)
        let mask_shell = smoothstep(0.4, -0.4, abs(d_shell) - 0.7);
        
        // Battery positive terminal bump on the right side (+x = 22.5px, h = 8px)
        let d_bump = rr_sdf(p_bat - vec2<f32>(22.2, 0.0), vec2<f32>(2.2, 4.0), 2.0);
        let mask_bump = smoothstep(0.4, -0.4, d_bump);
        let mask_housing = max(mask_shell, mask_bump) * 0.75;
        
        // Dynamic interior battery fill level according to bat_val (0 - 100%)
        let fill_max_w = 34.0;
        let fill_w = (bat_val / 100.0) * fill_max_w;
        let fill_x = -17.0 + fill_w * 0.5;
        let d_fill = rr_sdf(p_bat - vec2<f32>(fill_x, 0.0), vec2<f32>(max(fill_w * 0.5, 1.0), 7.0), 3.0);
        let mask_fill = smoothstep(0.4, -0.4, d_fill) * 0.85;
        
        // Battery Percentage Number below the icon (y = 22.0) matching the date row baseline
        let bat_u = u32(clamp(bat_val, 0.0, 100.0));
        let b_tens = bat_u / 10u;
        let b_ones = bat_u % 10u;
        let b_scale = 1.05;
        let bsp = 7.2;
        let db0 = draw_digit(local_p - vec2<f32>(bat_cx - 0.8 * bsp, 22.0), b_tens, b_scale);
        let db1 = draw_digit(local_p - vec2<f32>(bat_cx + 0.4 * bsp, 22.0), b_ones, b_scale);
        let d_bnum = min(db0, db1) - 0.45;
        let mask_bnum = (1.0 - smoothstep(-0.35, 0.35, d_bnum)) * 0.85;
        
        let white_elems = max(max(mask_digits, mask_colon), max(mask_date, max(mask_housing, mask_bnum)));
        let gold = mix(vec3<f32>(0.86, 0.97, 0.26), vec3<f32>(0.14, 0.52, 0.26), is_light);
        let white = mix(vec3<f32>(0.98, 0.99, 1.0), vec3<f32>(0.11, 0.14, 0.18), is_light);

        // Proper layering: battery gold fill + housing + crisp white typography
        if mask_fill > 0.05 {
            app.glyph_mask = max(mask_fill, white_elems);
            // Blend fill with outer shell/numbers if overlapping
            app.glyph_color = mix(gold, white, clamp((white_elems - mask_fill) * 2.0, 0.0, 1.0));
            app.fluid_color = gold;
            app.fluid_glow = exp(-max(d_fill, 0.0) * 0.6) * 0.30;
        } else {
            app.glyph_mask = white_elems;
            app.glyph_color = white;
        }
        return app;
    }

    // ─────────────────────────────────────────────────────────────
    // 25. Unified Luxury Minimalist Liquid Glass Widget (320px x 218px)
    // Pure Glassmorphism:
    // Top: Frosted Day Pill (`• SUNDAY`) + Frosted Battery Pill (`⚡ 60%`)
    // Center: Hero Digital Clock (`12:52` PM) with high-contrast adaptive typography
    // Bottom: Frosted Date Pill (`📅 NOV 01`) + Precision Liquid Battery Fill Track
    // Adapts to wallpaper accent color or pure crystalline glass ("otherwise just no color")
    // ─────────────────────────────────────────────────────────────
    if el_type >= 24.9 && el_type <= 25.1 {
        // Pure Liquid Glass Clock Canvas: All typography, calendar icon, and battery capsule
        // are rendered via the subpixel-perfect UIFont vector overlay.
        return app;
    }

    // ─────────────────────────────────────────────────────────────
    // 26. Apple Liquid Glass Todo & Calendar Widget (360x455)
    // ─────────────────────────────────────────────────────────────
    if el_type >= 25.5 && el_type <= 26.5 {
        // Pure Liquid Glass Todo & Calendar Canvas:
        // Text, icons, checkboxes, and interactive sliding tabs are rendered
        // via the subpixel-perfect UIFont vector overlay.
        return app;
    }

    // ─────────────────────────────────────────────────────────────
    // 28. Apple Liquid Glass Bottom Dock Canvas
    // ─────────────────────────────────────────────────────────────
    if el_type >= 27.5 && el_type <= 28.5 {
        // Pure Liquid Glass Dock Canvas:
        // App tiles, icons, tooltips, and active indicator dots are rendered
        // via the subpixel-perfect UIFont vector overlay.
        return app;
    }

    // ─────────────────────────────────────────────────────────────
    // 30. Minimalist Liquid Glass Square Box with Center Action Button
    // ─────────────────────────────────────────────────────────────
    // ─────────────────────────────────────────────────────────────
    // 30. Minimalist Liquid Glass Square Box with Center Action Button
    // ─────────────────────────────────────────────────────────────
    if el_type >= 29.5 && el_type <= 30.5 {
        let is_toggled = (tint.x > 0.5);
        let is_pressed = (tint.y > 0.5);
        let hover_amt = tint.z; // 0.0 - 1.0 spring
        
        // Button tactile scale: slight expansion on hover (+4%), slight compression on press (-5%)
        let btn_scale = select(1.0 + hover_amt * 0.04, 0.94, is_pressed);
        let p_btn = local_p / btn_scale;
        
        let btn_r = 36.0;
        let d_btn = length(p_btn) - btn_r;
        
        // Polished glass button face (subtle frosted translucent glass disc)
        let btn_fill = (1.0 - smoothstep(-0.8, 0.8, d_btn)) * (0.18 + hover_amt * 0.14);
        
        // Button surface specular sunlight catch
        let btn_dir = normalize(p_btn + vec2<f32>(0.001));
        let btn_sun = max(dot(btn_dir, vec2<f32>(-0.6, -0.8)), 0.0);
        let btn_rim = smoothstep(1.4, 0.0, abs(d_btn)) * (btn_sun * 0.65 + 0.30);
        
        // Center Icon: Toggle between Play (triangle) and Pause (two vertical batons)
        var mask_icon = 0.0;
        if is_toggled {
            // Pause: two sleek rounded vertical batons
            let b0 = rr_sdf(p_btn - vec2<f32>(-6.5, 0.0), vec2<f32>(3.0, 11.0), 2.0);
            let b1 = rr_sdf(p_btn - vec2<f32>(6.5, 0.0), vec2<f32>(3.0, 11.0), 2.0);
            let d_pause = min(b0, b1);
            mask_icon = 1.0 - smoothstep(-0.4, 0.4, d_pause);
        } else {
            // Play: precision rounded equilateral triangle (with optical center offset)
            let q = p_btn - vec2<f32>(2.5, 0.0);
            let e0 = dist_segment(q, vec2<f32>(-8.5, -12.5), vec2<f32>(-8.5, 12.5));
            let e1 = dist_segment(q, vec2<f32>(-8.5, 12.5), vec2<f32>(13.5, 0.0));
            let e2 = dist_segment(q, vec2<f32>(13.5, 0.0), vec2<f32>(-8.5, -12.5));
            let tri_edge = min(min(e0, e1), e2);
            let is_in = (q.x >= -8.5) && (q.x * 1.15 + abs(q.y) * 1.4 <= 15.5);
            let d_play = select(tri_edge, -tri_edge, is_in);
            mask_icon = 1.0 - smoothstep(-0.4, 0.4, d_play);
        }

        let white = mix(vec3<f32>(0.98, 0.99, 1.0), vec3<f32>(0.11, 0.14, 0.18), is_light);

        // Pure crisp icon mask (no opaque white blob filling the button)
        app.glyph_mask = mask_icon;
        app.glyph_color = white;

        // Button glass surface specular glint and ethereal hover liquid glow
        let btn_spec = btn_rim * 0.65 + btn_fill * 0.15;
        app.fluid_color = mix(white, vec3<f32>(0.40, 0.82, 1.0), hover_amt);
        app.fluid_glow = btn_spec + exp(-max(d_btn, 0.0) * 0.16) * hover_amt * 0.35 * (1.0 - is_light * 0.5);

        return app;
    }
    

    // ─────────────────────────────────────────────────────────────
    // 35. Liquid Glass Media Control Island (420px x 110px capsule)
    // ─────────────────────────────────────────────────────────────
    if el_type >= 34.5 && el_type <= 35.5 {
        let is_playing = (tint.x > 0.5);
        let prog = clamp(tint.y, 0.0, 1.0);
        let hover_play = tint.z; // 0.0 - 1.0
        let elapsed_sec = tint.w;
        let is_pressed = (progress % 10.0 > 0.5);
        
        // ── 1. Vinyl Album Disc with Music Note (cx = -135.0, cy = -4.0, r = 28.0) ──
        let p_vinyl = local_p - vec2<f32>(-135.0, -4.0);
        let r_vinyl = length(p_vinyl);
        
        let d_disc = r_vinyl - 28.0;
        let mask_disc_edge = smoothstep(0.3, -0.3, abs(d_disc) - 0.45);
        let mask_disc_fill = (1.0 - smoothstep(-0.5, 0.5, d_disc)) * 0.16;
        
        // Concentric vinyl grooves
        var grooves = 0.0;
        if r_vinyl >= 11.5 && r_vinyl <= 26.5 {
            grooves = (sin(r_vinyl * 2.8) * 0.5 + 0.5) * 0.22;
        }
        
        // Center label disc (r = 10.5)
        let d_label = r_vinyl - 10.5;
        let mask_label = (1.0 - smoothstep(-0.4, 0.4, d_label)) * 0.28;
        let mask_spindle = 1.0 - smoothstep(-0.35, 0.35, r_vinyl - 2.8);
        
        // Rotating center music note (♫)
        let rot_speed = select(0.0, time * 2.2, is_playing);
        let p_rot = vec2<f32>(cos(rot_speed) * p_vinyl.x - sin(rot_speed) * p_vinyl.y, 
                              sin(rot_speed) * p_vinyl.x + cos(rot_speed) * p_vinyl.y);
                              
        let d_n1 = length(p_rot - vec2<f32>(-3.2, 2.8)) - 2.0;
        let d_n2 = length(p_rot - vec2<f32>(3.2, 1.2)) - 2.0;
        let d_st1 = dist_segment(p_rot, vec2<f32>(-1.6, 2.8), vec2<f32>(-1.6, -3.8)) - 0.65;
        let d_st2 = dist_segment(p_rot, vec2<f32>(4.8, 1.2), vec2<f32>(4.8, -5.4)) - 0.65;
        let d_bm = dist_segment(p_rot, vec2<f32>(-1.6, -3.8), vec2<f32>(4.8, -5.4)) - 1.0;
        let d_note = min(min(d_n1, d_n2), min(min(d_st1, d_st2), d_bm));
        let mask_note = 1.0 - smoothstep(-0.35, 0.35, d_note);
        
        // ── 2. Equalizer Audio Wave Visualizer (-92.0 to -42.0, y = -4.0) ──
        var eq_mask = 0.0;
        for (var i = 0; i < 5; i++) {
            let bx = -92.0 + f32(i) * 11.0;
            let phase = f32(i) * 1.35;
            let bar_h = select(2.8, 3.5 + 8.5 * abs(sin(time * 3.8 + phase)), is_playing);
            let d_bar = rr_sdf(local_p - vec2<f32>(bx, -4.0), vec2<f32>(1.8, bar_h), 1.2);
            eq_mask = max(eq_mask, 1.0 - smoothstep(-0.35, 0.35, d_bar));
        }
        
        // ── 3. Subtle Vertical Crystalline Divider (x = -26.0, y = -10.0, h = 14.0, terminates 6px above timeline) ──
        let d_sep = rr_sdf(local_p - vec2<f32>(-26.0, -10.0), vec2<f32>(0.5, 14.0), 0.5);
        let mask_sep = (1.0 - smoothstep(-0.35, 0.35, d_sep)) * 0.30;
        
        // ── 4. Transport Controls: Prev (x = 4.0), Play (x = 48.0), Next (x = 92.0) at y = -10.0 ──
        let y_ctrl = -10.0;
        
        // Previous (|<<) at x = 4.0
        let p_prev = local_p - vec2<f32>(4.0, y_ctrl);
        let bar_prev = dist_segment(p_prev, vec2<f32>(-6.5, -5.5), vec2<f32>(-6.5, 5.5)) - 0.85;
        // Two left-pointing triangles
        let q_pr1 = p_prev - vec2<f32>(-2.0, 0.0);
        let e_pr1_0 = dist_segment(q_pr1, vec2<f32>(3.5, -5.5), vec2<f32>(3.5, 5.5));
        let e_pr1_1 = dist_segment(q_pr1, vec2<f32>(3.5, 5.5), vec2<f32>(-3.5, 0.0));
        let e_pr1_2 = dist_segment(q_pr1, vec2<f32>(-3.5, 0.0), vec2<f32>(3.5, -5.5));
        let in_pr1 = (q_pr1.x <= 3.5) && (q_pr1.x * -1.0 + abs(q_pr1.y) * 1.2 <= 4.2);
        let d_tri_pr1 = select(min(min(e_pr1_0, e_pr1_1), e_pr1_2), -min(min(e_pr1_0, e_pr1_1), e_pr1_2), in_pr1) - 0.4;
        
        let q_pr2 = p_prev - vec2<f32>(4.5, 0.0);
        let e_pr2_0 = dist_segment(q_pr2, vec2<f32>(3.5, -5.5), vec2<f32>(3.5, 5.5));
        let e_pr2_1 = dist_segment(q_pr2, vec2<f32>(3.5, 5.5), vec2<f32>(-3.5, 0.0));
        let e_pr2_2 = dist_segment(q_pr2, vec2<f32>(-3.5, 0.0), vec2<f32>(3.5, -5.5));
        let in_pr2 = (q_pr2.x <= 3.5) && (q_pr2.x * -1.0 + abs(q_pr2.y) * 1.2 <= 4.2);
        let d_tri_pr2 = select(min(min(e_pr2_0, e_pr2_1), e_pr2_2), -min(min(e_pr2_0, e_pr2_1), e_pr2_2), in_pr2) - 0.4;
        let mask_prev = 1.0 - smoothstep(-0.4, 0.4, min(bar_prev, min(d_tri_pr1, d_tri_pr2)));
        
        // Next (>>|) at x = 92.0
        let p_next = local_p - vec2<f32>(92.0, y_ctrl);
        let bar_next = dist_segment(p_next, vec2<f32>(6.5, -5.5), vec2<f32>(6.5, 5.5)) - 0.85;
        // Two right-pointing triangles
        let q_nx1 = p_next - vec2<f32>(-4.5, 0.0);
        let e_nx1_0 = dist_segment(q_nx1, vec2<f32>(-3.5, -5.5), vec2<f32>(-3.5, 5.5));
        let e_nx1_1 = dist_segment(q_nx1, vec2<f32>(-3.5, 5.5), vec2<f32>(3.5, 0.0));
        let e_nx1_2 = dist_segment(q_nx1, vec2<f32>(3.5, 0.0), vec2<f32>(-3.5, -5.5));
        let in_nx1 = (q_nx1.x >= -3.5) && (q_nx1.x * 1.0 + abs(q_nx1.y) * 1.2 <= 4.2);
        let d_tri_nx1 = select(min(min(e_nx1_0, e_nx1_1), e_nx1_2), -min(min(e_nx1_0, e_nx1_1), e_nx1_2), in_nx1) - 0.4;
        
        let q_nx2 = p_next - vec2<f32>(2.0, 0.0);
        let e_nx2_0 = dist_segment(q_nx2, vec2<f32>(-3.5, -5.5), vec2<f32>(-3.5, 5.5));
        let e_nx2_1 = dist_segment(q_nx2, vec2<f32>(-3.5, 5.5), vec2<f32>(3.5, 0.0));
        let e_nx2_2 = dist_segment(q_nx2, vec2<f32>(3.5, 0.0), vec2<f32>(-3.5, -5.5));
        let in_nx2 = (q_nx2.x >= -3.5) && (q_nx2.x * 1.0 + abs(q_nx2.y) * 1.2 <= 4.2);
        let d_tri_nx2 = select(min(min(e_nx2_0, e_nx2_1), e_nx2_2), -min(min(e_nx2_0, e_nx2_1), e_nx2_2), in_nx2) - 0.4;
        let mask_next = 1.0 - smoothstep(-0.4, 0.4, min(bar_next, min(d_tri_nx1, d_tri_nx2)));
        
        // Hero Play / Pause Button at x = 48.0
        let btn_scale = select(1.0 + hover_play * 0.05, 0.94, is_pressed);
        let p_btn = (local_p - vec2<f32>(48.0, y_ctrl)) / btn_scale;
        let btn_r = 21.0;
        let d_btn = length(p_btn) - btn_r;
        let btn_fill = (1.0 - smoothstep(-0.8, 0.8, d_btn)) * (0.22 + hover_play * 0.16);
        let btn_dir = normalize(p_btn + vec2<f32>(0.001));
        let btn_sun = max(dot(btn_dir, vec2<f32>(-0.6, -0.8)), 0.0);
        let btn_rim = smoothstep(1.3, 0.0, abs(d_btn)) * (btn_sun * 0.70 + 0.35);
        
        var mask_play_icon = 0.0;
        if is_playing {
            // Pause: two sleek rounded vertical batons
            let b0 = rr_sdf(p_btn - vec2<f32>(-4.2, 0.0), vec2<f32>(2.2, 7.5), 1.6);
            let b1 = rr_sdf(p_btn - vec2<f32>(4.2, 0.0), vec2<f32>(2.2, 7.5), 1.6);
            let d_pause = min(b0, b1);
            mask_play_icon = 1.0 - smoothstep(-0.35, 0.35, d_pause);
        } else {
            // Play: precision equilateral triangle with optical center offset
            let q_pl = p_btn - vec2<f32>(1.8, 0.0);
            let e0 = dist_segment(q_pl, vec2<f32>(-5.5, -8.0), vec2<f32>(-5.5, 8.0));
            let e1 = dist_segment(q_pl, vec2<f32>(-5.5, 8.0), vec2<f32>(9.0, 0.0));
            let e2 = dist_segment(q_pl, vec2<f32>(9.0, 0.0), vec2<f32>(-5.5, -8.0));
            let is_in = (q_pl.x >= -5.5) && (q_pl.x * 1.1 + abs(q_pl.y) * 1.3 <= 10.5);
            let d_pl = select(min(min(e0, e1), e2), -min(min(e0, e1), e2), is_in) - 0.4;
            mask_play_icon = 1.0 - smoothstep(-0.35, 0.35, d_pl);
        }
        
        // ── 5. Timeline Progress Bar Track & Scrubber Knob (y = 22.0) ──
        let y_bar = 22.0;
        // Total track spans from x = 8.0 to x = 138.0 (width = 130.0)
        let bar_len = 130.0;
        let d_rail = rr_sdf(local_p - vec2<f32>(73.0, y_bar), vec2<f32>(65.0, 1.8), 1.4);
        let mask_rail = (1.0 - smoothstep(-0.35, 0.35, d_rail)) * 0.28;
        
        let fill_w = prog * bar_len;
        let fill_cx = 8.0 + fill_w * 0.5;
        let d_fill = rr_sdf(local_p - vec2<f32>(fill_cx, y_bar), vec2<f32>(max(fill_w * 0.5, 1.0), 2.0), 1.4);
        let mask_fill = 1.0 - smoothstep(-0.35, 0.35, d_fill);
        
        // Scrubber Knob (circle r = 4.2)
        let p_knob = local_p - vec2<f32>(8.0 + fill_w, y_bar);
        let d_knob = length(p_knob) - 4.5;
        let mask_knob = 1.0 - smoothstep(-0.35, 0.35, d_knob);
        
        // ── 6. Elapsed Time Display (x = -24.0, y = 22.0) ──
        let cur_sec = u32(elapsed_sec);
        let e_min = (cur_sec / 60u) % 10u;
        let e_s_tens = (cur_sec % 60u) / 10u;
        let e_s_ones = cur_sec % 10u;
        let t_scale = 1.05;
        let tsp = 7.2;
        let d_em = draw_digit(local_p - vec2<f32>(-28.0 - tsp, y_bar), e_min, t_scale);
        let d_ecol = draw_colon(local_p - vec2<f32>(-28.0, y_bar), t_scale);
        let d_es0 = draw_digit(local_p - vec2<f32>(-28.0 + tsp * 0.9, y_bar), e_s_tens, t_scale);
        let d_es1 = draw_digit(local_p - vec2<f32>(-28.0 + tsp * 1.9, y_bar), e_s_ones, t_scale);
        let d_time_text = min(min(d_em, d_ecol), min(d_es0, d_es1)) - 0.42;
        let mask_time_text = (1.0 - smoothstep(-0.35, 0.35, d_time_text)) * 0.85;
        
        // ── 7. Volume Speaker Icon & Soundwaves (x = 148.0, y = y_ctrl) ──
        let p_spk = local_p - vec2<f32>(148.0, y_ctrl);
        // Speaker box: 4px x 6px
        let d_spk_box = rr_sdf(p_spk - vec2<f32>(-4.0, 0.0), vec2<f32>(2.0, 3.0), 0.8);
        // Speaker cone: triangle
        let d_spk_cone = dist_segment(p_spk, vec2<f32>(-2.0, -3.0), vec2<f32>(2.0, -6.5));
        let d_spk_cone_b = dist_segment(p_spk, vec2<f32>(-2.0, 3.0), vec2<f32>(2.0, 6.5));
        let d_spk_cone_f = dist_segment(p_spk, vec2<f32>(2.0, -6.5), vec2<f32>(2.0, 6.5));
        let in_cone = (p_spk.x >= -2.0) && (p_spk.x <= 2.0) && (abs(p_spk.y) <= 3.0 + (p_spk.x + 2.0) * 0.9);
        let d_cone = select(min(min(d_spk_cone, d_spk_cone_b), d_spk_cone_f), -min(min(d_spk_cone, d_spk_cone_b), d_spk_cone_f), in_cone) - 0.35;
        let mask_speaker = 1.0 - smoothstep(-0.35, 0.35, min(d_spk_box, d_cone));
        
        // Soundwave arc 1 (r = 6.8) and arc 2 (r = 10.8)
        let r_arc = length(p_spk - vec2<f32>(1.0, 0.0));
        let ang_arc = atan2(p_spk.y, p_spk.x - 1.0);
        var mask_wave = 0.0;
        if abs(ang_arc) <= 0.85 {
            let d_arc1 = abs(r_arc - 6.5) - 0.75;
            let d_arc2 = abs(r_arc - 10.5) - 0.75;
            mask_wave = 1.0 - smoothstep(-0.35, 0.35, min(d_arc1, d_arc2));
        }
        let mask_sound = max(mask_speaker, mask_wave) * 0.85;
        
        // ── 8. Adaptive Contrast Colors & Master Composite ──
        let primary_glyph = mix(vec3<f32>(0.96, 0.98, 1.0), vec3<f32>(0.11, 0.14, 0.18), is_light);
        let secondary_glyph = mix(vec3<f32>(0.82, 0.86, 0.90), vec3<f32>(0.28, 0.32, 0.38), is_light);
        let gold = mix(vec3<f32>(0.86, 0.97, 0.26), vec3<f32>(0.14, 0.52, 0.26), is_light);
        let cyan = mix(vec3<f32>(0.38, 0.85, 1.0), vec3<f32>(0.06, 0.44, 0.88), is_light);

        let primary_elems = max(
            max(max(mask_prev, mask_next), max(mask_play_icon, mask_time_text)),
            max(mask_speaker, max(mask_wave, mask_disc_edge))
        );
        let secondary_elems = max(
            max(mask_rail, mask_sep),
            max(mask_disc_fill, max(mask_label, max(grooves, btn_fill * 0.3)))
        );

        if eq_mask > 0.05 {
            app.glyph_mask = max(eq_mask, max(primary_elems, secondary_elems));
            app.glyph_color = mix(gold, primary_glyph, clamp((primary_elems - eq_mask) * 2.0, 0.0, 1.0));
            app.fluid_color = gold;
            app.fluid_glow = exp(-abs(local_p.y + 4.0) * 0.25) * 0.35 * (1.0 - is_light * 0.5);
        } else if mask_fill > 0.05 || mask_knob > 0.05 {
            let active_fill = max(mask_fill, mask_knob);
            app.glyph_mask = max(active_fill, max(primary_elems, secondary_elems));
            app.glyph_color = mix(cyan, primary_glyph, clamp((primary_elems - active_fill) * 2.0, 0.0, 1.0));
            app.fluid_color = cyan;
            app.fluid_glow = exp(-max(d_knob, 0.0) * 0.4) * 0.45 * (1.0 - is_light * 0.5);
        } else if mask_note > 0.05 {
            app.glyph_mask = max(mask_note, max(primary_elems, secondary_elems));
            app.glyph_color = gold;
            app.fluid_color = gold;
            app.fluid_glow = exp(-max(d_note, 0.0) * 0.6) * 0.30 * (1.0 - is_light * 0.5);
        } else if primary_elems > 0.02 {
            app.glyph_mask = primary_elems;
            app.glyph_color = primary_glyph;
        } else {
            app.glyph_mask = secondary_elems;
            app.glyph_color = secondary_glyph;
        }

        // Tactile button glow on hover
        if hover_play > 0.01 {
            let glow_col = mix(vec3<f32>(0.40, 0.85, 1.0), vec3<f32>(0.06, 0.44, 0.88), is_light);
            app.fluid_color = mix(app.fluid_color, glow_col, hover_play);
            app.fluid_glow = max(app.fluid_glow, exp(-max(d_btn, 0.0) * 0.16) * hover_play * 0.35 * (1.0 - is_light * 0.5));
        }
        
        return app;
    }

    return app;
}

@fragment
fn fs_main(in: VertexOutput) -> @location(0) vec4<f32> {
    let uv = in.uv;

    // Pure Frameless Overlay Pass (Element type 42.0): renders overlay buffer directly with zero background/card box
    if params.padding >= 41.5 && params.padding <= 42.5 {
        return sample_overlay_linear(uv);
    }

    // Full-Screen Underwater Touch Wave Pass (Element type 29.0):
    // Smooth leading crest and soft trailing wave; outside the packet live desktop shows untouched.
    if params.padding >= 28.5 && params.padding <= 29.5 {
        let age = max(params.tint.x, 0.0);
        let fade = clamp(params.tint.y, 0.0, 1.0);
        if fade <= 0.005 {
            return vec4<f32>(0.0);
        }
        let scale = ripple_scale();
        let delta = (uv - params.pointer_pos) * params.surface_size / scale;
        let r = length(delta);
        let d = r - ripple_front(age);
        if d <= -320.0 || d >= RIPPLE_LEAD {
            return vec4<f32>(0.0);
        }

        let dir = delta / max(r, 1e-4);
        let envelope = smoothstep(-320.0, -58.0, d) * (1.0 - smoothstep(0.0, RIPPLE_LEAD, d));
        let intensity = select(1.0, params.tint.z, params.tint.z > 0.01);
        let strength = intensity * envelope * smoothstep(0.0, 22.0, r) * inverseSqrt(1.0 + r * 0.0028);
        let phase = d * 0.036;
        let wave_slope_scalar = -cos(phase) * strength;
        let wave_curv = sin(phase) * strength;

        let slope_mag = abs(wave_slope_scalar);
        if slope_mag <= 0.004 {
            return vec4<f32>(0.0);
        }

        let amp_px = select(30.5, params.refraction_strength, params.refraction_strength >= 1.0);
        let off_uv = (-dir * wave_slope_scalar * amp_px * scale * fade) / params.surface_size;
        let fringe = clamp(params.dispersion, 0.0, 1.0) * 0.45;
        let uv_r = clamp(uv + off_uv * (1.0 + fringe), vec2<f32>(0.001), vec2<f32>(0.999));
        let uv_g = clamp(uv + off_uv, vec2<f32>(0.001), vec2<f32>(0.999));
        let uv_b = clamp(uv + off_uv * (1.0 - fringe), vec2<f32>(0.001), vec2<f32>(0.999));
        let refr_r = textureSampleLevel(background_texture, background_sampler, uv_r, 0.0).r;
        let refr_g = textureSampleLevel(background_texture, background_sampler, uv_g, 0.0).g;
        let refr_b = textureSampleLevel(background_texture, background_sampler, uv_b, 0.0).b;

        let n3 = normalize(vec3<f32>(-dir.x * wave_slope_scalar * 0.85, -dir.y * wave_slope_scalar * 0.85, 1.0));
        let light_3d = normalize(vec3<f32>(-0.35, -0.55, 0.76));
        let view_vec = vec3<f32>(0.0, 0.0, 1.0);
        let half_vec = normalize(light_3d + view_vec);
        let spec = pow(max(dot(n3, half_vec), 0.0), 38.0) * smoothstep(0.05, 0.55, slope_mag) * fade;
        let crest_caustic = clamp(wave_curv * 0.18, -0.04, 0.22) * fade;
        let crystal_col = vec3<f32>(refr_r, refr_g, refr_b) + vec3<f32>(spec * 0.72 + crest_caustic);
        let alpha = clamp((smoothstep(0.004, 0.125, slope_mag) * 0.96 + spec * 1.1) * fade, 0.0, 1.0);
        return vec4<f32>(crystal_col * alpha, alpha);
    }
    
    // ════════════════════════════════════════════
    // CLEAN GEOMETRIC CONTOUR (ZERO SQUARE SHADOW BOX)
    // ════════════════════════════════════════════
    // Convert surface-space UV (from vertex shader) to local bounds-relative coordinates
    let local_uv = vec2<f32>(
        (uv.x - params.bounds.x) / params.bounds.z,
        (uv.y - params.bounds.y) / params.bounds.w
    );
    
    let bounds_px = vec4<f32>(
        params.bounds.x * params.surface_size.x,
        params.bounds.y * params.surface_size.y,
        params.bounds.z * params.surface_size.x,
        params.bounds.w * params.surface_size.y
    );
    let half_size = vec2<f32>(bounds_px.z * 0.5, bounds_px.w * 0.5);
    let center = vec2<f32>(bounds_px.x + half_size.x, bounds_px.y + half_size.y);
    let local_px = uv * params.surface_size - center;
    let r = min(params.corner_radius, min(half_size.x, half_size.y));
    
    // Dynamic Island & edge-docked widget modes (params.deformation):
    //   0.0 = Floating (symmetric capsule / rounded rect)
    //   1.0 = Attached Straight (flush against screen edge, sharp 90-degree corners)
    //   2.0 = Attached Curved/Notch (flush against screen edge, smooth outward fillet wings)
    let is_liquid_text = (params.padding >= 39.5 && params.padding <= 40.5);
    let is_dockable = (params.padding >= 24.9 && params.padding <= 28.5 && params.padding != 27.25);
    let is_bottom_dock = (params.padding >= 27.9 && params.padding <= 28.5);
    let edge_style = params.deformation;
    let is_attached = (is_dockable && edge_style >= 0.9);
    let is_curved = (is_dockable && edge_style >= 1.5);
    let r_bottom = r;
    let r_fillet = select(24.0, params.curvature, params.curvature >= 4.0);

    // If bottom dock is attached, invert local Y so fillet wings attach to screen bottom bezel
    let eval_px = select(local_px, vec2<f32>(local_px.x, -local_px.y), is_bottom_dock && is_attached);

    var sdf: f32;
    var grad_2d: vec2<f32>;
    var eval_grad = vec2<f32>(0.0, 1.0);

    var glyph_coverage = 0.0;
    if params.padding == 40.25 {
        // UIFont::draw_lens_text stores inside distance in eighth-pixels.
        let at = vec2<i32>(uv * params.surface_size);
        let base_field = textureLoad(overlay_texture, at, 0);
        if base_field.a > 0.0 {
            // Standalone labels already carry premultiplied sRGB coverage.
            if params.premul_srgb > 0.5 {
                return vec4<f32>(decode_srgb(base_field.rgb), base_field.a);
            }
            return sample_overlay_linear(uv);
        }

        // Sticky & expandy liquid hover on clock numerals: sample the 16px SDF field
        // with a viscous magnetic pull toward the pointer and swell the stroke contour.
        var sample_uv = uv;
        var expand_px = 0.0;
        var hover_active = false;
        let ptr_on_clock = params.pointer_pos.x > -0.5 && params.pointer_pos.x < 1.5
            && params.pointer_pos.y > -0.5 && params.pointer_pos.y < 1.5
            && params._pad.x >= 1.5;
        if ptr_on_clock {
            let ptr_px = params.pointer_pos * params.surface_size;
            let pix_px = uv * params.surface_size;
            let to_pix = pix_px - ptr_px;
            let r = sqrt(max(dot(to_pix, to_pix), 1e-6));
            let dir_pix = to_pix / r;
            let u_h = clamp(1.0 - r / 170.0, 0.0, 1.0);
            let hover_swell = u_h * u_h * (3.0 - 2.0 * u_h) * params._pad.y;
            let vel_px = params.pointer_vel * params.surface_size;
            let drift = vel_px / sqrt(324.0 + dot(vel_px, vel_px));
            let trail = to_pix + drift * 36.0;
            let wake = (1.0 - smoothstep(0.0, 130.0, length(trail))) * params._pad.y;
            if hover_swell > 0.001 || wake > 0.001 {
                hover_active = true;
                let pull = hover_swell * 3.8 * (1.0 - exp(-r / 28.0));
                let sticky_px = -dir_pix * pull + drift * (wake * 5.5);
                let edge = vec2<f32>(0.001);
                sample_uv = clamp(uv - sticky_px / params.surface_size, edge, 1.0 - edge);
                expand_px = hover_swell * 3.4 + wake * 1.4;
            }
        }

        let field = select(
            base_field,
            textureSampleLevel(overlay_texture, background_sampler, sample_uv, 0.0),
            hover_active,
        );
        if field.a > 0.0 {
            return vec4<f32>(0.0);
        }

        let raw_sdf = (128.0 - field.r * 255.0) / 8.0;
        let shifted_sdf = raw_sdf - expand_px;
        if field.r == 0.0 || shifted_sdf >= 0.5 {
            // The transparent padding stores up to 16 px of exterior distance.
            // Offset the penumbra towards the lower right, away from the key.
            if params._pad.x < 1.5 || field.r == 0.0 {
                return vec4<f32>(0.0);
            }
            let caster_uv = clamp(
                sample_uv - vec2<f32>(1.0, 3.0) / params.surface_size,
                vec2<f32>(0.001),
                vec2<f32>(0.999),
            );
            let caster = select(
                textureLoad(overlay_texture, at - vec2<i32>(1, 3), 0),
                textureSampleLevel(overlay_texture, background_sampler, caster_uv, 0.0),
                hover_active,
            );
            let distance = (128.0 - caster.r * 255.0) / 8.0 - expand_px;
            let under = dot(textureSampleLevel(background_texture, background_sampler, uv, 0.0).rgb, vec3<f32>(0.2126, 0.7152, 0.0722));
            let shadow = 0.14 * mix(0.2, 1.0, smoothstep(0.02, 0.35, under)) * (1.0 - smoothstep(-3.0, 9.0, distance));
            return vec4<f32>(0.0, 0.0, 0.0, shadow);
        }

        glyph_coverage = select(
            field.g,
            clamp(1.0 - smoothstep(-0.75, 0.5, shifted_sdf), 0.0, 1.0),
            hover_active,
        );
        sdf = min(0.0, shifted_sdf);
        if hover_active {
            let step_uv = vec2<f32>(2.0) / params.surface_size;
            let dx = textureSampleLevel(overlay_texture, background_sampler, clamp(sample_uv - vec2<f32>(step_uv.x, 0.0), vec2<f32>(0.001), vec2<f32>(0.999)), 0.0).r
                   - textureSampleLevel(overlay_texture, background_sampler, clamp(sample_uv + vec2<f32>(step_uv.x, 0.0), vec2<f32>(0.001), vec2<f32>(0.999)), 0.0).r;
            let dy = textureSampleLevel(overlay_texture, background_sampler, clamp(sample_uv - vec2<f32>(0.0, step_uv.y), vec2<f32>(0.001), vec2<f32>(0.999)), 0.0).r
                   - textureSampleLevel(overlay_texture, background_sampler, clamp(sample_uv + vec2<f32>(0.0, step_uv.y), vec2<f32>(0.001), vec2<f32>(0.999)), 0.0).r;
            grad_2d = normalize(vec2<f32>(dx, dy) + vec2<f32>(1e-6));
        } else {
            let dx = textureLoad(overlay_texture, at - vec2<i32>(2, 0), 0).r
                   - textureLoad(overlay_texture, at + vec2<i32>(2, 0), 0).r;
            let dy = textureLoad(overlay_texture, at - vec2<i32>(0, 2), 0).r
                   - textureLoad(overlay_texture, at + vec2<i32>(0, 2), 0).r;
            grad_2d = normalize(vec2<f32>(dx, dy) + vec2<f32>(1e-6));
        }
    } else if is_liquid_text {
        // Pure Liquid Glass 3D Text Surface: the numerals themselves form the physical glass lenses!
        sdf = eval_liquid_text_sdf(local_px, params.tint);
        grad_2d = eval_liquid_text_normal(local_px, params.tint);
    } else if is_curved {
        sdf = rr_sdf_notched(eval_px, half_size, r_bottom, r_fillet);
        eval_grad = rr_normal_fd_notched(eval_px, half_size, r_bottom, r_fillet);
        grad_2d = select(eval_grad, vec2<f32>(eval_grad.x, -eval_grad.y), is_bottom_dock && is_attached);
    } else if is_attached {
        sdf = rr_sdf_docked(eval_px, half_size, 0.0, r_bottom);
        eval_grad = rr_normal_fd_docked(eval_px, half_size, 0.0, r_bottom);
        grad_2d = select(eval_grad, vec2<f32>(eval_grad.x, -eval_grad.y), is_bottom_dock && is_attached);
    } else {
        sdf = rr_sdf(local_px, half_size, r);
        // Take the normal from a rounder outline than the silhouette, so it turns
        // smoothly through corners instead of creasing along the diagonals.
        let normal_r = min(max(r, clamp(params.bevel, 10.0, 36.0) * 1.5), min(half_size.x, half_size.y));
        grad_2d = rr_normal(local_px, half_size, normal_r);
        eval_grad = grad_2d;
    }

    let style_mode = params._pad.x; // 0.0 = Obsidian (Clean), 1.0 = Glassmorphism (Frosted), 2.0 = Liquid Glass
    let is_light = params.is_light;
    // Fade specular, bevel shadow, and ray deflection cleanly into the attached
    // display bezel so flat screen edges and fillet wing tips show no hard seam.
    let bezel_dist = eval_px.y + half_size.y;
    let flat_fade = smoothstep(1.5, 14.0, bezel_dist) * (1.0 - smoothstep(0.55, 0.94, max(-eval_grad.y, 0.0)));
    let curved_fade = smoothstep(4.0, 22.0, bezel_dist) * (1.0 - smoothstep(0.45, 0.85, max(-eval_grad.y, 0.0)));
    let top_flush = select(
        1.0,
        select(flat_fade, curved_fade, is_curved),
        is_attached,
    );
    
    // ════════════════════════════════════════════
    // 1b. PHYSICAL 3D DIRECTIONAL AMBIENT CONTACT SHADOW
    // ════════════════════════════════════════════
    // Nested glass wells (padding == 27.5) sit inside a parent card and skip outer drop shadows.
    let is_nested_well = abs(params.padding - 27.5) < 0.05;
    if sdf > 0.0 {
        if is_liquid_text {
            return sample_overlay_linear(uv);
        }
        if is_nested_well {
            return vec4<f32>(0.0, 0.0, 0.0, 0.0);
        }
        let shadow_radius = select(7.0, 20.0, style_mode >= 1.5);
        if sdf < shadow_radius && top_flush > 0.01 {
            let light_vec_2d = normalize(vec2<f32>(-0.45, -0.65));
            let shadow_facing = max(dot(grad_2d, -light_vec_2d), 0.0);
            let ambient_norm = clamp(sdf / shadow_radius, 0.0, 1.0);
            let ambient_falloff = pow(1.0 - ambient_norm, 3.0);
            let contact_norm = clamp(sdf / 4.5, 0.0, 1.0);
            let contact_falloff = pow(1.0 - contact_norm, 2.2);
            let ambient_w = 0.28 + 0.72 * pow(shadow_facing, 1.35);
            let contact_w = 0.42 + 0.58 * pow(shadow_facing, 1.15);
            let raw_shadow = (ambient_falloff * 0.11 * ambient_w + contact_falloff * 0.21 * contact_w) * top_flush;
            if raw_shadow > 0.003 {
                let under_rgb = textureSampleLevel(background_texture, background_sampler, uv, 0.0).rgb;
                let under = dot(under_rgb, vec3<f32>(0.2126, 0.7152, 0.0722));
                let shadow_strength = mix(0.95, 1.15, is_light) * mix(0.38, 1.0, smoothstep(0.02, 0.30, under));
                let shadow_alpha = clamp(raw_shadow * shadow_strength, 0.0, 0.36);
                if shadow_alpha > 0.002 {
                    // Deep chromatic shadow sloped toward the underlying wallpaper hue
                    let shadow_tint = under_rgb * 0.08;
                    return vec4<f32>(shadow_tint * shadow_alpha, shadow_alpha);
                }
            }
        }
        return vec4<f32>(0.0, 0.0, 0.0, 0.0);
    }
    
    // ════════════════════════════════════════════
    // 2. ANALYTIC CONVEX SQUIRCLE BEZEL & 2D OUTWARD NORMAL
    // ════════════════════════════════════════════
    let depth = max(-sdf, 0.0);
    let panel_limit = max(1.0, min(half_size.x, half_size.y) * 0.48);
    let bezel = select(clamp(params.bevel, 10.0, 36.0),
        min(clamp(params.bevel, 1.5, 36.0), panel_limit), style_mode >= 1.5 && !is_liquid_text);
    let t = clamp(depth / bezel, 0.0, 1.0);       // 0.0 at outer edge, 1.0 where bezel ends

    // ════════════════════════════════════════════
    // 3. PHYSICAL 3D SNELL'S LAW REFRACTION BAND & REAL-TIME CAPILLARY WATER OPTICS
    // ════════════════════════════════════════════
    // Real-time hydrostatic liquid meniscus + capillary rim pull around active pointer
    let ptr_active = params.pointer_pos.x > -0.5 && params.pointer_pos.x < 1.5
        && params.pointer_pos.y > -0.5 && params.pointer_pos.y < 1.5
        && style_mode >= 1.5;
    var water_disp_px = vec2<f32>(0.0);
    var water_grad_bend = vec2<f32>(0.0);
    var water_edge_caustic = 0.0;
    var water_glint = 0.0;
    var water_hover_falloff = 0.0;
    if ptr_active {
        let ptr_px = params.pointer_pos * params.surface_size;
        let pix_px = uv * params.surface_size;
        let to_pix = pix_px - ptr_px;
        let r2 = dot(to_pix, to_pix);
        let r = sqrt(max(r2, 1e-6));
        let dir_pix = to_pix / r;

        // Preserve the resting lens when the pointer stops. Only the wake
        // follows filtered velocity (in pixels per nominal 60 Hz frame).
        let velocity = params.pointer_vel * params.surface_size;
        let drift = velocity / sqrt(324.0 + dot(velocity, velocity));
        let trail = to_pix + drift * 36.0;
        let wake = (1.0 - smoothstep(0.0, select(135.0, 105.0, is_liquid_text), length(trail))) * params._pad.y;
        let u = clamp(1.0 - r / 155.0, 0.0, 1.0);
        let falloff = u * u * (3.0 - 2.0 * u) * params._pad.y;
        water_hover_falloff = falloff;

        let edge_band = 1.0 - smoothstep(0.0, 4.0, depth);
        water_grad_bend = dir_pix * falloff * 0.38 + drift * wake * 0.46;
        water_disp_px = -to_pix * falloff * 0.38 - drift * wake * 12.0;
        water_edge_caustic = edge_band * falloff * 0.42;
        water_glint = falloff * 0.22 * edge_band
            + edge_band * wake * max(0.0, dot(grad_2d, drift));
    }

    // Meniscus refraction vector follows the true analytic surface normal + capillary slope
    let eff_grad = normalize(grad_2d + water_grad_bend);
    let refract_dir = eff_grad;

    // Snell's law through a thick quarter-torus bevel: lines wrap cleanly around
    // small capsules (like macOS 26 Dock & Music bar) while keeping large card centers calm.
    let ior = max(select(1.5, params.ior, params.ior >= 1.0), 1.0);
    let bevel_span = min(max(bezel * 2.9, min(half_size.x, half_size.y) * 0.34), max(min(half_size.x, half_size.y) * 0.65, 1.0));
    let u = clamp(1.0 - depth / bevel_span, 0.0, 0.999);
    let snell_bend = asin(u) - asin(u / ior);
    let edge_bend = tan(snell_bend) / tan(asin(0.999) - asin(0.999 / 1.5));
    let lens_profile = select(
        mix(edge_bend, pow(u, 2.0), 0.38),
        1.0 - smoothstep(0.0, CLOCK_STROKE_RADIUS, depth),
        is_liquid_text,
    );

    let thickness = select(22.0, params.refraction_strength, params.refraction_strength >= 1.0);

    // Continuous interior liquid dome magnification (active in Liquid Glass mode style_mode >= 1.5)
    var dome_disp_px = vec2<f32>(0.0);
    if style_mode >= 1.5 {
        let dome_norm = local_px / half_size;
        let r_sq = clamp(dot(dome_norm, dome_norm), 0.0, 1.0);
        // Thick convex lens curvature while keeping UI labels sharp.
        let dome_curve = mix(0.024, 0.050, clamp((bezel - 10.0) / 26.0, 0.0, 1.0));
        let dome_weight = smoothstep(0.0, bevel_span * 0.75, depth);
        dome_disp_px = -dome_norm * (1.0 - r_sq * 0.42) * (min(half_size.x, half_size.y) * dome_curve) * dome_weight;
    }

    let bend = select(thickness * 2.85, min(thickness * 0.42, 11.0), is_liquid_text);
    // Launcher selection (27.25) travels with the CPU spring. Its lens
    // displaces only the backdrop, leaving overlay text and icons sharp.
    // params.deformation carries signed normalized velocity (-1..1).
    var row_offset = vec2<f32>(0.0);
    var row_mask = 0.0;
    var row_glint = 0.0;
    var row_inset = 0.0;
    var row_rim = 0.0;
    var row_speed = 0.0;
    if params.padding == 27.25 && style_mode >= 1.5 {
        let row_vel = clamp(params.deformation, -1.0, 1.0);
        row_speed = abs(row_vel);
        let p = local_px - vec2<f32>(0.0, params.tint.x);
        // Viscoelastic droplet deformation on the moving box's own edges:
        // leading edge bulges, trailing edge tapers, side walls pinch slightly.
        let y_norm = clamp(p.y / max(params.curvature, 1.0), -1.0, 1.0);
        let lead_taper = row_vel * 0.024 * y_norm;
        let waist_pinch = row_speed * 0.020 * (1.0 - abs(y_norm));
        let extent = vec2<f32>(params.tint.y * (1.0 + lead_taper - waist_pinch), params.curvature);
        let row_r = 16.0 + 6.0 * row_speed;
        let d = -rr_sdf(p, extent, row_r);
        let inner_safe = smoothstep(0.5, 2.0, depth);
        row_mask = smoothstep(-0.75, 0.75, d) * inner_safe;
        if d > -0.75 {
            let n = rr_normal_fd(p, extent, row_r);
            let lip = 1.0 - smoothstep(0.0, 11.0 + 5.0 * row_speed, d);
            row_offset = row_mask * (n * (15.0 + 16.0 * row_speed) * lip - p * vec2<f32>(0.05, 0.24));
            row_rim = row_mask * (1.0 - smoothstep(0.0, 5.5 + 3.5 * row_speed, d));
            let facing = dot(n, vec2<f32>(-0.6, -0.8));
            let dir_sign = select(-1.0, 1.0, row_vel >= 0.0);
            let lead_flare = pow(max(n.y * dir_sign, 0.0), 1.8) * 0.24 * row_speed;
            let side_flare = pow(abs(n.x), 1.8) * 0.18 * row_speed;
            let row_crest = smoothstep(0.0, 0.55, d) * (1.0 - smoothstep(0.55, 1.55 + 0.5 * row_speed, d));
            let row_shoulder = smoothstep(0.4, 1.2, d) * (1.0 - smoothstep(1.2, 3.4 + 1.2 * row_speed, d)) * 0.035 * row_speed;
            row_glint = row_mask * (row_crest * (0.03 + 0.34 * pow(max(facing, 0.0), 2.4) + 0.16 * pow(max(-facing, 0.0), 2.6) + lead_flare + side_flare) + row_shoulder);
            row_inset = row_mask * smoothstep(1.0, 2.2, d) * (1.0 - smoothstep(2.2, 4.8, d)) * (0.025 + 0.025 * row_speed);
        }
    }

    let off_px = (refract_dir * (bend * lens_profile) + dome_disp_px + water_disp_px + row_offset) * top_flush;
    let off_uv = off_px / params.surface_size;

    let debug_mode = 0.0;
    if debug_mode > 0.5 {
        if debug_mode > 1.5 {
            // debug_mode = 2.0: Surface normal view (chromatic rotation around corners)
            let norm_rgb = grad_2d * 0.5 + 0.5;
            return vec4<f32>(norm_rgb.x, norm_rgb.y, 0.5, 1.0);
        }
        let mag = length(off_px) / thickness;
        let r_disp = abs(off_px.x) / thickness;
        let b_disp = abs(off_px.y) / thickness;
        return vec4<f32>(r_disp, mag, b_disp, 1.0);
    }

    // Smooth 7-tap spectral Cauchy dispersion along top-level refractive bevel rims;
    // nested glass wells (27.5) and flat interiors take a single crisp texture tap.
    let rim_factor = smoothstep(bezel * 1.65, 0.0, depth);
    let disp_mask = select(max(rim_factor, row_rim), 0.0, is_nested_well);
    let disp = select(0.0, clamp(select(0.18, params.dispersion, params.dispersion >= 0.01) + water_edge_caustic * 0.08 + row_rim * (0.06 + 0.10 * row_speed), 0.14, 0.32) * disp_mask, disp_mask > 0.001);
    var sharp_col = vec3<f32>(0.0);
    if disp <= 0.001 {
        let raw_uv = uv + off_uv;
        let mx = select(raw_uv.x, -raw_uv.x, raw_uv.x < 0.0);
        let my = select(raw_uv.y, -raw_uv.y, raw_uv.y < 0.0);
        let sample_uv = clamp(
            vec2<f32>(select(mx, 2.0 - mx, mx > 1.0), select(my, 2.0 - my, my > 1.0)),
            vec2<f32>(0.001),
            vec2<f32>(0.999),
        );
        sharp_col = textureSampleLevel(background_texture, background_sampler, sample_uv, 0.0).rgb;
    } else {
        var wsum = vec3<f32>(0.0);
        for (var i = 0; i < 7; i += 1) {
            let f = f32(i) / 6.0; // 0 = red end, 1 = blue end
            let w = vec3<f32>(1.0 - f, 1.0 - abs(2.0 * f - 1.0), f);
            let raw_uv = uv + off_uv * (1.0 + (f - 0.5) * 2.0 * disp);
            let mx = select(raw_uv.x, -raw_uv.x, raw_uv.x < 0.0);
            let my = select(raw_uv.y, -raw_uv.y, raw_uv.y < 0.0);
            let sample_uv = clamp(
                vec2<f32>(select(mx, 2.0 - mx, mx > 1.0), select(my, 2.0 - my, my > 1.0)),
                vec2<f32>(0.001),
                vec2<f32>(0.999),
            );
            sharp_col += w * textureSampleLevel(background_texture, background_sampler, sample_uv, 0.0).rgb;
            wsum += w;
        }
        sharp_col = sharp_col / wsum;
    }

    // Dynamic local background luminance adaptation:
    // Panels honor the surface `is_light` contract matching their CPU text ink;
    // frameless `is_liquid_text` numerals adapt smoothly per-pixel.
    let local_luma = dot(sharp_col, vec3<f32>(0.2126, 0.7152, 0.0722));
    let threshold = select(0.22, params.luminance_threshold, params.luminance_threshold > 0.01);
    let base_effective_light = select(
        select(0.0, 1.0, is_light > 0.5),
        select(select(0.0, 1.0, local_luma > threshold), 1.0, is_light > 0.5),
        is_liquid_text,
    );

    // Contrast presets:
    // 0.0 = Auto: dynamic local luminance response
    // 1.0 = HighContrast: sharp contrast cut
    // 2.0 = Subtle: gentler rim
    // 3.0 = Crystalline: heightened optical reflections
    var effective_light = base_effective_light;
    if is_liquid_text && params.contrast_mode > 0.5 && params.contrast_mode < 1.5 {
        effective_light = select(0.0, 1.0, local_luma > threshold);
    }

    // Tunable rim boost (multiplier: default 1.0, range 0.5..2.5)
    var effective_rim_boost = select(1.0, params.rim_boost, params.rim_boost > 0.01);
    if params.contrast_mode > 2.5 {
        effective_rim_boost *= 1.4;
    } else if params.contrast_mode > 1.5 && params.contrast_mode < 2.5 {
        effective_rim_boost *= 0.8;
    }

    // Luminescent core intensity for dark backgrounds:
    // When local_luma < 0.25 (or effective_light <= 0.5), ensure numerals never fade into dark backgrounds
    var effective_inner_glow = params.inner_glow;
    if effective_light <= 0.5 {
        let dark_depth = clamp((0.25 - local_luma) / 0.25, 0.0, 1.0);
        let auto_glow = dark_depth * 0.25;
        effective_inner_glow = max(effective_inner_glow, auto_glow);
        if params.contrast_mode > 0.5 && params.contrast_mode < 1.5 {
            effective_inner_glow = max(effective_inner_glow, 0.45);
        }
    }

    // Text-heavy sheets need a quieter backdrop than the icon dock.
    let sheet = select(smoothstep(18.0, 48.0, min(half_size.x, half_size.y)), 0.0, is_bottom_dock);
    var col: vec3<f32>;

    if style_mode >= 1.5 {
        if params.refraction_strength <= 0.0 && params.specular_strength <= 0.0 {
            // Power-save fast path: 1-tap clear transmission, zero blur/dispersion overhead.
            col = textureSampleLevel(background_texture, background_sampler, uv, 0.0).rgb;
        } else if is_liquid_text {
            if params.blur_radius < 8.0 {
                // Clear refractive crystal numerals: silky dome roll-off eliminates Euclidean
                // diamond X-creases inside colon dots and sharp stroke corners while keeping
                // crisp convex edge lensing and subtle RGB dispersion.
                let e = vec2<f32>(0.001);
                let wall = pow(1.0 - smoothstep(0.0, 16.0, depth), 1.85);
                let ridge_fade = smoothstep(0.0, 2.2, depth);
                let bend = -grad_2d * wall * (0.45 + 0.55 * ridge_fade) * 13.5 / params.surface_size;
                let lens = vec3<f32>(
                    textureSampleLevel(background_texture, background_sampler, clamp(uv + bend * 1.14, e, 1.0 - e), 0.0).r,
                    textureSampleLevel(background_texture, background_sampler, clamp(uv + bend, e, 1.0 - e), 0.0).g,
                    textureSampleLevel(background_texture, background_sampler, clamp(uv + bend * 0.86, e, 1.0 - e), 0.0).b,
                );
                let d = vec2<f32>(1.8) / params.surface_size;
                let base_uv = uv + off_uv * 0.85;
                let s0 = textureSampleLevel(background_texture, background_sampler, clamp(base_uv + vec2<f32>(-d.x, -d.y), e, 1.0 - e), 0.0).rgb;
                let s1 = textureSampleLevel(background_texture, background_sampler, clamp(base_uv + vec2<f32>( d.x, -d.y), e, 1.0 - e), 0.0).rgb;
                let s2 = textureSampleLevel(background_texture, background_sampler, clamp(base_uv + vec2<f32>(-d.x,  d.y), e, 1.0 - e), 0.0).rgb;
                let s3 = textureSampleLevel(background_texture, background_sampler, clamp(base_uv + vec2<f32>( d.x,  d.y), e, 1.0 - e), 0.0).rgb;
                let micro = (s0 + s1 + s2 + s3) * 0.25;
                let core_mix = smoothstep(3.0, 14.0, depth) * 0.14;
                col = mix(lens, micro, core_mix);
            } else {
                // Solid, airy macOS Tahoe frosted glass numerals: smooth interior diffusion
                // with only a subtle refractive edge (never hollow or noisy).
                let radius = clamp(params.blur_radius * 0.65, 8.0, 22.0);
                let frosted_txt = sample_frost_blur(uv + off_uv * 0.6, radius);
                let text_mix = mix(0.45, 0.78, smoothstep(0.0, 6.0, depth));
                let wall = pow(1.0 - smoothstep(0.0, 6.0, depth), 1.8);
                let bend = -grad_2d * wall * 5.0 / params.surface_size;
                let edge = vec2<f32>(0.001);
                let lens = vec3<f32>(
                    textureSampleLevel(background_texture, background_sampler, clamp(uv + bend * 1.06, edge, 1.0 - edge), 0.0).r,
                    textureSampleLevel(background_texture, background_sampler, clamp(uv + bend, edge, 1.0 - edge), 0.0).g,
                    textureSampleLevel(background_texture, background_sampler, clamp(uv + bend * 0.94, edge, 1.0 - edge), 0.0).b,
                );
                col = mix(lens, frosted_txt, text_mix);
            }
        } else {
            // Apple Liquid Glass Regular material split:
            // - Explicit blur_radius > 0.5: full 60-tap uniform bokeh
            // - Text-bearing cards (Launcher, Control Center, Hub, Tasks, Manage): fast 19-tap
            //   light optical bokeh (r=7.5px) strictly inside the curved bezel so subjects stay
            //   recognizable while twigs never stab through labels.
            // - Dock, compact pills, nested wells, Hero Clock: 100% razor-sharp crystal.
            if params.blur_radius > 0.5 {
                let quiet = sample_frost_blur(uv + off_uv, params.blur_radius);
                let edge_blend = smoothstep(0.0, 0.18, t);
                col = mix(sharp_col, quiet, clamp(0.88 * edge_blend, 0.0, 0.88));
            } else if is_nested_well {
                // Fast 4-tap hardware-bilinear diagonal bokeh (averages 4x4=16 texels via GPU filtering)
                // matching the parent card's r=4.5 softening at 1/4 the bandwidth on iGPUs (UHD 620).
                let e = vec2<f32>(0.001);
                let base_uv = uv + off_uv;
                let d = vec2<f32>(2.4) / params.surface_size;
                let b0 = textureSampleLevel(background_texture, background_sampler, clamp(base_uv + vec2<f32>(-d.x, -d.y), e, 1.0 - e), 0.0).rgb;
                let b1 = textureSampleLevel(background_texture, background_sampler, clamp(base_uv + vec2<f32>( d.x, -d.y), e, 1.0 - e), 0.0).rgb;
                let b2 = textureSampleLevel(background_texture, background_sampler, clamp(base_uv + vec2<f32>(-d.x,  d.y), e, 1.0 - e), 0.0).rgb;
                let b3 = textureSampleLevel(background_texture, background_sampler, clamp(base_uv + vec2<f32>( d.x,  d.y), e, 1.0 - e), 0.0).rgb;
                col = (b0 + b1 + b2 + b3) * 0.25 * 1.12;
            } else if sheet > 0.01 && !is_bottom_dock {
                let bokeh = sample_soft_bokeh(uv + off_uv, 4.5);
                let edge_blend = smoothstep(0.0, 0.16, t);
                col = mix(sharp_col, bokeh, clamp(sheet * edge_blend * 0.78, 0.0, 0.78));
            } else {
                col = sharp_col;
            }
        }
    } else if style_mode >= 0.5 {
        // ── 1.0: LUXURIOUS TRUE-COLOR FROSTED GLASSMORPHISM ──
        // Pure backdrop diffusion, 100% true backdrop color, zero fake white tint or contrast wash
        let text_blur_r = select(30.0, 44.0, effective_light > 0.5);
        let cur_radius = select(clamp(select(24.0, params.blur_radius, params.blur_radius >= 1.0), 1.0, 48.0), text_blur_r, is_liquid_text);
        col = sample_frost_blur(uv, cur_radius);
    } else {
        // ── 0.0: OBSIDIAN / CLEAN BACKGROUND ──
        col = sharp_col;
    }

    // ════════════════════════════════════════════
    // 4. PHYSICAL 3D DIRECTIONAL SPECULAR MENISCUS GLINT (ZERO ARTIFICIAL BORDERS)
    // ════════════════════════════════════════════
    // Real liquid glass has ZERO drawn border lines. The perimeter is defined 100%
    // by Snell refraction bending background rays, plus a directional specular glint
    // that rolls smoothly around the curved squircle edge as the pointer moves.
    let base_light_2d = normalize(vec2<f32>(-0.45, -0.65)); // Top-left key light
    var light_vec_2d = base_light_2d;
    if ptr_active {
        let ptr_px = params.pointer_pos * params.surface_size;
        let to_ptr = ptr_px - uv * params.surface_size;
        let ptr_dir = to_ptr / sqrt(max(dot(to_ptr, to_ptr), 1.0));
        let vel_px = params.pointer_vel * params.surface_size;
        let vel_len = length(vel_px);
        let vel_bias = select(vec2<f32>(0.0), (vel_px / max(vel_len, 1.0)) * min(vel_len / 28.0, 0.45), vel_len > 0.1);
        let target_light = normalize(ptr_dir + vel_bias + vec2<f32>(1e-5));
        light_vec_2d = normalize(mix(base_light_2d, target_light, clamp(0.32 + water_hover_falloff * 0.42, 0.0, 0.72)));
    }
    let shadow_vec_2d = -light_vec_2d;
    let light_facing = max(dot(eff_grad, light_vec_2d), 0.0);
    let shadow_facing = max(dot(eff_grad, shadow_vec_2d), 0.0);
    let glint_power = pow(light_facing, 2.2); // Smooth directional specular lobe across curved corners

    // Razor-thin crystalline specular glint of 1.0px along lit perimeter only (zero artificial corner multiplier)
    let spec_line = smoothstep(1.0, 0.0, depth) * glint_power * params.specular_strength * top_flush;

    // ════════════════════════════════════════════
    // 5. MASTER COMPOSITE (OBSIDIAN, GLASSMORPHISM, LIQUID GLASS)
    // ════════════════════════════════════════════
    var base_surface: vec3<f32>;

    if style_mode < 0.5 {
        // ── 0.0: SOLID CLEAN BACKGROUND (Pure White / Pure Black) ──
        if is_light > 0.5 {
            let edge_subtle = smoothstep(1.5, 0.0, depth) * 0.08 * top_flush;
            base_surface = vec3<f32>(1.0, 1.0, 1.0) - vec3<f32>(edge_subtle);
        } else {
            let edge_rim = smoothstep(1.5, 0.0, depth) * 0.08 * top_flush;
            base_surface = vec3<f32>(0.0, 0.0, 0.0) + vec3<f32>(edge_rim);
        }
    } else if style_mode >= 1.5 && is_liquid_text && params.blur_radius >= 8.0 {
        // macOS Tahoe-inspired solid-translucent frosted glass numerals:
        // uniform luminous fill letting background hues bleed softly through,
        // with a whisper of directional sheen instead of a neon tube outline.
        let ambient = sample_frost_blur(uv, 18.0);
        let luminance = dot(ambient, vec3<f32>(0.2126, 0.7152, 0.0722));
        let pale_sky = smoothstep(0.50, 0.78, luminance);
        let grey = vec3<f32>(dot(col, vec3<f32>(0.2126, 0.7152, 0.0722)));
        let rich = max(mix(grey, col, 1.18), vec3<f32>(0.0));
        let sheen_y = clamp(0.55 - local_px.y / max(half_size.y * 2.0, 1.0), 0.0, 1.0);
        let light_glass = mix(rich * (1.06 + 0.30 * (1.0 - luminance)), vec3<f32>(0.93, 0.96, 1.0), 0.54 + 0.10 * sheen_y);
        let smoked_glass = mix(rich * 0.62, vec3<f32>(0.16, 0.20, 0.26), 0.28);
        let transmission = mix(light_glass, smoked_glass, pale_sky);
        // Subtle feathered catchlight along upper-left & soft bounce lower-right (no tube border).
        let lip = 1.0 - smoothstep(0.25, 1.8, depth);
        let shoulder = smoothstep(0.2, 2.0, depth) * (1.0 - smoothstep(2.0, 8.0, depth));
        let spec = lip * (0.06 + 0.32 * pow(light_facing, 2.2) + 0.16 * pow(shadow_facing, 3.0))
            + shoulder * (0.09 * pow(light_facing, 2.4) + 0.04 * pow(shadow_facing, 2.2));
        let rim_mult = clamp(effective_rim_boost, 0.7, 1.25);
        base_surface = mix(transmission, vec3<f32>(1.0), clamp(spec * rim_mult, 0.0, 0.62));
    } else if style_mode >= 1.5 && is_liquid_text {
        // Clear Crystal Liquid Glass numerals (params.blur_radius < 8.0):
        // Pure transparent refracted wallpaper inside each digit, with sculpted
        // Fresnel bevel highlights, directional specular catchlight, and adaptive
        // dark optical meniscus over bright streaks (lightning/clouds/sun).
        let grey = vec3<f32>(dot(col, vec3<f32>(0.2126, 0.7152, 0.0722)));
        let clear_body = max(mix(grey, col, 1.14), vec3<f32>(0.0));
        let bright_streak = smoothstep(0.38, 0.78, local_luma);
        let dark_bg = 1.0 - bright_streak;

        // Curved 3D bevel profile along the stroke perimeter
        let bevel_lip = smoothstep(2.8, 0.0, depth) * top_flush;
        let inner_shoulder = smoothstep(0.4, 2.2, depth) * (1.0 - smoothstep(2.2, 7.5, depth)) * top_flush;
        let key_arc = pow(light_facing, 2.1);
        let bounce_arc = pow(shadow_facing, 2.6);

        // Derive crystal tint & specular hue from local wallpaper photons (never cold blue on warm scenes)
        let ambient_photons = max(sharp_col, sample_frost_blur(uv, 16.0));
        let ambient_max = max(max(ambient_photons.r, ambient_photons.g), max(ambient_photons.b, 0.008));
        let ambient_chroma = ambient_photons / ambient_max;
        let crystal_hue = mix(vec3<f32>(0.92, 0.94, 0.98), ambient_chroma, clamp(ambient_max * 16.0, 0.0, 0.78));
        let spec_tint = mix(vec3<f32>(1.0, 0.99, 0.98), crystal_hue, 0.42);

        // Crisp specular rim + lower-right internal bounce; attenuates cleanly on blazing highlights
        let rim_amp = (0.28 + 0.66 * key_arc + 0.22 * bounce_arc) * bevel_lip * effective_rim_boost;
        let shoulder_amp = (0.04 + 0.14 * key_arc + 0.05 * bounce_arc) * inner_shoulder * effective_rim_boost;
        let crystal_spec = spec_tint * (rim_amp + shoulder_amp) * (0.22 + 0.78 * dark_bg);

        // Dark optical meniscus on bright wallpaper regions so digits stay crisp over lightning/sky
        let meniscus = smoothstep(2.8, 0.0, depth) * (0.26 + 0.22 * pow(shadow_facing, 1.25)) * bright_streak * effective_rim_boost;
        let edge_depth = smoothstep(0.0, 5.0, depth) * 0.08 * bright_streak;

        // Subtle wallpaper-matched crystal body lift strictly on very dark backgrounds so digits
        // never vanish into pitch black, while remaining ~100% pure transparent glass elsewhere.
        let dark_factor = clamp((0.28 - local_luma) / 0.28, 0.0, 1.0);
        let crystal_body_lift = crystal_hue * (0.048 * dark_factor * dark_bg * effective_rim_boost);

        // Very subtle water caustic glint on pointer hover
        let caustic = (water_edge_caustic * (0.28 + 0.40 * light_facing) + water_glint * 0.28) * top_flush * dark_bg;

        base_surface = clamp(
            clear_body + crystal_body_lift + crystal_spec + vec3<f32>(caustic) - vec3<f32>(meniscus + edge_depth),
            vec3<f32>(0.0),
            vec3<f32>(1.0),
        );
    } else if style_mode >= 1.5 {
        // Pure physical borosilicate glass (ZERO color overlay, ZERO milky wash):
        // Over dark wallpapers, Fresnel specular reflections pop sharper along the curved
        // top-left key arc and opposite lower-right bounce arc, while the interior transmits
        // pure refracted wallpaper light.
        let luma = dot(col, vec3<f32>(0.2126, 0.7152, 0.0722));
        let bright = smoothstep(0.08, 0.82, luma);
        // Feathered bevel entry (eliminates harsh 1px white wireframe sticker outline)
        let lip_entry = smoothstep(0.0, 1.45, depth);
        let key_lobe = pow(light_facing, 2.2);
        let bounce_lobe = pow(shadow_facing, 2.8);
        let corner = clamp(2.0 * abs(eff_grad.x * eff_grad.y), 0.0, 1.0);
        let bounce_w = select(0.22, 0.08, is_nested_well);
        let reflection = 0.025 + 0.68 * key_lobe + bounce_w * bounce_lobe + 0.08 * corner;
        // Polished curved Fresnel lip — rolls softly across the bevel, quiet on nested wells.
        let nested_scale = select(1.0, 0.38, is_nested_well);
        let dark_clarity = mix(0.92, 1.0, bright) * nested_scale;
        let crest = lip_entry * (1.0 - smoothstep(0.85, 4.80, depth)) * 0.155;
        let crest_rgb = vec3<f32>(
            lip_entry * (1.0 - smoothstep(0.85, 5.10, depth)) * 0.155,
            crest,
            lip_entry * (1.0 - smoothstep(0.85, 4.50, depth)) * 0.155,
        );
        // Subtle inner meniscus shoulder along the curved bevel (zero milky interior haze).
        let shoulder = lip_entry * (1.0 - smoothstep(1.0, 8.5, depth)) * 0.042 * (0.20 + 0.80 * key_lobe + 0.24 * bounce_lobe);
        // Minimal TIR meniscus trough (avoid double-border dark lines under bright lips).
        let pale = smoothstep(0.50, 0.90, luma);
        let tir_groove = smoothstep(1.8, 3.2, depth) * (1.0 - smoothstep(3.2, 6.8, depth));
        let shade = select(
            tir_groove * (0.006 + 0.032 * shadow_facing + 0.010 * pale) * top_flush,
            0.0,
            is_nested_well,
        );
        // Subtle backdrop-hued internal light guide along the curved bezel.
        let rim_zone = pow(u, 2.2) * top_flush;
        let internal_guide = col * (0.09 * rim_zone * (0.25 + 0.75 * bounce_lobe + 0.45 * key_lobe));
        let shine = (crest_rgb + vec3<f32>(shoulder)) * (reflection * params.specular_strength * dark_clarity);
        let highlight = (shine + vec3<f32>(water_edge_caustic * 0.16 + water_glint * 0.22)) * top_flush;
        // Ultra-clear glass body transmission (no milky veil, richer chroma along the lens rim).
        let slab_h = sqrt(max(0.0, 1.0 - (1.0 - t) * (1.0 - t)));
        let slab = clamp(bezel / 36.0, 0.0, 1.0) * (1.0 - 0.6 * effective_light);
        let transmit = exp(-vec3<f32>(0.025, 0.018, 0.012) * slab_h * slab);
        let lit = col * transmit + internal_guide;
        let lit_l = dot(lit, vec3<f32>(0.2126, 0.7152, 0.0722));
        // Adaptive Apple Regular vibrancy & highlight roll-off (dark-ink / white-text cards):
        // dark backgrounds stay 100% untouched; bright snow/sunlight roll smoothly into
        // luminous jewel-toned glass so pure #FFFFFF text stays legible without a black slab.
        let is_text_card = (sheet > 0.01 || is_nested_well) && !is_bottom_dock;
        let knee = select(0.34, 0.28, is_text_card);
        let room = select(0.26, 0.22, is_text_card);
        let rolled = knee + room * (1.0 - exp(-max(lit_l - knee, 0.0) / room));
        let tone = select(1.0, rolled / max(lit_l, 0.001), lit_l > knee);
        let bevel_sat = 1.15 + 0.16 * rim_zone;
        let dark_body = max(mix(vec3<f32>(lit_l), lit, bevel_sat) * tone, vec3<f32>(0.0));
        let body_color = mix(dark_body, lit, effective_light);
        // Specular crystal rim lightly kissed by backdrop chroma (stays bright even on dark crimson leaves).
        let edge_max = max(max(col.r, col.g), max(col.b, 0.001));
        let edge_chroma = clamp(col / edge_max, vec3<f32>(0.0), vec3<f32>(1.0));
        let edge_sat = edge_max - min(min(col.r, col.g), col.b);
        let tint_strength = clamp(0.18 + edge_sat * 0.20, 0.18, 0.36);
        let rim_color = mix(
            vec3<f32>(0.96, 0.98, 1.0),
            mix(edge_chroma, vec3<f32>(1.0), 0.45 + 0.30 * bright),
            tint_strength,
        );
        base_surface = mix(
            body_color * (1.0 - max(shade, row_inset)),
            rim_color,
            clamp((highlight + vec3<f32>(row_glint)) * effective_rim_boost, vec3<f32>(0.0), vec3<f32>(1.0)),
        );
    } else if effective_light > 0.5 {
        // ── LIGHT / WHITE BACKDROP: CRYSTALLINE SPECULAR GLINT + SHADOW-SIDE OPTICAL GROUNDING ──
        if is_liquid_text {
            // Pure clear crystal silhouette on bright wallpapers (zero color shade):
            // Crisp 360-degree refractive meniscus contour + neutral optical depth scaled for sunlit areas.
            let bright_boost = smoothstep(0.22, 0.76, local_luma);
            let meniscus_360 = smoothstep(2.3, 0.0, depth) * (0.34 + 0.32 * pow(shadow_facing, 1.35) + 0.14 * bright_boost) * effective_rim_boost;
            let inset_glint = smoothstep(1.3, 2.7, depth) * smoothstep(5.5, 2.7, depth) * pow(light_facing, 1.8) * (0.32 * (1.0 - 0.40 * bright_boost)) * effective_rim_boost;
            let glass_grounding = smoothstep(0.0, 4.8, depth) * (0.10 + 0.12 * bright_boost);
            let moving_caustic = water_edge_caustic * (0.22 + 0.24 * light_facing) + water_glint * 0.46;
            base_surface = col + vec3<f32>(inset_glint + moving_caustic) - vec3<f32>(meniscus_360 + glass_grounding);
        } else {
            let lit_highlight = (spec_line * 0.28 + water_edge_caustic * 0.22 + water_glint * 0.24 + row_glint * 0.85) * effective_rim_boost;
            let shadow_meniscus = smoothstep(1.2, 0.0, depth) * pow(shadow_facing, 2.5) * 0.045 * top_flush + row_inset * 0.8;
            base_surface = col + vec3<f32>(lit_highlight) - vec3<f32>(shadow_meniscus);
        }
    } else {
        // ── DARK / VIBRANT BACKDROP (e.g. Ferns, Retro, Pitch Black): SILKY DARK LIQUID GLASS ──
        // Refined specular rim (no harsh wireframe outline) + subtle optical depth & top sheen.
        let digit_spec_boost = select(1.0, 1.85, is_liquid_text);
        let spec_scale = select(0.38, 0.78, is_liquid_text);
        let rim_lit = select(0.24, 0.58, is_liquid_text);
        let rim_shd = select(0.08, 0.12, is_liquid_text);
        let water_caustic = water_edge_caustic * (0.30 + 0.42 * light_facing) * top_flush + water_glint * 0.32;
        let dark_spec = (spec_line * spec_scale + water_caustic) * digit_spec_boost * effective_rim_boost;
        let dark_rim = smoothstep(1.5, 0.0, depth) * (rim_lit * light_facing + rim_shd * pow(shadow_facing, 2.2)) * top_flush * effective_rim_boost;
        let sheen_grad = clamp(0.5 - local_px.y / max(half_size.y * 2.0, 1.0), 0.0, 1.0);
        let under_l = dot(col, vec3<f32>(0.2126, 0.7152, 0.0722));
        let roll = select(1.0, (0.26 + 0.22 * (under_l - 0.26)) / max(under_l, 0.001), under_l > 0.26);
        let lift = vec3<f32>(0.006 * (1.0 - smoothstep(0.0, 0.08, under_l)));
        let panel_col = select(col * 0.9 * roll + lift, col, is_liquid_text);
        let glass_sheen = select(vec3<f32>(0.022 * sheen_grad + 0.010), vec3<f32>(0.0), is_liquid_text);

        // Crystalline 3D liquid glass transmission:
        // Pure transparent crystal interior with razor-crisp gleaming Fresnel contour on dark wallpapers
        var inner_luma_core = vec3<f32>(0.0);
        if is_liquid_text {
            let cyl_r = 11.0;
            let t_depth = clamp(-sdf / cyl_r, 0.0, 1.0);
            let cyl_bulge = sqrt(max(0.0, 1.0 - (1.0 - t_depth) * (1.0 - t_depth)));

            // Directional top-left glass specular crest (stays transparent rather than milky grey)
            let cyl_diffuse = (0.02 + 0.22 * pow(light_facing, 2.0)) * cyl_bulge * 0.09 * effective_rim_boost;

            // Subtle ambient photon capture without smudging background detail
            let wide_ambient = sample_frost_blur(uv, 14.0);
            let ambient_photons = max(sharp_col, wide_ambient);
            let light_guide = ambient_photons * cyl_bulge * 0.06;

            let ambient_hue = normalize(ambient_photons + vec3<f32>(0.20, 0.28, 0.38));
            let crystal_tint = mix(vec3<f32>(0.94, 0.97, 1.0), ambient_hue, 0.30);

            // Feather-light crystal luminance so glass stays transparent over dark greens/blacks
            let dark_factor = clamp((0.35 - local_luma) / 0.35, 0.0, 1.0);
            let crystal_luminance = (0.02 + 0.035 * dark_factor) * effective_rim_boost;
            let core_glow = pow(cyl_bulge, 1.8) * crystal_luminance;

            // Per-pixel adaptive contrast: if a bright streak (e.g. lightning, clouds, sun glare)
            // cuts behind a numeral on an otherwise dark wallpaper, switch that stroke's rim & depth
            // smoothly from white Fresnel to a crisp dark optical meniscus so it never vanishes.
            let is_clear_crystal = params.blur_radius < 8.0;
            let bright_streak = smoothstep(0.32, 0.72, local_luma);
            let fresnel_att = select(bright_streak * 0.85, bright_streak * 0.35, is_clear_crystal);
            let fresnel_360 = smoothstep(select(1.75, 2.35, is_clear_crystal), 0.0, depth)
                * (select(0.32, 0.44, is_clear_crystal) + select(0.55, 0.68, is_clear_crystal) * light_facing)
                * effective_rim_boost * (1.0 - fresnel_att);

            // Subtle shadow-side bottom reflection
            let shadow_grounding = smoothstep(1.3, 0.0, depth) * pow(shadow_facing, 2.2) * 0.16 * crystal_tint * (1.0 - bright_streak * 0.80);

            // Dark optical meniscus + subtle neutral depth strictly where local_luma is blazing bright
            let meniscus_amp = select(0.40, 0.24, is_clear_crystal) + select(0.28, 0.20, is_clear_crystal) * pow(shadow_facing, 1.25);
            let body_amp = select(0.22, 0.06, is_clear_crystal);
            let streak_meniscus = smoothstep(2.4, 0.0, depth) * meniscus_amp * bright_streak * effective_rim_boost;
            let streak_body = smoothstep(0.0, 6.0, depth) * body_amp * bright_streak;

            inner_luma_core = crystal_tint * ((core_glow + cyl_diffuse) * (1.0 - bright_streak))
                + light_guide * (1.0 - bright_streak * 0.75)
                + vec3<f32>(fresnel_360)
                + shadow_grounding
                - vec3<f32>(streak_meniscus + streak_body);
        }
        base_surface = max(panel_col + glass_sheen + vec3<f32>(dark_spec + dark_rim) + inner_luma_core, vec3<f32>(0.0));
    }

    let app = render_element_appearance(local_px, half_size, params.padding, params.tint.y, params.time, params.tint, effective_light);
    // Compositor backdrop: draw only tint, rim light and UI. Refraction of the
    // windows behind is the compositor's job. Clock numerals and ripples keep their own path.
    let is_ripple = params.padding >= 28.6 && params.padding <= 29.5;
    if params._pad2 > 0.5 && style_mode >= 0.5 && !is_liquid_text && !is_ripple {
        // Body alpha stays above the plugin's mask threshold (0.08); shadows stay below it.
        let body_a = mix(0.12, 0.20, effective_light);
        var c = vec3<f32>(effective_light) * body_a;
        var a = body_a;
        let rim = smoothstep(1.4, 0.0, depth) * (0.10 + 0.45 * glint_power + 0.20 * pow(shadow_facing, 3.0))
            * top_flush;
        c = vec3<f32>(rim) + c * (1.0 - rim);
        a = rim + a * (1.0 - rim);

        let ink = 1.0 - effective_light;
        let fill_a = app.fill_mask * 0.08;
        c = vec3<f32>(ink) * fill_a + c * (1.0 - fill_a);
        a = fill_a + a * (1.0 - fill_a);
        let pill_a = app.pill_mask * 0.88;
        c = vec3<f32>(0.96, 0.97, 1.0) * pill_a + c * (1.0 - pill_a);
        a = pill_a + a * (1.0 - pill_a);
        c = app.glyph_color * app.glyph_mask + c * (1.0 - app.glyph_mask);
        a = app.glyph_mask + a * (1.0 - app.glyph_mask);

        let ov = sample_overlay_linear(uv);
        c = ov.rgb + c * (1.0 - ov.a);
        a = ov.a + a * (1.0 - ov.a);

        var fade = 1.0 - smoothstep(-1.0, 0.0, sdf);
        if params.padding >= 24.9 && params.padding <= 28.5 {
            fade *= clamp(params.tint.z, 0.0, 1.0);
        }
        return vec4<f32>(c * fade, a * fade);
    }

    let side_bevel_flare = 0.0;
    let side_rim_flare = 0.0;

    var fin = base_surface;

    let flare_mag = (side_bevel_flare + side_rim_flare) * mix(1.0, 0.25, effective_light);
    let flare_rgb = vec3<f32>(flare_mag * 1.02, flare_mag * 0.99, flare_mag * 1.04);
    fin += flare_rgb;

    fin += app.fluid_color * (app.fluid_glow * mix(1.0, 0.35, effective_light));
    
    // Dedicated high-contrast selected pill fill (85-90% opacity pure white / light ceramic)
    let pill_fill_target = vec3<f32>(0.96, 0.97, 1.0);
    fin = mix(fin, pill_fill_target, app.pill_mask * 0.88);

    // Low-alpha neutral fill and hairline balanced across linear dark/light overlays
    let fill_target = mix(vec3<f32>(1.0, 1.0, 1.0), vec3<f32>(0.0, 0.0, 0.0), effective_light);
    let fill_strength = mix(0.035, 0.055, effective_light);
    fin = mix(fin, fill_target, app.fill_mask * fill_strength);

    // 1px subtle hairline rim highlight
    let rim_target = mix(vec3<f32>(1.0, 1.0, 1.0), vec3<f32>(0.45, 0.48, 0.55), effective_light);
    fin = mix(fin, rim_target, app.rim_mask * mix(0.12, 0.13, effective_light));

    fin = mix(fin, app.glyph_color, app.glyph_mask);

    // Composite dynamic interactive UI vector overlay (premultiplied sRGB -> premultiplied linear)
    // Pure crisp ink: zero artificial white edge_sheen painted on top of dark text or pills.
    var overlay = sample_overlay_linear(uv);
    if params.padding == 27.0 && params.tint.x < 0.0 {
        overlay *= clamp(-params.tint.x, 0.0, 1.0);
    }
    fin = fin * (1.0 - overlay.a) + overlay.rgb;

    var fin_a = 1.0;
    if params.padding >= 24.9 && params.padding <= 28.5 {
        // Dynamic Island & edge widgets: smooth spring alpha fade during toggle/hide
        fin_a = clamp(params.tint.z, 0.0, 1.0);
    }

    let aa = select(1.0 - smoothstep(-1.0, 0.0, sdf), glyph_coverage, params.padding == 40.25);
    // On a transparent desktop surface the compositor blends encoded pixels.
    // Applying coverage before the hardware sRGB conversion creates white fringes.
    let opacity = fin_a * aa;
    if params.premul_srgb > 0.5 && opacity < 1.0 && (params.padding == 40.25 || is_dockable || params.padding == 27.25) {
        let rgb = clamp(fin, vec3<f32>(0.0), vec3<f32>(1.0));
        let encoded = select(rgb * 12.92, 1.055 * pow(rgb, vec3<f32>(1.0 / 2.4)) - 0.055,
            rgb > vec3<f32>(0.0031308));
        return vec4<f32>(decode_srgb(encoded * opacity), opacity);
    }
    return vec4<f32>(fin * opacity, opacity);
}
