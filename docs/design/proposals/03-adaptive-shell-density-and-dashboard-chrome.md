# Proposal 03: Adaptive Shell, Density Scaling, Passive Toasts & Executive Dashboard Chrome

- **Proposal ID:** `03`
- **Target Release:** `roc-native-windows 0.4.0`
- **Status:** Ready for Implementation
- **Primary Modules:**
  - Host Rust: `host/src/media_query.rs`, `host/src/wire.rs`, `host/src/effects.rs`, `host/src/style.rs`, `host/src/scene/tokens.rs`, `host/src/scene/mod.rs`, `host/src/scene/overlay.rs`, `host/src/scene/overlay_bridge.rs`, `host/src/window/mod.rs`, `host/crates/host-a11y/src/tree.rs`
  - Platform Roc: `platform/Dashboard.roc`, `platform/Ui.roc`, `platform/Primitive.roc`, `platform/FluentControls.roc`, `platform/FluentOverlays.roc`, `platform/FluentLayout.roc`, `platform/Win.roc`, `platform/main.roc`
  - Upgraded Showcase Examples: `examples/fluent/`, `examples/starter/`, `examples/http/`

---

## 1. Motivation & Background Research

### 1.1 Current Gaps in `roc-native-windows` 0.3.0

`roc-native-windows 0.3.0` established a single-surface DirectComposition scene engine (`host-scene` + `SceneHost`), a host-owned Fluent 2 color & typography token engine (`SceneTokens` in `host/src/scene/tokens.rs`) delivering **zero-Roc-turn** Light/Dark/High-Contrast switching, and a Win32 DirectComposition overlay host (`OverlayStack` + `OverlayBridge`). However, building production Windows line-of-business (LOB) workspaces and dense executive dashboards currently hits five structural ceilings:

1. **Responsive Viewport Breakpoints Are Stubbed:**
   - `platform/Engine.roc:582` already exposes `Engine.media_changes : Str -> Ask(Bool, [Refused])` (`Environment.media_kind = 16`, `Environment.media_answer = 22` in `platform/Environment.roc:14-22`), and `platform/Boot.roc` validates up to 32 declared media queries in Boot Section 6.
   - On the host side, however, `Declarations::environment` (`host/src/wire.rs:238`) stubs section 6 to `&vec![0; self.media_queries.len()]`, and `host/src/effects.rs` has no `16 => ...` match arm — subscribing to `Engine.media_changes` currently falls through to `"unsupported effect kind 16"` (`host/src/effects.rs:2136`).
   - Existing local layout primitives (`Ui.hstack({ stack_below })` and `Ui.grid({ columns: AutoFill(...) })`) can reflow cards locally, but cannot drive structural shell adaptations: collapsing a `NavigationView` from an expanded 240 DIP pane into a 48 DIP icon rail or minimal overlay drawer, shedding `CommandBar` primary items into `...` overflow, or switching a 4-column KPI strip to a 2-column compact layout without per-pixel resize churn.

2. **No App-Wide or Subtree Density Scaling:**
   - `Ui.RowDensity : [Compact, Standard, Comfortable]` (`platform/FluentCollections.roc:49`, `platform/Ui.roc:2688`) scales only `list_view`, `tree_view`, and `data_grid` rows (`28 / 32 / 40` DIP).
   - Every other Fluent control in `platform/FluentControls.roc` and `platform/FluentOverlays.roc` hardcodes `min_h: Px(32.0)` (`FluentControls.roc:538, 571, 2762, 3801, 4856`, `FluentOverlays.roc:1733`), fixed padding (`pad: 5,11,6,11`), fixed `8.0` DIP stack gaps, and `14.0` DIP body text.
   - Information-dense trading terminals, telemetry consoles, and ERP workstations require WinUI 3 `Compact` sizing (`24` DIP controls, `28` DIP rows, `13` DIP body text, tight `6` DIP gaps) switchable live across the entire window — or scoped to a dense inspector panel — with **0 Roc turns** and zero per-control signal fan-out.

3. **No Passive, Non-Dismissing Toast Notification Layer:**
   - `Ui.info_bar` renders inline in layout flow, pushing content down and causing visual jitter for transient operational events ("Export complete", "Row archived — Undo", "WebSocket reconnected").
   - `OverlayKind` (`Menu | Flyout | Tooltip | Dialog` in `host/src/scene/overlay.rs:898`) has no passive corner-anchored notification container: `Menu` and `Flyout` light-dismiss on outside clicks, `Dialog` disables the owner window, and `Tooltip` holds a single ephemeral string.

4. **Legacy Split in `Ui.dialog` vs `FluentOverlays.hosted_dialog`:**
   - `Ui.dialog` (`platform/Ui.roc:161-239`) still emits legacy `"ui-dialog"` / `"ui-dialog-content"` Win32 popup shell elements handled by `host/src/surfaces.rs:249,458`, whereas `FluentOverlays.hosted_dialog` (`platform/FluentOverlays.roc:620, 2383`) already implements a zero-facts Fluent 2 `ContentDialog` using `@dialog.*` / `@smoke` tokens over `OverlayBridge`.
   - Even `hosted_dialog` currently hardcodes a single width range (`320..548` DIP), puts header and body in one non-scrolling box, disables outside-click dismissal unconditionally, and has no declarative `initial_focus` ref.

5. **Missing Cohesive App-Shell & Executive Dashboard Chrome:**
   - Today `examples/fluent/src/main.roc` manually composes a `split_pane` sidebar, hand-rolled top bar, and a legacy Win32 `STATUSCLASSNAMEW` status bar (`host/src/window_chrome.rs:152`) that cannot render clickable panes, semantic status dots, or compact inline progress bars.
   - Windows LOB apps and dashboards repeatedly rebuild `NavigationView`, `BreadcrumbBar`, `CommandBar` with dynamic `...` overflow, `SplitButton`, `ToggleButton`, `MenuBar`, `Ctrl+K` `CommandPalette`, slide-over `Drawer`/`SideSheet`, `Skeleton`, `EmptyState`, `KpiCard`, `StatStrip`, `MetricTile`, `Gauge`, `SegmentedControl`, `Chip`/`ChipGroup`, `PaginationBar`, `PropertyGrid`, `Avatar`/`Persona`+`PresenceBadge`, `RichTooltip`/`TeachingTip`, and closable document `TabView` tabs.

### 1.2 Industry Benchmark Matrix

| Capability | WinUI 3 (`microsoft-ui-xaml`) | Fluent UI v9 (Web) | Tremor / Grafana Executive Dashboards | `roc-native-windows 0.4.0` (This Proposal) |
|---|---|---|---|---|
| **Responsive Breakpoints** | `NavigationView` thresholds `Compact < 641`, `Expanded >= 1008` DIP | CSS Media Queries (`matchMedia`) | Tailwind `sm/md/lg/xl` container/viewport grids | Host-evaluated `Engine.media_changes` (WinUI 3 `< 640`, `640..1007`, `>= 1008`, `>= 1440` DIP); **edge-triggered only**, 0 turns between crossings |
| **Density System** | `Compact_themeresources.xaml` (static resource dictionary reload) | Design token overrides per `FluentProvider` subtree | Compact/comfortable toggle in Grafana tables & panels | `AppearanceProps.density` + subtree `density` attr resolved in `SceneTokens` + `SceneHost::resolve_attr_value`; **live 0-Roc-turn switching** |
| **App Shell** | `NavigationView`, `BreadcrumbBar`, `CommandBar`, `SplitButton`, `MenuBar`, `TabView` | `NavDrawer`, `Breadcrumb`, `Toolbar`, `SplitButton`, `Menu` | Collapsible rail + top command bar + `Ctrl+K` search | Pure-Roc `Dashboard` module (`navigation_view`, `breadcrumb_bar`, `command_bar`, `split_button`, `toggle_button`, `menu_bar`, `command_palette`) + `Ui.tabs` `Document` mode |
| **Transient Feedback** | `InfoBar` (inline) + OS Toast (out-of-app Action Center) | `Toaster` + `Toast` (in-app corner stack, pause-on-hover, politeness) | Corner toast stack with Undo CTA & stacking cap | In-window `layout-pos: absolute` + `PickMode::NotPickable` top layer in `Ui.window` + pure-Roc `ToastQueue` state machine |
| **Slide-Over Detail** | `SplitView` (overlay/inline) | `OverlayDrawer` / `InlineDrawer` | Grafana right-hand inspector drawer | `Dashboard.drawer` (`Start`/`End`, `Inline`/`Overlay`, `Narrow`/`Standard`/`Wide`/`Custom`) |
| **Executive Telemetry** | Manual XAML composition | Cards + Badges | KPI cards (tabular numerals, trend deltas, sparklines), stat strips, radial gauges, skeletons | `kpi_card`, `stat_strip`, `metric_tile`, `gauge` (`Geometry.arc`), `skeleton`, `empty_state`, `property_grid`, `pagination_bar`, `chip_group`, `avatar`/`persona` |
| **Modal Dialogs** | `ContentDialog` (smoke layer, focus trap, scroll body) | `Dialog` (`small`/`medium`/`large`, modal/non-modal) | Modal confirmation & filter builders | Unified `Ui.dialog` on `FluentOverlays.hosted_dialog` (`Small`/`Medium`/`Large`/`Custom`, sticky header/footer, scrollable body, `dismiss_on_outside`, `initial_focus`) |

### 1.3 Architectural Tenets

1. **Zero-Turn Visual Re-Styling:** Switching Light/Dark, custom accent, High Contrast, OR window/subtree `Density` never wakes per-control Roc signals. Every `Dashboard` and `Ui` widget emits static `@color.*` and `@size.*`/`@space.*` wire tokens resolved directly in `SceneHost`.
2. **Zero Per-Pixel Resize Spam:** Dragging a window border from 1200 DIP to 1050 DIP triggers **0 Roc turns** — Taffy lays out and DirectComposition repaints at 60+ fps natively. Roc receives a turn **only** when a declared media query boolean flips across a discrete threshold (e.g., 1008 DIP or 640 DIP).
3. **Zero New Custom Win32 HWNDs:** Passive toasts, upgraded status bars, slide-over drawers, command palettes, and all executive widgets live inside the existing single-surface `SceneHost` + `OverlayBridge` architecture — inheriting DPI scaling, Mica/Acrylic backdrops, High Contrast, AccessKit UIA, and deterministic headless screenshot capture automatically.
4. **Pure-Roc `Dashboard` Module:** Every shell and executive component is pure Roc with typed nominal `:=` prop records, `??` defaults, closed tag unions, and opaque `::` state machines — fully testable with `roc check` / `expect` blocks without a running window.

```mermaid
flowchart TB
    subgraph Win32["Win32 Window & OS Events (host/src/window/mod.rs)"]
        WSize["WM_SIZE / WM_DPICHANGED"]
        WTheme["WM_SETTINGCHANGE / WM_THEMECHANGED"]
        WKey["WM_KEYDOWN / WM_SYSKEYDOWN"]
    end

    subgraph HostCore["Host Primitives (Zero-Turn & Edge-Triggered)"]
        Media["MediaEvaluator (host/src/media_query.rs)<br/>Service Kind 16 • Edge-Triggered Only"]
        Tokens["SceneTokens (host/src/scene/tokens.rs)<br/>Colors + Typography + Density Metrics"]
        Scene["SceneHost::resolve_attr_value<br/>@color.* + @size.* + @space.* + Subtree Density"]
        Overlay["OverlayBridge / OverlayStack<br/>Menu • Flyout • Tooltip • Modernized Dialog"]
    end

    subgraph RocLayer["Pure-Roc Platform & App Layer"]
        Engine["Engine.media_changes + Boot.media<br/>Engine.on_document_key / Window Accelerators"]
        UiMod["Ui (window, toast layer, Fluent status bar,<br/>Document tabs, modernized dialog)"]
        DashMod["Dashboard (NavigationView, CommandBar,<br/>CommandPalette, Drawer, ToastQueue, KPIs, Gauge)"]
    end

    WSize --> Media
    WTheme --> Media
    WTheme --> Tokens
    Media -->|"Only on discrete Bool flip<br/>(tag 22, ends=false)"| Engine
    Tokens -->|"0 Roc turns<br/>O(tokenized_nodes)"| Scene
    Tokens --> Overlay
    WKey -->|"Unhandled global chords<br/>(Ctrl+K, F6, Alt)"| Engine
    Engine --> DashMod
    DashMod --> UiMod
    UiMod --> Scene
    UiMod --> Overlay
```

---

## 2. Host & Token Primitives (Exact Wire + Rust Design)

### 2.1 Discrete Viewport Breakpoints (`Engine.media_changes`)

#### 2.1.1 Wire Protocol Contract (Zero Breaking Changes)

The `roc-signals 0.9.0` engine and `platform/Environment.roc` already define the exact wire protocol — no wire version bump (`VERSION = 25` in `host/src/wire.rs:7`) is required:

- **Boot Declaration (Section 6):** `Declarations.media_queries : Vec<String>` decoded in `host/src/wire.rs:182` (bounded by `platform/Boot.roc:131`: at most `32` queries, each `1..=256` UTF-8 bytes, no duplicates).
- **Boot Snapshot (Section 6):** `Declarations::environment` (`host/src/wire.rs:238`) emits `media_queries.len()` bytes, where each byte is `0u8` (no match) or `1u8` (matches initial snapshot).
- **Live Subscription Request:** Service kind `16` (`Environment.media_kind` in `platform/Environment.roc:14`), payload is `ServiceWire.put_str([], query)` (4-byte LE length + UTF-8 query string), zero handles, `delivery: Subscription`.
- **Live Subscription Update:** `service_answer(false, 22, 0, &[u8::from(matched)])` (`ends = false` keeps the subscription alive; `tag = 22` matches `Environment.media_answer` in `platform/Environment.roc:22`; 1-byte body `0` or `1`).
- **Undeclared Query Refusal:** If a subscription requests a query string not present in `Declarations.media_queries`, the host refuses the request (engine refusal -> `Err(Refused)` in `platform/Environment.roc:59`).

#### 2.1.2 Media Query Grammar & Pure-Rust Evaluator (`host/src/media_query.rs`)

Create a self-contained, zero-dependency, Win32-free module `host/src/media_query.rs`:

```rust
/// Snapshot of live window & OS facts used to evaluate declared media queries.
#[derive(Clone, Copy, Debug, PartialEq)]
pub(crate) struct MediaSnapshot {
    /// Primary (or focused) top-level window client width in DIPs (`client_px / dpi_scale`).
    pub(crate) width_dip: f32,
    /// Primary (or focused) top-level window client height in DIPs.
    pub(crate) height_dip: f32,
    /// Effective dark color scheme (honors per-window `Appearance.scheme` override when set,
    /// otherwise `SystemFacts.dark`).
    pub(crate) dark: bool,
    /// True when Windows animations are disabled (`!DisplayPreferences.animations`).
    pub(crate) reduced_motion: bool,
    /// True when a Windows High Contrast theme is active (`ContrastPalette::read_live().is_some()`).
    pub(crate) forced_colors: bool,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) enum MediaFeature {
    MinWidth(f32),      // width_dip >= v
    MaxWidth(f32),      // width_dip <= v
    WidthLt(f32),       // width_dip < v  (MQ Level 4: `(width < 640px)`)
    WidthGt(f32),       // width_dip > v
    MinHeight(f32),     // height_dip >= v
    MaxHeight(f32),     // height_dip <= v
    HeightLt(f32),      // height_dip < v
    HeightGt(f32),      // height_dip > v
    PrefersColorSchemeDark,
    PrefersColorSchemeLight,
    PrefersReducedMotionReduce,
    PrefersReducedMotionNoPreference,
    ForcedColorsActive,
    ForcedColorsNone,
}

#[derive(Clone, Debug, PartialEq)]
pub(crate) struct ParsedMediaQuery {
    /// Non-empty conjunction of up to 4 features; `None` means syntactically unsupported
    /// (evaluates deterministically to `false`, matching CSS `matchMedia`).
    features: Option<Vec<MediaFeature>>,
}
```

**Supported Query Syntax (case-insensitive ASCII, extra whitespace tolerated):**

| Query String | Semantics on `MediaSnapshot` |
|---|---|
| `(min-width: 640px)` / `(min-width: 640dip)` / `(min-width: 640)` | `s.width_dip >= 640.0` |
| `(max-width: 639px)` | `s.width_dip <= 639.0` |
| `(width >= 1008px)` / `(width < 640px)` / `(width <= 1007px)` / `(width > 1440px)` | Exact CSS Media Queries Level 4 comparison on `s.width_dip` |
| `(min-height: 600px)` / `(max-height: 599px)` / `(height >= 600px)` / `(height < 600px)` | Exact comparison on `s.height_dip` |
| `(prefers-color-scheme: dark)` / `(prefers-color-scheme: light)` | `s.dark` / `!s.dark` |
| `(prefers-reduced-motion: reduce)` / `(prefers-reduced-motion: no-preference)` | `s.reduced_motion` / `!s.reduced_motion` |
| `(forced-colors: active)` / `(forced-colors: none)` | `s.forced_colors` / `!s.forced_colors` |
| `Q1 and Q2` (up to 4 `and`-joined clauses) | All clauses match (`features.iter().all(...)`) |

**Numeric & Validation Rules:**
- Length values must parse as finite `f32` in `0.0..=16384.0` (matching `WindowStartup` client bounds in `platform/Ui.roc:39`).
- Negative lengths, NaN/Inf, unmatched parentheses, >4 clauses, or unrecognized feature names parse to `ParsedMediaQuery { features: None }`, which always evaluates to `false` (never panics or crashes the host).
- Epsilon guard: `width_dip` and `height_dip` are rounded to nearest `0.5` DIP before comparison (`(px as f32 / scale * 2.0).round() * 0.5`) so 125% / 150% DPI fractional pixel rounding at exact boundaries (e.g., `1008 * 1.25 = 1260px`, `640 * 1.5 = 960px`) never flickers off-by-one.

#### 2.1.3 WinUI 3 Standard Breakpoint Thresholds

| Breakpoint Tag | Viewport Client Width (DIP) | WinUI 3 Alignment | Default Shell Behavior |
|---|---|---|---|
| `Compact` | `< 640` | `CompactModeThresholdWidth` (641) | `NavigationView` collapses to `Minimal` overlay drawer; `StatStrip` stacks 2-col; `CommandBar` shows 2 primary items |
| `Medium` | `640 ..= 1007` | Between Compact & Expanded | `NavigationView` collapses to `Compact` 48 DIP icon rail; 2-column KPI grid; `CommandBar` shows 4 primary items |
| `Expanded` | `>= 1008` | `ExpandedModeThresholdWidth` (1008) | `NavigationView` shows full 240 DIP pane; 3–4 column KPI grid; full `CommandBar` |
| `Wide` *(optional helper)* | `>= 1440` | Wide desktop / ultrawide monitor | 4-column executive KPI grid + persistent inline inspector `Drawer` |

#### 2.1.4 Boot Evaluation & Edge-Triggered Subscription Runtime

1. **Boot Evaluation (`host/src/wire.rs:221-265`):**
   - Extend `Declarations::environment` signature with `media: &MediaSnapshot`.
   - Replace line 238 (`put_section(&mut result, 6, &vec![0; self.media_queries.len()]);`) with:
     ```rust
     let media_flags: Vec<u8> = self
         .media_queries
         .iter()
         .map(|q| u8::from(crate::media_query::ParsedMediaQuery::parse(q).matches(media)))
         .collect();
     put_section(&mut result, 6, &media_flags);
     ```
   - Before mount, the host computes the initial `MediaSnapshot` from the live OS work-area default window size (or `spec` simulated viewport size in `spec_run`, defaulting to `1024 × 720` DIP) plus `SystemFacts::read_live`. Once the primary `Ui.window` opens with `WindowStartup.size`, its actual client DIP size immediately feeds `Effects::update_media_snapshot`, emitting transitions only for queries whose initial boot match differs from the realized window size.

2. **Subscription Lifecycle (`host/src/effects.rs`):**
   - Add fields to `Effects`:
     ```rust
     media_snapshot: crate::media_query::MediaSnapshot,
     media_subs: HashMap<u32, MediaSub>,
     ```
     where:
     ```rust
     struct MediaSub {
         parsed: crate::media_query::ParsedMediaQuery,
         last_sent: bool,
     }
     ```
   - Add constants matching `platform/Environment.roc`:
     ```rust
     const MEDIA_SERVICE_KIND: u16 = 16;
     const MEDIA_ANSWER_TAG: u16 = 22;
     ```
   - In `Effects::start` (`match kind` around `host/src/effects.rs:1772`):
     ```rust
     MEDIA_SERVICE_KIND => {
         if !handles.is_empty() {
             return Err("media subscription takes no handles".into());
         }
         let query = reader.string()?;
         if !reader.done() {
             return Err("media subscription has trailing bytes".into());
         }
         if !self.declarations.media_queries.iter().any(|q| q == query) {
             self.refuse(id);
             return Ok(());
         }
         let parsed = crate::media_query::ParsedMediaQuery::parse(query);
         let matched = parsed.matches(&self.media_snapshot);
         self.media_subs.insert(id, MediaSub { parsed, last_sent: matched });
         // Subscription stays live until cancelled (mirrors CAPACITY_SERVICE_KIND).
         if self.request == Some((id, MEDIA_SERVICE_KIND)) {
             self.request = None;
         }
         self.answer(id, service_answer(false, MEDIA_ANSWER_TAG, 0, &[u8::from(matched)]));
     }
     ```
   - In `Effects::cancel(id)`: `self.media_subs.remove(&id);`.
   - Add `Effects::update_media_snapshot(&mut self, next: MediaSnapshot) -> bool`:
     ```rust
     pub(crate) fn update_media_snapshot(&mut self, next: MediaSnapshot) -> bool {
         if self.media_snapshot == next {
             return false;
         }
         self.media_snapshot = next;
         let mut changed = Vec::new();
         for (&id, sub) in &mut self.media_subs {
             let matched = sub.parsed.matches(&next);
             if matched != sub.last_sent {
                 sub.last_sent = matched;
                 changed.push((id, matched));
             }
         }
         if changed.is_empty() {
             return false;
         }
         for (id, matched) in changed {
             self.answer(id, service_answer(false, MEDIA_ANSWER_TAG, 0, &[u8::from(matched)]));
         }
         true
     }
     ```
   - **Hooks in `host/src/window/mod.rs`:**
     - `WM_SIZE` (`window/mod.rs:2558`): After `surface.resize(&app.tree)?;`, compute primary window client DIP `(w_px / scale, h_px / scale)` (ignoring `SIZE_MINIMIZED` / `w == 0 || h == 0` so minimizing never falsely triggers `Compact`!), call `app.sync_media_snapshot()`.
     - `WM_DPICHANGED` (`window/mod.rs:2563`): After `surface.dpi_changed(&app.tree)?;`, call `app.sync_media_snapshot()`.
     - `WM_THEMECHANGED | WM_SYSCOLORCHANGE | WM_SETTINGCHANGE | WM_DWMCOLORIZATIONCOLORCHANGED` (`window/mod.rs:2498`): Inside `app.sync_system_facts()`, also call `app.sync_media_snapshot()`.
     - After `surface.sync(...)` whenever `Appearance.scheme` changes: call `app.sync_media_snapshot()`.
     - If `effects.update_media_snapshot(...)` returns `true`, invoke `app.wake()` / pump drain. If `false`, **zero messages are posted and zero Roc turns run**.

3. **Spec Runner Support (`host/src/window/spec_run.rs`):**
   - Add `ResizeWindow { width_dip: u32, height_dip: u32 }` spec action: resizes the simulated/real window client rect, runs `surface.resize`, calls `sync_media_snapshot()`, and synchronously drains any resulting single edge-triggered Roc turn so screenshot specs can verify `Expanded (1280×800)` → `Medium (800×700)` → `Compact (520×700)` deterministically.

```mermaid
sequenceDiagram
    participant User as User Drag-Resize
    participant WndProc as Win32 WM_SIZE
    participant Scene as SceneHost (Taffy + DComp)
    participant Effects as Effects::media_subs
    participant Roc as Roc Engine Thread

    User->>WndProc: Drag 1200 DIP → 1120 DIP → 1040 DIP
    WndProc->>Scene: layout + present (60 fps)
    WndProc->>Effects: update_media_snapshot(1040 DIP)
    Note over Effects: (min-width: 1008px) still true<br/>(min-width: 640px) still true<br/>0 changes → 0 Roc turns!

    User->>WndProc: Drag 1040 DIP → 996 DIP (crosses 1008)
    WndProc->>Scene: layout + present
    WndProc->>Effects: update_media_snapshot(996 DIP)
    Effects-->>Roc: service_answer(ends=false, tag=22, [0])
    Roc-->>Scene: NavigationView switches Expanded → Compact rail
    Note over Roc,Scene: Exactly 1 Roc turn for the entire drag!
```

---

### 2.2 App-Wide & Subtree Density Metric Tokens (`SceneTokens`)

#### 2.2.1 Unified `Density` Type & Wire Encoding

Unify `Ui.RowDensity` and window/subtree density by renaming `RowDensity` directly to `Density` across `platform/` and all examples (pre-1.0: one canonical name, no redundant alias):

```roc
## Visual density scale for controls, spacing, rows, and typography.
Density : [Compact, Standard, Comfortable]
```

Add `density : Density ?? Standard` to `Ui.AppearanceProps` (`platform/Ui.roc:55`):

```roc
AppearanceProps := {
	scheme : [FollowSystem, Light, Dark] ?? FollowSystem,
	accent : [SystemAccent, CustomAccent(Rgb)] ?? SystemAccent,
	palette : [SystemPalette, CustomPalette({ light : Tokens, dark : Tokens })] ?? SystemPalette,
	caption : [SystemCaption, AccentCaption, CustomCaption(Rgb)] ?? SystemCaption,
	font : TextFont ?? SystemFont,
	border : [SystemBorder, AccentBorder, CustomBorder(Rgb), NoBorder] ?? SystemBorder,
	corners : [SystemCorners, Rounded, SmallRounded, Square] ?? SystemCorners,
	backdrop : Backdrop ?? Solid,
	density : Density ?? Standard,
}
```

**Canonical 8-Field Wire Format (`platform/Ui.roc:2916`, `host/src/style.rs:86`):**
- `appearance_word` always emits the single canonical 8 semicolon-delimited fields:
  `${scheme};${accent};${palette};${caption};${font};${border};${corners};${density}`
  where `${density}` is `"compact"`, `"standard"`, or `"comfortable"` (update existing `appearance_word` `expect` tests in the same commit rather than maintaining multi-length legacy parsers).
- `Appearance::parse` (`host/src/style.rs:86`) parses the canonical 8-segment format and stores `pub(crate) density: Density`.
- **Subtree Density Override Attribute:** Any `prim-box` / `Ui.panel` / `Dashboard.density_scope` may carry `density="compact" | "standard" | "comfortable" | "inherit"`. Absent or `"inherit"` inherits the nearest ancestor override, falling back to the window's `SceneTokens.density`.

#### 2.2.2 Complete WinUI 3 Standard vs Compact vs Comfortable DIP Metric Table

Values align with WinUI 3 `Compact_themeresources.xaml` (`Compact`), default `*_themeresources.xaml` (`Standard`), and touch/executive relaxed spacing (`Comfortable`), while matching existing `FluentCollections` row heights (`28 / 32 / 40`):

| Wire Token | `Compact` (DIP) | `Standard` (DIP) | `Comfortable` (DIP) | Primary Usage |
|---|---:|---:|---:|---|
| `@size.control-h` | `24` | `32` | `38` | `Button`, `TextField`, `ComboBox`, `SearchBox`, `SplitButton`, `ToggleButton`, `DatePicker`, `TimePicker` |
| `@size.control-sm-h` | `22` | `28` | `34` | `SegmentedControl` items, `Chip`, `PaginationBar` buttons, compact icon buttons |
| `@size.row-h` | `28` | `32` | `40` | `ListView`, `TreeView`, `DataGrid`, `MenuFlyoutItem`, `PropertyGrid` rows |
| `@size.nav-item-h` | `32` | `40` | `44` | `NavigationView` items (`NavigationViewItem` height) |
| `@size.header-h` | `36` | `44` | `52` | App top bar, `Drawer` header, `Dialog` header row |
| `@size.toolbar-h` | `36` | `44` | `52` | `CommandBar` / `Toolbar` strip height |
| `@size.tab-h` | `32` | `40` | `44` | `Ui.tabs` (`Underline` & `Document` tab height) |
| `@size.status-bar-h` | `24` | `28` | `32` | Fluent bottom status bar height |
| `@size.icon` | `14` | `16` | `18` | Standard inline control & navigation icons |
| `@space.pad-x` | `8` | `12` | `16` | Control horizontal padding (buttons, inputs, chips) |
| `@space.pad-y` | `3` | `5` | `8` | Control vertical padding (buttons, inputs) |
| `@space.card-pad` | `12` | `16` | `20` | `KpiCard`, elevated `Panel`, `Drawer` body padding |
| `@space.page-pad` | `12` | `20` | `24` | Main dashboard page margin & `Dialog` content padding |
| `@space.gap` | `6` | `8` | `12` | Standard stack/row/toolbar element spacing |
| `@space.gap-sm` | `4` | `6` | `8` | Tight badge/icon-label/chip spacing |
| `@space.gap-lg` | `10` | `16` | `20` | Section spacing between dashboard card rows |
| `@text.body-size` | `13` | `14` | `14` | Body font size (`prim-text` & `text-style="body"` / `"body-strong"` / `"monospace"`) |
| `@text.body-lh` | `18` | `20` | `22` | Body line height |
| `@text.caption-size` | `11` | `12` | `12` | Caption font size (`text-style="caption"`) |
| `@text.caption-lh` | `14` | `16` | `16` | Caption line height |

#### 2.2.3 Exact Rust Resolution in `SceneTokens` & `SceneHost`

1. **`host/src/scene/tokens.rs`:**
   - Add `#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)] pub(crate) enum Density { Compact, #[default] Standard, Comfortable }` and `pub(crate) struct DensityMetrics { ... }` containing the 20 `f32` fields above.
   - Store `pub(crate) density: Density` on `SceneTokens` (`host/src/scene/tokens.rs:239`) and wire it into `SceneTokens::from_system_facts` / `Surface::scene_tokens` (`host/src/view/mod.rs:797`, reading `self.appearance.density`).
   - Implement `pub(crate) const fn metrics_for(density: Density) -> DensityMetrics` (const table, zero heap allocation).
   - Implement `pub(crate) fn resolve_metric_for(density: Density, token: &str) -> Option<f32>` mapping every `@size.*`, `@space.*`, `@text.*` name to its `f32` DIP value.
   - Update `SceneTokens::resolve_text_style_for(&self, density: Density, style_name: &str) -> Option<TextStylePreset<'_>>`:
     - For `"body"`, `"body-strong"`, `"monospace"`: use `metrics.text_body_size` and `metrics.text_body_lh`.
     - For `"caption"`: use `metrics.text_caption_size` and `metrics.text_caption_lh`.
     - `"badge"`, `"heading"`, `"subtitle"`, `"title"`, `"display"` remain optically anchored so visual hierarchy never collapses in `Compact` mode (with `"title"` optionally tightening `28/36` → `24/32` only when explicit `@text.title-size` is used, preserving exact existing `typography_presets_and_tones_match_fluent_spec` test values for `Standard`).

2. **`host/src/scene/mod.rs`:**
   - Add `is_metric_attr(key: &str) -> bool`:
     ```rust
     fn is_metric_attr(key: &str) -> bool {
         matches!(
             key,
             "layout-w"
                 | "layout-h"
                 | "layout-min-w"
                 | "layout-min-h"
                 | "layout-max-w"
                 | "layout-max-h"
                 | "layout-gap"
                 | "layout-row-gap"
                 | "layout-col-gap"
                 | "layout-pad"
                 | "layout-margin"
                 | "font-size"
                 | "text-line-height"
         )
     }

     fn is_token_metric_attr(key: &str, value: &str) -> bool {
         is_metric_attr(key) && value.contains('@')
     }
     ```
   - Extend `is_semantic_attr(key: &str, value: &str) -> bool` (`host/src/scene/mod.rs:4752`):
     ```rust
     pub(super) fn is_semantic_attr(key: &str, value: &str) -> bool {
         key == "text-style"
             || key == "text-tone"
             || key == "density"
             || is_token_color_attr(key, value)
             || is_token_metric_attr(key, value)
     }
     ```
   - Extend `resolve_attr_value` (`host/src/scene/mod.rs:4760`) to accept `density: Density`:
     - When `is_metric_attr(key) && value.contains('@')`:
       - If `value` contains `,` (e.g., `layout-pad="@space.pad-y,@space.pad-x"` or `"@space.pad-y,@space.pad-x,@space.pad-y,@space.pad-x"` or `"0,@space.pad-x"`): split on `,`, resolve each `@token` segment via `resolve_metric_for(density, seg.trim())` (leaving numeric literals untouched), and join with `,`.
       - Otherwise resolve single `@token` directly to formatted DIP string (e.g., `"24"`, `"32"`).
   - **Subtree Density Cache on `SceneHost`:**
     - Add `node_density: HashMap<NodeId, Density>` to `SceneHost`.
     - During `sync_wire_node`, pass `inherited_density: Density` down the recursive walk:
       ```rust
       let own_density = parse_density_attr(node.attr("density")).unwrap_or(inherited_density);
       self.node_density.insert(id, own_density);
       ```
     - During `SceneHost::set_tokens(&mut self, tokens: SceneTokens)` (`host/src/scene/mod.rs:586`):
       1. Recompute `node_density` by walking from `scene.root()` with `tokens.density` (only when `old_density != tokens.density`).
       2. For each `id` in `self.tokenized_nodes`, look up `eff_density = self.node_density.get(&id).copied().unwrap_or(self.tokens.density)`, re-resolve both `is_token_color_attr` AND `is_token_metric_attr` attrs via `resolve_attr_value(&self.tokens, eff_density, k, v)`, and call `apply_text_shortcuts(&mut self.scene, &self.tokens, eff_density, id, attrs)`.
       3. Propagate `eff_density` into projected widgets (`choices`, `collections`, `split_panes`) for any widget whose wire `density` attribute was omitted (explicit per-collection `density` still wins!).
       4. `self.scene` marks layout dirty automatically on any `layout-*` or `font-size` change, producing a single Taffy relayout + DirectComposition present with **0 Roc turns**.

3. **`platform/Primitive.roc` Zero-Hole Metric Token Support:**
   - Extend `Primitive.Layout` with optional static token override strings mirroring `Primitive.Paint.fill_token` / `border_token` (`platform/Primitive.roc:128-131`):
     - `gap_token : Str ?? ""`
     - `pad_token : Str ?? ""` (e.g. `"@space.pad-y,@space.pad-x"` or `"@space.card-pad"`)
     - `min_h_token : Str ?? ""` (e.g. `"@size.control-h"`)
     - `h_token : Str ?? ""`
     - `w_token : Str ?? ""`
   - When non-empty, `append_static_layout_attrs` emits the token string on `layout-gap` / `layout-pad` / `layout-min-h` / `layout-h` / `layout-w` with **0 signal holes**.
   - Migrate `FluentControls.hosted_button`, `hosted_text_field`, `hosted_search_box`, `hosted_combo_box`, `hosted_toolbar`, `hosted_tabs_strip`, and `FluentOverlays.hosted_menu_button` to emit `@size.control-h` / `@space.pad-y,@space.pad-x` / `@space.gap` so **every existing `Ui.*` control scales automatically with `AppearanceProps.density`!**

---

### 2.3 Passive Toast Layer

#### 2.3.1 Architecture Trade-Off Analysis

| Dimension | Option A: In-Window Passive Top Layer (`layout-pos: absolute` + `PickMode::NotPickable`) | Option B: `OverlayKind::Toast` Win32 Popup HWND (`WS_EX_NOACTIVATE \| WS_EX_TOOLWINDOW`) |
|---|---|---|
| **Win32 HWNDs & Swap Chains** | **0 extra HWNDs**, 0 extra DComp swap chains, 0 extra `SceneHost`s | 1 borderless popup HWND + DComp swap chain per toast stack (or per toast) |
| **Focus & Activation Safety** | **Guaranteed non-activating** — renders inside the main window's own scene graph | Requires `WS_EX_NOACTIVATE` + `WM_MOUSEACTIVATE => MA_NOACTIVATE`; subtle edge cases with clicking action buttons stealing focus or dropping owner activation |
| **Click-Through Outside Toasts** | **Already works in `host-scene`!** Verified at `host/crates/host-scene/src/scene.rs:3024-3044, 5352`: `hit_test_node` tests children first, then `PickMode::None` returns `false` on the wrapper so clicks pass directly to app controls underneath | Requires `HTTRANSPARENT` hit-test regions or per-toast HWNDs, plus `WH_MOUSE` hook filtering so clicks don't trigger light-dismiss |
| **Multi-Monitor / Move / Minimize** | Moves, resizes, minimizes, and DPI-scales in lockstep with window with zero lag | Requires manual `WM_MOVE`/`WM_SIZE`/`WM_DPICHANGED`/`WM_SHOWWINDOW` repositioning |
| **Headless `spec_run` Screenshots** | **100% captured automatically** in single-surface PNG/GIF captures | Requires compositing external popup HWNDs into test captures |
| **Overflow Outside Window Bounds** | Clipped to window client area (standard for in-app toasts in VS Code, Slack, Fluent UI v9, Linear, Grafana) | Can float outside small window (rarely desired; system-level alerts use Windows Action Center) |

#### 2.3.2 Definitive Specification: Option A (In-Window Passive Top Layer)

`Ui.window` (`platform/Ui.roc:82-145`) wraps its root in a `LayoutDir::Stack` container (`w: Pct(100.0), h: Pct(100.0)`) with three layered children:

```
prim-box (dir: Stack, w: 100%, h: 100%, spec-kind: "window-frame")
├── [0] prim-box (dir: Column, w: 100%, h: 100%)
│       ├── prim-scroll (axis: Y, grow: 1.0, min_h: 0, spec-kind: "window-scroll")  ← App Content
│       └── [optional] Fluent StatusBar (shrink: 0.0, spec-kind: "status-bar")     ← Docked Bottom Chrome
└── [1] [optional] prim-box (pos: Absolute, inset: 0,0,<status_h>,0, pick: NotPickable,
                             spec-kind: "toast-layer")                             ← Passive Toast Layer
        └── Toast Stack Container (anchored BottomEnd / TopEnd / TopCenter / BottomCenter,
                                   pick: NotPickable)
            ├── Toast Card 0 (pick: PickBounds, focusable action/close buttons)
            ├── Toast Card 1 (pick: PickBounds, ...)
            └── Toast Card 2 (pick: PickBounds, ...)
```

**Behavioral Invariants:**
1. **Non-Intercepting Backdrop:** Both `toast-layer` and the alignment stack carry `pick: Pick(NotPickable)` (`pick="none"`). Empty areas around and between toast cards never block clicks, scrolling, drag-and-drop, or hover on the app below.
2. **Interactive Cards:** Each toast card sets `pick: Pick(PickBounds)` so hovering the card fires `on_hover_change` (pausing auto-dismiss) and clicking its action/close buttons works cleanly.
3. **Never Steals Focus & Never Light-Dismisses:** Appearing toasts never call `Focus(...)`, never disable the owner window, and never dismiss when clicking elsewhere in the app.
4. **Pause-on-Hover & Monotonic Auto-Dismiss Timers:**
   - Each toast carries `{ remaining_ms : U32, paused : Bool, deadline_ms : I64 }` inside the opaque `ToastQueue` state machine (Section 3.4).
   - A single `Engine.watch_latest` effect schedules **one** `Engine.timer(next_delay_ms)` for the soonest non-paused expiring toast (zero polling intervals when queue is empty or all toasts are sticky/paused!).
   - On `on_hover_change(Bool.True)` or `on_focus_change(Bool.True)` on a toast card, `ToastQueue.pause(id, now_ms)` freezes `remaining_ms` and cancels the timer for that toast. On hover-leave + blur, `ToastQueue.resume(id, now_ms)` restarts the countdown from `remaining_ms` (with a 1200 ms minimum grace floor so moving the mouse off a toast never instantly vanishes it before a click lands).
5. **Stacking Cap & Eviction:**
   - Default `max_visible : U32 = 3`, `max_queued : U32 = 20`.
   - New toasts enter at the bottom (for `BottomEnd`/`BottomCenter`) or top (for `TopEnd`/`TopCenter`). Excess toasts wait in the FIFO backlog and promote automatically as visible toasts dismiss; if backlog exceeds `max_queued`, the oldest non-`Critical` queued toast is evicted.
   - Default TTL by severity: `Info` = `4000 ms`, `Success` = `4000 ms`, `Warning` = `6000 ms`, `Critical` = `Sticky` (manual dismiss required unless explicit `Duration(ms)` is provided).
6. **UIA Live-Region Announcements:**
   - The toast container carries `a11y-role="status"`, `a11y-live="polite"`, `a11y-name="Notifications"`.
   - Toasts marked `Critical` with `assertive: Bool.True` render in a sibling `a11y-role="alert"`, `a11y-live="assertive"` live node so screen readers announce urgent failures immediately without moving keyboard focus.
   - Pressing `F6` landmark cycle includes the toast region when non-empty, allowing keyboard users to reach "Undo" or "Dismiss" cleanly.

---

### 2.4 Dialog Modernization (`Ui.dialog` → `FluentOverlays.hosted_dialog`)

#### 2.4.1 Retiring Legacy `ui-dialog` & Upgrading `Ui.DialogProps`

`Ui.dialog` (`platform/Ui.roc:151-239`) is migrated directly to `FluentOverlays.hosted_dialog` (`platform/FluentOverlays.roc:620`), removing the duplicate Win32 popup shell path in `host/src/surfaces.rs` immediately:

```roc
## Width preset for a modal Fluent 2 ContentDialog.
DialogSize : [Small, Medium, Large, Custom(U32)]

DialogProps(ctx) := {
	title : Signal(ctx, Str),
	open : Signal(ctx, Bool),
	on_close_request : HandlerOf(ctx, {}),
	subtitle : Signal(ctx, Str) ?? Engine.const(""),
	footer : [NoFooter, Footer(Elem(ctx))] ?? NoFooter,
	size : DialogSize ?? Medium,
	dismiss_on_outside : Bool ?? Bool.False,
	initial_focus : Str ?? "",
	return_focus : Str ?? "",
}
```

#### 2.4.2 Size Presets & Sticky-Header / Scrollable-Body / Sticky-Footer Anatomy

| `DialogSize` | `min_w` (DIP) | `max_w` (DIP) | Clamping Rule |
|---|---:|---:|---|
| `Small` | `320` | `360` | Confirmation prompts, compact alerts |
| `Medium` *(default)* | `320` | `548` | WinUI 3 `ContentDialogMaxWidth` (`dialog.md` §1) |
| `Large` | `480` | `760` | Multi-column forms, settings, preview modals |
| `Custom(w)` | `min(320, clamped)` | `clamped = w.clamp(320, 1200)` | Always additionally clamped by host to `owner_client_w - 24` DIP (`dialog.md` §5: keep >=12 DIP smoke on each side) |

**Three-Region Sticky Layout inside `FluentOverlays.hosted_dialog`:**

```
prim-box (spec-kind="dialog", overlay-kind="dialog", overlay-modal="true",
          overlay-min-w, overlay-max-w, overlay-dismiss-on-outside,
          max-h: 756, radius: 8, clip: true, fill: @dialog.fill, border: @dialog.border)
├── [Header] prim-box (shrink: 0, pad: @space.page-pad top/sides + 12 bottom, fill: @dialog.content)
│   ├── prim-box (dir: Row, justify: Between, align: Start, gap: 12)
│   │   ├── Title (text-style="subtitle", text-tone="primary", max 2 lines)
│   │   └── [if dismiss_on_outside] Subtle Close × Icon Button (32×32, a11y-name="Close dialog")
│   └── [optional] Subtitle (text-style="body", text-tone="secondary")
├── [Body] prim-scroll (axis: Y, grow: 1.0, min_h: 0, fill: @dialog.content,
│                       pad: 0 / @space.page-pad / @space.page-pad / @space.page-pad)
│   └── content : Elem(ctx)
└── [optional Footer] prim-box (shrink: 0, dir: Row, gap: 8, justify: End, align: Center,
                                pad: @space.page-pad, fill: @dialog.footer,
                                border-top: 1 DIP @dialog.separator)
    └── footer : Elem(ctx)
```

#### 2.4.3 Host `OverlayBridge` & `OverlayStack` Upgrades

1. **Dynamic Width & Height Measurement (`host/src/scene/overlay_bridge.rs`):**
   - Parse `overlay-min-w` and `overlay-max-w` (falling back to `320.0` / `548.0` for `OverlayKind::Dialog`) inside `WireOverlaySpec` and `default_measure_bounds` (`overlay_bridge.rs:396`).
   - Clamp measured overlay rect against `owner_client_rect.inset(12 * scale)` so dialogs on small windows always leave a 12 DIP smoke margin and scroll their middle body cleanly.
2. **Opt-In Light Dismiss:** `overlay_bridge.rs:265` already parses `overlay-dismiss-on-outside`! Wire `WireOverlaySpec.dismiss_on_outside` through `OverlayRequest` into `OverlayManager` so `OverlayKind::Dialog` honors `dismiss_on_outside: true` when requested (clicking the smoke layer emits `overlay-dismiss` with payload `"outside-click"`), while preserving `false` as default.
3. **Focus Trap & `initial_focus` / `return_focus`:**
   - When a modal dialog opens, `OverlayStack` saves the previously focused `NodeId` / `HWND` on the owner surface.
   - If `props.initial_focus` is non-empty, `hosted_dialog` runs `Engine.watch_changes(props.open, |is_open| if (is_open) [Engine.command(Focus(props.initial_focus))] else if (!props.return_focus.is_empty()) [Engine.command(Focus(props.return_focus))] else [], Engine.ignore({}))`.
   - If `props.initial_focus` is empty, `OverlayBridge` focuses the first focusable node inside the dialog body, else the window-default Accent button, else the first footer button (`dialog.md` §3).
   - `Tab` / `Shift+Tab` inside an `overlay-modal="true"` `SceneHost` wraps strictly within the dialog's focusable node list (never escaping to the disabled owner window).
   - On close, if `return_focus` is empty, `OverlayStack` automatically restores focus to the saved owner `NodeId`.
4. **Immediate Legacy `"ui-dialog"` Deletion (Pre-1.0):** Delete `"ui-dialog"` / `"ui-dialog-content"` popup shell code in `host/src/surfaces.rs` and migrate its unit tests to `OverlayBridge` in the same phase — do not deprecate or defer removal to a later release.

---

### 2.5 Window-Level Keyboard Accelerators & Landmark Routing

Controls like `CommandPalette` (`Ctrl+K`), `MenuBar` (`Alt` / `F10`), `Document` tabs (`Ctrl+Tab`, `Ctrl+Shift+Tab`, `Ctrl+F4`), and desktop landmark cycling (`F6` / `Shift+F6`) require deterministic window-level shortcut handling even when focus is inside a deeply nested control.

**Exact Host Design (`host/src/scene/mod.rs` & `host/src/window/mod.rs`):**
1. When `SceneHost` processes `WM_KEYDOWN` or `WM_SYSKEYDOWN`:
   - **Step 1 (Active Modal Overlay):** If an overlay in `OverlayBridge` is open (`Menu`, `Flyout`, `Dialog`), route exclusively to the top overlay `SceneHost` (swallowing owner accelerators per `dialog.md` §3).
   - **Step 2 (Focused Node):** Dispatch to the focused `prim-*` node (e.g., `prim-text-edit` handles typing/arrows; focused `MenuBar` or `Tabs` handles `ArrowLeft`/`ArrowRight`).
   - **Step 3 (Bubble to Window Accelerator Listeners):** If the focused node did NOT consume the key (or if the chord uses `Ctrl` / `Alt` / function keys `F1..F12` / `Escape` not claimed by the focused control), walk ancestor nodes up to the scene root for the nearest `"window-key-down"` listener (emitted by `Ui.window` / `Dashboard.shortcuts` via `Engine.on("window-key-down", ...)` with the exact same `<key>|<mods>` payload format decoded by `Primitive.KeyEvent`!).
   - **Guard:** Plain printable keys without `Ctrl`/`Alt` NEVER bubble to `"window-key-down"` while a `NodeKind::TextEdit` holds focus, preventing accidental shortcut firing during typing.
2. **Landmark Cycling (`F6` / `Shift+F6`):**
   - Any major shell region (`MenuBar`, `CommandBar`, `NavigationView`, main content pane, open `Drawer`, `StatusBar`, non-empty `ToastStack`) marks its root box with `a11y-landmark="true"` (`spec-landmark` order follows document tree order).
   - Pressing `F6` (or `Shift+F6`) in `SceneHost` moves focus directly to the first focusable descendant of the next (or previous) mounted `a11y-landmark="true"` container, wrapping around — **0 Roc turns**, matching native Windows Explorer / VS Code / WinUI 3 desktop navigation!

---

## 3. Complete Pure-Roc `Dashboard` Module & `Ui` Chrome Upgrades

### 3.1 Module Layering & Roc Style Guide Compliance

- **New Platform Module:** `platform/Dashboard.roc`, exposed in `platform/main.roc` and re-exported as `Win.Dashboard` in `platform/Win.roc`.
- **Zero Circular Imports:** `Dashboard.roc` imports `Engine`, `Ui`, `FluentControls`, `FluentLayout`, `FluentOverlays`, `Geometry`, `IconInternal`, and `Primitive`. It NEVER imports `SystemFacts` or subscribes to `roc-system-facts`.
- **Roc Style Guide Rules Enforced Across Every API:**
  1. Every options/props record is a **nominal type (`:=`)** with **`??` defaults** on all optional fields so callers write concise records like `Dashboard.kpi_card({ label: Engine.const("ARR"), value: arr_sig })`.
  2. Every finite choice uses a **closed tag union** (`[Compact, Medium, Expanded]`, `[Info, Success, Warning, Critical]`), never magic strings.
  3. Invariant-bearing state types (`ToastQueue`, `PaletteState`, `PaginationState`) are **opaque (`::`)** with pure constructor and transition methods testable in `expect` blocks.
  4. All internal list-to-element mappings use `fresh_map` (allocating via `List.fold` + `List.with_capacity`, avoiding the Roc nightly-2026-11-26 LLVM in-place list reuse bug documented at `platform/Ui.roc:2558-2566`).
  5. Every widget uses **zero-hole `Primitive.static_*`** + `@color.*` / `@size.*` / `@space.*` tokens wherever possible so theme and density changes cost 0 Roc turns.

### 3.2 Breakpoint & Density Pure-Roc Helpers

```roc
## WinUI 3 responsive viewport width classes.
Breakpoint : [Compact, Medium, Expanded]

## Standard media queries to pass in `Engine.program_store({ media: Dashboard.breakpoint_queries }, ...)`.
breakpoint_queries : List(Str)
breakpoint_queries = [
	"(min-width: 640px)",
	"(min-width: 1008px)",
	"(min-width: 1440px)",
]

## Pure helper deriving a [Breakpoint] from the two WinUI 3 threshold booleans.
breakpoint_from_flags : { is_medium_or_up : Bool, is_expanded_or_up : Bool } -> Breakpoint
breakpoint_from_flags = |{ is_medium_or_up, is_expanded_or_up }|
	if is_expanded_or_up {
		Expanded
	} else if is_medium_or_up {
		Medium
	} else {
		Compact
	}

## Read the initial [Breakpoint] synchronously from [Boot] at mount time.
initial_breakpoint : Boot -> Breakpoint

## Subscribe to discrete viewport breakpoint transitions (0 turns between crossings).
## Mount once inside the root view; calls `on_change` only when [Breakpoint] changes.
watch_breakpoint : { on_change : HandlerOf(ctx, Breakpoint) } -> Elem(ctx)

## Scope a subtree to a specific density without affecting the rest of the window.
density_scope : Ui.Density, Elem(ctx) -> Elem(ctx)
density_scope = |density, content| Primitive.static_box(
	{
		layout: Primitive.Layout.{ dir: Column, align: Stretch, w: Pct(100.0) },
		extra_attrs: [Engine.attr("density", density_word(density))],
	},
	[content],
)
```

---

### 3.3 App Shell Components

#### 3.3.1 `navigation_view` (WinUI 3 `NavigationView`)

**Visual Anatomy & Behavior:**
- **Display Modes:**
  - `Expanded` (240 DIP default pane width): header slot (toggle button + optional brand/search) + scrollable item tree (supports 1-level collapsible `NavGroup` sections with chevron) + pinned divider + footer items (Settings, Account/Persona).
  - `Compact` (48 DIP icon rail): icons centered in `40 × @size.nav-item-h` hit targets; hovering any icon shows an automatic `FluentOverlays.hosted_tooltip` with the item label; clicking a `NavGroup` icon opens a `RightStart` `FluentOverlays.hosted_flyout` listing its children.
  - `Minimal` (0 DIP inline): renders a 44 DIP top header bar with the hamburger `Menu` toggle button; toggling opens the full 240 DIP navigation pane as a left-anchored `Overlay` drawer (`smoke` backdrop, `Escape` / outside-click / item-selection auto-closes).
  - `Auto` *(default)*: resolves from `breakpoint : Signal(ctx, Breakpoint)` (`Expanded` → `Expanded`, `Medium` → `Compact`, `Compact` → `Minimal`), while allowing the user to manually toggle open/collapsed via the hamburger button (`pane_open`).
- **Active Indicator Pill:** `3 × 16` DIP rounded pill (`radius: 1.5`) flush left inside the selected item, filled with `@accent.default`, snapped under Reduced Motion or transitioning `opacity`/`scale` in `167 ms` (`controlFast`).
- **Badges:** Optional `NavBadge : [NoBadge, Count(U32), Dot(Ui.SemanticTone), Label(Str)]` pinned right in `Expanded` mode and overlaid as a `6 × 6` DIP dot at top-right of the icon in `Compact` rail mode.

```roc
NavDisplayMode : [Auto, Expanded, Compact, Minimal]

NavBadge : [NoBadge, Count(U32), Dot(Ui.SemanticTone), Label(Str)]

NavItemProps(ctx) := {
	key : Str,
	label : Signal(ctx, Str),
	icon : Ui.Glyph,
	badge : Signal(ctx, NavBadge) ?? Engine.const(NoBadge),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	tooltip : Signal(ctx, Str) ?? Engine.const(""),
}

NavGroupProps(ctx) := {
	key : Str,
	label : Signal(ctx, Str),
	icon : Ui.Glyph,
	children : List(NavItemProps(ctx)),
	expanded_by_default : Bool ?? Bool.True,
}

NavEntry(ctx) := [
	Item(NavItemProps(ctx)),
	Group(NavGroupProps(ctx)),
	Header(Signal(ctx, Str)),
	Separator,
]

NavigationViewProps(ctx) := {
	selected : Signal(ctx, Str),
	on_select : HandlerOf(ctx, Str),
	breakpoint : Signal(ctx, Breakpoint) ?? Engine.const(Expanded),
	mode : NavDisplayMode ?? Auto,
	pane_width : U32 ?? 240,
	pane_title : Signal(ctx, Str) ?? Engine.const(""),
	header : Elem(ctx) ?? Ui.empty(),
	footer_items : List(NavEntry(ctx)) ?? [],
	footer_slot : Elem(ctx) ?? Ui.empty(),
	label : Signal(ctx, Str) ?? Engine.const("Navigation"),
}

navigation_view : NavigationViewProps(ctx), List(NavEntry(ctx)), Elem(ctx) -> Elem(ctx)
```

#### 3.3.2 `breadcrumb_bar` (WinUI 3 `BreadcrumbBar`)

- Displays hierarchical location trail (`Workspace › Production › US-East-1 › Cluster-04`).
- When `items.len() > max_visible`, automatically collapses intermediate segments (keeping root item + leading `...` `MenuButton` + last `max_visible - 1` items, or keeping last `max_visible` items when `keep_root == Bool.False`). Clicking `...` opens a `FluentOverlays.hosted_menu_surface` listing the collapsed ancestors in hierarchy order.
- Final item renders in `BodyStrong` (`PrimaryText`), non-clickable, with `a11y-selected="true"`. Prior items render in `Subtle` interactive hover pills (`@subtle.secondary` hover, `@text.secondary` rest → `@text.primary` hover) separated by `12` DIP `ChevronRight` glyphs in `@text.tertiary`.

```roc
BreadcrumbItem := {
	key : Str,
	label : Str,
	icon : Ui.CommandIcon ?? NoIcon,
}

BreadcrumbBarProps(ctx) := {
	items : Signal(ctx, List(BreadcrumbItem)),
	on_navigate : HandlerOf(ctx, Str),
	max_visible : U32 ?? 4,
	keep_root : Bool ?? Bool.True,
	label : Signal(ctx, Str) ?? Engine.const("Breadcrumb"),
}

breadcrumb_bar : BreadcrumbBarProps(ctx) -> Elem(ctx)
```

#### 3.3.3 `command_bar` (WinUI 3 `CommandBar` with Dynamic Overflow)

- Horizontal action bar (`min_h: @size.toolbar-h`) hosting:
  1. **Primary commands** (Buttons, ToggleButtons, SplitButtons, Separators) visible inline up to `max_primary : Signal(ctx, U32)` (apps derive `max_primary` cleanly from `Breakpoint`: e.g. `Expanded => 8`, `Medium => 4`, `Compact => 2`).
  2. **Automatic `...` overflow button** (`40 × @size.control-h`, `More` glyph `U+E712`, `a11y-name="More options"`): appears **only** when either overflowed primary commands OR `secondary` commands are non-empty (`toolbar.md` §5). Overflowed primary items appear above a `MenuSeparator`, followed by `secondary` items; consecutive, leading, and trailing separators are automatically trimmed by a pure-Roc `trim_separators` helper.
  3. **Trailing slot (`trailing : Elem(ctx)`)**: right-aligned flexible slot for an inline `Ui.search_box`, filter `chip_group`, or `segmented_control`.

```roc
CommandBarItem(ctx) := [
	Command({
		key : Str,
		label : Signal(ctx, Str),
		icon : Ui.CommandIcon ?? NoIcon,
		on_press : HandlerOf(ctx, Engine.Click),
		emphasis : Ui.ButtonEmphasis ?? Subtle,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		shortcut : Str ?? "",
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}),
	Toggle({
		key : Str,
		label : Signal(ctx, Str),
		icon : Ui.CommandIcon ?? NoIcon,
		checked : Signal(ctx, Bool),
		on_toggle : HandlerOf(ctx, Bool),
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		shortcut : Str ?? "",
		tooltip : Signal(ctx, Str) ?? Engine.const(""),
	}),
	Split({
		key : Str,
		label : Signal(ctx, Str),
		icon : Ui.CommandIcon ?? NoIcon,
		on_press : HandlerOf(ctx, Engine.Click),
		items : List(FluentOverlays.MenuItem(ctx)),
		emphasis : Ui.ButtonEmphasis ?? Standard,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	}),
	Separator,
]

CommandBarProps(ctx) := {
	primary : List(CommandBarItem(ctx)),
	secondary : List(FluentOverlays.MenuItem(ctx)) ?? [],
	max_primary : Signal(ctx, U32) ?? Engine.const(8),
	trailing : Elem(ctx) ?? Ui.empty(),
	label_position : [LabelRight, LabelCollapsed] ?? LabelRight,
	label : Signal(ctx, Str) ?? Engine.const("Commands"),
}

command_bar : CommandBarProps(ctx) -> Elem(ctx)
```

#### 3.3.4 `split_button` & `toggle_button`

- **`split_button`** (WinUI 3 `SplitButton`):
  - Two adjacent interactive segments inside a single rounded `radius: 4` frame (`min_h: @size.control-h`) separated by a `1` DIP vertical hairline (`@stroke.control.default` on Standard, `@stroke.on-accent.default` on Accent).
  - Left segment triggers `on_press`; right `30` DIP chevron segment (`ChevronDown` 10 DIP) toggles `FluentOverlays.hosted_menu_surface` at `BottomStart`.
  - Keyboard: `Enter`/`Space` on primary invokes `on_press`; `Alt+Down` or `F4` opens the menu from either segment (`menu.md` §3).
- **`toggle_button`** (WinUI 3 `ToggleButton`):
  - Stateful push button (`min_h: @size.control-h`, `pad: @space.pad-y,@space.pad-x`, `radius: 4`).
  - Unchecked: Standard (`@control.default` / `@control.secondary` hover) or Subtle (`@subtle.transparent` / `@subtle.secondary` hover).
  - Checked: `@accent.default` fill (`@accent.secondary` hover, `@accent.tertiary` pressed), `@text.on-accent` foreground, UIA `a11y-role="button"` + `a11y-checked="true"|"false"`.

```roc
SplitButtonProps(ctx) := {
	on_press : HandlerOf(ctx, Engine.Click),
	items : List(FluentOverlays.MenuItem(ctx)),
	icon : Signal(ctx, Ui.CommandIcon) ?? Engine.const(NoIcon),
	emphasis : [Standard, Accent] ?? Standard,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	tooltip : Signal(ctx, Str) ?? Engine.const(""),
	menu_label : Signal(ctx, Str) ?? Engine.const("More options"),
}

split_button : Signal(ctx, Str), SplitButtonProps(ctx) -> Elem(ctx)

ToggleButtonProps(ctx) := {
	checked : Signal(ctx, Bool),
	on_toggle : HandlerOf(ctx, Bool),
	icon : Signal(ctx, Ui.CommandIcon) ?? Engine.const(NoIcon),
	emphasis : [Standard, Subtle] ?? Standard,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	tooltip : Signal(ctx, Str) ?? Engine.const(""),
}

toggle_button : Signal(ctx, Str), ToggleButtonProps(ctx) -> Elem(ctx)
```

#### 3.3.5 `menu_bar` (Classic Desktop `File / Edit / View / Help`)

- Horizontal strip (`min_h: @size.control-sm-h`, `pad: 0,4`, `a11y-role="menu-bar"`, `a11y-landmark="true"`).
- Supports Alt-key mnemonic activation: pressing and releasing `Alt` (or `F10`) highlights the first top-level menu and underlines each menu's `mnemonic` character (`&File` → `F`); pressing `Alt+F` directly opens the `File` `FluentOverlays.hosted_menu_surface` at `BottomStart`.
- While any top-level menu is open, moving the pointer over another top-level header or pressing `ArrowLeft` / `ArrowRight` smoothly switches the open menu (classic Windows menu-bar hot-tracking). `Escape` closes the menu and restores focus.

```roc
MenuBarMenu(ctx) := {
	key : Str,
	title : Str,
	mnemonic : [NoMnemonic, Mnemonic(U8)] ?? NoMnemonic,
	items : List(FluentOverlays.MenuItem(ctx)),
}

MenuBarProps(ctx) := {
	menus : List(MenuBarMenu(ctx)),
	trailing : Elem(ctx) ?? Ui.empty(),
	label : Signal(ctx, Str) ?? Engine.const("Application menu"),
}

menu_bar : MenuBarProps(ctx) -> Elem(ctx)
```

#### 3.3.6 `command_palette` (`Ctrl+K` Modal Fuzzy Search)

- Modal search-and-execute overlay triggered by a configurable global shortcut (default `Ctrl+K`, plus optional `Ctrl+Shift+P`) via the Section 2.5 `"window-key-down"` hook.
- Built on `FluentOverlays.hosted_dialog` (`size: Custom(600)`, `dismiss_on_outside: Bool.True`, `initial_focus: palette_input_ref`) with a sticky borderless search header (`Search` glyph + `prim-text-edit` + `Esc` keycap hint), scrollable grouped results list (capped at `380` DIP), and subtle keyboard hint footer (`↑↓ Navigate · ↵ Run · Esc Close`).
- **Pure-Roc Fuzzy Matcher (`Dashboard.fuzzy_match`):**
  - Case-insensitive ASCII subsequence match with deterministic relevance scoring:
    - Exact prefix match (`+100`) > word-boundary match after space/hyphen/slash (`+40`) > consecutive character run (`+25`) > matched in `title` (`2×`) vs `group`/`keywords` (`1×`), penalized gently by target length.
  - Pure function `fuzzy_score : Str, Str -> [NoMatch, Score(I32)]` fully unit-tested in `expect` blocks; runs in `< 1.0 ms` for 200 commands.
- **Keyboard:** `ArrowDown` / `ArrowUp` wrap through filtered matches, `Enter` executes the highlighted command, records it in recent keys (up to 5), and closes the palette; `Escape` clears non-empty query first or closes immediately when empty.

```roc
PaletteCommand := {
	key : Str,
	title : Str,
	group : Str ?? "Commands",
	subtitle : Str ?? "",
	shortcut : Str ?? "",
	icon : Ui.CommandIcon ?? NoIcon,
	keywords : Str ?? "",
	enabled : Bool ?? Bool.True,
}

CommandPaletteProps(ctx) := {
	open : Signal(ctx, Bool),
	on_open_change : HandlerOf(ctx, Bool),
	commands : Signal(ctx, List(PaletteCommand)),
	on_execute : HandlerOf(ctx, Str),
	recent_keys : Signal(ctx, List(Str)) ?? Engine.const([]),
	placeholder : Str ?? "Type a command or search...",
	empty_text : Str ?? "No matching commands",
	shortcut_hint : Str ?? "Ctrl+K",
}

command_palette : CommandPaletteProps(ctx) -> Elem(ctx)
```

---

### 3.4 Surfaces & Feedback Components

#### 3.4.1 `drawer` / `side_sheet`

- Slide-over detail, filter, or inspector sheet docked to `Start` (left) or `End` (right) of its parent container or window.
- **Two Layout Modes:**
  - `Overlay`: mounts as a `pos: Absolute, inset: 0,0,0,0` full-container layer with a `@smoke` backdrop + side-docked elevated panel (`@dialog.fill`, 1 DIP `@stroke.surface` inner edge border, `shadow-flyout`), `Escape` and optional `dismiss_on_outside` close, focus trapped while open.
  - `Inline`: participates in normal horizontal flex layout beside main content (zero smoke, pushes main content cleanly — ideal for `Wide >= 1440` inspector panes).
- **Sizes:** `Narrow` (`320` DIP), `Standard` (`420` DIP), `Wide` (`560` DIP), `Custom(U32)` (clamped `260..=900` DIP, never exceeding `viewport_w - 32`).
- **Motion:** Translates `±32` DIP + opacity `0 → 1` over `250 ms EaseOut` (`controlNormal`) on open, `167 ms EaseIn` (`controlFast`) on close; snaps immediately under Reduced Motion.

```roc
DrawerSide : [Start, End]
DrawerMode : [Inline, Overlay]
DrawerSize : [Narrow, Standard, Wide, Custom(U32)]

DrawerProps(ctx) := {
	open : Signal(ctx, Bool),
	on_close : HandlerOf(ctx, {}),
	title : Signal(ctx, Str),
	subtitle : Signal(ctx, Str) ?? Engine.const(""),
	side : DrawerSide ?? End,
	mode : DrawerMode ?? Overlay,
	size : DrawerSize ?? Standard,
	dismiss_on_outside : Bool ?? Bool.True,
	header_actions : Elem(ctx) ?? Ui.empty(),
	footer : [NoFooter, Footer(Elem(ctx))] ?? NoFooter,
}

drawer : DrawerProps(ctx), Elem(ctx) -> Elem(ctx)
```

#### 3.4.2 `toast_stack` & Opaque `ToastQueue` State Machine

```roc
ToastId : U64

ToastSeverity : [Info, Success, Warning, Critical]

ToastDuration : [Auto, DurationMs(U32), Sticky]

ToastAnchor : [BottomEnd, TopEnd, TopCenter, BottomCenter]

ToastAction := {
	key : Str,
	label : Str,
}

ToastInput := {
	title : Str,
	message : Str ?? "",
	severity : ToastSeverity ?? Info,
	duration : ToastDuration ?? Auto,
	action : [NoAction, Action(ToastAction)] ?? NoAction,
	assertive : Bool ?? Bool.False,
}

ToastItem : {
	id : ToastId,
	title : Str,
	message : Str,
	severity : ToastSeverity,
	action : [NoAction, Action(ToastAction)],
	remaining_ms : [Sticky, Remaining(U32)],
	paused : Bool,
	assertive : Bool,
}

## Opaque toast notification queue enforcing stacking caps, FIFO promotion,
## pause-on-hover remaining time accounting, and deterministic expiry.
ToastQueue :: {
	next_id : ToastId,
	max_visible : U32,
	max_queued : U32,
	visible : List(ToastItem),
	backlog : List(ToastItem),
}.{
	empty : { max_visible : U32 ?? 3, max_queued : U32 ?? 20 } -> ToastQueue
	push : ToastQueue, ToastInput -> (ToastQueue, ToastId)
	dismiss : ToastQueue, ToastId -> ToastQueue
	dismiss_all : ToastQueue -> ToastQueue
	pause : ToastQueue, ToastId, U32 -> ToastQueue
	resume : ToastQueue, ToastId -> ToastQueue
	tick_elapsed : ToastQueue, U32 -> ToastQueue
	next_timeout_ms : ToastQueue -> [NoTimer, AfterMs(U32)]
	visible_items : ToastQueue -> List(ToastItem)
}

ToastStackProps(ctx) := {
	queue : Signal(ctx, ToastQueue),
	on_queue_change : HandlerOf(ctx, ToastQueue),
	on_action : HandlerOf(ctx, { id : ToastId, action_key : Str }),
	anchor : ToastAnchor ?? BottomEnd,
}

## Mount inside `Ui.window({ toast_layer: ToastLayer(Dashboard.toast_stack(...)) }, content)`.
toast_stack : ToastStackProps(ctx) -> Elem(ctx)
```

**Toast Card Visual Spec:**
- Width: `320..380` DIP (clamped to `viewport_w - 32` on `Compact`).
- Surface: `@card.elevated` (or `@infobar.<severity>.fill` subtle accent bar `3` DIP wide along the left edge), `1` DIP `@stroke.surface.flyout` border (`2` DIP `windowText` in High Contrast), `radius: 8`, `pad: 12,14`, `shadow-flyout`.
- Severity icon badge (`20 × 20` circle in `@infobar.<severity>.icon-bg` + `@infobar.<severity>.icon-fg` glyph: `Info`, `Check`, `Warning`, `Error`).
- Optional `Action` button (`Subtle` / `Accent` compact link-button) + `Close` (`×`) button (`28 × 28`, `a11y-name="Dismiss notification"`).

#### 3.4.3 `skeleton` (Geometry-Preserving Loading Placeholders)

- Prevents layout shift while workers or HTTP requests load by matching exact control/card dimensions (`@size.row-h`, `kpi_card` height, etc.).
- Default animation: smooth opacity oscillation `0.45 ↔ 0.85` over `1200 ms EaseInOut` loop via `Primitive.Transition` (`prop: "opacity"`, `repeat: Loop`) over `@control.alt-tertiary` (`#0000000F` Light / `#FFFFFF14` Dark).
- **Reduced Motion & High Contrast:** Automatically disables looping animation when `SceneTokens.reduced_motion` is true (host already suppresses transitions via `scene.set_reduced_motion` at `host/src/scene/mod.rs:592`), rendering a static subtle plate (`1` DIP `grayText` dashed/solid border in High Contrast).
- Accessibility: `a11y-hidden="true"` on individual shimmer shapes; wrapper container exposes `a11y-role="status"`, `a11y-live="polite"`, `a11y-name="Loading..."` once per loading region.

```roc
SkeletonShape : [
	TextLine({ width : Ui.SizeSpec }),
	TextBlock({ lines : U32, last_line_pct : U32 }),
	Rect({ width : Ui.SizeSpec, height : U32, radius : U32 }),
	Circle({ diameter : U32 }),
	KpiCardPlaceholder,
	TableRowsPlaceholder({ rows : U32 }),
]

SkeletonProps := {
	shape : SkeletonShape,
	animated : Bool ?? Bool.True,
	label : Str ?? "Loading content",
}

skeleton : SkeletonProps -> Elem(ctx)
```

#### 3.4.4 `empty_state`

- Centered zero-data / error / filtered-out recovery surface (`Compact` for cards/drawers with 32 DIP glyph & 16 DIP padding; `Standard` for full pages with 48 DIP glyph in a `72 × 72` subtle circular well & 32 DIP padding).
- Description text capped at `max_w: 400` DIP, centered, `SecondaryText`, followed by optional primary Accent CTA + secondary Subtle CTA (`Ui.hstack({ spacing: 8, justify: Center })`).

```roc
EmptyStateProps(ctx) := {
	icon : Ui.Glyph ?? Search,
	title : Signal(ctx, Str),
	description : Signal(ctx, Str) ?? Engine.const(""),
	size : [Compact, Standard] ?? Standard,
	primary_action : Elem(ctx) ?? Ui.empty(),
	secondary_action : Elem(ctx) ?? Ui.empty(),
}

empty_state : EmptyStateProps(ctx) -> Elem(ctx)
```

---

### 3.5 Executive & Utility Widgets

#### 3.5.1 `kpi_card`, `stat_strip`, & `metric_tile`

- **`kpi_card`:** Elevated Fluent card (`@card.default`, `1` DIP `@stroke.card.default`, `radius: 8`, `pad: @space.card-pad`) with:
  - Top row: muted `Caption` / `Body` label (`SecondaryText`) + optional trailing icon or info tooltip.
  - Primary metric: `Title` (`28` DIP Semibold) or `Heading` (`18` DIP Semibold in `Compact`) with **`numerals: Tabular`** so live ticking numbers never jitter horizontally.
  - Trend delta pill: semantic arrow glyph (`Up` `↗`, `Down` `↘`, `Flat` `→`) + delta string tinted by `sentiment` (`Positive` → `@badge.success.*`, `Negative` → `@badge.critical.*`, `Neutral` → `@badge.neutral.*`) — decoupling direction from sentiment so "-12% Latency" renders `Down` + `Positive`!
  - Optional `comparison` caption ("vs. prior 30d") + optional `sparkline : Elem(ctx)` slot (`48` DIP high mini-chart / `Ui.canvas`).
  - Optional `on_press` turns the entire card into a focusable drill-down button with `@control.secondary` hover fill and focus ring.
- **`stat_strip`:** Single horizontal `Elevated` card dividing 2–6 compact KPI metrics with vertical `1` DIP `@stroke.divider` hairlines; automatically switches to a 2-column `Ui.grid` when `breakpoint == Compact`.
- **`metric_tile`:** Ultra-compact 1–2 line metric row (`@size.row-h` min height) for sidebars, drawers, and alert panels: leading dot/icon + label + spacer + tabular value + optional badge.

```roc
TrendDirection : [Up, Down, Flat]
TrendSentiment : [Positive, Negative, Neutral]

KpiDelta := {
	text : Str,
	direction : TrendDirection,
	sentiment : TrendSentiment,
}

KpiCardProps(ctx) := {
	label : Signal(ctx, Str),
	value : Signal(ctx, Str),
	delta : Signal(ctx, [NoDelta, Delta(KpiDelta)]) ?? Engine.const(NoDelta),
	comparison : Signal(ctx, Str) ?? Engine.const(""),
	icon : Signal(ctx, Ui.CommandIcon) ?? Engine.const(NoIcon),
	sparkline : Elem(ctx) ?? Ui.empty(),
	on_press : [StaticCard, OnPress(HandlerOf(ctx, Engine.Click))] ?? StaticCard,
	tooltip : Signal(ctx, Str) ?? Engine.const(""),
}

kpi_card : KpiCardProps(ctx) -> Elem(ctx)

StatStripItem(ctx) := {
	key : Str,
	label : Signal(ctx, Str),
	value : Signal(ctx, Str),
	delta : Signal(ctx, [NoDelta, Delta(KpiDelta)]) ?? Engine.const(NoDelta),
	tone : Signal(ctx, Ui.SemanticTone) ?? Engine.const(Primary),
}

StatStripProps(ctx) := {
	items : List(StatStripItem(ctx)),
	breakpoint : Signal(ctx, Breakpoint) ?? Engine.const(Expanded),
}

stat_strip : StatStripProps(ctx) -> Elem(ctx)

MetricTileProps(ctx) := {
	label : Signal(ctx, Str),
	value : Signal(ctx, Str),
	icon : Signal(ctx, Ui.CommandIcon) ?? Engine.const(NoIcon),
	status_dot : Signal(ctx, [NoDot, Dot(Ui.SemanticTone)]) ?? Engine.const(NoDot),
	badge : Signal(ctx, Str) ?? Engine.const(""),
}

metric_tile : MetricTileProps(ctx) -> Elem(ctx)
```

#### 3.5.2 `gauge` / `radial_progress` (Built on `Geometry.arc`)

- Uses `Geometry.arc` (`platform/Geometry.roc:252`, `sweep` in turns `0.0..=1.0` clockwise from 12 o'clock) rendered in a zero-overhead `prim-shape` / `Ui.canvas` vector layer — crisp at every DPI (100%–300%) with `StrokeCap: Round`.
- **Two Variants:**
  - `Ring`: full 360° circle (`start: 0.0`, track `sweep: 0.9999`, value `sweep: fraction`).
  - `SemiCircle`: 240° executive speedometer arc (`start: 0.6667` i.e. 8 o'clock, total span `0.6667` turns ending at 4 o'clock).
- **Semantic Thresholds:** Optional ordered threshold list `[Threshold({ up_to : F32, tone : Ui.SemanticTone })]` (e.g., `<= 0.70 => Positive`, `<= 0.90 => Warning`, `else Critical`) automatically resolves stroke token (`@badge.success.text` / `@text.success`, `@text.warning`, `@text.critical`, or `@accent.default`).
- **Center Readout:** Stacked tabular formatted value (`Heading` / `BodyStrong`) + muted `Caption` label centered inside the arc via `LayoutDir::Stack`.
- **Accessibility:** `a11y-role="progress"`, `a11y-name`, `a11y-value-min="0"`, `a11y-value-max="100"`, `a11y-value-now`, `a11y-value-text`.

```roc
GaugeShape : [Ring, SemiCircle]

GaugeThreshold := {
	up_to : F32,
	tone : Ui.SemanticTone,
}

GaugeProps(ctx) := {
	value : Signal(ctx, F32),       # Clamped 0.0..=1.0
	label : Signal(ctx, Str),
	value_text : Signal(ctx, Str),  # e.g. "84%" or "14.2 ms"
	caption : Signal(ctx, Str) ?? Engine.const(""),
	shape : GaugeShape ?? Ring,
	diameter : U32 ?? 104,
	stroke_width : F32 ?? 8.0,
	tone : Signal(ctx, Ui.SemanticTone) ?? Engine.const(Accent),
	thresholds : List(GaugeThreshold) ?? [],
}

gauge : GaugeProps(ctx) -> Elem(ctx)
```

#### 3.5.3 `segmented_control` (Standalone Pill Switcher)

- Distinct from `Ui.tabs`: has no attached content pane and exposes `a11y-role="radio-group"` + `a11y-role="radio"` items — suited for inline toolbar/card selectors (`1H | 24H | 7D | 30D`, `Table | Cards | Split`).
- Anatomy: Inset track (`@control.alt-secondary`, `1` DIP `@stroke.control.default`, `radius: 6`, `pad: 2`) holding equal or natural-width segments (`min_h: @size.control-sm-h`); active segment draws an elevated `@control.solid` pill (`radius: 4`, `1` DIP `@stroke.control.default`, `BodyStrong` `@text.primary`); inactive segments use `@text.secondary` → `@text.primary` on hover.
- Keyboard: single tab stop (`Tab` enters selected item); `ArrowLeft`/`ArrowRight`/`Home`/`End` move and select.

```roc
SegmentItem(ctx) := {
	key : Str,
	label : Signal(ctx, Str),
	icon : Signal(ctx, Ui.CommandIcon) ?? Engine.const(NoIcon),
	tooltip : Signal(ctx, Str) ?? Engine.const(""),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
}

SegmentedControlProps(ctx) := {
	label : Signal(ctx, Str),
	selected : Signal(ctx, Str),
	on_select : HandlerOf(ctx, Str),
	size : [Compact, Standard] ?? Standard,
	equal_width : Bool ?? Bool.False,
}

segmented_control : SegmentedControlProps(ctx), List(SegmentItem(ctx)) -> Elem(ctx)
```

#### 3.5.4 `chip` & `chip_group`

- Compact rounded tokens (`min_h: @size.control-sm-h`, `radius: 14`, `pad: 0,@space.pad-x`) for active query filters, multi-value tags, and faceted dashboard controls:
  - `Filter`: toggleable (`selected` renders `@badge.accent.fill` + `1` DIP `@badge.accent.border` + leading `Check` glyph + `@badge.accent.text`; unselected renders `@control.default` + `@stroke.control.default`).
  - `Dismissible`: displays trailing `16 × 16` `Close` (`×`) icon button invoking `on_dismiss`; `Backspace`/`Delete` while chip is focused also invokes `on_dismiss`.
  - `Static`: read-only semantic tag (`tone : Ui.SemanticTone`).
- `chip_group` wraps chips cleanly with `Ui.wrap({ spacing_x: 6, spacing_y: 6 })` and optional trailing `"Clear all"` subtle action when active filter count > 0.

```roc
ChipVariant(ctx) := [
	Filter({ selected : Signal(ctx, Bool), on_toggle : HandlerOf(ctx, Bool) }),
	Dismissible({ on_dismiss : HandlerOf(ctx, {}) }),
	Static(Ui.SemanticTone),
]

ChipProps(ctx) := {
	label : Signal(ctx, Str),
	variant : ChipVariant(ctx),
	icon : Signal(ctx, Ui.CommandIcon) ?? Engine.const(NoIcon),
	count : Signal(ctx, [NoCount, Count(U32)]) ?? Engine.const(NoCount),
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
}

chip : ChipProps(ctx) -> Elem(ctx)

ChipGroupProps(ctx) := {
	label : Signal(ctx, Str),
	on_clear_all : [NoClearAll, ClearAll(HandlerOf(ctx, {}))] ?? NoClearAll,
	clear_label : Str ?? "Clear all",
}

chip_group : ChipGroupProps(ctx), List(Elem(ctx)) -> Elem(ctx)
```

#### 3.5.5 `pagination_bar`

- Horizontal bar (`dir: Row, justify: Between, align: Center, wrap: true`) pairing:
  - Left: Tabular range summary (`"Showing 1–25 of 1,420"`) + optional page-size `Ui.combo_box` (`[25, 50, 100]`).
  - Right: `First` / `Previous` icon buttons + compact page-number pills generated by a pure-Roc `Dashboard.page_window(current, total_pages)` helper (max 7 slots with `Ellipsis` markers, e.g. `[1, …, 4, 5, 6, …, 24]`) + `Next` / `Last` icon buttons.

```roc
PageSlot : [Page(U32), Ellipsis]

## Pure helper computing at most 7 visible page slots with ellipsis collapsing.
page_window : { current : U32, total_pages : U32 } -> List(PageSlot)

PaginationBarProps(ctx) := {
	page : Signal(ctx, U32),          # 1-based current page
	page_size : Signal(ctx, U32),
	total_items : Signal(ctx, U64),
	on_page_change : HandlerOf(ctx, U32),
	page_sizes : List(U32) ?? [],     # Empty hides page-size picker
	on_page_size_change : [FixedSize, OnPageSizeChange(HandlerOf(ctx, U32))] ?? FixedSize,
}

pagination_bar : PaginationBarProps(ctx) -> Elem(ctx)
```

#### 3.5.6 `property_grid` / `description_list`

- Structured key-value inspector for detail `drawer`s, selected `DataGrid` rows, and entity overview cards.
- Layouts: `Horizontal({ label_width : U32 })` (key left in `SecondaryText`, value right in `PrimaryText`), `Stacked` (caption key above body value), `TwoColumn` (2-up `Ui.grid` of stacked pairs, auto-collapsing to 1 column on `Compact`).
- Optional `copy_value : Signal(ctx, Str)` mounts an inline subtle `Ui.copy_button` with copied-checkmark feedback.

```roc
PropertyRow(ctx) := {
	key : Str,
	label : Signal(ctx, Str),
	value : Elem(ctx),
	copy_text : [NotCopyable, Copyable({ text : Signal(ctx, Str), on_result : HandlerOf(ctx, Ui.CopyResult) })] ?? NotCopyable,
}

DescriptionLayout : [Horizontal({ label_width : U32 }), Stacked, TwoColumn]

PropertyGridProps(ctx) := {
	layout : DescriptionLayout ?? Horizontal({ label_width: 140 }),
	dividers : Bool ?? Bool.True,
	label : Signal(ctx, Str) ?? Engine.const("Properties"),
}

property_grid : PropertyGridProps(ctx), List(PropertyRow(ctx)) -> Elem(ctx)
```

#### 3.5.7 `avatar`, `persona`, & `presence_badge`

- **`avatar`:** Circular badge (`Xs = 24`, `Sm = 28`, `Md = 32`, `Lg = 40`, `Xl = 48` DIP). Renders packaged `IconAsset` / `ImageSource` when supplied, otherwise deterministic 1–2 character initials (`Dashboard.initials("Ada Lovelace") == "AL"`) over an accessible hash-selected subtle tinted palette (6 WCAG-AA-verified Light/Dark neutral-pastel pairs, overridden by High Contrast `button`/`buttonText`).
- **`presence_badge`:** Bottom-right `10..14` DIP circular badge with a `2` DIP `@bg.solid` cutout ring and **both** semantic color AND distinct inner glyph (`Available` = solid check, `Busy` = solid minus, `Away` = clock arc, `DoNotDisturb` = slash/bar, `Offline` = hollow ring, `Unknown` = question dot) so status is never conveyed by color alone (WCAG 1.4.1).
- **`persona`:** Horizontal composition of `avatar` + optional `presence_badge` + stacked `name` (`BodyStrong`), `secondary` role/email (`Caption`, `SecondaryText`), and optional `tertiary` status line.

```roc
AvatarSize : [Xs, Sm, Md, Lg, Xl]

PresenceStatus : [Available, Busy, Away, DoNotDisturb, Offline, Unknown]

AvatarSource(ctx) := [
	Initials,
	Asset(Signal(ctx, Str)),
	Photo(Signal(ctx, Ui.ImageSource)),
]

AvatarProps(ctx) := {
	name : Signal(ctx, Str),
	source : AvatarSource(ctx) ?? Initials,
	size : AvatarSize ?? Md,
	presence : Signal(ctx, [NoPresence, Presence(PresenceStatus)]) ?? Engine.const(NoPresence),
}

avatar : AvatarProps(ctx) -> Elem(ctx)

PersonaProps(ctx) := {
	name : Signal(ctx, Str),
	secondary : Signal(ctx, Str) ?? Engine.const(""),
	tertiary : Signal(ctx, Str) ?? Engine.const(""),
	source : AvatarSource(ctx) ?? Initials,
	size : AvatarSize ?? Md,
	presence : Signal(ctx, [NoPresence, Presence(PresenceStatus)]) ?? Engine.const(NoPresence),
	text_position : [TextAfter, AvatarOnly] ?? TextAfter,
}

persona : PersonaProps(ctx) -> Elem(ctx)
```

#### 3.5.8 `rich_tooltip` & `teaching_tip`

- **`rich_tooltip`:** Structured non-modal hover/focus info card built on `FluentOverlays.hosted_flyout` with hover-intent timer (`600 ms` show, `150 ms` grace close so the pointer can cross into the card to read/copy). Contains bold title + body description + optional keyboard shortcut pill (`Ctrl+Shift+E`) + optional footer metric line. Never steals focus; `Escape` dismisses.
- **`teaching_tip`** (WinUI 3 `TeachingTip`): Anchored onboarding / feature-discovery callout (`max_w: 336` DIP) with optional top hero image/icon banner, `BodyStrong` title, `Body` explanation, optional primary Accent + secondary Subtle CTA buttons, top-right `Close` (`×`) button, and controlled `open : Signal(ctx, Bool)` + `light_dismiss : Bool`.

```roc
RichTooltipProps(ctx) := {
	title : Signal(ctx, Str),
	description : Signal(ctx, Str),
	shortcut : Str ?? "",
	footer : Elem(ctx) ?? Ui.empty(),
	placement : FluentOverlays.Placement ?? Top,
}

rich_tooltip : RichTooltipProps(ctx), Elem(ctx) -> Elem(ctx)

TeachingTipProps(ctx) := {
	open : Signal(ctx, Bool),
	on_close : HandlerOf(ctx, {}),
	title : Signal(ctx, Str),
	subtitle : Signal(ctx, Str),
	icon : Signal(ctx, Ui.CommandIcon) ?? Engine.const(NoIcon),
	hero : Elem(ctx) ?? Ui.empty(),
	placement : FluentOverlays.Placement ?? BottomStart,
	light_dismiss : Bool ?? Bool.False,
	primary_action : [NoAction, Action({ label : Str, on_press : HandlerOf(ctx, Engine.Click) })] ?? NoAction,
	secondary_action : [NoAction, Action({ label : Str, on_press : HandlerOf(ctx, Engine.Click) })] ?? NoAction,
}

teaching_tip : TeachingTipProps(ctx), Elem(ctx) -> Elem(ctx)
```

---

### 3.6 Upgrades to Existing `Ui` Controls

#### 3.6.1 `Ui.tabs` Upgrades (WinUI 3 `TabView` Document Tabs)

Upgrade `Ui.TabStyle`, `Ui.TabProps`, and `Ui.TabsProps` (`platform/Ui.roc:1220-1288`, `platform/FluentControls.roc:4018`) directly, implementing `docs/design/fluent/tabs.md` §6 completely:

```roc
TabStyle : [Underline, Segmented, Document]

TabProps(ctx) := {
	badge : Signal(ctx, TabBadge) ?? Engine.const(NoBadge),
	icon : Signal(ctx, CommandIcon) ?? Engine.const(NoIcon),
	closable : Bool ?? Bool.False,
	on_close : [NotClosable, OnClose(HandlerOf(ctx, {}))] ?? NotClosable,
	dirty : Signal(ctx, Bool) ?? Engine.const(Bool.False),
}

TabsProps(ctx) := {
	label : Signal(ctx, Str),
	selected : Signal(ctx, Str),
	on_select : HandlerOf(ctx, Str),
	style : TabStyle ?? Underline,
	label_visibility : LabelVisibility ?? Visible,
	on_add : [NoAdd, OnAdd(HandlerOf(ctx, {}))] ?? NoAdd,
	add_tooltip : Str ?? "New tab",
	overflow_picker : Bool ?? Bool.False,
	trailing : Elem(ctx) ?? Ui.empty(),
}
```

**Exact `Document` (`TabView`) Geometry & Behavior (`docs/design/fluent/tabs.md` §6):**
- Tab width `min_w: 100`, `max_w: 240`, `min_h: @size.tab-h` (32 DIP in Compact / 36–40 in Standard), top-only corner radius `8,8,0,0`, `12` DIP header label (`caption`), `16` DIP leading icon (`10` DIP gap), `1` DIP vertical `@stroke.divider` separators between unselected tabs.
- Selected tab fills with `@card.elevated` / `background.solid.tertiary` and `1` DIP top/left/right `@stroke.card.default` border.
- **Dirty Dot + Close Button (`32 × 24`):** When `dirty == True` and not hovered, renders a `6 × 6` DIP `@accent.default` dot in the close-button slot; on tab hover/focus, swaps to the `Close` (`U+E711`, 10 DIP) button. Middle-click (`button == 1`) and `Ctrl+F4` invoke `on_close` when `closable == True`.
- **`+` Add Button (`32 × 24`):** Rendered directly after the last tab (inside or adjacent to the horizontal `prim-scroll` strip).
- **Overflow Scroll + Picker:** Wrapping the tab row in `Primitive.static_scroll({ axis: X })` enables smooth horizontal scrolling; when `overflow_picker == True`, a trailing `ChevronDown` `FluentOverlays.hosted_menu_button` lists every tab (with dirty indicator & active checkmark) for instant jumping in workspaces with 15+ open tabs.
- **Trailing Slot:** Right-aligned after a flexible `Ui.spacer()` for tab-context actions (split view, refresh, settings).

#### 3.6.2 Interactive Fluent Status Bar Upgrade (`Ui.StatusBarProps`)

Replace the legacy Win32 `STATUSCLASSNAMEW` (`host/src/window_chrome.rs:152`) unconditionally with an interactive Fluent single-surface status bar inside `Ui.window`'s `SceneHost` chrome (deleting `STATUSCLASSNAMEW` chrome code in the same phase and updating `status_texts()` spec introspection to read `spec-kind="status-bar"` / `spec-kind="status-part"` nodes):

```roc
StatusPart(ctx) := {
	text : Signal(ctx, Str),
	width : U32 ?? 128,
	tone : Signal(ctx, SemanticTone) ?? Engine.const(Secondary),
	dot : Signal(ctx, [NoDot, Dot(SemanticTone)]) ?? Engine.const(NoDot),
	progress : Signal(ctx, [NoInlineProgress, InlineProgress(Progress)]) ?? Engine.const(NoInlineProgress),
	on_press : [StaticPane, OnPress(HandlerOf(ctx, Engine.Click))] ?? StaticPane,
	tooltip : Signal(ctx, Str) ?? Engine.const(""),
}

StatusBarProps(ctx) := {
	text : Signal(ctx, Str),
	leading : List(StatusPart(ctx)) ?? [],
	trailing : List(StatusPart(ctx)) ?? [],
	toast_layer : [NoToastLayer, ToastLayer(Elem(ctx))] ?? NoToastLayer, # Also available on WindowProps
}
```

And on `Ui.WindowProps(ctx)`:
```roc
toast_layer : [NoToastLayer, ToastLayer(Elem(ctx))] ?? NoToastLayer,
```

**Fluent Status Bar Visual Spec:**
- Height: `@size.status-bar-h` (`24` DIP Compact / `28` DIP Standard / `32` DIP Comfortable), `1` DIP top `@stroke.divider`, `@layer.default` fill, `pad: 0,10`.
- Status dots: `7 × 7` DIP circle tinted by `@badge.<tone>.text` / semantic foreground token (`Positive` green, `Warning` amber, `Critical` red, `Accent` blue), accompanied by text so status is never color-only.
- Compact inline progress: `64 × 4` DIP Fluent progress bar (`@progress.track` + `@progress.fill`, indeterminate slide or determinate width) rendered beside the pane's `Caption` text.
- Clickable panes (`OnPress`): subtle hover plate (`@subtle.secondary`, `radius: 3`, `cursor: Pointer`, `focusable: true`, `a11y-role="button"`), enabling 1-click density toggles, theme pickers, or connection diagnostics right from the status bar.

---

## 4. Accessibility, Fluent 2 Visual Spec, Performance Budgets & Testing Plan

### 4.1 UIA Role & Pattern Matrix

Most required roles already exist in `host/crates/host-a11y/src/tree.rs:807-856`. Add **four** missing standard AccessKit roles (`MenuBar`, `Navigation`, `TabPanel`, `Alert`) to `Primitive.Role` (`platform/Primitive.roc:280`), `host_scene::A11yRole`, and `host-a11y/src/tree.rs`:

| Component | UIA / AccessKit Role | Required Properties & Patterns |
|---|---|---|
| `navigation_view` pane | `Navigation` *(new)* | `name="Navigation"`, landmark=`true`; items use `ListItem` / `Button` with `a11y-selected`, `expanded` on groups |
| `breadcrumb_bar` | `Navigation` *(new)* | `name="Breadcrumb"`; ancestors are `Link`/`Button`, overflow is `Button` with `expanded`, current item has `selected=true` |
| `command_bar` | `Toolbar` *(existing)* | `name`, horizontal orientation; buttons `Button`, toggles `Button` + `checked`, overflow `"More options"` + `expanded` |
| `split_button` | `Group` → 2× `Button` | Primary `Button` (Invoke); secondary `Button` (`name="More options"`, `expanded`) |
| `toggle_button` | `Button` *(existing)* | `a11y-checked="true"\|"false"` (UIA `Toggle` pattern) |
| `menu_bar` | `MenuBar` *(new)* | Top-level items `MenuItem` with `expanded`, `access_key` mnemonic hint; dropdowns `Menu` / `MenuItem` |
| `command_palette` | `Dialog` *(existing)* | `a11y-modal="true"`, `name="Command palette"`; search `Search`; results `ListBox` / `ListBoxOption` with `selected` |
| `drawer` | `Dialog` (`Overlay`) / `Region` (`Inline`) | `a11y-modal="true"` when `Overlay`; `name=title`; landmark=`true` |
| `toast_stack` | `Status` (`Polite`) + `Alert` *(new, `Assertive`)* | `a11y-live="polite"\|"assertive"`; individual cards `Region` with focusable `Button`s |
| `skeleton` | Wrapper `Status` (`Polite`), shapes `hidden=true` | Announces `"Loading..."` once; decorative rects omitted from UIA tree |
| `kpi_card` / `stat_strip` | `Region` (or `Button` if clickable) | `name="<label>: <value>, <delta>"` single coherent screen-reader readout |
| `gauge` | `Progress` *(existing)* | `value_min=0`, `value_max=100`, `value_now`, `value_text` |
| `segmented_control` | `RadioGroup` → `Radio` *(existing)* | `a11y-checked="true"\|"false"`, `PositionInSet` / `SizeOfSet` |
| `chip` / `chip_group` | `List` → `Button` / `Group` | Filter chips expose `a11y-checked`; dismissible chips expose `Remove <label>` button |
| `property_grid` | `List` → `ListItem` *(existing)* | Label + value combined in accessible description; copy button named `"Copy <label>"` |
| `avatar` / `persona` | `Image` (or `hidden=true` inside `Persona`) | Presence text included in `name` (e.g. `"Ada Lovelace, Available"`) |
| `rich_tooltip` / `teaching_tip` | `Tooltip` / `Dialog` (non-modal) | `described_by` link for `rich_tooltip`; `name=title` for `teaching_tip` |
| `Ui.tabs` (`Document`) | `TabList` → `Tab` + `TabPanel` *(new)* | `selected`, close button `name="Close <tab>"`, add button `name="New tab"` |
| Interactive `StatusBar` | `Status` *(existing)* | Landmark=`true`; clickable panes `Button` with `name` + `description` |

### 4.2 Keyboard Navigation & Layered Dismissal Contract

| Shortcut | Scope | Behavior |
|---|---|---|
| `Ctrl+K` | Window-wide (not swallowed by `TextEdit`) | Toggles `CommandPalette`; focuses search input; restores prior focus on close |
| `F6` / `Shift+F6` | Window-wide | Cycles keyboard focus forward/backward across mounted `a11y-landmark="true"` regions (`MenuBar` → `CommandBar` → `NavigationView` → Main Content → Open `Drawer` → `StatusBar` → Non-empty `ToastStack`) |
| `Alt` / `F10` | Window-wide | Activates `MenuBar` focus & reveals mnemonic underlines; `Alt+<letter>` opens matching top-level menu |
| `Ctrl+Tab` / `Ctrl+Shift+Tab` | Focused inside `Ui.tabs` | Cycles next/previous tab (wrapping) |
| `Ctrl+F4` | Focused inside `Document` `Ui.tabs` | Invokes `on_close` on active closable tab |
| `Escape` | Layered top-down priority | Dismisses strictly **one** top-most layer per keypress in order: (1) Open `Menu` / `Flyout` / `RichTooltip` → (2) `CommandPalette` → (3) `Overlay` `Drawer` → (4) `Dialog` (`on_close_request`) → (5) `TeachingTip` |

### 4.3 Reduced Motion, High Contrast & 6-Theme WCAG AA Contrast Matrix

- **Reduced Motion (`SceneTokens.reduced_motion == true`):**
  - `skeleton` animation stops (renders static `@control.alt-tertiary` placeholder).
  - `drawer`, `dialog`, `toast_stack`, `navigation_view` indicator pill, and `gauge` snap in `0 ms` (all `Primitive.Transition` animations already suppressed globally by `scene.set_reduced_motion(true)` at `host/src/scene/mod.rs:592`).
- **Windows High Contrast (Aquatic, Desert, Dusk, Night Sky):**
  - Every `Dashboard` component uses semantic `@token` references mapped in `SceneTokens` (`host/src/scene/tokens.rs:2379`):
    - Surfaces (`kpi_card`, `drawer`, `toast`, `dialog`, `status_bar`) → `window` fill, `2` DIP `windowText` border (or `1` DIP `buttonText` separator).
    - Active indicators (`navigation_view` pill, `segmented_control` selected, `toggle_button` checked, `chip` selected) → `highlight` fill + `highlightText` foreground.
    - Disabled states → `grayText`.
    - Focus rings → `2` DIP `windowText` outer + `1` DIP `window` inner.
- **6 Gallery Themes (`examples/fluent/src/GalleryData.roc:53-114`):**
  - Automated unit test matrix verifies WCAG 2.1 AA (`>= 4.5:1` normal text, `>= 3.0:1` UI components/active indicators/gauge arcs/trend pills) in both Light AND Dark across all 6 themes:
    1. `Windows 11 Default` (`#0078D4`)
    2. `Iris` (`#635BFF`)
    3. `Forest` (`#107C10`)
    4. `Amber` (`#CA5010`)
    5. `Rose` (`#C239B3`)
    6. `Slate` (`#4C5A67`)

### 4.4 Performance Budgets

| Metric | Target Budget | Mechanism |
|---|---|---|
| Continuous window resize between breakpoints (e.g., 1280 → 1020 DIP) | **0 Roc turns**, >= 60 fps (`<= 16.6 ms`/frame) | `Effects::update_media_snapshot` suppresses unchanged booleans |
| Crossing a single breakpoint (1008 or 640 DIP) | **<= 1 Roc turn**, `<= 8 ms` total turn + layout | Edge-triggered `tag 22` push |
| Host-driven Light/Dark or `Density` switch (500-node dashboard) | **0 Roc turns**, `<= 1.5 ms` token re-resolve + Taffy relayout | `SceneHost::set_tokens` O(tokenized_nodes) pass |
| In-app Density dropdown click | **1 Roc turn** (single cell write on `Appearance`), `0` per-control signal updates | Zero-hole `@size.*` / `@space.*` tokens |
| `CommandPalette` fuzzy filter over 200 commands | `<= 1.5 ms` per keystroke | Pure ASCII subsequence scorer |
| Idle `ToastStack` (empty or sticky-only queue) | **0 timers**, **0 CPU wakeups** | Single on-demand `Engine.timer(next_timeout_ms)` |

### 4.5 Deterministic Testing & Screenshot Verification Matrix

1. **Rust Unit Tests:**
   - `host/src/media_query.rs`: parser & evaluator coverage (width/height/MQ4 range/dark/reduced-motion/forced-colors/compound `and`/invalid syntax/DPI rounding boundary at 125% & 150%).
   - `host/src/effects.rs`: service kind `16` initial emit, undeclared query refusal, edge-triggered deduplication, cancel cleanup.
   - `host/src/style.rs`: 4/5/7/8-segment `Appearance::parse` round-trip.
   - `host/src/scene/tokens.rs` & `host/src/scene/mod.rs`: all 20 `@size.*`/`@space.*`/`@text.*` tokens across `Compact`/`Standard`/`Comfortable`, comma-tuple `layout-pad` resolution, subtree `density` override precedence, 0-Roc-turn live density switch assertion, 6-theme Light/Dark/HC WCAG AA contrast assertions.
   - `host/src/scene/overlay_bridge.rs`: `DialogSize` clamping, `dismiss_on_outside`, modal Tab focus-trap cycling, saved-focus restore.
2. **Roc `expect` Tests:**
   - `platform/Dashboard.roc`: `breakpoint_from_flags`, `ToastQueue` state machine (push/cap/FIFO promotion/pause/resume/tick/dismiss), `fuzzy_score` ranking, `page_window` ellipsis math, `trim_separators`, `initials`, `GaugeThreshold` selection.
   - `platform/Ui.roc`: 8-segment `appearance_word`, `DialogProps` defaults, `TabsProps` `Document` construction, `StatusBarProps` interactive panes.
3. **Deterministic Headless `spec_run` Golden Screenshots (`examples/fluent`, `examples/starter`, `examples/http`):**
   - `fluent-expanded-light-standard.png` (`1280 × 800`, Light, `Standard` density, Windows 11 Default theme — `Dashboard.navigation_view` expanded + `CommandBar` + interactive Fluent `StatusBar`)
   - `fluent-expanded-dark-compact.png` (`1280 × 800`, Dark, `Compact` density, Iris theme — verifies tighter 24 DIP controls, 28 DIP rows, 13 DIP body across `examples/fluent`)
   - `fluent-medium-rail.png` (`800 × 700` via `ResizeWindow`, Light, `Standard` — verifies automatic `Compact` 48 DIP icon rail + `CommandBar` overflow `...`)
   - `fluent-compact-minimal.png` (`520 × 700` via `ResizeWindow`, Dark — verifies `Minimal` hamburger + 2-column `StatStrip`)
   - `fluent-overlays-palette-toast.png` (`1280 × 800`, `CommandPalette` open via `Ctrl+K` + `ToastStack` visible bottom-right + `Drawer` token inspector)
   - `fluent-high-contrast.png` (`1280 × 800`, Aquatic High Contrast — verifies 2 DIP borders & forced-color legibility)
   - `starter-commandbar-toast-empty.png` & `http-skeleton-empty.png` (verifying `Dashboard.command_bar`, `toast_stack`, `empty_state`, and `skeleton` in `examples/starter` and `examples/http`)

### 4.6 Examples Suite Upgrades (Zero New Example Apps)

In keeping with the **Examples Suite Stewardship Policy**, this proposal adds **zero new directories under `examples/`**. Instead, every adaptive shell, density, passive toast, modernized dialog, `Document` tab, interactive `StatusBar`, and `Dashboard` widget is demonstrated inside existing realistic showcase apps:

| Existing Example | Concrete Upgrades Grounded in Current App Code | Behavior & Visual Specs (`examples/*/tests/specs/`) |
|---|---|---|
| **`examples/fluent`** (`src/main.roc`, `src/GalleryData.roc`, `src/FluentStyle.roc`) | Replace the hand-rolled `top_bar()` + `Ui.split_pane` + `sidebar()` shell with real `Dashboard.navigation_view` over the 7 `GalleryData.categories` (`tokens`, `basic-input`, `text-pickers`, `collections`, `layout`, `status-overlays`, `graphics`), driven by `Engine.media_changes` responsive breakpoints (`Expanded` 240 DIP pane → `Medium` 48 DIP icon rail → `Compact` minimal overlay drawer). Add a live `Compact` / `Standard` / `Comfortable` density switcher in the header (extending `GalleryData.AppearanceChoice` & syncing `cells.density` to window `Appearance.density` with 0-Roc-turn token re-resolution). Add `Dashboard.command_bar` (with dynamic `...` overflow + `split_button` / `toggle_button`), `Dashboard.breadcrumb_bar`, `Ctrl+K` `Dashboard.command_palette` (fuzzy-searching all 7 categories, 6 themes, modes, backdrops, and density presets), slide-over `Dashboard.drawer` theme inspector (with `Dashboard.property_grid` and `Dashboard.avatar`/`persona` + `PresenceBadge`), and passive `Dashboard.toast_stack` (`ToastQueue`, e.g., `"Applied Iris theme — Undo"`). Upgrade `layout_page` to replace the hand-rolled `metric_tile` helper with `Dashboard.kpi_card`, `Dashboard.stat_strip`, `Dashboard.gauge`, `Dashboard.segmented_control`, `Dashboard.chip_group`, `Dashboard.pagination_bar`, and `Document`-style closable `Ui.tabs` (dirty dot + `+` button). Upgrade `status_overlays_page` with `Dashboard.skeleton` (driven by `"Animate"`), `Dashboard.empty_state`, `Dashboard.rich_tooltip`, `Dashboard.teaching_tip`, and upgraded `content_dialog()` on modernized `Ui.dialog` (`DialogSize`, sticky header/footer, scroll body, `dismiss_on_outside`). Replace legacy Win32 `STATUSCLASSNAMEW` `StatusBar` with the interactive single-surface Fluent `StatusBar` (clickable Theme / Mode / Density / Backdrop panes + status dot). | Refresh `gallery.scm`, `gallery-light.scm`, `gallery-dark.scm`, `gallery-themes.scm` goldens; add `gallery-responsive-compact.scm` and `gallery-overlays.scm` covering Light/Dark, `Compact` density, `Medium` rail (`800×700`), `Compact` minimal (`520×700`), `CommandPalette`+`Toast`+`Drawer`, and Aquatic High Contrast. |
| **`examples/starter`** (`src/main.roc`, `logic/ReadingList.roc`) | Upgrade the `"Reading list actions"` `Ui.toolbar` inside `design.browse_panel` to `Dashboard.command_bar` (graceful `...` overflow on narrow windows), add `Dashboard.toast_stack` for undoable passive feedback (`"Marked read — Undo"`, `"Removed title — Undo"`), and render `Dashboard.empty_state` inside `design.list_panel` when `rows` matches 0 items (with a `"Clear filter"` action when `cells.filter` is `"unread"` or `"read"`). **D11 note:** adds zero `Win.Features.*` grants (`native` stays `[Win.Features.image_codecs]`) so `scripts/build.roc` `starter.exe` PE dead-stripping checks remain intact. | Keep `reading-list.scm`, `status-narrow.scm`, `demo.scm` green; add `toast-empty-state.scm`. |
| **`examples/http`** (`src/main.roc`) | Inside `design.response_panel`, replace the blank collapsed `Win.Ui.vstack({}, [])` with `Dashboard.skeleton` shimmer lines while `request.phase != Idle` (active fetch) and `Dashboard.empty_state` before the first request (with a quick `"Fetch example.com"` action button). | Keep `simulated.scm`, `response-preview.scm`, `cancel.scm`, `origin-denied.scm`, `demo.scm` green; add `skeleton-empty-state.scm`. |

Upgraded `examples/fluent` adaptive shell layout:

```
┌──────────────────────────────────────────────────────────────────────────────┐
│ Fluent 2 Gallery › Layout      [+ New ▾] [⟳] [Compact|Std|Comf] [Ctrl+K ...] │ ← Breadcrumb + CommandBar + Density + Palette
├────────────┬──────────────────────────────────────────────────┬──────────────┤
│ [☰]        │ [● Overview ×] [Specs ×] [Tokens ×] [+]          │ Inspector  × │ ← Document Tabs + Slide-Over Drawer
│ ▌Tokens    ├──────────────────────────────────────────────────┤              │
│  Input     │ ┌──────────┐ ┌──────────┐ ┌──────────┐ ┌──────┐ │ Theme: Iris  │ ← PropertyGrid (copyable tokens)
│  Text      │ │ Contrast │ │ Frame    │ │ Controls │ │Score │ │ Accent:#635B │
│  Data      │ │ 7.4:1 AA │ │ 60 FPS   │ │ 42 ready │ │ (94%)│ │ Backdrop:Mic │
│  Layout    │ │ ↗ Pass   │ │ ↘ 4.1 ms │ │ ↗ +14    │ │Gauge │ │ Reviewer:    │
│  Overlays  │ └──────────┘ └──────────┘ └──────────┘ └──────┘ │ [AL] Ada L.  │ ← Persona + PresenceBadge
│  Graphics  │ [Light ×] [Rounded ✓] [Mica ✓] [Clear all]       │  ● Available │
│  ────────  │ ┌──────────────────────────────────────────────┐ │              │
│  [AL] Theme│ │ Category Cards (density-scaled Fluent UI)    │ │ ┌──────────┐ │
│            │ └──────────────────────────────────────────────┘ │ │ ✓ Applied  │ ← Passive ToastStack
│            │ Showing 1–6 of 42     [6 ▾]    [‹ 1 2 3 … 7 ›]  │ │   [Undo] × │   (PickMode::NotPickable layer)
├────────────┴──────────────────────────────────────────────────┴──────────────┤
│ ● Ready · Layout │ Theme: Iris ▾ │ Mode: Dark ▾ │ Density: Compact ▾ │ Mica  │ ← Interactive Fluent StatusBar
└──────────────────────────────────────────────────────────────────────────────┘
```

---

## 5. Phased Implementation Breakdown

Each phase maps to an isolated, mergeable worktree slice with clear ownership and zero open design questions:

| Phase | Worktree Slice | Exact Files Owned | Dependencies | Done Criteria & Verification |
|---|---|---|---|---|
| **Phase 1** | Discrete Viewport Breakpoints (`Engine.media_changes`) | `host/src/media_query.rs` *(new)*, `host/src/wire.rs`, `host/src/effects.rs`, `host/src/window/mod.rs`, `host/src/window/spec_run.rs` | None | Boot Section 6 populated from live `MediaSnapshot`; service kind `16` streams edge-triggered `tag 22` updates on `WM_SIZE` / `WM_DPICHANGED` / `WM_SETTINGCHANGE`; 0 Roc turns between thresholds; `ResizeWindow` spec step passing |
| **Phase 2** | App-Wide & Subtree Density Metric Tokens | `host/src/style.rs`, `host/src/scene/tokens.rs`, `host/src/scene/mod.rs`, `host/src/view/mod.rs`, `platform/Primitive.roc`, `platform/Ui.roc`, `platform/FluentControls.roc`, `platform/FluentOverlays.roc` | None (parallel with Phase 1) | 8-segment `appearance_word` + `density` subtree attr; all 20 `@size.*`/`@space.*`/`@text.*` tokens resolved in `SceneHost::resolve_attr_value`; existing controls scale live with 0 Roc turns; Rust + Roc unit tests green |
| **Phase 3** | Passive Toast Layer, Modernized `Ui.dialog`, Window Accelerators & New UIA Roles | `platform/Ui.roc`, `platform/FluentOverlays.roc`, `platform/Primitive.roc`, `host/src/scene/overlay.rs`, `host/src/scene/overlay_bridge.rs`, `host/src/scene/mod.rs`, `host/crates/host-scene/src/types.rs`, `host/crates/host-a11y/src/tree.rs` | Phase 2 | `Ui.window` mounts `PickMode::NotPickable` toast top layer; `Ui.dialog` delegates to upgraded `FluentOverlays.hosted_dialog` (`DialogSize`, sticky header/footer, scroll body, `dismiss_on_outside`, `initial_focus`, focus trap); `"window-key-down"` bubbling & `F6` landmark cycling; 4 new `A11yRole`s |
| **Phase 4** | `Ui.tabs` (`Document` Mode) & Interactive Fluent `StatusBar` | `platform/Ui.roc`, `platform/FluentControls.roc`, `host/src/view/mod.rs`, `host/src/window/spec_run.rs` | Phase 2, Phase 3 | Closable `Document` tabs with dirty dot, `+` button, overflow picker, middle-click & `Ctrl+F4`; single-surface interactive Fluent `StatusBar` with clickable panes, status dots, inline progress, and preserved `status_texts()` spec introspection |
| **Phase 5** | Pure-Roc `Dashboard` Module (`platform/Dashboard.roc`) | `platform/Dashboard.roc` *(new)*, `platform/Win.roc`, `platform/main.roc` | Phases 1–4 | Complete typed APIs for all App Shell (`navigation_view`, `breadcrumb_bar`, `command_bar`, `split_button`, `toggle_button`, `menu_bar`, `command_palette`), Surfaces (`drawer`, `toast_stack`/`ToastQueue`, `skeleton`, `empty_state`), and Executive Widgets (`kpi_card`, `stat_strip`, `metric_tile`, `gauge`, `segmented_control`, `chip`/`chip_group`, `pagination_bar`, `property_grid`, `avatar`/`persona`, `rich_tooltip`, `teaching_tip`) + comprehensive `expect` suite |
| **Phase 6** | Examples Suite Upgrades & Deterministic Visual Verification | `examples/fluent/`, `examples/starter/`, `examples/http/`, headless `spec_run` golden `.scm` tests | Phase 5 | Upgraded `examples/fluent` (`Dashboard.navigation_view`, live density switcher, `command_bar`, `Ctrl+K` `command_palette`, `drawer`, `toast_stack`, KPI/gauge/skeleton/empty-state, `Document` tabs, modernized `Ui.dialog`, interactive `StatusBar`), `examples/starter` (`command_bar`, `toast_stack`, `empty_state`, zero extra D11 grants), and `examples/http` (`skeleton`, `empty_state`) passing all golden screenshot specs (`Light`, `Dark`, `Compact` density, `Medium` rail, `Compact` minimal, `CommandPalette`+`Toast`+`Drawer`, `High Contrast`) + 6-theme WCAG AA contrast audit with zero new example directories |
