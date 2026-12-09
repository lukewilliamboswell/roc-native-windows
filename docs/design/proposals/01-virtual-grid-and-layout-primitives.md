# Proposal 01: Virtual Scroll Viewport, CSS Grid Track Templates, Sticky Positioning, In-Scene Drag-and-Drop, and Pure-Roc Enterprise DataGrid

- **Status:** Proposed (0.4.0 Feature Proposal Library)
- **Target Release:** `roc-native-windows` 0.4.0
- **Primary Goals:**
  1. Add four composable, general-purpose primitives to `host-scene` and `platform/Advanced.roc`: **virtualized `prim-scroll` viewports**, **full CSS Grid track templates**, **sticky positioning**, and **in-scene drag-and-drop**.
  2. Build a pure-Roc, custom-cell enterprise **`DataGrid`**, **`ListView`**, and **`TreeGrid`** layer directly on `Engine.table_view_counted` / `Engine.ordered_view_counted` and these primitives.
  3. Completely **retire `host/src/scene/collections.rs` (6,671 LOC)** and `Win.Features.grid` by upgrading `Ui.data_grid`, `Ui.list_view`, and `Ui.tree_view` directly onto the pure-Roc virtualized architecture (pre-1.0: no compatibility shims or duplicate `virtual_*` APIs).

---

## 1. Motivation & Background Research

### 1.1 Why Today's `collections.rs` Architecture Hits a Wall

During the 0.3.x transition away from Win32 common controls (`SysListView32` / `SysTreeView32`), `host/src/scene/collections.rs` (currently **6,671 LOC**, plus `collections_tests.rs`) was introduced as a transitional Rust-side projection layer inside `SceneHost`. It intercepts wire nodes tagged `spec-kind="list-view"`, `spec-kind="tree-view"`, and `spec-kind="data-grid"`, extracts their `ui-list-row` / `ui-grid-row` / `ui-tree-node` children from `WireTree`, and synthesizes bit-61 `host-scene` nodes (`SYNTH_COLLECTION_TAG = 1 << 61`, `collections.rs:38`).

Although this eliminated child HWNDs and Win32 common-control dependencies, four structural limitations block enterprise-scale data grids and rich desktop applications:

1. **Eager Row Materialization & 1,024-Row Cap Defeat `Engine.table_view_counted`**
   - `Ui.rows_by` (`platform/Ui.roc:1021-1028`) hardcodes `window: Engine.const(Engine.every_row)`, and `docs/ui.adoc:567` documents a **1,024-row, 64-column mounted cap** for `Ui.data_grid`.
   - Even though `collections.rs` virtualizes *scene* nodes via `ViewportWindow`, every row in the dataset must still be materialized as live Roc signal closures, `ui-grid-row` / `ui-grid-cell` wire elements, and scanned on every structural sync by `collect_wire_grid_rows` (`collections.rs:3900-4069`) or `collect_wire_list_items` (`collections.rs:751-824`).
   - Meanwhile, `roc-signals 0.9.0` already ships `Engine.table_view_counted`, `Engine.ordered_view_counted`, and `Engine.ordered_view_where_counted` (`platform/Engine.roc:306-420`), which maintain an incremental filtered/sorted index of 100,000+ rows in `O(changed)` time, materialize only a small `Window { start, count }` of mounted rows, and write the total row count to a parent attribute in `O(1)`. Today's `collections.rs` cannot consume that counted window protocol because `prim-scroll` has no virtual viewport mode.

2. **`f32` Scroll & Spacer Precision Collapse Past 524,288 Rows**
   - In `host/src/scene/collections.rs:434`, `ViewportWindow::compute` calculates:
     ```rust
     let total_height_dip = (total_rows as f32) * row_h;
     let top_spacer_dip = (first_visible as f32) * row_h;
     ```
   - Similarly, `SceneNode` in `host/crates/host-scene/src/scene.rs:104-108` stores `scroll_x: f32`, `scroll_y: f32`, `content_w: f32`, and `content_h: f32`, and `collections.rs` injects giant `SLOT_TOP_SPACER` and `SLOT_BOTTOM_SPACER` boxes directly into `taffy` (which uses `f32` layout coordinates).
   - IEEE-754 `f32` has a 24-bit significand (`2^24 = 16,777,216`). At the Fluent standard row height of `32.0` DIP:
     - At **524,288 rows** (`524,288 × 32 = 16,777,216`), `f32` ULP jumps from `1.0` DIP to `2.0` DIP — breaking pixel-exact scrolling and causing `top_spacer_dip + materialized + bottom_spacer_dip != total_height_dip`.
     - At **1,048,576 rows**, ULP is `4.0` DIP (visible jumping on every wheel notch).
     - At **10,000,000 rows**, ULP is `32.0` DIP — entire rows become unreachable by `scroll_y`, and `taffy` layout arithmetic loses fractional accuracy on all child rows beneath `SLOT_TOP_SPACER`.

3. **Cells Are Locked to `Signal(ctx, Str)`**
   - `Ui.list_cell` (`platform/Ui.roc:1435`) and `Ui.grid_cell` (`platform/Ui.roc:1510`) accept only `Signal(ctx, Str)` plus fixed `SemanticTone` / `CellPresentation` (`Plain | Pill | Heat1..Heat6`).
   - Because `collections.rs` discards child subtrees and only reads `wire_node_text(tree, cid)` (`collections.rs:4026`), applications cannot render sparklines (`Ui.canvas` / `prim-shape`), inline progress bars (`Ui.progress_bar`), selection checkboxes (`Ui.checkbox`), user avatars (`Ui.image`), star ratings, status badges with icons, or inline action buttons inside table cells.

4. **6,671 LOC of Duplicated Widget Machinery Breaks Incremental Fast-Sync**
   - `collections.rs` duplicates in Rust what `FluentDataGrid.roc` and `FluentCollections.roc` already model and verify in pure Roc: header bars, sort indicators, hover/selection chrome, inline editors, scrollbars, and UIA synthesis.
   - Worse, `host/src/scene/surface_bridge.rs:206,230` explicitly disqualifies any node inside `self.collections` from `apply_fast_sync_changes`, forcing a full `sync_wire_tree` walk on single-cell text updates.

### 1.2 Industry & Specification Benchmark

| Capability | AG Grid (Enterprise) | DevExpress / Syncfusion WinUI DataGrid | TanStack Virtual | CSS Grid L2 + Sticky L3 | **This Proposal (`roc-native-windows` 0.4.0)** |
|---|---|---|---|---|---|
| **Row Virtualization** | Fixed + dynamic row pool, overscan buffer, `ensureIndexVisible` | `VirtualizingStackPanel` / container recycling, `ScrollIntoView` | Headless `count`, `estimateSize`, `overscan`, `scrollToIndex`, `getVirtualItems` | N/A (DOM requires spacers or CSS transform) | **`prim-scroll` native `f64` virtual viewport**, `virtual-count` bound to `Engine.table_view_counted`, **0 Roc turns** during sub-row scroll, no Taffy giant spacer |
| **Scale Ceiling** | Browser DOM max height (~16–33M px, requires paging/scaling hacks) | ~500k rows before `float` ScrollViewer drift | Browser DOM max height clamp | `f32` layout engines clamp at ~16.7M px | **`f64` scroll math (`2^53` exact DIPs)**; Taffy only ever lays out `~40` mounted rows (~1,300 DIP) |
| **Column Alignment & Sizing** | JS absolute-X column engine, `flex`, `minWidth`, drag resize | XAML `GridLength` (`Auto`, `Star`, `Pixel`), `AllowResizing` | User-managed CSS Grid / flex | `grid-template-columns` (`px`, `%`, `fr`, `minmax()`, `repeat()`) + `span` | **Taffy 0.16.1 native CSS Grid track templates** (`layout-grid-tracks`), shared signal between header, rows, and footer |
| **Pinned Headers, Columns & Totals** | 3–9 separate synchronized scroll containers (left/center/right × top/body/bottom) | `FrozenColumnCount`, `TableSummaryRow` | Sticky headers via CSS | `position: sticky` clamped to scrollport & containing block | **Single unified `prim-scroll` + `layout-sticky`** (`top`, `bottom`, `left`, `right`, corners) with layered paint/hit-test parity — **zero horizontal drift** |
| **Custom Cells & Editors** | Arbitrary framework components (`cellRenderer`, `cellEditor`) | `GridTemplateColumn` (`DataTemplate` / `CellEditTemplate`) | Arbitrary user JSX | Arbitrary DOM children | **Any `Elem(ctx)`** (sparklines, progress bars, checkboxes, avatars, buttons) + typed inline editors (`Text`, `Numeric`, `Choice`, `Date`, `Toggle`, `Custom`) |
| **Reorder / Drag-and-Drop** | Header column drag, row drag handles, ghost preview | `AllowDraggingColumns`, `AllowDraggingRows` | External DnD library | HTML5 DnD (coarse, OS-coupled) | **Composable `drag-source` / `drop-zone` in `host-scene`** (threshold, ghost, edge auto-scroll, discrete `Before/After/Inside` events) paired with `Engine.OrderedTable` |
| **Formal Verification & Native Footprint** | None (JS/Chromium ~150+ MiB) | None (WinUI/XAML runtime) | None | W3C test suite | **Quint verified (`models/scene_collections.qnt`)**, pure Rust `host-scene` (zero `windows*` deps), single DirectComposition surface, `< 40` GDI handles |

---

## 2. Exact Architecture & Platform Fit

### 2.1 High-Level Data & Event Flow

```mermaid
flowchart TB
    subgraph Roc["Roc Application & Platform (Pure, Incremental)"]
        Store["Engine.Table / Engine.OrderedTable<br/>(100,000+ rows, O(changed) updates)"]
        View["Engine.table_view_counted / ordered_view_counted<br/>writes `virtual-count` attr in O(1)<br/>mounts only Window(start, count)"]
        Ctrl["Pure-Roc DataGrid / ListView / TreeGrid<br/>(FluentDataGrid.roc / FluentCollections.roc)<br/>shared `layout-grid-tracks` + selection + editor state"]
        Adv["platform/Advanced.roc -> platform/Primitive.roc<br/>static zero-waste builders + `@token` refs"]
    end

    subgraph Wire["Wire Stream (Protocol v25, Unchanged)"]
        Attrs["Attrs: `virtual-*`, `layout-grid-tracks`, `layout-sticky`,<br/>`drag-*`, `drop-*`, `a11y-*`"]
        Cmd["ServiceCommand kind=122 (`scene_scroll`)<br/>`scroll-to-index` / `scroll-to-offset`"]
        Evts["Discrete Events: `viewport-window`,<br/>`drag-start`, `drag-over`, `drop`, `drag-end`"]
    end

    subgraph Host["Pure Rust `host-scene` + `host-a11y` (Zero `windows*` deps)"]
        Scroll["`prim-scroll` Virtual Viewport<br/>`f64` scroll_x/scroll_y, hysteresis window,<br/>native Fluent scrollbar, edge auto-scroll"]
        Taffy["Taffy 0.16.1 Grid + Flexbox<br/>lays out ONLY ~37 mounted rows"]
        Sticky["Sticky Resolver + Layered Z-Order<br/>paint rank 0..3 == reverse hit-test order"]
        DnD["In-Scene DragState Machine<br/>threshold, ghost layer, drop indicator"]
        Render["`vello_cpu` Damage-Clipped Rasterizer<br/>+ `host-a11y` AccessKit Tree"]
    end

    Store --> View --> Ctrl --> Adv
    Adv --> Attrs --> Scroll
    Ctrl --> Cmd --> Scroll
    Scroll --> Taffy --> Sticky --> Render
    Scroll --> DnD --> Render
    Scroll -- "0 turns on sub-row scroll;<br/>1 turn on window shift" --> Evts
    DnD -- "discrete slot changes only" --> Evts
    Evts --> Ctrl
```

### 2.2 `prim-scroll` Virtual Viewport (`host-scene` + `Engine.table_view_counted`)

#### 2.2.1 `f64` Scroll State & Zero-Giant-Spacer Coordinate Math

`SceneNode` (`host/crates/host-scene/src/scene.rs:104-108`) upgrades scroll geometry from `f32` to `f64`:

```rust
pub struct SceneNode {
    // ...
    /// Current scroll offset in logical DIPs (exact f64 for >10^13 rows).
    pub scroll_x: f64,
    pub scroll_y: f64,
    /// Measured or virtualized content dimensions in logical DIPs.
    pub content_w: f64,
    pub content_h: f64,
    /// Virtual viewport configuration and live window tracking (`prim-scroll`).
    pub virtual_scroll: Option<Box<VirtualScrollState>>,
    /// Descendants with `layout-sticky != None` cached per layout for O(sticky) scroll updates.
    pub sticky_descendants: Vec<NodeId>,
    // ...
}
```

When a `prim-scroll` node has `virtual-row-height > 0.0` (and `virtual-count` is set, e.g., directly by `Engine.table_view_counted(table, props, "virtual-count", template)`), it enters **Virtual Viewport Mode**:

1. **Direct child classification inside `prim-scroll`:**
   - **Top chrome (`H_top`):** Direct children with `layout-sticky` on the top edge (`Top | TopLeft | TopRight`), e.g. the DataGrid header bar.
   - **Bottom chrome (`H_bot`):** Direct children with `layout-sticky` on the bottom edge (`Bottom | BottomLeft | BottomRight`), e.g. a pinned summary totals row.
   - **Virtual body rows:** All remaining direct children (the exact elements materialized by `Engine.table_view_counted` for `[mounted_start .. mounted_start + mounted_count)`).
   - *Why direct children?* `Engine.table_view_counted` (`platform/Engine.roc:325`) requires the counted view to sit directly inside the element receiving the count attribute (`virtual-count`). Keeping `[sticky_header, table_view_counted(..., "virtual-count", row_template), sticky_footer]` as direct children of `prim-scroll` satisfies that engine contract with zero wrapper nodes and zero Roc count signals.

2. **Taffy sees ONLY the mounted slice (~37 rows, ~1,200 DIP):**
   - Taffy lays out `sticky_header` at `local_y = 0 .. H_top`, virtual row `i` (`0 <= i < mounted_count`) at `local_y = H_top + i * row_h`, and `sticky_footer` at the end.
   - **No top spacer or bottom spacer is ever inserted into Taffy.** Taffy coordinates stay small (`< 4,000` DIP) even for a **100,000,000-row** table, guaranteeing full `f32` Taffy layout precision.

3. **Exact `f64` viewport bounds and sub-row residual transform:**
   Let `N = virtual_count` (`u64`), `row_h = virtual_row_height` (`f64`, clamped to `>= 1.0`), `view_h = scroll_abs.height()`, `body_view_h = (view_h - H_top - H_bot).max(0.0)`, and `mounted_start = virtual_window_start` (`u64`):

   ```text
   virtual_body_h   = (N as f64) * row_h
   virtual_content_h = H_top + virtual_body_h + H_bot
   max_scroll_y     = (virtual_body_h - body_view_h).max(0.0)
   scroll_y         = clamp(scroll_y, 0.0, max_scroll_y)
   ```

   For each virtual body row `i` (representing logical row `R = mounted_start + i`):
   - Taffy placed it at `local_y = H_top + (i as f64) * row_h`.
   - `apply_taffy_layout` (and fast-path `scroll_to`) applies the residual vertical offset computed in `f64`:
     ```text
     body_dy = (mounted_start as f64) * row_h - scroll_y
     screen_y(i) = scroll_abs.y0 + local_y + body_dy
                 = scroll_abs.y0 + H_top + (R as f64) * row_h - scroll_y
     ```
   - Notice the cancellation: at `R = 5_000_000`, `row_h = 32.0`, `scroll_y = 160_000_005.5`, `mounted_start = 4_999_994`, row `i = 6` (`R = 5_000_000`) has:
     - `local_y = H_top + 192.0`
     - `body_dy = 159_999_808.0 - 160_000_005.5 = -197.5` (exact `f64` difference!)
     - `screen_y = scroll_abs.y0 + H_top - 5.5` (exact sub-DIP precision, zero jitter!).
   - Horizontal scrolling (`scroll_x: f64`) uses the exact same `content_w` measured across header, virtual rows, and footer (`max_right`), so header columns, body cells, and summary totals are locked together horizontally with zero drift.

#### 2.2.2 Hysteresis Windowing & **Zero Roc Turns** on Sub-Row Scroll

Let `overscan = virtual_overscan` (default `6`, clamped `0..=64`) and `trigger_margin = overscan / 2` (default `3`):

```rust
let first_in_view: u64 = if count == 0 {
    0
} else {
    ((scroll_y / row_h).floor() as u64).min(count - 1)
};
let visible_rows: u64 = if count == 0 || body_view_h <= 0.0 {
    0
} else {
    (((scroll_y + body_view_h) / row_h).ceil() as u64)
        .saturating_sub(first_in_view)
        .max(1)
        .min(count - first_in_view)
};
let desired_start = first_in_view.saturating_sub(overscan);
let desired_end = (first_in_view + visible_rows + overscan).min(count);
let desired_count = desired_end - desired_start;
```

`prim-scroll` tracks `(emitted_start, emitted_count, emitted_total)` and emits `SceneEvent::ViewportWindow` **if and only if** at least one condition holds:

1. **Initial hydration / non-empty transition:** `emitted_total == 0 && count > 0`, or `count == 0 && emitted_count > 0`.
2. **Dataset shrank below mounted end:** `emitted_start + emitted_count > count`.
3. **Viewport resized significantly:** `visible_rows > emitted_count` or `(desired_count as i64 - emitted_count as i64).abs() > overscan as i64`.
4. **Scroll crossed hysteresis margin:**
   - Upward: `emitted_start > 0 && first_in_view < emitted_start + trigger_margin`
   - Downward: `emitted_start + emitted_count < count && (first_in_view + visible_rows + trigger_margin) > (emitted_start + emitted_count)`

**Consequence:** During sub-row wheel ticks, precision-touchpad inertia, or scrollbar drags within the 3-row (`96` DIP) hysteresis cushion, **zero `viewport-window` events are emitted -> 0 Roc turns, 0 wire bytes, 0 `Engine.table_view` diffs, 0 Taffy re-layouts**. `Scene::scroll_to` updates `body_dy`, resolves sticky descendants in `< 5 µs`, marks the scrollport rect damaged, and `vello_cpu` rasterizes directly at 60–120 fps.

When the hysteresis cushion is crossed:
1. `host-scene` emits one `viewport-window` event with `(desired_start, desired_count, count, scroll_y, body_view_h)`.
2. Roc handles it in one `Engine.handle` turn, setting `window_cell.set({ start: desired_start, count: desired_count })`.
3. `Engine.table_view_counted` removes only the ~3 rows leaving the overscan band and creates only the ~3 rows entering it; all remaining ~31 rows keep their DOM/scene nodes, local state, and open inline editors untouched.
4. `prim-scroll`'s `virtual-window-start` attribute updates to `desired_start`; `host-scene` recomputes `body_dy = desired_start * row_h - scroll_y`, producing a bit-identical visual frame with zero jump.

#### 2.2.3 Built-In Fluent 2 Scrollbars on `prim-scroll`

Today `collections.rs` synthesizes `SLOT_VSCROLL_THUMB`, `SLOT_HSCROLL_THUMB`, and `SLOT_HSCROLL_TRACK` nodes manually (`collections.rs:68-70`). Moving Fluent 2 scrollbars into `prim-scroll` itself benefits every scrollable surface (`Ui.scroll_view`, `DataGrid`, `ListView`, `TreeGrid`, `ListBox`):

- **Modes (`scrollbar-mode`):** `overlay` (default — 6 DIP resting thumb expanding to 10 DIP on hover inside a 12 DIP edge hit-zone, fading after 800 ms idle or always visible when `reduced_motion` / High Contrast), `gutter` (reserves 12 DIP track gutter on right/bottom so thumbs never obscure trailing numbers or bottom totals), or `hidden`.
- **Thumb math in `f64`:**
  - `track_len = (axis_view_len - corner_reserved).max(0.0)`
  - `thumb_len = ((axis_view_len / axis_content_len) * track_len).clamp(24.0.min(track_len), track_len)`
  - `thumb_pos = (scroll_offset / max_scroll) * (track_len - thumb_len)`
- **Interaction:** Direct pointer press on thumb captures pointer in `host-scene` and maps delta `d_px` via `scroll = start_scroll + (d_px / (track_len - thumb_len)) * max_scroll` in `f64` (exact scrubbing across 1,000,000+ rows). Clicking track outside thumb pages by `±body_view_h`. Painted in `render.rs` as the final pass of `NodeKind::Scroll` (above sticky headers/footers and clipped to scrollport radius), using `@scroll.thumb`, `@scroll.thumb.hover`, `@scroll.thumb.pressed`, and `@scroll.track`.

#### 2.2.4 Programmatic `scroll-to-index` Command (`ServiceCommand` Kind `122`)

Because wire protocol v25 (`roc-signals 0.9.0`) fixes opcode `18` (`RefAction`), programmatic scrolling uses `ServiceCommand` (opcode `33`) with newly allocated kind **`122`** (`scene_scroll`, from the unassigned `122–123` core range in `docs/allocations.adoc:169` right beside `120` `bind_raster` and `121` `bind_buffer`):

- Target `prim-scroll` declares `scroll-target="<unique-name>"` (indexed in `SceneHost.scroll_targets: HashMap<String, NodeId>`).
- `Engine.command(Advanced.scroll_to_index({ target, index, align, behavior }))` (and `scroll_to_offset` / `scroll_by_delta`) is queued on `Window` during batch decoding (`host/src/window/mod.rs:709`) and executed inside `flush_with_focus` **immediately after `sync_wire_tree` and layout**, so jumping to a row inserted in the same turn always sees the updated `virtual-count`!
- **Target offset computation (`f64`):**
  - `row_top = (index.min(count - 1) as f64) * row_h`, `row_bot = row_top + row_h`
  - `Start`: `target_y = row_top`
  - `Center`: `target_y = row_top - (body_view_h - row_h) * 0.5`
  - `End`: `target_y = row_bot - body_view_h`
  - `Nearest`: if `row_top < scroll_y` -> `row_top`; else if `row_bot > scroll_y + body_view_h` -> `row_bot - body_view_h`; else keep `scroll_y`.
  - Clamp `target_y` to `[0.0, max_scroll_y]`. If `Instant` (or `reduced_motion`), jump immediately; if `Smooth`, animate `scroll_y` over `180 ms` cubic-ease-out in `Scene::step_transitions`. Emit `viewport-window` if hysteresis triggers.

---

### 2.3 CSS Grid Track Templates & Sticky Positioning (`host-scene`)

#### 2.3.1 Full CSS Grid Track Templates (`taffy 0.16.1`)

`host/Cargo.toml:22` already compiles `taffy = "=0.16.1"` with `features = ["std", "taffy_tree", "flexbox", "grid"]`. Currently `host-scene/src/attrs.rs:162-182` only maps `Fixed(n)` and `AutoFill(min_w)`.

We extend `LayoutProps` (`host/crates/host-scene/src/attrs.rs`) with:

```rust
pub struct LayoutProps {
    // existing fields ...
    /// Explicit CSS Grid column track list (`layout-grid-tracks`).
    /// Takes precedence over `grid_columns` when non-empty.
    pub grid_tracks: Vec<taffy::style::GridTemplateComponent<String>>,
    /// Explicit CSS Grid row track list (`layout-grid-row-tracks`).
    pub grid_row_tracks: Vec<taffy::style::GridTemplateComponent<String>>,
    /// Child grid placement (`layout-grid-col-start`, `layout-grid-col-span`).
    pub grid_col_start: Option<i16>,
    pub grid_col_span: Option<u16>,
    /// Child grid placement (`layout-grid-row-start`, `layout-grid-row-span`).
    pub grid_row_start: Option<i16>,
    pub grid_row_span: Option<u16>,
    /// Sticky positioning axes (`layout-sticky`).
    pub sticky: StickyEdges,
}
```

**Track Grammar (`layout-grid-tracks` / `layout-grid-row-tracks`):**
Space-separated tokens (max 128 tracks; malformed tokens fall back cleanly to ignored/default without panicking):

| Token Syntax | Taffy Mapping | Use Case |
|---|---|---|
| `<f32>` or `<f32>px` | `minmax(length(v), length(v))` | Fixed column (`36px` checkbox, `120px` date) |
| `<f32>%` | `minmax(percent(p/100), percent(p/100))` | Proportional split |
| `<f32>fr` | `minmax(auto(), fr(v))` | Weighted fill column (`1fr`, `2fr`) |
| `auto` | `minmax(auto(), auto())` | Content-sized column |
| `min-content` / `max-content` | `min_content()` / `max_content()` | Intrinsic fit |
| `minmax(<min>,<max>)` | `minmax(min_fn, max_fn)` | Resizable/bounded column (`minmax(80px,1fr)`) |
| `repeat(<N>,<track>)` | `repeat(RepetitionCount::Count(n), vec![track])` | Uniform grid |
| `repeat(auto-fill,<track>)` / `repeat(auto-fit,<track>)` | `repeat(AutoFill / AutoFit, vec![track])` | Responsive card/dashboard grid |

**Child Placement:**
- `layout-grid-col-span="N"` (`1..=128`): sets `style.grid_column.end = GridPlacement::Span(n)`. Allows full-row group headers (`span = col_count`), empty-state banners, and multi-column KPI dashboard tiles.
- `layout-grid-row-span="N"` (`1..=128`): sets `style.grid_row.end = GridPlacement::Span(n)`.
- `layout-grid-col-start="I"` / `layout-grid-row-start="I"` (`I >= 1`): sets 1-based CSS Grid line start (`taffy::style_helpers::line(i)`).

**Container Behavior:**
When `!self.grid_tracks.is_empty()` or `!self.grid_row_tracks.is_empty()`:
- `style.display = Display::Grid`
- `style.grid_template_columns = self.grid_tracks.clone()`
- `style.grid_template_rows = self.grid_row_tracks.clone()`
- `align_items` defaults to `AlignItems::STRETCH` unless explicitly overridden.
- `layout-grid-tracks` supersedes `layout-grid-columns`; update `Ui.grid` to emit `layout-grid-tracks` (`repeat(N, 1fr)` / `repeat(auto-fill, minmax(min_w, 1fr))`) and remove `layout-grid-columns` cleanly in the same phase.

#### 2.3.2 Sticky Positioning (`layout-sticky`) — Layout, Scroll, Paint & Hit-Test

`taffy 0.16.1` does not implement CSS `position: sticky`, so `host-scene` resolves sticky offsets as a **post-layout scrollport clamping pass** matching CSS Positioned Layout Level 3 §3.6:

```rust
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub struct StickyEdges {
    pub top: bool,
    pub bottom: bool,
    pub left: bool,
    pub right: bool,
}

impl StickyEdges {
    pub const fn is_sticky(self) -> bool {
        self.top || self.bottom || self.left || self.right
    }
    /// Stacking tier for paint order and reverse hit-test order.
    pub const fn paint_rank(self) -> u8 {
        let v = self.top || self.bottom;
        let h = self.left || self.right;
        match (v, h) {
            (false, false) => 0, // normal flow
            (false, true)  => 1, // pinned column cell (left/right)
            (true, false)  => 2, // pinned header/footer row (top/bottom)
            (true, true)   => 3, // pinned corner cell (top-left/top-right/bottom-left/bottom-right)
        }
    }
}
```

**Exact Resolution Algorithm (pure `f64`, zero Win32):**

1. **Normal-flow Taffy placement:** Every sticky node is passed to Taffy with `Position::Relative` (and zero Taffy inset) so it occupies its exact normal-flow geometry; siblings never collapse behind it.
2. **Base (un-stuck) rect retention:** Each node stores `base_abs_rect: Rect` (its scrolled position before sticky clamping) and `sticky_offset: (f64, f64)`, with `abs_rect = base_abs_rect + Vec2::new(sticky_dx, sticky_dy)`.
3. **Scrollport clamping:** For each sticky node under its nearest ancestor `scroll` (`V = scroll.content_rect()`) and parent containing block (`CB = parent.content_rect()`, except when `parent == scroll` in virtual mode where `CB.y0 = V.y0 - scroll_y`, `CB.y1 = CB.y0 + virtual_content_h`, `CB.x0 = V.x0 - scroll_x`, `CB.x1 = CB.x0 + content_w`):
   - Resolve explicit DIP offsets from `layout-inset` (`top`, `right`, `bottom`, `left`; `Auto` = `0.0`):
   - **Vertical:**
     - If `sticky.top`:
       `target_y0 = base.y0.max(V.y0 + inset_top).min((CB.y1 - base.height()).max(base.y0))`
       `sticky_dy = target_y0 - base.y0`
     - Else if `sticky.bottom`:
       `target_y1 = base.y1.min(V.y1 - inset_bottom).max((CB.y0 + base.height()).min(base.y1))`
       `sticky_dy = target_y1 - base.y1`
   - **Horizontal:**
     - If `sticky.left`:
       `target_x0 = base.x0.max(V.x0 + inset_left).min((CB.x1 - base.width()).max(base.x0))`
       `sticky_dx = target_x0 - base.x0`
     - Else if `sticky.right`:
       `target_x1 = base.x1.min(V.x1 - inset_right).max((CB.x0 + base.width()).min(base.x1))`
       `sticky_dx = target_x1 - base.x1`
   - Shift `node.abs_rect` AND its entire descendant subtree by `(sticky_dx, sticky_dy)` (relative to parent's own sticky offset — a sticky-left cell inside a sticky-top header inherits `header.sticky_dy` from the header and adds its own `cell.sticky_dx`!).
   - Record `node.is_stuck_top / bottom / left / right` (`sticky_dx.abs() > 0.5 || sticky_dy.abs() > 0.5`). When stuck, `render.rs` optionally draws a 4 DIP soft edge shadow (`@grid.sticky.shadow`) on the trailing edge of pinned columns or bottom edge of pinned headers!

4. **Paint-Order and Hit-Test-Order Parity (Zero Drift):**
   ```mermaid
   flowchart LR
       P0["Paint Pass 0<br/>Normal Children<br/>(front-last)"] --> P1["Paint Pass 1<br/>Sticky Left/Right<br/>(pinned cells)"] --> P2["Paint Pass 2<br/>Sticky Top/Bottom<br/>(header/footer)"] --> P3["Paint Pass 3<br/>Sticky Corners<br/>(top-left, etc.)"] --> P4["Paint Pass 4<br/>Scrollbars +<br/>Drag Indicator & Ghost"]
   ```
   - `paint_subtree` (`host/crates/host-scene/src/render.rs:474`) iterates child indices grouped by `paint_rank()` ascending (`0 -> 1 -> 2 -> 3`, preserving DOM order within each rank). If no child in a container is sticky (`!node.has_sticky_children` cached flag), it takes the zero-allocation direct slice loop!
   - `hit_test_node` (`host/crates/host-scene/src/scene.rs:3038`) iterates child indices in the **exact reverse**: `3 -> 2 -> 1 -> 0`, reverse DOM order within each rank.
   - **Guarantee:** A scrolled data cell sliding underneath a sticky header or pinned left column can *never* steal a click, hover, or wheel hit from the header/pinned cell painted over it.

---

### 2.4 Composable In-Scene Drag-and-Drop (`host-scene`)

In-scene drag-and-drop is a first-class state machine inside pure `host-scene` (no Win32 OLE/COM, no `DoDragDrop` nested message loops, 100% deterministic under `spec-runner` `(drag ...)` steps). It coexists cleanly with `Ui.file_drop_target` (which handles external Windows Explorer OLE file drops).

#### 2.4.1 State Machine

```mermaid
stateDiagram-v2
    [*] --> Idle
    Idle --> Pending : PointerDown(Primary) on node/ancestor with `drag-source`
    Pending --> Idle : PointerUp / PointerCancel (emits normal Click)
    Pending --> Dragging : PointerMove with hypot(dx, dy) >= drag-threshold<br/>[capture pointer, emit `drag-start`, mount ghost]
    Dragging --> Dragging : PointerMove<br/>[re-hit-test drop-zone, emit `drag-over` iff slot changed,<br/>update edge auto-scroll velocity]
    Dragging --> Idle : PointerUp over valid drop-zone<br/>[emit `drop`, emit `drag-end(accepted=true)`, release capture]
    Dragging --> Idle : PointerUp outside valid zone / Escape / PointerCancel / SourceRemoved<br/>[emit `drag-end(accepted=false)`, release capture]
```

#### 2.4.2 Hit-Testing, Drop Zones, Ghost Overlay & Auto-Scroll

- **Channel & Cycle Safety:** A candidate `drop-zone` node matches iff:
  1. It is live, enabled (`!a11y.disabled`), and inside all clipping ancestors.
  2. Its `drop-accepts` channel set contains `drag.channel` (or `"*"`).
  3. It is NOT `drag.source_node` and NOT a descendant of `drag.source_node` (preventing a tree node from dropping into its own subtree!).
- **Slot Geometry (`Before | After | Inside`):**
  - Compute normalized pointer coordinate `t ∈ [0.0, 1.0]` along the drop-zone's `drop-axis` (`X` -> `(pt.x - rect.x0) / rect.width()`, `Y` -> `(pt.y - rect.y0) / rect.height()`; `Auto` picks `X` if parent is `LayoutDir::Row` or single-row `Grid`, else `Y`).
  - Allowed modes from `drop-modes` (default `before,after`):
    - `{Before, After, Inside}`: `t < 0.25 => Before`, `t <= 0.75 => Inside`, `else => After`.
    - `{Before, After}`: `t < 0.5 => Before`, `else => After`.
    - `{Inside}`: always `Inside`.
    - `{Before}` / `{After}`: fixed to the single allowed mode.
- **Discrete Event Discipline:** `SceneEvent::DragOver` is pushed **only when `(target_node, target_key, placement)` differs from `last_over`**. Hovering or jiggling the pointer inside a slot generates **0 Roc turns**.
- **Visual Feedback (Zero Roc Turns):**
  - **Drop Indicator:** Painted in `render.rs` above the target scrollport:
    - `Before` / `After`: 2 DIP `@dnd.indicator` (`@accent.default`) insertion bar with 4 DIP circular end-caps along the target's leading/trailing edge.
    - `Inside`: 2 DIP rounded `@dnd.indicator` outline + subtle `@dnd.target.fill` tint over the target box.
  - **Floating Ghost:** Rendered as the final overlay pass in `render.rs` (outside all clip rects, clamped to window bounds) at `pointer_pos - grab_offset` (constrained to `drag-axis` if `HorizontalOnly` or `VerticalOnly`):
    - `clone` (default): re-encodes `source_node`'s subtree at `opacity = 0.85` with Fluent `Elevated` shadow and 1 DIP `@dnd.ghost.border`.
    - `pill`: compact rounded Fluent badge (`drag-label` or `source_node.a11y.name`).
    - `none`: no host ghost (app draws custom feedback).
- **Edge Auto-Scroll:** While `Dragging`, if the pointer is within `36.0` DIP of any scrollable edge of a `prim-scroll` ancestor under the pointer, `Scene::step_transitions(now_ms)` integrates `scroll += dir * 600.0 * ((36.0 - dist) / 36.0)^2 * dt_sec` in `f64`, continuously re-evaluating the drop target under the cursor and emitting `viewport-window` only on hysteresis shifts.

#### 2.4.3 Pairing with `Engine.OrderedTable` (`OrderedWrite.Move`)

Reordering rows in an `Engine.OrderedTable` takes a single pure decision — moving one row writes **one** row, never re-ranking the table:

```roc
on_row_drop : Engine.Cell(st, Engine.OrderedTable(Str, Task)) -> Engine.HandlerOf(ctx, Advanced.DropEvent)
	where [ctx.store : () -> Engine.Reach(ctx, st)]
on_row_drop = |tasks|
	Engine.handle(|drop| {
		place = match drop.placement {
			Before => Engine.Place.Before(drop.target_key)
			After => Engine.Place.After(drop.target_key)
			Inside => Engine.Place.After(drop.target_key)
		}
		[tasks.update(|tbl| tbl.move(drop.source_key, place))]
	})
```

The exact same primitive drives:
- **DataGrid column reordering:** `drag_channel: "dg-col"`, `drag_axis: HorizontalOnly`, `drop_modes: [Before, After]` -> updates `GridController` column order.
- **Kanban / multi-list card transfer:** `drag_channel: "kanban-card"`, `drag_axis: BothAxes`, `drop_modes: [Before, After, Inside]` -> moves card key between columns or reorders within a column.
- **TreeGrid reparenting:** `drag_channel: "tree-row"`, `drop_modes: [Before, After, Inside]` -> `Before`/`After` reorders sibling, `Inside` reparents under `ChildOf(drop.target_key)`.

---

### 2.5 Pure-Roc Enterprise `DataGrid`, `ListView`, and `TreeGrid` Architecture

#### 2.5.1 Layered Module Architecture

| Module | Exposure | Responsibility |
|---|---|---|
| `platform/Primitive.roc` | Platform-private | Wire codecs for `prim-box`, `prim-scroll` (virtual + scrollbars), `layout-grid-tracks`, `layout-sticky`, `drag-*`/`drop-*`, `a11y-*`, and `ServiceCommand(122)` |
| `platform/Advanced.roc` | Public (`Win.Advanced` / `pf.Advanced`) | Ergonomic, type-safe low-level builders (`virtual_scroll`, `grid_container`, `grid_item`, `sticky_box`, `draggable`, `drop_zone`, `scroll_to_index`, `VirtualViewport` opaque state) for custom virtual lists, kanban boards, timelines, and dashboards |
| `platform/FluentDataGrid.roc` | Platform-private (re-exported via `Ui`) | Pure-Roc Fluent 2 enterprise `DataGrid`: `GridController`, custom `Elem(ctx)` cells, typed inline editors, resize/reorder/pin, multi-column sort, header filter popovers, grouping + sticky summary totals, checkbox multi-select, TSV/CSV export |
| `platform/FluentCollections.roc` | Platform-private (re-exported via `Ui`) | Pure-Roc Fluent 2 virtualized `ListView` and `TreeGrid` / `TreeView` built on `Advanced.virtual_scroll` + `layout-grid-tracks` + `layout-sticky` |
| `platform/Ui.roc` | Public (`Win.Ui` / `pf.Ui`) | Public high-level API: upgraded pure-Roc virtualized `Ui.data_grid`, `Ui.list_view`, `Ui.tree_view`, and `Ui.tree_grid` (single canonical API per control — no parallel `virtual_*` duplicates) |

#### 2.5.2 Anatomy of the Pure-Roc Enterprise DataGrid

```text
prim-box [a11y-role="grid", a11y-row-count=N, a11y-col-count=C, border=@grid.line, radius=4]
  └─ prim-scroll [scroll-axis="both", scroll-target=id, virtual-count=N (written by table_view_counted!),
                  virtual-row-height=row_h, virtual-window-start=win.start, virtual-overscan=6,
                  scrollbar-mode="gutter", on viewport-window -> update win]
       ├─ prim-box [layout-sticky="top", layout-grid-tracks=tracks_sig, fill=@grid.header.bg]  <-- Sticky Header Row
       │    ├─ prim-box [layout-sticky="top-left", inset-left=0]                               <-- Optional Checkbox Select-All
       │    ├─ prim-box [layout-sticky="top-left" | none, drag-source=col.key, drop-zone=col.key] <-- Sortable/Draggable Header
       │    │    ├─ prim-text (heading) + sort chevron + multi-sort rank badge ("1")
       │    │    ├─ optional Filter button -> Engine.popover_element (Header Filter Popover)
       │    │    └─ 8 DIP Resize Gripper (capture_pointer=CaptureOnPress, cursor=EwResize)
       │    └─ ...
       ├─ Engine.table_view_counted(table, { query, plan, window }, "virtual-count", |key, row| ...)
       │    └─ prim-box [a11y-role="row", a11y-row-index=logical_idx, layout-grid-tracks=tracks_sig,
       │                 hover-fill=@grid.row.hover, optional drag-source/drop-zone]
       │         ├─ prim-box [a11y-role="cell", layout-sticky="left" | "right" | none]        <-- Pinned or Scrolling Cell
       │         │    └─ TextCell | CustomCell(Elem(ctx)) | Active Inline Editor (when editing this coord)
       │         └─ ...
       └─ prim-box [layout-sticky="bottom", layout-grid-tracks=tracks_sig, fill=@grid.header.bg] <-- Optional Pinned Summary Row
            └─ prim-box [layout-sticky="bottom-left" | "bottom-right" | none] ...
```

#### 2.5.3 How Every Enterprise Feature Maps Cleanly

1. **Custom `Elem(ctx)` Cell Renderers:**
   - Each `ColumnDef(ctx, k, v)` chooses either `TextCell(Signal(ViewRow(ctx, k), Str))` (single flat `Primitive.static_text` with `wrap: Ellipsis` — zero extra wrapper boxes) or `CustomCell(Signal(ViewRow(ctx, k), k), Engine.State(ViewRow(ctx, k), v) -> Elem(ViewRow(ctx, k)))`.
   - Because rows are ordinary `prim-box` containers inside `host-scene`, `CustomCell` can return `Ui.canvas` (sparklines), `Ui.progress_bar`, `Ui.checkbox`, `Ui.image`, `Ui.badge`, `Ui.hstack` with icon + subtitle, or `Ui.button` — all rendered at native speed with zero host-side special cases!

2. **Typed Inline Editors (`CellEditor`):**
   - Controlled by the formally-verified `FluentDataGrid.EditorState` (`Closed | Open({ coord, draft, original })` from `models/data_grid.qnt`).
   - Only the **single currently editing cell** mounts its editor branch via `Engine.when(is_editing_this_cell, ...)` (0 mounted editor nodes at rest, 1 while editing!).
   - Supported editors: `ReadOnly`, `TextEditor`, `NumericEditor` (validates finite `I64`/`F64` range + locale decimal separator), `ChoiceEditor` (opens `Ui.combo_box` dropdown), `DateEditor` (`Ui.date_field`), `ToggleEditor` (single-click boolean toggle), and `CustomEditor`.
   - `Enter` commits, `Escape` cancels and restores committed value, `Tab`/`Shift+Tab` commits and advances to next/previous editable cell (issuing `scroll-to-index` if advancing past viewport edge). Validation failures keep the editor open with `@field.error.border` (`system.critical`) and UIA `a11y-invalid="true"` + `a11y-description`.

3. **Column Resize, Reorder & Left/Right Pinning:**
   - **Resize:** Each resizable header mounts an 8 DIP trailing gripper `prim-box` (`pos: Absolute`, `inset.right: -4px`, `cursor: EwResize`, `capture_pointer: CaptureOnPress`). Pointer press records `{ col_key, start_x_dip, start_width }`; move updates `col_widths` in `GridController` clamped to `[min_width, max_width]`, recomputing the single `tracks_sig` string. `Escape` restores `start_width`. Double-click resets to `Auto` / fit-content. Keyboard `Alt+Left/Right` adjusts by `8` DIP (`32` DIP with `Shift`) per `docs/design/fluent/data-grid.md` §3.
   - **Reorder:** Header `prim-box` carries `drag-source: col.key`, `drag-channel: "<grid-id>:col"`, `drag-axis: HorizontalOnly`, `drop-zone: col.key`, `drop-modes: [Before, After]`. Drop calls `controller.move_column(src, target, placement)`. Keyboard `Ctrl+Shift+Left/Right` moves one position.
   - **Pinning:** Each column carries `pin : [Unpinned, PinLeft, PinRight]`. Columns are ordered `[PinLeft..., Unpinned..., PinRight...]`. `GridController.sticky_inset(col_key)` sums widths of preceding left-pinned (or succeeding right-pinned) columns in `O(pinned)` to emit exact `layout-inset` DIP values alongside `layout-sticky="left"` / `"right"` (and `"top-left"` / `"top-right"` in header, `"bottom-left"` / `"bottom-right"` in summary footer).

4. **Multi-Column Sort:**
   - `SortSpec : List(SortTerm)` where `SortTerm := { column : Str, direction : SortDirection }`.
   - Plain header click sets `[ { column, direction: toggled } ]`; `Shift+Click` appends or toggles `column` within the active list (removing it on third click: `Ascending -> Descending -> Unsorted`).
   - Header displays Segoe Fluent Icons chevron (`U+E70E` / `U+E70D`) plus a `Caption` rank numeral (`1`, `2`, `3`) when `sort.len() > 1`.

5. **Header Filter Popovers:**
   - Optional `filter : [NoFilter, FilterPopover(Elem(ctx))]` on each column renders a subtle 20×20 DIP filter glyph button (`U+E71C`, highlighted `@accent.default` when active) inside the header cell, anchored to `Engine.popover_element({ dismiss: Auto, ... })`.
   - Updating filter state mutates the `query` signal passed to `Engine.table_view_counted`, triggering an incremental re-query and automatically updating `virtual-count` and clamping `scroll_y`.

6. **Row Grouping & Pinned Summary Totals:**
   - **Grouping:** `GroupSpec` projects grouped rows into a flat `List(GroupItem(k))` (or `Engine.OrderedTable` keyed by `GroupHeader(group_key) | DataRow(row_key)`). A `GroupHeader` row sets `layout-grid-col-span: <col_count>`, renders the Fluent expander chevron + group label + count badge (opacity `0.77` per `data-grid.md` §1), and toggles expansion via `Left`/`Right`/`Enter`/`Space` or click.
   - **Pinned Summary Totals:** Optional `summary : [NoSummary, SummaryRow(List(SummaryCell(ctx)))]` renders as the final direct child of `prim-scroll` with `layout-sticky="bottom"` and the same `tracks_sig`, with pinned cells using `layout-sticky="bottom-left"` / `"bottom-right"`.

7. **Checkbox Multi-Select (`O(1)` Per-Row Updates):**
   - When `selection_mode: MultiRow`, `DataGrid` prepends a `36px` `PinLeft` checkbox column.
   - Selection membership is backed by `Engine.Cell(st, Engine.Table(k, {}))` read inside each row via `Engine.keyed_table(selected_cell, |held| held.is_ok())` (`platform/Engine.roc:688`). Checking or unchecking row `k` re-evaluates **ONLY row `k`** (and the header `Ui.aggregate_checkbox` count) — zero work for the other 99,999 rows!
   - Supports `Shift+Click` contiguous range select (against the active view order) and `Ctrl+A` select-all / clear-all.

8. **TSV / CSV Export & Rectangular Paste:**
   - Retains `FluentDataGrid.format_tsv_selection` and `plan_rectangular_paste` (`platform/FluentDataGrid.roc:439-541`) with atomic validation.
   - Adds RFC 4180 `FluentDataGrid.format_csv` (proper quoting of `,`, `"`, `\r`, `\n` and optional UTF-8 BOM for Excel compatibility) plus a worker-friendly chunked encoder so exporting 100,000+ rows through `Win.Files` Save As runs completely off the UI thread.

#### 2.5.4 Progressive Retirement of `host/src/scene/collections.rs`

Once `Ui.list_view`, `Ui.tree_view`, and `Ui.data_grid` delegate to the pure-Roc implementations:
- **Deleted:** `host/src/scene/collections.rs` (**6,671 LOC**), `host/src/scene/collections_tests.rs`, `CollectionWidget`, `CollectionTarget`, `CollectionKind`, `SYNTH_COLLECTION_TAG`, `SceneHost.collections`, `SceneTokens::{list_view_palette, tree_view_palette, data_grid_palette}`, and the collection bypass checks in `host/src/scene/surface_bridge.rs:206,230,277,666,736`.
- **Unlocked:** `surface_bridge.rs::apply_fast_sync_changes` now runs on single-cell text/attribute updates inside every `DataGrid`, `ListView`, and `TreeGrid` — reducing single-cell edit sync from a full tree walk to `O(1)` (`<= 3` nodes touched).
- **Removed cleanly (pre-1.0):** Delete `Win.Features.grid` and `roc_windows_register_grid` (`Feature::Grid = 4`) from `platform/Features.roc`, `platform/FeatureHost.roc`, `platform/main.roc`, and `host/src/grants.rs` once `collections.rs` is retired (update all examples and `docs/allocations.adoc` in the same commit — no no-op stub left behind).

---

## 3. Complete Public Roc API & Wire Contract

All Roc types below follow the `roc-native-windows` Roc Style Guide:
- **Closed tag unions** over `Bool` flags or `[Some, None]`.
- **Nominal `:=` props records** with `??` defaults so callers name only what differs.
- **Opaque `::` controller/state types** with receiver methods.
- **Structured `Try(ok, ErrorTag)`** error unions everywhere (never `Try(_, Str)`).

### 3.1 Public `Advanced` Module (`platform/Advanced.roc`, exposed as `pf.Advanced` and `Win.Advanced`)

```roc
## Low-level composable scene primitives for virtualized viewports, explicit
## CSS Grid layouts, sticky positioning, and in-scene drag-and-drop.
Advanced := [].{

	# --- 1. Virtual Scroll Viewport ---

	## Scrollable axes of a `virtual_scroll` viewport.
	ScrollAxis : [VerticalOnly, HorizontalOnly, BothAxes]

	## Visual policy for native Fluent 2 scrollbars on `prim-scroll`.
	ScrollbarMode : [Overlay, Gutter, Hidden]

	## Vertical alignment when jumping to a row index via `scroll_to_index`.
	ScrollAlign : [Nearest, Start, Center, End]

	## Motion policy for programmatic scroll commands.
	ScrollBehavior : [Instant, Smooth]

	## Discrete window update emitted by `prim-scroll` only when the visible
	## band crosses the overscan hysteresis threshold (0 turns during sub-row scroll).
	ViewportWindowEvent := {
		start : U64,
		count : U64,
		total : U64,
		scroll_y : F64,
		view_height : F64,
	}.{
		is_eq : _
	}

	## Field within a `viewport-window` payload that failed to decode.
	ViewportWindowField : [Start, Count, Total, ScrollY, ViewHeight]

	## Structured decode error for `viewport-window` wire payloads.
	ViewportWindowError : [
		WrongFieldCount(U64),
		InvalidUnsigned(ViewportWindowField, Str),
		InvalidFloat(ViewportWindowField, Primitive.FloatError),
	]

	## Initial configuration for `VirtualViewport.init`.
	VirtualViewportInit := { initial_count : U64 ?? 32 }

	## Opaque virtual viewport state storing the active `Engine.Window` slice
	## and last observed viewport metrics.
	VirtualViewport :: {
		start : U64,
		count : U64,
		total : U64,
		scroll_y : F64,
		view_height : F64,
	}.{
		## Initial viewport before first host measurement (`initial_count` rows
		## mounted at offset 0 so first paint is never blank).
		init : VirtualViewportInit -> VirtualViewport

		## Active window to pass directly to `Engine.table_view_counted` or
		## `Engine.ordered_view_counted`.
		window : VirtualViewport -> Engine.Window

		## Mounted window start index to pass as `virtual_window_start`.
		window_start : VirtualViewport -> U64

		## Total row count last reported by the viewport.
		total_rows : VirtualViewport -> U64

		## Apply a decoded `ViewportWindowEvent`.
		apply_event : VirtualViewport, ViewportWindowEvent -> VirtualViewport

		## Structural equality for signal pruning.
		is_eq : VirtualViewport, VirtualViewport -> Bool
	}

	## Props for `Advanced.virtual_scroll`.
	VirtualScrollProps(ctx) := {
		## Unique target name for `scroll_to_index` / `scroll_to_offset` commands.
		target : Str ?? "",
		axis : ScrollAxis ?? BothAxes,
		scrollbar : ScrollbarMode ?? Gutter,
		## Fixed row height in logical DIPs (`>= 1.0`).
		row_height : Signal(ctx, F32),
		## Current mounted window start (matches the `Engine.Window.start` passed
		## to `Engine.table_view_counted`).
		window_start : Signal(ctx, U64),
		## Rows materialized above and below the visible band (default 6;
		## hysteresis trigger margin = `overscan // 2`).
		overscan : U32 ?? 6,
		## Optional explicit count override when NOT using `table_view_counted`
		## as a direct child. Default `FromCountedChild` lets `table_view_counted`
		## write `virtual-count` directly onto this element.
		total_count : [FromCountedChild, ExplicitCount(Signal(ctx, U64))] ?? FromCountedChild,
		height : Ui.ControlHeight ?? Fill,
		a11y : Signal(ctx, Primitive.A11y) ?? Engine.const({}),
		on_window : HandlerOf(ctx, Try(ViewportWindowEvent, ViewportWindowError)),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	## Emit a virtualized `prim-scroll` viewport. Place any sticky top header,
	## a direct `Engine.table_view_counted(..., "virtual-count", ...)` child,
	## and any sticky bottom summary row inside `children`.
	virtual_scroll : VirtualScrollProps(ctx), List(Elem(ctx)) -> Elem(ctx)

	## Programmatic scroll command (ServiceCommand kind 122) targeting a
	## `virtual_scroll` by its `target` name.
	ScrollToIndexProps := {
		target : Str,
		index : U64,
		align : ScrollAlign ?? Nearest,
		behavior : ScrollBehavior ?? Instant,
	}

	scroll_to_index : ScrollToIndexProps -> Engine.Command

	## Programmatic `f64` pixel scroll command (ServiceCommand kind 122).
	ScrollToOffsetProps := {
		target : Str,
		x : [KeepOffset, Offset(F64)] ?? KeepOffset,
		y : [KeepOffset, Offset(F64)] ?? KeepOffset,
		behavior : ScrollBehavior ?? Instant,
	}

	scroll_to_offset : ScrollToOffsetProps -> Engine.Command

	# --- 2. CSS Grid Track Templates & Sticky Positioning ---

	## One track sizing function in a CSS Grid template.
	GridTrack : [
		Px(F32),
		Pct(F32),
		Fr(F32),
		Auto,
		MinContent,
		MaxContent,
		MinMax(GridTrackMin, GridTrackMax),
		RepeatFixed(U16, GridTrackSimple),
		RepeatAutoFill(GridTrackSimple),
		RepeatAutoFit(GridTrackSimple),
	]

	GridTrackMin : [MinPx(F32), MinPct(F32), MinAuto, MinContent, MaxContent]
	GridTrackMax : [MaxPx(F32), MaxPct(F32), MaxFr(F32), MaxAuto, MinContent, MaxContent]
	GridTrackSimple : [SimplePx(F32), SimplePct(F32), SimpleFr(F32), SimpleAuto, SimpleMinMax(GridTrackMin, GridTrackMax)]

	## Encode a list of typed `GridTrack`s into the `layout-grid-tracks` wire grammar.
	encode_grid_tracks : List(GridTrack) -> Str

	## Sticky pinning edges within the nearest enclosing `prim-scroll`.
	StickyEdge : [
		NotSticky,
		StickyTop,
		StickyBottom,
		StickyLeft,
		StickyRight,
		StickyTopLeft,
		StickyTopRight,
		StickyBottomLeft,
		StickyBottomRight,
	]

	## Layout & placement properties for a CSS Grid container (`prim-box`).
	GridContainerProps(ctx) := {
		columns : Signal(ctx, List(GridTrack)),
		rows : Signal(ctx, List(GridTrack)) ?? Engine.const([]),
		column_gap : F32 ?? 0.0,
		row_gap : F32 ?? 0.0,
		sticky : StickyEdge ?? NotSticky,
		sticky_inset : Signal(ctx, Primitive.Insets) ?? Engine.const({}),
		fill_token : Str ?? "",
		border_token : Str ?? "",
		a11y : Signal(ctx, Primitive.A11y) ?? Engine.const({}),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	grid_container : GridContainerProps(ctx), List(Elem(ctx)) -> Elem(ctx)

	## Placement and sticky pinning for a child inside a `grid_container`.
	GridItemProps(ctx) := {
		col_start : [AutoPlace, Line(U16)] ?? AutoPlace,
		col_span : U16 ?? 1,
		row_start : [AutoPlace, Line(U16)] ?? AutoPlace,
		row_span : U16 ?? 1,
		sticky : Signal(ctx, StickyEdge) ?? Engine.const(NotSticky),
		sticky_inset : Signal(ctx, Primitive.Insets) ?? Engine.const({}),
		fill_token : Str ?? "",
		a11y : Signal(ctx, Primitive.A11y) ?? Engine.const({}),
		extra_attrs : List(Attr(ctx)) ?? [],
	}

	grid_item : GridItemProps(ctx), List(Elem(ctx)) -> Elem(ctx)

	# --- 3. In-Scene Drag-and-Drop ---

	## Movement constraint for the floating drag ghost.
	DragAxis : [BothAxes, HorizontalOnly, VerticalOnly]

	## Visual representation drawn by `host-scene` while dragging.
	DragGhost : [CloneNode, CompactPill(Str), NoGhost]

	## Discrete drop slot relative to the hovered `drop_zone`.
	DropPlacement : [Before, After, Inside]

	## Allowed drop placements on a `drop_zone`.
	DropModes : [BeforeAfter, InsideOnly, BeforeAfterInside]

	## Axis used to split a `drop_zone` into `Before` / `Inside` / `After`.
	DropAxis : [AutoAxis, VerticalSplit, HorizontalSplit]

	## Payload emitted on `drag-start`.
	DragStartEvent := { source_key : Str, channel : Str }.{ is_eq : _ }

	## Payload emitted on `drag-over` (discrete — only when target or placement changes).
	DragOverEvent := {
		source_key : Str,
		target_key : Str,
		channel : Str,
		placement : DropPlacement,
	}.{ is_eq : _ }

	## Payload emitted on `drop`.
	DropEvent := {
		source_key : Str,
		target_key : Str,
		channel : Str,
		placement : DropPlacement,
	}.{ is_eq : _ }

	## Payload emitted on `drag-end`.
	DragEndEvent := {
		source_key : Str,
		channel : Str,
		outcome : [Accepted, Cancelled],
	}.{ is_eq : _ }

	## Structured decode error for drag-and-drop wire payloads.
	DragDropError : [
		WrongFieldCount(U64),
		EmptyField([SourceKey, TargetKey, Channel]),
		UnknownPlacement(Str),
		UnknownOutcome(Str),
	]

	## Drag source capability attached to any `prim-box` via `extra_attrs` or `draggable`.
	DragSourceProps(ctx) := {
		key : Signal(ctx, Str),
		channel : Str,
		threshold_dip : F32 ?? 4.0,
		axis : DragAxis ?? BothAxes,
		ghost : DragGhost ?? CloneNode,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		on_drag_start : [Ignore, Handle(HandlerOf(ctx, Try(DragStartEvent, DragDropError)))] ?? Ignore,
		on_drag_end : [Ignore, Handle(HandlerOf(ctx, Try(DragEndEvent, DragDropError)))] ?? Ignore,
	}

	## Drop zone capability attached to any `prim-box` via `extra_attrs` or `drop_zone`.
	DropZoneProps(ctx) := {
		key : Signal(ctx, Str),
		accepts : List(Str),
		modes : DropModes ?? BeforeAfter,
		axis : DropAxis ?? AutoAxis,
		enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
		on_drag_over : [Ignore, Handle(HandlerOf(ctx, Try(DragOverEvent, DragDropError)))] ?? Ignore,
		on_drop : HandlerOf(ctx, Try(DropEvent, DragDropError)),
	}

	## Produce `Attr(ctx)` entries to make any primitive box a drag source.
	drag_source_attrs : DragSourceProps(ctx) -> List(Attr(ctx))

	## Produce `Attr(ctx)` entries to make any primitive box a drop zone.
	drop_zone_attrs : DropZoneProps(ctx) -> List(Attr(ctx))
}
```

### 3.2 Public Enterprise `DataGrid`, `ListView`, and `TreeGrid` Roc API (`platform/Ui.roc`)

```roc
## Pinning edge for a DataGrid column.
ColumnPin : [Unpinned, PinLeft, PinRight]

## Sort direction of one column term.
SortDirection : [Ascending, Descending]

## One term of a multi-column sort specification (priority = list index).
SortTerm := { column : Str, direction : SortDirection }.{ is_eq : _ }

## Multi-column sort specification (empty list = unsorted).
MultiSort : List(SortTerm)

## Selection model for `Ui.virtual_data_grid`.
GridSelectionMode : [NoSelection, SingleRow, MultiRow, CellRange]

## Gridline visibility policy (`docs/design/fluent/data-grid.md` §1).
GridLines : [AllLines, HorizontalOnly, VerticalOnly, NoLines]

## Props returned by a `TextCell` renderer (nominal record with `??` defaults).
TextCellProps(ctx, k) := {
	text : Signal(Engine.ViewRow(ctx, k), Str),
	tone : Signal(Engine.ViewRow(ctx, k), SemanticTone) ?? Engine.const(Primary),
	presentation : Signal(Engine.ViewRow(ctx, k), CellPresentation) ?? Engine.const(Plain),
}

## How a column renders each row's cell.
CellRenderer(ctx, k, v) : [
	## Fast path: single flat `prim-text` with ellipsis truncation.
	TextCell((Signal(Engine.ViewRow(ctx, k), k), Engine.State(Engine.ViewRow(ctx, k), v) -> TextCellProps(ctx, k))),
	## Arbitrary pure-Roc `Elem(ctx)` (sparklines, progress bars, checkboxes,
	## avatars, action buttons, multi-line cards).
	CustomCell((Signal(Engine.ViewRow(ctx, k), k), Engine.State(Engine.ViewRow(ctx, k), v) -> Elem(Engine.ViewRow(ctx, k)))),
]

## Nominal editor configuration records (supporting `??` field defaults).
TextEditorProps(ctx, k) := {
	initial : Signal(Engine.ViewRow(ctx, k), Str),
	on_commit : HandlerOf(Engine.ViewRow(ctx, k), CellEdit),
	feedback : Signal(Engine.ViewRow(ctx, k), Feedback) ?? Engine.const(Clear),
}

NumericEditorProps(ctx, k) := {
	initial : Signal(Engine.ViewRow(ctx, k), F64),
	min : [Unbounded, Min(F64)] ?? Unbounded,
	max : [Unbounded, Max(F64)] ?? Unbounded,
	decimals : U8 ?? 2,
	on_commit : HandlerOf(Engine.ViewRow(ctx, k), F64),
	feedback : Signal(Engine.ViewRow(ctx, k), Feedback) ?? Engine.const(Clear),
}

ChoiceEditorProps(ctx, k) := {
	selected : Signal(Engine.ViewRow(ctx, k), Selection),
	choices : List(Choice),
	on_commit : HandlerOf(Engine.ViewRow(ctx, k), Selection),
}

DateEditorProps(ctx, k) := {
	value : Signal(Engine.ViewRow(ctx, k), [NoDate, Date(CivilDate)]),
	on_commit : HandlerOf(Engine.ViewRow(ctx, k), [NoDate, Date(CivilDate)]),
}

ToggleEditorProps(ctx, k) := {
	checked : Signal(Engine.ViewRow(ctx, k), Bool),
	on_toggle : HandlerOf(Engine.ViewRow(ctx, k), Bool),
}

## Typed inline editor attached to an editable column.
ColumnEditor(ctx, k, v) : [
	ReadOnly,
	TextEditor(TextEditorProps(ctx, k)),
	NumericEditor(NumericEditorProps(ctx, k)),
	ChoiceEditor(ChoiceEditorProps(ctx, k)),
	DateEditor(DateEditorProps(ctx, k)),
	ToggleEditor(ToggleEditorProps(ctx, k)),
	CustomEditor(
		(Signal(Engine.ViewRow(ctx, k), k), Engine.State(Engine.ViewRow(ctx, k), v), HandlerOf(Engine.ViewRow(ctx, k), [CommitEditor, CancelEditor]) -> Elem(Engine.ViewRow(ctx, k)))
	),
]

## One enterprise column definition.
GridColumnDef(ctx, k, v) := {
	key : Str,
	heading : Str,
	width : ColumnWidth ?? Auto,
	min_width : U32 ?? 40,
	max_width : [Unbounded, MaxDip(U32)] ?? Unbounded,
	align : [Start, Center, End] ?? Start,
	numerals : [Proportional, Tabular] ?? Proportional,
	pin : ColumnPin ?? Unpinned,
	sortable : [NotSortable, Sortable] ?? NotSortable,
	resizable : [FixedWidth, Resizable] ?? Resizable,
	reorderable : [FixedOrder, Reorderable] ?? Reorderable,
	filter : [NoFilter, FilterPopover({ active : Signal(ctx, Bool), content : Elem(ctx) })] ?? NoFilter,
	summary : [NoSummary, SummaryText(Signal(ctx, Str)), SummaryElem(Elem(ctx))] ?? NoSummary,
	render : CellRenderer(ctx, k, v),
	editor : ColumnEditor(ctx, k, v) ?? ReadOnly,
}

## Initial configuration for `GridController.init`.
GridControllerInit := {
	columns : List(Str),
	density : RowDensity ?? Standard,
	initial_window : U64 ?? 32,
}

## Opaque pure-Roc controller holding viewport window, column order, column
## widths, pinning, multi-sort, active cell/range, and inline editor state.
## Store in a single `Engine.cell` (respecting the 64-cell store budget).
GridController :: {
	viewport : Advanced.VirtualViewport,
	column_order : List(Str),
	column_widths : Dict(Str, U32),
	column_pins : Dict(Str, ColumnPin),
	sort : MultiSort,
	grid_state : FluentDataGrid.GridState,
	density : RowDensity,
}.{
	init : GridControllerInit -> GridController
	window : GridController -> Engine.Window
	sort_spec : GridController -> MultiSort
	grid_tracks : GridController, List({ key : Str, width : ColumnWidth, min_width : U32 }), [NoSelectCol, WithSelectCol] -> List(Advanced.GridTrack)
	toggle_sort : GridController, Str, [ReplaceSort, AppendSort] -> GridController
	resize_column : GridController, Str, U32 -> GridController
	move_column : GridController, Str, Str, Advanced.DropPlacement -> GridController
	set_pin : GridController, Str, ColumnPin -> GridController
	apply_viewport : GridController, Advanced.ViewportWindowEvent -> GridController
	is_eq : GridController, GridController -> Bool
}

## Nominal source configuration records for `GridSource`.
TableSourceProps(st, ctx, q, k, v, s) := {
	table : Engine.Cell(st, Engine.Table(k, v)),
	query : Signal(ctx, q),
	plan : (q -> Engine.QueryPlan(k, v, s)),
	key_to_str : (k -> Str),
}

OrderedSourceProps(st, ctx, q, k, v) := {
	table : Engine.Cell(st, Engine.OrderedTable(k, v)),
	filter : [AllRows, Where({ query : Signal(ctx, q), keep : (q -> (k, v -> Bool)) })] ?? AllRows,
	key_to_str : (k -> Str),
	on_row_reorder : [NoReorder, ReorderRows(HandlerOf(ctx, Advanced.DropEvent))] ?? NoReorder,
}

## Data source for `Ui.virtual_data_grid`.
GridSource(st, ctx, q, k, v, s) : [
	TableSource(TableSourceProps(st, ctx, q, k, v, s)),
	OrderedSource(OrderedSourceProps(st, ctx, q, k, v)),
]

CellRangeSelectionProps(ctx) := {
	on_paste : [Ignore, Handle(HandlerOf(ctx, Try(GridPaste, GridPasteError)))] ?? Ignore,
}

## Props for the pure-Roc virtualized enterprise DataGrid.
VirtualDataGridProps(st, ctx, q, k, v, s) := {
	id : Str,
	label : Signal(ctx, Str),
	controller : Engine.Cell(st, GridController),
	source : GridSource(st, ctx, q, k, v, s),
	columns : List(GridColumnDef(ctx, k, v)),
	selection : [
		NoSelection,
		SingleRow({ selected : Signal(ctx, Selection), on_select : HandlerOf(ctx, Selection) }),
		MultiRow({ selected : Engine.Cell(st, Engine.Table(k, {})), on_toggle : HandlerOf(ctx, k), on_toggle_all : HandlerOf(ctx, Bool) }),
		CellRange(CellRangeSelectionProps(ctx)),
	] ?? NoSelection,
	enabled : Signal(ctx, Bool) ?? Engine.const(Bool.True),
	height : ControlHeight ?? Fill,
	grid_lines : GridLines ?? AllLines,
	banded_rows : [PlainRows, BandedRows] ?? PlainRows,
	label_visibility : LabelVisibility ?? Visible,
	empty_state : [DefaultEmpty, CustomEmpty(Elem(ctx))] ?? DefaultEmpty,
	on_row_activate : [Ignore, Handle(HandlerOf(ctx, k))] ?? Ignore,
}

## Virtualized, custom-cell Fluent 2 Enterprise DataGrid backed directly by
## `Engine.table_view_counted` or `Engine.ordered_view_counted`.
virtual_data_grid : VirtualDataGridProps(st, ctx, q, k, v, s) -> Elem(ctx)
	where [ctx.store : () -> Engine.Reach(ctx, st), k.is_eq : k, k -> Bool, k.to_hash : k, Hasher -> Hasher, q.is_eq : q, q -> Bool]

## RFC 4180 CSV export error tag union.
CsvExportError : [NoColumns, ExceedsRowBudget(U64)]

## Props for `Ui.format_csv`.
CsvExportProps := {
	headings : List(Str),
	rows : List(List(Str)),
	include_bom : [NoBom, Utf8Bom] ?? Utf8Bom,
}

## Pure RFC 4180 CSV serializer (callable on UI thread for selections or inside
## a `Worker.task` for 100k+ row exports).
format_csv : CsvExportProps -> Try(Str, CsvExportError)
```

*(Note: `Ui.virtual_list_view` and `Ui.tree_grid` share the exact same `VirtualViewport`, `GridSource`, `GridColumnDef`, `CellRenderer`, and `DropEvent` building blocks; `TreeGrid` adds `depth`, `has_children`, `expanded`, and `on_toggle` on the leading column with 16 DIP indent + 24 DIP expander chevron per `docs/design/fluent/data-grid.md` §1 and `tree-view.md` §1.)*

---

### 3.3 Exact Wire Contract

#### 3.3.1 New & Extended Wire Attributes

| Element | Attribute | Format / Domain | Default | Notes |
|---|---|---|---|---|
| `prim-scroll` | `virtual-count` | Decimal `u64` (`"0"`..`"9007199254740991"`) | Unset (non-virtual) | Written directly by `Engine.table_view_counted` / `ordered_view_counted` |
| `prim-scroll` | `virtual-row-height` | Finite `f64 >= 1.0` DIP (e.g. `"32"`) | Unset (non-virtual) | Enables Virtual Viewport Mode when `>= 1.0` |
| `prim-scroll` | `virtual-window-start` | Decimal `u64` | `"0"` | Matches `Engine.Window.start` of mounted children |
| `prim-scroll` | `virtual-overscan` | Decimal `u32` (`0..=64`) | `"6"` | Hysteresis trigger margin = `overscan / 2` |
| `prim-scroll` | `scroll-target` | Unique non-empty UTF-8 name (`<= 128` bytes) | `""` | Indexed in `SceneHost.scroll_targets` for ServiceCommand `122` |
| `prim-scroll` | `scrollbar-mode` | `"overlay"` \| `"gutter"` \| `"hidden"` | `"overlay"` | Controls built-in Fluent 2 scrollbar paint & gutter reservation |
| `prim-box` | `layout-grid-tracks` | Space-separated CSS Grid tracks (`px`, `%`, `fr`, `auto`, `min-content`, `max-content`, `minmax(a,b)`, `repeat(...)`) | `""` | Overrides `layout-grid-columns` when non-empty; max 128 tracks |
| `prim-box` | `layout-grid-row-tracks` | Same grammar as `layout-grid-tracks` | `""` | Explicit row track template |
| `prim-box` | `layout-grid-col-span` | Decimal `u16` (`1..=128`) | `"1"` | `taffy::GridPlacement::Span(n)` |
| `prim-box` | `layout-grid-row-span` | Decimal `u16` (`1..=128`) | `"1"` | `taffy::GridPlacement::Span(n)` |
| `prim-box` | `layout-grid-col-start` | Decimal `i16` (`1..=128`) | Auto | 1-based CSS Grid column line start |
| `prim-box` | `layout-grid-row-start` | Decimal `i16` (`1..=128`) | Auto | 1-based CSS Grid row line start |
| `prim-box` | `layout-sticky` | `"none"` \| `"top"` \| `"bottom"` \| `"left"` \| `"right"` \| `"top-left"` \| `"top-right"` \| `"bottom-left"` \| `"bottom-right"` | `"none"` | Uses `layout-inset` for sticky edge offsets |
| `prim-box` | `drag-source` | Non-empty item key (`<= 512` bytes) | `""` (not draggable) | Enables in-scene drag initiation on primary press |
| `prim-box` | `drag-channel` | Non-empty channel token (`<= 64` bytes) | `"default"` | Must match `drop-accepts` |
| `prim-box` | `drag-threshold` | Finite `f32 >= 0.0` DIP | `"4"` | Distance before drag starts (preserves clicks) |
| `prim-box` | `drag-axis` | `"both"` \| `"x"` \| `"y"` | `"both"` | Constrains floating ghost axis |
| `prim-box` | `drag-ghost` | `"clone"` \| `"pill:<label>"` \| `"none"` | `"clone"` | Host-rendered ghost style |
| `prim-box` | `drop-zone` | Non-empty target key (`<= 512` bytes) | `""` (not drop zone) | Enables in-scene drop targeting |
| `prim-box` | `drop-accepts` | Comma-separated channels or `"*"` | `""` | Empty accepts nothing |
| `prim-box` | `drop-modes` | Comma-separated subset of `before,after,inside` | `"before,after"` | Allowed discrete drop slots |
| `prim-box` | `drop-axis` | `"auto"` \| `"x"` \| `"y"` | `"auto"` | Split orientation for `before`/`after` |
| Any `prim-*` | `a11y-col-span` / `a11y-row-span` | Decimal `usize >= 1` | Unset (`1`) | Maps to AccessKit `set_column_span` / `set_row_span` |
| Any `prim-*` | `a11y-pos-in-set` / `a11y-set-size` | Decimal `usize >= 1` | Unset | Maps to AccessKit `set_position_in_set` / `set_size_of_set` |
| Any `prim-*` | `a11y-multiselectable` | `"true"` \| `"false"` | `"false"` | Maps to AccessKit `set_multiselectable` |
| Any `prim-*` | `a11y-role` | Adds `"treegrid"`, `"row-header"`, `"row-group"` | Existing set | Extends `A11yRole` enum |

#### 3.3.2 Wire Events & Payloads

| Wire Event | Emitter | Payload Format (NUL `\u(0000)` delimited where keys may contain punctuation) | Delivery Frequency |
|---|---|---|---|
| `viewport-window` | `prim-scroll` | `"<start>,<count>,<total>,<scroll_y>,<view_h>"` (comma-separated: 3 `u64` + 2 `f64`) | **Discrete** — only on hydration, resize, shrink, or hysteresis margin crossing (**0 turns** on sub-row scroll) |
| `drag-start` | `prim-box` (`drag-source`) | `"<source_key>\0<channel>"` | Once when pointer movement crosses `drag-threshold` |
| `drag-over` | `prim-box` (`drop-zone`) | `"<source_key>\0<target_key>\0<channel>\0<before\|after\|inside>"` | **Discrete** — only when `(target_node, target_key, placement)` changes |
| `drop` | `prim-box` (`drop-zone`) | `"<source_key>\0<target_key>\0<channel>\0<before\|after\|inside>"` | Once on valid primary `pointer-up` over accepting `drop-zone` |
| `drag-end` | `prim-box` (`drag-source`) | `"<source_key>\0<channel>\0<accepted\|cancelled>"` | Always paired 1:1 with `drag-start` |

#### 3.3.3 `ServiceCommand` Kind `122` (`scene_scroll`) Binary Framing

Added to `docs/allocations.adoc` under **Service kinds** (`Core: 122 = scene_scroll`) and dispatched in `host/src/window/mod.rs` (opcode `33`, `kind == 122`), zero handles:

| Offset | Type | Field | Encoding |
|---|---|---|---|
| `0` | `u8` | `mode` | `0 = ToIndex`, `1 = ToOffset`, `2 = ByDelta` |
| `1..` | `u32 len + utf8` | `target` | Matches `prim-scroll`'s `scroll-target` attribute |
| Next | Mode payload | | **Mode 0 (`ToIndex`):** `u64 index`, `u8 align` (`0=Nearest, 1=Start, 2=Center, 3=End`), `u8 behavior` (`0=Instant, 1=Smooth`)<br/>**Mode 1 (`ToOffset`):** `u8 mask` (`bit0=set_x, bit1=set_y`), `f64 x_dip`, `f64 y_dip`, `u8 behavior`<br/>**Mode 2 (`ByDelta`):** `f64 dx_dip`, `f64 dy_dip`, `u8 behavior` |

Stale or unknown `target` names are ignored cleanly and counted as stale ref commands (matching `Engine.scroll_into_view` semantics, never crashing).

#### 3.3.4 `SceneTokens` (`@token`) Additions (`host/src/scene/tokens.rs` & `platform/FluentTokens.roc`)

All new tokens resolve directly in `SceneTokens::resolve_rgba` (`host/src/scene/tokens.rs:1285`) so Light, Dark, custom accent, and High Contrast theme switches repaint the DataGrid with **0 Roc turns**:

| `@token` Name | Light Theme | Dark Theme | High Contrast (`ContrastPalette`) |
|---|---|---|---|
| `@grid.bg` | `card.default` | `card.default` | `hc.window` |
| `@grid.border` | `stroke.divider` | `stroke.divider` | `hc.gray_text` |
| `@grid.header.bg` | `#FFFFFF00` (transparent over card) | `#2D2D2DFF` | `hc.window` |
| `@grid.header.text` | `text.secondary` | `text.secondary` | `hc.window_text` |
| `@grid.header.hover` | `subtle.secondary` | `subtle.secondary` | `hc.highlight` |
| `@grid.header.pressed` | `subtle.tertiary` | `subtle.tertiary` | `hc.highlight` |
| `@grid.line` | `stroke.divider` | `stroke.divider` | `hc.gray_text` |
| `@grid.row.bg` | `subtle.transparent` | `subtle.transparent` | `hc.window` |
| `@grid.row.alt` | `subtle.tertiary` | `subtle.tertiary` | `hc.window` |
| `@grid.row.hover` | `subtle.secondary` | `subtle.secondary` | `hc.highlight` |
| `@grid.row.selected` | `subtle.secondary` | `subtle.secondary` | `hc.highlight` |
| `@grid.cell.selected` | `accent.default` (12% alpha) | `accent.default` (18% alpha) | `hc.highlight` |
| `@grid.cell.focus` | `stroke.focus.outer` | `stroke.focus.outer` | `hc.highlight` |
| `@grid.sticky.shadow` | `#00000018` | `#00000040` | `hc.gray_text` (1 DIP solid hairline) |
| `@dnd.indicator` | `accent.default` | `accent.default` | `hc.highlight` |
| `@dnd.target.fill` | `accent.default` (10% alpha) | `accent.default` (16% alpha) | `hc.highlight` |
| `@dnd.ghost.border` | `stroke.surface.flyout` | `stroke.surface.flyout` | `hc.highlight` |
| `@scroll.thumb` | `#00000072` (`control.strong.default`) | `#FFFFFF8B` (`control.strong.default`) | `hc.button_text` |
| `@scroll.thumb.hover` | `#00000099` | `#FFFFFFB3` | `hc.highlight` |
| `@scroll.thumb.pressed` | `#000000BD` | `#FFFFFFD9` | `hc.highlight` |
| `@scroll.track` | `#0000000A` | `#FFFFFF0D` | `hc.window` |

---

## 4. Accessibility (UIA / AccessKit), Formal Verification (Quint), Performance Budgets & Testing Plan

### 4.1 Accessibility (`host-a11y` & UIA)

1. **Roles & Structural Properties (`host/crates/host-a11y/src/tree.rs`):**
   - Map `A11yRole::Table -> Role::Table`, `Grid -> Role::Grid`, `TreeGrid -> Role::TreeGrid`, `Row -> Role::Row`, `Cell -> Role::Cell`, `ColumnHeader -> Role::ColumnHeader`, `RowHeader -> Role::RowHeader`, `RowGroup -> Role::RowGroup`.
   - Emit `a11y-row-count` (total virtual rows, e.g., `100,000`), `a11y-col-count`, logical 0-based `a11y-row-index` (`mounted_start + local_index`), `a11y-col-index`, `a11y-row-span`, `a11y-col-span`, `a11y-pos-in-set`, `a11y-set-size`, `a11y-level` (for `TreeGrid`), `a11y-sort` (`Ascending | Descending`), and `a11y-multiselectable`.
   - Sticky bounds parity: `A11yTree::build_subtree` reads `node.abs_rect` (which already includes `sticky_offset`), so UIA `BoundingRectangle` matches the exact on-screen pinned header/column rectangle for Windows Narrator and Magnifier.

2. **Virtualized Keyboard Focus & Single Tab Stop (`docs/design/fluent/data-grid.md` §3):**
   - The grid root (`prim-scroll` or outer `prim-box`) is **one Tab stop**.
   - Internal keyboard navigation (`Up/Down/Left/Right`, `Home/End`, `Ctrl+Home/End`, `PageUp/PageDown`, `Tab/Shift+Tab` inside edit mode, `F2`/`Enter`/`Escape`) is handled by the pure-Roc state machine (`FluentDataGrid.handle_key`).
   - When the active cell or focused row scrolls out of the mounted window, keyboard focus stays anchored on the grid container (`a11y-active-descendant` cleared until re-mounted), and the next navigation key issues `Advanced.scroll_to_index` to bring the target row back into the mounted window and re-bind focus.
   - **Keyboard Drag-and-Drop Parity:** Every reorderable column supports `Ctrl+Shift+Left/Right` and every reorderable row supports `Alt+Shift+Up/Down`, updating a hidden polite live region (`a11y-live="polite"`) with the new position (e.g., `"Moved column Amount to column 2 of 8"`).

3. **Spec-Runner Locators & Commands (`docs/spec-runner.adoc`):**
   - **100% preserved existing steps:** `(list-view "Label")`, `(data-grid "Label")`, `(tree-view "Label")`, `select-row`, `activate-row`, `press-column`, `expect-list-rows`, `expect-row-selected`, `expect-sort`, `focus-cell`, `begin-cell`, `fill-cell`, `commit-cell`, `cancel-cell`, `select-cell-range`, `paste-grid`, `expect-cell-focused`, `expect-cell-text`, `expect-cell-feedback`, `expand`, `collapse`, `expect-expanded`.
   - **New deterministic spec steps:**
     - `(scroll-to-index LOCATOR INDEX)` — scrolls a virtual viewport to row `INDEX` and awaits window settlement.
     - `(expect-window LOCATOR START COUNT TOTAL)` — asserts virtual window bounds reported by `prim-scroll`.
     - `(drag-drop SRC_LOCATOR DST_LOCATOR PLACEMENT)` (`before | after | inside`) — drives the exact `host-scene` pointer press -> threshold move -> hover -> drop sequence deterministically on virtual time.

---

### 4.2 Formal Verification (Quint)

Per `docs/architecture.adoc` ("One model, one crate"), we extend `models/scene_collections.qnt` (and add `models/scene_dnd.qnt` if state-space separation keeps Apalache checking under 10 seconds) with four new invariant families, each backed by a matching `proptest` model test in `host/crates/host-scene/tests/`:

#### 1. `f64` Virtual Scroll Bounds & Window-In-Bounds (`models/scene_collections.qnt`)

Model scroll coordinates in exact quarter-DIP integer units (`SCALE = 4`, `ROW_H = 128` (= 32.0 DIP), `TOTAL_ROWS ∈ {0, 1, 4, 1_000_000}`):

```bluespec
/// Virtual scroll offset stays within [0, maxScrollY] with exact integer/f64 arithmetic,
/// and mounted window [windowStart, windowStart + windowCount) covers the visible band
/// whenever settled without emitting Roc turns inside the hysteresis cushion.
val invVirtualScrollBounds: bool = {
  val totalH = totalRows * ROW_H
  val maxScroll = if (totalH > viewH) totalH - viewH else 0
  val firstInView = if (totalRows == 0) 0 else minInt(scrollY / ROW_H, totalRows - 1)
  val endInView = if (totalRows == 0 or viewH == 0) 0
                  else minInt((scrollY + viewH + ROW_H - 1) / ROW_H, totalRows)
  and {
    scrollY >= 0,
    scrollY <= maxScroll,
    windowStart >= 0,
    windowCount >= 0,
    windowStart + windowCount <= totalRows,
    windowSettled implies (
      totalRows == 0 or viewH == 0 or (
        windowStart <= firstInView and endInView <= windowStart + windowCount
      )
    ),
    // Sub-row scrolls strictly inside the hysteresis cushion never increment rocTurns.
    not(subRowScrollTriggeredRocTurn),
  }
}
```

#### 2. Sticky Positioning & Hit-Test Parity (`models/scene_collections.qnt`)

```bluespec
/// Every sticky node remains clamped inside [scrollport ∩ containingBlock], and
/// for every sampled viewport coordinate (px, py), hit_test(px, py) returns the
/// exact topmost painted node under sticky rank ordering (3 > 2 > 1 > 0).
val invStickyHitTestParity: bool = and {
  STICKY_NODES.forall(id => {
    val r = resolvedRect(id)
    val cb = containingBlock(id)
    and {
      r.x0 >= cb.x0, r.x1 <= cb.x1,
      r.y0 >= cb.y0, r.y1 <= cb.y1,
    }
  }),
  SAMPLE_POINTS.forall(pt =>
    hitTestAt(pt.x, pt.y) == topmostPaintedAt(pt.x, pt.y)
  ),
}
```

#### 3. Composable In-Scene Drag-and-Drop State Machine (`models/scene_dnd.qnt`)

```bluespec
/// Drag-and-drop safety:
/// - `Drop` never fires without a preceding threshold-crossing `DragStart`.
/// - `Drop` never targets `source` or a descendant of `source`, nor a mismatched channel.
/// - Cancel / Escape / node removal returns cleanly to `Idle` and releases pointer capture.
/// - Applying `Drop` to `OrderedTable` preserves the exact key set (permutation invariant).
val invDragDropSafety: bool = and {
  (dragPhase == Dragging) implies (pointerCaptured and dragSourceLive),
  (dragPhase == Idle) implies not(pointerCaptured),
  not(droppedWithoutDragStart),
  not(droppedOnInvalidTargetOrSelfSubtree),
  not(droppedAfterCancel),
  orderedKeys.indices().map(i => orderedKeys[i]) == LIVE_KEYS,
  orderedKeys.length() == LIVE_KEYS.size(),
}
```

#### 4. UIA Virtual Parity (`models/scene_collections.qnt`)

```bluespec
/// Once synced, UIA reports totalRows (not just windowCount), every mounted row's
/// UIA row_index equals its true logical rank (windowStart + localIdx), and focus
/// never dangles on a removed or collapsed item.
val invUiaVirtualParity: bool =
  uiaSynced implies and {
    uiaRowCount == totalRows,
    MOUNTED_SLOTS.forall(i =>
      (i < windowCount) implies uiaRowIndex.get(i) == windowStart + i
    ),
    invNoDanglingSelection,
    invCollapseHidesFocusSafely,
  }
```

**Property-Test Pairing (`cargo test --workspace`):**
- `host/crates/host-scene/tests/virtual_scroll_model.rs`: drives `Scene::scroll_to`, `scroll_to_index`, `layout`, and `set_attr("virtual-count", ...)` across random sequences including `total_rows = 10_000_000`, asserting `invVirtualScrollBounds`, exact `f64` sub-row offset equality, and `0` emitted `ViewportWindow` events within hysteresis.
- `host/crates/host-scene/tests/sticky_layout_model.rs`: drives random scroll offsets + `layout-grid-tracks` + `layout-sticky` combinations, asserting `invStickyHitTestParity` across a dense sample grid of viewport coordinates.
- `host/crates/host-scene/tests/drag_drop_model.rs`: drives random `pointer_down`, `pointer_move`, `pointer_up`, `key_down(Escape)`, `remove_node`, and `step_transitions` (edge auto-scroll), asserting `invDragDropSafety` and `drag-over` deduplication.

---

### 4.3 Observatory & Performance Budgets

All budgets below are enforced in CI via `roc windows.roc -- test --observe --profile size` (measuring UI-thread allocations filtered by `WHERE t.name = 'ui'` per `docs/observatory.adoc:207-229`) and `(expect-work ...)` steps:

| Benchmark Scenario | Dataset / Geometry | Hard Budget | Verification Mechanism |
|---|---|---|---|
| **Cold mount** | 100,000 rows × 10 cols (incl. 2 pinned left, 1 sparkline col, 1 progress bar col, 1 checkbox col), 1280×800 viewport | Mount `<= 50 ms`; `scene.node_count() <= 1,500` (~37 mounted rows) | Observatory `syncs (is_mount=1)` + `host-scene` unit test |
| **Sub-row wheel / touchpad scroll** | 100,000 rows, 1–64 DIP vertical scroll within hysteresis margin | **`roc-turn = 0`**, **`surface-sync = 0`**, UI alloc **`0 B`**, p95 paint **`<= 8 ms`**, max **`< 16 ms`** | `(expect-work (roc-turn = 0) (surface-sync = 0))` + Observatory `spans (scene-raster, scene-upload)` |
| **Window-shift scroll** | 100,000 rows, continuous scroll crossing hysteresis boundary (3 rows) | **`roc-turn = 1`**, `<= 6` row creates/removes (`O(shift)`), Roc turn **`<= 4 ms`**, UI alloc **`<= 64 KiB`**, total frame **`< 16 ms`** | `(expect-work (roc-turn = 1))` + Observatory `turns` & `alloc_totals` |
| **Thumb scrub jump (row 0 -> 99,950)** | 100,000 rows (and 10,000,000-row stress test) | **`roc-turn = 1`**, total frame **`<= 16 ms`**, exact row `99,950` aligned to 0.0 DIP error | Spec `(scroll-to-index ...)` + `f64` precision unit test |
| **Single-cell text edit** | 100,000 rows, commit edit in cell `(row 50000, col 3)` | **`roc-turn = 1`**, fast-sync path (`sync-visit <= 3`, `layout-visit <= 4`), total frame **`<= 4 ms`** | `(expect-work (sync-visit <= 3))` + `sync_differential.rs` |
| **Checkbox row toggle (MultiRow)** | 100,000 rows, toggle 1 row via `Engine.keyed_table` | **`roc-turn = 1`**, `<= 2` rows re-evaluated (toggled row + header aggregate), frame **`<= 4 ms`** | `(expect-work (roc-turn = 1) (sync-visit <= 6))` |
| **Column resize drag (60 frames)** | 100,000 rows, live drag of column gripper | Per-frame layout+paint **`<= 8 ms`** p95, **`< 16 ms`** max (Taffy only lays out ~37 rows) | Observatory `ticks` + `spans` |
| **In-scene column/row drag-and-drop** | Dragging within same drop slot for 30 pointer moves | **`roc-turn = 0`** during intra-slot moves; **`roc-turn = 1`** on drop (`OrderedTable.move`) | `(expect-work ...)` |
| **GDI & USER handle ceiling** | 100,000-row grid with custom cells, scrollbars, popovers | **GDI handles `<= 40`**, **USER handles `<= 25`** (constant `O(1)` vs row count) | Observatory `samples (gdi_handles, user_handles)` |

New Observatory `Op` counters (`host/src/work.rs`):
- `virtual-window-shift`: counts `ViewportWindow` events emitted by `prim-scroll`.
- `sticky-resolve`: counts sticky nodes resolved during layout/scroll.
- `dnd-hit-test`: counts drop-zone hit-tests during active drag.

---

## 5. Migration Strategy & Phased Work Breakdown

### 5.1 Pre-1.0 Direct Upgrade Policy (No Parallel Legacy APIs)

Because `roc-native-windows` is pre-1.0, this proposal **replaces and refines the existing collection APIs directly** rather than maintaining duplicate legacy and virtualized controls or leaving no-op stubs behind:

| Public API | 0.4.0 Direct Upgrade | Clean-up Performed in Same Phase |
|---|---|---|
| `Ui.data_grid` | Upgraded directly to the pure-Roc virtualized implementation (`prim-scroll` + `layout-grid-tracks` + `layout-sticky`) with `TextCell`/`CustomCell`, typed inline editors, pinning, multi-sort, and 100k–1M row windowing. | Remove legacy `ui-grid-row`/`ui-grid-cell` host interception; update examples & specs in the same commit. |
| `Ui.list_view` | Upgraded directly to pure-Roc virtualized `FluentCollections.roc`. | Remove `ListViewWidget` from `host/src/scene/collections.rs`. |
| `Ui.tree_view` & `Ui.tree_grid` | Upgraded directly to pure-Roc `flatten_tree_visible` + `prim-scroll` virtual viewport. | Remove `TreeViewWidget` from `host/src/scene/collections.rs`. |
| `Ui.rows_by` | Updated to take a `VirtualViewport` / window directly for collections (or replaced by `Engine.table_view_counted` helpers where appropriate); short choice lists (`combo_box`, `list_box`) use their own lightweight option list. | No silent `every_row` footgun on large tables. |
| `Win.Features.grid` | **Deleted** once `DataGrid` is 100% pure Roc (zero host grid feature remains to grant). | Remove `roc_windows_register_grid` and update `examples/` + `docs/allocations.adoc`. |

### 5.2 Examples Suite Upgrades (Zero New Example Apps)

In keeping with the **Examples Suite Stewardship Policy**, this proposal adds **zero new directories under `examples/`**. Instead, every new capability in Proposal 01 is demonstrated and spec-tested inside the existing realistic showcase apps (plus `examples/bench`):

| Existing Example | Concrete Upgrades Grounded in Current App Code | Behavior Specs (`examples/*/tests/specs/`) |
|---|---|---|
| **`examples/workers`** (`src/main.roc`, `src/Stock.roc`) | Remove `Win.Features.grid` from `native = Win.Features.use(...)`. Upgrade the `"Stock counts"` `Ui.data_grid` (`cells.counts`, `Stock.Item`: `name`, `expected`, `counted`, `feedback`) from manual 3-row `cells.second_page` paging to pure-Roc virtualized `Ui.data_grid`: add `CustomCell` inline variance status/progress badge pills alongside editable `Counted` cells (`TextEditor(row.set_value(Stock.recount))`), column resize grippers, drag-to-reorder headers, left-pinned `"Product"` column (`PinLeft` via `layout-sticky`), multi-column header sorting (`Product`, `Expected`, `Counted`), a bottom sticky totals summary row (`layout-sticky: bottom`) displaying live summed `Expected` / `Counted` / net variance, `MultiRow` checkbox selection backed by `Engine.keyed_table` for reconciling/exporting selected rows, and RFC 4180 CSV export (`Ui.format_csv`) inside `export_counts`. | Keep `demo.scm`, `edits.scm`, `export.scm`, `paste.scm`, `result.scm`, `row-identity.scm` green; add `grid-pin-sort.scm` and `grid-multiselect-summary.scm`. |
| **`examples/files`** (`src/main.roc`, `logic/Inspector.roc`) | Upgrade the `"Group by file type"` mode (`cells.grouped`, currently toggling between `Ui.list_box` and single-column `Ui.tree_view` `"Picked files"` over `group_nodes`) to a multi-column pure-Roc `Ui.tree_grid` with sticky headers and four columns: `Name` (`Fill`), `Type` (`Fixed(96)`), `Size` (`Fixed(104)`, `End`, `Tabular`), and `Status` (`Fixed(116)` semantic pill), with expandable file-type groups driven by `cells.expanded`. | Keep `grouped-queue.scm`, `file-queue.scm`, `folder-queue.scm`, `drop-files.scm`, `inspect.scm`, `demo.scm` green; add `tree-grid-columns.scm`. |
| **`examples/todos`** (`src/main.roc`, `src/TaskList.roc`) | Back task priority ordering with `Engine.OrderedTable` and add in-scene drag-and-drop task reordering (`Advanced.draggable` + `Advanced.drop_zone` on `todo_row` inside `design.task_list`'s vertical `scroll_view`) with keyboard reorder parity (`Alt+Up` / `Alt+Down`). | Keep `demo.scm`, `due-date.scm`, `due-today.scm`, `complete-all.scm`, `notes.scm`, `calendar-bounds.scm`, `civil-entry.scm` green; add `drag-reorder.scm`. |
| **`examples/fluent`** (`src/main.roc`, `src/GalleryData.roc`) | Upgrade `collections_page` (`"Collections & Data"`): upgrade `"Editable DataGrid"` (`"Component quality metrics"`, `cells.metrics`, `GalleryData.MetricRow`) with `CustomCell` inline coverage progress bars + `Pill` health badges, `PinLeft` on `"Component"`, column resize/reorder, and a sticky totals footer; upgrade `"Sortable ListView"` (`"Control catalog"`, `GalleryData.catalog_rows`) to pure-Roc virtualized `Ui.list_view`; upgrade `"Project explorer"` (`GalleryData.project_tree`) to showcase multi-column `Ui.tree_grid`; and make `"Pinned palettes"` drag-reorderable in-scene. | Refresh `gallery.scm`, `gallery-light.scm`, `gallery-dark.scm`, `gallery-themes.scm`; add `collections-dnd-pinning.scm`. |
| **`examples/bench`** (`src/Bench.roc`, `src/main.roc`) | Remove `Win.Features.grid` from `native`. Add `VirtualGrid100k` (`"virtual-grid-100k"`) and `StickyGridScroll` (`"sticky-grid-scroll"`) variants to `Bench.Scenario` mounting 100,000 rows × 10 columns (2 pinned left, 1 progress bar, 1 checkbox) to enforce the Section 4.3 zero-turn sub-row scroll, window-shift, thumb-scrub, and handle-ceiling Observatory budgets. | Keep `grid.scm`, `list.scm`, `tree.scm`, `tree-table.scm` green; add `virtual-grid-100k.scm` and `sticky-grid-scroll.scm`. |

### 5.3 Phased, Commit-Sized Implementation Plan

Each phase is a self-contained, reviewable PR/commit series with explicit file scope and exit criteria (zero open questions):

#### Phase 1: `host-scene` `f64` Scroll & Virtual Viewport (`prim-scroll`)
- **Files:**
  - `host/crates/host-scene/src/types.rs` (`ScrollbarMode`, `ScrollAlign`, `ScrollBehavior`, `SceneEvent::ViewportWindow`, `f64` scroll event fields)
  - `host/crates/host-scene/src/attrs.rs` (`ScrollProps` virtual fields + parsers)
  - `host/crates/host-scene/src/scene.rs` (`f64` `scroll_x/y/content_w/h`, `VirtualScrollState`, hysteresis window emission, `scroll_to_index`, built-in scrollbar hit-test & thumb drag)
  - `host/crates/host-scene/src/render.rs` (Fluent 2 scrollbar painting)
  - `host/src/window/mod.rs`, `host/src/scene/mod.rs`, `docs/allocations.adoc` (`ServiceCommand` kind `122` `scene_scroll`, `scroll_targets` index, `viewport-window` wire event routing)
  - `models/scene_collections.qnt` + `host/crates/host-scene/tests/virtual_scroll_model.rs`
- **Exit Criteria:** `quint run --invariant=allInvariants` passes; `virtual_scroll_model.rs` proves 0 emitted events during sub-row scroll and exact `f64` alignment at `10,000,000` rows; `cargo test --workspace` green; zero new Win32 imports (`cargo tree -p host-scene`).

#### Phase 2: `host-scene` CSS Grid Track Templates, Sticky Positioning & `@token` Entries
- **Files:**
  - `host/crates/host-scene/src/types.rs` (`StickyEdges`, `GridTrack` parsed representation)
  - `host/crates/host-scene/src/attrs.rs` (`parse_grid_tracks`, `parse_sticky`, `grid_col_span`, `grid_row_span`, `grid_col_start`, `grid_row_start`, `to_taffy_style` wiring)
  - `host/crates/host-scene/src/scene.rs` (`base_abs_rect`, `sticky_offset`, `sticky_descendants` fast update during `scroll_to`, reverse-rank `hit_test_node`)
  - `host/crates/host-scene/src/render.rs` (4-tier sticky paint ordering + `@grid.sticky.shadow` edge cue)
  - `host/src/scene/tokens.rs` + `platform/FluentTokens.roc` (new `@grid.*`, `@dnd.*`, `@scroll.*` tokens with Light/Dark/High Contrast parity tests)
  - `host/crates/host-scene/tests/sticky_layout_model.rs`
- **Exit Criteria:** `sticky_layout_model.rs` proves `invStickyHitTestParity` across random scroll/resize/pinned-corner topologies; token parity unit tests verify byte-identical `#RRGGBBAA` between `SceneTokens` and `FluentTokens.roc`.

#### Phase 3: `host-scene` In-Scene Drag-and-Drop & `host-a11y` Grid/TreeGrid Extensions
- **Files:**
  - `host/crates/host-scene/src/types.rs` (`DragAxis`, `DragGhost`, `DropPlacement`, `DropModes`, `DropAxis`, `SceneEvent::{DragStart, DragOver, Drop, DragEnd}`, `A11yRole::{TreeGrid, RowHeader, RowGroup}`, `A11yProps` span/set/multiselect fields)
  - `host/crates/host-scene/src/attrs.rs` (`DragProps`, `DropProps`, new `a11y-*` parsers)
  - `host/crates/host-scene/src/scene.rs` (`DragState` state machine, pointer threshold & capture, cycle-safe `drop-zone` hit-testing, discrete `drag-over` dedup, edge auto-scroll in `step_transitions`)
  - `host/crates/host-scene/src/render.rs` (drop insertion bar / inside outline + floating ghost pass)
  - `host/crates/host-a11y/src/tree.rs` (`Role::TreeGrid`, `column_span`, `row_span`, `position_in_set`, `size_of_set`, `multiselectable`)
  - `host/src/scene/mod.rs` (NUL-delimited `drag-*` / `drop` wire event serialization)
  - `models/scene_dnd.qnt` + `host/crates/host-scene/tests/drag_drop_model.rs` + `host/crates/host-a11y/tests/a11y_tests.rs`
- **Exit Criteria:** `quint run` passes on `scene_dnd.qnt`; `drag_drop_model.rs` verifies cancel/escape/removal safety and zero intra-slot `drag-over` churn; AccessKit tests verify `TreeGrid` & spanned cell properties.

#### Phase 4: Roc `Primitive.roc` Codecs & Public `Advanced` Module
- **Files:**
  - `platform/Primitive.roc` (wire encoders/decoders for virtual scroll, grid tracks, sticky, DnD, `ServiceCommand(122)`, new `A11y` fields)
  - `platform/Advanced.roc` (new public module implementing Section 3.1 API + `VirtualViewport` opaque type + comprehensive inline `expect` unit tests)
  - `platform/Win.roc`, `platform/main.roc` (expose `Advanced`)
- **Exit Criteria:** `roc check` and all Roc `expect` tests pass for track encoding, payload decoding (including every error tag), and `VirtualViewport` transitions.

#### Phase 5: Pure-Roc Enterprise `DataGrid`, `ListView`, and `TreeGrid` + Examples Suite Upgrades
- **Files:**
  - `platform/FluentDataGrid.roc` (`GridController`, `virtual_data_grid`, `TextCell`/`CustomCell`, typed `ColumnEditor`s, resize gripper, column drag-reorder, `PinLeft`/`PinRight` sticky offsets, multi-column sort, header filter popovers, grouping + sticky summary totals, `keyed_table` checkbox multi-select, RFC 4180 `format_csv`)
  - `platform/FluentCollections.roc` (pure-Roc virtualized `virtual_list_view` and `tree_grid` / `tree_view`)
  - `platform/Ui.roc` (export `virtual_data_grid`, `virtual_list_view`, `tree_grid`, `GridController`, `GridColumnDef`, `CellRenderer`, `ColumnEditor`, `format_csv`)
  - `host/src/spec/` (add `scroll-to-index`, `expect-window`, `drag-drop` spec steps)
  - Examples Suite Upgrades (Section 5.2): `examples/workers/`, `examples/files/`, `examples/todos/`, `examples/fluent/`, `examples/bench/` and their new `.scm` specs (`grid-pin-sort.scm`, `grid-multiselect-summary.scm`, `tree-grid-columns.scm`, `drag-reorder.scm`, `collections-dnd-pinning.scm`, `virtual-grid-100k.scm`, `sticky-grid-scroll.scm`)
- **Exit Criteria:** All upgraded showcase examples and specs exercise custom cells, typed inline editors, column resize/reorder/pinning, multi-sort, sticky totals, checkbox multi-select, TSV paste, CSV export, multi-column `TreeGrid`, in-scene drag-reorder, and 100,000-row virtual scrolling cleanly with zero new directories in `examples/`.

#### Phase 6: Migrate Legacy `Ui.data_grid`, `Ui.list_view`, and `Ui.tree_view` onto Pure Roc
- **Files:**
  - `platform/Ui.roc`, `platform/FluentDataGrid.roc`, `platform/FluentCollections.roc` (switch `hosted_data_grid`, `hosted_list_view`, `hosted_tree_view`, `list_row`, `list_cell`, `grid_row`, `grid_cell`, `tree_node` to emit pure-Roc `prim-*` compositions directly; remove `spec-kind="list-view" | "tree-view" | "data-grid"` host interception hooks)
  - `host/src/spec/` (ensure legacy spec locators `(list-view ...)`, `(data-grid ...)`, `(tree-view ...)` resolve cleanly via pure-Roc `a11y-role` + `spec-kind` attributes on the new pure-Roc DOM)
- **Exit Criteria:** 100% of existing and upgraded example apps and behavior specs (`starter`, `todos`, `files`, `workers`, `appearance`, `fluent`, `bench`) pass cleanly; differential sync (`ROC_WINDOWS_FULL_SYNC=1` vs incremental) passes cleanly.

#### Phase 7: Retire `host/src/scene/collections.rs` & Enforce Performance Budgets
- **Files:**
  - **Remove:** `host/src/scene/collections.rs` (6,671 LOC), `host/src/scene/collections_tests.rs`
  - **Clean up:** `host/src/scene/mod.rs`, `host/src/scene/surface_bridge.rs` (remove `self.collections` and unlock `apply_fast_sync_changes` for grid cell edits!), `host/src/scene/tokens.rs` (remove legacy `ListViewPalette` / `TreeViewPalette` / `DataGridPalette` structs), `host/src/grants.rs` / `platform/Features.roc` (delete `Win.Features.grid` / `roc_windows_register_grid` cleanly and remove it from `examples/workers/src/main.roc` and `examples/bench/src/main.roc`)
  - **Docs:** update `docs/architecture.adoc`, `docs/ui.adoc`, `docs/spec-runner.adoc`, `docs/allocations.adoc`
- **Exit Criteria:** `blueprint run check` green; all Quint models pass; all specs pass; `examples/bench` `virtual-grid-100k.scm` and `sticky-grid-scroll.scm` Observatory benchmark captures meet every latency, zero-turn scroll, allocation, and handle budget in Section 4.3; binary size reduced (measured via `--profile size`).
