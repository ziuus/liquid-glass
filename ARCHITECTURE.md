# Liquid Glass Engine Architecture

## 1. Scope

Liquid Glass is a Rust graphics/UI workspace built around `wgpu` 0.19 and WGSL. Its shader approximates refraction, spectral dispersion, highlights and shadows over supplied background textures. The workspace is an engine and a set of examples, not a complete desktop shell. The integration host owns the window, compositor interaction and frame scheduling. [Atlantis](https://github.com/ziuus/atlantis) is a separate Wayland shell project.

## 2. Actual workspace

The [workspace manifest](Cargo.toml) declares seven members:

```text
liquid-glass/
├── glass-core/
│   └── src/
│       ├── renderer/       # GlassRenderer, SharedGpu, glass.wgsl
│       ├── material/       # Material/VibrancyMaterial and parameters
│       ├── animation/      # Spring and GlassTransition
│       ├── geometry/       # GlassSurface, Shape, overlap grouping
│       ├── font/           # Glyph rasterization and icons
│       └── tokens.rs       # Design tokens
├── glass-platform/
│   └── src/                # Capability structs and wallpaper.rs
├── glass-ui/
│   └── src/lib.rs          # Retained UI widgets built on glass-core
├── examples/
│   ├── simple-demo/        # Terminal materials + spring demo
│   ├── simple-window/      # winit/WGPU UI demo
│   └── sdl-widget/         # SDL2 canvas simulation
└── benchmarks/
    └── bench-surfaces/     # Interactive WGPU window benchmark
```

Source entrypoints: [core](glass-core/src/lib.rs), [renderer](glass-core/src/renderer/mod.rs), [shader](glass-core/src/renderer/glass.wgsl), [animation](glass-core/src/animation/mod.rs), [geometry](glass-core/src/geometry/mod.rs), [platform](glass-platform/src/lib.rs), [wallpaper](glass-platform/src/wallpaper.rs), and [UI](glass-ui/src/lib.rs); examples: [terminal demo](examples/simple-demo/src/main.rs), [SDL2 sample](examples/sdl-widget/src/main.rs), and [WGPU window](examples/simple-window/src/main.rs).

```mermaid
flowchart TD
    W["simple-window: winit events"] --> U["glass-ui: GlassWidget + controls"]
    U --> S["glass-core: GlassSurface list"]
    A["Spring / GlassTransition"] --> U
    W --> R["GlassRenderer"]
    S --> R
    B["Host-provided RGBA background/overlay"] --> R
    P["glass-platform: optional wallpaper adapter"] -. "host may supply pixels" .-> B
    R --> L["Non-overlapping layers + aligned uniforms"]
    L --> G["glass.wgsl: bounded geometry + optical sampling"]
    G --> F["WGPU surface presentation"]
    D["simple-demo: terminal"] --> A
    SDL["sdl-widget: SDL2 canvas"] --> A
    BENCH["bench-surfaces: window"] --> R
```

The dotted adapter connection describes an optional host integration, not a Cargo dependency of the examples. The shipped `simple-window` uses `glass-core` and `glass-ui`; the terminal demo, SDL sample and benchmark depend on `glass-core`.

## 3. Rendering and motion

- [glass.wgsl](glass-core/src/renderer/glass.wgsl) contains rounded-rectangle and docked/notched SDF helpers, finite-difference normals, texture sampling, spectral bevel dispersion and directional lighting/shadows. These are shader approximations; they do not constitute a measured optical simulation or proof of compositor transparency.
- [GlassSurface](glass-core/src/geometry/mod.rs) describes shape, bounds, material parameters, pointer position and style/contrast properties. The renderer accepts a surface list rather than owning application input. Its `update_background` and `update_overlay` methods accept RGBA data supplied by the caller; they are not general desktop screen capture.
- [Spring::update](glass-core/src/animation/mod.rs) clamps frame deltas to the interval from zero to 1/30 s and uses semi-implicit Euler integration for the spring-damper equation. The current code is **not RK4**. `GlassTransition` combines spring state for blur, opacity and scale.
- [glass-ui](glass-ui/src/lib.rs) maintains controls and pointer state, updates their animation, and collects surfaces for the renderer. The host drives `update` and `render`, as shown by [simple-window](examples/simple-window/src/main.rs).

## 4. Bounded draws and compositing

[GlassRenderer::render](glass-core/src/renderer/mod.rs) prepares aligned dynamic uniform-buffer entries, groups surfaces using [find_non_overlapping_layers](glass-core/src/geometry/overlap.rs), and draws a six-vertex quad per surface.

Non-overlapping surfaces share a layer draw pass. Overlap can create additional passes; when output/background formats match, the previous layer's result is copied to the sampling texture so later layers can refract it. Background restoration copies can also occur. An empty frame clears the target. This is not a universal single-pass or zero-overdraw pipeline. GPU timestamp writes, where available, cover the first render pass rather than the complete multi-layer frame.

## 5. Platform and desktop integration

[glass-platform](glass-platform/src/lib.rs) defines capability structs. Its Linux `WaylandContext::init` uses desktop-environment hints and default fields; `layer_shell_available` and blur flags do not establish successful compositor protocol negotiation or support on a particular session. The default capability state reports background sampling as unavailable. Native layer-shell windows, application controls and lifecycle integration are the responsibility of the host.

[WallpaperManager](glass-platform/src/wallpaper.rs) provides wallpaper discovery/loading, crop and luminance helpers. Linux supports inotify-backed change detection with fallback when no active watches are available, asynchronous loading and a cache. Those paths must be measured on a real target system; they do not guarantee sub-millisecond updates or zero idle CPU. The examples in this repository do not implement the Atlantis shell, its islands, clocks, docks, configuration or IPC.

## 6. Build and verification

Use a current stable Rust toolchain and the checked-in `Cargo.lock`. The workspace includes Rust 2024 edition code; an older Rust toolchain is not a supported assumption. Native dependencies depend on platform. The current Linux CI installs Vulkan, Wayland, xkbcommon, ALSA and SDL2 development libraries.

| Task | Command (from repository root) | What it exercises |
|---|---|---|
| Terminal smoke | `cargo run --locked -p simple-demo` | Presets and spring state; no window/GPU device created at runtime |
| Workspace check | `cargo check --locked --workspace --all-targets` | Compile/type checks, not presentation |
| Unit/integration tests | `cargo test --locked --workspace` | Existing source tests; some rendering tests depend on available adapters |
| Native WGPU demo | `cargo run --locked --release -p simple-window` | Real winit window, pointer input, surface rendering; compatible display/GPU required |
| SDL2 sample | `cargo run --locked --release -p sdl-widget` | SDL2 window/canvas and simulated glass material animation, **not** the WGSL optics renderer |
| Surface benchmark | `cargo run --locked --release -p bench-surfaces` | Real WGPU window and increasing surface counts; compatible display/GPU required |

The [benchmark source](benchmarks/bench-surfaces/src/main.rs) uses a 1024×768 logical window and cycles through 1, 5, 10, 25, 50 and 100 surfaces, usually advancing every five seconds; Space advances manually. It prints sampled redraw rate and derived mean frame time, not presentation-timestamp percentiles or GPU-only latency. Record the exact commit, OS/compositor, GPU/driver, display refresh, actual pixel size and collected logs when reporting a result. Repeat on the intended hardware rather than inventing FPS, CPU or memory numbers.

### Verified checkpoint (2027-01-01)

At source commit [716a87af](https://github.com/ziuus/liquid-glass/commit/716a87af4cc5cacec8492c876522eb6708347105), hosted Linux [CI](https://github.com/ziuus/liquid-glass/actions/runs/53117379682) reported formatting, Clippy, workspace check/tests and the terminal quickstart successful. The separate [CI & Release run](https://github.com/ziuus/liquid-glass/actions/runs/53117379730) also passed its check job; branch runs skipped binary packaging and release. These observations do not verify interactive presentation on a native compositor/GPU.

The latest reported [v0.1.0 release](https://github.com/ziuus/liquid-glass/releases/tag/v0.1.0) points to a different source commit and has no attached binary assets at this checkpoint. Build from reviewed source to exercise the current checkout. No native GPU/compositor run, benchmark result, cross-platform runtime validation or updated screenshot is asserted by this documentation.
