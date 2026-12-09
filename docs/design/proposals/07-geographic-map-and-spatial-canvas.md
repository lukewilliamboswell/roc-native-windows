# Proposal 07: Geographic Map & Spatial Canvas Primitives (`Canvas.view` Spatial Upgrades + Pure-Roc `GeoMap`)

- **Proposal ID:** `07-geographic-map-and-spatial-canvas`
- **Target Release:** `roc-native-windows` `0.4.0` (aligned with Waves 1–3 of the `0.4.0` Proposal Library, after Wave 0 Proposal 00)
- **Status:** Proposed (Implementation-Ready)
- **Policies:** Follows the [Pre-1.0 Clean-Design Policy](README.md#pre-10-clean-design-policy-no-backwards-compatibility-baggage) (refine existing `Canvas`/`GeoMap` APIs in place, zero duplicate aliases or `v2` shims) and the [Examples Suite Stewardship Policy](README.md#examples-suite-stewardship-policy-no-example-bloat) (upgrade `examples/graphics` `regions_page` + `examples/bench` spatial scenarios; zero new throwaway example directories).
- **Scope:**
  - **Tier 1 (Core `host-scene`, `Advanced.Primitives`, `Advanced.Tokens`, `Canvas`, & `cli/windows.roc`):** Five general-purpose spatial primitives reusable across maps, charts, CAD drawings, floorplans, and node graphs — modifier-gated world-space rectangle/lasso selection, per-mark `stroke_width` / `stroke_dash` / multi-glyph `Symbols` atlas (`buffer.rs` slots `15..=17`), screen-space anchored `Canvas.hud` slots + zero-turn metric scale bar (`@map.*` tokens in `Advanced.Tokens`), `.rgeo` multi-LOD build validation + world-anchored raster underlay (`LayerKind::Images`), and upgraded 2-way `Canvas.data_table` (`F6` focus cycling via `Canvas.with_table`, `Enter`-to-zoom, multi-select, row hover).
  - **Tier 2 (Zero-Cost Pure-Roc `platform/GeoMap.roc` / `import pf.GeoMap`):** Data-agnostic thematic map composition widget layered purely on `Canvas.view`, `Canvas.Geometry`, `Canvas.data_table`, and `Advanced.Overlay` / `Ui.anchored_tooltip` — declarative `MapLayer`s, built-in WCAG 2.2 + CVD-verified palettes (`Viridis`, `PuOr`, `Okabe–Ito`), High-Contrast outline-width fallback, built-in Legend/Scale Bar/Jump Chips, and synchronized Companion Table Twin (`GeoMap.map`).
- **Cross-References:** Builds directly on [Proposal 00](00-api-organization-and-docs-ux.md) (`Canvas.view`, `Canvas.Geometry`, `Canvas.data_table`, `Advanced.{Primitives, Tokens, Overlay}`, `Grants`, direct `pf.*` imports), [Proposal 01](01-virtual-grid-and-layout-primitives.md) (virtualized `Ui.list_view` / `Ui.data_grid`), [Proposal 02](02-canvas-analytics-and-charts-suite.md) (anisotropic `Viewport`, `BrushState`, `@viz.*` tokens, `overlay-anchor-rect`, WIC PNG/`CF_DIBV5`/`VectorScene` SVG export), [Proposal 03](03-adaptive-shell-density-and-dashboard-chrome.md) (breakpoints, `Density`, `Drawer`), and [Proposal 06](06-windows-uia-and-accesskit-parity.md) (`A11ySidecar`, `UiaRaiseNotificationEvent`, `IGridProvider`/`ITableProvider`, virtualized 100k-row UIA).
- **Explicit Non-Goals:** Bundled country/postcode/census shapefiles, built-in online tile-server clients or ambient network access, ellipsoidal/geodesic projection math (belongs in pure-Roc ecosystem packages such as `roc-geo-proj` or app `Core`), geocoding/turn-by-turn routing engines, or WebGL/3D globe rendering.

---

## Table of Contents

1. [Executive Summary & Strategic Verdict](#1-executive-summary--strategic-verdict)
2. [Enterprise LOB Demand, Competitive Benchmark & Production Evidence](#2-enterprise-lob-demand-competitive-benchmark--production-evidence)
3. [The Architectural Boundary: Platform vs. Ecosystem vs. App](#3-the-architectural-boundary-platform-vs-ecosystem-vs-app)
4. [Tier 1: Core Spatial Canvas, Geometry, Table & Tooling Primitives](#4-tier-1-core-spatial-canvas-geometry-table--tooling-primitives)
5. [Tier 2: Pure-Roc `GeoMap` Composition Module](#5-tier-2-pure-roc-geomap-composition-module)
6. [Host, Scene, Wire & Spec-Runner Changes](#6-host-scene-wire--spec-runner-changes)
7. [Accessibility, UIA Parity & WCAG 2.2 Compliance](#7-accessibility-uia-parity--wcag-22-compliance)
8. [Performance & Observatory Budgets](#8-performance--observatory-budgets)
9. [Alternatives Considered](#9-alternatives-considered)
10. [Phased Delivery Roadmap & Cross-Proposal Coordination](#10-phased-delivery-roadmap--cross-proposal-coordination)

---

## 1. Executive Summary & Strategic Verdict

### The Strategic Question

> **Should `roc-native-windows` add a Map widget, and is it generic enough for line-of-business (LOB) / enterprise Windows applications?**

**Verdict: Yes — via a strict Two-Tier Architecture that keeps map *data*, *projections*, and *network tile fetching* outside the platform while elevating spatial interaction, columnar encoding, HUD chrome, and thematic map composition into first-class platform capabilities.**

Why this answer is decisive rather than speculative:

1. **Spatial analysis is a core enterprise LOB workload, not a niche vertical.** Across nine major Windows desktop industries — 4PL/freight logistics, fleet dispatch, field service, utilities/telecom, retail territory planning, insurance catastrophe exposure, commercial real estate, public health/government, and mining/agriculture — desktop analysts routinely pair tabular/financial models with interactive choropleths, proportional symbols, origin-destination flows, and geographic selection filters.
2. **A naïve "Map widget" (shipping shapefiles, WebView2, or hardcoded OSM tile URLs) would violate `roc-native-windows`'s core invariants** (small self-contained binaries, zero ambient network capabilities, deterministic offline rendering, single DirectComposition surface, and full Win32 UIA accessibility).
3. **Production usage already proves exactly where `Canvas.view` (formerly `0.3.0`'s `Ui.canvas`) succeeds and where it forces painful workarounds.** Building a multi-layer national logistics/coverage map (~1,700 LOC of view wiring plus ~3,800 LOC of geometry, layer, palette, selection, and table helpers) on `0.3.0`'s canvas + `RGEO v1` validated that `vello_cpu` + `LayerCaches` + `RGEO` handles national-scale vector cartography effortlessly — while exposing **six concrete, reusable platform gaps** that every spatial app (and many CAD, floorplan, diagram, and chart apps) hits immediately.
4. **Roc's whole-program dead-code elimination (DCE) makes Tier 2 zero-cost.** Just as Proposal 02 bundles `Format` and `Charts` (with `Charts.Core`) in `platform/` at **0 bytes** for apps that do not import them, bundling a pure-Roc, data-agnostic `platform/GeoMap.roc` (exposed directly as `import pf.GeoMap`, canonical entry point `GeoMap.map` per Proposal 00) costs non-map apps **0 bytes** and **0 DLL imports** while shrinking a 1,685-line production map view down to ~250 lines of pure domain bindings.

### End-to-End Two-Tier Architecture

```mermaid
flowchart TB
    subgraph App["Roc LOB Application (Domain & Data Ownership)"]
        Domain["Domain Model / Worker Tasks\n(Freight, Fleet, Claims, Sites, Utilities)"]
        GeoPkg["App Data or External Pure-Roc Packages\n(.rgeo assets, Projections, Offline MBTiles)"]
        OptHttp["Optional: Grants.http\n(Explicit Allowlisted Tile Origin)"]
    end

    subgraph Tier2["Tier 2: Pure-Roc GeoMap Module (Zero-Cost via DCE)"]
        GM["platform/GeoMap.roc (import pf.GeoMap / GeoMap.map)\nDeclarative MapLayer, JumpPresets, Legend,\nWCAG/CVD Palettes, High-Contrast Fallback,\nCompanion Table Twin Sync"]
    end

    subgraph Tier1["Tier 1: Core Spatial Primitives (Shared by Maps, Charts, CAD, Diagrams)"]
        Canvas["Canvas.view / Advanced.Primitives.canvas\nShift+Drag Rect & Alt+Drag Lasso,\nPer-Mark StrokeWidth / Dash / SymbolIndex,\nCanvas.hud Corner Slots + 0-Turn Scale Bar,\nLayerKind::Images Underlay, @map.* in Advanced.Tokens"]
        Geom["Canvas.Geometry + cli/windows.roc\nviewport_for_bounds, .rgeo Asset Validation,\nMulti-LOD RGEO Packaging"]
        Table["Canvas.data_table (on Proposal 01 Grid)\n2-Way Multi-Select, Search/Sort, Row Hover,\nCanvas.with_table F6 Switch, Enter-to-Zoom"]
        Overlay["Advanced.Overlay & Ui.anchored_tooltip (Proposal 02)\noverlay-anchor-rect Feature Tooltips & Callouts"]
    end

    subgraph Host["Rust Host (Zero New Crates / Zero New DLLs)"]
        Scene["host-scene (Pure Rust)\nvello_cpu, LayerCaches, RGEO R-tree,\nSlots 0..17, Unified Brush/Lasso State"]
        A11y["host-a11y + uia_ext (Proposal 06)\nGraphicsDocument/Object/Symbol,\nUiaRaiseNotificationEvent, Virtual Table UIA"]
        Export["WIC PNG / CF_DIBV5 / VectorScene SVG (Proposal 02)"]
    end

    Domain --> GM
    GeoPkg --> GM
    OptHttp -. "optional decoded Raster tiles" .-> GM
    GM --> Canvas
    GM --> Geom
    GM --> Table
    GM --> Overlay
    Canvas --> Scene
    Table --> A11y
    Canvas --> A11y
    Scene --> Export
```

---

## 2. Enterprise LOB Demand, Competitive Benchmark & Production Evidence

### 2.1 Cross-Industry Enterprise Windows Demand Matrix

Geographic visualization is not bespoke to freight or GIS specialists. Across enterprise Windows desktops (often air-gapped, VPN-restricted, or processing confidential commercial datasets that cannot leave the workstation), the **exact same seven visual patterns** recur:

| Enterprise Vertical | Concrete Desktop Workflow | Required Spatial Layers | Offline / Air-Gapped Need | Companion Table Twin Need |
|---|---|---|---|---|
| **4PL / Freight & Logistics** | Consignment volume by postcode/SA3, carrier rate-card coverage, gap analysis, top-N origin-destination lanes | `BaseOutline`, `Choropleth`, `ProportionalSymbols`, `FlowLines`, `Coverage` | **High** (confidential shipper data, deterministic pricing audits) | **Critical** (audit postcodes, promote selections to routing rules) |
| **Fleet, Dispatch & Telematics** | Depot catchment areas, live/historical vehicle stops, corridor density, SLA breach regions | `RasterUnderlay` (optional), `ProportionalSymbols`, `FlowLines`, `Labels` | Medium (offline depot maps + optional corp tile server) | High (sortable manifest & exception queue) |
| **Field Service & Asset Maintenance** | Technician territories, open work orders by priority/glyph, outage polygons, travel-time rings | `BaseOutline`, `ProportionalSymbols` (multi-glyph), `Coverage`, `Selection` | **High** (rugged Windows tablets in remote sites) | High (dispatch ticket list synced to map pins) |
| **Utilities & Telecom Networks** | Substations, feeder lines (variable width by load), outage zones, fiber coverage gaps | `BaseOutline`, `FlowLines`, `Coverage`, `ProportionalSymbols` (multi-glyph) | **Critical** (SCADA / OT network isolation) | High (asset ledger & alarm table) |
| **Retail Store & Territory Networks** | Store revenue bubbles, drive-time/postcode penetration choropleths, cannibalization overlap | `BaseOutline`, `Choropleth`, `ProportionalSymbols`, `Labels` | High (M&A / expansion confidentiality) | High (store P&L ranking table) |
| **Insurance Catastrophe & Risk** | Policy exposure density by postcode, flood/bushfire/cyclone peril zones, loss-ratio choropleths | `BaseOutline`, `Choropleth`, `Coverage`, `ProportionalSymbols` | **High** (actuarial desktop workstations) | **Critical** (regulatory exposure schedules) |
| **Commercial Real Estate** | Submarket vacancy choropleths, comparable properties, parcel/floorplan overlays | `RasterUnderlay` (orthophoto/floorplan), `Choropleth`, `ProportionalSymbols` | Medium | High (comps grid with Enter-to-zoom) |
| **Public Health & Government** | Disease incidence per 1k residents, clinic catchment coverage, census SA2/SA3/county dashboards | `BaseOutline`, `Choropleth` (rate + min-n suppression), `Labels` | **High** (government sovereign/air-gapped PCs) | **Critical** (WCAG 2.2 / Section 508 mandate) |
| **Mining, Agriculture & Environmental** | Tenement/paddock polygons, drillhole/sensor symbols, haul routes, satellite underlay | `RasterUnderlay`, `BaseOutline`, `ProportionalSymbols`, `FlowLines` | **Critical** (remote mine sites & field laptops) | High (assay/sensor readings table) |

**Key takeaway:** Eight of nine verticals share the exact same thematic cartography core (projected polygons, area-proportional symbols, variable-width flows, categorical coverage with redundant cues, lasso/marquee spatial selection, scale bar/legend HUD, and a synchronized data table). Only a subset requires street/satellite raster tiles — which is cleanly served by an **optional, caller-supplied `LayerKind::Images` underlay** without forcing network or tile-server dependencies onto the platform.

### 2.2 Desktop & Web GIS Competitive Benchmark

| Dimension | WebView2 + MapLibre GL / Leaflet | ArcGIS Maps SDK for .NET | Power BI Shape / Azure Maps | WinUI / WPF `MapControl` | **`roc-native-windows` 0.4.0 Two-Tier Spatial Stack** |
|---|---|---|---|---|---|
| **Distribution & Footprint** | ~150+ MB RAM per WebView2 process; Edge WebView2 runtime dependency; JS bundler pipeline | Commercial SDK license (~$1.5k–$10k+/yr) + ~120 MB native runtime | Cloud-tethered BI SaaS; Bing/Azure Maps require online tenant | Legacy Bing/Azure Maps key; WinUI 3 `MapControl` wraps WebView2 | **Single native `.exe` + `.rgeo` assets; 0 bytes for non-map apps; 0 extra DLLs** |
| **Offline & Air-Gapped Determinism** | Requires local HTTP tile server or PMTiles JS bridge; nondeterministic GPU compositing | Supports offline mobile map packages (`.mmpk`) with proprietary tooling | Poor (requires Azure Maps internet connectivity) | Requires online tile service | **100% offline deterministic CPU rasterizer (`vello_cpu`) + local `.rgeo` / optional local rasters** |
| **Projections** | Hard-locked to Web Mercator (EPSG:3857) in Leaflet/MapLibre (distorts area at high latitudes) | Full CRS support | Limited (TopoJSON / Mercator) | Web Mercator only | **Projection-agnostic planar world space (`YUp`)**: equal-area Albers, NZTM2000, UTM, floorplan mm, or Mercator |
| **Data-to-Canvas Latency** | JSON/IPC bridge serialization across WebView2 boundary on every filter/scrub | Native C++ runtime | Cloud/JS visual sandbox | Native/WebView2 IPC | **Zero-JSON binary buffer slots (`service kind 121`) + `LayerCaches` pan shift; 0 Roc turns on pan/zoom/scale-bar** |
| **Fluent 2, High Contrast & WCAG 2.2 UIA** | Separate CSS theme; disconnected DOM accessibility tree; no native Win32 UIA table twin | Custom theme; limited UIA mark tree | Partial web ARIA | Limited Fluent integration | **Single DirectComposition surface, `@map.*` 0-turn Light/Dark/HC tokens, `GraphicsDocument`/`GraphicsSymbol` UIA + synced virtual Table Twin** |
| **Automated Testing** | Playwright/CDP against Chromium (flaky GPU timing) | Heavy UI test harness | Manual / Power BI service | Complex WinAppDriver | **Deterministic Win32 `.scm` specs (`drag`, `shift-drag`, `wheel`, `expect-canvas-pixel`, `click-mark`) + pure-Roc `expect` tests** |

### 2.3 Real-World Evidence from `examples/graphics` & Production LOB Mapping

Inspecting both **`examples/graphics/src/main.roc` (`regions_page`)** and production multi-layer thematic mapping workloads built on `roc-native-windows` `0.3.0` reveals both the strength of the current foundation and **six exact platform bottlenecks**:

1. **Variable-width flows forced manual polygon mesh generation & per-zoom re-encoding:**
   - Because `LayerProps.stroke_width` (`host/crates/host-scene/src/canvas.rs:468`) is a single `f64` per layer (not a `Column<f32>`), apps cannot use `LayerKind::Lines` for top-N origin-destination flow corridors with data-driven stroke widths.
   - Instead, app code has to sample quadratic Bézier spines, compute left/right perpendicular normals, emit closed 26-vertex tapered polygons scaled by `world_units_per_dip`, and re-encode a fresh `RGEO v1` buffer in Roc whenever flow weights or zoom scale change.
2. **Redundant coverage outlines, High-Contrast outline terciles, and multi-glyph cues hit scalar style limits:**
   - `LayerProps.stroke_dash` (`canvas.rs:472`) is a single `Vec<f64>` per layer, and `LayerKind::Symbols` (`canvas.rs:304`) stamps only **feature 0** of slot 0's `RGEO` buffer.
   - Consequently, WCAG 1.4.1 redundant encoding (`Solid`/`Dotted`/`Dashed` outlines + distinct centroid glyphs such as `▲`/`—`/`×`/`◷`/`◐`) and High-Contrast outline-width terciles (`1.0 / 2.0 / 3.0` DIP) either require duplicating the same region polygon layer 3–4× (multiplying memory and pick passes) or degrading to color-only rendering.
3. **Modifier-gated spatial selection (`Shift+drag` rect, `Alt+drag` lasso) had no clean host gesture path:**
   - Even when an app implements pure-Roc rectangle and lasso point-in-polygon selection, `prim-canvas` binds primary pointer drag to pan (`pan_drag_step`), and `MarkEvent` only reports discrete `Press`/`Click` on hit marks — there is no modifier-gated world-space drag/lasso gesture over empty canvas space that avoids fighting pan capture or spamming Roc turns on every mousemove.
4. **No canvas HUD corner slots, no 0-turn metric scale bar, and hand-rolled viewport-bounds math:**
   - Without floating canvas HUD slots, jump chips (e.g., metro presets + `Reset`) and legend strips have to sit *outside* the canvas panel, stealing ~100 DIP of vertical map area on 13-inch laptops.
   - Showing a live zoom/scale readout forces Roc to subscribe to `viewport-change`, and computing a jump target requires hand-writing ~35 lines of `viewport_for_bounds` replicating `CanvasTransform::rest_to_dip` (`canvas.rs:230-258`) for `Contain` + `YUp`.
5. **`Canvas.data_table` (formerly `0.3.0`'s `Ui.canvas_data_table`) was too limited for a real companion table twin:**
   - Inspecting `0.3.0`'s `platform/Ui.roc:2171-2239` (extracted to `platform/Canvas.roc` in Wave 0) shows why production analytical maps bypass `Canvas.data_table` and hand-build a companion pane on `Ui.list_view` with a manual row cap (e.g., 250 rows):
     - `Canvas.data_table` lacks multi-selection (`Ctrl+Click`/`Shift+Arrow`), search filtering, column sorting (`sort`/`on_column_press`), per-cell `SemanticTone` & `CellPresentation` (`Pill`, `Heat1..Heat6`), row-hover cross-highlighting (`on_row_hover`), pinned footer groups (e.g., `"Outside map frame"` / `"Not on map"`), `F6` canvas↔table focus switching, and built-in `Enter`-to-zoom-to-feature wiring.
6. **`.rgeo` packaging validation & canvas spec-runner gaps:**
   - `cli/windows.roc:2152-2180` (`validate_asset_file!`) validates `.cso`, `.ico`, `.ttf`, and raster image headers at build time, but silently skips `.rgeo` files (`_ => return Ok({})`), leaving malformed/oversized `.rgeo` assets undetected until runtime `buffer-error`.
   - Meanwhile, while `(wheel ...)`, `(ctrl-wheel ...)`, `(pinch ...)`, `(drag ...)`, `(key-press ...)`, and `(expect-canvas-pixel ...)` exist (`cli/windows.roc:1233-1265`), the spec runner lacks modifier-drag (`shift-drag`, `alt-lasso`), semantic mark locators (`click-mark`, `expect-mark-count`, `expect-a11y-label`), and viewport assertions.

---

## 3. The Architectural Boundary: Platform vs. Ecosystem vs. App

Maintaining `roc-native-windows`'s discipline — **small binaries, zero ambient network, capability provenance, deterministic rendering, and pure-Roc composition** — requires a razor-sharp boundary:

| Concern | Owner | Rationale |
|---|---|---|
| **Country, postcode, census, road, or terrain shapefiles/GeoJSON** | **App assets / external data packages** | Boundaries are jurisdiction-specific, multi-megabyte, versioned on census cycles (e.g., ABS ASGS, US Census TIGER, NUTS), and carry third-party attributions (CC BY 4.0, Natural Earth). Bundling them in the platform would bloat every checkout and bake in stale borders. |
| **Online map tile servers (OSM, Mapbox, Azure Maps, Bing)** | **Out of platform scope** (app opts into `Grants.http` or offline `Engine.File`) | Zero ambient network is a foundational security invariant. Apps that want street/satellite tiles explicitly declare allowed origins via `Grants.http({ origins: [...] })` (or read local MBTiles via user-selected `Engine.File`) and hand decoded `Ui.Raster` images to `LayerKind::Images`. |
| **Geodesic / ellipsoidal projection math** (WGS84 ↔ Albers, UTM, NZTM2000, Web Mercator, Haversine) | **Pure-Roc ecosystem package** (e.g., `roc-geo-proj`) or app `Core` | Projections are 100% pure floating-point math with zero OS/UI dependency. Keeping `Canvas.view` and `GeoMap` **projection-agnostic planar world space** lets equal-area choropleths, local engineering grids, warehouse floorplans, and Mercator overlays all work identically. |
| **Domain analytics** (freight tariffs, carrier coverage rules, claims aggregation, routing) | **Application `Core`/`Workbench`** | Platform layers accept generic numeric/categorical columns and feature IDs; they never know about postcodes, consignments, or rate cards. |
| **Tier 1 Spatial Canvas Primitives** (rect/lasso gestures, per-mark stroke width/dash/symbol-index, `Canvas.hud` slots + 0-turn scale bar, `@map.*` in `Advanced.Tokens`, `LayerKind::Images`, `.rgeo` build validation, upgraded `Canvas.data_table`, spec verbs) | **Platform Core (`host-scene`, `Advanced`, `Canvas`, `cli/windows.roc`)** | Cannot be solved cleanly in pure Roc without host gesture ownership, `vello_cpu` rasterization, binary buffer slots, and build-time asset validation; directly benefits **charts, CAD, floorplans, node graphs, and maps alike**. |
| **Tier 2 Thematic Map Composition (`GeoMap` / `GeoMap.map`)** (declarative `MapLayer`s, Legend, Scale Bar, Jump Chips, WCAG/CVD Palettes, High-Contrast fallback, Table Twin sync) | **Bundled Pure-Roc Platform Module (`platform/GeoMap.roc`)** | Zero-cost via Roc DCE (0 bytes when unused), zero Rust/DLL growth, eliminates ~1,000+ LOC of recurring cartographic boilerplate per LOB app, and guarantees consistent Fluent 2 + WCAG 2.2 AA behavior out of the box. |

---

## 4. Tier 1: Core Spatial Canvas, Geometry, Table & Tooling Primitives

Per the pre-1.0 Clean-Design Policy, every Tier 1 upgrade refines existing `prim-canvas`, `prim-layer`, `Canvas.view`, `Canvas.data_table`, `Canvas.Geometry`, `Advanced.{Primitives, Tokens}`, and `cli/windows.roc` APIs directly in place — zero `v2` shadow APIs or duplicated state machines.

### 4.1 Upgrade 1: Modifier-Gated World-Space Selection Gestures (`Shift+drag` Rect & `Alt+drag` Lasso)

Proposal 02 §2.3 introduces `BrushState` (`drag:pan|brush-x|brush-y|brush-xy` and `shift-brush:none|x|y|xy`) for chart interval/box brushing. Rather than adding a second competing drag state machine for maps, **unify `BrushState` into `SelectionGestureState`** supporting both axis-aligned rectangles and freehand closed polygons (`Lasso`):

#### Wire Contract (Extending Proposal 02 §2.3 Cleanly)
1. **`canvas-interaction` tokens:**
   - Existing + Proposal 02 tokens: `pan`, `bounds:clamp|unbounded`, `zoom:<min>..<max>`, `pan-axis:both|x|y`, `zoom-axis:both|x|y`, `wheel:scroll|zoom|ctrl-zoom`, `inertia`, `drag:pan|brush-x|brush-y|brush-xy|lasso`, `shift-brush:none|x|y|xy`.
   - New token: `alt-lasso:none|poly` (default `none`). When `poly`, holding `Alt` during primary-button `PointerDown` initiates a freehand world-space polygon lasso even while `drag:pan` owns plain pointer drag and `shift-brush:xy` owns `Shift+drag`.
   - Optional thinning tolerance: `lasso-step:<dip>` (default `4.0` DIPs between consecutive sampled vertices, bounding lasso polygon size to ≤ 2,048 vertices).
2. **`canvas-brush-style` attribute (shared with Proposal 02):**
   - `"<fill>;<stroke>"` (default `"@viz.brush.fill;@viz.brush.stroke"`). Used for both rectangle brush and closed lasso preview (translucent even-odd fill + 1.5 DIP dashed stroke; `ForcedColors` falls back to `forced.highlight`).
3. **`lasso-change` event payload on `prim-canvas`:**
   - Pipe-delimited 4 fields: `phase|world_points|dip_points|mods`
   - `phase`: `begin` | `update` | `end` | `cancel`
   - `world_points`: semicolon-separated `x,y` pairs in world coordinates (e.g., `1755000,-3835000;1765000,-3835000;...`), closed implicitly on `end`.
   - `dip_points`: matching canvas-local DIP pairs (omitted/empty during `update` if `len > 256` to keep throttled updates tiny; always complete on `end` up to 2,048 vertices).
   - Delivery cadence: preview polygon paints in `host-scene` at full native refresh rate with **0 Roc turns** during pointer drag; `begin`, `end`, and `cancel` emit immediately, and `update` coalesces at ≤ 1 per frame only when subscribed.

#### Unified Pan / Rect-Brush / Lasso Disambiguation State Machine

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> PanActive : Primary PointerDown (plain drag, drag=pan)
    Idle --> BrushActive : Primary PointerDown (Shift + shift-brush OR drag=brush-*)
    Idle --> LassoActive : Primary PointerDown (Alt + alt-lasso=poly OR drag=lasso)

    PanActive --> PanActive : PointerMove (host LayerCaches pixel-shift, 0 Roc turns)
    PanActive --> Idle : PointerUp (optional inertia coast)

    BrushActive --> BrushActive : PointerMove (clamp bounds, incremental tile damage)
    BrushActive --> Idle : PointerUp (span >= 3 DIP -> brush-change end, else cancel)
    BrushActive --> Idle : KeyDown Escape / PointerCancel -> brush-change cancel

    LassoActive --> LassoActive : PointerMove (append vertex if dist >= lasso-step DIP, cap 2048)
    LassoActive --> Idle : PointerUp (>= 3 vertices & area > 0 -> lasso-change end, else cancel)
    LassoActive --> Idle : KeyDown Escape / PointerCancel -> lasso-change cancel
```

#### Exact Rust & Roc Changes
- **`host/crates/host-scene/src/viewport.rs`:** Extend `DragMode` with `Lasso` and `Interaction` with `pub alt_lasso: bool` and `pub lasso_step_dip: f64` (`4.0`). Add `LassoState { points_dip: Vec<Point>, points_world: Vec<Point> }` alongside `BrushState` inside `SelectionGesture`.
- **`host/crates/host-scene/src/render.rs`:** Paint active `LassoState` as a closed `Fill::EvenOdd` `BezPath` using `brush_style` right before the focus ring — zero `LayerCaches` invalidation!
- **`platform/Primitive.roc`, `platform/AdvancedPrimitives.roc`, & `platform/Canvas.roc`:**
  - `LassoEvent := { phase : ViewportPhase, world_points : List({ x : F64, y : F64 }), mods : KeyMods }.{ is_eq : _ }`
  - `LassoDecodeError : [WrongFieldCount(U64), InvalidPhase(Str), InvalidPoint(Str), InvalidMods(KeyDecodeError)]`
  - Add `alt_lasso : [NoAltLasso, AltLassoPoly] ?? NoAltLasso` and `on_lasso : [NoHandler, Handle(HandlerOf(ctx, Try(LassoEvent, LassoDecodeError)))] ?? NoHandler` to `Advanced.Primitives.Interaction` / `Canvas.InteractionProps`.

---

### 4.2 Upgrade 2: Per-Mark `stroke_width`, `stroke_dash` Palette, and Multi-Glyph `Symbols` Atlas

#### Why Slots `15`, `16`, and `17` Are High-Leverage and Minimal

Today `host/crates/host-scene/src/buffer.rs:14` defines slots `0..=14`. Extending `MAX_LAYER_SLOT` to `17` adds three compact columnar channels using the exact same hybrid `<= 256` attr / `> 256` binary-slot transport (`Primitive.column_transport`):

| Slot | Constant | Wire Attribute | Element Type | Semantics |
|---:|---|---|---|---|
| **15** | `slot::STROKE_WIDTH` | `layer-stroke-width` | `f32` (LE, finite `>= 0.0`) | Upgrades `LayerProps.stroke_width` from scalar `f64` to `Column<f32>` (default `Same(1.0)`). Single float = constant width (100% compatible with existing layers); comma list or slot 15 = per-mark stroke width! Enables variable-width flow lines, road hierarchy, and High-Contrast `1/2/3` DIP outline-width terciles in **one layer**. |
| **16** | `slot::STROKE_DASH` | `layer-stroke-dash-index` + `layer-stroke-dash-palette` | `u32` (LE palette index) | Layer declares an optional pipe-separated dash palette (`layer-stroke-dash-palette="solid|6,4|2,3|8,3,2,3"`). `layer-stroke-dash-index` / slot 16 maps mark `i` to palette entry `idx` (out-of-range falls back to `0` = solid). Existing constant `layer-stroke-dash` continues to work unchanged when palette is absent. Enables WCAG 1.4.1 redundant solid/dashed/dotted coverage outlines in **one layer**. |
| **17** | `slot::SYMBOL_INDEX` | `layer-symbol-index` | `u32` (LE feature index or ID) | For `LayerKind::Symbols`: slot 0 already carries a `PreparedGeometry` (`RGEO v1`) that can contain multiple features (`0..K-1`, e.g., circle, square, triangle, cross, clock, depot, pin). When `symbol_index` is set (`Column<u32>`), mark `i` stamps feature `idx` from slot 0's LOD-0 feature table instead of always stamping feature `0`! Eliminates splitting coverage/POI glyphs into `K` separate layers. |

#### Exact Rust Changes
1. **`host/crates/host-scene/src/buffer.rs`:**
   - Bump `MAX_LAYER_SLOT: u16 = 17`.
   - Add `pub const STROKE_WIDTH: u16 = 15;`, `pub const STROKE_DASH: u16 = 16;`, `pub const SYMBOL_INDEX: u16 = 17;`.
   - Decode `STROKE_WIDTH` as `PreparedBuffer::Floats` (rejecting non-finite or `< 0.0` with `NonFinite`/`InvalidBytes`), and `STROKE_DASH` / `SYMBOL_INDEX` as `PreparedBuffer::Indices`.
2. **`host/crates/host-scene/src/canvas.rs`:**
   - Change `LayerProps.stroke_width: f64` → `Column<f32>` (default `Column::Same(1.0)`).
   - Add `pub stroke_dash_palette: Vec<(Vec<f64>, f64)>`, `pub stroke_dash_index: Column<u32>`, and `pub symbol_index: Column<u32>` on `LayerProps` and `ResolvedLayer`.
   - In `paint_shapes`, `paint_lines`, `paint_rects`, `paint_symbols`: resolve `stroke_w = resolved.stroke_width.get(i)` and `dash = resolved.dash_for(i)` per mark (fast-pathing unchanged `Stroke` object when both columns are `Same`/`Unset` so uniform layers pay **zero overhead**).
   - In `paint_symbols` and `pick_symbols`: look up `geom.features().get(sym_idx)` (falling back to feature `0` when `symbol_index` is `Unset`, skipping mark cleanly if out-of-range).
   - In `pick_lines` / `pick_shapes` (`PickStroke`): use `resolved.stroke_width.get(i)` for exact hit radius on variable-width flow lines!
3. **`platform/Primitive.roc`, `platform/AdvancedPrimitives.roc`, & `platform/Canvas.roc`:**
   - Upgrade `LayerProps(ctx).stroke_width : Channel(ctx, F32) ?? Same(Engine.const(1.0))`.
   - Add `dash_palette : List(List(F32)) ?? []` and `dash_index : Channel(ctx, U32) ?? Same(Engine.const(0))`.
   - Upgrade `Canvas.SymbolMarks(ctx)` with `symbol_index : Channel(ctx, U32) ?? Same(Engine.const(0))`.

---

### 4.3 Upgrade 3: Screen-Space Anchored HUD Slots, Zero-Turn Metric Scale Bar & `@map.*` Tokens

#### A. Screen-Space Anchored HUD Overlay Slots (`Canvas.hud`)
Maps, CAD viewports, and dashboards routinely float compact Fluent controls over canvas corners (top-left jump chips, top-right zoom `+/-`/`Home` buttons, bottom-left legend card, bottom-right scale bar & attribution) without stealing full-width toolbar rows.

- **Zero new host element kind required:** Implement `Canvas.hud` as a pure-Roc composition over `Primitive.static_box` (`Direction.Stack`) wrapping the `Canvas.view` plus up to five corner/edge overlay slots (`TopLeft`, `TopRight`, `BottomLeft`, `BottomRight`, `BottomCenter`).
- **Crucial host guarantee:** The HUD container layer sets `pick: Pick(NotPickable)` so pointer events over empty HUD gutter pass straight through to `prim-canvas` (preserving pan/zoom/mark picking), while individual HUD buttons/chips/cards inside the slots remain interactive, focusable, and UIA-accessible.

#### B. Zero-Turn Metric/Imperial Scale Bar Primitive (`canvas-scale-bar`)
Unlike static buttons, a cartographic scale bar changes pixel width and label (`500 km` → `200 km` → `100 km` → `50 km` → `20 km` → `10 km` → `5 km` → `1 km` → `500 m`) continuously on every zoom frame. Driving it from Roc would require a Roc turn on every `viewport-change` `Update`.

- **Wire attribute on `prim-canvas`:**
  `canvas-scale-bar="units:<metric|imperial|dual>;meters:<f64>;anchor:<bottom-right|bottom-left>;margin:<x>,<y>;max-width:<dip>"`
  - `meters`: metres per 1.0 world unit (e.g., `1.0` for Albers EPSG:9473 / NZTM2000 / UTM; `1000.0` for km worlds; `0.001` for CAD mm). Absent or `<= 0` disables the scale bar.
- **Exact 1–2–5 Nice-Length Algorithm (Pure Rust in `host-scene/src/render.rs`):**
  1. Compute `meters_per_dip = transform.world_units_per_dip * scale_bar.meters_per_world_unit`.
  2. Compute `max_meters = meters_per_dip * scale_bar.max_width_dip` (default `140.0` DIPs).
  3. Find the largest `nice = m * 10^k` with `m ∈ {1, 2, 5}` such that `nice <= max_meters`.
  4. Compute crisp pixel-aligned bar length `bar_dip = nice / meters_per_dip`.
  5. Format label deterministically: `>= 1000.0` → `"<N> km"`, `>= 1.0` → `"<N> m"`, `< 1.0` → `"<N> cm"` / `"<N> mm"` (and matching `mi` / `ft` for `imperial` / `dual`).
  6. Paint a compact Fluent 2 translucent pill (`@map.scalebar.bg`, `@map.scalebar.border`, `@map.scalebar.ink`, tabular `11` DIP numerals, crisp 1.5 DIP alternating bar + end ticks) in `paint_canvas_layers` **after** screen layers and **before** the focus ring — **0 Roc turns** and **0 `LayerCaches` invalidations**!

#### C. `@map.*` Semantic Theme Tokens (`host/src/scene/tokens.rs` & `Advanced.Tokens`)
Extend `SceneTokens` and `Advanced.Tokens.Token` alongside Proposal 02's `@viz.*` tokens so base map chrome re-themes across Light, Dark, and Windows High Contrast in **0 Roc turns**:

| Token Name | Light (`#RRGGBBAA`) | Dark (`#RRGGBBAA`) | High Contrast | Usage |
|---|---|---|---|---|
| `@map.water` | `#F4F7FBFF` | `#141923FF` | `hc.window` | Canvas backdrop / ocean surface |
| `@map.land` | `#E8EDF5FF` | `#232A38FF` | `hc.window` | Unfilled land polygons |
| `@map.land.stroke` | `#B4C0D2FF` | `#465368FF` | `hc.window_text` | Coastline & admin boundaries |
| `@map.separator` | `#F8F9FBB3` | `#181A1FB3` | `hc.window` | Choropleth polygon edge separator (WCAG 1.4.11 Rule 2) |
| `@map.label` | `#1E293BFF` | `#E2E8F0FF` | `hc.window_text` | Map place / capital labels |
| `@map.label.halo` | `#F8F9FBE6` | `#181A1FE6` | `hc.window` | Label legibility halo |
| `@map.selection` | `@accent.default` | `@accent.default` | `hc.highlight` | Selected feature outline & hover accent |
| `@map.scalebar.bg` | `#FFFFFFCC` | `#1E2430CC` | `hc.window` | Scale bar pill fill |
| `@map.scalebar.ink` | `#1E293BFF` | `#E2E8F0FF` | `hc.window_text` | Scale bar ticks & numerals |

#### D. Pure-Roc `Canvas.Geometry.viewport_for_bounds` Helper (`platform/Geometry.roc`)
Eliminate every app's manual replication of `CanvasTransform::rest_to_dip`:

```roc
## Compute the `Canvas.Viewport` that centers and fits `target` inside a
## canvas whose rest world is `home` at logical size `(canvas_w, canvas_h)`.
## Clamps uniform zoom to `[min_zoom, max_zoom]` and supports `Contain`/`Cover`/`YUp`/`YDown`.
viewport_for_bounds : {
	home : Canvas.Geometry.WorldRect,
	target : Canvas.Geometry.WorldRect,
	canvas_w : F32,
	canvas_h : F32,
	fit : Canvas.Fit ?? Contain,
	y_axis : Canvas.YAxis ?? YUp,
	padding_frac : F32 ?? 0.08,
	min_zoom : F32 ?? 1.0,
	max_zoom : F32 ?? 256.0,
} -> Canvas.Viewport
```

---

### 4.4 Upgrade 4: `.rgeo` Multi-LOD Packaging/Validation in `cli/windows.roc` & Optional Raster Underlay (`LayerKind::Images`)

#### A. Build-Time `.rgeo` Validation & Packaging (`cli/windows.roc`)
1. **Header & size validation in `validate_asset_file!` (`cli/windows.roc:2152-2180`):**
   - Add `"rgeo" => 33_554_432` (32 MiB, matching `host-scene/src/geometry.rs:22` `MAX_BUFFER_BYTES`).
   - Read the first 60 bytes and validate in `asset_header`:
     - `size >= 72` (60-byte header + at least one 12-byte LOD entry)
     - magic bytes `0..4 == "RGEO"`
     - `version (byte 4) == 1`
     - `coord_kind (byte 5) <= 1` (`0` raw `f32`, `1` zigzag-varint)
     - `lod_count (byte 6) >= 1 && lod_count <= 8`
     - `flags (byte 7) & 0xFE == 0`, `reserved (bytes 56..60) == 0`
     - `(flags & 1 == 1) == (index_len > 0)`
   - Fails fast during `roc windows.roc build` / `package` if a corrupt or oversized `.rgeo` file is staged under `assets/` or referenced in `assets.json`!
2. **Optional CLI inspection helper (`roc windows.roc rgeo-info <path>`):**
   - Prints feature counts, vertex counts, LOD thresholds (`max_world_per_px`), whether a flatbush R-tree index is embedded, and overall bounding box (`WorldRect`) so app authors can verify multi-LOD `.rgeo` budgets in CI.

#### B. World-Anchored Raster Underlay (`LayerKind::Images`)
To support offline georeferenced orthophotos, warehouse floorplans, offline MBTiles pyramids (via `Engine.File`), **and** optional caller-fetched slippy-map tiles (via explicit `Grants.http`) **without adding a single line of network or tile-protocol code to `host-scene`**:

- Add a 6th `LayerKind`: `LayerKind::Images`:
  - **Geometry columns:** `x`, `y`, `w`, `h` (`Channel(ctx, F32)`, slots `3..=6`) defining each raster quad's bounding rectangle in world units (`YUp`-aware: `(x, y)` is bottom-left in `YUp`, top-left in `YDown`).
  - **Image binding:** Reuses existing `Raster` handle bindings (`service kind 120` `bind_raster`, or `AssetImage(Str)` packaged assets) keyed by tile/image slot index (`u32` IDs), with `layer-image-sampling: nearest|linear` (default `linear`) and per-quad `opacity` (slot `10`).
  - **Capping & cache safety:** Hard cap of 128 active quads per layer (more than enough for a 4K viewport's ~35–50 visible 256×256 slippy tiles + prefetch ring). `Images` layers participate in `LayerCaches` identically to `Shapes`/`Rects`, so panning across a tiled raster underlay hits `CacheComposite::Panned` at 60+ FPS with **0 Roc turns**!
  - **Capability discipline:** `host-scene` never opens sockets, never parses URLs, and never reads arbitrary filesystem paths. Every pixel enters strictly via validated `Ui.Raster` / `Ui.decode_image(file)` / packaged `assets/`.

---

### 4.5 Upgrade 5: First-Class `Canvas.data_table` 2-Way Sync, `F6` Focus Switch & `Enter`-to-Zoom

Upgrade `Canvas.data_table` (extracted from `Ui.canvas_data_table` in Proposal 00 Wave 0) directly in place on top of Proposal 01's virtualized `Ui.list_view` so apps never need to bypass it or truncate tables at 250 rows:

1. **Multi-selection & 2-way sync:**
   - Support both single and multi-selection (`SelectionMode : [SingleSelect, MultiSelect]`) with `selected_ids : Signal(ctx, List(Str))`, `on_select_ids : HandlerOf(ctx, List(Str))`, `Ctrl+Click` toggle, `Shift+Arrow` range extend, and `Space` toggle — sharing the exact same canonical feature IDs as `Canvas.MarkEvent.id`.
2. **Rich analytical cells, search, sort & pinned groups:**
   - Extend `Canvas.TableColumn(ctx)` with optional `tones : [DefaultTone, PerRowTone(Signal(ctx, List(Ui.SemanticTone)))] ?? DefaultTone` and `presentations : [DefaultPresentation, PerRowPresentation(Signal(ctx, List(Ui.CellPresentation)))] ?? DefaultPresentation` (so `Pill` status tags and `Heat1..Heat6` numeric ramps work natively).
   - Add optional `sort : Signal(ctx, Ui.ColumnSort) ?? Engine.const(Unsorted)`, `on_column_press`, `search : [NoSearch, Searchable({ query : Signal(ctx, Str), on_input : HandlerOf(ctx, Str), placeholder : Str ?? "Filter..." })]`, and `pinned_footer_ids : Signal(ctx, List(Str)) ?? Engine.const([])` (keeping `"Not on map (N)"` pinned at the bottom across sorts!).
3. **Cross-highlight hover (`on_row_hover`) & `Enter`-to-zoom (`on_activate`):**
   - `on_row_hover : [Ignore, Handle(HandlerOf(ctx, [NoRow, Row(Str)]))] ?? Ignore` lets hovering a table row drive a canvas hover outline.
   - `on_activate` (`Enter` on a focused table row) pairs directly with `Canvas.Geometry.viewport_for_bounds` to smoothly animate the map viewport to that feature's bounding box.
4. **Built-in `F6` Focus-Switch Shortcut (`Canvas.with_table`):**
   - Provide a paired layout helper `Canvas.with_table` using `Engine.ref` + `Engine.on_document_key` so pressing `F6` toggles focus deterministically between the `prim-canvas` (`GraphicsDocument`) and its companion `Canvas.data_table` (`Table`/`DataGrid`), fulfilling Windows desktop navigation standards and WCAG 2.2 keyboard-twin parity.

---

## 5. Tier 2: Pure-Roc `GeoMap` Composition Module

`platform/GeoMap.roc` (exposed directly in `platform/main.roc` as `GeoMap` — `import pf.GeoMap`, canonical entry point `GeoMap.map`, with zero `Win.*` facade or duplicate `Ui.map` alias per Proposal 00) is **100% pure Roc**. It owns **zero** geographic data files, **zero** projection formulas, and **zero** network logic; callers supply projected `Canvas.GeometrySource`s and typed domain columns.

### 5.1 Accessible Cartographic Palettes & Built-In WCAG/CVD Verifier

Every thematic palette ships pre-verified against **WCAG 2.2 SC 1.4.11** (≥ 3:1 against canvas background OR paired contrasting separator stroke) and **Machado et al. (2009)** protan/deutan/tritan simulation (**CIEDE2000 `ΔE₀₀ >= 10.0`**):

```roc
## Built-in color-vision-deficiency-safe cartographic palettes.
PaletteSpec : [
	ViridisLight,            # 6-step sequential (CC0, BIDS/colormap)
	ViridisDark,             # 6-step sequential reversed in lightness for dark canvases
	PuOr5,                   # 5-step diverging (ColorBrewer PuOr)
	PuOr7,                   # 7-step diverging (ColorBrewer PuOr)
	OkabeIto,                # 8-hue categorical (Color Universal Design)
	CategoricalTokens,       # "@viz.1".."@viz.8" (0-turn Light/Dark/HC re-theming)
	Custom(List(Canvas.Rgba)),   # caller-supplied palette
]

CvdKind : [Protan, Deutan, Tritan]

PaletteAudit := {
	min_contrast : F64,
	min_de_normal : F64,
	min_de_protan : F64,
	min_de_deutan : F64,
	min_de_tritan : F64,
	passes : Bool,
}.{ is_eq : _ }

## Verify any custom palette against canvas background and minimum pairwise CIEDE2000 ΔE₀₀.
audit_palette : List(Canvas.Rgba), Canvas.Rgba, F64 -> PaletteAudit

## Windows High-Contrast outline-width fallback terciles in DIP (`[1.0, 2.0, 3.0]`).
high_contrast_stroke_widths : List(F32)
high_contrast_stroke_widths = [1.0, 2.0, 3.0]
```

### 5.2 Declarative `GeoMap` Layer & Widget API Sketch

All types follow the [Roc Style Guide](https://gist.github.com/lukewilliamboswell/241a4e8adb7c89c7e0e02f1d303a8fa1) (closed tag unions, nominal `:=` records with `??` defaults, opaque `::` controllers, structured `Try` errors):

```roc
## Named camera preset for top-left jump chips (e.g., capital cities, hubs, sites).
JumpPreset := {
	id : Str,
	label : Str,
	bounds : Canvas.Geometry.WorldRect,
	tooltip : Str ?? "",
}.{ is_eq : _ }

## Scale bar display policy (rendered by host at 0 Roc turns during zoom).
ScaleBarConfig : [
	NoScaleBar,
	ScaleBar({
		meters_per_world_unit : F64,
		units : [Metric, Imperial, Dual] ?? Metric,
		anchor : [BottomRight, BottomLeft] ?? BottomRight,
		max_width_dip : F32 ?? 140.0,
	}),
]

## Classification method for choropleth breaks.
ClassifyMode : [Quantile(U8), EqualInterval(U8), Manual(List(F64))]

## Redundant outline style mapped cleanly to `slot::STROKE_DASH`.
DashStyle : [Solid, Dashed, Dotted, DashDot]

## Declarative, data-agnostic thematic map layer.
MapLayer(ctx) : [
	## Optional world-anchored raster underlay (offline image, floorplan, or caller tiles).
	RasterUnderlay({
		key : Str,
		quads : Signal(ctx, List({ x : F32, y : F32, w : F32, h : F32, image : Ui.ImageSource })),
		opacity : Signal(ctx, F32) ?? Engine.const(1.0),
		sampling : [Nearest, Linear] ?? Linear,
	}),

	## Static or theme-reactive vector basemap (coastline, states, parcels, floorplan walls).
	BaseOutline({
		key : Str,
		geometry : Signal(ctx, Canvas.GeometrySource),
		fill_token : Str ?? "@map.land",
		stroke_token : Str ?? "@map.land.stroke",
		stroke_width : F32 ?? 1.0,
	}),

	## Area-shaded choropleth with optional value-by-alpha, separator stroke & HC outline-width terciles.
	Choropleth({
		key : Str,
		geometry : Signal(ctx, Canvas.GeometrySource),
		values : Signal(ctx, List(Try(F64, [Missing, Insufficient]))),
		alpha_weights : [Opaque, AlphaBy(Signal(ctx, List(F64)))] ?? Opaque,
		classify : ClassifyMode ?? Quantile(6),
		palette : PaletteSpec ?? ViridisLight,
		separator_stroke_token : Str ?? "@map.separator",
		high_contrast_outline_terciles : Bool ?? Bool.True,
		pickable : Bool ?? Bool.True,
		a11y : Canvas.LayerA11y(ctx) ?? Unlabelled,
	}),

	## Area-proportional symbols (`r = r_max * sqrt(v / v_max)`, NO Flannery distortion,
	## automatically sorted descending so small symbols sit atop large ones).
	ProportionalSymbols({
		key : Str,
		symbol_atlas : Signal(ctx, Canvas.GeometrySource) ?? Engine.const(InlineGeometry(Canvas.Geometry.unit_circle)),
		symbol_index : Canvas.Channel(ctx, U32) ?? Same(Engine.const(0)),
		x : Signal(ctx, List(F32)),
		y : Signal(ctx, List(F32)),
		ids : Canvas.MarkIds(ctx) ?? DefaultIds,
		values : Signal(ctx, List(F64)),
		max_radius_dip : F32 ?? 24.0,
		fill : Canvas.Channel(ctx, Canvas.MarkColor) ?? Same(Engine.const(Token("@viz.5"))),
		opacity : Canvas.Channel(ctx, F32) ?? Same(Engine.const(0.88)),
		pickable : Bool ?? Bool.True,
		a11y : Canvas.LayerA11y(ctx) ?? Unlabelled,
	}),

	## Curved origin-destination flow lines using native per-mark `stroke_width` (slot 15).
	## Clockwise quadratic Bézier chord offset separates `A -> B` from `B -> A` cleanly.
	FlowLines({
		key : Str,
		flows : Signal(ctx, List({ id : U32, x0 : F32, y0 : F32, x1 : F32, y1 : F32, value : F64 })),
		curve_offset_ratio : F32 ?? 0.2,
		width_range_dip : (F32, F32) ?? (1.2, 12.0),
		stroke : Canvas.Channel(ctx, Canvas.MarkColor) ?? Same(Engine.const(Token("@viz.5"))),
		opacity : Signal(ctx, F32) ?? Engine.const(0.78),
		pickable : Bool ?? Bool.True,
		a11y : Canvas.LayerA11y(ctx) ?? Unlabelled,
	}),

	## Categorical coverage / risk layer with WCAG 1.4.1 redundant cues:
	## fill color + per-mark dash style (slot 16) + optional centroid glyph atlas (slot 17).
	Coverage({
		key : Str,
		geometry : Signal(ctx, Canvas.GeometrySource),
		classes : Signal(ctx, List(U32)),
		swatches : List({ label : Str, fill : Canvas.MarkColor, dash : DashStyle, glyph_index : [NoGlyph, Glyph(U32)] }),
		glyph_atlas : [NoAtlas, Atlas({ geometry : Signal(ctx, Canvas.GeometrySource), centroids_x : Signal(ctx, List(F32)), centroids_y : Signal(ctx, List(F32)), min_zoom_for_glyphs : F32 ?? 2.0 })] ?? NoAtlas,
		pickable : Bool ?? Bool.True,
		a11y : Canvas.LayerA11y(ctx) ?? Unlabelled,
	}),

	## Highlight outline + optional dimming of unselected marks.
	SelectionHighlight({
		key : Str,
		geometry : Signal(ctx, Canvas.GeometrySource),
		selected_ids : Signal(ctx, List(U32)),
		stroke_token : Str ?? "@map.selection",
		stroke_width : F32 ?? 2.5,
	}),

	## Priority-ordered collision-avoiding place / feature labels.
	Labels({
		key : Str,
		x : Signal(ctx, List(F32)),
		y : Signal(ctx, List(F32)),
		text : Signal(ctx, List(Str)),
		priority : Canvas.LabelPriority(ctx) ?? NaturalPriority,
		font_size : F32 ?? 11.0,
		fill_token : Str ?? "@map.label",
	}),

	## Escape hatch for arbitrary custom `Canvas.Layer(ctx)`.
	CustomLayer(Canvas.Layer(ctx)),
]

## Built-in HUD legend specification (rendered in BottomLeft HUD slot).
LegendSpec := {
	title : Str,
	subtitle : Str ?? "",
	swatches : List({ label : Str, color : Canvas.MarkColor, dash : DashStyle ?? Solid }) ?? [],
	size_refs : List({ label : Str, diameter_dip : F32 }) ?? [],
	footnote : Str ?? "",
}.{ is_eq : _ }

## Optional synchronized 1:1 Companion Table Twin (WCAG keyboard/table parity pattern).
TableTwin(ctx) : [
	NoTableTwin,
	SplitTableTwin({
		orientation : [BelowCanvas, BesideCanvas] ?? BelowCanvas,
		initial_map_dip : U32 ?? 360,
		table : Canvas.DataTableProps(ctx),
		feature_bounds : Signal(ctx, Dict(Str, Canvas.Geometry.WorldRect)) ?? Engine.const(Dict.empty()),
	}),
]

## Top-level `GeoMap.map` props record.
MapProps(ctx) := {
	description : Ui.GraphicDescription(ctx),
	world : Signal(ctx, Canvas.Geometry.WorldRect),
	y_axis : Canvas.YAxis ?? YUp,
	viewport : Signal(ctx, Canvas.Viewport),
	on_viewport : HandlerOf(ctx, Try(Canvas.ViewportChange, Canvas.ViewportDecodeError)),
	on_canvas_size : [NoHandler, Handle(HandlerOf(ctx, Canvas.Size))] ?? NoHandler,
	zoom_range : { min : F32, max : F32 } ?? { min: 1.0, max: 256.0 },
	wheel : Canvas.WheelMode ?? CtrlWheelZooms,
	motion : Canvas.ViewportMotion ?? Animate({ duration_ms: 200, ease: EaseOut }),
	layers : List(MapLayer(ctx)),

	## Modifier-gated spatial selection (Shift+drag rect, Alt+drag lasso).
	selection_gestures : [
		ClickOnly,
		RectAndLasso({
			on_rect : HandlerOf(ctx, Canvas.Geometry.WorldRect),
			on_lasso : HandlerOf(ctx, List({ x : F64, y : F64 })),
		}),
	] ?? ClickOnly,
	on_mark : [NoHandler, Handle(HandlerOf(ctx, Try(Canvas.MarkEvent, Canvas.MarkDecodeError)))] ?? NoHandler,

	## Screen-space HUD chrome (floats cleanly over canvas corners with click-through gutter).
	jumps : List(JumpPreset) ?? [],
	on_jump : [NoHandler, Handle(HandlerOf(ctx, Canvas.Geometry.WorldRect))] ?? NoHandler,
	show_zoom_controls : Bool ?? Bool.True,
	scale_bar : ScaleBarConfig ?? NoScaleBar,
	legend : Signal(ctx, [NoLegend, Legend(LegendSpec)]) ?? Engine.const(NoLegend),
	attribution : Str ?? "",
	on_attribution_press : [NoHandler, Handle(HandlerOf(ctx, {}))] ?? NoHandler,

	## Optional floating Acrylic hover tooltip (`Ui.anchored_tooltip` / `Advanced.Overlay.AnchorRect`).
	hover_tooltip : [NoTooltip, Tooltip({ anchor : Signal(ctx, [NoAnchor, Anchor(Advanced.Overlay.AnchorRect)]), content : Elem(ctx) })] ?? NoTooltip,

	## Synchronized 1:1 companion table twin with F6 focus switch & Enter-to-zoom.
	table_twin : TableTwin(ctx) ?? NoTableTwin,
	reference : Str ?? "",
	test_id : Str ?? "",
}

## Render a complete interactive Fluent 2 geographic map.
map : MapProps(ctx) -> Elem(ctx)
```

### 5.3 Concrete Usage Impact (Before vs. After on a Production Multi-Layer LOB Map)

With Tier 1 + Tier 2 in place for a representative national logistics/territory map:
- View wiring drops from **~1,700 lines** to **~250 lines** of pure domain control-bar bindings.
- Manual tapered-polygon mesh builders and dynamic `RGEO` lane rebuilds disappear — `FlowLines` streams 25–200 curved Bézier polylines with per-mark `stroke_width` (slot `15`).
- WCAG/CVD palette verification, High-Contrast `1/2/3` DIP outline terciles, and redundant dash/glyph cues become declarative props on `Choropleth` and `Coverage` (slots `16` & `17`).
- `Shift+drag` rectangle and `Alt+drag` lasso selections work directly in world metres at 60+ FPS with 0 Roc turns during drag, emitting final world geometry cleanly on `End`.
- Jump chips, zoom controls, legend, attribution, and a 0-turn metric scale bar float over canvas corners, reclaiming ~100 DIP of vertical map area.
- The 1:1 Companion Table Twin uses `Canvas.data_table` (virtualized via Proposal 01 — **all 2,600+ regions navigable without an arbitrary 250-row cap**, `F6` canvas↔table cycling via `Canvas.with_table`, and `Enter`-to-zoom).

---

## 6. Host, Scene, Wire & Spec-Runner Changes

### 6.1 Summary of Wire, Buffer, and Host Touchpoints

| Surface | Addition / Refinement | Service Kind / Slot | Rust Files |
|---|---|---|---|
| **Unified Rect + Lasso Gesture** | `canvas-interaction` adds `drag:lasso`, `alt-lasso:none\|poly`, `lasso-step:<dip>`; emits `lasso-change` event | None (wire attr + event) | `host/crates/host-scene/src/{viewport,canvas,scene,render}.rs`, `host/src/scene/mod.rs` |
| **Per-Mark Stroke Width, Dash & Symbol Index** | `layer-stroke-width` (columnar), `layer-stroke-dash-palette`, `layer-stroke-dash-index`, `layer-symbol-index` | Existing service kind `121`, new slots `15`, `16`, `17` (`MAX_LAYER_SLOT = 17`) | `host/crates/host-scene/src/{buffer,canvas,render}.rs` |
| **Zero-Turn Scale Bar & `@map.*` Tokens** | `canvas-scale-bar` attr + `@map.*` tokens in `SceneTokens` & `Advanced.Tokens` | None (0-turn host resolution & paint) | `host/crates/host-scene/src/{canvas,render}.rs`, `host/src/scene/{tokens,mod}.rs` |
| **World-Anchored Raster Underlay** | `layer-kind="images"`, `layer-image-sampling`, quad `x/y/w/h` + raster bindings | Existing service kind `120` (`bind_raster`) | `host/crates/host-scene/src/{canvas,render}.rs`, `host/src/scene/mod.rs` |
| **`.rgeo` Build Validation & Inspector** | Validate `RGEO` v1 header + 32 MiB cap in `validate_asset_file!`; optional `rgeo-info` subcommand | None (CLI build time) | `cli/windows.roc` |
| **Export & Anchored Tooltips** | Reuses Proposal 02 directly (`Canvas.export_png`, `CF_DIBV5`, `overlay-anchor-rect`, `VectorScene` SVG/`roc-pdf`) | Proposal 02 (`123`/`124` reconciled in `docs/allocations.adoc`) | Zero additional host code |

**Zero new Rust crates, zero new Windows DLLs, and zero new `allocations.adoc` service kinds** are required beyond Proposal 02's existing allocations!

### 6.2 Win32 Spec-Runner Upgrades & Map Testing Recipes

Extend `cli/windows.roc:1233-1265` and the host spec runner with five targeted spatial testing verbs so map specs verify real geometry, modifier gestures, and UIA parity deterministically:

| Spec Verb | Grammar | Purpose |
|---|---|---|
| `shift-drag` | `(shift-drag (test-id "map") x0 y0 x1 y1 steps)` | Exercises `Shift+drag` rectangle selection (`brush-change`) in permille coordinates |
| `alt-lasso` | `(alt-lasso (test-id "map") x0 y0 x1 y1 x2 y2 ...)` | Exercises `Alt+drag` freehand polygon lasso (`lasso-change`) over a permille vertex path |
| `click-mark` | `(click-mark (test-id "map") "layer-key" mark-id)` | Resolves mark's projected DIP centroid via `CanvasTransform` and dispatches a real pointer click (no brittle hardcoded screen pixels across DPIs!) |
| `expect-mark-count` | `(expect-mark-count (test-id "map") "layer-key" count)` | Verifies exact visible mark count rendered on a layer |
| `expect-a11y-label` | `(expect-a11y-label (test-id "map") "layer-key" mark-id "expected")` | Verifies `a11y_label(mark) == join_cells(row)` directly against the live `host-a11y` tree |

#### Complete Deterministic Map Spec Recipe (`.scm`)

```scheme
(test "GeoMap: pan, ctrl-wheel zoom, scale bar, Shift+drag select, F6 table twin, Enter-to-zoom"
  (setup
    (window-size 1280 800))
  (steps
    (expect-visible (test-id "geo-map-canvas"))
    (expect-mark-count (test-id "geo-map-canvas") "regions" 12)
    ;; Pan & zoom gestures (0 Roc turns during preview)
    (drag (test-id "geo-map-canvas") 400 400 550 450 6)
    (ctrl-wheel (test-id "geo-map-canvas") 500 500 3)
    (wheel (test-id "geo-map-canvas") 500 500 0 120)
    (key-press (test-id "geo-map-canvas") "+")
    ;; Exact semantic mark click + UIA parity check
    (click-mark (test-id "geo-map-canvas") "regions" 103)
    (expect-a11y-label (test-id "geo-map-canvas") "regions" 103 "Calder, 905 mm")
    (expect-row-selected (list-view "Map regions") "103")
    ;; Modifier-gated world-space rectangle & lasso selection
    (shift-drag (test-id "geo-map-canvas") 250 250 650 600 8)
    (alt-lasso (test-id "geo-map-canvas") 200 200 500 200 400 500)
    ;; Keyboard F6 focus switch -> table twin -> Enter zooms back to feature
    (key-press (test-id "geo-map-canvas") "F6")
    (activate-row (list-view "Map regions") "103")
    ;; Deterministic pixel check on rendered map swatch
    (expect-canvas-pixel (test-id "geo-map-canvas") 640 400 "#3182BD" 6)
    (key-press (test-id "geo-map-canvas") "0")))
```

---

## 7. Accessibility, UIA Parity & WCAG 2.2 Compliance

Geographic maps are notorious accessibility failures on desktop and web. `GeoMap` integrates directly with [Proposal 06 (Windows UIA & AccessKit Parity)](06-windows-uia-and-accesskit-parity.md) to achieve full **WCAG 2.2 AA** and **Narrator / NVDA / JAWS** certification:

1. **UIA Graphics Hierarchy & Virtualization Cap (`host-a11y`):**
   - Interactive `GeoMap` mounts as `Role::GraphicsDocument` with an auto-maintained summary `Name` (e.g., `"Map of Consignments, Jan–Mar 2026, 2,611 regions, largest NSW 2164 Wetherill Park"`).
   - Each labelled `MapLayer` mounts as `Role::GraphicsObject` (`role_description: "region"` / `"flow"` / `"site"`), exposing virtual `Role::GraphicsSymbol` children up to `canvas-a11y-threshold` (default `500`, max `2000`). Above the threshold, `GraphicsObject` announces the total count and directs screen-reader users to press `F6` to navigate the full virtualized Companion Table Twin.
2. **Live Announcements via Proposal 06 `UiaRaiseNotificationEvent` (`a11y-announce`):**
   - `GeoMap` emits polite `a11y-announce` notifications on discrete state transitions (never per-frame during drag):
     - Jump chip / reset: `"Zoomed to Sydney, scale 10 km"` (`activity_id: "roc.map.viewport"`)
     - Rect/lasso selection end: `"Selected 37 regions"` (`activity_id: "roc.map.selection"`)
     - Layer/filter change: `"Showing Coverage layer, 84% rated"` (`activity_id: "roc.map.layer"`)
3. **1:1 Companion Table Twin Parity (Proposal 01 + Proposal 06):**
   - `GeoMap`'s `SplitTableTwin` shares one single row formatter with canvas `a11y.labels`, guaranteeing the invariant `a11y_label(feature) == join_cells(row)` by construction.
   - Because `Canvas.data_table` builds on Proposal 01's virtualized `Ui.list_view` and Proposal 06's `IGridProvider` / `ITableProvider` / `ISelectionProvider` / `IItemContainerProvider`, screen readers can search, sort, and multi-select across **100,000+ geographic features** with stable `RuntimeId`s and zero UIA tree freezes.
4. **Complete Keyboard Model (WCAG 2.1.1):**
   - `Tab` enters `prim-canvas` (rendering the Fluent 2 dual focus ring); `Ctrl+Arrows` pan, `+`/`-` zoom, `0` resets home extent.
   - `ArrowLeft` / `ArrowRight` / `ArrowUp` / `ArrowDown` traverse marks in the Companion Table's active sort order, updating the anchored Fluent Acrylic tooltip (`overlay-anchor-rect`) so keyboard users get the exact same readout as mouse hover.
   - `Space` toggles selection on the focused mark; `Escape` cancels an active lasso/brush or clears selection.
   - `F6` toggles focus between the map canvas and the Companion Table Twin; `Enter` on a table row smoothly pans & zooms the map to that feature.
5. **Non-Color Redundancy & Windows High Contrast (WCAG 1.4.1 & 1.4.11):**
   - Every shipped palette (`ViridisLight`, `ViridisDark`, `PuOr5`, `PuOr7`, `OkabeIto`) is verified by `expect` tests for ≥ 3:1 contrast (fill or separator stroke) and Machado CVD `ΔE₀₀ >= 10.0`.
   - `Coverage` pairs fills with per-mark `dash` patterns (slot `16`) and centroid glyphs (slot `17`).
   - Under Windows High Contrast (`ForcedColors`), `Choropleth` automatically collapses fills to `COLOR_WINDOW` + `1.0 / 2.0 / 3.0` DIP outline-width terciles (slot `15`) and `COLOR_HIGHLIGHT` for selection, respecting the user's system theme while the Table Twin keeps every exact value readable.

---

## 8. Performance & Observatory Budgets

All spatial workloads are gated in `examples/bench` against deterministic Observatory SQLite captures (`docs/observatory.adoc`):

| Benchmark Scenario (`examples/bench`) | Dataset / Workload | Hard Budget | Observatory Verification |
|---|---|---|---|
| `map-3300-choropleth-pan` | 3,300 multi-LOD `.rgeo` postcode polygons (`1280×800`, 150% DPI), 120-frame continuous drag pan | First frame `< 35 ms`; steady-state pan `>= 60 FPS` (`P95 < 12 ms`); `LayerCacheHit >= 95%`; **0 Roc turns** during pan | `Op::LayerCacheHit`, `Op::LayerCacheMiss`, `Op::ExposedStripPx`, turn count `== 0` |
| `map-zoom-scale-bar` | 60-frame smooth wheel/pinch zoom (`1× → 64×`) with live `canvas-scale-bar` + 3-LOD `.rgeo` switching | `P95 < 14 ms`; **0 Roc turns** for scale-bar updates; crisp LOD transition at `max_world_per_px` threshold | Roc turn count `== 0` during zoom preview; LOD selection unit test |
| `map-50k-symbols-atlas` | 50,000 `Symbols` via binary slots `3`/`4`/`8`/`1`/`17` (6-glyph atlas) | First frame `< 40 ms`; hover pick `< 1.5 ms` (flatbush R-tree broad-phase); pan `>= 60 FPS` | Pick latency timer + `Op::LayerCacheHit >= 95%` |
| `map-200-flow-lines` | 200 curved Bézier `FlowLines` using per-mark `stroke_width` (slot `15`) vs. legacy tapered polygons | First frame `< 8 ms`; **> 8× fewer vertices** than tapered polygons; **0** `RGEO` re-encodes on zoom | Vertex count & memory accounting |
| `map-shift-rect-and-alt-lasso` | 60-frame `Shift+drag` rect and 150-vertex `Alt+drag` lasso over 3,300 polygons | Preview `P95 < 4 ms`; **0** `LayerCacheMiss` on world layers; **0 Roc turns** during drag; PIP selection on `End` `< 2 ms` | `Op::LayerCacheMiss == 0`, Roc turn count `== 0` during drag |
| `map-theme-and-hc-flip` | Light → Dark → High Contrast Aquatic on full `GeoMap` using `@map.*` + `@viz.*` tokens | **0 Roc turns** for chrome/base/scale-bar layers; total restyle + repaint `< 15 ms` | Turn counter & frame wall time |
| `map-100k-table-twin-sync` | `GeoMap` + virtualized `Canvas.data_table` (100,000 regions via Proposal 01), scroll + click sync | Table scroll `>= 60 FPS` (**0 Roc turns** on sub-row scroll); click-to-highlight round trip `< 10 ms` | Proposal 01 virtual scroll metrics + Observatory |

---

## 9. Alternatives Considered

| Option | Description | Pros | Cons / Risks | Verdict |
|---|---|---|---|---|
| **A. Embed WebView2 + MapLibre GL / Leaflet** | Host an Edge WebView2 surface inside a window and bridge Roc data over JSON IPC. | Instant access to WebGL vector tiles, 3D tilt, and public street tile ecosystems. | Violates core platform tenets: +150 MB RAM per view, external Edge runtime dependency, Web Mercator lock-in (area distortion), JSON serialization overhead on time scrubbing, broken native Fluent/High-Contrast/UIA parity, and flaky Chromium GPU test infrastructure. | **Rejected** for core platform (apps wanting 3D street-tile globes can use an explicit out-of-tree WebView integration if ever needed). |
| **B. Status Quo: Pure `Canvas.view` DIY** | Keep `0.3.0` canvas primitives as-is and let every app build maps ad hoc. | Zero platform code added. | Proven too costly in production (~1,700-line hand-rolled map views + tapered-polygon hacks + bypassed `Canvas.data_table` + no `Shift+drag`/`Alt+lasso` + no 0-turn scale bar + unvalidated `.rgeo` assets). Every LOB app re-invents broken cartography and skips WCAG/CVD accessibility. | **Rejected** |
| **C. External Pure-Roc Map Package Only (No Tier 1 Primitives)** | Ship `roc-geo-map` externally without modifying `host-scene`, `Canvas.data_table`, or `cli/windows.roc`. | Zero Rust changes. | Cannot solve host-level bottlenecks: plain-drag pan still conflicts with `Shift+drag`/`Alt+lasso`; `stroke_width`/`dash` remain scalar per layer; `Symbols` remains single-glyph; scale bar requires per-frame Roc turns; no world-anchored `Images` underlay; no `.rgeo` build validation; no spec-runner mark/lasso verbs. | **Rejected** as sole path (external packages *should* still own projections & datasets!). |
| **D. Two-Tier: General Spatial Canvas Primitives (Tier 1) + Zero-Cost Pure-Roc `GeoMap` (Tier 2)** | Land 5 compact, general-purpose primitives in `host-scene`/`Canvas`/`Advanced`/`windows.roc`, and bundle pure-Roc data-agnostic `platform/GeoMap.roc`. | Small Rust delta (~900 LOC across existing crates, 0 new crates/DLLs); Tier 1 benefits charts, CAD, floorplans, and diagrams too; Tier 2 costs **0 bytes** when unused (Roc DCE); 100% offline deterministic; full Fluent 2 + WCAG 2.2 + UIA parity; clean seam for external projection/data packages. | Requires disciplined coordination with Proposals 00, 01, 02, and 06 on module taxonomy, shared `BrushState`, `SceneTokens` / `Advanced.Tokens`, and virtualized `Canvas.data_table`. | **RECOMMENDED** |

---

## 10. Phased Delivery Roadmap & Cross-Proposal Coordination

### 10.1 Wave Alignment & Dependency Graph

Proposal 07 slots cleanly into the existing `0.4.0` three-wave rollout without adding blocking critical-path items:

```mermaid
flowchart LR
    W1A["Phase 1 (Wave 1): host-scene Slots 15-17\n(stroke_width, dash palette, symbol_index)"]
    W1B["Phase 2 (Wave 1): Unified Lasso + Scale Bar\n+ @map.* Tokens + LayerKind::Images"]
    W1C["Phase 3 (Wave 1): cli/windows.roc .rgeo\nValidation & Spatial Spec Verbs"]
    W2A["Phase 4 (Wave 2): Upgraded Canvas.data_table\n(on Proposal 01 Grid + Canvas.with_table F6 / Enter-to-Zoom)"]
    W2B["Phase 5 (Wave 2): platform/GeoMap.roc\n(Palettes, Layers, HUD, Table Twin)"]
    W3["Phase 6 (Wave 3): examples/graphics Upgrade\n+ examples/bench + UIA & Golden Suite"]

    W1A --> W2B
    W1B --> W2B
    W1C --> W3
    W2A --> W2B
    W2B --> W3
```

### 10.2 Concrete PR-Sized Implementation Slices

| Phase | Wave | Target Files | Deliverables & Verification Gate |
|---|---|---|---|
| **Phase 1: Columnar Stroke & Symbol Atlas (Slots `15..=17`)** | Wave 1 | `host/crates/host-scene/src/{buffer,canvas,render}.rs`, `platform/{Primitive,AdvancedPrimitives,Canvas}.roc` | Upgrade `stroke_width` to `Column<f32>` (slot `15`), add `stroke_dash_palette` + `stroke_dash_index` (slot `16`), add `symbol_index` (slot `17`). Gate: `buffer.rs` proptests + `canvas.rs` unit tests + `Primitive.roc`/`Canvas.roc` `expect`s green; 0 regression on uniform-stroke benchmarks. |
| **Phase 2: Lasso Gesture, Scale Bar, `@map.*` Tokens & `LayerKind::Images`** | Wave 1 | `host/crates/host-scene/src/{viewport,canvas,scene,render}.rs`, `host/src/scene/{tokens,mod}.rs`, `platform/{Primitive,AdvancedPrimitives,AdvancedTokens,Geometry,Canvas}.roc` | Unify `LassoState` with Proposal 02's `BrushState` (`alt-lasso:poly`, `lasso-change`); implement 0-turn `canvas-scale-bar`; add `@map.*` to `SceneTokens` and `Advanced.Tokens`; add `LayerKind::Images` (reusing `bind_raster` kind `120`); add `Canvas.Geometry.viewport_for_bounds` & `Canvas.hud`. Gate: `viewport.rs` state-machine tests, scale-bar nice-length unit tests, `@map.*` Light/Dark/HC token parity tests, `Geometry.roc` `expect`s green. |
| **Phase 3: `.rgeo` Build Validation & Spatial Spec-Runner Verbs** | Wave 1 | `cli/windows.roc`, `host/src/spec.rs` | Validate `.rgeo` v1 headers + 32 MiB cap in `validate_asset_file!`; add `rgeo-info` CLI helper; add `shift-drag`, `alt-lasso`, `click-mark`, `expect-mark-count`, `expect-a11y-label` spec verbs. Gate: invalid `.rgeo` fixtures rejected at build time; spec parser `expect`s green. |
| **Phase 4: Virtualized 2-Way `Canvas.data_table`** | Wave 2 (after Proposal 01) | `platform/Canvas.roc`, `platform/FluentCollections.roc` | Refine `Canvas.data_table` in place on Proposal 01's virtualized `Ui.list_view`: multi-select, search, sort, cell tones/heat presentations, `on_row_hover`, pinned footer IDs, and `Canvas.with_table` (`F6` focus switch + `Enter`-to-zoom). Gate: 100k-row virtualized companion table spec + Proposal 06 UIA `Probe.cs` grid/selection assertions green. |
| **Phase 5: Pure-Roc `platform/GeoMap.roc`** | Wave 2 | `platform/GeoMap.roc`, `platform/main.roc` | Expose `GeoMap` directly in `platform/main.roc` (`GeoMap.map`, zero `Win.*` or `Ui.map` duplicates per Proposal 00). Implement `PaletteSpec` + WCAG/CVD CIEDE2000 `audit_palette`, all 8 declarative `MapLayer` variants + `CustomLayer` escape hatch, HUD legend/jumps/zoom/attribution chrome, High-Contrast outline-width fallback, and `SplitTableTwin`. Gate: exhaustive `roc test` `expect` suite (WCAG ≥ 3:1 & CVD `ΔE₀₀ >= 10` on all palettes, area-proportional symbol invariant, Bezier flow separation, empty-data safety, DCE binary-size check confirming 0-byte delta on `starter.exe`, plus `roc docs` hygiene gate). |
| **Phase 6: Showcase Migration, Benchmarks & Certification** | Wave 3 | `examples/graphics/src/main.roc` (`regions_page`), `examples/bench/`, `tests/accessibility/Probe.cs`, `docs/ui.adoc` | Following the Examples Suite Stewardship Policy (zero new throwaway example directories), migrate `examples/graphics` `regions_page` to `GeoMap.map` (exercising choropleth, symbols, flows, lasso/rect selection, scale bar, HUD legend, and F6 table twin); add all 7 `examples/bench` spatial scenarios; verify Light/Dark/High-Contrast/150%-DPI goldens and Tier 1/Tier 2 UIA gates. |

### 10.3 Cross-Proposal Coordination Checklist

1. **With Proposal 00 (Module Taxonomy & `roc docs`):** Target direct `import pf.Canvas`, `import pf.GeoMap`, `import pf.Advanced`, and `import pf.Grants` (zero `Win.*` facade, zero duplicate `Ui.map`), refine `Canvas.view`, `Canvas.data_table`, and `Canvas.Geometry` in place, and satisfy the mandatory `When to use` / `Where to start` module header and `roc docs` hygiene gate on `platform/GeoMap.roc`.
2. **With Proposal 02 (`BrushState` & `SceneTokens`):** Land `SelectionGesture` (`BrushState` + `LassoState`) as **one** state machine in `host-scene/src/viewport.rs`, and land `@map.*` in the same Wave 1 `host/src/scene/tokens.rs` + `Advanced.Tokens` expansion as `@viz.*`, `@grid.*`, and `@size.*`/`@space.*`.
3. **With Proposal 01 (`Ui.list_view` / `DataGrid`):** Upgrade `Canvas.data_table` directly onto the new virtualized `Ui.list_view` in Wave 2 so `collections.rs` retirement removes the 250/1,024-row cap for map tables automatically.
4. **With Proposal 06 (UIA Parity):** Route `GeoMap` viewport/selection/filter announcements through Proposal 06's `a11y-announce` (`UiaRaiseNotificationEvent`) attribute and verify `examples/graphics` `regions_page` under `Probe.cs` for `GraphicsDocument`/`GraphicsSymbol` + `ITableProvider`/`ISelectionProvider` parity.
5. **`docs/allocations.adoc`:** Proposal 07 requires **zero** new feature/grant IDs, **zero** new handle kinds, and **zero** new service kinds (`bind_raster = 120`, `bind_buffer = 121` slots `15..=17`, and Proposal 02's export services cover every host interaction cleanly).
