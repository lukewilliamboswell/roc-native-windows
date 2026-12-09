# List view

WinUI controls: `ListView` / `ListViewItem` (rendered by `ListViewItemPresenter`, whose chrome is drawn in C++), with `ListBox` / `ListBoxItem` differences at the end of section 1.
The Figma kit was not read for this control. Every value here is *(WinUI …)* unless marked *(derived)*, *(Our rule)* or *(unverified)*.
Token names refer to `tokens.json`. Light and Dark use the same token names.

**Resource variant.** WinUI ships `ListViewItem_themeresources.xaml` and `ListViewItem_themeresources_perf2026.xaml`. `XamlControlsResources.cpp` loads the perf2026 merge only when the opt-in `XamlChangeId::DefaultStyleOptimizations` is enabled, so the **plain** files are the default. The perf2026 file only replaces storyboards with setters and has the same values.

## 1. Anatomy & geometry (DIPs)

```
 ┌──────────────────────────────────────────────┐  item box, 40 min height
 │ ┌──────────────────────────────────────────┐ │  backplate, inset 4 / 2 / 4 / 2, radius 4
 │ ▌ [☐]  Content (body 14/20)               │ │  pill: 3 × 16 at x = 4
 │ └──────────────────────────────────────────┘ │
 └──────────────────────────────────────────────┘
```

| Part | Value |
|---|---|
| Item min height / min width | 40 / 88 (`ListViewItemMinHeight` / `MinWidth`) |
| Content padding L/T/R/B | 16 / 0 / 12 / 0. Content is vertically centred and stretches horizontally. |
| Label | `typography.ramp.body` (`ControlContentThemeFontSize` 14) |
| Backplate (hover / pressed / selected fill) | Inset from the item box by 4 left, 2 top, 4 right, 2 bottom (`s_backplateMargin`). Radius 4 (`ListViewItemCornerRadius`). In a 40-high item it is 36 high. |
| Gap between items | 0. The 2 DIP top/bottom backplate insets make a 4 DIP visual gap between neighbouring fills. |
| Selection indicator (pill) | 3 wide, x = 4 from the item's left edge (on the backplate's left edge), vertically centred. Radius 1.5 (`ListViewItemSelectionIndicatorCornerRadius`). Shown only in Single and Extended selection modes. |
| Pill height | 16 when the item is up to 56 high. Taller items: item height − 40 (20 top and 20 bottom margin). Items shorter than 16: item height. (`GetSelectionIndicatorHeightFromAvailableHeight`) |
| Pill height while pressed | 6 shorter (10 in a 40-high item) (`s_selectionIndicatorHeightShrinkage`) |
| Multi-select checkbox | 20 × 20, 1 DIP border, radius 3 (`ListViewItemCheckBoxCornerRadius`), 14 from the item's left edge, vertically centred. Content shifts right by 28 while the checkbox is shown. |
| Check glyph | Segoe Fluent Icons `U+E73E` (CheckMark), 16 DIP font size *(WinUI `s_checkMarkGlyphFontSize`; it looks large in a 20 box, so check in Gallery (verify))* |
| Focus visual | System focus visual drawn **inside** the item: `FocusVisualMargin` 1, so the ring's outer edge sits 1 DIP inside the item box. Outer ring 2 DIP, inner ring 1 DIP. Radius 4 at the outer edge *(unverified)*. |

### ListBox differences (`ListBox_themeresources.xaml`)

| Aspect | ListBox |
|---|---|
| Item padding | 12 / 9 / 12 / 12 (`ListBoxItemPadding`), no min height, so a body-text row is 41 high *(derived)* |
| Fill shape | Full-bleed rectangle: no backplate inset, no radius, no pill |
| Selected fill | Accent at reduced opacity, not a subtle fill (see the state matrix) |
| Container | Background `legacy.chromeMediumLow` (`SystemControlBackgroundChromeMediumLowBrush`), border 0 (2 in HC) |
| Multi-select | `SelectionMode` Multiple / Extended exist but show no checkboxes |
| Virtualisation | `VirtualizingStackPanel` |

## 2. State matrix

### ListViewItem (Single / Extended / None)

| State | Backplate fill | Text | Pill |
|---|---|---|---|
| Rest | `subtle.transparent` | `text.primary` | hidden |
| Hover | `subtle.secondary` | `text.primary` | hidden |
| Pressed | `subtle.tertiary` | `text.primary` | hidden |
| Selected | `subtle.secondary` | `text.primary` | `accent.default`, 16 high |
| Selected + Hover | `subtle.tertiary` | `text.primary` | `accent.default` |
| Selected + Pressed | `subtle.secondary` | `text.primary` | `accent.default`, 10 high |
| Disabled | `subtle.transparent`; whole item at opacity 0.3 (`ListViewItemDisabledThemeOpacity`) | `text.primary` × 0.3 | hidden |
| Selected + Disabled | `subtle.secondary` (`ListViewItemBackgroundSelectedDisabled`); item at opacity 0.3 | — | `accent.disabled` |

Text does not change colour between states: every `ListViewItemForeground*` maps to `TextFillColorPrimaryBrush`.

### Multi-select checkbox (SelectionMode Multiple)

| State | Box fill | Box border | Check glyph |
|---|---|---|---|
| Unchecked (rest, hover, pressed, disabled) | `controlAlt.secondary` | `stroke.controlStrong.default` (disabled: `stroke.controlStrong.disabled`) | — |
| Checked | `accent.default` | none | `textOnAccent.primary` |
| Checked + Hover | `accent.secondary` | none | `textOnAccent.primary` |
| Checked + Pressed | `accent.tertiary` | none | `textOnAccent.secondary` |
| Checked + Disabled | `accent.disabled` | none | `textOnAccent.disabled` |

In Multiple mode the pill is not shown. The selected backplate fill still applies.

### ListBoxItem

| State | Fill | Text |
|---|---|---|
| Rest | transparent | `text.primary` |
| Hover | `subtle.secondary` | `text.primary` |
| Pressed | `subtle.tertiary` | `text.primary` |
| Selected / SelectedUnfocused | `accentOpacity.listAccentLow` (`SystemControlHighlightListAccentLowBrush`) | `text.primary` |
| Selected + Hover | `accentOpacity.listAccentMedium` (`SystemControlHighlightListAccentMediumBrush`) | `text.primary` |
| Selected + Pressed | `accentOpacity.listAccentHigh` (`SystemControlHighlightListAccentHighBrush`) | `text.primary` |
| Disabled | transparent | `text.disabled` |

### Focus
Keyboard focus only: outer ring `stroke.focus.outer` 2 DIP, inner ring `stroke.focus.inner` 1 DIP, inside the item box (see section 1). It combines with every state and does not change the fill.

### Transitions *(WinUI `ListViewBaseItemPresenter_Partial.cpp`)*

| Change | Animation |
|---|---|
| Fill and text between Rest / Hover / Pressed / Selected | Snap. The default template sets no `BackgroundTransition`. *(derived)* |
| Pill appears (item becomes selected) | Opacity 0 → 1 over 83 ms, linear. Scale Y 0 → 1 from the centre over 167 ms, cubic-bezier (0.167, 0.167, 0, 1). |
| Pill disappears | Opacity 1 → 0 over 83 ms, linear (no scale). |
| Pill pressed / released | Scale Y between 16 and 10 high (centre origin) over 167 ms, cubic-bezier (0, 0, 0, 1). |
| Enter Multiple mode | Checkbox and content slide 28 DIP over 250 ms, cubic-bezier (0, 0, 0, 1). |
| Leave Multiple mode | Slide back over 167 ms, cubic-bezier (1, 0, 1, 1). |
| Reduced motion | Snap to the end state (`motion.usage.reducedMotion`). |

## 3. Interaction & keyboard

Selection modes: None, Single (default), Multiple, Extended. In Single mode selection follows focus (`SingleSelectionFollowsFocus` defaults to true).

| Input | None | Single | Extended | Multiple |
|---|---|---|---|---|
| Click / Space / Enter (primary gesture) | Focus only (`ItemClick` if enabled) | Select the item | Select only this item (clears others), set anchor | Toggle the item |
| Ctrl+Click / Ctrl+Space | — | Toggle (can deselect) | Toggle the item, keep the rest | Toggle |
| Shift+Click / Shift+Space | — | Select the item | Select anchor → item, clear the rest | Select anchor → item, keep the rest |
| Ctrl+Shift+Click | — | — | Add anchor → item to the selection | Same |
| Up / Down (Left / Right in horizontal lists) | Move focus | Move focus and select | Move focus and select only that item | Move focus; anchor follows |
| Shift+Arrow / Shift+Home/End/PgUp/PgDn | — | — | Extend the range from the anchor (Ctrl+Shift keeps the old selection) | Range-select from the anchor |
| Ctrl+Arrow | Move focus without changing selection | same | same | same |
| Home / End | First / last item | same + select | same + select | focus only |
| Page Up / Page Down | Move focus one viewport, scrolling the target into view *(exact landing item: verify against Gallery)* | same + select | same + select | focus only |
| Ctrl+A | — | — | Select all; if all are already selected, clear all | Same |
| Type-ahead | WinUI ListView has none (only ComboBox has it). *(Our rule)*: prefix-match on the item text, restart the prefix after 1000 ms without a key (ComboBox's timeout), wrap around, select as if arrow-navigated. |
| Tab | The list is one tab stop (`TabNavigation` Once). Focus returns to the last focused item. |
| Alt+Space | Ignored (window menu). |

Pointer: the item enters Pressed on pointer down and selects on release (like a button). Clicking gives focus without showing the focus visual.

## 4. Accessibility (UIA)

| Element | ControlType | Patterns / properties |
|---|---|---|
| ListView / ListBox | `List` | `Selection` (not offered when SelectionMode is None): `CanSelectMultiple` = Multiple or Extended, `IsSelectionRequired` = false. `Scroll` (via the inner scroller). `ItemContainer` (for virtualised items). `DropTarget` when drops are allowed. |
| ListViewItem / ListBoxItem | `ListItem` | `SelectionItem` (Select / AddToSelection / RemoveFromSelection, raise `ElementSelected` / `ElementAddedToSelection` / `ElementRemovedFromSelection`). `ScrollItem`. `Invoke` when item click is enabled. `VirtualizedItem` for off-screen items. `Drag` when the list can drag items. Name = item text. Set `PositionInSet` / `SizeOfSet`. |
| Column header (report style) | `HeaderItem` inside a `Header` | See `data-grid.md`. |

**High contrast** (ListViewItem): fill `window`; Hover, Pressed, Selected and combinations: fill `highlight`, text `highlightText`. Pill `highlightText` (disabled: `grayText`). Checkbox: fill `button`, border `buttonText`; checked fill `window`, check `windowText` (disabled check `grayText`). Focus: outer `windowText`, inner `window`. ListBox: border 2 DIP `buttonText`; hover / pressed / selected fills `highlight`. No alpha in HC.

## 5. Edge cases

- **Virtualisation:** create rows only for the viewport plus a cache (WinUI's panel keeps roughly one extra viewport each side *(unverified)*). Keep the focused item and the anchor realised. UIA must still report the full `SizeOfSet` and expose off-screen items through `ItemContainer` / `VirtualizedItem`.
- **Empty list:** WinUI draws nothing. *(Our rule)*: show optional centred placeholder text in `text.secondary` (`typography.ramp.body`); the list stays one tab stop and UIA reports a `List` with 0 children.
- **Report-style columns** (our list columns and cells): use the column header, resize grip, sort glyph and gridline rules from `data-grid.md`. Row states stay as above. Cells use the item's content padding: 16 before the first column, 12 per cell side after that *(derived from the ListViewItem padding and the TableView cell padding)*.
- **Tall or multi-line items:** the pill grows (item height − 40); the backplate keeps its 2 DIP vertical inset.
- **Long text:** single line with an ellipsis; the full text stays the UIA Name.
- **Selection change from code:** the pill animates exactly as it does for user selection unless the list is not yet shown.
- **ItemsView / ItemContainer** (newer WinUI list) uses a different selection visual (accent outline with an inner `controlSolid.default` ring, `ItemContainer_themeresources.xaml`). Not used here.

Sources: microsoft-ui-xaml (MIT) `controls/dev/CommonStyles/ListViewItem_themeresources.xaml`, `controls/dev/CommonStyles/ListViewItem_themeresources_perf2026.xaml`, `controls/dev/CommonStyles/ListBox_themeresources.xaml`, `controls/dev/CommonStyles/CommonStyles.vcxitems`, `controls/dev/CommonStyles/Common_themeresources_any.xaml`, `controls/dev/dll/XamlControlsResources.cpp`, `controls/dev/ItemContainer/ItemContainer_themeresources.xaml`, `dxaml/xcp/core/core/elements/ListViewBaseItemChrome.cpp`, `dxaml/xcp/dxaml/lib/ListViewBaseItemPresenter_Partial.cpp`, `dxaml/xcp/dxaml/lib/ThemeGenerator.h`, `dxaml/xcp/dxaml/lib/ListViewBase_Partial_Interaction.cpp`, `dxaml/xcp/dxaml/lib/ListViewBase_Partial_Selection.cpp`, `dxaml/xcp/dxaml/lib/ComboBox_Partial.cpp`, `dxaml/xcp/dxaml/lib/{Selector,SelectorItem,ItemsControl,Item,ListViewBaseItem,ListView,ListBox}AutomationPeer_Partial.cpp`, `dxaml/xcp/dxaml/themes/generic.xaml` (ListView style, `SystemControlHighlightListAccent*`, `SystemChromeMediumLowColor`).
