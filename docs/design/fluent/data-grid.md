# Data grid

WinUI 3 has no `DataGrid`, and the CommunityToolkit/Windows clone has none either (its `components/` folder has no DataGrid or table). The source used here is **WinUI `TableView`** (`Microsoft.UI.Xaml.Controls.Tabular`, marked `[MUX_PREVIEW]`, in `controls/dev/TableView` of microsoft-ui-xaml, shown in WinUI-Gallery as "TableView"). It is a preview control: re-check values when it ships.
The Figma kit was not read for this control. Every value here is *(WinUI TableView …)* unless marked *(derived)*, *(Our rule)* or *(unverified)*.
Token names refer to `tokens.json`. Light and Dark use the same token names.

## 1. Anatomy & geometry (DIPs)

```
┌──────────────┬──────────────┬─────────────────┐  outer border 1, radius 4
│ Name      ↑  │ Size         │ Modified        ┊  header row; ┊ = 8-wide resize gripper
├──────────────┴──────────────┴─────────────────┤  header separator 1
│┌────────────────────────────────────────────┐│  row backplate inset 3 / 2 / 3 / 2, radius 4
││ cell         │ cell         │ cell          ││  vertical gridline 1 at each cell's trailing edge
│└────────────────────────────────────────────┘│
├──────────────────────────────────────────────┤  row gridline 1 (bottom)
```

| Part | Compact | Standard (default) | Comfortable |
|---|---|---|---|
| Row min height | 24 | 32 | 40 |
| Cell padding L/T/R/B | 12 / 2 / 12 / 2 | 12 / 6 / 12 / 6 | 12 / 10 / 12 / 10 |
| Cell text padding (text cells) | 12 / 1 / 12 / 3 | 12 / 5 / 12 / 7 | 12 / 9 / 12 / 11 |
| Header cell padding | same as cell padding | same | same |
| Header text padding | same as cell text padding | same | same |
| Group header min height | 24 | 32 | 40 |
| Group header padding | 4 / 2 / 12 / 2 | 4 / 6 / 12 / 6 | 4 / 10 / 12 / 10 |

The text paddings are asymmetric (1 DIP more at the bottom) to optically centre the 14/20 line box, like Button's 5 / 7.

| Part | Value |
|---|---|
| Cell / header text | 14 DIP, Regular (`TableViewCellFontSize`, `TableViewHeaderFontSize`, `TableViewHeaderFontWeight` Normal) = `typography.ramp.body`. Optional "Strong" header style: Semibold, `text.primary`. |
| Outer border | 1 DIP `stroke.divider.default`, radius 4 (`ControlCornerRadius`). Borderless style: transparent. |
| Header separator | 1 DIP `stroke.divider.default` along the bottom of the header row. |
| Header hover / pressed fill | Fills the header cell. The first header gets radius 4 top-left, the last 4 top-right, a single header 4 / 4 top; inner headers 0. |
| Column width | Default 120 (`c_widthDefault`), min 20, max unbounded. |
| Sort glyph | 16 × 16 box at the cell's trailing edge, inside the header padding, with 4 DIP before it. Glyph: Fluent System Icons "Arrow Sort Up Lines" path, 16 DIP viewport (`SortIndicator.xaml`); Descending = the same path flipped vertically. Unsorted: no glyph. Colour `text.primary` (`SortIndicatorForeground`). |
| Resize gripper | 8 DIP wide hit target, centred on the header's trailing edge, on top of the header (`TableViewResizeGripperWidth`). Cursor `SizeWestEast`. Invisible at rest and hover; while dragging, a 1 DIP `stroke.controlStrong.default` line on the trailing edge (`ResizeGripperSeparatorBrush`). |
| Row gridline | 1 DIP bottom border, `stroke.divider.default` (`TableViewGridLineBrush`). |
| Column gridline | 1 DIP on each cell's trailing edge, `stroke.divider.default`. Suppressed on the last cell when it meets the viewport edge. Header cells carry the same 1 DIP line (`PART_GridLine`). |
| Gridline visibility | All (default), Horizontal, Vertical or None. |
| Row backplate | Inset 3 left/right and 2 top/bottom (`TableViewSelectionIndicatorMargin`), radius 4. |
| Selection indicator | **Not a pill.** A 1 DIP `accent.default` outline drawn on the backplate rect (same 3 / 2 inset, radius 4). |
| Row focus visual | System focus visual on the row chrome, `FocusVisualMargin` 0,−1,0,−1 (1 DIP beyond top and bottom). Cells and headers: margin 0. |
| Hierarchical rows | First column: 16 DIP indent per level (`TableViewRowIndentSize`) plus a 24 wide expander gutter (`TableViewRowExpanderSize`), glyph 12 DIP `U+E76C` collapsed / `U+E70D` expanded (mirrored in RTL). |
| Group header | Expander glyph 12 wide + 4 spacing; key text, then the item count 8 DIP after it at opacity 0.77; 1 DIP bottom border `stroke.divider.default`. |
| Virtualisation | Rows in an `ItemsRepeater` with `VerticalCacheLength` 2.0 (one extra viewport of rows above and below). The header scrolls horizontally with the body. Leading columns can be frozen (`FrozenEdge` Leading). |

## 2. State matrix

### Rows

| State | Backplate fill | Text | Outline |
|---|---|---|---|
| Rest | `subtle.transparent` (banded style: rows with an odd 0-based index use `subtle.tertiary`) | `text.primary` | hidden |
| Hover | `subtle.secondary` | `text.primary` | hidden |
| Pressed | `subtle.tertiary` | `text.primary` | hidden |
| Selected | `subtle.secondary` | `text.primary` | `accent.default` |
| Selected + Hover | `subtle.tertiary` | `text.primary` | `accent.default` |
| Selected + Pressed | `subtle.secondary` | `text.primary` | `accent.default` |
| Disabled | `subtle.transparent` | `text.disabled` | hidden |
| Selected + Disabled | `subtle.secondary` | `text.disabled` | `accent.disabled` |

### Column header

| State | Fill | Text |
|---|---|---|
| Rest | `subtle.transparent` | `text.secondary` |
| Hover (sortable only) | `subtle.transparent` in Light/Dark: the `PointerOver` state sets nothing *(WinUI)*; `subtle.secondary` exists as `TableViewHeaderBackgroundPointerOverBrush` but is only used in high contrast. *(Our rule)*: use `subtle.secondary` so click-to-sort is discoverable. |
| Pressed (sortable, or while drag-reordering) | `subtle.tertiary` | `text.secondary` |
| Disabled | `subtle.transparent` | `text.disabled` |

Headers that cannot sort stay in Rest under hover and press.

### Focus
Keyboard only: outer `stroke.focus.outer` 2 DIP, inner `stroke.focus.inner` 1 DIP, on the row, cell or header that has focus. Combines with any state.

### Transitions

| Change | Animation |
|---|---|
| Row fill and text | Snap (discrete keyframes). |
| Selection outline appears | Opacity 0 → 1 over 83 ms, linear. |
| Sort affordance (`Unsorted` ↔ `UnsortedSortAvailable`) | 83 ms generated transition. |
| Sort direction change | Snap (glyph flip by scale Y −1). |
| Reduced motion | Snap. |

## 3. Interaction & keyboard

Selection modes: None and Single (default). There is no multi-select in TableView. *(Our rule)*: if we offer multi-select, follow `list-view.md` Extended mode.

Focus model (ARIA `treegrid`): the table is **one tab stop**. Tab entry lands on the first actionable header (sortable, resizable or with content), else the body; the next Tab leaves the table. In the body, focus is either on a **row** or, after drilling in, on a **cell**.

| Context | Input | Behaviour |
|---|---|---|
| Header | Left / Right | Previous / next actionable header (RTL mirrored); scrolls the header band. |
| Header | Home / End | First / last actionable header. |
| Header | Down | Enter the body in the same column; selection follows unless Ctrl is held. Up stays in the header band. |
| Header | Enter (key down) / Space (key up) | Sort the column, cycling Ascending → Descending (`SortCycle` default AscendingDescending; other cycles add None). |
| Header | Alt+Left / Alt+Right | Narrow / widen the column by 8 DIP (`c_defaultKeyboardIncrement`); with Shift, 32 (× 4). Announce the new width. |
| Header | Ctrl+Shift+Left / Right | Move the column one position. |
| Header | Escape during a pointer resize | Cancel; restore the starting width. |
| Body, row level | Up / Down | Previous / next row; Single mode selects on focus. Disabled rows are skipped. |
| Body | Ctrl+Up / Ctrl+Down | Move focus without selecting. |
| Body | Home / End | First / last row. |
| Body | Page Up / Page Down | One viewport up / down; the target aligns to the top (Page Up) or bottom (Page Down). |
| Body, row level | Right | Hierarchical row: expand if collapsed, else drill in. Flat row: drill into the first actionable cell. |
| Body, row level | Left | Hierarchical row: collapse if expanded, else focus the parent row. Consumed at the root so focus cannot leave the table. |
| Body, row level | Numpad `*` | Expand the row's whole subtree. |
| Body, cell level | Left / Right | Previous / next cell; Left on the first cell returns to the row. Off-screen columns scroll in steps of 48 DIP. |
| Body, cell level | Up / Down | Same column in the previous / next row. |
| Body | Space | Select the focused row. |
| Body, cell level | Enter | Move focus into the cell's first focusable control (interaction mode). The control then owns the arrow keys. |
| Interaction mode | Escape | Return to grid navigation on that cell (a hosted control such as a ComboBox gets the first Escape). |
| Group header | Left / Right, Enter / Space | Collapse / expand the group. |

**Editing** (the source snapshot exposes no editing API; behaviour from the WinUI-Gallery TableView sample text *(unverified)*):

| Input | Behaviour |
|---|---|
| F2 or double-click on an editable cell | Begin editing (raise BeginningEdit; cancellable). |
| Enter while editing | Commit; focus stays on the cell. |
| Escape while editing | Cancel and restore the old value. |
| Tab / Shift+Tab while editing | *(Our rule)*: commit and move to the next / previous editable cell in reading order. |
| Typing a character on a focused editable cell | *(Our rule)*: begin editing with that character as the new text. |
| Validation error (INotifyDataErrorInfo in the sample) | *(Our rule)*: keep the editor open, show the cell border in `system.critical`, and set UIA HelpText to the message. |

Pointer: clicking a sortable header sorts it; dragging a header reorders the column (Pressed state while dragging); dragging the gripper resizes it, clamped to min/max width, with 0.5 DIP of dead band (`c_dragDeadband`).

## 4. Accessibility (UIA)

| Element | ControlType | Patterns / properties |
|---|---|---|
| Table | `DataGrid` | `Grid`, `Table` (row/column headers, `RowOrColumnMajor` = RowMajor), `Selection` (`CanSelectMultiple` false), `Scroll` (the body scroller), `ItemContainer` (virtualised rows). |
| Column header | `HeaderItem` | `Invoke` when sortable. Expose the sort direction (`ItemStatus` / `HelpText`, *(Our rule)*: "Sorted ascending"), and whether it can be resized or moved in HelpText. Raise a notification after a keyboard resize. |
| Row | `DataItem` | `SelectionItem`, `ScrollItem`, `VirtualizedItem` when not realised, `ExpandCollapse` for hierarchical rows. Group headers are `Group`. |
| Cell | `DataItem` | `GridItem` (Row, Column, RowSpan 1, ColumnSpan 1, ContainingGrid) and `TableItem` (`GetColumnHeaderItems` returns the column header). `VirtualizedItem` when not realised. Name = the cell's text. |

**High contrast:** rows fill `window`, text `windowText`; Hover / Pressed / Selected (and combinations): fill `highlight`, text `highlightText`. Outline: `highlight` on hover / pressed / selected, `buttonText` on selected + hover / pressed; `highlightText` normally and `grayText` when disabled. Disabled text `grayText`. Header: fill `window`, text `windowText`; a sortable header is drawn as a button (fill and border `button`, text `buttonText`, 1 DIP interaction border); hover / pressed: fill and border `highlight`, text `highlightText`. Gridlines, header separator and outer border: `grayText`. Group header: fill `button`, text `buttonText`, count at full opacity. Gripper line while dragging: `highlight`.

## 5. Edge cases

- **Empty table:** the body shows centred empty-state content (`PART_EmptyStatePresenter`); the header row stays visible. With empty-state content shown, Tab entry into the body focuses that content.
- **No actionable headers:** Tab enters the body directly.
- **Header hidden** (`HeadersVisibility` None): focus that would land on a header goes to the body.
- **Frozen leading column:** it does not scroll horizontally; draw its trailing gridline over the scrolled content.
- **Long cell text:** single line with a character ellipsis, constrained to the column width; the full text is the UIA Name and the cell tooltip *(Our rule for the tooltip)*.
- **Column narrower than its padding:** content clips; the column never goes below its MinWidth (20 by default).
- **Selection scrolled out of view:** on re-entry from the header, focus returns to the selected row and brings it back into view rather than moving the selection.
- **Our list columns and cells** (report-style lists): use the header, gripper, sort glyph and gridline rules here, and the row visuals from `list-view.md` (pill) or from this file (outline). Pick one per control and keep it. *(Our rule: report lists keep the ListView pill, grids use the TableView outline.)*

Sources: microsoft-ui-xaml (MIT) `controls/dev/TableView/TableView.xaml`, `controls/dev/TableView/TableView_themeresources.xaml`, `controls/dev/TableView/TableView.idl`, `controls/dev/TableView/TableViewFallbackMetrics.h`, `controls/dev/TableView/TableViewColumn.h`, `controls/dev/TableView/TableViewColumnHeader.cpp`, `controls/dev/TableView/TableViewRow.cpp`, `controls/dev/TableView/TableView_Keyboard.cpp`, `controls/dev/TableView/TableViewAutomationPeer.cpp`, `controls/dev/TableView/TableViewRowAutomationPeer.cpp`, `controls/dev/TableView/TableViewCellAutomationPeer.cpp`, `controls/dev/TableView/TableViewColumnHeaderAutomationPeer.cpp`, `controls/dev/SortIndicator/SortIndicator.xaml`, `controls/dev/SortIndicator/SortIndicator_themeresources.xaml`, `controls/dev/ResizeGripper/ResizeGripper.cpp`, `controls/dev/ResizeGripper/ResizeGripper.h`, `controls/dev/ResizeGripper/ResizeGripper.xaml`, `controls/dev/ResizeGripper/ResizeGripper_themeresources.xaml`; WinUI-Gallery (MIT) `WinUIGallery/Samples/TableView/TableViewPage.xaml`, `WinUIGallery/SampleSupport/Data/ControlInfoData.json`; CommunityToolkit/Windows (MIT) `components/` (checked: no DataGrid).
