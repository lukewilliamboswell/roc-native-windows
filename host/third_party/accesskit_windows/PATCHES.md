# Patched `accesskit_windows` (`0.35.3`)

This directory contains a targeted local patch of `accesskit_windows 0.35.3`
(upstream: <https://github.com/AccessKit/accesskit>, dual-licensed under
`MIT OR Apache-2.0`), wired via `[patch.crates-io]` in `host/Cargo.toml`.

Every behavioral fix below is structured as a minimal, upstreamable diff so
that once the corresponding upstream PRs land in `accesskit_windows 0.36+`,
this vendored patch can be removed cleanly.

## Upstreamable Patches (PRs 1–5)

### PR 1: Expose `UIA_LabeledByPropertyId` and `UIA_DescribedByPropertyId` (`src/node.rs`)
- Resolves explicit `Node::labelled_by()` targets in `GetPropertyValue(UIA_LabeledByPropertyId)`
  to the first live, non-filtered (`FilterResult::Include`) `PlatformNode` as
  `VARIANT(VT_UNKNOWN -> IRawElementProviderSimple)`, returning `VT_EMPTY` when
  empty or pointing only to hidden/removed nodes.
- Enqueues `UIA_LabeledByPropertyId` property change events when the resolved
  label target changes.
- Resolves explicit `Node::described_by()` targets in
  `GetPropertyValue(UIA_DescribedByPropertyId)` to a `VT_ARRAY | VT_UNKNOWN` of
  live, non-filtered `PlatformNode` providers (returning `VT_EMPTY` when empty)
  and enqueues `UIA_DescribedByPropertyId` property change events when the
  resolved target list changes.

### PR 2: Map Header & HeaderItem Control Types + Sort Status (`src/node.rs`)
- Maps `Role::ColumnHeader` and `Role::RowHeader` to `UIA_HeaderItemControlTypeId` (`50035`)
  instead of `UIA_DataItemControlTypeId` (`50029`).
- Maps `Role::Header` to `UIA_HeaderControlTypeId` (`50034`) instead of
  `UIA_GroupControlTypeId`.
- Exposes `SortDirection::Ascending` / `SortDirection::Descending` on header
  items via `UIA_ItemStatusPropertyId` (`"ascending"` / `"descending"`), unless
  overridden by `ProviderHook`.

### PR 3: Implement Grid & Table UIA Patterns (`src/node.rs`, `src/util.rs`)
- Implements `IGridProvider` and `ITableProvider` on `Role::{Grid, Table, TreeGrid, ListGrid}`:
  - `RowCount` / `ColumnCount` honor explicit logical counts (supporting
    virtualized collections) with materialized fallback.
  - `GetItem(row, column)` validates bounds (`E_INVALIDARG`), searches
    materialized `Cell` / `GridCell` descendants (including spanned cells and
    row-inherited `row_index`), and falls back to
    `ProviderHook::resolve_virtual_grid_cell`.
  - `RowOrColumnMajor` reports `RowOrColumnMajor_RowMajor`.
  - `GetColumnHeaders` / `GetRowHeaders` return sorted header providers without
    crossing nested grid boundaries.
- Implements `IGridItemProvider` and `ITableItemProvider` on
  `Role::{Cell, GridCell, ColumnHeader, RowHeader}`:
  - `Row`, `Column`, `RowSpan`, `ColumnSpan`, `ContainingGrid`.
  - `GetColumnHeaderItems` and `GetRowHeaderItems`.
- Honors editable `Role::{Cell, GridCell}` in `NodeWrapper::is_read_only()`
  (`data().is_read_only() || is_disabled() || !supports_action(Action::SetValue)`),
  so writable grid cells expose `ValuePattern.IsReadOnly == false` while
  read-only cells remain `true`.
- Honors explicit `Node::size_of_set()` before falling back to
  `size_of_set_from_container()` in `NodeWrapper::size_of_set()` so non-list
  collections (such as `Role::GraphicsSymbol` marks under `Role::GraphicsObject`)
  expose their explicit `UIA_SizeOfSetPropertyId`.

### PR 4: Complete Selection & SelectionItem Patterns (`src/node.rs`, `src/adapter.rs`)
- Enables `ISelectionProvider` on `Role::Table` in addition to existing
  selection containers (`Grid`, `TreeGrid`, `ListBox`, `TabList`, `RadioGroup`,
  `Tree`, etc.).
- Reports `IsSelectionRequired == true` for `Role::TabList` and
  `Role::RadioGroup` (in addition to `node.is_required()`).
- Fixes `GetSelection()` and selection change event tracking to collect
  selected `Cell`, `GridCell`, `Row`, `RadioButton`, and standard selectable
  items without descending into nested selection containers.
- Extends `ISelectionItemProvider` to `Role::Cell` and `Role::Row` (when
  `is_selected().is_some()`), fixes `SelectionContainer()` to find `Table`
  containers, and dispatches:
  - `Select()` -> `Action::CustomAction(CUSTOM_ACTION_SELECT = 1)` when the
    node supports `Action::CustomAction`, otherwise preserving `Action::Click`.
  - `AddToSelection()` -> `Action::CustomAction(CUSTOM_ACTION_ADD_TO_SELECTION = 2)`.
  - `RemoveFromSelection()` -> `Action::CustomAction(CUSTOM_ACTION_REMOVE_FROM_SELECTION = 3)`.

### PR 5: Text Read-Only Parity, Password Guard, & Direct Node Provider (`src/text.rs`, `src/node.rs`, `src/adapter.rs`)
- Preserves and tests `ITextRangeProvider::GetAttributeValue(UIA_IsReadOnlyAttributeId)`
  honoring `node.is_read_only()`.
- Adds a defense-in-depth password masking guard in `ITextRangeProvider::GetText`
  and `NodeWrapper::value` for `Role::PasswordInput` so every character is
  always masked as `U+2022` (even for single-character or repeated-character
  secrets), paired with `UIA_IsPasswordPropertyId == true`.
- Adds `Adapter::provider_for_node(&self, id: NodeId) -> Option<IRawElementProviderSimple>`
  for host-side UIA event emission (notifications, overlay lifecycle events).

## Host Extension Seam (`ProviderHook`)

- `src/hook.rs`, `src/context.rs`, `src/adapter.rs`, `src/node.rs`, `src/lib.rs`:
  - Defines and publicly re-exports `ProviderHook` with four extension points:
    `get_property_value`, `get_pattern_provider`, `resolve_virtual_grid_cell`,
    and `stable_runtime_id`.
  - Adds `Adapter::new_with_hook(hwnd, is_window_focused, action_handler, hook)`
    while keeping `Adapter::new` and `SubclassingAdapter` 100% backward-compatible.
  - Invokes hook methods with the internal `RwLock<Tree>` read guard released
    to prevent lock inversion or re-entrancy deadlocks.

## Offline Test Harness Cleanups (`Cargo.toml`, `src/tests/`)

- Removed unused crates.io `dev-dependencies` (`parking_lot`, `scopeguard`,
  `winit`, `raw-window-handle`) from `Cargo.toml` and replaced them with `std`
  and Win32 primitives in `src/tests/mod.rs` and `src/tests/subclassed.rs` so
  `cargo test --locked -p accesskit_windows` runs offline with zero extra
  lockfile entries.
- Added headless COM `IUIAutomation` integration tests in `src/tests/parity.rs`
  covering all five upstreamable patches and the `ProviderHook` seam.
