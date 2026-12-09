# Proposal 02: Analytical Canvas Upgrades, Coordinate-Anchored Overlays, PNG/SVG Export, and Pure-Roc `Format`, `ChartCore`, & `Charts` Modules

- **Proposal ID:** `02-canvas-analytics-and-charts-suite`
- **Target Release:** `roc-native-windows` `0.4.0`
- **Status:** Ready for Implementation (Zero Open Questions)
- **Scope:** `host-scene` (5 surgical primitive upgrades), `host/src/scene` & `host/src/view` (coordinate-anchored overlays, `@viz.*` token resolution, WIC PNG export & `CF_DIBV5` clipboard copy, `System.locale_info`), and bundled zero-cost pure-Roc platform modules (`Format`, `ChartCore`, `Charts`).
- **External Package Interop:** Designed for seamless composition with pure-Roc graph layout packages (`roc-graph-layout`) and pure-Roc PDF generators (`roc-pdf`).

---

## 1. Motivation, Codebase Audit & Industry Benchmark

### 1.1 Codebase Audit: What `roc-native-windows` Already Achieves

`roc-native-windows` already possesses an unusually strong vector-graphics foundation across `platform/` and `host/`:

| Subsystem | Real Files | Verified Capabilities |
|---|---|---|
| **Declarative Canvas API** | `platform/Ui.roc` (`Ui.canvas`, `Ui.canvas_data_table`), `platform/Primitive.roc` (`Primitive.canvas`, `Primitive.layer`) | Five columnar mark kinds (`Shapes`, `Rects`, `Lines`, `Symbols`, `Labels`), world/screen spaces (`WorldSpace`, `ScreenSpace`), constant or per-mark `Channel(ctx, a)` columns, host-side hover preview (`HoverStyle`), pick policies (`PickFill`, `PickStroke`, `PickBounds`, `PickVisiblePainted`), and animated viewports (`ViewportMotion`). |
| **Binary Column & RGEO Transport** | `platform/Geometry.roc`, `host/crates/host-scene/src/geometry.rs`, `host/crates/host-scene/src/buffer.rs` | Validated `RGEO` v1 planar vector format (up to 32 MiB, 1M features, 4M vertices, zigzag-varint LODs, trailing flatbush packed R-tree). Hybrid column transport: ≤ 256 marks and ≤ 16 KiB travel as string attributes; larger datasets stream automatically over binary buffer slots `0..=14` via service kind `121` (off-UI-thread decoding, zero panics). |
| **Deterministic CPU Rasterizer & Pan Cache** | `host/crates/host-scene/src/render.rs`, `host/crates/host-scene/src/layer_cache.rs` | `vello_cpu 0.4.0` premultiplied RGBA8/BGRA8 rasterizer with damage-tile rendering and `LayerCaches` (`canvas-cache: auto`, up to 4096×4096 px): caches world-space layers per `(content_rev, scale_bucket, width_px, height_px, dpi_bits)`, shifting pixels on pan and rasterizing only newly exposed edge strips while painting screen-space layers, hover marks, and the focus ring uncached above. |
| **Color-Blind-Safe DataViz Palette** | `platform/FluentTokens.roc` (`DataVizTokens`), `host/src/scene/tokens.rs` (`SceneTokens`) | Okabe-Ito 8-hue categorical set tuned for ≥ 3.0:1 WCAG 1.4.11 non-text contrast on both Light and Dark Fluent 2 surfaces, plus 5-step ColorBrewer-style `sequential` (Blues) and `diverging` (RdBu) ramps, and High-Contrast `ContrastPalette` derivations. |
| **Host Semantic Token Engine** | `host/src/scene/mod.rs` (`tokenized_nodes`, `set_tokens`), `host/src/scene/tokens.rs` | Resolves `@token` attributes (`@text.primary`, `@card.default`, `@accent.default`, etc.) once per appearance change in `O(tokenized_nodes)` with **zero Roc turns**. |
| **Accessibility Foundation** | `host/src/scene/a11y.rs`, `platform/Ui.roc` (`canvas_data_table`), `host/crates/host-scene/src/canvas.rs` (`ForcedColors`) | `GraphicsDocument` -> `GraphicsObject` -> virtual `GraphicsSymbol` AccessKit/UIA hierarchy (capped by `canvas-a11y-threshold`, default `500`, max `2000`), keyboard focus ring (`canvas-focus-ring`), `Ui.canvas_data_table` companion list view, and `ForcedColors` system overrides with per-layer `layer-hc-preserve-color`. |
| **Native Fluent Overlays** | `platform/FluentOverlays.roc`, `host/src/scene/overlay.rs`, `host/src/scene/overlay_bridge.rs`, `host/src/view/sync.rs` | Borderless `RocSceneOverlay` DirectComposition popups with DWM transient Acrylic backdrop, monitor work-area flip/clamp (`place_overlay_rect`), light dismiss, and automatic tooltip hover scheduling (`TooltipController`). |
| **Existing Windows Codecs & Clipboard** | `host/src/view/sync.rs` (`CLSID_WICImagingFactory`), `host/src/clipboard/mod.rs` (`OpenClipboard`/`SetClipboardData`) | Windows Imaging Component (WIC) COM bindings and Win32 clipboard ownership are already compiled and linked into `host` — zero new DLLs or crates are needed for PNG encoding or `CF_DIBV5` image copy. |

### 1.2 Concrete Gaps Evidenced in `examples/graphics/src/main.roc` & `Series.roc`

Inspecting the existing `examples/graphics` showcase exposes every exact limitation that blocks production analytical dashboards:

1. **No per-layer clip rect (`layer-clip`):** In `examples/graphics/src/main.roc`, the time-series chart had to paint an opaque `strip("axis", w, Series.axis_height, colors.axis_strip)` in screen space to hide panned/zoomed world geometry bleeding across the axis margin. Left/bottom Y and X axis gutters cannot cleanly clip world marks to the inner plot rectangle while letting axis labels render outside it.
2. **Isotropic-only viewport (`scale` instead of `scale_x`, `scale_y`):** `Viewport { tx, ty, scale }` in `host/crates/host-scene/src/canvas.rs` applies a single uniform scale. Time-series charts, Gantt timelines, and financial candlesticks require **X-only zooming** (or independent X/Y zoom) so zooming into a 1-hour window does not blow up the Y axis off-screen.
3. **No host brush-drag selection mode:** Dragging on an interactive canvas can only pan (`pan_drag_step` in `scene.rs`). Selecting a time range or scatter lasso/box (`brush-x`, `brush-xy`, or Grafana-style `Shift+drag` brush) currently requires manual pointer capture and causes a Roc turn + full re-encode on every mousemove pixel.
4. **Under-equipped canvas label typography & collision control:** `LayerKind::Labels` (`canvas.rs:1349`) lacks label rotation (needed for angled 45°/90° category ticks and vertical Y-axis titles), `font-weight` (semibold titles/callouts), OpenType `tnum` tabular numerals (`TABULAR_NUMS_FEATURES` already exists in `scene.rs:5606` for `prim-text` but is not exposed on `prim-layer`), collision padding, and a `layer-label-collide: none` opt-out for pre-spaced axis ticks.
5. **No theme-reactive `@token` resolution on `prim-layer`:** `is_color_attr` in `host/src/scene/mod.rs:4719` omits `layer-fill`, `layer-stroke`, `layer-hover-fill`, and `layer-hover-stroke`, and `SceneTokens` does not yet expose `@viz.*` tokens. Consequently, `examples/graphics/src/main.roc:45` hard-coded a fixed `Light` `paper_layer` (a 200,000×200,000 rect) so charts would not break in Dark mode.
6. **Overlays cannot anchor to canvas coordinates:** `resolve_overlay_anchor_rect` (`host/src/view/sync.rs:1073`) only anchors overlays to the bounding `RECT` of a parent wire node (`h.node_screen_rect`). A chart cannot anchor a Fluent Acrylic crosshair tooltip or focused-mark callout to an arbitrary `(x, y, w, h)` coordinate inside `prim-canvas`, and `OverlayPlacement` lacks `TopStart`, `TopEnd`, `BottomEnd`, and `LeftStart` placements.
7. **No raster export (`PNG` / `CF_DIBV5`) or pure-Roc analytical modules:** Every app must hand-roll nice ticks, scales, binning, LTTB/min-max decimation, locale number formatting, monotone splines, SVG export, legends, and chart layouts (as `examples/graphics/src/Series.roc` and `Readout.roc` do ad hoc).

### 1.3 Industry Benchmark Synthesis

| Reference System | Key Design Strength | Adopted in `roc-native-windows` 0.4.0 |
|---|---|---|
| **Observable Plot** | Composable mark-grammar (`PlotFrame`, channels, faceting, nice scales, clean defaults, tip mark). | `ChartCore` scale/tick/frame/channel pipeline + `Charts.custom_plot` escape hatch. |
| **Vega-Lite** | Declarative encodings, shared brush/interval selections, WCAG/accessible descriptions. | Shared reactive `Crosshair` & `Brush` state machines, automatic `Ui.canvas_data_table` & UIA `GraphicsSymbol` parity. |
| **Apache ECharts** | Rich interactive tooltips, legend toggle/solo, brush-to-zoom, crisp axis/grid defaults, dual-format PNG+SVG export. | Coordinate-anchored Acrylic tooltips, interactive Fluent `Legend`, host `brush-x`/`brush-xy`, WIC PNG + pure-Roc SVG export. |
| **Grafana (uPlot)** | Sub-8 ms crosshair sync across stacked panels, X-axis zoom via drag/brush, tabular numeric readouts, zero-flicker pan. | Anisotropic `zoom-axis: x`, host-painted brush preview, `layer-text-tabular`, `ChartCore.Crosshair` shared signal across multiple charts. |
| **Tremor** | Opinionated, drop-in business micro-charts (sparklines, bullet, KPI delta badges, clean typography) matching the host design system. | `Charts` micro-chart suite + `Format` (`compact`, `currency`, `delta`) styled 100% with Fluent 2 `@viz.*` tokens. |
| **ScottPlot** | High-density desktop scientific plotting (100k+ points on CPU, min-max / LTTB decimation, exact pixel-aligned ticks, clipboard bitmap copy). | Binary column slots (`service kind 121`) + `decimate_min_max`/`decimate_lttb` + `CF_DIBV5` clipboard copy. |

### 1.4 Why Bundling `Format`, `ChartCore`, and `Charts` in `platform/` is Zero-Cost

Roc compiles each application with **whole-program monomorphization and dead-code elimination (DCE)**. Bundling `Format.roc`, `ChartCore.roc`, and `Charts.roc` directly in `platform/` (exposed in `platform/main.roc` and re-exported via `platform/Win.roc`):

- **Zero binary-size overhead for apps that don't use them:** A `counter` or `todos` app pays **0 bytes** in the linked executable and **0 runtime memory**.
- **Zero host binary or DLL bloat:** All analytical math, layout, scaling, binning, decimation, SVG generation, and chart composition are 100% pure Roc. Only the 5 surgical `host-scene` capabilities, coordinate-anchored overlays, WIC PNG/`CF_DIBV5`, and `GetLocaleInfoEx` touch Rust (~1,400 LOC total across existing crates, 0 new external crates, 0 new Windows DLLs).
- **Zero version skew:** Apps immediately get charts tightly synchronized with `Ui.canvas`, `FluentTokens`, `FluentOverlays`, `System.LocaleInfo`, and `Ui.canvas_data_table`.

### 1.5 End-to-End Architecture

```mermaid
flowchart LR
    subgraph App["Roc Application"]
        Data["Domain Data / Signals"]
        GraphPkg["External: roc-graph-layout"]
        PdfPkg["External: roc-pdf"]
    end

    subgraph Platform["Bundled Pure-Roc Platform Modules (Zero-Cost via DCE)"]
        Format["Format.roc - Locale numbers, currency, dates, CSV"]
        Core["ChartCore.roc - Scales, Ticks, Bins, LTTB/MinMax, PlotFrame, Crosshair, Brush, VectorScene, SVG"]
        Charts["Charts.roc - Micro-charts, 10 Core Charts, Fluent Legend, ChartCard"]
    end

    subgraph Primitives["Ui & Overlay Layer"]
        Canvas["Ui.canvas / Primitive.canvas - layer-clip, anisotropic viewport, brush, labels, @viz tokens"]
        Overlay["FluentOverlays - overlay-anchor-rect + Acrylic tooltip"]
        Table["Ui.canvas_data_table - UIA / Keyboard Parity"]
    end

    subgraph Host["Rust Host (Zero New Crates / DLLs)"]
        Scene["host-scene - vello_cpu, LayerCaches, RGEO, AccessKit"]
        Bridge["OverlayBridge + SceneTokens - 0-turn theme swap, 60fps reposition"]
        Export["WIC CLSID_WICPngEncoder + Win32 CF_DIBV5 Clipboard"]
    end

    Data --> Format
    Data --> Core
    GraphPkg --> Core
    Format --> Core
    Core --> Charts
    Charts --> Canvas
    Charts --> Overlay
    Charts --> Table
    Core -- "VectorScene (Pure Roc)" --> PdfPkg
    Core -- "ChartCore.Svg.emit" --> Data
    Canvas --> Scene
    Overlay --> Bridge
    Scene --> Export
```

---

## 2. Host & Scene Primitive Upgrades (Exact Wire + Rust Design)

Because `roc-native-windows` is pre-1.0, each upgrade below replaces legacy formats with one clean canonical wire and Roc representation (updating existing tests and `examples/graphics` in the same commit rather than maintaining dual parsers or duplicate types).

### 2.1 Upgrade 1: Per-Layer Screen-Space Clip Rect (`layer-clip`)

#### Wire Contract
- **Attribute on `prim-layer`:** `layer-clip="<x>,<y>,<w>,<h>"`
- **Coordinate Space:** DIPs relative to the parent `prim-canvas` content box top-left `(0, 0)` — identical to `LayerSpace::Screen` coordinates, independent of `canvas-viewport`.
- **Semantics:**
  - Absent or empty string `""`: no per-layer clip (clipped only by the parent canvas content box).
  - Valid 4 finite floats with `w >= 0 && h >= 0`: clips both **painting** and **picking** of that layer to `Rect::from_origin_size(content.origin() + (x, y), (w, h))` intersected with `content`. If `w == 0` or `h == 0`, the layer paints and picks nothing.
  - Malformed string (wrong count, NaN/Inf, negative `w` or `h`): resets to `None` (no clip), matching `LayerProps::set_attr` convention.

#### Exact Rust Changes
1. **`host/crates/host-scene/src/canvas.rs`:**
   - Add `pub clip: Option<Rect>` to `LayerProps` (default `None`).
   - In `LayerProps::set_attr`:
     ```rust
     "layer-clip" => set!(
         clip,
         parse_floats::<4>(v)
             .filter(|[_, _, w, h]| *w >= 0.0 && *h >= 0.0)
             .map(|[x, y, w, h]| Rect::new(x, y, x + w, y + h))
     ),
     ```
   - Helper on `LayerProps`:
     ```rust
     #[must_use]
     pub fn clip_in_layout(&self, content: Rect) -> Option<Rect> {
         self.clip.map(|r| {
             let shifted = r + content.origin().to_vec2();
             shifted.intersect(content)
         })
     }
     ```
   - In `pick_layer_counted`: before broad-phase or linear mark scan, check:
     ```rust
     if let Some(clip) = props.clip_in_layout(content) {
         if clip.width() <= 0.0 || clip.height() <= 0.0 || !clip.contains(pt_dip) {
             return (None, 0);
         }
     }
     ```
2. **`host/crates/host-scene/src/render.rs`:**
   - In `paint_layer_list`: for each layer, if `let Some(clip_rect) = props.clip_in_layout(target.content)`:
     - If `clip_rect.width() <= 0.0 || clip_rect.height() <= 0.0`, `continue`.
     - Narrow `layer_target.cull_dip = target.cull_dip.intersect(clip_rect)`; if empty, `continue`.
     - Push `ctx.set_transform(target.canvas_to_device); ctx.push_clip_layer(&clip_rect.to_path(0.1));` before `paint_layer(...)`, and `ctx.pop_layer()` afterward (balanced with `opacity` layer).
   - **Interaction with `LayerCaches`:** Because `LayerProps::set_attr("layer-clip", ...)` returns `Some(true)` on change, `Scene::set_attr` increments `node.content_rev`, which `world_content_rev` already hashes. Furthermore, when a cached world raster is shifted during pan (`LayerCaches::shift`), the cached raster contains only the world pixels inside the plot clip rect, **wait — critical invariant!** If a world layer has a `layer-clip` smaller than `content` (e.g., an inset plot area), shifting the whole cached pixmap during a pan would shift clipped pixels outside `layer-clip` into the gutter!
   - **Exact Solution (Zero Artifacts, Still Cached):** Add `pub clip_rect: Option<Rect>` (the union of `clip_in_layout` across world layers if all world layers share a clip, or `content` if any world layer is unclipped) to `CachePlan` in `host/crates/host-scene/src/layer_cache.rs`:
     - In `LayerCaches::region(plan)`: compute device pixel bounds from `plan.clip_rect.unwrap_or(plan.content)` instead of always using `plan.content`!
     - Because all data layers of a chart share the exact same `plot_rect` clip, the `LayerCaches` pixmap covers **only** `plot_rect`, shifts cleanly inside `plot_rect` during pans, never bleeds into axis gutters, and even uses less RAM!
     - If a canvas mixes unclipped world layers and clipped world layers, `LayerCaches::region` uses `plan.content` and disables `Panned` pixel-shift reuse (re-rasterizing or clipping via `ctx.push_clip_layer` on composite). In `Charts`, all world layers share `plot_rect` and all axes/chrome live in `ScreenSpace`, guaranteeing **100% `CacheComposite::Panned` hit rate**.
3. **Roc `platform/Primitive.roc` & `platform/Ui.roc`:**
   - `LayerClip : [NoClip, ClipRect({ x : F32, y : F32, w : F32, h : F32 })]`
   - Add `clip : Signal(ctx, LayerClip) ?? Engine.const(NoClip)` to `Primitive.LayerProps(ctx)` (and re-export `LayerClip` on `Ui`). Emits `layer-clip` via `Engine.attr_presence`.

---

### 2.2 Upgrade 2: Axis-Locked & Anisotropic Viewport (`scale_x`, `scale_y`, `zoom-axis`, `pan-axis`)

#### Wire Contract
1. **`canvas-viewport` attribute (single canonical 4-float format):**
   - Format: `tx,ty,scale_x,scale_y` (requires `scale_x > 0.0 && scale_y > 0.0`, all finite).
   - `Primitive.encode_viewport` always emits `"tx,ty,scale_x,scale_y"` (updating existing unit tests in `Primitive.roc` and `host-scene` in the same commit — no dual 3/4-float parser baggage).
2. **`canvas-interaction` attribute (semicolon-separated tokens):**
   - Existing tokens unchanged: `none`, `pan`, `bounds:clamp|unbounded`, `zoom:<min>..<max>`, `wheel:scroll|zoom|ctrl-zoom`, `inertia`.
   - New tokens:
     - `pan-axis:both|x|y` (default `both`).
     - `zoom-axis:both|x|y` (default `both`).
     - `zoom-x:<min>..<max>` and `zoom-y:<min>..<max>` (optional per-axis zoom bounds; default to `zoom:<min>..<max>` when omitted).
3. **`viewport-change` event payload (single canonical 7-field format):**
   - Always emits `phase,tx,ty,scale_x,scale_y,source,momentum`.
   - `Primitive.decode_viewport_change` parses the single canonical 7-field payload cleanly.

#### Exact Rust Changes
1. **`host/crates/host-scene/src/canvas.rs`:**
   - Update `Viewport`:
     ```rust
     #[derive(Clone, Copy, Debug, PartialEq)]
     pub struct Viewport {
         pub tx: f64,
         pub ty: f64,
         pub scale_x: f64,
         pub scale_y: f64,
     }

     impl Viewport {
         pub const REST: Self = Self { tx: 0.0, ty: 0.0, scale_x: 1.0, scale_y: 1.0 };

         #[must_use]
         pub const fn uniform(tx: f64, ty: f64, scale: f64) -> Self {
             Self { tx, ty, scale_x: scale, scale_y: scale }
         }
     }
     ```
   - Update `parse_viewport(value: &str) -> Option<Viewport>` to parse `parse_floats::<4>` cleanly.
   - Update `CanvasTransform::compute_at`:
     ```rust
     let viewport_xf = Affine::translate((viewport.tx, viewport.ty))
         * Affine::scale_non_uniform(viewport.scale_x, viewport.scale_y);
     ```
     `world_units_per_dip` remains `1.0 / det.sqrt()` (geometric mean) and add `pub world_units_per_dip_xy: (f64, f64)` derived from `dip_to_world` column norms so stroke-picking and culling stay exact under extreme aspect ratios (e.g., `scale_x = 100.0, scale_y = 1.0`).
2. **`host/crates/host-scene/src/viewport.rs`:**
   - Add:
     ```rust
     #[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
     pub enum AxisLock {
         #[default]
         Both,
         X,
         Y,
     }
     ```
   - Add `pub pan_axis: AxisLock`, `pub zoom_axis: AxisLock`, `pub min_zoom_y: Option<f64>`, `pub max_zoom_y: Option<f64>` to `Interaction` (with helpers `min_zoom_x()`, `max_zoom_x()`, `min_zoom_y()`, `max_zoom_y()`, `zooms_x()`, `zooms_y()`).
   - Update `apply_step` to accept `factor_x: f64, factor_y: f64`:
     ```rust
     let tx = r.x - (r.x - v.tx) * fx + d.x;
     let ty = r.y - (r.y - v.ty) * fy + d.y;
     Viewport { tx, ty, scale_x: v.scale_x * fx, scale_y: v.scale_y * fy }
     ```
   - In `ViewportState::gesture`:
     - Mask `delta` by `policy.pan_axis` (`X => Vec2::new(delta.x, 0.0)`, `Y => Vec2::new(0.0, delta.y)`).
     - Split `scale_factor` into `(fx, fy)` by `policy.zoom_axis` (`Both => (f, f)`, `X => (f, 1.0)`, `Y => (1.0, f)`).
   - Update `clamp_viewport`: clamp `scale_x` against `(min_zoom_x, max_zoom_x)`, `scale_y` against `(min_zoom_y, max_zoom_y)`, and clamp `tx`/`ty` using `w0 * scale_x` / `w1 * scale_x` and `w0 * scale_y` / `w1 * scale_y` independently.
   - Update `interpolate`: interpolate `scale_x` and `scale_y` independently in log space.
   - Update `same_viewport`: compare `tx`, `ty`, `scale_x`, `scale_y`.
3. **`host/crates/host-scene/src/layer_cache.rs`:**
   - Replace `scale_bucket: i32` in `LayerCacheKey` with `scale_x_bucket: i32, scale_y_bucket: i32`.
   - In `LayerCaches::reuse`: `near(a, 1.0) && near(b, 0.0) && near(c, 0.0) && near(d, 1.0)` already detects pure pan regardless of whether `scale_x != scale_y`, so panning an X-zoomed time series remains a 100% `CacheComposite::Panned` hit!
4. **Roc `platform/Primitive.roc` & `platform/Ui.roc`:**
   - `AxisLock : [BothAxes, XAxis, YAxis]`
   - Update `Primitive.Viewport` directly to symmetric `scale_x` / `scale_y` fields (no asymmetric `scale` + `scale_y` workaround; update `examples/graphics` and tests in the same commit):
     ```roc
     Viewport := {
         tx : F32 ?? 0.0,
         ty : F32 ?? 0.0,
         scale_x : F32 ?? 1.0,
         scale_y : F32 ?? 1.0,
     }.{
         is_eq : _
         rest : Viewport
         rest = Viewport.{ tx: 0.0, ty: 0.0, scale_x: 1.0, scale_y: 1.0 }
         uniform : { tx : F32 ?? 0.0, ty : F32 ?? 0.0, scale : F32 } -> Viewport
         uniform = |{ tx, ty, scale }| Viewport.{ tx, ty, scale_x: scale, scale_y: scale }
     }
     ```
   - Add `pan_axis : AxisLock ?? BothAxes` and `zoom_axis : AxisLock ?? BothAxes` to `Primitive.Interaction` and `Ui.CanvasInteractionProps`.

---

### 2.3 Upgrade 3: Host Brush-Drag Interaction Mode (`drag`, `shift-brush`, `brush-change`)

#### Wire Contract
1. **`canvas-interaction` tokens:**
   - `drag:pan|brush-x|brush-y|brush-xy` (default `pan` when `pan` is set, else `none`).
   - `shift-brush:none|x|y|xy` (default `none`). When non-`none`, holding `Shift` during primary-button pointer down initiates a brush gesture even when `drag:pan` is active (standard Grafana/ScottPlot ergonomics).
2. **`canvas-brush-style` attribute on `prim-canvas`:**
   - Format: `"<fill>;<stroke>"` (each either `#RRGGBBAA` or `@token`, default `"@viz.brush.fill;@viz.brush.stroke"`).
   - Under `ForcedColors`: uses `forced.highlight.multiply_alpha(0.25)` fill and `forced.highlight` 2 DIP stroke.
3. **`canvas-brush-clip` (optional) or plot-bounds clamping:**
   - Brush rectangle clamps to `canvas-brush-bounds="x,y,w,h"` (DIPs relative to canvas content box, matching `plot_rect`) when present, else the full canvas content box.
4. **`brush-change` event payload on `prim-canvas`:**
   - Pipe-delimited 11 fields:
     `phase|axis|x0_world|y0_world|x1_world|y1_world|x0_dip|y0_dip|x1_dip|y1_dip|mods`
   - `phase`: `begin` | `update` | `end` | `cancel`
   - `axis`: `x` | `y` | `xy`
   - Coordinates are normalized (`x0 <= x1`, `y0 <= y1`) in both world units (via `CanvasTransform.dip_to_world`) and canvas-local DIPs. For `axis == x`, `y0_dip..y1_dip` spans the full brush bounds height (and corresponding world Y span); for `axis == y`, `x0_dip..x1_dip` spans the full brush bounds width.
   - Delivery cadence: `begin`, `end`, and `cancel` emit immediately; `update` coalesces via `LatestMove` (≤ 1 event per 16 ms frame) while the translucent preview rectangle paints at full native refresh rate with **zero Roc turns**.

#### Host State Machine

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Active : Primary PointerDown inside brush bounds (drag=brush-* OR Shift + shift-brush)
    Active --> Active : PointerMove (clamp to brush bounds, mark damage, throttle update)
    Active --> Idle : PointerUp (span >= 3 DIP emits end, else cancel)
    Active --> Idle : KeyDown Escape / PointerCancel / Blur (emit cancel)
```

#### Exact Rust Changes
1. **`host/crates/host-scene/src/viewport.rs`:**
   - Add `pub enum DragMode { Pan, BrushX, BrushY, BrushXY }` and `pub enum BrushAxis { X, Y, XY }`.
   - Extend `Interaction` with `pub drag: DragMode` and `pub shift_brush: Option<BrushAxis>`, parsed in `Interaction::parse`.
   - Add `BrushState`:
     ```rust
     #[derive(Clone, Copy, Debug, Default, PartialEq)]
     pub struct BrushRect {
         pub axis: BrushAxis,
         pub dip: Rect,
         pub world: Rect,
     }

     #[derive(Clone, Copy, Debug, Default, PartialEq)]
     pub struct BrushState {
         pub active: Option<(BrushAxis, Point, Point)>, // (axis, anchor_dip, current_dip)
         pub pending_update: bool,
     }
     ```
2. **`host/crates/host-scene/src/canvas.rs`:**
   - Add `pub brush_bounds: Option<Rect>` (`canvas-brush-bounds`) and `pub brush_style: (Color, Color)` (`canvas-brush-style`, default `(#005FB82E, #005FB8FF)`).
3. **`host/crates/host-scene/src/scene.rs`:**
   - Add `pub brush: Option<BrushState>` on canvas `SceneNode` and `SceneEvent::BrushChange { node: NodeId, phase: ViewportPhase, rect: BrushRect, mods: Modifiers }`.
   - On pointer down over `prim-canvas`: resolve whether this drag is a brush (`mods.shift && policy.shift_brush.is_some()` or `policy.drag != DragMode::Pan`) vs pan. Capture pointer, suppress hover-mark churn while brushing, and mark damage only for `old_brush_rect.union(new_brush_rect)` (tiny incremental tile!).
   - On `Key::Escape` while brushing: cancel and emit `cancel`.
4. **`host/crates/host-scene/src/render.rs`:**
   - In `paint_canvas_layers`, right before the focus ring (after screen layers), if `canvas.brush` has an active rect, fill with `brush_style.0` and stroke 1.0 DIP with `brush_style.1` (using `ForcedColors` when active). Does **not** touch `world_content_rev` or invalidate `LayerCaches`.
5. **`host/src/scene/mod.rs`:**
   - Map `SceneEvent::BrushChange` to wire event `"brush-change"`.
   - Resolve `@token` colors in `"canvas-brush-style"` alongside `"canvas-focus-ring"`.
6. **Roc `platform/Primitive.roc` & `platform/Ui.roc`:**
   - `BrushAxis : [BrushX, BrushY, BrushXY]`
   - `DragMode : [DragPan, DragBrush(BrushAxis)]`
   - `BrushEvent := { phase : ViewportPhase, axis : BrushAxis, world : Geometry.WorldRect, dip : Geometry.WorldRect, mods : KeyMods }.{ is_eq : _ }`
   - `BrushDecodeError : [WrongFieldCount(U64), InvalidPhase(Str), InvalidAxis(Str), InvalidCoord(FloatError), InvalidMods(KeyDecodeError)]`
   - Add `drag : DragMode ?? DragPan`, `shift_brush : [NoShiftBrush, ShiftBrush(BrushAxis)] ?? NoShiftBrush`, `brush_bounds : Signal(ctx, LayerClip) ?? Engine.const(NoClip)`, `on_brush : [NoHandler, Handle(HandlerOf(ctx, Try(BrushEvent, BrushDecodeError)))] ?? NoHandler` to `Primitive.CanvasProps` and `Ui.CanvasInteractionProps`.

---

### 2.4 Upgrade 4: Canvas Label Typography, Rotation & Collision Control

#### Wire Contract (New Attributes on `prim-layer` with `layer-kind="labels"`)
| Attribute | Wire Format | Default | Notes |
|---|---|---|---|
| `layer-label-rotation` | `f32` radians (single value or comma list; binary `slot::ROTATION` = slot 9 when > 256) | `0.0` | Clockwise radians in screen DIP space (e.g., `-0.785398` = −45° angled X ticks, `-1.570796` = −90° vertical Y-axis title). Reuses existing slot 9 (`slot::ROTATION`), **zero new slot IDs**. |
| `layer-font-weight` | `u16` (`100..=900`) | `400` | Passed directly to Parley (`build_parley_text_layout`), e.g. `600` (Semibold) for chart titles and callouts. |
| `layer-text-tabular` | `"true"` \| `"false"` | `"false"` | Enables OpenType `tnum=1` (`TABULAR_NUMS_FEATURES` in `scene.rs:5606`) so axis numbers and live data labels align cleanly without horizontal jitter. |
| `layer-label-padding` | `f32` DIPs (`>= 0.0`) | `0.0` | Inflates each label's collision footprint by `padding` DIPs on every side during `place_labels` so tick labels keep guaranteed whitespace (e.g., `4.0`). |
| `layer-label-collide` | `"auto"` \| `"none"` | `"auto"` | `"auto"` runs greedy priority collision; `"none"` renders all visible labels unconditionally (ideal for deterministic axis tick sets). |

#### Exact Rust Changes
1. **`host/crates/host-scene/src/canvas.rs`:**
   - Add fields to `LayerProps`:
     ```rust
     pub font_weight: u16,
     pub text_tabular: bool,
     pub label_padding: f64,
     pub label_collide: bool,
     ```
     Initialize in `LayerProps::new()`: `font_weight: 400, text_tabular: false, label_padding: 0.0, label_collide: true`.
   - In `LayerProps::set_attr`:
     - `"layer-label-rotation"` writes to `self.rotation` (same `Column<f32>` already wired to `slot::ROTATION` for symbols — no duplication!).
     - `"layer-font-weight"` parses `u16` clamped to `100..=900`.
     - `"layer-text-tabular"` parses `v == "true"`.
     - `"layer-label-padding"` parses finite `f64 >= 0.0`.
     - `"layer-label-collide"` sets `v != "none"`.
   - Copy `font_weight`, `text_tabular`, `label_padding`, `label_collide` into `ResolvedLayer`.
   - Update `build_label_layouts`: populate `TextProps { font_family, font_size, font_weight: resolved.font_weight, tabular: resolved.text_tabular, ..TextProps::default() }`.
   - Add `ResolvedLayer::label_transform(&self, i: usize, space: &MarkSpace) -> Option<(Affine, Vec2)>`:
     ```rust
     let p = Point::new(f64::from(self.x.get(i)?), f64::from(self.y.get(i)?));
     let size = self.label_size(i)?;
     let at = space.to_layout * p + self.label_offset;
     let angle = f64::from(self.rotation.get(i).unwrap_or(0.0));
     let anchor_shift = Vec2::new(-size.x * self.label_anchor.x, -size.y * self.label_anchor.y);
     let xf = Affine::translate(at.to_vec2()) * Affine::rotate(angle) * Affine::translate(anchor_shift);
     Some((xf, size))
     ```
   - Update `ResolvedLayer::label_box`: compute `xf.transform_rect_bbox(Rect::from_origin_size(Point::ZERO, size.to_size()))` (fast path when `angle == 0.0` stays identical to existing code).
   - Update `ResolvedLayer::label_placement`:
     - If `!self.label_collide`, return `vec![true; self.count]` (filtered by non-empty box).
     - Otherwise inflate each box by `self.label_padding` (for `angle != 0.0`, test exact 2D Separating Axis Theorem on oriented rectangles so 45°-rotated X-axis labels pack tightly instead of over-dropping on their axis-aligned bounding boxes!).
   - Update `paint_labels`: pass `target.canvas_to_device * xf` to `crate::render::draw_layout_with_paint`.
   - Update `pick_layer_counted` for `LayerKind::Labels`: transform `pt_dip` by `xf.inverse()` and test `Rect::from_origin_size(Point::ZERO, size.to_size()).inflate(radius_dip, radius_dip).contains(local_pt)`.
2. **Roc `platform/Primitive.roc` & `platform/Ui.roc`:**
   - Extend `LabelMarks(ctx)`:
     ```roc
     LabelMarks(ctx) := {
         x : Signal(ctx, List(F32)),
         y : Signal(ctx, List(F32)),
         text : Signal(ctx, List(Str)),
         font_size : Channel(ctx, F32) ?? Same(Engine.const(12.0)),
         font_weight : U16 ?? 400,
         numerals : [Proportional, Tabular] ?? Proportional,
         rotation : Channel(ctx, F32) ?? Same(Engine.const(0.0)),
         priority : LabelPriority(ctx) ?? NaturalPriority,
         anchor : LabelAnchor ?? Center,
         offset_x : F32 ?? 0.0,
         offset_y : F32 ?? 0.0,
         padding : F32 ?? 0.0,
         collide : [AutoCollide, NoCollide] ?? AutoCollide,
     }
     ```

---

### 2.5 Upgrade 5: Theme-Reactive `@token` Colors on `prim-layer` (0 Roc Turns)

#### Semantic DataViz Token Table (`@viz.*`)

Add exact data-visualization tokens to `SceneTokens` (`host/src/scene/tokens.rs`), matching `platform/FluentTokens.roc:868-947` byte-for-byte:

| Token Name | Light (`#RRGGBBAA`) | Dark (`#RRGGBBAA`) | High Contrast | Usage |
|---|---|---|---|---|
| `@viz.1` .. `@viz.8` | `#B57D00FF`, `#438EB8FF`, `#009A70FF`, `#908827FF`, `#0072B2FF`, `#D55E00FF`, `#BB6F99FF`, `#868686FF` | `#E69F00FF`, `#56B4E9FF`, `#009E73FF`, `#F0E442FF`, `#2687BDFF`, `#D55E00FF`, `#CC79A7FF`, `#999999FF` | `data_viz_high_contrast` (`readable(..., 3.0)` on `hc.window`) | Series 1–8 (Okabe-Ito color-blind-safe) |
| `@viz.seq.1` .. `@viz.seq.5` | `#DEEBF7FF`, `#9ECAE1FF`, `#6BAED6FF`, `#3182BDFF`, `#08519CFF` | `#1B3A57FF`, `#24609AFF`, `#3182BDFF`, `#6BAED6FF`, `#C6DBEFFF` | `mix(window, window_text, 20..100)` | 5-step sequential ramp |
| `@viz.div.1` .. `@viz.div.5` | `#CA0020FF`, `#F4A582FF`, `#D4D4D4FF`, `#92C5DEFF`, `#0571B0FF` | `#F4A582FF`, `#B65A3EFF`, `#4A4A4AFF`, `#3F7FAFFF`, `#92C5DEFF` | `highlight` ↔ `window_text` ↔ `hotlight` | 5-step diverging ramp |
| `@viz.paper` | `#FFFFFF00` (transparent over card) | `#FFFFFF00` | `hc.window` | Plot backdrop (or `@card.default`) |
| `@viz.gridline` | `#00000014` | `#FFFFFF14` | `hc.gray_text` | Subtle chart gridlines |
| `@viz.axis` | `#00000038` | `#FFFFFF38` | `hc.window_text` | Axis baseline & ticks |
| `@viz.label` | `@text.secondary` (`#0000009E`) | `@text.secondary` (`#FFFFFFC5`) | `hc.window_text` | Tick & axis labels |
| `@viz.title` | `@text.primary` (`#000000E4`) | `@text.primary` (`#FFFFFFFF`) | `hc.window_text` | Chart titles & data callouts |
| `@viz.crosshair` | `#0000004D` | `#FFFFFF59` | `hc.highlight` | Crosshair guide hairline |
| `@viz.positive` | `#0F7B0FFF` | `#6CCB5FFF` | `hc.highlight` | Waterfall positive / gain delta |
| `@viz.negative` | `#C42B1CFF` | `#FF99A4FF` | `hc.hotlight` | Waterfall negative / loss delta |
| `@viz.brush.fill` | `with_alpha(accent_default, 0x2E)` | `with_alpha(accent_default, 0x38)` | `with_alpha(hc.highlight, 0x40)` | Brush selection fill |
| `@viz.brush.stroke` | `accent_default` | `accent_default` | `hc.highlight` | Brush selection border |

#### Token Alpha Modifier Syntax
Support optional `@token/AA` or `@token*0.25` alpha suffix in `SceneTokens::resolve_color` (e.g., `@viz.1*0.20` for an area chart gradient top stop, `@viz.1*0.02` for bottom stop) so area gradients stay theme-reactive with zero Roc turns!

#### Exact Rust Changes
1. **`host/src/scene/tokens.rs`:**
   - Add `DataVizSceneTokens` fields onto `SceneTokens` derived in `derive_standard` and `derive_high_contrast`.
   - Extend `SceneTokens::resolve_rgba(&self, token: &str)` to split optional `*<alpha_f32>` suffix (`0.0..=1.0`), resolve base `@viz.*` or any existing `@*` token, and multiply alpha.
   - Add unit test verifying 1:1 byte equality with `FluentTokens.roc` for Light, Dark, and High Contrast (Aquatic & Desert).
2. **`host/src/scene/mod.rs`:**
   - Add `"layer-fill"`, `"layer-stroke"`, `"layer-hover-fill"`, `"layer-hover-stroke"`, `"canvas-brush-style"` to `is_color_attr` (or handle multi-token attributes in `is_token_color_attr`):
     ```rust
     fn is_token_color_attr(key: &str, value: &str) -> bool {
         (is_color_attr(key) && value.contains('@'))
             || matches!(key, "canvas-focus-ring" | "canvas-brush-style") && value.contains('@')
     }
     ```
   - Update `resolve_attr_value(tokens, key, value)`:
     - Single `@token[*alpha]`: resolve directly to `#RRGGBBAA`.
     - `;`-separated list (e.g. `"@viz.1;@viz.2;#FF0000FF"` on `layer-fill` or `canvas-brush-style`): resolve each `@`-prefixed entry while leaving `#RRGGBBAA` untouched.
     - Gradient syntax (`linear(...)` / `radial(...)` on `layer-fill` or `fill`): replace every `@token[*alpha]` inside stop specs (between `,` and `@offset`, e.g., `linear(90,@viz.5*0.35@0,@viz.5*0.02@1)` -> `linear(90,#0072B259@0,#0072B205@1)`). Note: to avoid ambiguity between `@token` and `@offset`, gradient stop parser matches `(<color>)@(<offset_float>)` from the **last** `@` in each stop argument (`rsplit_once('@')`).
   - Because `SceneHost::set_tokens` iterates `self.tokenized_nodes` and calls `self.scene.set_attr(id, k, &resolved)`, every chart layer automatically updates `content_rev`, invalidates `LayerCaches`, and repaints on Light/Dark/High-Contrast/Accent change in **0 Roc turns**.
3. **Roc `platform/Primitive.roc` & `platform/Ui.roc`:**
   - `MarkColor : [NoColor, Color(Rgba), Token(Str)]`
   - Update `GradientStop` directly to `{ color : MarkColor, offset : F32 }` (with `color_stop : Rgba, F32 -> GradientStop` and `token_stop : Advanced.Token, F32 -> GradientStop` helpers — one clean `Gradient` type, updating existing `Primitive.roc` gradient tests in the same commit rather than duplicating `LinearToken`/`RadialToken` variants!).
   - Extend `HoverStyle`: `fill : [Keep, Color(Rgba), Token(Str)] ?? Keep`, `stroke : [Keep, Color(Rgba), Token(Str)] ?? Keep`.

---

### 2.6 Coordinate-Anchored Overlays (`overlay-anchor-rect`, Extended Placements)

#### Wire Contract
Add two optional attributes to any `overlay-kind` root element (`FluentOverlays.roc`) and four new `overlay-placement` wire words:

| Attribute / Value | Wire Grammar | Default | Semantics |
|---|---|---|---|
| `overlay-anchor-rect` | `"<x>,<y>,<w>,<h>"` (4 finite DIP floats, `w >= 0`, `h >= 0`) | Absent (use parent element rect) | Virtual anchor box in DIPs. `w == 0, h == 0` represents a point anchor (e.g., crosshair position on a line chart). |
| `overlay-anchor-space` | `"parent"` \| `"window"` | `"parent"` | `"parent"`: `(x, y)` is relative to the nearest non-empty parent element's layout origin (e.g., the `prim-canvas` box). `"window"`: `(x, y)` is relative to the owner window's client origin. |
| `overlay-placement` (extended) | Canonical 12-anchor set: `"top-start"`, `"top"`, `"top-end"`, `"bottom-start"`, `"bottom"`, `"bottom-end"`, `"left-start"`, `"left"`, `"right-start"`, `"right"`, `"cursor"`, `"center"` | Unchanged per kind | Single canonical spelling per placement (no redundant `"top-center"`/`"bottom-center"` aliases). Enables chart tooltips to sit cleanly around a hovered mark without occluding the active data point. |
| `overlay-gap-dip` | Optional non-negative integer DIPs (e.g. `"8"`) | Kind default (`tooltip`: 20/12/44, `flyout`: 4) | Allows chart crosshair tooltips to sit close (`8` DIPs) to the active mark or crosshair dot instead of the 20 DIP mouse-cursor clearance used for button tooltips. |

#### Exact Rust Changes
1. **`host/src/scene/overlay.rs`:**
   - Extend `OverlayPlacement`:
     ```rust
     pub(crate) enum OverlayPlacement {
         BottomStart,
         Bottom,
         BottomEnd,
         TopStart,
         Top,
         TopEnd,
         LeftStart,
         RightStart,
         Cursor,
         CenterInOwner,
     }
     ```
   - Update `place_overlay_rect`:
     - Vertical group (`TopStart | Top | TopEnd | BottomStart | Bottom | BottomEnd`):
       - `prefer_below = matches!(placement, BottomStart | Bottom | BottomEnd)`
       - Horizontal alignment:
         - `BottomStart | TopStart => anchor.left`
         - `Bottom | Top => anchor.left + (anchor.width() - w) / 2`
         - `BottomEnd | TopEnd => anchor.right - w`
     - Horizontal group (`LeftStart | RightStart`):
       - `RightStart`: right first, flip to left if overflow (existing).
       - `LeftStart`: left first (`anchor.left - gap - w`), flip to right (`anchor.right + gap`) if overflow, vertical top-align with bottom-align fallback.
2. **`host/src/scene/overlay_bridge.rs`:**
   - Extend `parse_overlay_placement` with `"top-start"`, `"top-center"`, `"top-end"`, `"bottom-center"`, `"bottom-end"`, `"left-start"`.
   - Add `pub(crate) gap_dip_override: Option<i32>` to `WireOverlaySpec` (parsed from `"overlay-gap-dip"`, clamped to `0..=64`), applied in `placement_metrics_for`.
   - **60 FPS Reposition Fast Path:** In `OverlayBridge::sync_from_wire`, when an existing open overlay (`existing_id`) has only its `overlay-anchor-rect` or text content changed (same `kind`, `modal`, `parent`), `OverlayBridge` already reuses the live `RocSceneOverlay` HWND and calls `self.stack.reposition(...)` — zero HWND creation/destruction, preserving Fluent Acrylic composition seamlessly!
3. **`host/src/view/sync.rs`:**
   - Update `resolve_overlay_anchor_rect(tree, key, scene_host)` (lines 1073–1106):
     - Before returning `h.node_screen_rect(anchor_key)`, check `node.attr("overlay-anchor-rect")`.
     - If present and valid `[x, y, w, h]` (finite, `w >= 0`, `h >= 0`):
       - Determine base screen origin:
         - If `overlay-anchor-space == Some("window")`: convert client `(0, 0)` via `ClientToScreen(owner_hwnd, &mut origin)`.
         - Else (`"parent"`, default): take `(base.left, base.top)` from `h.node_screen_rect(anchor_key)` (the parent `prim-canvas` or wrapper).
       - Scale `(x, y, w, h)` by `scale = h.scale()` (`dpi / 96.0`) and return:
         ```rust
         Some(RECT {
             left: origin_x + (x * scale).round() as i32,
             top: origin_y + (y * scale).round() as i32,
             right: origin_x + ((x + w) * scale).round() as i32,
             bottom: origin_y + ((y + h) * scale).round() as i32,
         })
         ```
     - Note: allow `w == 0` or `h == 0` (point anchor) without rejecting as empty in `resolve_anchor_rect` (only `None` falls back to owner window).
4. **Roc `platform/FluentOverlays.roc` & `platform/Ui.roc`:**
   - Extend `FluentOverlays.Placement` with `TopStart`, `TopEnd`, `BottomEnd`, `LeftStart`.
   - Add `AnchorRect := { x : F32, y : F32, w : F32 ?? 0.0, h : F32 ?? 0.0 }.{ is_eq : _ }` and `AnchorSpace : [ParentSpace, WindowSpace]`.
   - Add `FluentOverlays.hosted_anchored_tooltip` (non-focusable, `WS_EX_TRANSPARENT` click-through, Fluent Acrylic, accepts arbitrary `Elem(ctx)` body for multi-series color-swatch crosshair tables!) and `FluentOverlays.hosted_anchored_flyout` (focusable, light-dismiss on click outside, for clicking a chart mark to open a drill-down popover).
   - Expose ergonomic `Ui.anchored_tooltip` and `Ui.anchored_flyout` in `platform/Ui.roc`.

---

### 2.7 Raster Export (`Canvas.export_png`), Clipboard Image Copy (`CF_DIBV5`), and Pure-Roc SVG Export

#### Zero-Dependency Host Pipeline

```mermaid
flowchart LR
    Req["Roc Ask: Canvas.export_png / Clipboard.copy_canvas"] --> Lookup["SceneHost: locate prim-canvas by reference"]
    Lookup --> Render["Isolated SceneRenderer (vello_cpu) at 1x..4x + optional bg"]
    Render --> Unpremul["Unpremultiply RGBA8 to Straight BGRA8"]
    Unpremul --> WIC["WIC CLSID_WICPngEncoder (in-memory PNG bytes)"]
    Unpremul --> DIB["Bottom-Up BITMAPV5HEADER (CF_DIBV5, BI_BITFIELDS)"]
    WIC --> OutPng["Answer tag 89: PNG bytes"]
    DIB --> Clip["Win32 Clipboard (CF_DIBV5 + registered PNG)"]
    WIC --> Clip
```

#### Exact Pixel Math & Win32 Compliance
1. **Isolated Off-Screen Subtree Raster (`host-scene`):**
   - Add `Scene::render_node_rgba(&mut self, node: NodeId, scale: f32, bg: Option<Color>, include_screen_layers: bool) -> Result<RenderedFrame, ExportError>` in `host/crates/host-scene/src/render.rs`.
   - Computes target pixel size: `w_px = (content.width() * f64::from(scale)).round() as u32`, `h_px = (content.height() * f64::from(scale)).round() as u32`.
   - Caps at `MAX_EXPORT_DIM = 8192` and `MAX_EXPORT_PIXELS = 33_554_432` (32 megapixels = 128 MiB raw, well under budget; returns `TooLarge` otherwise).
   - Runs in a dedicated `SceneRenderer::new(w_px as u16, h_px as u16)` without mutating the on-screen retained `pixmap` or `LayerCaches`.
   - Paints optional solid `bg`, then `paint_canvas_layers` with `transform = Affine::scale(f64::from(scale)) * Affine::translate((-content.x0, -content.y0))` and `use_cache = false` (ensuring crisp full-resolution vectors at 2×/3× HiDPI even if the on-screen cache was at 1×!).
   - Excludes the transient keyboard focus ring and hover preview unless requested, producing publication-clean exports.
2. **Unpremultiply RGBA8 → Straight BGRA8:**
   - For each `[r, g, b, a]`:
     - If `a == 0`: `[0, 0, 0, 0]`.
     - If `a == 255`: `[b, g, r, 255]`.
     - Else: `unp(c) = ((u32::from(c) * 255 + u32::from(a) / 2) / u32::from(a)).min(255) as u8`, output `[unp(b), unp(g), unp(r), a]`.
3. **WIC PNG Encoding (`host/src/raster/encode.rs`):**
   - Uses `windows::Win32::Graphics::Imaging::{CoCreateInstance, CLSID_WICImagingFactory, CLSID_WICPngEncoder, GUID_WICPixelFormat32bppBGRA, IWICImagingFactory, IWICBitmapEncoder}` + `CreateStreamOnHGlobal` (already in `windows` crate).
   - Runs off the UI thread on the host worker pool (after snapshotting pixels on UI thread, or encoding in < 15 ms).
   - Writes straight `GUID_WICPixelFormat32bppBGRA`, commits frame + encoder, reads exact PNG bytes from HGLOBAL stream.
   - Zero new crates, zero new DLLs (`windowscodecs.dll` is already loaded by `decode_wic_extra_asset`).
4. **Windows Clipboard Dual-Format Image Copy (`host/src/clipboard/mod.rs`):**
   - `clipboard::write_image(window: HWND, width: u32, height: u32, straight_bgra: &[u8], png_bytes: &[u8]) -> Option<()>`:
     - Builds a `BITMAPV5HEADER` (`bV5Size = 124`, `bV5Width = width as i32`, `bV5Height = height as i32` **positive / bottom-up** for universal Win32 compatibility, `bV5Planes = 1`, `bV5BitCount = 32`, `bV5Compression = BI_BITFIELDS`, `bV5RedMask = 0x00FF0000`, `bV5GreenMask = 0x0000FF00`, `bV5BlueMask = 0x000000FF`, `bV5AlphaMask = 0xFF000000`, `bV5CSType = LCS_sRGB`) followed by bottom-up BGRA scanlines.
     - Opens clipboard on UI thread, calls `EmptyClipboard()`, sets **both**:
       1. `SetClipboardData(CF_DIBV5, dib_hglobal)` (works in Paint, Word, PowerPoint, Outlook, Snipping Tool).
       2. `SetClipboardData(RegisterClipboardFormatW(w!("PNG")), png_hglobal)` (lossless alpha preservation in Slack, Teams, Figma, browsers, VS Code).
     - Enforces the exact same user-gesture / clipboard-authority policy as `Clipboard.text` (`kind 19`).

#### Exact Service Wire Protocol (Collision-Free IDs)
| Service | Kind | Answer Tags | Payload Layout |
|---|---|---|---|
| `Canvas.export_png` | `122` | Ok: `89`, Err: `90` | **Req:** `ref_name: str`, `scale: f32`, `bg_rgba: u32` (`0` = transparent), `include_screen_layers: u8` (`0`/`1`). **Ok (89):** `[0]` + PNG bytes (max 32 MiB). **Err (90):** `[1=NotFound, 2=EmptyBounds, 3=TooLarge, 4=EncodeFailed, 5=Unavailable, 6=Refused]`. |
| `Clipboard.copy_canvas` / `Clipboard.image_png` | `123` | Ok: `91`, Err: `92` | **Req:** `mode: u8` (`0` = canvas ref `[ref_name: str, scale: f32, bg_rgba: u32, include_screen: u8]`, `1` = raw PNG bytes `[len: u32, bytes]`). **Ok (91):** `[]`. **Err (92):** `[1=NotAllowed, 2=Unavailable, 3=TooLarge, 4=InvalidImage, 5=NotFound]`. |
| `System.locale_info` | `64` | Ok: `88` | **Req:** `[]`. **Ans (88):** `[0]` + 12 length-prefixed UTF-8 strings from `GetLocaleInfoEx`, or `[1=Unavailable, 2=Refused, 5=TimedOut]`. |

#### Roc APIs
```roc
## In platform/Ui.roc (or Canvas namespace re-exported via Win.Ui):
ExportPngProps := {
	reference : Str,
	scale : F32 ?? 2.0,
	background : [Transparent, Solid(Rgba)] ?? Transparent,
	include_screen_layers : Bool ?? Bool.True,
}

ExportPngError : [NotFound, EmptyBounds, TooLarge, EncodeFailed, Unavailable, Refused]

export_canvas_png : ExportPngProps -> Engine.Ask(List(U8), ExportPngError)

## In platform/Clipboard.roc:
ImageCopyError : [NotAllowed, Unavailable, TooLarge, InvalidImage, NotFound, Refused]

copy_canvas_image : Ui.ExportPngProps -> Engine.Ask({}, ImageCopyError)
copy_png_bytes : List(U8) -> Engine.Ask({}, ImageCopyError)
```
Plus an explicit gesture-authorized `Ui.copy_canvas_button` control (mirroring `Ui.copy_button` in `platform/Ui.roc:549`) so clipboard image copy works cleanly without ambient clipboard privilege.

---

## 3. Complete Pure-Roc Platform Module Designs

All three new modules (`platform/Format.roc`, `platform/ChartCore.roc`, `platform/Charts.roc`) are exposed in `platform/main.roc`:
```roc
exposes [ChartCore, Charts, Clipboard, Cmd, Engine, Features, Files, Format, Layout, System, Tcp, Ui, Win, Wire, Worker]
```
and re-exported in `platform/Win.roc` (`Win.Format`, `Win.ChartCore`, `Win.Charts`).

Every signature strictly follows the `roc-native-windows` Roc Style Guide:
- Closed tag unions for enums and errors.
- Nominal `:=` prop records with `??` defaults and `.{ is_eq : _ }` where equality is meaningful.
- Opaque `::` types for validated domain objects (`Scale`, `ChartPalette`, `VectorScene`).
- Structured `Try(a, ErrTag)` returns (never panicking on NaN, empty lists, or degenerate ranges).
- `##`-documented `expect` blocks covering every public function and edge case.

---

### 3.1 `System.LocaleInfo` & `Format` Module (`platform/Format.roc`)

#### Host `System.LocaleInfo` (`platform/System.roc` + `host/src/effects/system.rs`)
Queries Windows `GetLocaleInfoEx(NULL, ...)` once (using existing `host/src/win32/locale.rs`):

```roc
## In platform/System.roc:
CurrencyPlacement : [PrefixTight, SuffixTight, PrefixSpace, SuffixSpace]

LocaleInfo := {
	bcp47 : Str,
	decimal_sep : Str,
	group_sep : Str,
	group_sizes : List(U8), # e.g. [3] for 1,234,567; [3, 2] for Indian 12,34,567
	negative_sign : Str,
	percent_symbol : Str,
	currency_symbol : Str,
	currency_placement : CurrencyPlacement,
	short_date_pattern : Str,
	time_24h : Bool,
	list_sep : Str,
}.{
	is_eq : _
}

## Read Windows' user locale formatting rules once (service kind 64, tag 88).
## Pass the resulting LocaleInfo into pure Format functions for synchronous formatting.
locale_info : {} -> Engine.Ask(LocaleInfo, RegionalFailure)
```

#### `Format.roc` Public API

```roc
import System

## Synchronous, pure, locale-aware formatting for numbers, currencies, compact SI
## quantities, deltas, durations, civil dates/times, and CSV/TSV export.
Format := [].{

	LocaleInfo : System.LocaleInfo

	## Built-in deterministic presets (usable without waiting for System.locale_info,
	## and in headless tests / golden screenshots).
	en_us : LocaleInfo
	en_gb : LocaleInfo
	en_au : LocaleInfo
	de_de : LocaleInfo
	fr_fr : LocaleInfo
	ja_jp : LocaleInfo
	iso : LocaleInfo

	SignDisplay : [AutoSign, AlwaysSign, ExceptZeroSign, NeverSign]
	MinusGlyph : [AsciiHyphen, UnicodeMinus] # "-" vs "−" (U+2212)
	RoundingMode : [HalfEven, HalfUp, Truncate]
	CompactBase : [DecimalSi, FinancialShort] # K/M/G/T vs K/M/B/T
	CurrencyNegative : [SignPrefix, AccountingParens] # "-$12.30" vs "($12.30)"
	ByteUnitBase : [BinaryIec, DecimalSi] # KiB/MiB/GiB vs KB/MB/GB
	TimeTickUnit : [Millisecond, Second, Minute, Hour, Day, Month, Quarter, Year]

	NumberProps := {
		locale : LocaleInfo ?? Format.en_us,
		min_decimals : U8 ?? 0,
		max_decimals : U8 ?? 2,
		grouping : Bool ?? Bool.True,
		sign : SignDisplay ?? AutoSign,
		minus : MinusGlyph ?? AsciiHyphen,
		rounding : RoundingMode ?? HalfEven,
		non_finite : Str ?? "—",
	}.{ is_eq : _ }

	IntProps := {
		locale : LocaleInfo ?? Format.en_us,
		grouping : Bool ?? Bool.True,
		sign : SignDisplay ?? AutoSign,
		minus : MinusGlyph ?? AsciiHyphen,
	}.{ is_eq : _ }

	CompactProps := {
		locale : LocaleInfo ?? Format.en_us,
		sig_digits : U8 ?? 3,
		max_decimals : U8 ?? 1,
		base : CompactBase ?? FinancialShort,
		sign : SignDisplay ?? AutoSign,
		minus : MinusGlyph ?? AsciiHyphen,
		prefix : Str ?? "",
		suffix : Str ?? "",
	}.{ is_eq : _ }

	CurrencyProps := {
		locale : LocaleInfo ?? Format.en_us,
		symbol : [LocaleSymbol, CustomSymbol(Str)] ?? LocaleSymbol,
		decimals : U8 ?? 2,
		compact : Bool ?? Bool.False,
		negative : CurrencyNegative ?? SignPrefix,
		sign : SignDisplay ?? AutoSign,
		minus : MinusGlyph ?? AsciiHyphen,
	}.{ is_eq : _ }

	PercentProps := {
		locale : LocaleInfo ?? Format.en_us,
		decimals : U8 ?? 1,
		scale : [UnitInterval, AlreadyPercent] ?? UnitInterval, # 0.124 -> "12.4%" vs 12.4 -> "12.4%"
		sign : SignDisplay ?? AutoSign,
		minus : MinusGlyph ?? AsciiHyphen,
	}.{ is_eq : _ }

	DeltaProps := {
		locale : LocaleInfo ?? Format.en_us,
		kind : [DeltaNumber, DeltaPercent, DeltaCurrency(Str)] ?? DeltaPercent,
		decimals : U8 ?? 1,
		minus : MinusGlyph ?? UnicodeMinus,
		zero_text : Str ?? "0.0%",
	}.{ is_eq : _ }

	BytesProps := {
		locale : LocaleInfo ?? Format.en_us,
		base : ByteUnitBase ?? BinaryIec,
		decimals : U8 ?? 1,
	}.{ is_eq : _ }

	DurationProps := {
		max_parts : U8 ?? 2,
		style : [CompactDuration, ClockDuration] ?? CompactDuration, # "2h 14m" vs "02:14:00"
	}.{ is_eq : _ }

	RelativeTimeProps := {
		style : [ShortRelative, LongRelative] ?? ShortRelative, # "5m ago" vs "5 minutes ago"
	}.{ is_eq : _ }

	CsvProps := {
		delimiter : [Comma, Tab, LocaleListSep(LocaleInfo), CustomDelimiter(Str)] ?? Comma,
		line_ending : [Lf, CrLf] ?? CrLf,
		excel_formula_guard : Bool ?? Bool.False, # prefixes leading =, +, -, @ with '
	}.{ is_eq : _ }

	## Core formatters (all pure, total, synchronous).
	number : F64, NumberProps -> Str
	integer : I64, IntProps -> Str
	compact : F64, CompactProps -> Str
	currency : F64, CurrencyProps -> Str
	percent : F64, PercentProps -> Str
	delta : F64, DeltaProps -> Str
	bytes : U64, BytesProps -> Str
	duration_ms : I64, DurationProps -> Str
	relative_time_ms : { now_ms : I64, target_ms : I64 }, RelativeTimeProps -> Str

	## Pure civil calendar conversion (Howard Hinnant O(1) civil_from_days)
	## for synchronous time-axis ticks and tooltip timestamps with 0 async calls.
	CivilDateTime := {
		year : I32,
		month : U8,
		day : U8,
		hour : U8,
		minute : U8,
		second : U8,
		millisecond : U16,
	}.{ is_eq : _ }

	utc_from_unix_ms : I64 -> CivilDateTime
	unix_ms_from_utc : CivilDateTime -> I64
	time_tick : I64, TimeTickUnit, { offset_minutes : I32 ?? 0, locale : LocaleInfo ?? Format.en_us } -> Str
	date_iso : I64, { offset_minutes : I32 ?? 0 } -> Str

	## RFC 4180 CSV / TSV table serialization.
	csv_row : List(Str), CsvProps -> Str
	csv_table : List(Str), List(List(Str)), CsvProps -> Str
	tsv_table : List(Str), List(List(Str)) -> Str
}
```

#### Representative `expect` Specifications for `Format`
```roc
## Compact formatting produces human-readable financial/SI suffixes with locale decimal separators.
expect Format.compact(1_240.0, {}) == "1.2K"
	and Format.compact(4_520_000.0, { prefix: "$" }) == "$4.5M"
	and Format.compact(-820.0, {}) == "-820"
	and Format.compact(1_240.0, { locale: Format.de_de }) == "1,2K"

## Currency supports locale placement, grouping, compact mode, and accounting parentheses.
expect Format.currency(1234.5, {}) == "$1,234.50"
	and Format.currency(-1234.5, { negative: AccountingParens }) == "($1,234.50)"
	and Format.currency(4_500_000.0, { compact: Bool.True }) == "$4.5M"
	and Format.currency(1234.5, { locale: Format.de_de }) == "1.234,50 €"

## Signed delta always displays explicit + or Unicode minus and preserves neutral zero.
expect Format.delta(0.124, {}) == "+12.4%"
	and Format.delta(-0.032, {}) == "−3.2%"
	and Format.delta(0.0, {}) == "0.0%"

## Pure Hinnant UTC conversion round-trips across Unix epoch, leap day 2000-02-29, and 2026.
expect {
	leap = Format.CivilDateTime.{ year: 2000, month: 2, day: 29, hour: 12, minute: 30, second: 0, millisecond: 0 }
	Format.utc_from_unix_ms(Format.unix_ms_from_utc(leap)) == leap
		and Format.date_iso(0, {}) == "1970-01-01"
}

## RFC 4180 CSV quoting handles embedded commas, quotes, newlines, and optional formula guard.
expect Format.csv_row(["North, East", "12\" pipe", "=SUM(A1)"], { excel_formula_guard: Bool.True })
	== "\"North, East\",\"12\"\" pipe\",\"'=SUM(A1)\""
```

---

### 3.2 `ChartCore` Module (`platform/ChartCore.roc`)

`ChartCore` provides the reusable analytical math, layout, geometry, interaction state machines, vector IR, and SVG emitter shared by all charts and external packages (`roc-graph-layout`, `roc-pdf`).

#### 3.2.1 Scales & Nice Ticks

```roc
## Domain/range scale errors.
ScaleError : [InvalidDomain, NonPositiveLogDomain, EmptyCategories, DegenerateRange]

## Scale configuration variants.
ScaleSpec : [
	LinearScale({ min : F64, max : F64, clamp : Bool ?? Bool.False }),
	LogScale({ min : F64, max : F64, base : F64 ?? 10.0, clamp : Bool ?? Bool.False }),
	SymLogScale({ min : F64, max : F64, linear_threshold : F64 ?? 1.0, clamp : Bool ?? Bool.False }),
	TimeScale({ start_ms : I64, end_ms : I64, offset_minutes : I32 ?? 0, clamp : Bool ?? Bool.False }),
	BandScale({ categories : List(Str), padding_inner : F64 ?? 0.2, padding_outer : F64 ?? 0.1, align : F64 ?? 0.5 }),
	QuantizeScale({ min : F64, max : F64, bins : U64 }),
	ThresholdScale({ thresholds : List(F64) }),
	DivergingScale({ min : F64, mid : F64, max : F64 }),
]

## Opaque validated scale mapping a domain onto an output range [r0, r1].
Scale :: ScaleInternal.{
	is_eq : _

	build : ScaleSpec, (F64, F64) -> Try(Scale, ScaleError)
	forward : Scale, F64 -> F64
	forward_category : Scale, Str -> Try(F64, [UnknownCategory])
	invert : Scale, F64 -> Try(F64, [NotInvertible])
	bandwidth : Scale -> F64
	step : Scale -> F64
	nice : Scale, U64 -> Scale
	domain_bounds : Scale -> (F64, F64)
	range_bounds : Scale -> (F64, F64)
	ticks : Scale, U64 -> List(Tick)
	bucket_index : Scale, F64 -> U64 # for Quantize / Threshold / Diverging
}

Tick := {
	value : F64,
	position : F32,
	label : Str,
	is_major : Bool ?? Bool.True,
}.{ is_eq : _ }
```

**Tick Algorithm (Zero Ambiguity):**
- **Linear:** Extended Wilkinson / Heckbert step selection over candidate step factors `Q = [1.0, 2.0, 2.5, 5.0, 10.0]` with `nice_step = q * 10^floor(log10(raw_step))`. Chooses the candidate minimizing `|actual_ticks - target_count|` while respecting `[min_tick_spacing_dip]` (default 56 DIPs X, 32 DIPs Y). Handles zero-span (`min == max`) by expanding symmetrically `[v - 1, v + 1]` (or `[0, 1]` when `v == 0`).
- **Log:** Emits integer powers `base^k` across `[floor(log_base(min)), ceil(log_base(max))]`; when span ≤ 2 decades, adds `2 * base^k` and `5 * base^k` sub-ticks.
- **Time:** Selects the coarsest calendar interval from `[1s, 5s, 15s, 30s, 1m, 5m, 15m, 30m, 1h, 3h, 6h, 12h, 1d, 7d, 1mo, 3mo, 1y, 5y, 10y]` such that `span / interval <= target_count`, aligns ticks to calendar boundaries in `offset_minutes`, and formats each tick via `Format.time_tick` using the chosen `TimeTickUnit`.
- **Band:** Returns one `Tick` per category centered at `band_start + bandwidth / 2.0` (with automatic stride thinning when `categories.len() * min_label_dip > plot_span`).

#### 3.2.2 Auto-Binning & Decimation

```roc
Point2 := { x : F64, y : F64 }.{ is_eq : _ }

BinRule : [FreedmanDiaconis, Scott, Sturges, FixedCount(U64), FixedWidth(F64)]

Bin := {
	x0 : F64,
	x1 : F64,
	count : U64,
	density : F64,
}.{ is_eq : _ }

BinProps := {
	rule : BinRule ?? FreedmanDiaconis,
	domain : [AutoDomain, Domain(F64, F64)] ?? AutoDomain,
	max_bins : U64 ?? 200,
}.{ is_eq : _ }

## Auto-bin finite values using Freedman-Diaconis (2 * IQR * n^(-1/3)),
## Scott (3.49 * sigma * n^(-1/3)), Sturges (ceil(log2(n)) + 1), or fixed rules.
## Falls back cleanly to Sturges if IQR == 0 or sigma == 0.
histogram_bins : List(F64), BinProps -> List(Bin)

DecimateMode : [Lttb, MinMax]

## Largest-Triangle-Three-Buckets decimation preserving smooth curve shape.
## Always preserves first and last points; returns input unchanged if len <= target.
decimate_lttb : List(Point2), U64 -> List(Point2)

## Min-Max decimation emitting up to 2 points per bucket (min and max in original
## X order) so narrow spikes/outliers never vanish at any zoom level.
decimate_min_max : List(Point2), U64 -> List(Point2)

## Binary-search a sorted-by-X series to [x_min, x_max] (with 1-sample guard on
## each side so clipped line segments enter/exit cleanly) and decimate to target.
decimate_visible : List(Point2), F64, F64, U64, DecimateMode -> List(Point2)
```

#### 3.2.3 PlotFrame, Margins & Axis Layer Builders

```roc
Margins := { top : F32 ?? 16.0, right : F32 ?? 16.0, bottom : F32 ?? 36.0, left : F32 ?? 52.0 }.{ is_eq : _ }

PlotRect := { x : F32, y : F32, w : F32, h : F32 }.{ is_eq : _ }

AxisPlacement : [BottomAxis, TopAxis, LeftAxis, RightAxis]

AxisSpec := {
	placement : AxisPlacement,
	title : Str ?? "",
	tick_count : U64 ?? 6,
	show_gridlines : Bool ?? Bool.True,
	show_domain_line : Bool ?? Bool.True,
	show_tick_marks : Bool ?? Bool.True,
	label_rotation_deg : F32 ?? 0.0,
	format_value : [AutoFormat, CustomFormat(F64 -> Str)] ?? AutoFormat,
}

PlotFrame := {
	width : F32,
	height : F32,
	margins : Margins,
	plot : PlotRect,
}.{
	is_eq : _

	## Build a PlotFrame, automatically widening left/right/bottom margins
	## when formatted tick strings or rotated labels require extra room.
	compute : { width : F32, height : F32, margins : Margins ?? {}, y_tick_labels : List(Str) ?? [], x_angle_deg : F32 ?? 0.0, has_x_title : Bool ?? Bool.False, has_y_title : Bool ?? Bool.False } -> PlotFrame

	## Convert PlotRect to a Primitive.LayerClip for clipping all data layers.
	clip : PlotFrame -> Ui.LayerClip

	## Screen-space gridlines, axis lines, tick marks, and tabular tick labels
	## styled with @viz.gridline, @viz.axis, @viz.label, and @viz.title tokens
	## (re-themes in 0 Roc turns).
	axis_layers : PlotFrame, AxisSpec, Signal(ctx, List(Tick)) -> List(Ui.CanvasLayer(ctx))
}
```

#### 3.2.4 Analytical Geometry Helpers

```roc
CurveKind : [LinearCurve, MonotoneX, StepBefore, StepAfter, StepMiddle]

## Closed circular sector (pie slice) centered at (cx, cy), angles in radians clockwise from 12 o'clock.
pie_wedge : { cx : F32, cy : F32, r : F32, start_rad : F32, end_rad : F32 } -> List(Geometry.PathEl)

## Closed annular sector (donut slice) with optional pad_angle and rounded corners.
donut_arc : {
	cx : F32,
	cy : F32,
	inner_r : F32,
	outer_r : F32,
	start_rad : F32,
	end_rad : F32,
	pad_angle : F32 ?? 0.0,
	corner_radius : F32 ?? 0.0,
} -> List(Geometry.PathEl)

## Closed polygon between (x, y1) and baseline (x, y0), splitting into separate
## subpaths whenever y0 or y1 is non-finite (missing data gaps).
area_polygon : List({ x : F32, y0 : F32, y1 : F32 }), CurveKind -> List(Geometry.PathEl)

## Fritsch-Carlson monotone cubic Hermite spline through sorted-by-X points.
## Guarantees zero overshoot past local minima/maxima (matches D3 curveMonotoneX).
monotone_curve : List({ x : F32, y : F32 }) -> List(Geometry.PathEl)

## Open polyline with step interpolation.
step_curve : List({ x : F32, y : F32 }), [Before, After, Middle] -> List(Geometry.PathEl)

## Filled triangular arrowhead at tip (x, y) pointing along angle_rad (useful for
## annotations, Gantt dependencies, and roc-graph-layout directed edges).
arrow_head : { tip_x : F32, tip_y : F32, angle_rad : F32, length : F32 ?? 8.0, half_width : F32 ?? 4.0 } -> List(Geometry.PathEl)

## Prebuilt scatter/legend marker geometries centered at (0, 0) within unit box [-0.5..0.5].
MarkerShape : [CircleMarker, SquareMarker, DiamondMarker, TriangleUpMarker, TriangleDownMarker, CrossMarker]
marker_geometry : MarkerShape -> Geometry.Geometry
```

#### 3.2.5 Shared Reactive `Crosshair`, `Brush`, and `SeriesVisibility` State Machines

```roc
## Shared crosshair state — bind one Engine.cell(CrosshairState) across multiple
## vertically stacked charts for Grafana-style synchronized crosshair scrubbing.
CrosshairPoint := {
	x_world : F64,
	y_world : F64,
	x_dip : F32,
	y_dip : F32,
	snapped_x : F64,
	snapped_index : U64,
}.{ is_eq : _ }

CrosshairState : [NoCrosshair, ActiveCrosshair(CrosshairPoint)]

## O(log N) binary search snapping a hovered world X to the nearest sorted datum.
snap_nearest_x : List(F64), F64 -> Try({ index : U64, x : F64 }, [Empty])

## Screen-space hairline + snapped active-point ring layers (0 LayerCaches invalidation).
crosshair_layers : PlotFrame, Signal(ctx, CrosshairState), Signal(ctx, List({ y_dip : F32, token : Str })) -> List(Ui.CanvasLayer(ctx))

## Compute the AnchorRect for a FluentOverlays.anchored_tooltip tracking the crosshair.
crosshair_anchor : PlotFrame, CrosshairState -> [NoAnchor, Anchor(Ui.AnchorRect)]

## Brush selection state machine.
BrushRange := {
	axis : Ui.BrushAxis,
	x0 : F64,
	x1 : F64,
	y0 : F64,
	y1 : F64,
}.{ is_eq : _ }

BrushSelection : [NoBrush, Brushing(BrushRange), Brushed(BrushRange)]

step_brush : BrushSelection, Ui.BrushEvent -> BrushSelection

## Convert a committed X or XY brush range directly into a target Ui.Viewport
## so brush-to-zoom animates smoothly via ViewportMotion.
viewport_for_brush : BrushRange, Geometry.WorldRect, Ui.AxisLock -> Ui.Viewport

## Legend series visibility (click toggles one series; solo_series isolates one
## or restores all if already soloed).
SeriesVisibility := { hidden : Set(Str) }.{
	is_eq : _
	all_visible : SeriesVisibility
	is_visible : SeriesVisibility, Str -> Bool
	toggle : SeriesVisibility, Str -> SeriesVisibility
	solo : SeriesVisibility, Str, List(Str) -> SeriesVisibility
}
```

#### 3.2.6 Theme-Aware Palette & Redundant Encodings (WCAG 1.4.1)

```roc
## Series visual channel binding: color token + optional stroke dash + marker shape
## so series remain distinguishable under monochrome print and High Contrast.
SeriesChannel := {
	token : Str,           # e.g. "@viz.1"
	fallback_light : Ui.Rgba,
	fallback_dark : Ui.Rgba,
	dash : List(F32) ?? [],
	marker : MarkerShape ?? CircleMarker,
}.{ is_eq : _ }

## Eight default Fluent 2 Okabe-Ito channels (cycles cleanly past 8 with dash/marker variation).
series_channel : U64 -> SeriesChannel
```

#### 3.2.7 Pure-Roc `VectorScene` IR, SVG Exporter & `roc-pdf` Interop

Every `Charts` builder can emit both live `Ui.canvas` elements AND a pure, signal-free `ChartCore.VectorScene` value:

```roc
## Pure geometric scene IR with zero Engine/Ui coupling.
## Consumed directly by ChartCore.Svg.emit and external packages like roc-pdf.
VectorScene := {
	width : F32,
	height : F32,
	title : Str,
	description : Str,
	background : [NoBg, SolidBg(Ui.Rgba)] ?? NoBg,
	items : List(VectorItem),
}.{ is_eq : _ }

VectorPaint := {
	fill : [NoFill, SolidFill(Ui.Rgba), GradientFill(Ui.Gradient)] ?? NoFill,
	stroke : [NoStroke, SolidStroke({ color : Ui.Rgba, width : F32, dash : List(F32) ?? [], cap : Ui.StrokeCap ?? Butt, join : Ui.StrokeJoin ?? Miter })] ?? NoStroke,
	opacity : F32 ?? 1.0,
}.{ is_eq : _ }

VectorItem : [
	VRect({ x : F32, y : F32, w : F32, h : F32, radius : F32 ?? 0.0, paint : VectorPaint }),
	VPolyline({ points : List({ x : F32, y : F32 }), paint : VectorPaint }),
	VPath({ elements : List(Geometry.PathEl), fill_rule : Ui.FillRule ?? NonZero, paint : VectorPaint }),
	VCircle({ cx : F32, cy : F32, r : F32, paint : VectorPaint }),
	VText({
		x : F32,
		y : F32,
		text : Str,
		font_family : Str,
		font_size : F32,
		font_weight : U16 ?? 400,
		color : Ui.Rgba,
		anchor : Ui.LabelAnchor ?? Center,
		rotation_rad : F32 ?? 0.0,
	}),
	VClipGroup({ clip : PlotRect, children : List(VectorItem) }),
]

SvgOptions := {
	xml_declaration : Bool ?? Bool.True,
	include_aria : Bool ?? Bool.True,
	precision : U8 ?? 2,
}.{ is_eq : _ }

## Emit standalone, deterministic, WCAG-labelled SVG 1.1/2.0 markup.
emit_svg : VectorScene, SvgOptions -> Str
```

**`roc-pdf` Interop Pattern:** Because `VectorScene` uses only pure Roc records, `Geometry.PathEl`, sRGB `Ui.Rgba`, and `VClipGroup` (zero signals, zero Win32 handles), a `roc-pdf` adapter maps each `VectorItem` 1:1 to PDF operators (`VClipGroup` → `q x y w h re W n ... Q`, `VPath` → `m`/`l`/`c`/`h` + `f`/`f*`/`S`, `VRect` → `re`, `VText` → `BT /F1 sz Tf cm (...) Tj ET`) — allowing any dashboard chart to be embedded as crisp resolution-independent vectors directly into generated PDF invoices or executive reports!

---

### 3.3 `Charts` Module (`platform/Charts.roc`)

`Charts` composes `ChartCore`, `Format`, `Ui.canvas`, `Ui.canvas_data_table`, and `FluentOverlays` into drop-in Fluent 2 analytical components.

#### 3.3.1 Micro-Charts (Inline KPI Cards, DataGrid Cells, Status Readouts)

All micro-charts default to compact fixed dimensions, `ReadOnly` (lightweight `Image` a11y role with auto-generated trend summary when `description` is omitted), and `@viz.*` tokens:

| Function | Props Record | Visual Behavior |
|---|---|---|
| `Charts.sparkline` | `SparklineProps(ctx) := { values : Signal(ctx, List(F64)), width : Ui.Width ?? Fixed(96), height : U32 ?? 28, color_token : Str ?? "@viz.5", area_fill : Bool ?? Bool.True, show_last_dot : Bool ?? Bool.True, curve : ChartCore.CurveKind ?? LinearCurve, reference_value : [NoRef, Ref(F64)] ?? NoRef, description : Ui.GraphicDescription(ctx) ?? Decorative }` | Crisp 1.5 DIP line + optional vertical alpha gradient (`@viz.5*0.28` → `@viz.5*0.0`) + 3.5 DIP terminal dot. |
| `Charts.spark_bar` | `SparkBarProps(ctx) := { values : Signal(ctx, List(F64)), width : Ui.Width ?? Fixed(96), height : U32 ?? 28, color_token : Str ?? "@viz.5", highlight_max : Bool ?? Bool.False, gap_dip : F32 ?? 1.5, description : Ui.GraphicDescription(ctx) ?? Decorative }` | Vertical mini-bars with optional peak accenting. |
| `Charts.bullet_chart` | `BulletProps(ctx) := { value : Signal(ctx, F64), target : Signal(ctx, F64), ranges : List(F64), width : Ui.Width ?? Fill, height : U32 ?? 24, tone_token : Str ?? "@viz.5", label : Signal(ctx, Str) }` | Stephen Few bullet graph: 3 qualitative background bands (`@viz.seq.1..3`), actual value bar, and crisp 2 DIP target tick mark. |
| `Charts.mini_histogram` | `MiniHistogramProps(ctx) := { values : Signal(ctx, List(F64)), bins : U64 ?? 12, width : Ui.Width ?? Fixed(120), height : U32 ?? 32, color_token : Str ?? "@viz.5", description : Ui.GraphicDescription(ctx) ?? Decorative }` | Compact distribution preview built on `ChartCore.histogram_bins`. |
| `Charts.win_loss_bars` | `WinLossProps(ctx) := { values : Signal(ctx, List(F64)), width : Ui.Width ?? Fixed(96), height : U32 ?? 24, positive_token : Str ?? "@viz.positive", negative_token : Str ?? "@viz.negative", description : Ui.GraphicDescription(ctx) ?? Decorative }` | Equal-height bars above/below center zero baseline (`@viz.axis`). |

#### 3.3.2 Core Business & Analytical Charts (10 Chart Families)

Every core chart shares a consistent interaction, chrome, and escape-hatch contract:

```roc
## Shared interactive options across all 10 core charts.
ChartBehavior(ctx) := {
	tooltip : [NoTooltip, CrosshairTooltip, MarkTooltip] ?? CrosshairTooltip,
	zoom : [NoZoom, ZoomX({ min : F32 ?? 1.0, max : F32 ?? 64.0 }), ZoomXY({ min : F32 ?? 1.0, max : F32 ?? 64.0 })] ?? NoZoom,
	brush : [NoBrush, BrushX, BrushXY, ShiftBrushX, ShiftBrushXY] ?? NoBrush,
	viewport : [UncontrolledViewport, ControlledViewport({ value : Signal(ctx, Ui.Viewport), on_change : HandlerOf(ctx, Ui.Viewport) })] ?? UncontrolledViewport,
	crosshair : [LocalCrosshair, SharedCrosshair({ value : Signal(ctx, ChartCore.CrosshairState), on_change : HandlerOf(ctx, ChartCore.CrosshairState) })] ?? LocalCrosshair,
	on_brush : [NoHandler, Handle(HandlerOf(ctx, ChartCore.BrushRange))] ?? NoHandler,
	on_select_mark : [NoHandler, Handle(HandlerOf(ctx, { series : Str, index : U64 }))] ?? NoHandler,
	locale : Signal(ctx, Format.LocaleInfo) ?? Engine.const(Format.en_us),
	a11y_threshold : U32 ?? 500,
	reference : Str ?? "", # enables Canvas.export_png & Clipboard.copy_canvas
	test_id : Str ?? "",
}

## Escape hatch for injecting custom Ui.CanvasLayer(ctx) into any chart.
ExtraLayer(ctx) := {
	slot : [BelowData, AboveData, ScreenOverlay] ?? AboveData,
	layer : Ui.CanvasLayer(ctx),
}
```

| Chart Function | Key Props & Capabilities | Canvas Layers Generated |
|---|---|---|
| `Charts.line_chart` | `series : Signal(ctx, List(LineSeries))`, `x_scale : [NumericX, TimeX]`, `y_scale : [LinearY, LogY]`, `y2_series`, `curve : CurveKind`, `decimate : [AutoDecimate, FixedDecimate(DecimateMode), NoDecimate]`, `reference_lines`, `reference_bands`, `behavior`, `extra_layers` | Clip-scoped reference bands + decimated `Lines` (or `Shapes` for `MonotoneX`) + optional `Symbols` + screen axes/grid + crosshair + anchored Acrylic multi-series tooltip. |
| `Charts.area_chart` | `series`, `stack : [OverlapArea, StackedArea, NormalizedPercentArea]`, `gradient_fill : Bool ?? Bool.True`, `curve`, `behavior`, `extra_layers` | Clip-scoped `Shapes` (`area_polygon` with `@viz.N*0.32` → `@viz.N*0.02` token gradients) + top stroke `Lines` + screen axes + crosshair. |
| `Charts.bar_chart` | `categories`, `series`, `orientation : [VerticalBars, HorizontalBars]`, `layout : [GroupedBars, StackedBars, NormalizedBars]`, `corner_radius : F32 ?? 3.0`, `show_value_labels : Bool ?? Bool.False`, `behavior`, `extra_layers` | Clip-scoped `Rects` (`rect_radius`, per-series `@viz.N`, hover highlight) + optional tabular `Labels` + screen Band/Linear axes + mark tooltip. |
| `Charts.histogram` | `values : Signal(ctx, List(F64))`, `binning : ChartCore.BinProps`, `metric : [CountMetric, DensityMetric]`, `show_mean_line : Bool ?? Bool.False`, `behavior`, `extra_layers` | Clip-scoped contiguous `Rects` (1 DIP gutter) + optional mean reference line + screen axes + bin-range tooltip (`[x0, x1): count`). |
| `Charts.scatter_plot` / `Charts.bubble_chart` | `series : Signal(ctx, List(ScatterSeries))` (with optional per-point `size` and `label`), `size_range_dip : (F32, F32) ?? (4.0, 24.0)`, `show_trendline : Bool ?? Bool.False`, `behavior`, `extra_layers` | Clip-scoped `Symbols` (`marker_geometry` per series; binary slots 3/4/8 automatically engaged above 256 points for 100k+ points) + optional OLS regression `Lines` + optional `Labels` + brush selection. |
| `Charts.donut_chart` / `Charts.pie_chart` | `slices : Signal(ctx, List({ key : Str, label : Str, value : F64, token : Str ?? "" }))`, `inner_ratio : F32 ?? 0.62`, `pad_angle : F32 ?? 0.015`, `corner_radius : F32 ?? 3.0`, `center_kpi : [NoCenter, CenterKpi({ value : Signal(ctx, Str), caption : Signal(ctx, Str) })]`, `behavior` | `Shapes` built from `ChartCore.donut_arc` (`PickFill`, hover tint) + screen-space center KPI `Labels` + leader-line or legend + anchored tooltip. |
| `Charts.heatmap_matrix` | `x_labels`, `y_labels`, `cells : Signal(ctx, List(List(F64)))`, `ramp : [SequentialRamp, DivergingRamp(F64)]`, `show_cell_values : Bool ?? Bool.True`, `behavior` | `Rects` grid colored via `@viz.seq.1..5` or `@viz.div.1..5` + auto WCAG `FluentTokens.ink` tabular `Labels` (`NoCollide`) + cell tooltip. |
| `Charts.waterfall_chart` | `steps : Signal(ctx, List({ label : Str, kind : [Delta(F64), Subtotal, Total] }))`, `show_connectors : Bool ?? Bool.True`, `behavior` | Running-total `Rects` (`@viz.positive`, `@viz.negative`, `@viz.5` for totals) + dashed connector `Lines` + tabular value `Labels`. |
| `Charts.box_plot` | `groups : Signal(ctx, List({ label : Str, values : List(F64) }))` (computes Q1/median/Q3 & 1.5×IQR Tukey whiskers automatically), `show_outliers : Bool ?? Bool.True`, `behavior` | Whisker `Lines` + IQR `Rects` + median bar `Lines` + outlier `Symbols` + summary tooltip (Min/Q1/Med/Q3/Max/n). |
| `Charts.gantt_timeline` | `tasks : Signal(ctx, List({ id : U32, label : Str, start_ms : I64, end_ms : I64, progress : F32 ?? 0.0, group : U64 ?? 0, milestone : Bool ?? Bool.False }))`, `dependencies : List({ from_id : U32, to_id : U32 })`, `behavior` | Time X-axis + Band Y-axis + clip-scoped task `Rects` + progress overlay `Rects` + milestone diamond `Symbols` + dependency `Lines` with `arrow_head` `Shapes` + `ZoomX` pan/zoom. |

#### 3.3.3 Interactive Fluent Legend, `chart_card`, and Toggleable Data Table

```roc
LegendItem := {
	key : Str,
	label : Str,
	token : Str,
	marker : ChartCore.MarkerShape ?? SquareMarker,
	dash : List(F32) ?? [],
}.{ is_eq : _ }

LegendProps(ctx) := {
	items : Signal(ctx, List(LegendItem)),
	visibility : Signal(ctx, ChartCore.SeriesVisibility),
	on_toggle : HandlerOf(ctx, Str),
	on_solo : [NoHandler, Handle(HandlerOf(ctx, Str))] ?? NoHandler,
	orientation : [HorizontalWrap, VerticalList] ?? HorizontalWrap,
}

## Fluent 2 interactive legend: renders color/shape swatches, dims hidden series,
## toggles on click/Space/Enter, and solos on Shift+Click or double-click.
legend : LegendProps(ctx) -> Elem(ctx)

## Complete dashboard chart frame: title, subtitle, compact toolbar (Reset Zoom,
## Toggle Data Table [Alt+T], Copy PNG, Export SVG), chart slot, optional legend,
## and animated/toggleable Ui.canvas_data_table built from the same columns.
ChartCardProps(ctx) := {
	title : Signal(ctx, Str),
	subtitle : Signal(ctx, Str) ?? Engine.const(""),
	canvas_reference : Str ?? "",
	can_reset_zoom : Signal(ctx, Bool) ?? Engine.const(Bool.False),
	on_reset_zoom : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
	on_export_svg : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,
	data_table : [NoDataTable, DataTable(Ui.CanvasDataTableProps(ctx))] ?? NoDataTable,
	legend : [NoLegend, Legend(Elem(ctx))] ?? NoLegend,
}

chart_card : ChartCardProps(ctx), Elem(ctx) -> Elem(ctx)
```

#### 3.3.4 Custom `CanvasLayer` Escape Hatch & `roc-graph-layout` Interop

`Charts.custom_plot` exposes the plot frame, axes, brush, crosshair, and anchored Fluent tooltip/flyout chrome around arbitrary caller-supplied `List(Ui.CanvasLayer(ctx))`:

```roc
## External package interop example: rendering a pure-Roc `roc-graph-layout`
## Sugiyama / Force-Directed layout directly onto `Ui.canvas` + FluentOverlays.
##
## `roc-graph-layout` stays 100% pure Roc with zero dependency on `roc-native-windows`:
##   GraphLayout.Result : {
##       bounds : { x : F32, y : F32, w : F32, h : F32 },
##       nodes  : List({ id : U32, x : F32, y : F32, w : F32, h : F32, label : Str, group : U64 }),
##       edges  : List({ id : U32, points : List({ x : F32, y : F32 }), label : Str }),
##   }
graph_view = |layout_sig, hovered_node, selected_node, on_mark| {
	edge_geom = layout_sig.map(|g| build_edge_polylines(g.edges))
	arrows = layout_sig.map(|g|
		Geometry.build(g.edges.map(|e| { id: e.id, path: ChartCore.arrow_head(edge_tip(e.points)) })) ?? Geometry.empty
	)
	Ui.canvas(
		{
			description: Described({ label: Engine.const("Dependency Graph") }),
			world: layout_sig.map(|g| Ui.world_rect(g.bounds.x, g.bounds.y, g.bounds.w, g.bounds.h)),
			fit: Contain,
			interaction: Interactive({
				pan: Pan(Unbounded),
				zoom: Zoom({ min: 0.25, max: 8.0 }),
				shift_brush: ShiftBrush(BrushXY),
				on_mark: Handle(on_mark),
			}),
		},
		[
			{ key: "edges", kind: Lines(edge_geom), stroke: Same(Engine.const(Token("@viz.axis"))), stroke_width: 1.5, cap: Round, join: Round },
			{ key: "arrows", kind: Shapes(arrows.map(InlineGeometry)), fill: Same(Engine.const(Token("@viz.axis"))) },
			{
				key: "nodes",
				kind: Rects({
					x: layout_sig.map(|g| g.nodes.map(|n| n.x - n.w / 2.0)),
					y: layout_sig.map(|g| g.nodes.map(|n| n.y - n.h / 2.0)),
					w: PerMark(layout_sig.map(|g| g.nodes.map(|n| n.w))),
					h: PerMark(layout_sig.map(|g| g.nodes.map(|n| n.h))),
				}),
				fill: PerMark(layout_sig.map(|g| g.nodes.map(|n| Token(ChartCore.series_channel(n.group).token)))),
				stroke: Same(Engine.const(Token("@stroke.card.default"))),
				rect_radius: 6.0,
				hover: Engine.const({ stroke: Token("@accent.default") }),
				pick: PickFill,
				a11y: Labelled({ name: "Graph nodes", role_description: "node", labels: layout_sig.map(|g| g.nodes.map(|n| n.label)) }),
			},
			{
				key: "node-labels",
				kind: Labels({
					x: layout_sig.map(|g| g.nodes.map(|n| n.x)),
					y: layout_sig.map(|g| g.nodes.map(|n| n.y)),
					text: layout_sig.map(|g| g.nodes.map(|n| n.label)),
					font_weight: 600,
					padding: 3.0,
				}),
				fill: Same(Engine.const(Token("@text.primary"))),
			},
		],
	)
}
```
Paired with `Ui.anchored_flyout` anchored to `hovered_node`'s `AnchorRect` (projected from world `(x, y)` to DIPs) and `ChartCore.emit_svg` / `roc-pdf` export from the same `VectorScene`, external pure-Roc packages gain first-class interactive desktop rendering with zero FFI glue.

---

## 4. Accessibility, Performance Budgets, Visual Regression & Testing Plan

### 4.1 Accessibility (WCAG 2.2 AA & Windows UI Automation)

1. **UIA Hierarchy & Threshold Guard:**
   - Read-only micro-charts (`sparkline`, `spark_bar`, `mini_histogram`, `win_loss_bars`) mount as `Role::Image` with an auto-generated summary description (e.g., `"Revenue trend: 12 points, min $1.1M, max $4.8M, latest $4.5M (+12.4%)"`) when the caller supplies a label.
   - Interactive charts mount as `Role::GraphicsDocument`; each data series layer mounts as `Role::GraphicsObject` (`role_description: "series"`); individual marks expose `Role::GraphicsSymbol` with formatted labels (`"2026-06-14, Revenue: $4.52M"`).
   - When a layer has `count > canvas-a11y-threshold` (default `500`, max `2000`), virtual mark nodes are capped cleanly and the `GraphicsObject` description directs assistive technology users to the toggleable companion `Ui.canvas_data_table`.
2. **Keyboard Mark & Viewport Navigation:**
   - `Tab` focuses the `prim-canvas` (rendering the Fluent 2 dual-ring focus outline around the focused mark).
   - `ArrowLeft` / `ArrowRight`: step focused mark along X / draw order and fire `mark-focus` — which moves the keyboard-anchored Fluent Acrylic tooltip to the focused mark's DIP bounds (identical readout to pointer hover!).
   - `ArrowUp` / `ArrowDown`: jump between series at the same X index in multi-series charts.
   - `Home` / `End`: jump to first / last mark.
   - `Enter` / `Space`: fire `on_select_mark` (or open drill-down `anchored_flyout`).
   - `+` / `-` / `0` and `Ctrl+Arrow`: host-driven keyboard zoom (honoring `zoom-axis`) and pan (honoring `pan-axis`).
   - `Escape`: cancels active brush drag or dismisses open chart flyout.
3. **`Ui.canvas_data_table` Bidirectional Parity:**
   - `Charts.chart_card` provides a one-click / `Alt+T` toggle between (or side-by-side with) the chart and `Ui.canvas_data_table`, populated from the exact same `Format`-formatted columns and mark `Ids`. Selecting a row in the table highlights the corresponding mark on the canvas and vice versa.
4. **High Contrast (`ForcedColors`) & Non-Color Redundancy (WCAG 1.4.1):**
   - Chrome layers (`@viz.axis`, `@viz.gridline`, `@viz.label`, `@viz.title`, `@viz.crosshair`, `@viz.brush.*`) never set `preserve_color_in_high_contrast` and automatically map to `COLOR_WINDOW` / `COLOR_WINDOWTEXT` / `COLOR_HIGHLIGHT`.
   - Multi-series charts pair Okabe-Ito hues (`@viz.1..8`) with distinct stroke dashes (`[]`, `[6,3]`, `[2,2]`, `[8,3,2,3]`) or distinct `MarkerShape`s (`Circle`, `Square`, `Diamond`, `TriangleUp`) so every series remains distinguishable in Windows High Contrast Aquatic/Desert themes and monochrome prints.

### 4.2 Performance Budgets & `examples/bench` Scenarios

| Scenario (`examples/bench`) | Dataset / Workload | Hard Budget | Measurement Mechanism |
|---|---|---|---|
| `chart-100k-scatter` | 100,000 `Symbols` via binary slots `3`/`4`/`1`, `canvas-cache: auto`, `1280×720` | First frame `< 45 ms`; steady-state 120-frame pan `>= 60 FPS` (`< 16.6 ms`/frame), `LayerCacheHit >= 95%` | Observatory `Op::LayerCacheHit`, `Op::LayerCacheMiss`, `Op::ExposedStripPx`, frame P95 |
| `chart-100k-line-zoom-x` | 100,000-sample time series with `ChartCore.decimate_visible(..., MinMax)` + `zoom-axis: x` | First frame `< 12 ms`; zoom/pan step `< 8 ms`; Roc turn `< 2 ms` | Observatory frame & Roc turn timers |
| `chart-crosshair-sweep` | 60 pointer-move steps across 4-series `line_chart` with Acrylic `anchored_tooltip` | P95 frame `< 8 ms`; **0** `LayerCacheMiss` on world layers; **0** overlay HWND recreations | Observatory `Op::LayerCacheMiss == 0`, overlay reuse counter |
| `chart-brush-drag` | 60-frame `brush-x` drag over 50k-point chart | P95 frame `< 4 ms`; **0** Roc turns during drag (except throttled `update` if subscribed); **0** `LayerCacheMiss` | Observatory turn counter + frame P95 |
| `chart-theme-flip` | Light → Dark → High Contrast on 6-chart dashboard using `@viz.*` tokens | **0** Roc turns; total restyle + repaint `< 12 ms` | Observatory Roc turn count `== 0` |
| `chart-export-png-2x` | `Canvas.export_png` at `scale: 2.0` (`2560×1440`) on dense multi-layer chart | End-to-end `< 60 ms`; UI thread stall `< 8 ms` (WIC encode off UI thread) | Wall-clock service latency + UI frame drop check |

### 4.3 Deterministic Visual Regression & Test Matrix

1. **Pure-Roc `expect` Suites (`roc test`):**
   - `platform/Format.roc`: locale grouping (`en_us`, `de_de`, `fr_fr`, `ja_jp`, Indian `[3,2]` grouping), rounding ties (`HalfEven` vs `HalfUp`), compact boundary transitions (`999` → `1K`, `999_950` → `1M`), accounting currency negatives, delta signs, Hinnant UTC leap-year/epoch/negative-timestamp round-trips, RFC 4180 CSV escaping & formula guard.
   - `platform/ChartCore.roc`: Linear/Log/SymLog/Time/Band/Quantize/Threshold/Diverging forward & inverse round-trips; Wilkinson tick coverage & zero-span handling; Freedman-Diaconis/Scott/Sturges bin counts & sum-of-counts invariant; LTTB endpoint preservation; Min-Max spike preservation; Fritsch-Carlson monotone spline non-overshoot invariant; `pie_wedge`/`donut_arc` valid `Geometry.build` checks; `Crosshair` binary search snapping; `Brush` → `Viewport` math; `emit_svg` XML escaping & structure checks.
   - `platform/Charts.roc`: every micro-chart and all 10 core charts mount cleanly via `Engine.mounts`, handle empty datasets gracefully without crashing, and emit valid `VectorScene`s.
2. **Rust Unit & Property Tests (`cargo test`):**
   - `host-scene`: `layer-clip` culling + picking rejection + `LayerCaches` clipped pan-shift bit-exactness; anisotropic `Viewport` (`scale_x != scale_y`), `AxisLock` pan/zoom clamping, log-space interpolation, and 6/7-field wire round-trip; `BrushState` transitions & Escape cancel; rotated label OBB collision & inverse-rotated picking; `font_weight` + `tnum` Parley layout checks; proptest fuzzing all new wire attributes so malformed inputs never panic.
   - `host`: `SceneTokens` `@viz.*` byte-for-byte parity with `FluentTokens.roc` (Light/Dark/Aquatic/Desert) + `*alpha` & gradient-stop token resolution; `overlay_bridge` `overlay-anchor-rect` DIP→screen conversion at 100%/125%/150%/200% DPI + all 4 new `OverlayPlacement` flip/clamp cases; WIC PNG encode → existing WIC PNG decode pixel round-trip test; `CF_DIBV5` `BITMAPV5HEADER` byte layout and bottom-up scanline verification; `System.locale_info` wire framing test.
3. **Deterministic Screenshot Specs (`examples/graphics`, `examples/workers`, `examples/fluent`):**
   - Upgrade existing realistic showcase apps (Section 4.4) rather than creating a separate example app — exercising micro-chart custom cells in `examples/workers`, synchronized time-series + `Crosshair` + Acrylic tooltip + `Charts` suite (`line_chart`, `bar_chart`, `histogram`, `donut_chart`, `heatmap_matrix`) + PNG/SVG export in `examples/graphics`, and micro-charts + `Charts` + `Format` across Light/Dark/6 themes in `examples/fluent`.
   - Capture and verify golden screenshots across:
     1. Windows 11 Light (100% & 150% DPI)
     2. Windows 11 Dark (100% DPI)
     3. Custom Accent (`Iris` `#635BFF` & `Forest` `#107C10`, Light & Dark, plus all 6 `examples/fluent` `GalleryData.themes`)
     4. High Contrast (`Aquatic` & `Desert`)
   - Verify existing `examples/graphics` (`series-pan.scm`, `series-zoom.scm`, `graph-keys.scm`, `graph-pan-zoom.scm`, `graph-select.scm`, `map-pick.scm`, `map-zoom.scm`, `demo.scm`) and `examples/fluent` (`gallery.scm`, `gallery-light.scm`, `gallery-dark.scm`, `gallery-themes.scm`) behavior specs remain green after updating goldens for Light/Dark `@viz.*` tokens.

### 4.4 Examples Suite Upgrades (Zero New Example Apps)

In keeping with the **Examples Suite Stewardship Policy**, this proposal adds **zero new directories under `examples/`**. Every analytical canvas primitive, `Format`, `ChartCore`, and `Charts` capability is showcased and spec-tested inside existing realistic apps:

| Existing Example | Concrete Upgrades Grounded in Current App Code | Behavior & Visual Specs (`examples/*/tests/specs/`) |
|---|---|---|
| **`examples/graphics`** (`src/main.roc`, `src/Series.roc`, `src/Readout.roc`, `src/Graph.roc`, `src/Regions.roc`) | Remove the hardcoded Light 200,000×200,000 `paper_layer` and the opaque screen-space `strip("axis", w, Series.axis_height, colors.axis_strip)` mask hack by adopting `layer-clip` and `@viz.*` Light/Dark/High-Contrast reactive tokens (0 Roc turns on theme flip). Upgrade `series_page` (`"Time series"`, 12,000 `Series.samples`) with X-axis-locked pan/zoom (`pan-axis: x`, `zoom-axis: x`), `Shift+drag` brush zoom (`brush-x`), rotated tabular tick labels (`layer-label-rotation`, `layer-text-tabular`), interactive `Crosshair` + floating Acrylic tooltip (`Ui.anchored_tooltip` over `overlay-anchor-rect`), `Charts.chart_card` with toggleable `Ui.canvas_data_table`, and **Export PNG** (`Canvas.export_png` / `Ui.copy_canvas_button`) + **Export SVG** (`ChartCore.emit_svg`) toolbar actions. Add a 4th `"Analytics"` tab alongside `"Time series"`, `"Node graph"`, and `"Region map"` showcasing `Charts.line_chart`, `Charts.bar_chart`, `Charts.histogram`, `Charts.donut_chart`, and `Charts.heatmap_matrix` with interactive `Charts.legend` and `Format` locale-formatted axes/tooltips. | Keep `demo.scm`, `series-pan.scm`, `series-zoom.scm`, `graph-keys.scm`, `graph-pan-zoom.scm`, `graph-select.scm`, `map-pick.scm`, `map-zoom.scm` green; add `series-brush-tooltip.scm`, `analytics-charts.scm`, and `chart-export.scm`. |
| **`examples/workers`** (`src/main.roc`, `src/Stock.roc`) | Add inline `Charts.sparkline` (recent cycle-count trend) and `Charts.bullet_chart` (counted vs. expected target band) inside `CustomCell` columns of the `"Stock counts"` `Ui.data_grid`, and format expected/counted/variance readouts and reconciliation summaries with `Format` (`Format.integer`, `Format.signed_delta`). | Keep `demo.scm`, `edits.scm`, `export.scm`, `paste.scm`, `result.scm`, `row-identity.scm` green; add `grid-microcharts.scm`. |
| **`examples/fluent`** (`src/main.roc`, `src/GalleryData.roc`) | Upgrade `graphics_page` (`"Graphics & Surfaces"`): replace the manual `is_dark` signal color math on `"Retained Vector Canvas"` with `@viz.*` tokens, and add dedicated showcase cards for micro-charts (`Charts.sparkline`, `Charts.spark_bar`, `Charts.bullet_chart`), core `Charts` (`line_chart`, `bar_chart`, `donut_chart`), and `Format` locale/compact/currency/delta readouts adapting live across Light, Dark, and all 6 `GalleryData.themes` (`Windows 11 Default`, `Iris`, `Forest`, `Amber`, `Rose`, `Slate`). | Refresh `gallery.scm`, `gallery-light.scm`, `gallery-dark.scm`, `gallery-themes.scm` golden screenshots; add `graphics-charts.scm`. |
| **`examples/bench`** (`src/Bench.roc`, `src/main.roc`) | Register all 6 new analytical canvas scenarios from Section 4.2 (`chart-100k-scatter`, `chart-100k-line-zoom-x`, `chart-crosshair-sweep`, `chart-brush-drag`, `chart-theme-flip`, `chart-export-png-2x`) in `Bench.Scenario` / `Bench.names`. | Add all 6 corresponding `.scm` specs under `examples/bench/tests/specs/` asserting the hard latency, Roc-turn, and `LayerCacheHit` budgets. |

---

## 5. Phased Implementation Breakdown (Zero Open Questions)

Each phase is sized as a clean, independently verifiable PR/worktree slice with explicit file ownership and no cross-phase ambiguity:

```mermaid
flowchart LR
    P1["PR 1: host-scene 5 Canvas Upgrades"] --> P2["PR 2: host @viz Tokens + Anchored Overlays"]
    P2 --> P3["PR 3: WIC PNG, CF_DIBV5, LocaleInfo"]
    P3 --> P4["PR 4: platform/Format.roc"]
    P1 --> P5["PR 5: platform/ChartCore.roc"]
    P4 --> P5
    P5 --> P6["PR 6: platform/Charts.roc"]
    P2 --> P6
    P3 --> P6
    P6 --> P7["PR 7: Examples Upgrades + bench + Goldens"]
```

| Phase | Target Files | Deliverables & Verification Gate |
|---|---|---|
| **PR 1: `host-scene` Analytical Canvas Upgrades** | `host/crates/host-scene/src/{canvas,viewport,layer_cache,render,scene}.rs`, `platform/Primitive.roc`, `platform/Ui.roc` | Implement `layer-clip` (paint, pick, clipped `LayerCaches`), anisotropic `Viewport` (`scale_x`, `scale_y`, `pan-axis`, `zoom-axis`), host `BrushState` (`drag:brush-*`, `shift-brush`, `brush-change`, preview paint), and label typography (`layer-label-rotation`, `layer-font-weight`, `layer-text-tabular`, `layer-label-padding`, `layer-label-collide`). Gate: all existing + new `host-scene` unit/proptests & `Primitive.roc` `expect`s green; `examples/graphics` specs unchanged. |
| **PR 2: `@viz.*` Host Token Resolution & Coordinate-Anchored Overlays** | `host/src/scene/{tokens,mod,overlay,overlay_bridge,overlay_tests}.rs`, `host/src/view/sync.rs`, `platform/FluentOverlays.roc`, `platform/Ui.roc` | Add `@viz.*` tokens + `*alpha` + gradient-stop/list resolution to `SceneTokens` & `SceneHost` (0 Roc turns on theme flip). Add `overlay-anchor-rect`, `overlay-anchor-space`, `overlay-gap-dip`, and `TopStart`/`TopEnd`/`BottomEnd`/`LeftStart` placements. Expose `Ui.anchored_tooltip` & `Ui.anchored_flyout`. Gate: `tokens.rs` exact-byte tests + `overlay_tests.rs` DPI/flip tests green. |
| **PR 3: WIC PNG Export, `CF_DIBV5` Clipboard Copy & `System.LocaleInfo`** | `host/crates/host-scene/src/render.rs`, `host/src/raster/encode.rs`, `host/src/clipboard/mod.rs`, `host/src/effects/{system,mod}.rs`, `host/src/win32/locale.rs`, `platform/{System,Clipboard,Ui}.roc` | Implement `Scene::render_node_rgba`, WIC `CLSID_WICPngEncoder` (service kind `122`, tags `89`/`90`), `CF_DIBV5` + `"PNG"` clipboard writer (service kind `123`, tags `91`/`92`), `Ui.copy_canvas_button`, and `System.locale_info` (service kind `64`, tag `88`). Gate: PNG round-trip decode test, `BITMAPV5HEADER` unit test, `System.roc`/`Clipboard.roc` `expect`s green; verify 0 new crates/DLLs. |
| **PR 4: Pure-Roc `Format` Module** | `platform/Format.roc`, `platform/main.roc`, `platform/Win.roc` | Implement complete `Format` module (locale numbers, currency, compact SI/financial, percent, signed delta, bytes, duration, relative time, Hinnant UTC calendar/time ticks, RFC 4180 CSV/TSV). Gate: exhaustive `roc test` suite on `Format.roc`. |
| **PR 5: Pure-Roc `ChartCore` Module** | `platform/ChartCore.roc`, `platform/main.roc`, `platform/Win.roc` | Implement `Scale` (all 8 kinds), Wilkinson/log/time ticks, Freedman-Diaconis/Scott/Sturges binning, LTTB & Min-Max decimation, `PlotFrame` & `@viz.*` axis layers, geometry helpers (`pie_wedge`, `donut_arc`, `area_polygon`, `monotone_curve`, `step_curve`, `arrow_head`, `marker_geometry`), `Crosshair`/`Brush`/`SeriesVisibility` state machines, `VectorScene` IR, and pure-Roc `emit_svg`. Gate: exhaustive `roc test` suite on `ChartCore.roc`. |
| **PR 6: Pure-Roc `Charts` Module** | `platform/Charts.roc`, `platform/main.roc`, `platform/Win.roc` | Implement all 5 micro-charts, all 10 core business charts, interactive Fluent `legend`, `chart_card` (with `Ui.canvas_data_table` toggle & PNG/SVG export actions), and `custom_plot` escape hatch (including documented `roc-graph-layout` & `roc-pdf` adapters). Gate: `roc test` mount & empty-data tests on every chart function. |
| **PR 7: Examples Suite Upgrades, `examples/bench` & Visual Regression Suite** | `examples/graphics/`, `examples/workers/`, `examples/fluent/`, `examples/bench/src/{Bench,main}.roc`, `examples/bench/tests/specs/`, `docs/ui.adoc` | Upgrade `examples/graphics` (drop manual paper/strip hacks, add X-locked zoom, brush, crosshair Acrylic tooltip, PNG/SVG export, Analytics `Charts` tab), `examples/workers` (inline sparkline/bullet cells + `Format`), and `examples/fluent` (Graphics page micro-charts + `Charts` + `Format` across Light/Dark/6 themes) + deterministic Light/Dark/Custom Accent/High Contrast/DPI screenshot specs + all 6 new `examples/bench` scenarios verifying hard latency and `LayerCacheHit` budgets + update user documentation. Gate: all performance budgets met, zero visual regressions, zero new example directories, full CI green. |
