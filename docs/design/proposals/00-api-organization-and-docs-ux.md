# Proposal 00: API Organization, Module Taxonomy, and `roc docs` UX (`0.4.0`)

- **Status:** Proposed (Foundational Wave 0 prerequisite for `integration-0.4.0`)
- **Authoring Scope:** Platform module structure (`platform/main.roc` `exposes`/`requires`, `Grants`, `Canvas`, `Ui` decomposition, `Advanced` sub-namespaces, retirement of `Win`), `roc docs` rendering UX, and cross-proposal API alignment across Proposals 01–07.
- **Policy:** [Pre-1.0 Clean-Design Policy](README.md#pre-10-clean-design-policy-no-backwards-compatibility-baggage) — zero backwards-compatibility shims, zero duplicate aliases, zero vague container names.

---

## Executive Summary

Before `0.4.0` adds virtualized grids, analytical charts, geographic maps, dashboard chrome, enterprise forms, and four opt-in Windows desktop capabilities (Proposals 01–07), `roc-native-windows` needs a clean, intentional top-level API shape built for the **Pit-of-Success Journey**: newcomers opening `roc docs` should immediately find the three core modules every app uses (`Engine`, `Ui`, `Grants`), discover domain suites (`Canvas`, `Charts`, `Dashboard`, `Forms`, `Format`, `GeoMap`) and opt-in OS capabilities (`Files`, `Clipboard`, `Cmd`, `Tcp`, `System`, `Worker`, `Tray`, `Notifications`, `Print`, `SingleInstance`) when they need them, and reach into `Advanced` only when authoring custom primitives, overlays, or worker wire codecs.

An empirical audit of `roc docs` (`roc-nightly-2026-11-26-890d6c8`) against `platform/main.roc` and controlled compiler probes revealed four concrete structural defects in `0.3.0` and one powerful compiler capability that resolves them cleanly:

1. **`Win` is a broken half-facade:** `Win/index.html` renders only **1** sidebar entry (`Win.asset`) and **7 unlinked plain-text type aliases** (`Clipboard : Clipboard`, `Ui : Ui`, ...), while omitting `Engine`, `Worker`, `Advanced`, `Geometry`, `Layout`, and `Wire`. Retiring `Win` completely and moving `asset` to `Ui.asset` establishes one crystal-clear import story: direct `import pf.<Module>`.
2. **`Features` is a vague container word:** The host codebase (`host/src/grants.rs`, `host/crates/host-policy/src/grants.rs`) and `docs/architecture.adoc` already use the sharp domain term **grants**. Renaming `Features` → `Grants` and `native : Features.Config` → `grants : Grants.Config` (with `Grants.none` as the Pit-of-Success zero-authority default) aligns Roc, Rust, and documentation 1-to-1.
3. **`Ui` is overloaded (4,573 lines, 316 symbols) while `Geometry` is duplicated:** Extracting all 69 retained vector graphics / canvas / data-viz symbols (~1,100 lines) out of `Ui` into a dedicated `Canvas` module — and tucking `Geometry` inside `Canvas` as `Canvas.Geometry` — shrinks `Ui` immediately by ~25%, eliminates top-level `Geometry` duplication, and deletes 4 accidentally exposed internal plumbing helpers (`encode_a11y_announce`, `announce_attr`, `surface_input`, `with_raster_binding`).
4. **Unexposed-module aliasing unlocks hierarchical `roc docs` sub-trees:** Controlled `roc docs` probes proved that aliasing an **unexposed** internal `.roc` module inside an exposed namespace module causes `roc docs` to **inline its full documentation as an `<h2>` section, generate a collapsible `<li class="sidebar-type">` sidebar sub-tree, index every nested symbol in search, and typecheck cleanly across package boundaries**. Using this exact compiler mechanism:
   - `Advanced` becomes a crisp facade over 5 modular unexposed files: `Advanced.Primitives`, `Advanced.Tokens`, `Advanced.Overlay`, `Advanced.Layout`, and `Advanced.Wire` — removing top-level `Layout` and `Wire` (both currently 0-sidebar-entry stubs) from the beginner sidebar while actually *improving* their discoverability.
   - `Canvas` absorbs unexposed `Geometry` as `Canvas.Geometry`.
   - `Charts` (Proposal 02) absorbs unexposed `ChartCore` as `Charts.Core`, keeping top-level `exposes` at **11 modules after Wave 0** (down from 14) and **20 clean modules across all of `0.4.0`** (including `GeoMap` from Proposal 07).

---

## 1. Empirical `roc docs` Audit (`roc-nightly-2026-11-26-890d6c8`)

All architectural decisions in this proposal are grounded in running `roc docs` directly on `platform/main.roc` and on isolated compiler probe packages using the pinned toolchain (`roc-nightly-2026-11-26-890d6c8`).

### 1.1 Measured `0.3.0` Module & Symbol Inventory

| Exposed Module (`0.3.0`) | File Lines | Sidebar Entries | Page Values | Page Types | Total Symbols | Audit Findings |
|---|---:|---:|---:|---:|---:|---|
| `Advanced` | 2,279 | 27 | 52 | 135 | 187 | Flat wall mixing tokens, primitives, canvas primitives, and overlays. |
| `Clipboard` | 47 | 1 | 1 | 0 | 1 | Clean; expands with image copy in Proposal 02. |
| `Cmd` | 498 | 10 | 20 | 6 | 26 | Clean, cohesive subprocess API. |
| `Engine` | 1,439 | 110 | 136 | 85 | 221 | Core reactive runtime; references `Layout.{Scroll, Size, Seen}`. |
| `Features` | 103 | 11 | 11 | 2 | 13 | Vague container name; domain already calls these `Grants`. |
| `Files` | 1,316 | 12 | 26 | 28 | 54 | Clean, except `folder_button` and `FileFilter` are duplicated in `Ui`. |
| `Geometry` | 1,296 | 11 | 11 | 6 | 17 | Redundant top-level module; also re-wrapped inside `Ui`. |
| `Layout` | 16 | **0** | 0 | 3 | 3 | Empty sidebar dropdown; only 3 types used by low-level `Engine.on_*`. |
| `System` | 498 | 12 | 13 | 11 | 24 | Clean ambient OS facts/clocks/locale API. |
| `Tcp` | 341 | 12 | 12 | 8 | 20 | Clean, cohesive TCP/TLS API. |
| `Ui` | **4,573** | **100** | **113** | **203** | **316** | Overloaded: mixes Fluent controls, 69 canvas/geometry symbols, and 4 internal plumbing helpers. |
| `Win` | 22 | **1** | 1 | 7 | 8 | Broken half-facade: 1 function (`asset`) + 7 dead unlinked aliases. |
| `Wire` | 58 | **0** | 0 | 13 | 13 | Empty sidebar dropdown; niche custom worker codec protocol. |
| `Worker` | 1,203 | 13 | 30 | 17 | 47 | Clean background worker API. |
| **Total (14 modules)** | **13,689** | **320** | **425** | **607** | **1,032** | |

### 1.2 Empirically Verified `roc docs` Compiler Behaviors

Every rule below was directly observed in the generated HTML of `platform/main.roc` and verified with isolated multi-module probe builds (`roc docs` + cross-package `roc check`):

1. **Exposed-module aliasing produces dead documentation (why `Win` fails):**
   When `M` is listed in `exposes [...]` and another exposed module writes `M : M` (as `Win := [].{ Ui : Ui, Files : Files, ... }` does):
   - `Win/index.html` renders only `<code class="entry-signature-code"><strong>Ui</strong> : <span class="type">Ui</span></code>` — **not a hyperlink**, with **no description** and **no nested members**.
   - `Win`'s sidebar omits all 7 aliases entirely, leaving only `Win.asset`.
   - Meanwhile, all 7 target modules still appear at the top level of the sidebar, duplicating the mental model (`Win.Ui` vs `Ui`).

2. **Unexposed-module aliasing produces full nested documentation (the `Advanced` / `Canvas.Geometry` / `Charts.Core` pattern):**
   When an internal module `InternalMod := [].{ ... }` is **omitted** from `exposes [...]` and an exposed module `Parent := [].{ Sub : InternalMod }` aliases it:
   - `roc docs` **inlines `InternalMod` completely** inside `Parent/index.html` as a first-class `<h2>Sub</h2>` section (`id="Parent.Sub"`) with its doc comment and every child function and type fully expanded (`Parent.Sub.foo`, `Parent.Sub.Bar`).
   - `roc docs` generates a **nested collapsible `<li class="sidebar-type">` sub-tree** in the sidebar under `Parent` — **including for types-only modules like `Layout` and `Wire`**, which previously had `0` sidebar entries when exposed top-level!
   - `search-index.html` and the type-ahead dropdown index every nested symbol under its exact user-facing dotted path (`Advanced.Wire.Sendable`, `Advanced.Layout.Size`, `Advanced.Primitives.box`).
   - Cross-referencing between sibling unexposed modules (e.g., `AdvancedPrimitives` importing `AdvancedTokens.Token`) compiles and renders cleanly across package boundaries (`import pf.Advanced` → `Advanced.Primitives.box({ fill: tok })` where `tok : Advanced.Tokens.Token`).
   - **Compiler authoring rule to document for contributors:** Inside `Parent.roc` itself, any sibling type annotation must reference the imported module name (`InternalMod.Bar`), not the local alias (`Sub.Bar`), because Roc resolves sibling nested-type lookups against the imported module. External callers (`import pf.Parent`) write `Parent.Sub.Bar` seamlessly.
   - **Contrast with inline re-export wrappers:** Writing `Sub := [].{ Size : InternalMod.Size }` instead of `Sub : InternalMod` degrades docs to opaque unexpanded `Size : Size` lines. Always alias the unexposed module directly (`Sub : InternalMod`).

3. **Top-level sidebar ordering is strictly alphabetical:**
   Testing `package [Zebra, Alpha, Nested] {}` confirmed that `roc docs` always renders top-level modules alphabetically (`Alpha`, `Nested`, `Zebra`) regardless of `exposes [...]` order. Therefore, platform documentation **cannot** rely on `exposes [...]` order to guide beginners — module names must be self-explanatory in alphabetical order, top-level module count must stay compact, and guided navigation must live in module headers, `docs/index.adoc`, and `--search-config`.

4. **Within a module page, `roc docs` renders all values first (in source order), then all types (in source order):**
   - Top-level `entry-value` definitions appear first in **exact source declaration order** and populate the module's sidebar list.
   - Top-level `entry-type` definitions appear second in **exact source declaration order**; top-level type aliases (`:`) do **not** appear in the sidebar, whereas nominal types (`:=`) with nested methods or sub-namespaces generate `<li class="sidebar-type">` sidebar sub-trees.
   - Because source declaration order controls rendered order within each section, putting common functions first in `.roc` files directly puts them at the top of both the module page and the sidebar!

5. **Root landing page (`index.html`) limitation on `roc-nightly-2026-11-26-890d6c8`:**
   - `platform/main.roc`'s top-level `##` doc comment and any `README.md` are **not rendered** on `index.html`; `index.html` currently renders only `<div class="index-decoration">` (the Roc polygon SVG), and `platform ""` causes `<h1 class="pkg-full-name">` to render `"main"`.
   - `roc docs` *does* support `--search-config=<file>` (adding curated terms and `Guides & examples` links to search), and every module's `##` doc comment renders full Markdown cleanly at the top of `<Module>/index.html`.
   - Our docs strategy therefore combines: (a) a clean guided `##` overview on `platform/main.roc` (for source readers and future compiler support), (b) a 2-line `When to use` / `Where to start` header on every exposed module page, (c) a `docs/search-config.tsv` file for `roc docs --search-config`, and (d) a Tiered Module Map on the published manual's landing page (`docs/index.adoc`).

---

## 2. Decisive Architectural Decisions (Zero Open Questions)

### Decision 1: Retire `Win` Completely; Standardize on Direct `pf.*` Imports

- **Decision:** Delete `platform/Win.roc` entirely. Remove `Win` from `platform/main.roc` `exposes [...]`. Move `Win.asset : Str -> Str` to `Ui.asset : Str -> Str`.
- **Canonical app import pattern:**
  ```roc
  app [main, grants] {
      pf: "https://github.com/lukewilliamboswell/roc-native-windows/releases/download/0.4.0/..."
  }

  import pf.Engine
  import pf.Grants
  import pf.Ui

  grants = Grants.none
  ```
- **Why this beats keeping a `Win` umbrella:**
  1. `roc docs` empirically proves `Win` is a broken page (1 function + 7 unlinked plain-text lines) that forces users to navigate back to the top-level modules anyway.
  2. `Win` never covered `Engine`, `Worker`, `Advanced`, `Geometry`, `Layout`, or `Wire`, so apps already had to mix `import pf.Win` (`Win.Ui.*`, `Win.Features.*`) with `import pf.Engine` and `import pf.Worker`.
  3. Direct `import pf.Ui`, `import pf.Files`, `import pf.Charts` gives shorter call sites (`Ui.button` instead of `Win.Ui.button`), eliminates 100% of duplicate namespace mental overhead, and matches idiomatic Roc packages.
  4. `Ui.asset` lives beside every consumer of packaged visual/font/shader assets (`Ui.asset_image`, `Ui.PackagedFontProps`, `Ui.ShaderBackdropProps`, `Ui.ShaderViewProps`), while `Cmd.asset` continues to handle packaged executable tools.

### Decision 2: Rename `Features` → `Grants` and `native` → `grants`

- **Decision:** Rename `platform/Features.roc` → `platform/Grants.roc`, rename `platform/FeatureHost.roc` → `platform/GrantHost.roc`, change `platform/main.roc`'s requirement from `native : Features.Config` to `grants : Grants.Config`, rename `Features.Registration` → `Grants.Grant`, and add `Grants.none : Config` alongside `Grants.use : List(Grant) -> Config`.
- **Naming analysis (per Roc Style Guide):**
  - *"Features"* is a textbook vague container word — it obscures both security authority and dead-code stripping.
  - *"Permissions"* implies ambient runtime OS prompts (mobile/browser style), whereas `roc-native-windows` validates and seals a startup table and strips ungranted native code via LTO.
  - *"Capabilities"* collides with runtime object-capability handles (`Engine.File`, `Files.Folder`, `Tcp.Connection`, `Cmd.Process`) minted after user gestures or grants.
  - **`Grants`** is the exact domain word already established across `host/src/grants.rs`, `host/crates/host-policy/src/grants.rs` (`pub struct Grants`, `pub enum Grant`), and `docs/architecture.adoc` (*"Authority is granted at registration and checked first"*, *"the grant table"*).
- **Zero-ABI-impact verification:** `platform/main.roc` exports `"roc_engine_register": register_for_host!`. Renaming the Roc requirement `native` → `grants` changes zero C ABI signatures; Rust updates are limited to user-facing diagnostic strings in `host/crates/host-policy/src/grants.rs` (`Grants.<name>`) and `host/src/effects.rs` / `host/src/grants.rs` / `host/src/raster_bridge.rs`.
- **Pit-of-Success starter ergonomics:**
  ```roc
  # Zero-authority app (default starter template):
  grants = Grants.none

  # App opting into HTTP + Files + Background Workers:
  grants = Grants.use([
      Grants.http({ origins: ["https://api.example.com"] }),
      Grants.files,
      Grants.workers,
  ])
  ```

### Decision 3: Extract `Canvas` From `Ui` (Absorbing `Geometry`) and Clean `Ui`

- **Decision:** Create `platform/Canvas.roc` (`exposes` includes `Canvas`). Remove `Geometry` from `exposes [...]` and alias it inside `Canvas` as `Geometry : Geometry` (`Canvas.Geometry`). Remove all 69 retained vector graphics / canvas / data-viz symbols from `Ui.roc`.
- **No module stuttering:** Rename `Ui.canvas` → `Canvas.view`, `Ui.canvas_data_table` → `Canvas.data_table`, and place Proposal 02's `Canvas.export_png` and `Canvas.copy_button` directly in `Canvas`.
- **Remove accidental internal leaks from `Ui`:**
  - Make `with_raster_binding`, `surface_input`, and `encode_a11y_announce` platform-private.
  - Move `announce_attr` to `Advanced.Primitives.announce_attr` (keeping `Ui.announce` as the high-level public API).
- **Eliminate `Files` / `Ui` duplication:**
  - Remove `Files.folder_button` (keep all interactive UI picker controls — `Ui.file_button`, `Ui.folder_button`, `Ui.file_drop_target` — in `Ui`, while `Files` owns async pickers `Files.pick_files`, `Files.pick_folder` and capability operations on `Files.Folder` / `Files.Bookmark`).
  - Keep `Files.FileFilter` as the single canonical file-filter type (re-used by `Ui.FileButtonProps` and `Files.PickFilesProps` without duplicating a second `Ui.FileFilter` definition).
- **Keep `Ui.shader_view` in `Ui`:** Direct3D pixel-shader views pair with `Ui.ShaderBackdrop` and `Grants.direct3d`, not with the 2D retained vector `Canvas` layer system.
- **Immediate `Ui` impact:** `Ui.roc` drops from **316 symbols (4,573 lines)** to **~238 symbols (~3,200 lines)** in Wave 0 — and stays lean across `0.4.0` because specialized enterprise suites live in `Canvas`, `Charts`, `Dashboard`, `Forms`, and `GeoMap`.

### Decision 4: Structure `Advanced` Into 5 Focused Sub-Namespaces (Absorbing `Wire` & `Layout`)

- **Decision:** Remove `Layout` and `Wire` from `exposes [...]`. Refactor `platform/Advanced.roc` (currently 2,279 lines, 187 flat symbols) into a ~45-line exposed facade aliasing 5 **unexposed** internal `.roc` modules:
  - `Advanced.Primitives` (`platform/AdvancedPrimitives.roc`) — zero-waste scene primitives (`empty`, `box`, `interactive_box`, `text`, `text_literal`, `scroll`, `shape`, `image`, `text_edit`, `layer_spec`, `lift_layer`, `mount_layer`, `layer`, `canvas`, `edges_all`, `edges_xy`, `viewport_rest`, `announce_attr`, plus Proposal 01's `virtual_scroll`, `grid_container`, `grid_item`, `sticky_box`, `draggable`, `drop_zone`, `scroll_to_index`, `VirtualViewport`).
  - `Advanced.Tokens` (`platform/AdvancedTokens.roc`) — host-resolved Fluent 2 semantic `@token` unions (`Token`, `TextStyle`, `TextTone`, `TransitionProp`, `Ease`, `Transition`, `Rgba`, `rgb`, `rgba`, `DataVizPalette`, `data_viz_palette`, `data_viz_hues`, `data_viz_hue`, plus `0.4.0` `@viz.*`, `@map.*`, `@grid.*`, `@dnd.*`, `@scroll.*`, and density scalar tokens).
  - `Advanced.Overlay` (`platform/AdvancedOverlay.roc`) — borderless DirectComposition `OverlayBridge` presenters (`menu_surface`, `flyout`, `tooltip`, `dialog`, `Placement`, `AnchorRect` [Proposal 02], `MenuItem`, `FlyoutProps`, `TooltipProps`, `DialogProps`, `MenuSurfaceProps`).
  - `Advanced.Layout` (`platform/Layout.roc`) — geometry observation payloads (`Scroll`, `Size`, `Seen`) emitted by `Engine.on_scroll`, `Engine.on_size`, and `Engine.on_seen`.
  - `Advanced.Wire` (`platform/Wire.roc`) — custom worker wire-codec protocol (`Sendable`, `Format`, `Enc`, `State`, `Items`, `Fields`, `Entries`, `Error`, `Scope`, `Attachment`, `Field`, `FieldKind`, `Bytes`).
- **Same pattern for `Charts.Core` (Proposal 02):** Keep `platform/ChartCore.roc` unexposed and alias `Core : ChartCore` inside `platform/Charts.roc`. High-level chart consumers use `Charts.line`, `Charts.bar`, etc., while custom chart authors and external packages (`roc-graph-layout`, `roc-pdf`) use `Charts.Core.*` without adding a 21st top-level sidebar entry.

---

## 3. Target Module Taxonomy & Pit-of-Success Journey

### 3.1 Three-Tier Module Taxonomy (`0.4.0` Complete)

| Tier | Module | Grant Required | Purpose & Where It Fits | Target Phase |
|---|---|---|---|---|
| **Tier 1: Core** *(every app)* | `Engine` | None (`Grants.http` for `Engine.http`) | Reactive `Signal`s, `Cell`s, `Table`/`OrderedTable`, queries, boot/env/storage/media, timers, HTTP, app lifecycle | Wave 0 (existing) |
| **Tier 1: Core** *(every app)* | `Ui` | None *(control-specific grants noted in docs)* | Standard Fluent 2 Windows controls, stacks/grids/split panes, dialogs, menus, inputs, images, `Ui.asset`, virtualized `data_grid`/`list_view`/`tree_view`/`tree_grid` | Wave 0 (cleaned) + P01/P03 |
| **Tier 1: Core** *(every app)* | `Grants` | — | Startup capability & link declarations (`Grants.none`, `Grants.use([...])`) | Wave 0 (replaces `Features`) |
| **Tier 2: Rich UI & Data** *(pure Roc, zero grants)* | `Canvas` | None | Retained 2D vector graphics (`Canvas.view`, `Canvas.data_table`, `Canvas.hud`, `Canvas.with_table`, `Canvas.export_png`, `Canvas.Geometry`, layers, zoom/pan/brush/lasso, scale bar) | Wave 0 (from `Ui` + `Geometry`) + P02/P07 |
| **Tier 2: Rich UI & Data** *(pure Roc, zero grants)* | `Charts` | None | Statistical & analytical charts (`line`, `bar`, `area`, `scatter`, `histogram`, `heatmap`, `candlestick`, `sparkline`) + `Charts.Core` | Proposal 02 |
| **Tier 2: Rich UI & Data** *(pure Roc, zero grants)* | `Dashboard` | None | Adaptive shell chrome (`navigation_view`, `breadcrumb_bar`, `command_bar`, `command_palette`, `drawer`, KPI cards, gauges, `skeleton`, `empty_state`, `document_tabs`, `status_bar`, breakpoints, density) | Proposal 03 |
| **Tier 2: Rich UI & Data** *(pure Roc, zero grants)* | `Forms` | None | Enterprise form fields, record-builder `Check` validation, `number_box`, `auto_suggest_box`, `searchable_combo_box`, `tag_picker`, `date_range_picker`, `masked_text_field`, `wizard`/`stepper`, `UndoStack` | Proposal 04 |
| **Tier 2: Rich UI & Data** *(pure Roc, zero grants)* | `Format` | None | Synchronous locale-aware formatting (numbers, currency, compact SI, percent, delta, bytes, duration, Hinnant UTC civil dates, RFC 4180 CSV/TSV) | Proposal 02 |
| **Tier 2: Rich UI & Data** *(pure Roc, zero grants)* | `GeoMap` | None | Data-agnostic thematic geographic maps (`GeoMap.map`, declarative `MapLayer`s, WCAG 2.2 / CVD-verified palettes, High-Contrast outline fallbacks, HUD legend/jumps, synchronized `Canvas.data_table` twin) | Proposal 07 |
| **Tier 3: Native OS & Workers** *(opt-in capabilities)* | `Files` | `Grants.files` | Folder capabilities, bookmarks, async file/folder pickers, scoped writes, worker file builders, canonical `FileFilter` | Wave 0 (existing) |
| **Tier 3: Native OS & Workers** *(opt-in capabilities)* | `Clipboard` | `Grants.clipboard` | App-authored text and `CF_DIBV5`/PNG image copy | Wave 0 + P02 |
| **Tier 3: Native OS & Workers** *(opt-in capabilities)* | `Cmd` | `Grants.cmd` | Subprocess execution and piped streaming from worker tasks | Wave 0 (existing) |
| **Tier 3: Native OS & Workers** *(opt-in capabilities)* | `Tcp` | `Grants.tcp` | Endpoint-granted TCP and TLS connections from worker tasks | Wave 0 (existing) |
| **Tier 3: Native OS & Workers** *(opt-in capabilities)* | `System` | None *(ambient)* | Monotonic/wall clocks, `locale_info`, regional settings, timestamp formatting, CSPRNG, `sleep!`, `machine_id` | Wave 0 + P02/P04 |
| **Tier 3: Native OS & Workers** *(opt-in capabilities)* | `Worker` | `Grants.workers` | Background Roc tasks, streaming tasks, and prepared stateful workers | Wave 0 (existing) |
| **Tier 3: Native OS & Workers** *(opt-in capabilities)* | `Tray` | `Grants.tray` | System tray icon, tray context menu, clean/forced quit commands | Proposal 05 |
| **Tier 3: Native OS & Workers** *(opt-in capabilities)* | `Notifications` | `Grants.notifications` | Native Windows 11 toast notifications and activation/dismissal subscriptions | Proposal 05 |
| **Tier 3: Native OS & Workers** *(opt-in capabilities)* | `Print` | `Grants.print` | User-confirmed native `PrintDlgExW` scene and paginated printing | Proposal 05 |
| **Tier 3: Native OS & Workers** *(opt-in capabilities)* | `SingleInstance` | `Grants.single_instance` | Single-instance activation forwarding (`url` + `launch_files`) | Proposal 05 |
| **Extensibility Seam** *(custom controls & codecs)* | `Advanced` | None | Nested namespaces: `Advanced.Primitives`, `Advanced.Tokens`, `Advanced.Overlay`, `Advanced.Layout`, `Advanced.Wire` | Wave 0 (restructured) + P01/P02/P03/P07 |

### 3.2 1-to-1 Grant ↔ Capability Symmetry Table

Every `Grants.<name>` entry maps to one exact capability boundary — and zero stale grants remain after pure-Roc rewrites:

| `Grants` Entry | Type / Parameter | Paired Module / Surface | Status in `0.4.0` |
|---|---|---|---|
| `Grants.files` | `Grant` | `Files` module, `Ui.{file_button, folder_button, file_drop_target}`, `Boot.launch_files` | Existing (renamed from `Features.files`) |
| `Grants.clipboard` | `Grant` | `Clipboard` module, `Ui.copy_button`, `Canvas.copy_button` | Existing (renamed from `Features.clipboard`) |
| `Grants.cmd` | `Grant` | `Cmd` module (worker subprocesses) | Existing (renamed from `Features.cmd`) |
| `Grants.tcp` | `{ endpoints : List(TcpEndpoint) } -> Grant` | `Tcp` module (worker TCP/TLS) | Existing (renamed from `Features.tcp`) |
| `Grants.http` | `{ origins : List(Str) } -> Grant` | `Engine.http` | Existing (renamed from `Features.http`) |
| `Grants.workers` | `Grant` | `Worker` module | Existing (renamed from `Features.workers`) |
| `Grants.direct3d` | `Grant` | `Ui.shader_view`, `Ui.ShaderBackdrop` | Existing (renamed from `Features.direct3d`) |
| `Grants.image_codecs` | `Grant` | `Ui.asset_image`, `Ui.decode_image` | Existing (renamed from `Features.image_codecs`) |
| `Grants.taskbar` | `Grant` | `Ui.WindowProps.taskbar_progress` | Existing (renamed from `Features.taskbar`) |
| `Grants.tray` | `Grant` | `Tray` module, `Ui.WindowProps.tray` | Added in Proposal 05 |
| `Grants.notifications` | `{ app_id : Str } -> Grant` | `Notifications` module | Added in Proposal 05 |
| `Grants.print` | `Grant` | `Print` module | Added in Proposal 05 |
| `Grants.single_instance` | `{ app_id : Str } -> Grant` | `SingleInstance` module | Added in Proposal 05 |
| ~~`Features.grid`~~ | *(deleted)* | Retired with `host/src/scene/collections.rs`; pure-Roc `Ui.data_grid` needs zero grant | **Deleted** in Proposal 01 Wave 3 |

*(Note: `Grants.grid` stays temporarily during Wave 0 until Proposal 01 retires `host/src/scene/collections.rs` in Wave 3, at which point `Grants.grid` and `roc_windows_register_grid` are deleted cleanly with no stub left behind.)*

---

## 4. Exact Before / After `roc docs` Sidebar & `platform/main.roc`

### 4.1 Before vs. After `roc docs` Sidebar Comparison

Because `roc docs` sorts top-level modules alphabetically, here is the **exact** rendered sidebar users see:

```text
BEFORE (0.3.0 — 14 flat modules, broken facade, 2 empty dropdowns, overloaded Ui)
├── Advanced          (27 flat fns; 187 flat symbols)
├── Clipboard         (1 fn)
├── Cmd               (10 entries)
├── Engine            (110 entries)
├── Features          (11 entries — vague name)
├── Files             (12 entries — duplicates folder_button/FileFilter)
├── Geometry          (11 entries — duplicates Ui.geometry_*)
├── Layout            (0 entries! — empty dropdown)
├── System            (12 entries)
├── Tcp               (12 entries)
├── Ui                (100 entries; 316 symbols — includes 69 canvas/geom + 4 internal leaks)
├── Win               (1 entry: asset — 7 dead unlinked aliases!)
├── Wire              (0 entries! — empty dropdown)
└── Worker            (13 entries)

AFTER WAVE 0 (Proposal 00 executed — 11 crisp modules, zero dead/empty entries)
├── Advanced
│   ├── Primitives    (box, interactive_box, text, scroll, shape, image, text_edit, canvas, layer, ...)
│   ├── Tokens        (rgb, rgba, data_viz_palette, Token, TextStyle, TextTone, Transition, ...)
│   ├── Overlay       (menu_surface, flyout, tooltip, dialog, Placement, MenuItem, ...)
│   ├── Layout        (Scroll, Size, Seen)
│   └── Wire          (Sendable, Format, Enc, State, ..., Bytes)
├── Canvas
│   ├── view, data_table, viewport_rest, data_viz, data_viz_hue, rgb, rgba, world_rect
│   └── Geometry      (build, from_svg, from_bytes, arc, unit_circle, unit_square, WorldRect, ...)
├── Clipboard         (text)
├── Cmd               (new, asset, Command.*, Process.*)
├── Engine            (core reactive runtime)
├── Files             (pick_files, pick_folder, open_bookmark, open_folder_at, open_file_at, build!, Folder.*, Bookmark.*)
├── Grants            (none, use, files, http, tcp, cmd, workers, clipboard, direct3d, image_codecs, taskbar, grid)
├── System            (monotonic, locale_info, regional_settings, format_timestamps, secure_random, ...)
├── Tcp               (connect_tls!, connect!, kind, Connection.*)
├── Ui                (~82 focused Fluent 2 controls + asset; zero canvas bloat, zero internal leaks)
└── Worker            (task, resource, stream, preparation, ...)

AFTER ALL 0.4.0 PROPOSALS (20 cohesive modules — zero Win/Geometry/Layout/Wire/ChartCore/Features clutter)
├── Advanced          (Primitives, Tokens, Overlay, Layout, Wire)
├── Canvas            (view, data_table, hud, with_table, export_png, copy_button, ..., Geometry)
├── Charts            (line, bar, area, scatter, histogram, heatmap, candlestick, sparkline, ..., Core)
├── Clipboard         (text, copy_canvas, copy_png_bytes)
├── Cmd               (new, asset, Command.*, Process.*)
├── Dashboard         (navigation_view, breadcrumb_bar, command_bar, command_palette, drawer, kpi_card, gauge, ...)
├── Engine            (core reactive runtime + media_changes + Boot.url / Boot.launch_files)
├── Files             (pick_files, pick_folder, Folder.*, Bookmark.*, build!)
├── Format            (number, integer, compact, currency, percent, delta, bytes, duration_ms, utc_from_unix_ms, csv_table, ...)
├── Forms             (field, section, Check, number_box, auto_suggest_box, searchable_combo_box, tag_picker, date_range_picker, ...)
├── GeoMap            (map, audit_palette, high_contrast_stroke_widths, MapLayer, PaletteSpec, ...)
├── Grants            (none, use, files, http, tcp, cmd, workers, clipboard, direct3d, image_codecs, taskbar, tray, notifications, print, single_instance)
├── Notifications     (send, dismiss, dismiss_group, clear_all, status, events)
├── Print             (scene, pages)
├── SingleInstance    (activations)
├── System            (locale_info, monotonic, regional_settings, format_timestamps, secure_random, ...)
├── Tcp               (connect_tls!, connect!, Connection.*)
├── Tray              (quit, force_quit, Props, MenuProps, Event, IconSource)
├── Ui                (Fluent 2 controls, asset, dialog, anchored_tooltip, anchored_flyout, data_grid, list_view, tree_view, tree_grid)
└── Worker            (task, resource, stream, preparation)
```

### 4.2 Exact `platform/main.roc` Header (`exposes` & `requires`)

#### Wave 0 (`0.4.0` Foundation — Immediately After Proposal 00 Migration)

```roc
## A native Windows desktop platform powered by DirectComposition, Fluent 2,
## and roc-signals.
##
## ## Where to Start
##
## - **Tier 1 (Core — every app):** `Engine` (reactive state & lifecycle),
##   `Ui` (Fluent 2 controls & `Ui.asset`), and `Grants` (startup capability
##   grants; start with `grants = Grants.none`).
## - **Tier 2 (Rich UI & Data — pure Roc, zero grants):** `Canvas` (retained
##   2D vector graphics & `Canvas.Geometry`), plus `Charts`, `Dashboard`,
##   `Forms`, `Format`, and `GeoMap` as `0.4.0` lands.
## - **Tier 3 (Opt-in OS & Workers):** `Files`, `Clipboard`, `Cmd`, `Tcp`,
##   `System`, and `Worker` (plus `Tray`, `Notifications`, `Print`, and
##   `SingleInstance` in `0.4.0`).
## - **Low-Level Extensibility:** `Advanced` (`Primitives`, `Tokens`,
##   `Overlay`, `Layout`, `Wire`) for custom controls and handwritten codecs.
platform ""
	requires {
		[Store : st] for main : Engine.Program(st),
		grants : Grants.Config
	}
	exposes [
		Advanced,
		Canvas,
		Clipboard,
		Cmd,
		Engine,
		Files,
		Grants,
		System,
		Tcp,
		Ui,
		Worker,
	]
```

#### Target `0.4.0` Complete `exposes`

```roc
	exposes [
		Advanced,
		Canvas,
		Charts,
		Clipboard,
		Cmd,
		Dashboard,
		Engine,
		Files,
		Format,
		Forms,
		GeoMap,
		Grants,
		Notifications,
		Print,
		SingleInstance,
		System,
		Tcp,
		Tray,
		Ui,
		Worker,
	]
```

And in `platform/main.roc`, `register_for_host!` updates cleanly from `FeatureHost.run_all!(native)` to `GrantHost.run_all!(grants)`.

---

## 5. Complete Symbol Relocation Table

Every relocated, renamed, consolidated, or hidden symbol across `Ui`, `Win`, `Features`, `Geometry`, `Layout`, `Wire`, `Files`, and `Advanced`:

### 5.1 `Win` (Retired Completely)

| Old Symbol (`0.3.0`) | New Canonical Path (`0.4.0`) | Action |
|---|---|---|
| `Win.asset` | `Ui.asset` | Relocated to `Ui` (beside `Ui.asset_image`, fonts, shaders) |
| `Win.Ui` | `Ui` (`import pf.Ui`) | Deleted alias — import `pf.Ui` directly |
| `Win.Features` | `Grants` (`import pf.Grants`) | Deleted alias & renamed module |
| `Win.Files` | `Files` (`import pf.Files`) | Deleted alias — import `pf.Files` directly |
| `Win.Clipboard` | `Clipboard` (`import pf.Clipboard`) | Deleted alias — import `pf.Clipboard` directly |
| `Win.Cmd` | `Cmd` (`import pf.Cmd`) | Deleted alias — import `pf.Cmd` directly |
| `Win.System` | `System` (`import pf.System`) | Deleted alias — import `pf.System` directly |
| `Win.Tcp` | `Tcp` (`import pf.Tcp`) | Deleted alias — import `pf.Tcp` directly |

### 5.2 `Features` → `Grants`

| Old Symbol (`0.3.0`) | New Canonical Path (`0.4.0`) | Action |
|---|---|---|
| `requires { native : Features.Config }` | `requires { grants : Grants.Config }` | Renamed platform requirement |
| `Features.Config` | `Grants.Config` | Renamed module |
| `Features.Registration` | `Grants.Grant` | Renamed type (eliminates vague `Registration`) |
| `Features.use([])` | `Grants.none` (and `Grants.use : List(Grant) -> Config`) | Added `Grants.none` default constant |
| `Features.{direct3d, http, image_codecs, files, workers, taskbar, clipboard, cmd, tcp}` | `Grants.{direct3d, http, image_codecs, files, workers, taskbar, clipboard, cmd, tcp}` | Renamed module; identical entry names |
| `Features.grid` | `Grants.grid` (Wave 0) → **Deleted** (Proposal 01 Wave 3) | Retired cleanly once `collections.rs` is deleted |

### 5.3 `Ui` + `Geometry` → `Canvas` & Clean `Ui`

| Old Symbol (`0.3.0`) | New Canonical Path (`0.4.0`) | Action |
|---|---|---|
| `Ui.canvas` | `Canvas.view` | Moved to `Canvas`; renamed to avoid module stuttering |
| `Ui.canvas_data_table` | `Canvas.data_table` | Moved to `Canvas`; renamed to avoid module stuttering |
| `Ui.CanvasProps`, `Ui.CanvasLayer`, `Ui.CanvasSize`, `Ui.CanvasFit`, `Ui.CanvasYAxis`, `Ui.CanvasCache`, `Ui.CanvasInteraction`, `Ui.CanvasInteractionProps`, `Ui.CanvasTableColumn`, `Ui.CanvasDataTableProps` | `Canvas.{CanvasProps, Layer, Size, Fit, YAxis, Cache, Interaction, InteractionProps, TableColumn, DataTableProps}` | Moved to `Canvas`; trimmed redundant `Canvas` prefixes where unambiguous (keeping `CanvasProps` clear) |
| `Ui.viewport_rest`, `Ui.Viewport`, `Ui.ViewportPhase`, `Ui.ViewportSource`, `Ui.ViewportChange`, `Ui.ViewportDecodeError`, `Ui.ViewportMotion`, `Ui.PanBounds`, `Ui.WheelMode` | `Canvas.{viewport_rest, Viewport, ViewportPhase, ViewportSource, ViewportChange, ViewportDecodeError, ViewportMotion, PanBounds, WheelMode}` | Moved to `Canvas` |
| `Ui.rgb`, `Ui.rgba`, `Ui.Rgba`, `Ui.data_viz`, `Ui.data_viz_hue`, `Ui.DataVizTokens` | `Canvas.{rgb, rgba, Rgba, data_viz, data_viz_hue, DataVizTokens}` | Moved to `Canvas` (also available in `Advanced.Tokens`) |
| `Ui.PointerKind`, `Ui.KeyMods`, `Ui.MarkEventKind`, `Ui.MarkEvent`, `Ui.MarkDecodeError`, `Ui.BufferError`, `Ui.BufferErrorEvent`, `Ui.BufferErrorDecodeError`, `Ui.Channel`, `Ui.MarkColor`, `Ui.Gradient`, `Ui.GradientStop`, `Ui.HoverStyle`, `Ui.LayerKind`, `Ui.SymbolMarks`, `Ui.LabelMarks`, `Ui.LabelAnchor`, `Ui.LabelPriority`, `Ui.SizeSpace`, `Ui.Visibility`, `Ui.MarkOrder`, `Ui.MarkIds`, `Ui.LayerA11y`, `Ui.LayerSpace`, `Ui.PickMode`, `Ui.StrokeJoin`, `Ui.StrokeCap`, `Ui.FillRule`, `Ui.StrokeScaling`, `Ui.PointerEvent`, `Ui.PointerDecodeError`, `Ui.GeometrySource` | `Canvas.<SameName>` | Moved to `Canvas` |
| Top-level `Geometry` module + `Ui.{Geometry, GeometryError, SvgParseError, WorldRect, PathEl, Feature, SvgFeature, world_rect, geometry, geometry_from_svg, geometry_from_bytes, geometry_arc, unit_circle, unit_square}` | `Canvas.Geometry` (aliased unexposed `platform/Geometry.roc`: `Canvas.Geometry.{build, from_svg, from_bytes, arc, unit_circle, unit_square, empty, to_bytes, WorldRect, PathEl, Feature, SvgFeature, GeometryError, SvgParseError}`) + convenience `Canvas.world_rect` | Removed top-level `Geometry` from `exposes`; removed 14 duplicate `Ui.geometry_*` wrappers |
| `Ui.with_raster_binding` | *(platform-private in `Ui.roc`)* | Internal host-binding helper; removed from public API |
| `Ui.surface_input` | *(platform-private in `Ui.roc`)* | Internal `Attr` encoder; removed from public API (`Ui.SurfaceInput` props type stays public) |
| `Ui.encode_a11y_announce` | *(platform-private in `FluentLayout.roc`)* | Internal wire encoder; removed from public API |
| `Ui.announce_attr` | `Advanced.Primitives.announce_attr` | Low-level `Attr` helper moved to `Advanced.Primitives`; `Ui.announce` remains the high-level `Ui` API |
| `Files.folder_button` | `Ui.folder_button` *(single canonical location)* | Removed duplicate from `Files`; all UI controls stay in `Ui` |
| `Ui.FileFilter` | `Files.FileFilter` *(single canonical type)* | Removed duplicate definition; `Ui.FileButtonProps` uses `Files.FileFilter` |
| `Ui.StatusPart`, `Ui.StatusBarProps` | **Deleted** in Proposal 03 (replaced by `Dashboard.status_bar`) | Retired when Win32 `STATUSCLASSNAMEW` is removed |

### 5.4 `Wire`, `Layout`, and `Advanced` → Structured `Advanced.*`

| Old Symbol (`0.3.0`) | New Canonical Path (`0.4.0`) | Action |
|---|---|---|
| Top-level `Wire` (`Wire.Sendable`, `Wire.Format`, `Wire.Enc`, `Wire.State`, `Wire.Items`, `Wire.Fields`, `Wire.Entries`, `Wire.Error`, `Wire.Scope`, `Wire.Attachment`, `Wire.Field`, `Wire.FieldKind`, `Wire.Bytes`) | `Advanced.Wire.*` | Removed `Wire` from `exposes`; aliased unexposed `platform/Wire.roc` inside `Advanced` |
| Top-level `Layout` (`Layout.Scroll`, `Layout.Size`, `Layout.Seen`) | `Advanced.Layout.*` | Removed `Layout` from `exposes`; aliased unexposed `platform/Layout.roc` inside `Advanced` |
| `Advanced.{rgb, rgba, Rgba, data_viz_palette, data_viz_hues, data_viz_hue, DataVizPalette, Token, TextStyle, TextTone, TransitionProp, Ease, Transition}` | `Advanced.Tokens.*` | Split into unexposed `platform/AdvancedTokens.roc` |
| `Advanced.{empty, box, interactive_box, text, text_literal, scroll, shape, image, text_edit, layer_spec, lift_layer, mount_layer, layer, canvas, edges_all, edges_xy, viewport_rest}` + layout/paint/a11y/input/canvas-primitive types | `Advanced.Primitives.*` | Split into unexposed `platform/AdvancedPrimitives.roc` |
| `Advanced.{menu_surface, flyout, tooltip, dialog, Glyph, CommandIcon, Placement, TooltipVisibility, MenuActionProps, MenuToggleProps, MenuSubmenuProps, MenuItem, MenuSurfaceProps, FlyoutProps, TooltipProps, DialogProps}` | `Advanced.Overlay.*` | Split into unexposed `platform/AdvancedOverlay.roc` |

---

## 6. Intra-Module Documentation & `roc docs` UX Conventions

Because `roc docs` renders top-level functions in exact source declaration order before types, and sorts modules alphabetically, every exposed module in `platform/` MUST follow these four rules:

### 6.1 Mandatory Two-Line Module Header

Every exposed module doc comment starts with a crisp one-line summary followed immediately by `**When to use:**` and `**Where to start:**` (referencing the required `Grants.*` entry if any):

```roc
## Native Fluent 2 Windows controls, layout containers, dialogs, and packaged assets.
##
## **When to use:** Building standard application screens, forms, menus, and dialogs.
## **Where to start:** Wrap your root in `Ui.window`, compose layout with `Ui.vstack` /
## `Ui.hstack`, and display content with `Ui.text`, `Ui.button`, and `Ui.text_field`.
```

```roc
## Folder capabilities, persisted bookmarks, async pickers, and worker file builders.
##
## **When to use:** Reading or writing user-chosen files/folders or building files in workers.
## **Where to start:** Add `Grants.files` to `grants`, then call `Files.pick_files`,
## `Files.pick_folder`, or mount `Ui.file_button` / `Ui.folder_button`.
```

### 6.2 Common-First Source Declaration Ordering

Within each `.roc` module, declare functions and their paired `*Props` records in **Pit-of-Success frequency order** (most common 80% tasks first, specialized controls second, low-level utilities last). For `Ui.roc`:

1. **App Shell & Assets (First in sidebar!):** `window`, `asset`, `vstack`, `hstack`, `text`, `button`, `text_field`, `panel`, `scroll_view`, `spacer`, `empty`, `divider`
2. **Layout Containers:** `flex`, `wrap`, `grid`, `split_pane`, `controlled_split_pane`, `split_value`, `windows`
3. **Typography & Status:** `text_with`, `icon`, `badge`, `info_bar`, `progress_bar`, `progress_ring`, `status_text`, `announce`
4. **Actions, Menus & Overlays:** `dialog`, `flyout`, `tooltip`, `anchored_tooltip`, `anchored_flyout`, `menu_button`, `context_menu`, `toolbar`, `toolbar_button`, `toolbar_separator`, `copy_button`, `link`, `expander`
5. **Inputs & Pickers:** `text_area`, `search_box`, `checkbox`, `toggle_switch`, `aggregate_checkbox`, `slider`, `range_slider`, `combo_box`, `list_box`, `radio_group`, `date_picker`, `date_field`, `time_picker`, `time_field`, `option`, `options`, `options_s`, `radio`, `radios`
6. **Collections & Navigation:** `tabs`, `tab`, `tab_with`, `tab_list`, `list_view`, `list_group`, `list_row`, `list_cell`, `data_grid`, `grid_row`, `grid_cell`, `tree_view`, `tree_grid`, `tree_node`, `tree_nodes`, `tree_literal`, `rows_by`
7. **Files, Images & Shaders:** `file_button`, `folder_button`, `file_drop_target`, `asset_image`, `image`, `raster`, `decode_image`, `shader_view`

Because `roc docs` renders values in declaration order and types in declaration order, co-locating each `*Props` record immediately above its builder keeps source files readable **and** orders both the functions list and the types list from most common to most specialized.

### 6.3 Landing Page, `--search-config`, and Manual Integration

1. **Curated `docs/search-config.tsv`:** Maintain a checked-in TSV passed to `roc docs --search-config=docs/search-config.tsv` that adds `Guides & examples` entries pointing to the AsciiDoc manual (`Create a Windows app`, `Capability grants`, `Fluent 2 controls`, `Canvas & charts`, `Advanced authoring seam`) and curated beginner search synonyms (e.g., searching `"permissions"` or `"capabilities"` surfaces `Grants`; searching `"svg"` or `"vector"` surfaces `Canvas.Geometry`; searching `"map"` or `"choropleth"` surfaces `GeoMap`; searching `"table"` surfaces `Ui.data_grid`; searching `"csv"` surfaces `Format.csv_table`).
2. **Published Manual Front Door (`docs/index.adoc`):** Add the compact 3-Tier Module Map table directly to `docs/index.adoc` so newcomers browsing GitHub Pages see the Pit-of-Success progression immediately.
3. **Automated `roc docs` Hygiene Gate (`scripts/build.roc`):** Add a fast docs verification step that runs `roc docs` into a temporary build folder and asserts:
   - Zero exposed modules have `0` sidebar entries.
   - Zero exposed modules contain unlinked exposed-module alias facades (preventing regressions like `Win`).
   - Every exposed module page renders both `When to use:` and `Where to start:` in its `.module-doc`.
   - Zero unexposed internal plumbing functions (`encode_a11y_announce`, `with_raster_binding`, `surface_input`) appear in `Ui`.

---

## 7. Cross-Proposal Alignment Checklist (Proposals 01–07)

When implementing Proposals 01–07 on `integration-0.4.0`, apply these exact alignments so all seven proposals compose into one seamless API:

| Proposal | Exact Alignments Required With Proposal 00 |
|---|---|
| **01 — Virtual Grid & Layout** | 1. Place `virtual_scroll`, `grid_container`, `grid_item`, `sticky_box`, `draggable`, `drop_zone`, `scroll_to_index`, and `VirtualViewport` in `Advanced.Primitives` (not flat `Advanced` or `Win.Advanced`).<br>2. Place `@grid.*`, `@dnd.*`, `@scroll.*` tokens in `Advanced.Tokens`.<br>3. Delete `Grants.grid` (formerly `Win.Features.grid`) and `roc_windows_register_grid` in Wave 3 when `host/src/scene/collections.rs` is retired.<br>4. **Unify CSV export:** Drop `Ui.format_csv` from Proposal 01; route grid CSV export through Proposal 02's single canonical `Format.csv_table` / `Format.csv_row` (eliminating duplicate RFC 4180 CSV serializers). |
| **02 — Canvas & Charts** | 1. Place all 5 canvas upgrades (`layer-clip`, axis-locked X/Y zoom, brush-drag, label typography/rotation, `@viz.*` bindings), `Canvas.export_png`, and `Canvas.copy_button` in `Canvas` (not `Ui`).<br>2. Place `@viz.*` theme tokens in `Advanced.Tokens`.<br>3. Place `overlay-anchor-rect` / `AnchorRect` in `Advanced.Overlay` and high-level `Ui.anchored_tooltip` / `Ui.anchored_flyout` in `Ui`.<br>4. Keep `platform/ChartCore.roc` **unexposed** and alias `Core : ChartCore` inside `platform/Charts.roc` (`Charts.Core.*`) — do NOT add `ChartCore` to `exposes [...]`.<br>5. Use direct `import pf.Format` and `import pf.Charts` (no `Win.Format` / `Win.Charts` / `Win.ChartCore`).<br>6. Pair `Clipboard.copy_canvas` with `Canvas.ExportPngProps` and `Grants.clipboard`. |
| **03 — Dashboard & Density** | 1. Expose `Dashboard` directly in `platform/main.roc` (`import pf.Dashboard`; no `Win.Dashboard`).<br>2. Place `@size.*`, `@space.*`, `@text.*` density scalar tokens in `Advanced.Tokens`.<br>3. Delete `Ui.StatusPart` and `Ui.StatusBarProps` cleanly when pure-Roc `Dashboard.status_bar` replaces Win32 `STATUSCLASSNAMEW`.<br>4. Build modernized `Ui.dialog` over `Advanced.Overlay`'s `FluentOverlays.hosted_dialog`. |
| **04 — Enterprise Forms** | 1. Expose `Forms` directly in `platform/main.roc` (`import pf.Forms`; no `Win.Forms`).<br>2. Share one canonical 4-tone `Feedback` union between `Ui` (e.g., `Ui.data_grid` inline cell validation) and `Forms` (`Forms.field`), avoiding duplicate `Ui.Feedback` vs `Forms.Feedback` types.<br>3. Coordinate `System.LocaleInfo` additions (`first_day_of_week`) once in `System` alongside Proposal 02. |
| **05 — Desktop Features** | 1. Add `Grants.tray`, `Grants.notifications({ app_id })`, `Grants.print`, and `Grants.single_instance({ app_id })` to `platform/Grants.roc` (replacing `Win.Features.*`).<br>2. Expose `Tray`, `Notifications`, `Print`, and `SingleInstance` directly in `platform/main.roc` (no `Win.*` re-exports).<br>3. Format `host-policy` diagnostics and `check_linked_features!` comments against `Grants.<name>`. |
| **06 — Windows UIA Parity** | 1. Author new UIA probe scenarios and test apps using direct `import pf.Ui`, `import pf.Canvas`, `import pf.Grants` (no `Win.*`).<br>2. Expose any custom-control announcement attribute helper in `Advanced.Primitives.announce_attr`, keeping `encode_a11y_announce` private. |
| **07 — Geographic Map & Spatial Canvas** | 1. Place all Tier 1 spatial canvas upgrades (`alt-lasso` / `LassoEvent`, per-mark `stroke_width` / `dash_palette` / `dash_index` / `symbol_index`, `canvas-scale-bar`, `LayerKind::Images`, `Canvas.hud`, `Canvas.with_table`) in `Canvas` (refining `Canvas.view` and `Canvas.data_table` in place rather than `Ui.canvas` / `Ui.canvas_data_table`), and add `viewport_for_bounds` to `Canvas.Geometry` (unexposed `platform/Geometry.roc`).<br>2. Place `@map.*` theme tokens in `Advanced.Tokens` (`SceneTokens` + `Advanced.Tokens.Token`) alongside `@viz.*`, `@grid.*`, and density scalar tokens.<br>3. Expose `GeoMap` directly in `platform/main.roc` (`import pf.GeoMap`, canonical entry point `GeoMap.map`; no `Win.GeoMap` alias and no redundant `Ui.map` duplicate in `Ui.roc`).<br>4. Reference `Grants.http` (not `Win.Features.http`) for optional caller-supplied tile fetches, and route all spatial showcases and benchmarks into `examples/graphics` (`regions_page`) and `examples/bench` per the Examples Suite Stewardship Policy. |

---

## 8. Examples Suite Upgrades (No Example Bloat)

Following the [Examples Suite Stewardship Policy](README.md#examples-suite-stewardship-policy-no-example-bloat), Wave 0 creates **zero new example directories**. Instead, all **13 existing showcase applications** (`34` `.roc` files) are upgraded in place so every single example teaches the Pit-of-Success API organization from line 1:

### 8.1 Canonical Line-1 Upgrade Pattern Across All 13 Examples

Every example transitions from the split `Win.*` / `native` pattern to direct `pf.*` imports and `grants`:

```roc
# BEFORE (0.3.0)
app [main, native] { pf: platform "../../platform/main.roc" }

import pf.Engine exposing [Elem, Signal]
import pf.Win

native = Win.Features.use([])
# ... Win.Ui.asset_image(Engine.const(Win.asset("app-art")), ...)

# AFTER (0.4.0 Wave 0)
app [main, grants] { pf: platform "../../platform/main.roc" }

import pf.Engine exposing [Elem, Signal]
import pf.Grants
import pf.Ui

grants = Grants.none
# ... Ui.asset_image(Engine.const(Ui.asset("app-art")), ...)
```

### 8.2 Example-by-Example Wave 0 Migration Map

| Example Group | Files | Wave 0 API Organization Upgrades |
|---|---|---|
| **Zero-Grant Entry Points** (`variants`, plus `cli/windows.roc` new-app scaffold) | 3 + CLI | Switch to `grants = Grants.none`, direct `import pf.{Engine, Grants, Ui}` — proving a working Fluent 2 desktop app needs zero capability grants. |
| **Core Tutorial Apps** (`counter`, `starter`, `todos`, `appearance`) | 12 | Replace `import pf.Win` / `Win.Ui.*` / `Win.asset(...)` / `Win.Features.*` with direct `import pf.{Engine, Grants, Ui}` and `Ui.asset(...)`; keep `Grants.use([Grants.image_codecs])` (and `Grants.direct3d` in `appearance`) explicit and auditable. |
| **Capability Showcases** (`files`, `http`, `programs`, `tcp`, `workers`) | 15 | Import each capability module directly alongside its matching grant (`import pf.Files` ↔ `Grants.files`, `import pf.Cmd` ↔ `Grants.cmd`, `import pf.Tcp` ↔ `Grants.tcp`, `import pf.Clipboard` ↔ `Grants.clipboard`, `import pf.Worker` ↔ `Grants.workers`); switch `Files.folder_button` callers to canonical `Ui.folder_button` and `Files.FileFilter`. |
| **Vector Graphics Showcase** (`graphics`) | 6 | Migrate from `Win.Ui.{canvas, geometry_*, world_rect, data_viz, ...}` to direct `import pf.Canvas` (`Canvas.view`, `Canvas.data_table`, `Canvas.Geometry.{build, from_svg, arc, unit_circle, WorldRect}`, `Canvas.data_viz`), keeping `grants = Grants.none` for pure vector rendering. |
| **Full Control & Extensibility Gallery** (`fluent`, `bench`) | 6 | Migrate standard controls to direct `pf.Ui`, vector demos to `pf.Canvas`, and any low-level primitive/token/overlay demonstrations to structured `import pf.Advanced` (`Advanced.Primitives.*`, `Advanced.Tokens.*`, `Advanced.Overlay.*`, `Advanced.Layout.*`). |

Downstream Proposals 01–07 build directly onto these same 13 upgraded apps per the [Examples Coverage Matrix](README.md#examples-coverage-matrix-040-proposals-0007), ensuring 100% API coverage with zero throwaway examples.

---

## 9. Phased Wave 0 Migration Plan (Execute Before Proposals 01–07)

Run Proposal 00 as a single, self-contained **Wave 0** sequence on `integration-0.4.0` before branching Proposals 01–07, so every downstream feature branch writes directly against the final module taxonomy with zero merge churn.

### Measured Repository Touchpoints

| Area | Current Touchpoints | Migration Work |
|---|---|---|
| `platform/` | 14 exposed `.roc` files | Retire `Win.roc`; rename `Features.roc`→`Grants.roc` & `FeatureHost.roc`→`GrantHost.roc`; extract `Canvas.roc` (aliasing unexposed `Geometry.roc`); split `Advanced.roc` into `Advanced{Primitives,Tokens,Overlay}.roc` + alias `Layout.roc`/`Wire.roc`; reorder `Ui.roc` & hide internal helpers; update `main.roc`. |
| `host/` | 21 `.rs` files (diagnostics/comments only; 0 ABI changes) | Update `host/crates/host-policy/src/grants.rs` `Display` (`Win.Features.*` → `Grants.*`), error strings in `host/src/{effects,grants,raster_bridge}.rs`, and doc comments. |
| `examples/` | 34 `.roc` files (`Win.*` & `native = Features.use(...)`) | Mechanical cutover to `app [main, grants]`, direct `import pf.{Engine, Grants, Ui, Canvas, Files, ...}`, `grants = Grants.none` / `Grants.use([...])`, `Ui.asset(...)`, and `Canvas.view` / `Canvas.Geometry.*`. |
| `tests/` | 12 `.roc` files (including `tests/forged-registration/`, `tests/cmd-ungranted/`, `tests/native-input/`) | Update imports and `grants = Grants.use([...])`; verify forged-registration negative tests still fail identically against `Grants.Grant`. |
| `cli/` | `cli/windows.roc` (starter template generator + error hints) | Update scaffold template to `app [main, grants]`, `import pf.{Engine, Grants, Ui}`, `grants = Grants.none`, `Ui.*`; update diagnostic hint strings. |
| `scripts/` | `scripts/build.roc` | Update `check_linked_features!` comments/labels to `Grants.*`; add automated `roc docs` hygiene check. |
| `docs/` | 13 `.adoc` files + `docs/search-config.tsv` | Update `docs/{index,apps,ui,advanced,architecture,accessibility,spec-runner,contributing}.adoc` to direct `pf.*` and `Grants`; add 3-Tier Module Map to `docs/index.adoc`; create `docs/search-config.tsv`; record breaking pre-1.0 cleanup in `docs/releases/unreleased.adoc`. |

### Commit-Sized Execution Phases

1. **Phase 0A — `Grants` Rename & `Win` Retirement (`platform/` + `host/` + `cli/` + `scripts/`):**
   - Rename `Features` → `Grants` (`Grants.none`, `Grants.Grant`, `requires { grants : Grants.Config }`), delete `Win.roc`, move `asset` → `Ui.asset`, update `host-policy` & `host` error strings, and update `cli/windows.roc` + `tests/forged-registration/` + `examples/` + `tests/` in one compiling commit.
   - **Gate:** `cargo test` in `host/`, `roc check` / `roc test` across all platform modules, examples, and tests, `scripts/check_glue.roc` green.
2. **Phase 0B — Extract `Canvas` (Absorbing `Geometry`) & Clean `Ui`:**
   - Create `platform/Canvas.roc` (`Canvas.view`, `Canvas.data_table`, `Canvas.Geometry : Geometry`, viewport/layer/color/data-viz types), remove `Geometry` from `exposes`, delete 69 moved symbols + 4 internal leaks from `Ui.roc`, remove `Files.folder_button` and `Ui.FileFilter` duplication, reorder `Ui.roc` into Common-First order, and migrate `examples/graphics/` + `examples/fluent/` + `examples/bench/`.
   - **Gate:** All unit tests + `examples/graphics` spec suite green; `Ui.roc` drops below 245 symbols.
3. **Phase 0C — Split `Advanced` Into 5 Sub-Namespaces (Absorbing `Layout` & `Wire`):**
   - Remove `Layout` and `Wire` from `exposes`; split `Advanced.roc` into `AdvancedPrimitives.roc`, `AdvancedTokens.roc`, `AdvancedOverlay.roc` and alias `{Primitives, Tokens, Overlay, Layout, Wire}` in `Advanced.roc`.
   - **Gate:** `roc docs` renders 5 nested `<li class="sidebar-type">` sub-trees under `Advanced`; `roc test` on all `Advanced` tests and `examples/` green.
4. **Phase 0D — Module Headers, `docs/search-config.tsv`, Manual Updates & CI Gate:**
   - Add mandatory `When to use` / `Where to start` headers to all 11 exposed modules, update `platform/main.roc` overview doc, add `docs/search-config.tsv`, update all `docs/*.adoc` guides + `docs/releases/unreleased.adoc`, and enable the `roc docs` hygiene check in `scripts/build.roc`.
   - **Gate:** Full `roc docs --search-config=docs/search-config.tsv` audit passes with 0 empty modules, 0 dead aliases, 0 broken links, and `scripts/build.roc` full verification green.
5. **Phase 0E — Sync Proposals 01–07 Headers & Proceed to Wave 1:**
   - Update any residual `Win.Features.*` / `Win.Ui.*` / `Win.Charts` snippets in Proposals 01–07 as each branch opens, following §7's checklist.
