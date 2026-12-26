use glass_core::animation::{Spring, SpringParams};
use glass_core::geometry::{GlassSurface, Shape};
use glass_core::material::Material;
use glass_core::tokens::Tokens;

/// Accent RGB derived from the shared design tokens. Alpha is applied per-widget.
fn accent_rgb() -> [f32; 3] {
    [
        Tokens::ACCENT[0] as f32 / 255.0,
        Tokens::ACCENT[1] as f32 / 255.0,
        Tokens::ACCENT[2] as f32 / 255.0,
    ]
}

/// A high-level glass container (window, card, HUD panel, or floating island).
#[derive(Debug, Clone)]
pub struct GlassCard {
    pub bounds: [f32; 4], // [x, y, w, h] normalized 0.0..1.0
    pub shape: Shape,
    pub material: Material,
    pub blur_radius: f32,
    pub refraction: f32,
    pub dispersion: f32,
    pub bevel: f32,
    pub specular: f32,
    pub fresnel: f32,
    pub tint: [f32; 4],
}

impl GlassCard {
    pub fn new(x: f32, y: f32, w: f32, h: f32) -> Self {
        Self {
            bounds: [x, y, w, h],
            shape: Shape::RoundedRectangle { radius: 24.0 },
            material: Material::LiquidGlass,
            blur_radius: 16.0,
            refraction: 0.50,
            dispersion: 0.015,
            bevel: 7.0,
            specular: 0.80,
            fresnel: 0.55,
            tint: [1.0, 1.0, 1.0, 0.04],
        }
    }

    pub fn island(x: f32, y: f32, w: f32, h: f32) -> Self {
        Self::new(x, y, w, h)
            .shape(Shape::Capsule)
            .bevel(8.0)
            .specular(0.85)
    }

    pub fn shape(mut self, shape: Shape) -> Self {
        self.shape = shape;
        self
    }

    pub fn material(mut self, material: Material) -> Self {
        self.material = material;
        self
    }

    pub fn blur(mut self, blur: f32) -> Self {
        self.blur_radius = blur;
        self
    }

    pub fn refraction(mut self, refraction: f32) -> Self {
        self.refraction = refraction;
        self
    }

    pub fn dispersion(mut self, dispersion: f32) -> Self {
        self.dispersion = dispersion;
        self
    }

    pub fn bevel(mut self, bevel: f32) -> Self {
        self.bevel = bevel;
        self
    }

    pub fn specular(mut self, specular: f32) -> Self {
        self.specular = specular;
        self
    }

    pub fn tint(mut self, r: f32, g: f32, b: f32, a: f32) -> Self {
        self.tint = [r, g, b, a];
        self
    }

    pub fn to_surface(&self) -> GlassSurface {
        GlassSurface::new()
            .material(self.material)
            .shape(self.shape)
            .bounds(
                self.bounds[0],
                self.bounds[1],
                self.bounds[2],
                self.bounds[3],
            )
            .blur(self.blur_radius)
            .refraction(self.refraction)
            .dispersion(self.dispersion)
            .bevel(self.bevel)
            .specular(self.specular)
            .fresnel(self.fresnel)
            .tint(self.tint[0], self.tint[1], self.tint[2], self.tint[3])
    }
}

/// An interactive tactile glass button with spring-driven physics.
#[derive(Debug, Clone)]
pub struct GlassButton {
    pub bounds: [f32; 4],
    pub label: String,
    pub is_hovered: bool,
    pub is_pressed: bool,
    pub scale_spring: Spring,
    pub hover_spring: Spring,
    pub shape: Shape,
}

impl GlassButton {
    pub fn new(x: f32, y: f32, w: f32, h: f32, label: &str) -> Self {
        Self {
            bounds: [x, y, w, h],
            label: label.to_string(),
            is_hovered: false,
            is_pressed: false,
            scale_spring: Spring::with_params(1.0, SpringParams::snappy()),
            hover_spring: Spring::with_params(0.0, SpringParams::smooth()),
            shape: Shape::Capsule,
        }
    }

    pub fn with_shape(mut self, shape: Shape) -> Self {
        self.shape = shape;
        self
    }

    pub fn contains(&self, px: f32, py: f32) -> bool {
        px >= self.bounds[0]
            && px <= self.bounds[0] + self.bounds[2]
            && py >= self.bounds[1]
            && py <= self.bounds[1] + self.bounds[3]
    }

    pub fn on_pointer_move(&mut self, px: f32, py: f32) {
        let inside = self.contains(px, py);
        if inside != self.is_hovered {
            self.is_hovered = inside;
            self.hover_spring.set_target(if inside { 1.0 } else { 0.0 });
            if !inside {
                self.is_pressed = false;
                self.scale_spring.set_target(1.0);
            }
        }
    }

    pub fn on_pointer_down(&mut self, px: f32, py: f32) -> bool {
        if self.contains(px, py) {
            self.is_pressed = true;
            self.scale_spring.set_target(0.94); // tactile compression
            true
        } else {
            false
        }
    }

    pub fn on_pointer_up(&mut self, px: f32, py: f32) -> bool {
        let was_pressed = self.is_pressed;
        self.is_pressed = false;
        // The snappy spring is underdamped, so releasing from 0.94 naturally
        // overshoots past 1.0 before settling — no need for a stuck 1.04 target.
        self.scale_spring.set_target(1.0);
        was_pressed && self.contains(px, py) // Return true on successful click trigger
    }

    pub fn update(&mut self, dt: f32) {
        self.scale_spring.update(dt);
        self.hover_spring.update(dt);
    }

    pub fn to_surface(&self) -> GlassSurface {
        let scale = self.scale_spring.value;
        let hover = self.hover_spring.value;
        let w = self.bounds[2] * scale;
        let h = self.bounds[3] * scale;
        let x = self.bounds[0] + (self.bounds[2] - w) * 0.5;
        let y = self.bounds[1] + (self.bounds[3] - h) * 0.5;

        let alpha = 0.08 + hover * 0.12;

        GlassSurface::new()
            .material(Material::Acrylic)
            .shape(self.shape)
            .bounds(x, y, w, h)
            .blur(16.0 + hover * 8.0)
            .refraction(0.50)
            .fresnel(0.60)
            .specular(0.80)
            .tint(1.0, 1.0, 1.0, alpha)
    }
}

/// An interactive animated toggle switch.
#[derive(Debug, Clone)]
pub struct GlassToggle {
    pub bounds: [f32; 4],
    pub is_on: bool,
    pub knob_spring: Spring,
}

impl GlassToggle {
    pub fn new(x: f32, y: f32, w: f32, h: f32, initial: bool) -> Self {
        let target = if initial { 1.0 } else { 0.0 };
        Self {
            bounds: [x, y, w, h],
            is_on: initial,
            knob_spring: Spring::with_params(target, SpringParams::smooth()),
        }
    }

    pub fn toggle(&mut self) -> bool {
        self.is_on = !self.is_on;
        self.knob_spring
            .set_target(if self.is_on { 1.0 } else { 0.0 });
        self.is_on
    }

    pub fn contains(&self, px: f32, py: f32) -> bool {
        px >= self.bounds[0]
            && px <= self.bounds[0] + self.bounds[2]
            && py >= self.bounds[1]
            && py <= self.bounds[1] + self.bounds[3]
    }

    pub fn on_pointer_down(&mut self, px: f32, py: f32) -> bool {
        if self.contains(px, py) {
            self.toggle();
            true
        } else {
            false
        }
    }

    pub fn update(&mut self, dt: f32) {
        self.knob_spring.update(dt);
    }

    pub fn to_surfaces(&self) -> Vec<GlassSurface> {
        let t = self.knob_spring.value.clamp(0.0, 1.0);

        // Background track (capsule): neutral slate blending into the accent when on
        let accent = accent_rgb();
        let track_tint = [
            0.2 + (accent[0] - 0.2) * t,
            0.3 + (accent[1] - 0.3) * t,
            0.4 + (accent[2] - 0.4) * t,
            0.15 + t * 0.25,
        ];
        let track = GlassSurface::new()
            .material(Material::FrostedGlass)
            .shape(Shape::Capsule)
            .bounds(
                self.bounds[0],
                self.bounds[1],
                self.bounds[2],
                self.bounds[3],
            )
            .blur(20.0)
            .tint(track_tint[0], track_tint[1], track_tint[2], track_tint[3]);

        // Draggable Knob (circle)
        let knob_size = self.bounds[3] * 0.82;
        let pad = (self.bounds[3] - knob_size) * 0.5;
        let start_x = self.bounds[0] + pad;
        let end_x = self.bounds[0] + self.bounds[2] - knob_size - pad;
        let knob_x = start_x + (end_x - start_x) * t;
        let knob_y = self.bounds[1] + pad;

        let knob = GlassSurface::new()
            .material(Material::LiquidGlass)
            .shape(Shape::Circle)
            .bounds(knob_x, knob_y, knob_size, knob_size)
            .refraction(0.75)
            .specular(1.0)
            .tint(1.0, 1.0, 1.0, 0.40);

        vec![track, knob]
    }
}

/// An interactive horizontal slider / scrubber bar.
#[derive(Debug, Clone)]
pub struct GlassSlider {
    pub bounds: [f32; 4],
    pub value: f32, // normalized 0.0..=1.0
    pub is_dragging: bool,
}

impl GlassSlider {
    pub fn new(x: f32, y: f32, w: f32, h: f32, initial_value: f32) -> Self {
        Self {
            bounds: [x, y, w, h],
            value: initial_value.clamp(0.0, 1.0),
            is_dragging: false,
        }
    }

    pub fn contains(&self, px: f32, py: f32) -> bool {
        let [x, y, w, h] = self.bounds;
        if !self.bounds.iter().all(|v| v.is_finite()) || w <= 0.0 || h <= 0.0 {
            return false;
        }
        // The visible thumb is 1.6 * rail height and centered on the rail.
        // Use its overhang in the same units as bounds (including normalized
        // coordinates), not a fixed pixel pad applied to normalized input.
        let pad_x = h * 0.8;
        let pad_y = h * 0.3;
        px >= x - pad_x && px <= x + w + pad_x && py >= y - pad_y && py <= y + h + pad_y
    }

    pub fn on_pointer_down(&mut self, px: f32, py: f32) -> bool {
        if self.contains(px, py) {
            self.is_dragging = true;
            self.update_from_pointer(px);
            true
        } else {
            false
        }
    }

    pub fn on_pointer_move(&mut self, px: f32, _py: f32) {
        if self.is_dragging {
            self.update_from_pointer(px);
        }
    }

    pub fn on_pointer_up(&mut self) {
        self.is_dragging = false;
    }

    fn update_from_pointer(&mut self, px: f32) {
        let norm = (px - self.bounds[0]) / self.bounds[2];
        if norm.is_finite() {
            self.value = norm.clamp(0.0, 1.0);
        }
    }

    pub fn to_surfaces(&self) -> Vec<GlassSurface> {
        let accent = accent_rgb();

        // Rail track
        let rail = GlassSurface::new()
            .material(Material::FrostedGlass)
            .shape(Shape::Capsule)
            .bounds(
                self.bounds[0],
                self.bounds[1],
                self.bounds[2],
                self.bounds[3],
            )
            .blur(16.0)
            .tint(1.0, 1.0, 1.0, 0.12);

        // Active fill
        let fill_w = self.bounds[2] * self.value;
        let fill = GlassSurface::new()
            .material(Material::LiquidGlass)
            .shape(Shape::Capsule)
            .bounds(
                self.bounds[0],
                self.bounds[1],
                fill_w.max(self.bounds[3]),
                self.bounds[3],
            )
            .refraction(0.60)
            .tint(accent[0], accent[1], accent[2], 0.35);

        // Thumb knob
        let knob_r = self.bounds[3] * 1.6;
        let knob_x = self.bounds[0] + fill_w - knob_r * 0.5;
        let knob_y = self.bounds[1] + (self.bounds[3] - knob_r) * 0.5;
        let knob = GlassSurface::new()
            .material(Material::LiquidGlass)
            .shape(Shape::Circle)
            .bounds(knob_x, knob_y, knob_r, knob_r)
            .refraction(0.75)
            .specular(1.0)
            .tint(1.0, 1.0, 1.0, 0.50);

        vec![rail, fill, knob]
    }
}

/// An interactive liquid glass text input field with animated focus, cursor blink, selection highlight, and text editing.
#[derive(Debug, Clone)]
pub struct GlassTextInput {
    pub bounds: [f32; 4],
    pub text: String,
    pub placeholder: String,
    pub is_focused: bool,
    pub is_hovered: bool,
    pub is_selecting: bool,
    pub cursor_pos: usize,
    pub selection_anchor: Option<usize>,
    pub cursor_visible: bool,
    pub cursor_blink_timer: f32,
    pub focus_spring: Spring,
    pub hover_spring: Spring,
    pub shape: Shape,
    pub max_length: Option<usize>,
    /// Assumed glyph advance used for caret hit-testing and placement.
    /// Set this in the same coordinate space as bounds, matching your rendered font.
    pub char_width: f32,
    /// Horizontal inset in the same coordinate units as bounds.
    pub pad_x: f32,
}

impl GlassTextInput {
    pub fn new(x: f32, y: f32, w: f32, h: f32, placeholder: &str) -> Self {
        // Normalized bounds need normalized text metrics. Retain the original
        // pixel defaults for callers using pixel-space input geometry.
        let (char_width, pad_x) = if w > 0.0 && w <= 1.0 && h > 0.0 && h <= 1.0 {
            (h * 0.225, (h * 0.4).min(w * 0.25))
        } else {
            (9.0, 16.0)
        };
        Self {
            bounds: [x, y, w, h],
            text: String::new(),
            placeholder: placeholder.to_string(),
            is_focused: false,
            is_hovered: false,
            is_selecting: false,
            cursor_pos: 0,
            selection_anchor: None,
            cursor_visible: true,
            cursor_blink_timer: 0.0,
            focus_spring: Spring::with_params(0.0, SpringParams::smooth()),
            hover_spring: Spring::with_params(0.0, SpringParams::smooth()),
            shape: Shape::RoundedRectangle { radius: 14.0 },
            max_length: None,
            char_width,
            pad_x,
        }
    }

    pub fn with_shape(mut self, shape: Shape) -> Self {
        self.shape = shape;
        self
    }

    pub fn with_text(mut self, text: &str) -> Self {
        self.text = text.to_string();
        self.cursor_pos = self.text.chars().count();
        self.selection_anchor = None;
        self
    }

    pub fn with_max_length(mut self, max_len: usize) -> Self {
        self.max_length = Some(max_len);
        self
    }

    fn valid_bounds(&self) -> bool {
        self.bounds.iter().all(|v| v.is_finite()) && self.bounds[2] > 0.0 && self.bounds[3] > 0.0
    }

    fn normalized_bounds(&self) -> bool {
        self.valid_bounds() && self.bounds[2] <= 1.0 && self.bounds[3] <= 1.0
    }

    fn content_bounds(&self) -> Option<(f32, f32)> {
        if !self.valid_bounds()
            || !self.char_width.is_finite()
            || self.char_width <= 0.0
            || !self.pad_x.is_finite()
            || self.pad_x < 0.0
        {
            return None;
        }
        let pad = self.pad_x.min(self.bounds[2] * 0.5);
        let left = self.bounds[0] + pad;
        let right = self.bounds[0] + self.bounds[2] - pad;
        (left < right).then_some((left, right))
    }

    pub fn contains(&self, px: f32, py: f32) -> bool {
        self.valid_bounds()
            && px.is_finite()
            && py.is_finite()
            && px >= self.bounds[0]
            && px <= self.bounds[0] + self.bounds[2]
            && py >= self.bounds[1]
            && py <= self.bounds[1] + self.bounds[3]
    }

    fn char_to_byte_index(&self, char_idx: usize) -> usize {
        self.text
            .char_indices()
            .map(|(i, _)| i)
            .nth(char_idx)
            .unwrap_or(self.text.len())
    }

    fn hit_test_char_index(&self, px: f32) -> usize {
        let len = self.text.chars().count();
        let Some((left, _)) = self.content_bounds() else {
            return self.cursor_pos.min(len);
        };
        if !px.is_finite() {
            return self.cursor_pos.min(len);
        }
        let rel_x = (px - left).max(0.0);
        let target_idx = (rel_x / self.char_width).round() as usize;
        target_idx.min(len)
    }

    fn reset_cursor_blink(&mut self) {
        self.cursor_visible = true;
        self.cursor_blink_timer = 0.0;
    }

    /// Returns the ordered `(start, end)` character indices of the current selection, if non-empty.
    pub fn selection_range(&self) -> Option<(usize, usize)> {
        let anchor = self.selection_anchor?;
        if anchor == self.cursor_pos {
            None
        } else {
            Some((anchor.min(self.cursor_pos), anchor.max(self.cursor_pos)))
        }
    }

    /// Returns the currently selected substring, or `""` when nothing is selected.
    pub fn selected_text(&self) -> &str {
        let Some((start, end)) = self.selection_range() else {
            return "";
        };
        let start_b = self.char_to_byte_index(start);
        let end_b = self.char_to_byte_index(end);
        &self.text[start_b..end_b]
    }

    pub fn clear_selection(&mut self) {
        self.selection_anchor = None;
    }

    pub fn select_all(&mut self) {
        let len = self.text.chars().count();
        self.selection_anchor = if len > 0 { Some(0) } else { None };
        self.cursor_pos = len;
        self.reset_cursor_blink();
    }

    pub fn select_range(&mut self, start: usize, end: usize) {
        let len = self.text.chars().count();
        let s = start.min(len);
        let e = end.min(len);
        self.selection_anchor = if s != e { Some(s) } else { None };
        self.cursor_pos = e;
        self.reset_cursor_blink();
    }

    /// Deletes the active selection if one exists, returning `true` if text was removed.
    pub fn delete_selection(&mut self) -> bool {
        let Some((start, end)) = self.selection_range() else {
            self.selection_anchor = None;
            return false;
        };
        let start_b = self.char_to_byte_index(start);
        let end_b = self.char_to_byte_index(end);
        self.text.replace_range(start_b..end_b, "");
        self.cursor_pos = start;
        self.selection_anchor = None;
        self.reset_cursor_blink();
        true
    }

    pub fn set_focused(&mut self, focused: bool) {
        if self.is_focused != focused {
            self.is_focused = focused;
            self.focus_spring
                .set_target(if focused { 1.0 } else { 0.0 });
            if focused {
                self.reset_cursor_blink();
            } else {
                self.is_selecting = false;
                self.selection_anchor = None;
            }
        }
    }

    pub fn on_pointer_move(&mut self, px: f32, py: f32) {
        let inside = self.contains(px, py);
        if inside != self.is_hovered {
            self.is_hovered = inside;
            self.hover_spring.set_target(if inside { 1.0 } else { 0.0 });
        }
        if self.is_selecting && self.is_focused {
            self.cursor_pos = self.hit_test_char_index(px);
            self.reset_cursor_blink();
        }
    }

    pub fn on_pointer_down(&mut self, px: f32, py: f32) -> bool {
        if self.contains(px, py) {
            self.set_focused(true);
            let idx = self.hit_test_char_index(px);
            self.cursor_pos = idx;
            self.selection_anchor = Some(idx);
            self.is_selecting = true;
            self.reset_cursor_blink();
            true
        } else {
            self.set_focused(false);
            false
        }
    }

    pub fn on_pointer_up(&mut self) {
        self.is_selecting = false;
        if self.selection_anchor == Some(self.cursor_pos) {
            self.selection_anchor = None;
        }
    }

    pub fn insert_char(&mut self, c: char) {
        self.delete_selection();
        if self
            .max_length
            .is_some_and(|max| self.text.chars().count() >= max)
        {
            return;
        }
        let byte_pos = self.char_to_byte_index(self.cursor_pos);
        self.text.insert(byte_pos, c);
        self.cursor_pos += 1;
        self.reset_cursor_blink();
    }

    pub fn insert_text(&mut self, s: &str) {
        if s.is_empty() {
            return;
        }
        self.delete_selection();
        for c in s.chars() {
            if self
                .max_length
                .is_some_and(|max| self.text.chars().count() >= max)
            {
                break;
            }
            let byte_pos = self.char_to_byte_index(self.cursor_pos);
            self.text.insert(byte_pos, c);
            self.cursor_pos += 1;
        }
        self.reset_cursor_blink();
    }

    pub fn delete_backward(&mut self) -> bool {
        if self.delete_selection() {
            return true;
        }
        if self.cursor_pos > 0 {
            self.cursor_pos -= 1;
            let byte_pos = self.char_to_byte_index(self.cursor_pos);
            self.text.remove(byte_pos);
            self.reset_cursor_blink();
            true
        } else {
            false
        }
    }

    pub fn delete_forward(&mut self) -> bool {
        if self.delete_selection() {
            return true;
        }
        if self.cursor_pos < self.text.chars().count() {
            let byte_pos = self.char_to_byte_index(self.cursor_pos);
            self.text.remove(byte_pos);
            self.reset_cursor_blink();
            true
        } else {
            false
        }
    }

    pub fn move_cursor_left(&mut self) {
        if let Some((start, _)) = self.selection_range() {
            self.cursor_pos = start;
            self.selection_anchor = None;
            self.reset_cursor_blink();
            return;
        }
        self.selection_anchor = None;
        if self.cursor_pos > 0 {
            self.cursor_pos -= 1;
            self.reset_cursor_blink();
        }
    }

    pub fn move_cursor_right(&mut self) {
        if let Some((_, end)) = self.selection_range() {
            self.cursor_pos = end;
            self.selection_anchor = None;
            self.reset_cursor_blink();
            return;
        }
        self.selection_anchor = None;
        if self.cursor_pos < self.text.chars().count() {
            self.cursor_pos += 1;
            self.reset_cursor_blink();
        }
    }

    pub fn move_cursor_start(&mut self) {
        self.selection_anchor = None;
        self.cursor_pos = 0;
        self.reset_cursor_blink();
    }

    pub fn move_cursor_end(&mut self) {
        self.selection_anchor = None;
        self.cursor_pos = self.text.chars().count();
        self.reset_cursor_blink();
    }

    pub fn select_left(&mut self) {
        if self.selection_anchor.is_none() {
            self.selection_anchor = Some(self.cursor_pos);
        }
        if self.cursor_pos > 0 {
            self.cursor_pos -= 1;
        }
        self.reset_cursor_blink();
    }

    pub fn select_right(&mut self) {
        if self.selection_anchor.is_none() {
            self.selection_anchor = Some(self.cursor_pos);
        }
        if self.cursor_pos < self.text.chars().count() {
            self.cursor_pos += 1;
        }
        self.reset_cursor_blink();
    }

    pub fn select_start(&mut self) {
        if self.selection_anchor.is_none() {
            self.selection_anchor = Some(self.cursor_pos);
        }
        self.cursor_pos = 0;
        self.reset_cursor_blink();
    }

    pub fn select_end(&mut self) {
        if self.selection_anchor.is_none() {
            self.selection_anchor = Some(self.cursor_pos);
        }
        self.cursor_pos = self.text.chars().count();
        self.reset_cursor_blink();
    }

    pub fn update(&mut self, dt: f32) {
        self.focus_spring.update(dt);
        self.hover_spring.update(dt);

        if self.is_focused {
            self.cursor_blink_timer += dt;
            if self.cursor_blink_timer >= 0.53 {
                self.cursor_visible = !self.cursor_visible;
                self.cursor_blink_timer = 0.0;
            }
        } else {
            self.cursor_visible = false;
        }
    }

    pub fn to_surfaces(&self) -> Vec<GlassSurface> {
        if !self.valid_bounds() {
            return Vec::new();
        }
        let f = self.focus_spring.value.clamp(0.0, 1.0);
        let h = self.hover_spring.value.clamp(0.0, 1.0);

        // 1. Base input container: elevated blur and accent rim illumination on focus
        let base_tint = [
            0.08 + f * 0.15,
            0.12 + f * 0.25,
            0.18 + f * 0.40,
            0.06 + h * 0.04 + f * 0.10,
        ];

        let base = GlassSurface::new()
            .material(if f > 0.5 {
                Material::LiquidGlass
            } else {
                Material::FrostedGlass
            })
            .shape(self.shape)
            .bounds(
                self.bounds[0],
                self.bounds[1],
                self.bounds[2],
                self.bounds[3],
            )
            .blur(16.0 + f * 12.0)
            .refraction(0.40 + f * 0.25)
            .fresnel(0.50 + f * 0.30)
            .bevel(6.0 + f * 2.0)
            .specular(0.70 + f * 0.25)
            .tint(base_tint[0], base_tint[1], base_tint[2], base_tint[3]);

        let mut surfaces = vec![base];

        // 2. Focused accent meniscus rim / glow if active
        if f > 0.01 {
            let accent = accent_rgb();
            let rim_pad = if self.normalized_bounds() {
                self.bounds[3] * 0.025
            } else {
                1.0
            };
            let rim = GlassSurface::new()
                .material(Material::LiquidGlass)
                .shape(self.shape)
                .bounds(
                    self.bounds[0] - rim_pad,
                    self.bounds[1] - rim_pad,
                    self.bounds[2] + rim_pad * 2.0,
                    self.bounds[3] + rim_pad * 2.0,
                )
                .blur(8.0)
                .refraction(0.70)
                .specular(0.95)
                .tint(accent[0], accent[1], accent[2], f * 0.35);
            surfaces.push(rim);
        }

        // 3. Selection highlight clipped to the available text field.
        if self.is_focused
            && let Some((sel_start, sel_end)) = self.selection_range()
            && let Some((content_left, content_right)) = self.content_bounds()
        {
            let accent = accent_rgb();
            let sel_x = (content_left + sel_start as f32 * self.char_width).min(content_right);
            let sel_end_x = (content_left + sel_end as f32 * self.char_width).min(content_right);
            let sel_w = sel_end_x - sel_x;
            if sel_w > 0.0 {
                let sel_h = self.bounds[3] * 0.62;
                let sel_y = self.bounds[1] + (self.bounds[3] - sel_h) * 0.5;
                let highlight = GlassSurface::new()
                    .material(Material::Acrylic)
                    .shape(Shape::RoundedRectangle { radius: 4.0 })
                    .bounds(sel_x, sel_y, sel_w, sel_h)
                    .blur(4.0)
                    .refraction(0.20)
                    .specular(0.30)
                    .tint(accent[0], accent[1], accent[2], 0.28);
                surfaces.push(highlight);
            }
        }

        // 4. Blinking cursor in the same coordinate space as the field.
        if self.is_focused
            && self.cursor_visible
            && let Some((content_left, content_right)) = self.content_bounds()
        {
            let accent = accent_rgb();
            let nominal_width = if self.normalized_bounds() {
                self.bounds[3] * 0.05
            } else {
                2.0
            };
            let cursor_w = nominal_width.min(content_right - content_left);
            let cursor_x = (content_left + self.cursor_pos as f32 * self.char_width)
                .min(content_right - cursor_w);
            let cursor_h = self.bounds[3] * 0.55;
            let cursor_y = self.bounds[1] + (self.bounds[3] - cursor_h) * 0.5;

            let cursor = GlassSurface::new()
                .material(Material::LiquidGlass)
                .shape(Shape::Capsule)
                .bounds(cursor_x, cursor_y, cursor_w, cursor_h)
                .refraction(0.80)
                .specular(1.0)
                .tint(accent[0], accent[1], accent[2], 0.90);
            surfaces.push(cursor);
        }

        surfaces
    }
}

/// A floating glass tooltip overlay primitive with spring-animated transitions and high blur.
#[derive(Debug, Clone)]
pub struct GlassTooltip {
    pub target_pos: [f32; 2],
    pub text: String,
    pub width: f32,
    pub height: f32,
    pub offset: [f32; 2],
    pub is_visible: bool,
    pub transition_spring: Spring,
    pub blur_radius: f32,
}

impl GlassTooltip {
    pub fn new(x: f32, y: f32, text: &str) -> Self {
        let char_count = text.chars().count();
        let est_w = (char_count as f32 * 8.5 + 24.0).clamp(60.0, 320.0);
        let est_h = 32.0;

        Self {
            target_pos: [x, y],
            text: text.to_string(),
            width: est_w,
            height: est_h,
            offset: [0.0, -42.0],
            is_visible: false,
            transition_spring: Spring::with_params(0.0, SpringParams::smooth()),
            blur_radius: 36.0,
        }
    }

    pub fn with_size(mut self, width: f32, height: f32) -> Self {
        self.width = width;
        self.height = height;
        self
    }

    pub fn with_offset(mut self, dx: f32, dy: f32) -> Self {
        self.offset = [dx, dy];
        self
    }

    pub fn with_blur(mut self, blur: f32) -> Self {
        self.blur_radius = blur;
        self
    }

    pub fn show(&mut self) {
        self.is_visible = true;
        self.transition_spring.set_target(1.0);
    }

    pub fn hide(&mut self) {
        self.is_visible = false;
        self.transition_spring.set_target(0.0);
    }

    pub fn set_target(&mut self, x: f32, y: f32) {
        self.target_pos = [x, y];
    }

    pub fn update(&mut self, dt: f32) {
        self.transition_spring.update(dt);
    }

    pub fn to_surface(&self) -> Option<GlassSurface> {
        let t = self.transition_spring.value.clamp(0.0, 1.0);
        if t <= 0.005 && !self.is_visible {
            return None;
        }

        let scale = 0.85 + t * 0.15;
        let w = self.width * scale;
        let h = self.height * scale;
        let x = self.target_pos[0] + self.offset[0] - w * 0.5;
        let y = self.target_pos[1] + self.offset[1] - (1.0 - t) * 6.0;

        Some(
            GlassSurface::new()
                .material(Material::LiquidGlass)
                .shape(Shape::Capsule)
                .bounds(x, y, w, h)
                .blur(self.blur_radius)
                .refraction(0.70)
                .fresnel(0.65)
                .bevel(6.0)
                .specular(0.90)
                .tint(0.12, 0.15, 0.22, 0.50 * t),
        )
    }
}

/// A menu item entry for `GlassContextMenu`.
#[derive(Debug, Clone)]
pub struct GlassMenuItem {
    pub id: String,
    pub label: String,
    pub enabled: bool,
    pub icon: Option<String>,
}

impl GlassMenuItem {
    pub fn new(id: &str, label: &str) -> Self {
        Self {
            id: id.to_string(),
            label: label.to_string(),
            enabled: true,
            icon: None,
        }
    }

    pub fn disabled(mut self) -> Self {
        self.enabled = false;
        self
    }

    pub fn with_icon(mut self, icon: &str) -> Self {
        self.icon = Some(icon.to_string());
        self
    }
}

/// A floating glass popover context menu primitive with high blur and spring-animated items.
#[derive(Debug, Clone)]
pub struct GlassContextMenu {
    pub position: [f32; 2],
    pub width: f32,
    pub item_height: f32,
    pub items: Vec<GlassMenuItem>,
    pub hovered_index: Option<usize>,
    pub is_open: bool,
    pub open_spring: Spring,
    pub hover_spring: Spring,
    pub blur_radius: f32,
}

impl GlassContextMenu {
    pub fn new(x: f32, y: f32, width: f32) -> Self {
        Self {
            position: [x, y],
            width,
            item_height: 36.0,
            items: Vec::new(),
            hovered_index: None,
            is_open: false,
            open_spring: Spring::with_params(0.0, SpringParams::smooth()),
            hover_spring: Spring::with_params(0.0, SpringParams::snappy()),
            blur_radius: 40.0,
        }
    }

    pub fn add_item(&mut self, item: GlassMenuItem) -> &mut Self {
        self.items.push(item);
        self
    }

    pub fn with_item(mut self, item: GlassMenuItem) -> Self {
        self.items.push(item);
        self
    }

    pub fn open(&mut self, x: f32, y: f32) {
        self.position = [x, y];
        self.is_open = true;
        self.hovered_index = None;
        self.open_spring.set_target(1.0);
    }

    pub fn close(&mut self) {
        self.is_open = false;
        self.hovered_index = None;
        self.open_spring.set_target(0.0);
    }

    pub fn total_height(&self) -> f32 {
        let pad = 12.0;
        self.items.len() as f32 * self.item_height + pad
    }

    /// Current open/close animation scale (0.90 → 1.00).
    fn anim_scale(&self) -> f32 {
        0.90 + self.open_spring.value.clamp(0.0, 1.0) * 0.10
    }

    /// Rendered panel rect `(x, y, w, h)`. The panel scales around its
    /// top-center, matching dropdown/menu convention.
    fn panel_rect(&self) -> (f32, f32, f32, f32) {
        let scale = self.anim_scale();
        let [x0, y0] = self.position;
        let w = self.width * scale;
        let h = self.total_height() * scale;
        (x0 + (self.width - w) * 0.5, y0, w, h)
    }

    /// Map a pointer Y into unscaled item-index space, accounting for the
    /// panel's open/close scale animation.
    fn item_index_at(&self, px: f32, py: f32) -> Option<usize> {
        let (px0, y0, w, _h) = self.panel_rect();
        if px < px0 || px > px0 + w {
            return None;
        }
        let scale = self.anim_scale();
        let rel_y = (py - y0) / scale - 6.0;
        if rel_y < 0.0 {
            return None;
        }
        let idx = (rel_y / self.item_height) as usize;
        (idx < self.items.len()).then_some(idx)
    }

    pub fn contains(&self, px: f32, py: f32) -> bool {
        if !self.is_open && self.open_spring.value < 0.05 {
            return false;
        }
        let (x, y, w, h) = self.panel_rect();
        px >= x && px <= x + w && py >= y && py <= y + h
    }

    pub fn on_pointer_move(&mut self, px: f32, py: f32) {
        if !self.is_open {
            return;
        }
        match self.item_index_at(px, py) {
            Some(idx) if self.items[idx].enabled => {
                if self.hovered_index != Some(idx) {
                    self.hovered_index = Some(idx);
                    self.hover_spring.set_target(idx as f32);
                }
            }
            _ => self.hovered_index = None,
        }
    }

    pub fn on_pointer_down(&mut self, px: f32, py: f32) -> Option<String> {
        if !self.is_open {
            return None;
        }
        if !self.contains(px, py) {
            self.close();
            return None;
        }

        if let Some(idx) = self.item_index_at(px, py)
            && self.items[idx].enabled
        {
            let id = self.items[idx].id.clone();
            self.close();
            return Some(id);
        }
        None
    }

    pub fn update(&mut self, dt: f32) {
        self.open_spring.update(dt);
        self.hover_spring.update(dt);
    }

    pub fn to_surfaces(&self) -> Vec<GlassSurface> {
        let t = self.open_spring.value.clamp(0.0, 1.0);
        if t <= 0.005 && !self.is_open {
            return Vec::new();
        }

        let scale = self.anim_scale();
        let (px0, y0, w, h) = self.panel_rect();

        let panel = GlassSurface::new()
            .material(Material::LiquidGlass)
            .shape(Shape::RoundedRectangle { radius: 16.0 })
            .bounds(px0, y0, w, h)
            .blur(self.blur_radius)
            .refraction(0.65)
            .fresnel(0.70)
            .bevel(7.0)
            .specular(0.92)
            .tint(0.10, 0.12, 0.18, 0.55 * t);

        let mut surfaces = vec![panel];

        if self.hovered_index.is_some() {
            // hover_spring glides between item indices, giving a sliding highlight.
            let max_idx = self.items.len().saturating_sub(1) as f32;
            let hover_pos = self.hover_spring.value.clamp(0.0, max_idx);
            let item_pad_x = 6.0 * scale;
            let item_y = y0 + (6.0 + hover_pos * self.item_height) * scale;
            let item_h = (self.item_height - 2.0) * scale;
            let accent = accent_rgb();
            let highlight = GlassSurface::new()
                .material(Material::Acrylic)
                .shape(Shape::RoundedRectangle { radius: 8.0 })
                .bounds(px0 + item_pad_x, item_y, w - item_pad_x * 2.0, item_h)
                .blur(16.0)
                .refraction(0.50)
                .specular(0.95)
                .tint(accent[0], accent[1], accent[2], 0.25 * t);
            surfaces.push(highlight);
        }

        surfaces
    }
}

/// A high-level Widget Container holding cards, buttons, sliders, toggles, text inputs, tooltips, and context menus.
#[derive(Debug, Default)]
pub struct GlassWidget {
    pub cards: Vec<GlassCard>,
    pub buttons: Vec<GlassButton>,
    pub toggles: Vec<GlassToggle>,
    pub sliders: Vec<GlassSlider>,
    pub inputs: Vec<GlassTextInput>,
    pub tooltips: Vec<GlassTooltip>,
    pub context_menus: Vec<GlassContextMenu>,
    /// Index into `inputs` of the field holding keyboard focus, if any.
    pub focused_input: Option<usize>,
}

impl GlassWidget {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn add_card(&mut self, card: GlassCard) {
        self.cards.push(card);
    }

    pub fn add_button(&mut self, button: GlassButton) {
        self.buttons.push(button);
    }

    pub fn add_toggle(&mut self, toggle: GlassToggle) {
        self.toggles.push(toggle);
    }

    pub fn add_slider(&mut self, slider: GlassSlider) {
        self.sliders.push(slider);
    }

    pub fn add_input(&mut self, input: GlassTextInput) {
        self.inputs.push(input);
    }

    pub fn add_tooltip(&mut self, tooltip: GlassTooltip) {
        self.tooltips.push(tooltip);
    }

    pub fn add_context_menu(&mut self, menu: GlassContextMenu) {
        self.context_menus.push(menu);
    }

    pub fn on_pointer_move(&mut self, px: f32, py: f32) {
        for btn in &mut self.buttons {
            btn.on_pointer_move(px, py);
        }
        for sl in &mut self.sliders {
            sl.on_pointer_move(px, py);
        }
        for input in &mut self.inputs {
            input.on_pointer_move(px, py);
        }
        for menu in &mut self.context_menus {
            menu.on_pointer_move(px, py);
        }
    }

    pub fn on_pointer_down(&mut self, px: f32, py: f32) -> bool {
        self.on_pointer_down_ex(px, py).0
    }

    /// Dispatch a pointer press.
    ///
    /// Returns `(handled, menu_action)` where `menu_action` is the id of the
    /// context-menu item activated by this press, if any. A press is consumed
    /// by an open (or still-animating) context menu — whether it lands inside
    /// or outside — so it never falls through to widgets beneath the menu.
    pub fn on_pointer_down_ex(&mut self, px: f32, py: f32) -> (bool, Option<String>) {
        let mut menu_action = None;
        let menu_was_active = self
            .context_menus
            .iter()
            .any(|m| m.is_open || m.open_spring.value > 0.05);
        for menu in &mut self.context_menus {
            if let Some(id) = menu.on_pointer_down(px, py) {
                menu_action = Some(id);
            }
        }
        if menu_was_active {
            // Dismissal click outside the menu also counts as an outside click
            // for text inputs, matching platform focus conventions.
            self.set_focused_input(None);
            return (true, menu_action);
        }

        let mut handled = false;
        for btn in &mut self.buttons {
            if btn.on_pointer_down(px, py) {
                handled = true;
            }
        }
        for tg in &mut self.toggles {
            if tg.on_pointer_down(px, py) {
                handled = true;
            }
        }
        for sl in &mut self.sliders {
            if sl.on_pointer_down(px, py) {
                handled = true;
            }
        }
        let focused = self.inputs.iter().rposition(|input| input.contains(px, py));
        self.set_focused_input(focused);
        if let Some(index) = focused {
            handled |= self.inputs[index].on_pointer_down(px, py);
        }
        (handled, menu_action)
    }

    /// Move keyboard focus to `inputs[index]`, clearing all other inputs.
    /// Pass `None` to unfocus everything.
    pub fn set_focused_input(&mut self, index: Option<usize>) {
        let index = index.filter(|&i| i < self.inputs.len());
        for (i, input) in self.inputs.iter_mut().enumerate() {
            input.set_focused(Some(i) == index);
        }
        self.focused_input = index;
    }

    /// Insert text (typing, paste, IME commit) into the focused input.
    /// Returns `true` if an input was focused.
    pub fn input_text(&mut self, text: &str) -> bool {
        if let Some(input) = self.focused_input.and_then(|i| self.inputs.get_mut(i)) {
            input.insert_text(text);
            true
        } else {
            self.focused_input = None;
            false
        }
    }

    /// Route a named editing key to the focused input.
    /// Supported: `"backspace"`, `"delete"`, `"left"`, `"right"`, `"home"`, `"end"`.
    /// Returns `true` if an input was focused and the key was recognized.
    pub fn input_key(&mut self, key: &str) -> bool {
        let Some(i) = self.focused_input else {
            return false;
        };
        let Some(input) = self.inputs.get_mut(i) else {
            self.focused_input = None;
            return false;
        };
        match key {
            "backspace" => input.delete_backward(),
            "delete" => input.delete_forward(),
            "left" => {
                input.move_cursor_left();
                true
            }
            "right" => {
                input.move_cursor_right();
                true
            }
            "home" => {
                input.move_cursor_start();
                true
            }
            "end" => {
                input.move_cursor_end();
                true
            }
            _ => false,
        }
    }

    pub fn on_pointer_up(&mut self, px: f32, py: f32) -> Option<usize> {
        let mut clicked_button = None;
        for (i, btn) in self.buttons.iter_mut().enumerate() {
            if btn.on_pointer_up(px, py) {
                clicked_button = Some(i);
            }
        }
        for sl in &mut self.sliders {
            sl.on_pointer_up();
        }
        for input in &mut self.inputs {
            input.on_pointer_up();
        }
        clicked_button
    }

    pub fn update(&mut self, dt: f32) {
        for btn in &mut self.buttons {
            btn.update(dt);
        }
        for tg in &mut self.toggles {
            tg.update(dt);
        }
        for input in &mut self.inputs {
            input.update(dt);
        }
        for tooltip in &mut self.tooltips {
            tooltip.update(dt);
        }
        for menu in &mut self.context_menus {
            menu.update(dt);
        }
    }

    pub fn collect_surfaces(&self) -> Vec<GlassSurface> {
        let mut surfaces = Vec::new();
        self.collect_surfaces_into(&mut surfaces);
        surfaces
    }

    /// Append all widget surfaces to `out`. Callers rendering every frame can
    /// reuse one buffer instead of paying for a fresh `Vec` per widget.
    pub fn collect_surfaces_into(&self, out: &mut Vec<GlassSurface>) {
        for card in &self.cards {
            out.push(card.to_surface());
        }
        for tg in &self.toggles {
            out.extend(tg.to_surfaces());
        }
        for sl in &self.sliders {
            out.extend(sl.to_surfaces());
        }
        for btn in &self.buttons {
            out.push(btn.to_surface());
        }
        for input in &self.inputs {
            out.extend(input.to_surfaces());
        }
        for menu in &self.context_menus {
            out.extend(menu.to_surfaces());
        }
        for tooltip in &self.tooltips {
            if let Some(s) = tooltip.to_surface() {
                out.push(s);
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn test_glass_card_builder() {
        let card = GlassCard::island(0.1, 0.1, 0.8, 0.8)
            .blur(32.0)
            .refraction(0.85);
        let s = card.to_surface();
        assert_eq!(s.bounds, [0.1, 0.1, 0.8, 0.8]);
        assert_eq!(s.bevel, 8.0);
    }

    #[test]
    fn test_glass_button_interaction() {
        let mut btn = GlassButton::new(10.0, 10.0, 100.0, 40.0, "Play");
        assert!(!btn.is_hovered);

        btn.on_pointer_move(50.0, 20.0);
        assert!(btn.is_hovered);

        let pressed = btn.on_pointer_down(50.0, 20.0);
        assert!(pressed);
        assert!(btn.is_pressed);

        let clicked = btn.on_pointer_up(50.0, 20.0);
        assert!(clicked);
        assert!(!btn.is_pressed);
    }

    #[test]
    fn test_glass_toggle() {
        let mut tg = GlassToggle::new(10.0, 10.0, 60.0, 30.0, false);
        assert!(!tg.is_on);

        let state = tg.toggle();
        assert!(state);
        assert!(tg.is_on);

        let surfaces = tg.to_surfaces();
        assert_eq!(surfaces.len(), 2); // Track + knob
    }

    #[test]
    fn normalized_demo_button_does_not_capture_slider() {
        let mut widget = GlassWidget::new();
        widget.add_button(GlassButton::new(0.14, 0.22, 0.20, 0.10, "Play"));
        widget.add_slider(GlassSlider::new(0.14, 0.62, 0.68, 0.04, 0.45));

        widget.on_pointer_move(0.24, 0.27);
        assert!(widget.on_pointer_down(0.24, 0.27));
        assert!(!widget.sliders[0].is_dragging);
        widget.on_pointer_move(0.30, 0.27);
        assert_eq!(widget.on_pointer_up(0.30, 0.27), Some(0));
        assert_eq!(widget.sliders[0].value, 0.45);
    }

    #[test]
    fn normalized_slider_still_drags_and_clamps() {
        let mut slider = GlassSlider::new(0.14, 0.62, 0.68, 0.04, 0.45);
        // The thumb extends slightly beyond the rail.
        assert!(slider.on_pointer_down(0.48, 0.61));
        assert!(slider.is_dragging);
        assert!((slider.value - 0.5).abs() < 0.001);
        slider.on_pointer_move(1.0, 0.0);
        assert_eq!(slider.value, 1.0);
        slider.on_pointer_move(0.0, 1.0);
        assert_eq!(slider.value, 0.0);
        slider.on_pointer_up();
        slider.on_pointer_move(0.48, 0.64);
        assert_eq!(slider.value, 0.0);
    }

    #[test]
    fn normalized_slider_blank_space_is_not_handled() {
        let mut widget = GlassWidget::new();
        widget.add_slider(GlassSlider::new(0.14, 0.62, 0.68, 0.04, 0.45));
        assert!(!widget.on_pointer_down(0.95, 0.95));
        assert!(!widget.sliders[0].is_dragging);
        assert_eq!(widget.sliders[0].value, 0.45);
    }

    #[test]
    fn pixel_slider_thumb_remains_clickable() {
        let mut slider = GlassSlider::new(100.0, 100.0, 200.0, 20.0, 0.25);
        assert!(slider.on_pointer_down(150.0, 95.0));
        assert!((slider.value - 0.25).abs() < 0.001);
        slider.on_pointer_up();
        assert!(!slider.on_pointer_down(150.0, 70.0));
    }

    #[test]
    fn collapsed_slider_cannot_start_invalid_drag() {
        let mut slider = GlassSlider::new(0.5, 0.5, 0.0, 0.04, 0.25);
        assert!(!slider.on_pointer_down(0.5, 0.5));
        assert!(!slider.is_dragging);
        assert_eq!(slider.value, 0.25);
    }

    #[test]
    fn invalid_pointer_during_drag_preserves_value() {
        let mut slider = GlassSlider::new(0.0, 0.0, 1.0, 0.04, 0.25);
        assert!(slider.on_pointer_down(0.25, 0.02));
        slider.on_pointer_move(f32::NAN, 0.02);
        assert_eq!(slider.value, 0.25);
    }

    #[test]
    fn test_glass_slider() {
        let mut sl = GlassSlider::new(0.0, 0.0, 100.0, 10.0, 0.25);
        assert!((sl.value - 0.25).abs() < 0.01);

        sl.on_pointer_down(75.0, 5.0);
        assert!((sl.value - 0.75).abs() < 0.01);

        let surfaces = sl.to_surfaces();
        assert_eq!(surfaces.len(), 3); // Rail + fill + knob
    }

    #[test]
    fn test_glass_text_input_builder_and_interaction() {
        let mut input = GlassTextInput::new(10.0, 10.0, 200.0, 40.0, "Search...")
            .with_shape(Shape::Capsule)
            .with_max_length(30);

        assert_eq!(input.placeholder, "Search...");
        assert_eq!(input.text, "");
        assert_eq!(input.cursor_pos, 0);
        assert!(!input.is_focused);

        input.on_pointer_move(50.0, 20.0);
        assert!(input.is_hovered);

        let focused = input.on_pointer_down(50.0, 20.0);
        assert!(focused);
        assert!(input.is_focused);

        input.insert_text("Liquid Glass");
        assert_eq!(input.text, "Liquid Glass");
        assert_eq!(input.cursor_pos, 12);

        input.move_cursor_left();
        input.move_cursor_left();
        assert_eq!(input.cursor_pos, 10);

        input.delete_backward();
        assert_eq!(input.text, "Liquid Glss");

        input.delete_forward();
        assert_eq!(input.text, "Liquid Gls");

        input.move_cursor_start();
        assert_eq!(input.cursor_pos, 0);

        input.move_cursor_end();
        assert_eq!(input.cursor_pos, 10);

        // Test cursor blinking on update
        input.update(0.6);
        assert!(!input.cursor_visible); // toggled off after >0.53s
        input.update(0.6);
        assert!(input.cursor_visible); // toggled back on

        // Focus loss on click outside
        let outside = input.on_pointer_down(500.0, 500.0);
        assert!(!outside);
        assert!(!input.is_focused);
    }

    #[test]
    fn test_glass_text_input_selection_and_highlight() {
        let mut input =
            GlassTextInput::new(10.0, 10.0, 240.0, 40.0, "Type...").with_text("Liquid Glass");

        // Click at char 0, drag to char 6 ("Liquid")
        let start_x = input.bounds[0] + input.pad_x;
        let end_x = start_x + 6.0 * input.char_width;
        assert!(input.on_pointer_down(start_x, 25.0));
        input.on_pointer_move(end_x, 25.0);
        input.on_pointer_up();

        assert_eq!(input.selection_range(), Some((0, 6)));
        assert_eq!(input.selected_text(), "Liquid");

        // Step focus spring so rim is active; surfaces should include base + rim + selection + cursor = 4
        for _ in 0..10 {
            input.update(0.016);
        }
        input.cursor_visible = true;
        let surfaces = input.to_surfaces();
        assert_eq!(surfaces.len(), 4);

        // Replacing selection via insert_text
        input.insert_text("Solid");
        assert_eq!(input.text, "Solid Glass");
        assert_eq!(input.selection_range(), None);
        assert_eq!(input.cursor_pos, 5);

        // Select all and delete backward
        input.select_all();
        assert_eq!(input.selected_text(), "Solid Glass");
        assert!(input.delete_backward());
        assert_eq!(input.text, "");
        assert_eq!(input.cursor_pos, 0);

        // Keyboard shift-selection helpers
        input.insert_text("Hello");
        input.move_cursor_start();
        input.select_right();
        input.select_right();
        assert_eq!(input.selected_text(), "He");
        input.select_end();
        assert_eq!(input.selected_text(), "Hello");
    }

    #[test]
    fn normalized_text_input_caret_and_selection_stay_in_field() {
        let mut input = GlassTextInput::new(0.1, 0.2, 0.7, 0.08, "Search");
        input.insert_text("Liquid");
        let left = input.bounds[0] + input.pad_x;
        let y = 0.24;
        let start = left + 2.0 * input.char_width;
        let end = left + 4.0 * input.char_width;

        assert!(input.on_pointer_down(start, y));
        assert_eq!(input.cursor_pos, 2);
        input.on_pointer_move(end, y);
        input.on_pointer_up();
        assert_eq!(input.selected_text(), "qu");
        for _ in 0..10 {
            input.update(0.016);
        }
        input.cursor_visible = true;
        let surfaces = input.to_surfaces();
        assert_eq!(surfaces.len(), 4);
        let rim = &surfaces[1];
        assert!(rim.bounds[0] >= 0.0 && rim.bounds[1] >= 0.0);
        assert!(rim.bounds[2] < 1.0 && rim.bounds[3] < 1.0);

        let right = input.bounds[0] + input.bounds[2];
        for surface in &surfaces[2..] {
            let [x, y, w, h] = surface.bounds;
            assert!(x >= input.bounds[0] && y >= input.bounds[1]);
            assert!(w > 0.0 && h > 0.0 && x + w <= right + 0.00001);
            assert!(y + h <= input.bounds[1] + input.bounds[3] + 0.00001);
        }
    }

    #[test]
    fn widget_pointer_release_stops_text_selection_before_typing() {
        let mut widget = GlassWidget::new();
        let input = GlassTextInput::new(0.1, 0.2, 0.7, 0.08, "Search");
        widget.add_input(input.with_text("Liquid"));
        let left = widget.inputs[0].bounds[0] + widget.inputs[0].pad_x;
        let advance = widget.inputs[0].char_width;
        let y = 0.24;

        assert!(widget.on_pointer_down(left + 2.0 * advance, y));
        widget.on_pointer_move(left + 4.0 * advance, y);
        assert_eq!(widget.on_pointer_up(left + 4.0 * advance, y), None);
        assert!(!widget.inputs[0].is_selecting);

        widget.on_pointer_move(left + 6.0 * advance, y);
        assert_eq!(widget.inputs[0].selected_text(), "qu");
        assert!(widget.input_text("X"));
        assert_eq!(widget.inputs[0].text, "LiXid");
    }

    #[test]
    fn widget_click_release_preserves_caret_when_pointer_moves() {
        let mut widget = GlassWidget::new();
        let input = GlassTextInput::new(10.0, 10.0, 200.0, 40.0, "Search");
        widget.add_input(input.with_text("Liquid"));
        let input = &widget.inputs[0];
        assert_eq!(input.char_width, 9.0);
        assert_eq!(input.pad_x, 16.0);
        let x = input.bounds[0] + input.pad_x + 2.0 * input.char_width;
        assert!(widget.on_pointer_down(x, 25.0));
        assert_eq!(widget.on_pointer_up(x, 25.0), None);
        widget.on_pointer_move(90.0, 25.0);
        assert_eq!(widget.inputs[0].cursor_pos, 2);
        assert_eq!(widget.inputs[0].selection_range(), None);
        assert!(widget.input_text("X"));
        assert_eq!(widget.inputs[0].text, "LiXquid");
    }

    #[test]
    fn normalized_long_text_caret_and_highlight_are_clipped() {
        let mut input = GlassTextInput::new(0.2, 0.2, 0.12, 0.08, "Search");
        input.insert_text("synthetic long input that extends outside the visible field");
        input.set_focused(true);
        input.select_all();
        for _ in 0..10 {
            input.update(0.016);
        }
        input.cursor_visible = true;
        let surfaces = input.to_surfaces();
        assert_eq!(surfaces.len(), 4);
        let max_x = input.bounds[0] + input.bounds[2];
        for surface in &surfaces[2..] {
            assert!(surface.bounds[2] > 0.0);
            assert!(surface.bounds[0] + surface.bounds[2] <= max_x + 0.00001);
        }
    }

    #[test]
    fn stale_or_invalid_widget_focus_does_not_panic() {
        let mut widget = GlassWidget::new();
        widget.add_input(GlassTextInput::new(0.0, 0.0, 1.0, 0.1, "Search"));
        widget.set_focused_input(Some(99));
        assert_eq!(widget.focused_input, None);
        assert!(!widget.input_text("ignore"));
        widget.set_focused_input(Some(0));
        widget.inputs.clear();
        assert!(!widget.input_text("ignore"));
        assert_eq!(widget.focused_input, None);
        widget.focused_input = Some(99);
        assert!(!widget.input_key("left"));
        assert_eq!(widget.focused_input, None);
    }

    #[test]
    fn overlapping_text_inputs_only_leave_topmost_focused() {
        let mut widget = GlassWidget::new();
        let first = GlassTextInput::new(0.1, 0.2, 0.7, 0.08, "First");
        widget.add_input(first.with_text("Underneath"));
        widget.add_input(GlassTextInput::new(0.1, 0.2, 0.7, 0.08, "Second"));
        assert!(widget.on_pointer_down(0.2, 0.24));
        assert_eq!(widget.on_pointer_up(0.2, 0.24), None);
        assert!(!widget.inputs[0].is_focused);
        assert_eq!(widget.inputs[0].cursor_pos, "Underneath".len());
        assert!(widget.inputs[1].is_focused);
        assert_eq!(widget.focused_input, Some(1));
    }

    #[test]
    fn test_glass_tooltip_lifecycle() {
        let mut tooltip = GlassTooltip::new(100.0, 100.0, "Sample Tooltip")
            .with_size(120.0, 32.0)
            .with_offset(0.0, -20.0)
            .with_blur(32.0);

        assert!(!tooltip.is_visible);
        assert!(tooltip.to_surface().is_none());

        tooltip.show();
        assert!(tooltip.is_visible);

        // Step spring physics
        for _ in 0..10 {
            tooltip.update(0.05);
        }

        let surface = tooltip.to_surface();
        assert!(surface.is_some());
        let surf = surface.unwrap();
        assert_eq!(surf.custom_params.as_ref().unwrap().blur_radius, 32.0);

        tooltip.hide();
        assert!(!tooltip.is_visible);
        for _ in 0..20 {
            tooltip.update(0.05);
        }
        assert!(tooltip.to_surface().is_none());
    }

    #[test]
    fn test_glass_context_menu_interaction() {
        let mut menu = GlassContextMenu::new(100.0, 100.0, 160.0)
            .with_item(GlassMenuItem::new("copy", "Copy"))
            .with_item(GlassMenuItem::new("paste", "Paste"))
            .with_item(GlassMenuItem::new("delete", "Delete").disabled());

        assert!(!menu.is_open);
        assert_eq!(menu.to_surfaces().len(), 0);

        menu.open(100.0, 100.0);
        assert!(menu.is_open);

        for _ in 0..10 {
            menu.update(0.05);
        }

        // Surfaces include panel
        assert_eq!(menu.to_surfaces().len(), 1);

        // Hover over second item ("paste", y = 100 + 6 + 36 = 142)
        menu.on_pointer_move(120.0, 145.0);
        assert_eq!(menu.hovered_index, Some(1));
        assert_eq!(menu.to_surfaces().len(), 2); // panel + highlight

        // Hover over disabled item ("delete", idx 2) -> should not hover
        menu.on_pointer_move(120.0, 180.0);
        assert_eq!(menu.hovered_index, None);

        // Click outside dismisses menu
        let outside = menu.on_pointer_down(500.0, 500.0);
        assert_eq!(outside, None);
        assert!(!menu.is_open);

        // Reopen and click item
        menu.open(100.0, 100.0);
        let action = menu.on_pointer_down(120.0, 115.0); // item 0 ("copy")
        assert_eq!(action, Some("copy".to_string()));
        assert!(!menu.is_open);
    }

    #[test]
    fn test_widget_collection() {
        let mut widget = GlassWidget::new();
        widget.add_card(GlassCard::new(0.0, 0.0, 1.0, 1.0));
        widget.add_button(GlassButton::new(0.1, 0.1, 0.2, 0.1, "Test"));
        widget.add_toggle(GlassToggle::new(0.4, 0.1, 0.1, 0.05, true));
        widget.add_input(GlassTextInput::new(0.6, 0.1, 0.3, 0.05, "Type..."));

        let mut tip = GlassTooltip::new(50.0, 50.0, "Info");
        tip.show();
        for _ in 0..10 {
            tip.update(0.05);
        }
        widget.add_tooltip(tip);

        let mut menu = GlassContextMenu::new(10.0, 10.0, 140.0)
            .with_item(GlassMenuItem::new("item1", "Item 1"));
        menu.open(10.0, 10.0);
        for _ in 0..10 {
            menu.update(0.05);
        }
        widget.add_context_menu(menu);

        let surfaces = widget.collect_surfaces();
        // 1 card + 2 toggle + 1 button + 1 input + 1 tooltip + 1 context menu = 7
        assert_eq!(surfaces.len(), 7);
    }
}
