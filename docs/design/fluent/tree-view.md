# Tree view

WinUI controls: `TreeView` (a `TreeViewList`, which is a `ListView` underneath) and `TreeViewItem` (its own template, based on `DefaultListViewItemStyle`).
The Figma kit was not read for this control. Every value here is *(WinUI …)* unless marked *(derived)*, *(Our rule)* or *(unverified)*.
Token names refer to `tokens.json`. Light and Dark use the same token names.

## 1. Anatomy & geometry (DIPs)

```
 item box (32 high)
 ┌─────────────────────────────────────────────────────┐
 │ ┌─────────────────────────────────────────────────┐ │ backplate: inset 4 / 2 / 4 / 2, radius 4
 │ ▌[indent 16 × depth][  ›  ][content……………………]    │ │ pill 3 × 16 at the backplate's left edge
 │ └─────────────────────────────────────────────────┘ │
 └─────────────────────────────────────────────────────┘
                         └ chevron column, 40 wide
```

| Part | Value |
|---|---|
| Item height | 32: backplate 28 (3 top padding + 20 content + 5 bottom padding) + 2 + 2 margin *(derived from `TreeViewItemPresenterMargin` 4,2, `TreeViewItemPresenterPadding` 0,3,0,5, `TreeViewItemContentHeight` 20)*. `TreeViewItemMinHeight` is 28. |
| Backplate | Inset 4 left/right, 2 top/bottom. Radius 4 (`ControlCornerRadius`). Border 0 (1 DIP in high contrast). |
| Indentation | 16 × depth (root depth = 0), applied as left padding inside the backplate (`TreeViewItem::UpdateIndentation`). |
| Chevron column | 14 + 12 + 14 = 40 wide (`ExpandCollapseChevron` padding 14,0 around a 12 × 12 glyph box). Leaves keep the column and hide the glyph with opacity 0 (`GlyphOpacity`), so leaf and branch text line up. |
| Chevron glyph | Segoe Fluent Icons, 8 DIP (`GlyphSize`), 2 DIP padding inside the 12 × 12 box, vertically centred. Collapsed `U+E76C` (ChevronRight); expanded `U+E70D` (ChevronDown). |
| Content | Starts at x = 4 + 16 × depth + 40 from the item's left edge *(derived)*. Label `typography.ramp.body`. Min height 20. |
| Selection pill | 3 × 16, radius 2 (clamped to 1.5 by its width), left-aligned at the backplate's left edge (x = 4), vertically centred. Fixed height: it does not shrink when pressed (unlike ListView). |
| Multi-select checkbox | Standard CheckBox, 32 wide (min height 28), 10 left margin, before the chevron. In multi-select the chevron column padding becomes 0 / 14 and the backplate padding becomes 0. |
| Focus visual | System focus visual, `FocusVisualMargin` 0,−1,0,−1: full item width, 1 DIP beyond the top and bottom. Outer 2 DIP, inner 1 DIP. |
| Drag count badge | Min 20 wide, 20 high, radius 4, 1 DIP border, accent fill, `typography.ramp.caption` text (`MultiArrangeOverlayTextBorder`). |

## 2. State matrix

`Text` also colours the chevron glyph. Border is `subtle.transparent` in every Light/Dark state.

| State | Backplate fill | Text + chevron | Pill |
|---|---|---|---|
| Rest | `subtle.transparent` | `text.primary` | hidden |
| Hover | `subtle.secondary` | `text.primary` | hidden |
| Pressed | `subtle.tertiary` | `text.secondary` | hidden |
| Selected | `subtle.secondary` | `text.primary` | `accent.default` |
| Selected + Hover | `subtle.tertiary` | `text.primary` | `accent.default` |
| Selected + Pressed | `subtle.secondary` | `text.secondary` | `accent.default` |
| Disabled | `subtle.disabled` | `text.disabled` | hidden |
| Selected + Disabled | `subtle.disabled` | `text.disabled` | `text.disabled` |

Multi-select (checked item): backplate `subtle.secondary`; the CheckBox uses its own states. Parents show the indeterminate check when only some descendants are selected (`TreeNodeSelectionState::PartialSelected`).

### Focus
Keyboard only: `stroke.focus.outer` 2 DIP, `stroke.focus.inner` 1 DIP (`FocusStrokeColorOuter/Inner`, from the base ListViewItem style). Combines with any state.

### Transitions

| Change | Animation |
|---|---|
| Fill, text, pill between states | Snap (`VisualState.Setters`, no storyboards). |
| Chevron collapsed ↔ expanded | Glyph swap, no rotation. |
| Children appearing / disappearing | `ItemContainerTransitions`: ContentThemeTransition, ReorderThemeTransition, EntranceThemeTransition (no stagger). Durations are not in these sources *(unverified)*. *(Our rule)*: fade and slide children in over `motion.duration_ms.controlNormal` (250 ms) with `fastOutSlowIn`, remove them without animation. Snap under reduced motion. |

## 3. Interaction & keyboard

Selection modes: None, Single (default), Multiple (checkboxes). There is no Extended mode. Up/Down/Home/End/PageUp/PageDown, Tab and Ctrl+Arrow behave as in `list-view.md` (the tree is a flattened ListView of visible nodes; Single mode selects on focus).

| Input | Behaviour |
|---|---|
| Right (no modifiers) | Collapsed branch: expand, focus stays. Expanded branch: focus the first child. Leaf: unhandled. |
| Left (no modifiers) | Expanded branch: collapse, focus stays. Collapsed branch or leaf: focus the parent. Root: unhandled. |
| Left / Right in right-to-left layout | Swapped. |
| Up / Down | Previous / next visible item. |
| Space (Multiple mode) | Toggle the item's checkbox (selects or clears it and its descendants). |
| Space / Enter (Single mode) | Select and raise ItemInvoked (`IsItemClickEnabled` is on). Does **not** toggle expansion. |
| Alt+Shift+Arrow | Reorder: move the item one position among its siblings (collapses it first). Only when `CanReorderItems` (default true). |
| Numpad `*` | Not found in WinUI `TreeViewItem.cpp`. WinUI TableView's hierarchical rows expand the whole subtree on unmodified numpad `*` (`TableViewRow::OnKeyDown`). *(Our rule)*: do the same here: expand the focused node and all its descendants; focus stays. |
| Numpad `+` / `−` | Not handled by WinUI. *(Our rule)*: not supported; do not consume them. |
| Type-ahead | Not in WinUI. *(Our rule)*: same as `list-view.md`, matching visible items only. |
| Pointer down on the chevron (branch) | Toggle expansion immediately, on press, and mark the event handled (no selection change). On a leaf the press falls through to the item. |
| Click on the item | Select (per mode) and raise ItemInvoked. |

**Drag and drop** (defaults: `CanDragItems`, `CanReorderItems`, `AllowDrop` all true):
- Dragging over a collapsed branch that has children expands it after 1 s of hover (`c_dragOverInterval`). The timer restarts while the pointer keeps moving over the same item.
- Dropping on an item appends the dragged node(s) as its last child; dropping between items reorders. In multi-select, the roots of the selected subtrees move together and the drag shows the count badge.
- Raise UIA `Dropped` after a keyboard reorder.

## 4. Accessibility (UIA)

| Element | ControlType | Patterns / properties |
|---|---|---|
| TreeView (the list) | `Tree` | `Selection` (`CanSelectMultiple` true in Multiple mode). `DropTarget`. `Scroll`. |
| TreeViewItem | `TreeItem` | `ExpandCollapse`: Expanded / Collapsed / LeafNode; raise the `ExpandCollapseState` property change on toggle. `SelectionItem` when SelectionMode is not None. `ScrollItem`. Set `Level` (1-based depth), `PositionInSet` and `SizeOfSet` among siblings. Name = content text, else "TreeViewNode" (WinUI fallback; *(Our rule)*: require a name instead). |

**High contrast** (border 1 DIP in HC, `TreeViewItemBorderThemeThickness`):

| State | Fill | Text + chevron | Border | Pill |
|---|---|---|---|---|
| Rest | `window` | `buttonText` | `window` | — |
| Hover | `window` | `highlight` | `highlight` | — |
| Pressed | `window` | `highlight` | `window` | — |
| Selected | `window` | `highlight` | `highlight` | `highlight` |
| Selected + Hover | `button` | `buttonText` | `buttonText` | `buttonText` |
| Selected + Pressed | `button` | `buttonText` | `button` | `buttonText` |
| Disabled / Selected + Disabled | `window` | `grayText` | `window` / `grayText` | `grayText` |

Multi-select in HC: checked item border `buttonText`; checkbox fill `window`, border `buttonText`, glyph `windowText`. Focus: outer `windowText`, inner `window`.

## 5. Edge cases

- **Deep nesting:** indentation keeps growing at 16 per level; the content truncates with an ellipsis rather than scrolling horizontally *(Our rule)*. The full text stays the UIA Name.
- **Lazy children** (`HasUnrealizedChildren`): show the chevron before the children exist; expanding raises Expanding so the app can load them.
- **Collapsing an ancestor of the focused item** moves focus to the collapsed item *(derived from the Left-key handler; verify for collapse by pointer)*.
- **Removing the selected node** clears the selection; in Multiple mode, re-evaluate the parents' partial state.
- **Virtualisation:** only visible (expanded-path) nodes are containers; UIA `SizeOfSet` and `Level` come from the node model, not from realised containers.
- **Disabled tree:** items snap to the Disabled row; the chevron ignores input.

Sources: microsoft-ui-xaml (MIT) `controls/dev/TreeView/TreeView_themeresources.xaml`, `controls/dev/TreeView/TreeViewItem.xaml`, `controls/dev/TreeView/TreeView.xaml`, `controls/dev/TreeView/TreeView.idl`, `controls/dev/TreeView/TreeViewItem.cpp`, `controls/dev/TreeView/TreeViewItem.h`, `controls/dev/TreeView/TreeView.cpp`, `controls/dev/TreeView/TreeViewList.cpp`, `controls/dev/TreeView/TreeViewItemAutomationPeer.cpp`, `controls/dev/TreeView/TreeViewListAutomationPeer.cpp`, `controls/dev/CommonStyles/ListViewItem_themeresources.xaml`, `controls/dev/CommonStyles/Common_themeresources_any.xaml`, `controls/dev/TableView/TableViewRow.cpp` (numpad `*`), `dxaml/xcp/dxaml/lib/ListViewBase_Partial_Interaction.cpp`.
