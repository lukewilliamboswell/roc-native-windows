# Proposal 06: Closing All Remaining Live Windows UI Automation (UIA) & AccessKit Parity Gaps for Enterprise Accessibility & Narrator/NVDA/JAWS Certification

- **Status:** Proposed for `0.4.0`
- **Scope:** `host-scene`, `host-a11y`, `host/src/scene/{a11y.rs, uia_ext.rs, collections.rs, choice.rs, mod.rs, overlay.rs, overlay_bridge.rs}`, `host/third_party/accesskit_windows`, `platform/{Primitive.roc, FluentControls.roc, FluentLayout.roc, FluentOverlays.roc, FluentPickers.roc, Ui.roc}`, `tests/accessibility/{Probe.cs, run.ps1}`, `docs/accessibility.adoc`
- **Target Certification:** Windows 11 (x64 & ARM64) Narrator, NVDA 2024+, JAWS 2024+, Accessibility Insights for Windows, and 100%-passing automated UIA CI gate across all examples

---

## 1. Executive Summary

The `0.3.0` single-surface DirectComposition migration unified all `roc-native-windows` controls onto `host-scene` + `host-a11y` + `accesskit_windows` (`0.35.3`). Commit `1de53c1` closed the first wave of live UIA discovery issues (re-entrant `WM_GETOBJECT` via the decoupled `A11Y_SHELLS` placeholder registry, `TreeItem` nesting from flat `a11y-level` rows, and `ProgressBar` `RangeValuePattern`).

However, running the live external UIA suite (`tests/accessibility/Probe.cs`) and auditing all interactive controls against enterprise screen readers (Narrator, NVDA, JAWS) exposes **eight concrete parity gaps** — spanning `accesskit_windows 0.35.3` omissions, host-side projection/event gaps, and probe/CI fragility.

This proposal establishes a complete, zero-ambiguity engineering plan to close all eight gaps for `0.4.0`:

1. **Maintain a strict pure-Rust `host-a11y` core** (zero `windows`/`windows-sys` imports, preserving the `host/crates/*` architecture invariant) while adding a pure `A11ySidecar` metadata layer for virtualization, announcements, and overlay links.
2. **Adopt a targeted patched `accesskit_windows 0.35.3` + `ProviderHook` seam** (`host/third_party/accesskit_windows` via Cargo `[patch.crates-io]`, backed by upstream PRs to `AccessKit/accesskit`) paired with a permanent host-side `host/src/scene/uia_ext.rs` extension implementing `UiaRaiseNotificationEvent`, `IItemContainerProvider`, `IVirtualizedItemProvider`, `IScrollProvider`, and overlay lifecycle events.
3. **Fix all host projection and wire-routing gaps** in `collections.rs`, `choice.rs`, `overlay.rs`, `overlay_bridge.rs`, `mod.rs`, `bridge.rs`, and the Roc Fluent control modules (`FluentControls.roc`, `FluentLayout.roc`, `FluentOverlays.roc`, `FluentPickers.roc`, `Primitive.roc`).
4. **Upgrade `tests/accessibility/Probe.cs` and `run.ps1` into a deterministic, 100%-passing CI gate across all 10 examples** (`starter`, `counter`, `todos`, `files`, `http`, `workers`, `appearance`, `progress`, `fluent`, `graphics`) plus a 100k-row virtualized grid fixture, cleanly separating **Tier 1 headless COM `IUIAutomation5` assertions** from **Tier 2 interactive foreground-focus assertions**.

---

## 2. Exact Audit of Current Gaps

### 2.1 Locked Dependency Baseline

From `host/Cargo.toml` and `host/Cargo.lock`:

| Crate | Locked Version | Role |
|---|---|---|
| `accesskit` | `=0.25.2` | Cross-platform semantic tree schema (`Node`, `Role`, `Action`, `TreeUpdate`) |
| `accesskit_consumer` | `=0.39.3` | Tree state diffing, `TreeChangeHandler`, `TextRange` / `TextPosition` math |
| `accesskit_windows` | `=0.35.3` | Windows UIA COM provider adapter (`Adapter`, `QueuedEvents`) |
| `windows` / `windows-core` | `=0.62.2` | Typed Win32/COM bindings (`Win32_UI_Accessibility` already enabled) |
| `windows-sys` | `0.61.2` | Raw Win32 message/HWND FFI |
| `parley` | `=0.13.0` (`features = ["std"]`) | Text layout & `PlainEditor` (no `complex-scripts`; uses `icu.dll` via `IcuWordBreaker`) |

### 2.2 Gap Matrix (Grounded in Codebase & `tests/accessibility/Probe.cs`)

| # | Gap | Affected Examples / Controls | Current Codebase State | Observed UIA / Screen Reader Failure |
|---|---|---|---|---|
| **1** | `UIA_LabeledByPropertyId` (`30003`) | `starter`, `todos`, `fluent` (`TextField`, `TextArea`, `SearchBox`, `DatePicker`, `TimePicker`) | `FluentControls.roc` (L7262, L7332, L7506, L7554, L8075, L8146) & `FluentPickers.roc` (L2698) emit `a11y-id` + `a11y-labelled-by`; `host-a11y/src/tree.rs` (L422-427) calls `ak_node.set_labelled_by(refs)`. | `accesskit_windows 0.35.3` computes `Name` from `labelled_by` but returns `VT_EMPTY` for `UIA_LabeledByPropertyId`. Fails `Probe.cs` `Starter` (L219-220) and `Todos` (L273-275). |
| **2** | `IGridProvider`, `ITableProvider`, `IGridItemProvider`, `ITableItemProvider`, multi-cell `ISelectionProvider` & stable `RuntimeId`s | `workers`, `starter`, `fluent` (`DataGrid`, multi-column `ListView`) | `collections.rs` emits `a11y-role="grid"`/`"table"`/`"row"`/`"cell"`, `a11y-row-count`, `a11y-col-count`, `a11y-row-index`, `a11y-col-index`, `a11y-selected`; `host-a11y` sets matching `accesskit::Node` fields. **Host bugs:** `collections.rs` L5489 keys rows by positional `row_idx` (breaking `RuntimeId` on sort/reverse); L5510 omits `a11y-name` on rows; L5693 names inline editor `"Edit Counted, Row 1"` without inheriting validation `a11y-description`; L4122-4154 in `scene/mod.rs` lacks `select`/`add-to-selection`/`remove-from-selection` and cell-level `SetFocus` + `F2` edit routing. | `accesskit_windows 0.35.3` does not implement `Grid`, `Table`, `GridItem`, `TableItem`, or grid `Selection` patterns. Fails `Probe.cs` `Workers` (L519-610) across `GridPattern`, `TableItemPattern`, `SelectionPattern`, `RuntimeId` preservation, and `F2` editor parenting. |
| **3** | `UIA_HeaderItemControlTypeId` (`50035`) | `starter`, `workers`, `fluent` (`ListView` & `DataGrid` column headers) | `collections.rs` (L1671, L5345) emits `a11y-role="column-header"` with `a11y-col-index` and `a11y-sort`; `host-a11y/src/tree.rs` (L811) emits `Role::ColumnHeader`. Header bar container (L1622, L5292) emits `a11y-role="generic"`. | `accesskit_windows 0.35.3` maps `Role::ColumnHeader` to `UIA_DataItemControlTypeId` (`50029`) instead of `UIA_HeaderItemControlTypeId` (`50035`). Fails `Probe.cs` `Starter` (L244: `Find(report, "Status", ControlType.HeaderItem)`). |
| **4** | Expand/Collapse end-to-end & multi-column `TreeGrid` | `files`, `starter`, `appearance`, `fluent` (`ComboBox`, `MenuButton`, `Submenu`, `DatePicker`, `TimePicker`, `Expander`, `TreeView`, `TreeGrid`) | `host-a11y` emits `Action::Expand`/`Collapse` and `SceneAction::{Expand, Collapse}`; `scene/mod.rs` routes `TreeView` & wire nodes; `Primitive.roc` decodes `Expand`/`Collapse`; `FluentControls.roc` expanders handle them. **Missing:** (a) `scene/mod.rs` `handle_choice_scene_event` (L3794-3915) silently drops `SceneEvent::A11yAction` for `ComboBox`; (b) `FluentOverlays.roc` (`menu_button` L2362, `submenu` L2078) and `FluentPickers.roc` (L2521) emit `a11y-expanded` with zero `on_a11y_action` handler; (c) `Primitive.roc::A11yActionKind` omits `Expand`/`Collapse`/`Select`; (d) no `TreeGrid` role/projection exists. | `ExpandCollapsePattern` calls on `ComboBox`, `MenuButton`, `Submenu`, and pickers are silent no-ops; multi-column hierarchical tables (`TreeGrid`) cannot expose both `IExpandCollapseProvider` on rows and `IGridItemProvider`/`ITableItemProvider` on cells. |
| **5** | `ITextProvider` / `ITextRangeProvider` selection, caret & word-boundary echo | `starter`, `todos`, `files`, `workers`, `fluent` (`prim-text-edit`, read-only previews, multiline notes, password fields) | `host-a11y/src/bridge.rs` L212 gates `set_text_selection` on `editor.is_cursor_visible()` (drops selection on read-only/unfocused/blink-off editors); L97 computes `word_starts` from Parley `cluster.is_word_boundary()` (disabled without `parley/complex-scripts`) instead of `IcuWordBreaker`; `accesskit_windows 0.35.3` does not guarantee `UIA_IsReadOnlyAttributeId` parity on read-only text ranges. | Narrator/NVDA lose caret/selection echo in read-only `Contents` preview (`Probe.cs` `Files` L388-389) and during cursor blink cycles; `TextUnit_Word` navigation disagrees with `Ctrl+Left/Right` (`IcuWordBreaker`); multiline hard-break boundaries risk line-echo merging. |
| **6** | `UiaRaiseNotificationEvent` & live-region polite/assertive announcements | `http`, `todos`, `workers`, `fluent` (`StatusText`, `Toast`, `InfoBar`, form validation, async worker completion) | `FluentLayout.roc` (L670-715) only supports `Polite`/`Quiet` (no `Assertive`), and puts status text in `#text` without `a11y-name`; `host-a11y/src/tree.rs` (L391-393) sets `value` rather than `label` on `NodeKind::Text` with `Role::Status`. Diff-based `A11yTree` suppresses repeated identical validation errors. `accesskit_windows 0.35.3` has no `UiaRaiseNotificationEvent` binding. | Repeated validation errors stay silent; transient `Toast` overlays that unmount lose announcements; `Http` `LiveRegionChanged` relies on `item.Current.Name` (`Probe.cs` L460); no `Assertive` interrupt or `activityId` deduplication exists. |
| **7** | Multi-window & `OverlayBridge` UIA focus & tree continuity | `todos`, `fluent`, `appearance` (`Flyout`, `Menu`, `Dialog`, `CommandPalette`, `Tooltip`, `ComboBox` popup) | `overlay.rs` L2839 calls `handle_wm_getobject` instead of `handle_wm_getobject_for_hwnd` (no placeholder fallback on busy borrow); L2855 `WM_PAINT` never promotes `Placeholder`; L2990 drops `SCENE_A11Y_ACTION` on `try_borrow_mut()` failure; `Win32Owner` (L1530-1554) saves only `HWND`, not owner `SceneHost` `NodeId`, and non-modal `OverlayStack` overlays save no focus bookmark at all; no `MenuOpened`/`WindowOpened`/`ToolTipOpened` or `ControllerFor` events are raised. | Opening a `Menu`/`Flyout`/`Dialog`/`CommandPalette` while compositor presents can permanently bind an empty Win32 proxy; closing an overlay leaves Narrator stranded or fails `opener.Current.HasKeyboardFocus` (`Probe.cs` `Todos` L303-304, L328-330) when the owner `SceneHost` does not re-raise UIA focus. |
| **8** | Virtualized 100k-row `DataGrid` / `ListView` / `TreeView` UIA | `workers`, `fluent`, enterprise large-dataset apps | `collections.rs` `ViewportWindow` (L402-505) bounds visual scene nodes to visible rows + overscan (`~25` rows), while `a11y-row-count` reports `total_rows` (e.g. `100_000`). No `IItemContainerProvider`, `IVirtualizedItemProvider`, or `IScrollProvider` exists; `IGridProvider::GetItem(row, col)` cannot realize off-screen rows. | UIA clients calling `GetItem(50000, 0)` or `FindItemByProperty` fail for unmounted rows; conversely, materializing 100k nodes into `A11yTree` would hang Narrator/NVDA/Inspect for 10+ seconds. |

---

## 3. Architectural Decision: Upstream AccessKit vs. Targeted Adapter Strategy

### 3.1 Why External Wrapping of `accesskit_windows 0.35.3` Is Technically Impossible

In `accesskit_windows 0.35.3`, `Adapter::handle_wm_getobject` returns an opaque `Option<impl Into<LRESULT>>` whose `.into()` calls `UiaReturnRawElementProvider` internally with crate-private `PlatformNode` COM objects (`pub(crate)`). It exposes **neither** `IRawElementProviderSimple` / `IRawElementProviderFragmentRoot` **nor** any property/pattern interceptor hook. Because UIA tree navigation (`IRawElementProviderFragment::Navigate`) hands out child `PlatformNode` COM pointers directly from inside `accesskit_windows`, an external wrapper around `Adapter` cannot override:

- `GetPropertyValue(UIA_LabeledByPropertyId)` on a `TextInput` child,
- `GetPropertyValue(UIA_ControlTypePropertyId)` on a `ColumnHeader` child, or
- `GetPatternProvider(UIA_GridPatternId / UIA_TablePatternId / UIA_GridItemPatternId / UIA_TableItemPatternId / UIA_SelectionPatternId / UIA_ItemContainerPatternId)` on collection/cell children.

### 3.2 Options Evaluated & Single Decisive Recommendation

| Strategy | Assessment | Verdict |
|---|---|---|
| **A. Pure custom UIA provider replacing `accesskit_windows`** | Duplicates ~2,600 LoC of battle-tested `ITextRangeProvider` UTF-16 surrogate/bounding-rect math, hit-testing, and `QueuedEvents` diff logic. High maintenance burden. | **Rejected** |
| **B. Wait for upstream `AccessKit/accesskit` releases** | `accesskit_windows` is currently stabilized on `0.35.x` (no `0.36+` release). Blocks `0.4.0` on external timelines, and upstream AccessKit intentionally does not model app-virtualized `IItemContainerProvider` / `IVirtualizedItemProvider` or Win32 `UiaRaiseNotificationEvent` payloads. | **Rejected as sole path** |
| **C. Patched `accesskit_windows 0.35.3` (`[patch.crates-io]`) with `ProviderHook` seam + permanent `host/src/scene/uia_ext.rs` + upstream PRs** | Zero duplication of `ITextRangeProvider`/`accesskit_consumer`; keeps `host-a11y` 100% pure Rust; closes all 8 gaps immediately for `0.4.0`; builds 100% offline with identical `windows = "=0.62.2"` and `accesskit_consumer = "=0.39.3"` deps; cleanly upstreamable. | **DECISIVE CHOICE** |

### 3.3 Concrete Crate & Trait Seam Architecture

```mermaid
flowchart TD
    subgraph PureCrates["Pure Rust Workspace Crates (ZERO windows / windows-sys deps)"]
        HS["host-scene\nScene, A11yProps, A11yAnnouncement,\nA11yRole::TreeGrid, WordBreaker"]
        HA["host-a11y\nA11yTree, ParleyAccessBridge,\nA11ySidecar, VirtualCollectionIndex,\nStableRuntimeIdMap"]
        HS --> HA
    end

    subgraph PatchedAK["host/third_party/accesskit_windows (Cargo [patch.crates-io] = 0.35.3)"]
        AKW["Adapter + PlatformNode\n+ LabeledBy, HeaderItem,\nGrid/Table/GridItem/TableItem,\nSelectionProvider, IsReadOnlyAttr,\nProviderHook trait"]
    end

    subgraph WinHost["host/src/scene/ (Win32 + COM windows = 0.62.2)"]
        SH["SceneHost\ncollections.rs, choice.rs,\noverlay.rs, overlay_bridge.rs"]
        AS["a11y.rs\nA11yShell, A11Y_SHELLS,\nQueuedActionHandler"]
        UE["uia_ext.rs\nHostProviderHook,\nUiaRaiseNotificationEvent,\nItemContainer + VirtualizedItem,\nScrollProvider, OverlayEvents"]
        SH --> AS
        AS --> AKW
        AS --> UE
        UE -. "implements ProviderHook" .-> AKW
    end

    HA -->|"TreeUpdate + A11ySidecar"| AS
    AKW -->|"IRawElementProviderSimple /\nFragment / Patterns"| UIA["Windows UIAutomationCore.dll\n(Narrator, NVDA, JAWS, Probe.cs)"]
    UE -->|"UiaRaiseNotificationEvent /\nUiaRaiseAutomationEvent /\nVirtualizedItemProvider"| UIA
```

#### Invariant Preservation
1. **`host/crates/host-a11y/Cargo.toml` stays 100% platform-neutral**: zero `windows` or `windows-sys` dependencies; continues running all unit and property tests on Linux, macOS, and Windows.
2. **Cargo `[patch.crates-io]` wiring in `host/Cargo.toml`**:
   ```toml
   [patch.crates-io]
   accesskit_windows = { path = "third_party/accesskit_windows" }
   ```
   `host/third_party/accesskit_windows/Cargo.toml` retains `version = "0.35.3"` and the exact same dependency set (`accesskit = 0.25.2`, `accesskit_consumer = 0.39.3`, `windows = 0.62.2`, `windows-core = 0.62.2`) so `host/Cargo.lock` resolves zero duplicate crates and builds offline in CI.
3. **Exact `ProviderHook` Trait Seam** added in `host/third_party/accesskit_windows/src/hook.rs`:
   ```rust
   /// Host-supplied Windows UIA extension hook invoked on `PlatformNode` queries
   /// that depend on host-only state (virtualized off-screen rows, cross-HWND
   /// overlay controllers, scroll metrics).
   ///
   /// Implementations MUST be `Send + Sync + 'static` and MUST NOT borrow
   /// `RefCell<SceneHost>` directly; read only lock-free/mutex-guarded snapshots
   /// (`Arc<RwLock<UiaSidecarSnapshot>>`) and post mutations via `PostMessageW`.
   pub trait ProviderHook: Send + Sync + 'static {
       /// Override or supply additional UIA properties (e.g. `UIA_ControllerForPropertyId`,
       /// `UIA_ItemStatusPropertyId` sort text, `UIA_IsDataValidForFormPropertyId`).
       fn get_property_value(
           &self,
           node_id: accesskit::NodeId,
           property_id: UIA_PROPERTY_ID,
       ) -> Option<VARIANT>;

       /// Supply host-owned pattern providers (`UIA_ItemContainerPatternId`,
       /// `UIA_ScrollPatternId`) when `node_id` is a virtualized collection or scroll view.
       fn get_pattern_provider(
           &self,
           node_id: accesskit::NodeId,
           pattern_id: UIA_PATTERN_ID,
       ) -> Option<IUnknown>;

       /// Resolve an off-screen `(row, col)` cell for `IGridProvider::GetItem` when
       /// the cell is not currently materialized in `accesskit_consumer::Tree`.
       /// Returns a `VirtualizedItemProvider` that realizes the row on demand.
       fn resolve_virtual_grid_cell(
           &self,
           grid_node_id: accesskit::NodeId,
           row: i32,
           column: i32,
       ) -> Option<IRawElementProviderSimple>;

       /// Resolve a stable `RuntimeId` override for collection rows/cells so sorting
       /// preserves identity across index changes and retired rows fail cleanly.
       fn stable_runtime_id(&self, node_id: accesskit::NodeId) -> Option<[i32; 3]>;
   }
   ```
   Alongside `Adapter::new_with_hook(hwnd, is_window_focused, action_handler, hook: Arc<dyn ProviderHook>)` and `Adapter::provider_for_node(&self, id: accesskit::NodeId) -> Option<IRawElementProviderSimple>` (used by `uia_ext.rs` when raising `UiaRaiseNotificationEvent`, `UIA_MenuOpenedEventId`, `UIA_Window_WindowOpenedEventId`, `UIA_ToolTipOpenedEventId`, and `UIA_ControllerForPropertyId`).

4. **Pure-Rust `A11ySidecar` in `host-a11y/src/sidecar.rs`**:
   `A11yTree::diff_with_sidecar(&mut self, scene: &mut Scene, window_title: &str, breaker: &dyn WordBreaker) -> Option<(TreeUpdate, A11ySidecar)>` produces:
   - `announcements: Vec<A11yAnnouncement>` (drained from `scene` once per frame),
   - `stable_ids: HashMap<AkNodeId, u64>` (row/cell stable hash keys from `a11y-stable-key`),
   - `controller_for: HashMap<AkNodeId, Vec<OverlayTargetKey>>`,
   - `scroll_metrics: HashMap<AkNodeId, ScrollA11yMetrics>` (`scroll_x`, `scroll_y`, `content_w`, `content_h`, `view_w`, `view_h`),
   - `virtual_collections: HashMap<AkNodeId, VirtualCollectionSnapshot>` (bounded metadata + backing row index handle for `IItemContainerProvider`).

5. **Upstream Contribution Plan**:
   Submit five focused PRs to `AccessKit/accesskit`:
   - PR 1: `accesskit_windows`: Expose `UIA_LabeledByPropertyId` from `Node::labelled_by()`.
   - PR 2: `accesskit_windows`: Map `Role::ColumnHeader` / `Role::RowHeader` to `UIA_HeaderItemControlTypeId` (`50035`) and `Role::Header` to `UIA_HeaderControlTypeId` (`50034`).
   - PR 3: `accesskit_windows`: Implement `IGridProvider`, `ITableProvider`, `IGridItemProvider`, `ITableItemProvider` on `Role::{Grid, Table, TreeGrid, Cell, GridCell, ColumnHeader, RowHeader}`.
   - PR 4: `accesskit_windows`: Implement `ISelectionProvider` (`GetSelection`, `CanSelectMultiple`) and `ISelectionItemProvider::{AddToSelection, RemoveFromSelection, SelectionContainer}`.
   - PR 5: `accesskit_windows`: Honor `Node::is_read_only()` in `ITextRangeProvider::GetAttributeValue(UIA_IsReadOnlyAttributeId)` and expose `Adapter::node_provider`.

   Once merged into `accesskit_windows 0.36+`, `host/third_party/accesskit_windows` shrinks to deletion (or a tiny upstream-supported hook), with zero churn to `host-a11y` or `host/src/scene/uia_ext.rs`.

---

## 4. Detailed Design for Each of the Eight Parity Gaps

### 4.1 Gap 1: `UIA_LabeledByPropertyId` (`starter`, `todos`, `fluent`)

- **Provider implementation (`host/third_party/accesskit_windows/src/node.rs`)**:
  - In `IRawElementProviderSimple::GetPropertyValue` for `UIA_LabeledByPropertyId` (`30003`):
    1. Query `node.labelled_by()` (already populated by `accesskit_consumer::Node` from `accesskit::Node::labelled_by()`).
    2. Take the first resolved live target `NodeId` that passes `filter_node` (i.e. is visible and not `a11y-hidden`).
    3. Return `VARIANT::from(IUnknown::from(target_platform_node))` (`VT_UNKNOWN` carrying `IRawElementProviderSimple`).
    4. If `labelled_by` is empty or points only to hidden/removed nodes, return `VARIANT::default()` (`VT_EMPTY`).
- **Host / Roc checks**:
  - Verify `FluentControls.roc` (`hosted_text_field`, `hosted_text_area`, `hosted_search_box`) and `FluentPickers.roc` (`date_picker`, `time_picker`) assign deterministic, unique `a11y-id` values on the visible `<prim-text>` label (`text_field_a11y_id(label, "label")`) and emit `a11y-labelled-by` on `<prim-text-edit>`.
  - **Collision guard**: When two fields in the same window share the same visible label (rare, e.g. two `"Notes"` fields in separate sections), `host-a11y/src/tree.rs::collect_a11y_ids` resolves `a11y-labelled-by` to the **nearest ancestor-scoped** matching `a11y-id` first before falling back to the window-global `HashMap`, preventing cross-section label hijacking.
  - Ensure `a11y-name` remains explicitly set on `<prim-text-edit>` so `title.Current.Name` stays `"Title"` even after `SetValue("Accessibility proof")` (`Probe.cs` L236-237).

### 4.2 Gap 2: `IGridProvider`, `ITableProvider`, `IGridItemProvider`, `ITableItemProvider`, Multi-Cell `ISelectionProvider`, & Stable `RuntimeId`s

#### A. UIA COM Patterns (`host/third_party/accesskit_windows/src/node.rs`)
Implement on `PlatformNode` (guarded by role checks in `GetPatternProvider`):

| Role(s) | UIA ControlType | Patterns Exposed |
|---|---|---|
| `Role::Grid`, `Role::TreeGrid` | `UIA_DataGridControlTypeId` (`50028`) | `IGridProvider`, `ITableProvider`, `ISelectionProvider`, `IItemContainerProvider` (via hook), `IScrollProvider` (via hook) |
| `Role::Table` (multi-column `ListView`) | `UIA_TableControlTypeId` (`50036`) | `IGridProvider`, `ITableProvider`, `ISelectionProvider`, `IItemContainerProvider` (via hook), `IScrollProvider` (via hook) |
| `Role::Row` | `UIA_DataItemControlTypeId` (`50029`) | `ISelectionItemProvider` (for row-selectable lists), `IExpandCollapseProvider` (when `is_expanded().is_some()` on `TreeGrid` rows) |
| `Role::Cell`, `Role::GridCell` | `UIA_DataItemControlTypeId` (`50029`) | `IGridItemProvider`, `ITableItemProvider`, `ISelectionItemProvider`, `IValueProvider` (with accurate `IsReadOnly`), `IInvokeProvider` |
| `Role::ColumnHeader` | `UIA_HeaderItemControlTypeId` (`50035`) | `IGridItemProvider` (optional header coords), `IInvokeProvider` (when sortable) |

Exact COM method semantics:
- **`IGridProvider`**:
  - `RowCount()` -> `node.row_count()` (total virtual row count, e.g. `100_000`, never just the materialized viewport count).
  - `ColumnCount()` -> `node.column_count()`.
  - `GetItem(row, column)`:
    1. Validate `0 <= row < row_count` and `0 <= column < column_count`; otherwise return `E_INVALIDARG`.
    2. Search materialized descendant `Role::Cell` / `Role::GridCell` nodes with `row_index() == Some(row)` and `column_index() == Some(column)`.
    3. If found, return its `PlatformNode` (`IRawElementProviderSimple`).
    4. If not currently materialized (virtualized off-screen row), delegate to `hook.resolve_virtual_grid_cell(grid_id, row, column)` (Section 4.8).
- **`ITableProvider`**:
  - `RowOrColumnMajor()` -> `RowOrColumnMajor_RowMajor`.
  - `GetColumnHeaders()` -> `SAFEARRAY` of `IRawElementProviderSimple` for all descendant `Role::ColumnHeader` nodes ordered by `column_index`.
  - `GetRowHeaders()` -> `SAFEARRAY` of `Role::RowHeader` nodes (empty array when none).
- **`IGridItemProvider`**:
  - `Row()` -> `node.row_index().unwrap_or(0) as i32`.
  - `Column()` -> `node.column_index().unwrap_or(0) as i32`.
  - `RowSpan()` -> `node.row_span().unwrap_or(1) as i32`.
  - `ColumnSpan()` -> `node.column_span().unwrap_or(1) as i32`.
  - `ContainingGrid()` -> nearest ancestor `Role::Grid | Role::Table | Role::TreeGrid` `PlatformNode`.
- **`ITableItemProvider`**:
  - `GetColumnHeaderItems()` -> `SAFEARRAY` containing the ancestor grid's `Role::ColumnHeader` whose `column_index() == self.column_index()`.
  - `GetRowHeaderItems()` -> `SAFEARRAY` containing the parent `Role::Row`'s `Role::RowHeader`, if any.
- **`ISelectionProvider`** (on `Grid`, `Table`, `TreeGrid`, `ListBox`, `TabList`, `RadioGroup`, `Tree`):
  - `GetSelection()` -> `SAFEARRAY` of all materialized descendant selectable nodes where `is_selected() == Some(true)` (for `DataGrid`, selected `Cell`s; for `ListView`/`ListBox`/`Tree`/`TabList`, selected `Row`/`ListItem`/`ListBoxOption`/`TreeItem`/`Tab`).
  - `CanSelectMultiple()` -> `node.is_multiselectable()` (add `a11y-multiselectable` attr in `host-scene` -> `ak_node.set_multiselectable()`).
  - `IsSelectionRequired()` -> `false` for `Grid`/`ListView`/`Tree`, `true` for `TabList`/`RadioGroup`.
- **`ISelectionItemProvider`** (on `Cell`, `Row`, `ListItem`, `ListBoxOption`, `TreeItem`, `Tab`, `RadioButton`):
  - `IsSelected()` -> `node.is_selected().unwrap_or(false)`.
  - `SelectionContainer()` -> nearest ancestor container supporting `ISelectionProvider`.
  - `Select()` -> dispatches `Action::Click` / `Action::Select` (new `SceneAction::Select { node }`).
  - `AddToSelection()` -> dispatches `SceneAction::AddToSelection { node }`.
  - `RemoveFromSelection()` -> dispatches `SceneAction::RemoveFromSelection { node }`.
  - Note: `accesskit::Action` already includes `Action::Click`; for `AddToSelection` / `RemoveFromSelection` we use `Action::CustomAction` (with well-known custom action IDs `CUSTOM_ACTION_SELECT = 1`, `CUSTOM_ACTION_ADD_TO_SELECTION = 2`, `CUSTOM_ACTION_REMOVE_FROM_SELECTION = 3`, `CUSTOM_ACTION_REALIZE_ROW = 4`) so `accesskit 0.25.2`'s public enum requires **zero breaking changes**!

#### B. Host `DataGridWidget` & `ListViewWidget` Projection Fixes (`host/src/scene/collections.rs` & `host/src/scene/mod.rs`)
1. **Stable Keyed `NodeId` & `RuntimeId` Allocation (fixes `Probe.cs` L601-610)**:
   - Replace positional `SLOT_ROW_BASE + (row_idx as u64) * SLOT_ROW_STRIDE` (`collections.rs` L5489) with a per-widget stable slot registry `row_key_slots: HashMap<String, u32>` + monotonic `next_row_slot: u32`.
   - When `row.key` (e.g. `"paper"`, `"labels"`) is first seen, assign `slot = next_row_slot; next_row_slot += 1;`. Keep `slot` across sorts, reversals, and filter re-orders!
   - When a row leaves the mounted `self.rows` slice (retired after filter/page change), remove its `NodeId` from `Scene` AND never reuse its `slot` number (monotonic allocation guarantees retired COM providers always fail `tree.state().node_by_id(id)` and return `UIA_E_ELEMENTNOTAVAILABLE` `0x80040201`).
   - Emit `a11y-stable-key` on rows/cells so `RuntimeId = [UiaAppendRuntimeId, hwnd_token, stable_slot_id]` stays invariant across sort/reversal moves.
2. **Row & Cell Naming, Validation, and Inline Editor Continuity (fixes `Probe.cs` L534, L565, L580-586)**:
   - Set `a11y-name` on `DataGridWidget` `row_id` (L5510) to the first non-empty cell's committed value (e.g. `"Labels"`, `"Paper"`), falling back to `format!("Row {}", row_idx + 1)`.
   - Set `a11y-multiselectable="true"` on `DataGridWidget` container (L5231) when range/multi-cell selection is enabled.
   - Set `focusable="true"` on materialized `DataGridWidget` `cell_id`s (or route `SceneAction::Focus` on `GridCell` to focus `cell_id` while forwarding grid keyboard navigation keys from focused `cell_id` to `DataGridWidget`!). This guarantees `sameCell.SetFocus()` sets `HasKeyboardFocus == true` on the exact cell (`Probe.cs` L557-558) and `PostKey(grid, VK_F2)` opens the inline editor as a child of `sameCell` (`Probe.cs` L559-579).
   - Set inline editor `editor_id` (L5693):
     - `a11y-name` = `col_heading` (e.g. `"Counted"`, matching `Probe.cs` L565) with fallback `cell_a11y_name`.
     - `a11y-description` = `&cell.feedback` (exposing `"whole number"` on the editor's `HelpText`, matching `Probe.cs` L580-581).
     - `a11y-invalid` = `"true"` when `!cell.feedback.is_empty()`.
     - Keep `cell_id`'s `a11y-value-text` bound to the **committed** `&cell.value` while `editor_id`'s `value` carries the uncommitted `draft` (`Probe.cs` L584-586).
     - On `Escape` cancel, close editor and return scene focus directly to `cell_id` (`Probe.cs` L587-589).
3. **Multi-Cell Selection Action Routing (`host/src/scene/mod.rs` L4122-4154)**:
   - Handle `"select"`, `"add-to-selection"`, and `"remove-from-selection"` payloads on `CollectionTarget::GridCell`, calling `dg.handle_a11y_select(row_index, col_index, mode, scene, collection_targets)` so `paperSelection.Select()` and `labelsSelection.AddToSelection()` extend the selection cleanly (`Probe.cs` L542-546, L590-595).

### 4.3 Gap 3: `UIA_HeaderItemControlTypeId` (`starter`, `workers`, `fluent`)

- **In `host/third_party/accesskit_windows/src/node.rs`**:
  - Map `Role::ColumnHeader` -> `UIA_HeaderItemControlTypeId` (`50035`) (currently `UIA_DataItemControlTypeId` `50029` in `0.35.3`).
  - Map `Role::RowHeader` -> `UIA_HeaderItemControlTypeId` (`50035`).
  - Map `Role::Header` -> `UIA_HeaderControlTypeId` (`50034`).
  - Expose `SortDirection` on `Role::ColumnHeader` via `UIA_ItemStatusPropertyId` (`"ascending"` / `"descending"`, complementing `a11y-description` / `HelpText` for Narrator/NVDA sort announcements).
- **In `host/src/scene/collections.rs` (L1622, L5292)**:
  - Set `a11y-role="header"` (new `A11yRole::Header` -> `accesskit::Role::Header` -> `UIA_HeaderControlTypeId`) on the `header_id` container bar of both `ListViewWidget` and `DataGridWidget` so Accessibility Insights sees a spec-compliant `Table`/`DataGrid` -> `Header` -> `HeaderItem` hierarchy.

### 4.4 Gap 4: Expand/Collapse End-to-End & Multi-Column `TreeGrid`

#### A. Closing All Expand/Collapse Routing Gaps
1. **`ComboBox` (`host/src/scene/mod.rs::handle_choice_scene_event`, L3794-3915)**:
   - Add `SceneEvent::A11yAction { payload, .. }` arm:
     - On `ChoiceTarget::ComboHeader { owner }`:
       - `"expand"` -> if `!widget.disabled && !widget.popup_open`, focus `ctrl` and call `self.open_combo_popup(owner)`.
       - `"collapse"` -> if `widget.popup_open`, call `self.close_combo_popup(true)` (restoring focus to `ctrl`).
       - `"click"` -> toggle popup if not already handled by `SceneEvent::Click`.
     - On `ChoiceTarget::ListRow { owner, index }`:
       - `"select"` | `"click"` -> select option `index` and emit `"select"` wire event.
2. **`FluentOverlays.roc` (`menu_button` L2362, `submenu` L2078) & `FluentPickers.roc` (`date_picker` / `time_picker` L2521)**:
   - Wire `on_a11y_action: Handle(on_a11y)` on every trigger emitting `a11y-expanded`:
     - `Ok(Expand)` -> set `open = Bool.True` (if enabled),
     - `Ok(Collapse)` -> set `open = Bool.False` (if enabled),
     - `Ok(Click)` -> toggle `open`.
3. **`platform/Primitive.roc` (L329, L397, L2057)**:
   - Extend `A11yActionKind` to `[Click, Focus, SetValue, Increment, Decrement, Expand, Collapse, Select, AddToSelection, RemoveFromSelection]`.
   - Extend `A11yActionEvent` and `decode_a11y_action` with `Select`, `AddToSelection`, `RemoveFromSelection` (wire payloads `"select"`, `"add-to-selection"`, `"remove-from-selection"`).
4. **Leaf Node vs. Expandable Semantics (`accesskit_windows`)**:
   - Ensure `IExpandCollapseProvider` is exposed on `Role::TreeItem` and `TreeGrid` `Role::Row` ONLY when `is_expanded().is_some()`, OR when `Role::TreeItem` has no children report `ExpandCollapseState_LeafNode` (`3`) instead of omitting/misreporting `Collapsed`.
   - When `is_expanded()` flips between `Some(false)` and `Some(true)`, confirm `accesskit_windows` raises `UIA_ExpandCollapseExpandCollapseStatePropertyId` change events.

#### B. Multi-Column `TreeGrid` Support
- **Schema (`host-scene`, `host-a11y`, `Primitive.roc`)**:
  - Add `A11yRole::TreeGrid` (`a11y-role="tree-grid"`) mapped to `accesskit::Role::TreeGrid` -> `UIA_DataGridControlTypeId` (`50028`) with `IGridProvider` + `ITableProvider` + `ISelectionProvider`.
- **`DataGridWidget` hierarchical projection (`host/src/scene/collections.rs`)**:
  - Support optional row attributes `row-depth` (`usize`, 0-based), `row-has-children` (`bool`), and `row-expanded` (`bool`) on `ui-grid-row`.
  - When any row declares `row-depth > 0` or `row-has-children="true"`:
    - Container sets `a11y-role="tree-grid"`.
    - Each row `row_id` sets `a11y-role="row"`, `a11y-level=&(row.depth + 1).to_string()`, and (if `row.has_children`) `a11y-expanded` (`"true"`/`"false"`).
    - Column 0 renders the Fluent 2 disclosure chevron (`CollectionTarget::GridRowChevron { owner, row_index }`), indented by `row.depth * 16.0` DIPs.
    - Keyboard navigation on a `TreeGrid` row follows WAI-ARIA APG: `Right` on collapsed branch expands it; `Right` on expanded branch moves to column 1; `Left` on column 0 of expanded branch collapses it; `Left` on column 0 of collapsed/leaf row moves focus to parent row.
    - UIA `IExpandCollapseProvider::Expand()` / `Collapse()` on `row_id` routes through `SceneEvent::A11yAction` -> `DataGridWidget::handle_a11y_expand_collapse` -> wire `"toggle"` event on `owner_wire_key` with payload `row.key`, matching `TreeViewWidget`'s exact controlled contract.

### 4.5 Gap 5: `ITextProvider` / `ITextRangeProvider` Selection, Caret & Screen-Reader Echo

1. **Decouple `TextSelection` Emission from Caret Blink (`host/crates/host-a11y/src/bridge.rs` L212)**:
   - Remove the `if editor.is_cursor_visible()` guard that drops `TextSelection` whenever the visual cursor is in its blink-off phase or the editor is read-only/unfocused.
   - Always compute `(anchor, focus)` from `edit.selection_endpoints()` (`raw_selection()` for `Plain`, byte-mapped `password_sel` for `Password`) and call `text_input_node.set_text_selection(...)` whenever the editor is focused OR read-only with a non-empty selection (and always emit a collapsed caret at byte 0 on focused empty edits).
2. **Unify Word Boundaries with `IcuWordBreaker` (`host-a11y/src/bridge.rs` L39-125)**:
   - Update `ParleyAccessBridge::build_text_runs` signature to accept `breaker: &dyn WordBreaker`.
   - Compute `word_starts` for every run chunk using `breaker.word_starts(&run_value)` mapped through `char_byte_offsets` (identical to the fallback path in L273-282), replacing `cluster.is_word_boundary()`.
   - In `host/src/scene/a11y.rs`, pass `&IcuWordBreaker` (Windows `icu.dll`); in `host-a11y` unit tests, pass `&DefaultWordBreaker`.
   - Result: UIA `TextRange::MoveEndpointByUnit(TextUnit_Word, ...)` and `ExpandToEnclosingUnit(TextUnit_Word)` match `Ctrl+Left/Right` identically across English, CJK, apostrophes (`don't`), and punctuation.
3. **Preserve Hard Line Breaks & `TextUnit_Line` Boundaries**:
   - In `build_text_runs`, ensure each multiline `\n` boundary resets `prev_run_id = None` (already done per `layout.lines()` iteration) AND preserves the trailing `\n` byte in `run_value` / `char_byte_offsets` so `DocumentRange.GetText(-1)` round-trips exact multiline text (`Todos` `Notes`, `Files` `Contents`) and Narrator/NVDA Up/Down arrow navigation reads one line at a time without concatenating adjacent lines.
4. **`UIA_IsReadOnlyAttributeId` & Password Masking Safety (`accesskit_windows/src/text.rs`)**:
   - In `ITextRangeProvider::GetAttributeValue(UIA_IsReadOnlyAttributeId)`: return `VARIANT::from(self.node().is_read_only())` (fixes `Probe.cs` `Files` L388-389).
   - For `Role::PasswordInput`: enforce `UIA_IsPasswordPropertyId == true`, `TextRun` values contain ONLY `U+2022` bullets (`edit.displayed_text()`), and `GetText()` NEVER reads `TextEditState::secret`.
5. **Single-Character Echo Fidelity (`host/src/scene/mod.rs`)**:
   - Ensure `WM_CHAR`, `WM_KEYDOWN` (arrows, `Home`, `End`, `Backspace`, `Delete`, `Ctrl+Left/Right`), `WM_IME_COMPOSITION` commit, and pointer selection release always call `self.a11y.sync(&mut self.scene, &self.title)` and raise `QueuedEvents` immediately outside borrows so `UIA_Text_TextSelectionChangedEventId` (`20014`) and `UIA_Text_TextChangedEventId` (`20015`) fire synchronously per user gesture.

### 4.6 Gap 6: `UiaRaiseNotificationEvent` & Live-Region Polite/Assertive Announcements

```mermaid
sequenceDiagram
    participant Roc as Roc View / Store
    participant Scene as host-scene (Scene)
    participant A11y as host-a11y (A11yTree)
    participant Ext as host/src/scene/uia_ext.rs
    participant UIA as UIAutomationCore.dll

    Note over Roc,UIA: Path A — Persistent Live Region (Ui.status_text, InfoBar)
    Roc->>Scene: update text on a11y-role="status" a11y-live="polite|assertive"
    Scene->>A11y: diff() updates Role::Status label() = text_content
    A11y->>Ext: TreeUpdate (Live::Polite | Live::Assertive)
    Ext->>UIA: UiaRaiseAutomationEvent(node, UIA_LiveRegionChangedEventId)

    Note over Roc,UIA: Path B — Imperative / Transient Notification (Toast, Validation Error, Worker Done)
    Roc->>Scene: a11y-announce="<seq>|<politeness>|<kind>|<activity>|<text>"
    Scene->>A11y: drain_announcements() -> A11ySidecar.announcements
    A11y->>Ext: A11yAnnouncement { node, seq, politeness, kind, activity_id, text }
    Ext->>UIA: UiaRaiseNotificationEvent(provider, kind, processing, text, activity_id)
```

#### Concrete Changes
1. **Fix `Role::Status` `Name` Propagation (`host/crates/host-a11y/src/tree.rs` L334-336, L389-393)**:
   - When `kind == NodeKind::Text` and `a11y.name.is_none()` and `!text_content.is_empty()`:
     - For `Role::Status` (and `Role::Alert` / `Role::Label`), set `ak_node.set_label(text_content)` (not only `set_value`) so `UIA_NamePropertyId` always exposes the live status string (`Probe.cs` `Http` L460: `item.Current.Name.StartsWith("HTTP 200")`).
2. **Add `Assertive` Politeness to `Ui.status_text` (`platform/FluentLayout.roc` & `platform/Ui.roc`)**:
   - Extend `Announcement : [Quiet, Polite, Assertive]`.
   - Map `Assertive` -> `a11y-live="assertive"` (`UIA_LiveSettingPropertyId = Assertive (2)`).
3. **Pure-Rust Imperative Announcement Channel (`host-scene` + `host-a11y`)**:
   - Add wire attribute `a11y-announce` parsed on any node: format `"<seq>|<politeness>|<kind>|<activity_id>|<display_text>"`:
     - `seq: u64`: monotonic counter; changing `seq` re-triggers even when `display_text` is identical (fixes repeated invalid form submissions!).
     - `politeness`: `polite` -> `NotificationProcessing_MostRecent` (or `CurrentThenMostRecent` for queued worker completions), `assertive` -> `NotificationProcessing_ImportantMostRecent`.
     - `kind`: `action-completed` (`NotificationKind_ActionCompleted`), `action-aborted` (`NotificationKind_ActionAborted`), `item-added` (`NotificationKind_ItemAdded`), `item-removed` (`NotificationKind_ItemRemoved`), `other` (`NotificationKind_Other`).
     - `activity_id`: stable reverse-DNS / control slug (e.g. `"roc.validation.due-date"`, `"roc.toast.save"`, `"roc.worker.reconcile"`).
   - Deduplicate by `(node_id, seq)` in `host-scene` so re-syncing unchanged frames never double-announces.
   - Emit `a11y-announce` automatically from:
     - `Ui.toast` / `FluentOverlays` toast banners (`action-completed` / `other`, `polite` for info/success, `assertive` for error),
     - `FluentControls` / `FluentPickers` form validation transitions (whenever `invalid` becomes `true` or re-validates on Enter with an error message -> `action-aborted`, `assertive`),
     - `Ui.info_bar` when `severity == Error` (`assertive`) or `Warning`/`Success` (`polite`),
     - `Ui.announce` helper signal for async worker completion (e.g. `workers` reconciliation, `files` SHA-256 copy confirmation).
4. **Win32 Emission (`host/src/scene/uia_ext.rs`)**:
   - Resolve `UiaRaiseNotificationEvent` dynamically via `GetModuleHandleW(w!("UIAutomationCore.dll"))` + `GetProcAddress` (cached in `OnceLock`; falls back cleanly to `UiaRaiseAutomationEvent(UIA_LiveRegionChangedEventId)` on pre-1709/Wine hosts without adding any static DLL import!).
   - Obtain the announcing node's `IRawElementProviderSimple` via `adapter.provider_for_node(node_id)` (falling back to `WINDOW_NODE_ID` if the toast already unmounted during the same turn, guaranteeing transient toasts are NEVER dropped!).

### 4.7 Gap 7: Multi-Window & `OverlayBridge` UIA Focus & Tree Continuity

#### A. Fix All Five Real Bugs in `host/src/scene/overlay.rs` & `overlay_bridge.rs`
1. **Re-entrant `WM_GETOBJECT` & Placeholder Promotion (`overlay.rs` L2838-2861)**:
   - Replace `handle_wm_getobject(hwnd, wparam, lparam)` (L2839) with `crate::scene::a11y::handle_wm_getobject_for_hwnd(hwnd, wparam, lparam)`.
   - In `WM_PAINT` (L2854-2861), mirror `window_proc`: check `crate::scene::a11y::is_placeholder(hwnd)` and call `host.sync_a11y()`, raising events outside the borrow.
   - In `overlay_proc` fallback (L2990-3003), when `message == SCENE_A11Y_ACTION` and `host.try_borrow_mut()` returns `Err(_)`, re-post `PostMessageW(hwnd, SCENE_A11Y_ACTION, 0, 0)` instead of dropping the UIA action.
2. **Owner `NodeId` Focus Bookmark & Guaranteed Focus Restoration (`overlay.rs` L1497-1554, L2192-2225)**:
   - Extend `Win32Owner` (and add a unified `FocusBookmark` struct on `OverlayStack` for **both** modal dialogs AND non-modal `Menu` / `Flyout` / `CommandPalette` surfaces):
     ```rust
     struct FocusBookmark {
         owner_hwnd: HWND,
         owner_scene_node: Option<NodeId>,
         owner_focus_index: Option<usize>, // fallback ordinal if opener node was removed
     }
     ```
   - On overlay open (for any `request.focusable == true` overlay): record `owner_hwnd = self.owner`, `owner_scene_node = owner_host.scene().focused()`, and its index in `owner_host.scene().focus_order()`.
   - On overlay dismiss (when `restore_owner_focus == true`, e.g. `Escape`, `CloseRequest`, `Programmatic`, menu item activation; NOT when the user clicked into another app via `Deactivated`):
     1. Re-enable owner (if modal), hide/destroy overlay HWND.
     2. Call `SetFocus(owner_hwnd)`.
     3. Restore `owner_scene_node` if still live & focus-eligible; otherwise focus the nearest surviving eligible control at `owner_focus_index` (satisfying `docs/accessibility.adoc` L84-85!).
     4. Call `owner_host.a11y.force_reannounce_focus(&mut owner_host.scene, &owner_host.title)` (a new helper on `A11yShell` that forces a UIA `UIA_AutomationFocusChangedEventId` on the restored node even if `prev_focus` already equaled that `AkNodeId`!). This eliminates the "Narrator cursor stranded on destroyed popup" bug!
3. **Deterministic Initial Focus Inside Opening Overlays (`overlay_bridge.rs` L921-948)**:
   - Immediately after `host.sync_wire_tree(tree, key)` inside `open_measured`, before `ShowWindow`/`SetFocus(overlay_hwnd)`:
     - Check for a node with `autofocus="true"` (e.g. `CommandPalette` search input, `Dialog` primary input), else call `host.scene_mut().focus_first_eligible()` (for `Menu`, the first enabled `menu-item`; for `Dialog`/`Flyout`, the first focusable control).
     - Sync `host.sync_a11y()` so the initial `TreeUpdate` already has `focus = first_control_ak_id` before UIA receives `WM_SETFOCUS`!
4. **UIA Overlay Lifecycle Events & `UIA_ControllerForPropertyId` (`uia_ext.rs`)**:
   - Raise standard Win32 UIA events outside all `RefCell` borrows:
     - `OverlayKind::Menu`: `UIA_MenuModeStartEventId` (when root menu opens), `UIA_MenuOpenedEventId` (on each menu/submenu root), `UIA_MenuClosedEventId` (on close), `UIA_MenuModeEndEventId` (when last menu closes).
     - `OverlayKind::Dialog`: `UIA_Window_WindowOpenedEventId` on open, `UIA_Window_WindowClosedEventId` on close; expose `IWindowProvider` (`IsModal`, `WindowVisualState_Normal`, `WindowInteractionState_ReadyForUserInteraction`, `Close()`).
     - `OverlayKind::Flyout` / `CommandPalette`: `UIA_Window_WindowOpenedEventId` / `UIA_Window_WindowClosedEventId` (or `UIA_MenuOpenedEventId` when `a11y-role="menu"`).
     - `OverlayKind::Tooltip`: `UIA_ToolTipOpenedEventId` on show, `UIA_ToolTipClosedEventId` on hide; strictly `WS_EX_NOACTIVATE` and non-focusable so `GetFocus()` and Narrator's keyboard focus never move!
   - Populate `UIA_ControllerForPropertyId` (`30104`) on the anchor/opener control in the owner HWND pointing to the live overlay HWND's root `IRawElementProviderSimple` while open (via `ProviderHook::get_property_value`).
5. **`CommandPalette` Focus Trap & Live Result Count**:
   - Model `CommandPalette` as a modal/light-dismiss `OverlayKind::Dialog` with `autofocus="true"` on its `Role::SearchInput` (`a11y-role="search"`), `a11y-role="list-box"` on the filtered command results, `aria-activedescendant`-style `UIA_ActiveElement` / `SelectionItem` focus syncing as `Up`/`Down` moves highlight while keeping keyboard input in the search box, and polite debounced result-count announcements (`"5 commands available"`).

### 4.8 Gap 8: Virtualized 100k-Row `DataGrid` / `ListView` / `TreeView` UIA

```mermaid
flowchart LR
    UIA["UIA Client\n(Narrator / NVDA / Probe.cs)"]
    Grid["Grid / Table / ListView\nPlatformNode\n(RowCount = 100,000)"]
    Live["Materialized ViewportWindow\n(<= 60 live Row nodes\nin AccessKit Tree)"]
    IC["IItemContainerProvider\nFindItemByProperty()\n(O(N) pure Rust scan, <2ms)"]
    VP["VirtualizedItemProvider\nIVirtualizedItemProvider::Realize()\n(IsOffscreen = true,\nstable RuntimeId)"]
    Scroll["SCENE_A11Y_ACTION\nRealizeRow -> ViewportWindow\nscroll_offset_to_reveal()"]

    UIA -->|"FindAll(Descendants)"| Grid
    Grid -->|"Only bounded window!"| Live
    UIA -->|"FindItemByProperty / GetItem(75000, 2)"| Grid
    Grid --> IC
    IC -->|"If in viewport"| Live
    IC -->|"If off-screen"| VP
    UIA -->|"Realize()"| VP
    VP --> Scroll
    Scroll -->|"Materializes row & syncs A11yTree\nwith SAME stable RuntimeId"| Live
```

#### Concrete Specification
1. **Strict Bounded Tree Exposure Invariant**:
   - `A11yTree` NEVER materializes more than `ViewportWindow::materialized_count()` rows (visible rows + `overscan = 4`, capped at `<= 80` rows even on 4K displays) plus column headers and the active focused row (if scrolled off-screen).
   - `UIA_GridRowCountPropertyId` and `UIA_SizeOfSetPropertyId` always report the true logical total (`100_000`), while `IRawElementProviderFragment::Navigate(FirstChild/NextSibling)` enumerates only the bounded window. `FindAll(TreeScope_Descendants)` on a 100k-row grid completes in `< 50 ms`!
2. **Lock-Free Backing Index (`VirtualCollectionSnapshot`)**:
   - `DataGridWidget`, `ListViewWidget`, and `TreeViewWidget` publish a lightweight `Arc<VirtualCollectionSnapshot>` into `UiaSidecarSnapshot` whenever `rows` / `entries` change (incrementally updated via generation counter, NOT cloned on scroll!).
   - Each row entry stores `(row_index: usize, stable_slot: u32, key: String, name: String, cell_values: Vec<String>, selected: bool)`.
3. **`IItemContainerProvider` (`UIA_ItemContainerPatternId` `10019`) in `host/src/scene/uia_ext.rs`**:
   - Implemented on `DataGrid`, `ListView`, and `TreeView` containers via `ProviderHook::get_pattern_provider`.
   - `FindItemByProperty(pStartAfter, propertyId, value)`:
     - Determine `start_idx` from `pStartAfter`'s `RuntimeId` / `row_index` (or `0` if `None`).
     - Support `propertyId == 0` (sequential walk), `UIA_NamePropertyId`, `UIA_AutomationIdPropertyId`, `UIA_ValueValuePropertyId`, and `UIA_SelectionItemIsSelectedPropertyId`.
     - Scan `VirtualCollectionSnapshot` in pure Rust (`< 2 ms` for 100k rows).
     - If matched row is currently materialized in `accesskit_consumer::Tree`, return its live `PlatformNode`.
     - Otherwise, return a lightweight `VirtualizedItemProvider` COM object (`IRawElementProviderSimple` + `IVirtualizedItemProvider`) exposing:
       - `UIA_NamePropertyId` = row/cell name,
       - `UIA_ControlTypePropertyId` = `UIA_DataItemControlTypeId` / `UIA_ListItemControlTypeId` / `UIA_TreeItemControlTypeId`,
       - `UIA_IsOffscreenPropertyId` = `true`,
       - `RuntimeId` = `[UiaAppendRuntimeId, hwnd_token, stable_slot]` (identical to the realized node's `RuntimeId`!).
4. **`IVirtualizedItemProvider::Realize()` (`UIA_VirtualizedItemPatternId` `10020`)**:
   - Posts `CustomAction(CUSTOM_ACTION_REALIZE_ROW)` with `(container_node_id, row_index)` via `QueuedActionHandler` -> `PostMessageW(hwnd, SCENE_A11Y_ACTION, 0, 0)`.
   - On the UI thread, `SceneHost` invokes `ViewportWindow::scroll_offset_to_reveal(row_index, ...)` on the owning `DataGridWidget`/`ListViewWidget`/`TreeViewWidget`, re-projects the viewport, presents if dirty, and syncs `A11yTree`.
   - `Realize()` waits up to `1000 ms` on a per-request `Condvar` (bounded, never deadlocks UI thread because UIA clients call `Realize()` from MTA or another thread; if called re-entrantly on the UI thread, executes synchronously via a guard!) and returns `S_OK` once the row is materialized in `accesskit_consumer::Tree`.
   - Subsequent queries on the same `RuntimeId` resolve directly to the live materialized `PlatformNode`!
5. **`IScrollProvider` (`UIA_ScrollPatternId` `10004`)**:
   - Implemented via `ProviderHook::get_pattern_provider` on `ScrollView`, `DataGrid`, `ListView`, and `TreeView` using `ScrollA11yMetrics` from `A11ySidecar`:
     - `HorizontallyScrollable`, `VerticallyScrollable`, `HorizontalViewSize`, `VerticalViewSize`, `HorizontalScrollPercent`, `VerticalScrollPercent` (`UIA_ScrollPatternNoScroll = -1.0` when axis is not scrollable).
     - `SetScrollPercent(h_pct, v_pct)` and `Scroll(h_amount, v_amount)` post `SceneAction::ScrollToPercent` / `SceneAction::ScrollByAmount` onto the UI thread.

---

## 5. Complete Probe & CI Gate Design

### 5.1 Separating Headless COM Assertions from Interactive Foreground Assertions

To make UIA verification a **100%-passing, zero-flake CI gate** on both `windows-latest` (x64) and hosted ARM64 runners — as well as on developer machines over SSH or with locked desktops — we split `tests/accessibility/Probe.cs` and `tests/accessibility/run.ps1` into two explicit tiers:

```mermaid
flowchart TD
    Run["tests/accessibility/run.ps1\n-Mode Headless | Full | Auto"]
    CheckDesktop{"Desktop interactive\n& unlocked?\n(OpenInputDesktop +\nSessionId > 0)"}
    Prep["Hardened Desktop Prep\n(Filter UAC_InputIndicatorOverlayWnd,\nWWAHost, StartMenu, SearchHost)"]
    T1["Tier 1: Headless COM IUIAutomation5\n- Zero SetForegroundWindow\n- Zero FocusedElement polling\n- Zero SendInput\n- Pure ElementFromHandle(hwnd) + Patterns + Events"]
    T2["Tier 2: Interactive Foreground Focus\n- AllowSetForegroundWindow + bounded retry\n- OS HasKeyboardFocus & FocusedElement checks\n- F2 inline edit, Escape popup focus restore,\n  non-stealing HTTP live-region focus check"]
    Gate["PR CI Gate (Every PR: x64 + ARM64)\nRuns Tier 1 across all 10 examples + 100k grid"]
    Release["Release / Interactive Gate\nRuns Tier 1 + Tier 2 + FreshStarter"]

    Run --> CheckDesktop
    CheckDesktop -->|"Headless / Locked"| T1
    CheckDesktop -->|"Full / Interactive"| Prep --> T1 --> T2
    T1 --> Gate
    T2 --> Release
```

#### Key Hardening Fixes in `Probe.cs` & `run.ps1`
1. **COM `IUIAutomation5` Interop Inside `Probe.cs` (Zero NuGet Dependencies)**:
   - Add minimal `[ComImport]` declarations in `Probe.cs` for `CUIAutomation8` (`CLSID {E22AD333-B25F-460C-83D0-0581107395C9}`), `IUIAutomation5`, `IUIAutomationElement`, `IUIAutomationNotificationEventHandler`, `IUIAutomationItemContainerPattern`, `IUIAutomationVirtualizedItemPattern`, `IUIAutomationGridPattern`, `IUIAutomationTableItemPattern`, and `IUIAutomationScrollPattern`.
   - Enables direct verification of `UiaRaiseNotificationEvent` (`NotificationEvent`), `ItemContainer`, `VirtualizedItem`, `ControllerFor`, and `LabeledBy` using standard `powershell.exe -Mta` + `Add-Type` with zero external packages.
2. **Bulletproof `FindMainWindow` Against Windows 11 Overlays**:
   - Keep existing `WS_EX_NOACTIVATE | WS_EX_TOOLWINDOW` and `GW_OWNER == 0` filtering (`Probe.cs` L144-165).
   - Add class-name exclusion (`GetClassNameW`) for known Windows 11 shell/overlay windows: `UAC_InputIndicatorOverlayWnd`, `IME`, `MSCTFIME UI`, `CiceroUIWndFrame`, `ApplicationFrameWindow`.
   - Assert `element.Current.FrameworkId == "AccessKit"` (with retry up to 5s while `Placeholder` promotes to `Active`) so a broken Win32 proxy fallback fails immediately with a clear diagnostic instead of a mysterious 5-second element-not-found timeout.
3. **Mode Flag in `tests/accessibility/run.ps1`**:
   - Add `[ValidateSet("Auto", "Headless", "Full")] [string] $Mode = "Auto"`.
   - `Headless`: Runs Tier 1 only; works even when the desktop is locked or another window holds foreground; never fails on `SessionId` desktop focus contention (still requires a window station capable of creating HWNDs, which `windows-latest` GitHub runners provide).
   - `Full`: Runs Tier 1 + Tier 2; verifies `OpenInputDesktop` succeeds, runs overlay dismissal for `WWAHost`/`StartMenuExperienceHost`/`SearchHost` on both x64 and ARM64 hosted runners, and dumps foreground HWND/class/process + UIA tree summary on any failure.
   - `Auto`: Selects `Full` when interactive desktop is unlocked and not locked by `LogonUI`, else `Headless` with an explicit log line (`"Desktop locked or non-interactive; running Tier 1 Headless COM UIA checks"`).
4. **Expanded Example Set in `run.ps1`**:
   - Update `ValidateSet` and default `$Example` list to all 10 examples + virtualized grid fixture:
     `@("counter", "starter", "todos", "files", "http", "workers", "appearance", "progress", "fluent", "graphics", "virtual-grid")`.
   - Update `.github/workflows/ci.yml`:
     - Run **Tier 1 (`-Mode Headless`) automatically on every PR** on `windows-latest` (remove the `inputs.accessibility` opt-in gate for Tier 1!).
     - Keep **Tier 2 (`-Mode Full -FreshStarter`)** on interactive ARM64/x64 validation and release workflows.

### 5.2 Complete Example-by-Example Probe Matrix

| Example / Fixture | Tier 1: Headless COM `IUIAutomation5` Assertions (Mandatory PR Gate) | Tier 2: Interactive Foreground Focus Assertions (`-Mode Full`) |
|---|---|---|
| **`counter`** | `Decrease`, `Reset`, `Increase` (`Button`, `FrameworkId == "AccessKit"`); `Invoke("Increase")` -> `Count: 1` (`Text`). | Tab/Shift+Tab focus traversal across all 3 buttons; Space activates focused button. |
| **`starter`** | `Title` (`Edit`) has `LabeledBy` -> visible `"Title"` label; `ValuePattern.SetValue("Accessibility proof")` raises `ValueProperty` change & preserves `Name == "Title"`; `Status filter` (`ComboBox`, `ExpandCollapse`); `Invoke("Add")`; `Titles` (`Table`/`DataGrid`) exposes `Status` (`HeaderItem`!), `GridPattern` & `TablePattern`; `Accessibility proof` row `SelectionItem.Select()` enables `Mark read`; `Invoke("Mark read")` -> `Mark unread` keeping row selected; `Invoke("Mark unread")` -> `Mark read`. | `FocusControl(title)` sets `HasKeyboardFocus == true`; keyboard navigation through toolbar and report rows. |
| **`todos`** | `New due date` & `New due time` (`Edit`) have `LabeledBy` -> matching visible labels and `HelpText` containing `"Example"`; invalid date `"1900-02-29"` exposes validation `HelpText` AND raises `NotificationEvent` (`ActionAborted`, `ImportantMostRecent`); repeated invalid submit raises a second `NotificationEvent`; valid `"2000-02-29"` enables time field; add 2 tasks via `SetValue` + `Invoke("Add")`; toggle 1 -> `Complete all visible tasks` reports `ToggleState.Indeterminate`; `Notes` dialog exposes `Document`/`Edit` with `TextPattern` & `IsModal == true`. | `FocusControl` + `Enter`/`Escape` civil validation round-trip; `Choose date` popup opens via `Enter`, closes via `Escape`, restores `HasKeyboardFocus == true` to `Choose date`; `Notes` dialog `Cancel` restores `HasKeyboardFocus == true` to `Notes for Accessibility task`. |
| **`files`** | `Picked files` (`List`/`ListBox`); `Text` radio enabled, `Hex` radio disabled & `!IsKeyboardFocusable`; `File details` (`Tab`), `Select("Fingerprint")` -> `Copy SHA-256` disabled; `A document in a folder` (`Image`, `IsControlElement && IsContentElement && !IsKeyboardFocusable`); open fixture `hello.txt` -> `Contents` `TextPattern.DocumentRange` contains `"from a fixture"` AND `IsReadOnlyAttribute == true`; toggle `Group by file type` -> `Tree` -> `.txt (1)` (`TreeItem`, `ExpandCollapse`) `Collapse()`/`Expand()` reveals child `hello.txt` (`TreeItem`). | Native file picker dialog interaction + focus restoration; keyboard arrow navigation on comparison slider (`RangeValue`). |
| **`http`** | `URL` (`Edit`) `SetValue(loopback)`; subscribe `LiveRegionChangedEvent`; `Invoke("Fetch")` -> pending `"Fetching..."` live-region event (exact `Name` check), `Request progress` visible (`!IsOffscreen`), completion `"HTTP 200..."` live-region event fires **exactly once**. | `FocusControl(url)` before `Fetch`; assert `AutomationElement.FocusedElement` remains on `url` before and after HTTP completion (no focus steal!). |
| **`workers`** | `Stock counts` (`DataGrid`) exposes `GridPattern` (`RowCount > 0`, `ColumnCount == 3`), `TablePattern` (`GetColumnHeaders()` returns `HeaderItem`s `Item`, `Expected`, `Counted`), `SelectionPattern` (`CanSelectMultiple == true`); `Grid.GetItem(0, 2)` exposes `Value == "4"`, `!IsReadOnly`, `TableItem.GetColumnHeaderItems()` contains `"Counted"`, `GridItem.Row == 0, Column == 2`; `(0, 1)` `Expected` is `IsReadOnly`; `(1, 2)` parent row has `Name == "Labels"` & `GridItem.Row == 1`; `Select()` & `AddToSelection()` select both cells; `SetValue("7")` commits; `SetValue("-2")` exposes `"whole number"` `HelpText`, raises `NotificationEvent`, keeps committed `"7"` & identical `RuntimeId`; `Invoke("Reverse order")` moves `Labels` to row `2` preserving BOTH `labelsCellId` AND `labelsRowId` `RuntimeId`s; retired `Paper` cell raises `ElementNotAvailableException`. | `sameCell.SetFocus()` -> `FocusedElement == sameCell`; `F2` opens inline `Edit` named `"Counted"` parented under `sameCell` with `TextPattern` draft `"7"` and `"whole number"` `HelpText`; `SetValue(editor, "9")` keeps cell value `"7"`; `Escape` cancels draft and restores `FocusedElement == sameCell`. |
| **`appearance`** | `Dark` (`RadioButton`) `SelectionItem.Select()`; `Theme` (`ComboBox`) `IsEnabled` + `ExpandCollapse.Expand()`/`Collapse()` opens & closes popup; `Accent hue` (`Slider`) disabled before `Custom accent`; `Accent title bar` & `Custom palette` (`CheckBox`/`ToggleSwitch`) `TogglePattern.Toggle()`; `Notifications` (`CheckBox`); `Sample pages` (`Tab`) -> `Components` (`TabItem`, plain label without badge text). | `FocusControl` + `Space` toggles switches back cleanly. |
| **`progress`** | `Transfer progress` (`ProgressBar`), `RangeValue.IsReadOnly == true`, `(Value - Min) / (Max - Min) == 0.25`. | N/A (read-only indicator). |
| **`fluent`** | `Expander` (`ExpandCollapse` `Collapse()`/`Expand()`); `DataGrid` (`Grid`/`Table`/`HeaderItem`); `TreeView` (`TreeItem` nesting & `ExpandCollapse`); `MenuButton` (`Expand()` raises `MenuOpened`, `ControllerFor` points to menu HWND, `Collapse()` raises `MenuClosed`); `ContentDialog` (`WindowOpened`, `IsModal == true`, `WindowPattern.Close()`); `InfoBar` / `Toast` (`NotificationEvent` + `LiveRegionChanged`); `SearchBox` (`LabeledBy`); `Slider` / `RangeSlider` (`RangeValue`). | Open `MenuButton` via `Enter`, arrow through items, `Escape` restores `HasKeyboardFocus` to opener; open `ContentDialog`, Tab traps inside dialog, `Escape` restores `HasKeyboardFocus` to opener button. |
| **`graphics`** | Canvas (`GraphicsDocument` when focusable, `Image` when read-only); labelled layer (`GraphicsObject`, `LocalizedControlType == "layer"`); virtual `GraphicsSymbol` marks expose `PositionInSet` / `SizeOfSet` and respond to `Invoke` / `Focus`; high-density time-series layer (12,000 samples) exposes bounded mark count + summary `HelpText` without hanging UIA. | Tab into canvas, arrow-key walk marks verifying `FocusedElement` updates across `GraphicsSymbol` nodes. |
| **`virtual-grid`** *(new 100k-row fixture)* | `Grid.RowCount == 100_000`, `ColumnCount == 4`; `FindAll(TreeScope.Descendants)` completes in `< 250 ms` and returns `<= 80` rows; `ScrollPattern.VerticallyScrollable == true`; `ItemContainer.FindItemByProperty(Name, "Row 75000")` completes in `< 50 ms`, returns `VirtualizedItem` with `IsOffscreen == true`; `Realize()` brings row `75,000` into view and `Grid.GetItem(75000, 1)` returns live cell with identical `RuntimeId`. | `SetFocus` on realized row `75,000` cell, arrow down to `75,001`, verify `FocusedElement` tracks smoothly. |

### 5.3 Manual Screen Reader Certification Checklist (`0.4.0` Release Sign-Off)

Execute on **Windows 11 24H2+ (x64 & ARM64)** across **Narrator**, **NVDA 2024+**, and **JAWS 2024+**, plus **Accessibility Insights for Windows (FastPass)**. Record OS build, screen reader version, DPI (100% / 150% / 200%), Text Size (100% / 150%), and High Contrast theme (Aquatic / Desert).

- [ ] **1. Accessibility Insights FastPass (Automated Checks + Tab Stops)**
  - Zero errors on `starter`, `todos`, `files`, `workers`, `appearance`, `fluent`, `graphics`.
  - Every `TextField`/`TextArea`/`SearchBox`/`DatePicker`/`TimePicker` shows `LabeledBy` pointing to its visible label in Live Inspect.
  - Every `ListView`/`DataGrid` column header reports `ControlType: HeaderItem` inside `Header`.
- [ ] **2. Narrator (Win+Ctrl+Enter — Scan Mode Off & On)**
  - `starter`: Tab to `Title`, hear `"Title, edit"`; type `"Dune"`, hear character echo; Tab to `Status filter`, `Alt+Down` opens popup and announces items; add item, navigate `Titles` table with `Ctrl+Alt+Arrow` (table navigation announces column header `"Status"` + cell value).
  - `todos`: Enter `"1900-02-29"` + `Enter`, hear `"Enter a valid date."` immediately; press `Enter` a second time, confirm error is re-announced; open `Choose date` (`Enter`), navigate calendar, press `Escape`, confirm Narrator immediately announces `"Choose date, button"` (cursor NOT lost!). Open `Notes`, type 2 lines, arrow Up/Down and `Ctrl+Left/Right` confirming exact character, word, and line echo.
  - `workers`: Navigate `Stock counts` grid with arrows and `Ctrl+Alt+Arrows`; hear column name (`"Counted"`), row name (`"Paper"`), and value (`"4"`). Press `F2`, hear `"Counted, edit, 4"`; enter `"-2"` + `Enter`, hear `"whole number"` error while committed value remains `"4"`.
  - `fluent`: Open `MenuButton` (`Enter`), hear menu opened + first item; press `Escape`, confirm focus returns to `MenuButton`. Open `ContentDialog`, Tab loops inside dialog, `Escape` restores focus to opener. Hover/focus a button with tooltip, confirm tooltip announces without stealing focus. Trigger `Toast` / `InfoBar`, confirm polite/assertive announcement without moving focus.
  - `graphics`: Tab into Node Graph canvas, press Right/Left arrows, confirm Narrator announces each stage mark with `"X of Y"`.
- [ ] **3. NVDA 2024+ (Focus Mode & Object Navigation)**
  - Repeat `starter`, `todos`, `workers`, `files`, `http`, `fluent` checks above.
  - Verify `files` read-only `Contents` preview speaks `"read only"` and supports word/line reading (`Ctrl+Right`, `Down`).
  - Verify `http` completion announces `"HTTP 200..."` once without moving focus from `URL`.
  - Verify `virtual-grid` (100k rows) opens instantly with zero NVDA freeze and speaks row/column coordinates accurately after `PageDown` / `Ctrl+End`.
- [ ] **4. JAWS 2024+ (PC Cursor & Table Layer `Insert+Space, T`)**
  - Verify `workers` `DataGrid` and `starter` `ListView` support JAWS Table Layer navigation (`Arrow` keys read column headers automatically via `ITableItemProvider::GetColumnHeaderItems`).
  - Verify `todos` validation errors and `fluent` toasts speak via `UiaRaiseNotificationEvent`.
  - Verify `fluent` password field speaks `"star"` / `"bullet"` only (zero secret leakage!).
- [ ] **5. Display & High Contrast Matrix**
  - Repeat `starter` + `fluent` at **150% DPI**, **150% Windows Text Size**, and **High Contrast Aquatic**, verifying UIA bounding rectangles align accurately with rendered controls (checked visually via Accessibility Insights highlight box!).

### 5.4 Examples Suite Upgrades & Fixture Discipline (Zero New Example Apps)

In keeping with the **Examples Suite Stewardship Policy**, this proposal adds **zero new directories under `examples/`**:

- **Live UIA Probe Coverage Across Existing Examples:** `tests/accessibility/run.ps1` and `tests/accessibility/Probe.cs` exercise all 9 existing showcase examples (`counter`, `starter`, `todos`, `files`, `http`, `workers`, `appearance`, `fluent`, `graphics`) alongside the 2 internal test fixtures (`tests/accessibility/progress/` and `tests/accessibility/virtual-grid/` — 11 targets total). The 100k-row `virtual-grid` stress harness remains strictly an internal fixture under `tests/accessibility/virtual-grid/` so `examples/` stays focused on realistic user applications.
- **Targeted Accessibility Upgrades Applied Directly to Existing Showcase Examples:**
  - **`examples/todos`** (`src/main.roc`): wire `Assertive` `Ui.announce` / `a11y-announce` on date/form validation errors (`"Enter a valid date."`, invalid draft feedback) so repeated invalid submissions re-announce immediately in Narrator, NVDA, and JAWS.
  - **`examples/workers`** (`src/main.roc`): wire `Assertive` `Ui.status_text` / `Ui.announce` for failed recount and paste errors (`cells.status`) alongside `DataGrid` header/cell `TableItem` navigation and `F2` inline editor `a11y-name`/`a11y-invalid`.
  - **`examples/fluent`** (`src/main.roc`): wire `Ui.announce` (`Polite` for theme/toast notifications on `status_overlays_page`, `Assertive` for critical validation alerts), `UIA_ControllerForPropertyId` on `MenuButton` / `DatePicker` / `TimePicker`, and focus restoration on `ContentDialog` and `MenuButton` dismiss.
  - **`examples/files`** (`src/main.roc`): expose `TreeGrid` row depth and expand/collapse patterns on the grouped `"Picked files"` queue and read-only `UIA_IsReadOnlyAttributeId` on the `"Contents"` preview.
  - **`examples/http`** (`src/main.roc`): ensure request failures (`cells.error_banner` `InfoBar`) announce `Assertive` while completion summaries (`cells.status`) announce `Polite` once without stealing keyboard focus from the `"URL"` field.

---

## 6. Phased Implementation Breakdown

Each phase is independently testable, lands cleanly without breaking existing tests, and has zero open design questions.

### Phase 1: Pure Core Extensions (`host-scene`, `host-a11y`, `platform/Primitive.roc`)
**Files to edit/create:**
- `host/crates/host-scene/src/types.rs` & `attrs.rs`:
  - Add `A11yRole::{Header, TreeGrid, RowHeader}` (`"header"`, `"tree-grid"`, `"row-header"`).
  - Add `A11yProps::{multiselectable: bool, stable_key: Option<String>, row_span: Option<usize>, col_span: Option<usize>}` (`a11y-multiselectable`, `a11y-stable-key`, `a11y-row-span`, `a11y-col-span`).
  - Add `A11yAnnouncement` struct + `a11y-announce` parser + `Scene::drain_announcements()` (deduplicated by `(NodeId, seq)`).
  - Add `A11yActions::{expand, collapse, select, add_to_selection, remove_from_selection}`.
- `host/crates/host-a11y/src/{lib.rs, sidecar.rs, tree.rs, bridge.rs}`:
  - Create `sidecar.rs`: `A11ySidecar`, `ScrollA11yMetrics`, `VirtualCollectionSnapshot`, `VirtualRowEntry`, custom action constants (`CUSTOM_ACTION_SELECT = 1`, `CUSTOM_ACTION_ADD_TO_SELECTION = 2`, `CUSTOM_ACTION_REMOVE_FROM_SELECTION = 3`, `CUSTOM_ACTION_REALIZE_ROW = 4`).
  - Update `tree.rs`:
    - `diff_with_sidecar(&mut self, scene, window_title, breaker: &dyn WordBreaker)`.
    - Map `A11yRole::{Header, TreeGrid, RowHeader}` -> `accesskit::Role::{Header, TreeGrid, RowHeader}`.
    - Set `ak_node.set_label(text_content)` for `NodeKind::Text` with `Role::Status | Role::Label` when `a11y.name.is_none()`.
    - Scope `a11y-labelled-by` resolution to nearest ancestor before global fallback.
    - Translate custom actions into `SceneAction::{Select, AddToSelection, RemoveFromSelection, RealizeRow, ScrollToPercent}`.
  - Update `bridge.rs`:
    - Pass `breaker: &dyn WordBreaker` into `build_text_runs` and compute `word_starts` via `breaker.word_starts`.
    - Remove `editor.is_cursor_visible()` gate on `set_text_selection`.
    - Preserve hard `\n` line boundaries cleanly.
- `platform/Primitive.roc`:
  - Extend `Role` (`Header`, `TreeGrid`, `RowHeader`), `A11yActionKind`, `A11yActionEvent`, and `decode_a11y_action`.
- **Tests:** Extend `host/crates/host-a11y/tests/a11y_tests.rs` and `host/crates/host-scene` unit/proptest suites (pure Rust, runs on all OSes).

### Phase 2: Patched `accesskit_windows 0.35.3` + `ProviderHook` Seam
**Files to create/edit:**
- `host/third_party/accesskit_windows/` (seeded from `accesskit_windows 0.35.3` source, Apache-2.0/MIT license & `PATCHES.md` documenting each upstreamable diff).
- `host/Cargo.toml`: add `[patch.crates-io] accesskit_windows = { path = "third_party/accesskit_windows" }`.
- Implement in `host/third_party/accesskit_windows/src/`:
  - `hook.rs`: `ProviderHook` trait + `Adapter::new_with_hook` + `Adapter::provider_for_node`.
  - `node.rs`:
    - `UIA_LabeledByPropertyId` (`VT_UNKNOWN` -> `IRawElementProviderSimple`).
    - `Role::ColumnHeader` / `Role::RowHeader` -> `UIA_HeaderItemControlTypeId`, `Role::Header` -> `UIA_HeaderControlTypeId`.
    - `IGridProvider`, `ITableProvider`, `IGridItemProvider`, `ITableItemProvider`.
    - `ISelectionProvider` (`GetSelection`, `CanSelectMultiple`, `IsSelectionRequired`) + `ISelectionItemProvider::{AddToSelection, RemoveFromSelection, SelectionContainer}`.
    - `IExpandCollapseProvider` leaf-node reporting (`ExpandCollapseState_LeafNode`).
    - `ProviderHook` delegation in `GetPropertyValue`, `GetPatternProvider`, `GetRuntimeId`, and `IGridProvider::GetItem`.
  - `text.rs`: `UIA_IsReadOnlyAttributeId` honoring `node.is_read_only()` + password masking guard.
- **Tests:** Live COM `IUIAutomation` integration tests in `host/src/scene/a11y.rs` verifying `LabeledBy`, `HeaderItem`, `Grid`/`Table`/`GridItem`/`TableItem`, `Selection`, and `IsReadOnlyAttribute` against real `CUIAutomation` (headless `SW_SHOWNOACTIVATE`).

### Phase 3: Host UIA Extension (`host/src/scene/uia_ext.rs`) — Notifications, Virtualization & Scroll
**Files to create/edit:**
- `host/src/scene/uia_ext.rs`:
  - `HostProviderHook` implementing `accesskit_windows::ProviderHook` over `Arc<RwLock<UiaSidecarSnapshot>>`.
  - `raise_notification_event(...)` dynamically resolving `UiaRaiseNotificationEvent` from `UIAutomationCore.dll` with `UIA_LiveRegionChangedEventId` fallback.
  - `ItemContainerProvider` (`IItemContainerProvider::FindItemByProperty`) + `VirtualizedItemProvider` (`IRawElementProviderSimple` + `IVirtualizedItemProvider::Realize()`) with UI-thread realization `Condvar` + re-entrancy guard.
  - `ScrollProvider` (`IScrollProvider`) backed by `ScrollA11yMetrics`.
  - Overlay lifecycle event helpers (`raise_menu_opened`, `raise_menu_closed`, `raise_window_opened`, `raise_window_closed`, `raise_tooltip_opened`, `raise_tooltip_closed`).
- `host/src/scene/a11y.rs`:
  - Wire `A11yShell` to `Adapter::new_with_hook`, pass `&IcuWordBreaker` into `A11yTree::diff_with_sidecar`, publish `UiaSidecarSnapshot`, flush `A11yAnnouncement`s outside borrows, and add `force_reannounce_focus()`.
- **Tests:** Live COM `IUIAutomation5` tests in `host/src/scene/a11y.rs` for `NotificationEvent` (including repeated identical strings and unmounted toast fallback), `ItemContainer` + `VirtualizedItem` over a 100k-row `DataGrid` (`< 250 ms` `FindAll`, `< 50 ms` `FindItemByProperty`, `Realize()` preserving `RuntimeId`), and `IScrollProvider`.

### Phase 4: Host Control Projection, Expand/Collapse, `TreeGrid`, & Overlay Continuity
**Files to edit:**
- `host/src/scene/collections.rs`:
  - Key `DataGridWidget` & `ListViewWidget` synthetic row/cell `NodeId`s off stable monotonic `row_key_slots` (`a11y-stable-key`).
  - Set `a11y-role="header"` on header bars, `a11y-name` on `DataGrid` rows, `a11y-multiselectable="true"` on grids, and fix inline editor `a11y-name` / `a11y-description` / `a11y-invalid`.
  - Make `DataGrid` cells focusable (`focusable="true"`) with `F2` -> inline editor and `Escape` -> cell focus restoration.
  - Add multi-cell `handle_a11y_select` (`Select`, `AddToSelection`, `RemoveFromSelection`) and `RealizeRow` scrolling.
  - Add `TreeGrid` row hierarchy (`row-depth`, `row-has-children`, `row-expanded`, disclosure chevron, APG keyboard navigation, `handle_a11y_expand_collapse`).
  - Publish `Arc<VirtualCollectionSnapshot>` for `UiaSidecarSnapshot`.
- `host/src/scene/mod.rs`:
  - Handle `SceneEvent::A11yAction` in `handle_choice_scene_event` (`ComboBox` `expand`/`collapse`, `ListBox` `select`).
  - Route `select` / `add-to-selection` / `remove-from-selection` / `expand` / `collapse` / `realize-row` in `handle_collection_scene_event`.
- `host/src/scene/overlay.rs` & `host/src/scene/overlay_bridge.rs`:
  - Switch `overlay_proc` `WM_GETOBJECT` to `handle_wm_getobject_for_hwnd`, add `is_placeholder` promotion in `WM_PAINT`, and re-post `SCENE_A11Y_ACTION` on busy borrow.
  - Implement `FocusBookmark` (`owner_hwnd`, `owner_scene_node`, `owner_focus_index`) across both modal dialogs and non-modal `Menu`/`Flyout`/`CommandPalette` overlays, calling `force_reannounce_focus()` on dismiss.
  - Set deterministic initial focus (`autofocus` or `focus_first_eligible()`) before showing focusable overlays.
  - Wire `UIA_ControllerForPropertyId` and raise `Menu`/`Window`/`ToolTip` opened/closed UIA events.
- `platform/{FluentControls.roc, FluentLayout.roc, FluentOverlays.roc, FluentPickers.roc, Ui.roc}`:
  - Wire `on_a11y_action` (`Expand`/`Collapse`) on `menu_button`, `submenu`, `date_picker`, `time_picker`.
  - Add `Assertive` announcement level to `Ui.status_text` and emit `a11y-announce` on `Toast`, `InfoBar`, and form validation errors.
- `examples/{todos,workers,fluent,files,http}/src/main.roc`:
  - Apply the targeted `Ui.announce` / `Assertive` status & focus-continuity upgrades in Section 5.4 directly to the existing showcase examples (zero new directories in `examples/`).
- **Tests:** Extend `host/src/scene/collections_tests.rs`, `host/src/scene/overlay_tests.rs`, `host/src/scene/tests.rs`, and live COM tests for overlay open/close focus restoration and `TreeGrid` expand/collapse.

### Phase 5: Probe & CI Gate Upgrade (`tests/accessibility/` & `.github/workflows/ci.yml`)
**Files to edit/create:**
- `tests/accessibility/Probe.cs`:
  - Add COM `IUIAutomation5` interop (`NotificationEvent`, `ItemContainer`, `VirtualizedItem`, `Scroll`, `ControllerFor`).
  - Harden `FindMainWindow` against Windows 11 overlays and assert `FrameworkId == "AccessKit"`.
  - Split every example into Tier 1 (`Headless`) and Tier 2 (`Full`) checks.
  - Add probes for `fluent`, `graphics`, and `virtual-grid` (100k rows).
- `tests/accessibility/virtual-grid/` (internal minimal Roc fixture mounting a 100k-row `Ui.data_grid`, strictly under `tests/accessibility/` — zero bloat in `examples/`).
- `tests/accessibility/run.ps1`:
  - Add `-Mode Auto|Headless|Full`, expand default targets to all 9 showcase examples + internal `progress` and `virtual-grid` fixtures, and run desktop overlay cleanup on both x64 and ARM64 when `-Mode Full`.
- `.github/workflows/ci.yml`:
  - Promote Tier 1 (`tests/accessibility/run.ps1 -Mode Headless`) to an always-on PR CI gate on Windows.
  - Keep Tier 2 (`-Mode Full -FreshStarter`) on interactive ARM64/x64 validation and release pipelines.

### Phase 6: Documentation, Upstream PRs & `0.4.0` Release Certification
**Files to edit:**
- `docs/accessibility.adoc`: Update automated gate commands (`-Mode Headless` vs `-Mode Full`), document `Ui.status_text` `Assertive` / `a11y-announce`, `TreeGrid`, 100k-row virtualization guarantees, and embed the Narrator / NVDA / JAWS sign-off checklist.
- Submit upstream PRs 1–5 to `AccessKit/accesskit` referencing `host/third_party/accesskit_windows/PATCHES.md`.
- Execute the full Section 5.3 manual certification matrix on Windows 11 x64 & ARM64 before tagging `0.4.0`.
