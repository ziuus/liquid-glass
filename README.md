<div align="center">

# 🌊 Liquid Glass

### GPU Glassmorphism & Interactive UI Engine (Rust · WGPU)

> **Atlantis Shells**: [Linux / Wayland (`atlantis`)](https://github.com/ziuus/atlantis) · [Windows (`atlantis-win`)](https://github.com/ziuus/atlantis-win)

[![Rust](https://img.shields.io/badge/Rust-current%20stable-orange?style=flat-square&logo=rust)](https://www.rust-lang.org)
[![Crates.io](https://img.shields.io/crates/v/glass-core?style=flat-square&color=fc8d62)](https://crates.io/crates/glass-core)
[![CI](https://img.shields.io/github/actions/workflow/status/ziuus/liquid-glass/ci-release.yml?style=flat-square&label=CI)](https://github.com/ziuus/liquid-glass/actions)
[![AUR version](https://img.shields.io/aur/version/liquid-glass-git?color=1793d1&logo=arch-linux&logoColor=white&style=flat-square)](https://aur.archlinux.org/packages/liquid-glass-git)
[![WGPU](https://img.shields.io/badge/WGPU-0.19-blue?style=flat-square&logo=webgpu)](https://wgpu.rs)
[![Wayland](https://img.shields.io/badge/Wayland-Layer--Shell-2B3A42?style=flat-square&logo=linux)](https://wayland.freedesktop.org)
[![WGSL](https://img.shields.io/badge/Shader-WGSL-694382?style=flat-square)](https://www.w3.org/TR/WGSL/)
[![License](https://img.shields.io/badge/License-MIT-black?style=flat-square)](LICENSE)
[![DevHunt](https://img.shields.io/badge/DevHunt-Featured-f97316?style=flat-square)](https://devhunt.org/tool/liquid-glass)

<br />

<img src="docs/screenshots/showcase-video.gif" alt="Liquid Glass Interactive Desktop Showcase" width="100%" />

*Existing visual showcase of the glass effects and desktop integration. It is not a measured result for the current source checkout or a guarantee of native compositor compatibility.*

<br />

---

</div>

> [!TIP]
> **Looking for the turnkey Wayland desktop environment & rice?**  
> Check out [**🔱 Atlantis**](https://github.com/ziuus/atlantis) — the complete desktop rice featuring the Dynamic Island, 3D Hero Clock, App Dock, Tasks Island, audio switcher, and `island-ctl` IPC, powered by this engine.

> Building this in the open — if it saves you time, a star helps others find it.
> Found a bug, or have an idea? [Open an issue](https://github.com/ziuus/liquid-glass/issues).
> New here? Start with a [good first issue](https://github.com/ziuus/liquid-glass/issues?q=is%3Aissue+is%3Aopen+label%3A%22good+first+issue%22).
> Component proposals and bug reports welcome.

## 🌟 Why Liquid Glass?

A common approach to glass-style interfaces is a uniform blur over a dimmed background.

**Liquid Glass goes beyond a uniform blur** with WGSL approximations of geometric refraction, spectral dispersion and lighting over a supplied background texture. These are rendering techniques, not a measured optical or compositor simulation:

| Rendering technique | Simple blur-and-border approach | Liquid Glass Engine |
| :--- | :--- | :--- |
| **Refraction** | Flat blur | Background-texture UV distortion inspired by lens refraction |
| **Dispersion** | No spectral separation | Multi-tap spectral sampling along the refractive bevel |
| **Rim lighting** | Constant opacity or flat border | Directional/specular edge response controlled by material parameters |
| **Meniscus Edges** | Simple border stroke | Directional highlights and edge shading |
| **Contact Shadows** | Uniform drop shadow | Directional, distance-field-based contact shadows |
| **Curvature** | Fixed outline | Procedural distance fields and smooth lens/bevel profiles |
| **Idle behavior** | Depends on application | Host-driven frame scheduling; idle CPU must be measured on the target |
| **Fragment work** | Often fullscreen effects | Bounded per-surface quads; overlapping surfaces may require multiple passes and texture copies |

<br />

## 📦 Architecture

The workspace is organized into modular, purpose-built crates:

```
liquid-glass/
├── glass-core/        # Materials, animation, geometry and WGPU rendering
│   ├── src/renderer/  # Bounded quad pipeline, dynamic uniforms, glass.wgsl
│   ├── src/material/  # Material profiles and parameters
│   ├── src/animation/ # Semi-implicit Euler springs and transitions
│   └── src/geometry/  # Shape, GlassSurface and overlap grouping
├── glass-platform/    # Wallpaper utilities and platform capability hints
├── glass-ui/          # Declarative retained-mode UI widgets (GlassCard, GlassButton, GlassToggle, GlassSlider)
├── examples/
│   ├── simple-window/ # Native window playground (winit + wgpu)
│   ├── simple-demo/   # Terminal material presets and spring demo
│   └── sdl-widget/    # SDL2 canvas simulation
└── benchmarks/bench-surfaces/ # Native window surface benchmark
```

See [ARCHITECTURE.md](ARCHITECTURE.md) for the source-backed rendering dataflow, platform limitations and verification checkpoint.

<br />

## ⚡ Quickstart

### Rust Cargo Dependency
Add `glass-core` and `glass-ui` to your `Cargo.toml`:

```toml
[dependencies]
glass-core = { git = "https://github.com/ziuus/liquid-glass" }
glass-ui   = { git = "https://github.com/ziuus/liquid-glass" }
```

### Building a Tactile Glass Interface

```rust
use glass_ui::{GlassWidget, GlassCard, GlassButton, GlassToggle, GlassSlider};
use glass_core::geometry::Shape;
use glass_core::Material;

let mut widget = GlassWidget::new();

// 1. Floating Glass Container Island
widget.add_card(
    GlassCard::new(0.1, 0.1, 0.8, 0.6)   // normalized coords (0–1)
        .shape(Shape::Capsule)
        .blur(0.0)
        .refraction(16.0)
        .dispersion(0.12)
        .bevel(14.0),
);

// 2. Interactive Tactile Controls
widget.add_button(GlassButton::new(0.20, 0.30, 0.25, 0.12, "Play"));
widget.add_toggle(GlassToggle::new(0.55, 0.30, 0.15, 0.08, true));
widget.add_slider(GlassSlider::new(0.20, 0.50, 0.60, 0.05, 0.45));

// 3. Event Loop Interaction & Host-Driven Rendering
widget.on_pointer_move(cursor_x, cursor_y);
widget.update(delta_time);

let surfaces = widget.collect_surfaces();
renderer.render(&surfaces)?;
```

<br />

## 🚀 Running Examples

Clone the workspace and run the terminal demo first. Use a current stable Rust toolchain.

```bash
git clone https://github.com/ziuus/liquid-glass.git
cd liquid-glass
cargo run --locked -p simple-demo
```

The terminal demo doesn't open a window or create a GPU device.

### 1. Native WGPU Window (`winit`)
Interactive WGPU playground. Requires a working display session and suitable GPU/driver; runtime compatibility across platforms must be verified:

```bash
cargo run --locked --release -p simple-window
```

### 2. Headless Materials & Animation Demo
Demonstrates material presets and spring transitions in the terminal without a compositor or rendering window:

```bash
cargo run --locked -p simple-demo
```

### 3. SDL2 Canvas Demo
Demonstrates the material/animation API with a native SDL2 canvas and simulated glass appearance. It does not run the WGSL optical renderer. SDL2 and a display session are required:

```bash
cargo run --locked --release -p sdl-widget
```

### 4. Surface Benchmark

```bash
cargo run --locked --release -p bench-surfaces
```

The benchmark requires a compatible native display/GPU and reports sampled redraw rate and derived mean frame time for increasing surface counts. It is not a compositor presentation-time or GPU-only latency measurement. The verified source CI includes workspace checks/tests and the terminal quickstart; it does not establish interactive GPU/compositor performance. No measured idle CPU, FPS, frame-time percentile or memory figure is claimed here. See [the architecture verification and benchmark notes](ARCHITECTURE.md#6-build-and-verification) before reporting a result.


<br />

## 🔱 Related Repositories

- **Desktop Shell & Complete Rice**: [**🔱 Atlantis**](https://github.com/ziuus/atlantis) — Turnkey Wayland desktop environment with Dynamic Island, 3D Hero Clock, App Dock, and Agenda Island built on this engine.
- **Design Research & Promotional Lab**: [**🗃️ liquid-glass-archive**](https://github.com/ziuus/liquid-glass-archive) — Historical Snell refraction papers, early UI mockups, launch kits, and promotional media archives.

<br />

## 🔬 Under the Hood

### 1. Lens-Inspired Refraction & Dispersion
The shader uses procedural shape/gradient calculations and background-texture sampling to approximate refractive edges:

$$N = \text{normalize}\begin{pmatrix} -\nabla h_x \\ -\nabla h_y \\ 1 \end{pmatrix}$$

Spectral sampling offsets the background texture across the bevel. The equations are conceptual illustrations, not a calibrated optical model:

$$\vec{uv}_{\text{color}} = \vec{uv} + (N_{xy} \cdot \eta_{\text{base}}) \pm \vec{\Delta}_{\text{dispersion}}$$

### 2. Bounded Quads and Layered Compositing
`GlassRenderer` draws bounded quads with aligned dynamic uniform offsets. Non-overlapping surfaces share a layer pass; overlap can produce additional passes and background texture copies. This reduces unnecessary fragment work by design but is not a universal single-pass, zero-overdraw guarantee.

### 3. Spring Physics
The current `Spring::update` implementation uses semi-implicit Euler integration with clamped frame deltas and configurable damping/stiffness presets (`snappy`, `smooth`, `bouncy`). The host controls input, frame scheduling and presentation.

<br />

## 🤝 Contributing

Contributions, bug reports, and component proposals are warmly welcome! 
Check out [CONTRIBUTING.md](CONTRIBUTING.md) to get started with development and architectural guidelines.

<br />

## 📄 License

Licensed under the [MIT License](LICENSE).
