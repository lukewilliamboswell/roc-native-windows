# RadioButton and RadioButtons group

WinUI controls: `RadioButton` (single option) and `RadioButtons` (the group control: header, columns, keyboard model, selection). Always build radio options inside a group. Bare `GroupName` radios exist only for compatibility (see section 3).
Token names refer to `tokens.json`. Light and Dark use the same token names. All values are *(WinUI provenance)*. This spec uses the plain `RadioButton_themeresources.xaml`, which is the default set. `*_perf2026.xaml` is opt-in (`XamlChangeId::DefaultStyleOptimizations`), and its values are the same; only the mechanics differ.

## 1. Anatomy & geometry (DIPs)

```
Header text                         ← body, 8 below to first item
( ) Option one        ( ) Option four     ← column spacing 7
                                          ← row spacing 8
(•) Option two        ( ) Option five
( ) Option three
```

### RadioButton

| Part | Value |
|---|---|
| Min width | 120 |
| Height | The circle sits in a **32-high top band** (`Grid Height="32" VerticalAlignment="Top"`). The control grows when the label wraps. |
| Outer circle | 20 × 20, centred in the 32 band (y 6–26), 1 DIP stroke inside (`RadioButtonBorderThemeThickness`). |
| Check dot (CheckGlyph) | Ellipse, centred. **12** at Rest (`RadioButtonCheckGlyphSize`), **14** on Hover (`…PointerOverSize`), **10** when Pressed (`…PressedOverSize`), **14** when Disabled. Shape stroke 1 DIP (default `StrokeThickness`). |
| Pressed dot on an unchecked radio | A separate dot (`PressedCheckGlyph`) grows from 4 × 4 to 10 × 10 while Pressed, filled with the check-dot colour. It has no visible border (BorderThickness unset). |
| Label | Column 2 starts 20 from the left; the label adds padding 8,6,0,0 (so text starts at x = 28 and 6 from the top). `typography.ramp.body`, top-aligned, wraps. |
| Control background / border | Transparent (`control.transparent`), corner radius 4. Whole control is the hit target. |
| Focus visual margin | −7, −3, −7, −3 |

### RadioButtons (group)

| Part | Value |
|---|---|
| Header | Optional. `typography.ramp.body`, bottom margin **8** (`RadioButtonsTopHeaderMargin` 0,0,0,8). |
| Item row spacing | **8** (`RadioButtonsRowSpacing`) |
| Column spacing | **7** (`RadioButtonsColumnSpacing`) |
| Columns | `MaxColumns` (default **1**, must be > 0). Effective columns = min(MaxColumns, item count, 1 + ⌊(available width − cell width) / (cell width + 7)⌋), and at least 1. |
| Cell size | Uniform: every cell is the size of the **largest** item (width and height). |
| Fill order | **Column-major.** Items run down column 1, then column 2. With *n* items in *c* columns, the first *n mod c* columns hold ⌈n / c⌉ items and the rest hold ⌊n / c⌋. |
| Container | Not a tab stop itself (`IsTabStop=False`), `TabNavigation=Once`. |

## 2. State matrix

Columns: **Outer fill**, **Outer stroke**, **Dot fill**, **Dot stroke**, **Label**. The dot is drawn only when Checked (and, during Pressed, the unchecked pressed-dot).

### Unchecked

| State | Outer fill | Outer stroke | Dot | Label |
|---|---|---|---|---|
| Rest | `controlAlt.secondary` | `stroke.controlStrong.default` | none | `text.primary` |
| Hover | `controlAlt.tertiary` | `stroke.controlStrong.default` | none | `text.primary` |
| Pressed | `controlAlt.quaternary` | `stroke.controlStrong.disabled` | pressed dot 4→10, fill `textOnAccent.primary` | `text.primary` |
| Disabled | `controlAlt.disabled` | `stroke.controlStrong.disabled` | none | `text.disabled` |

### Checked

The outer circle is a separate element (`CheckOuterEllipse`) shown at opacity 1 when Checked.

| State | Outer fill | Outer stroke | Dot fill | Dot stroke | Label |
|---|---|---|---|---|---|
| Rest | `accent.default` | `accent.default` | `textOnAccent.primary` | `elevationBorder.circle` | `text.primary` |
| Hover | `accent.secondary` | `accent.secondary` | `textOnAccent.primary` | `elevationBorder.circle` | `text.primary` |
| Pressed | `accent.tertiary` | `accent.tertiary` | `textOnAccent.primary` | `elevationBorder.circle` | `text.primary` |
| Disabled | `accent.disabled` | `accent.disabled` | `textOnAccent.primary` | `elevationBorder.control` | `text.disabled` |

Note: the Checked state sets the dot stroke to `elevationBorder.accentControl` (`RadioButtonCheckGlyphStrokeChecked`), but the CommonStates storyboards also set the dot stroke. Which one wins depends on the order WinUI applies them. *(Unverified: compare against Gallery. Use `elevationBorder.circle` until it is checked.)* The disabled dot fill really is `textOnAccent.primary` and not `.disabled`: `RadioButtonCheckGlyphFillDisabled` points at `TextOnAccentFillColorPrimary`.

### Group header

| State | Colour |
|---|---|
| Enabled | `text.primary` |
| Disabled (group `IsEnabled=false`) | `text.disabled` |

### Focus (keyboard only)

The two-ring focus visual from `button.md` goes around the focused **RadioButton** (circle + label), using the margin from section 1. The group never draws a focus ring. The ring's corner radius is *(unverified)*; use `radius.focusVisual`.

### Transitions

| Change | Duration / curve |
|---|---|
| Dot → 14 on Hover | `controlNormal` 250 ms, `fastOutSlowIn` (0,0,0,1) |
| Dot → 10 on Pressed | 250 ms, `fastOutSlowIn` |
| Pressed dot 4 → 10 (unchecked) | `controlFast` 167 ms, `fastOutSlowIn`; opacity 1 at once |
| Dot → 14 on Disabled | 167 ms, `fastOutSlowIn` |
| Dot back to 12 on Rest | **Snap.** The Normal state has no size animation, so the value reverts at once. |
| Fills, strokes, label colour | Snap (discrete keyframes) |
| Unchecked ↔ Checked (outer and dot opacity) | Snap (`Duration="0"`) |
| Reduced motion | Snap every animation |

## 3. Interaction & keyboard

### Inside a `RadioButtons` group (the model to implement)

| Input | Behaviour |
|---|---|
| Tab into the group | Focus goes to the **selected** item. With no selection, it goes to the first focusable item. The group is **one tab stop**. |
| Tab / Shift+Tab inside | Leaves the group. |
| Down / Up | Focus the next / previous item **by index** (column-major order), skipping disabled items. **No wrap:** at the last or first item the key is consumed and nothing happens. |
| Right / Left | Spatial (XY) move to the nearest item in that direction, inside the group only. At the edge the key is consumed. |
| Selection follows focus | Moving focus with the keyboard **selects** the newly focused item (checks it and unchecks the old one) and raises `SelectionChanged`. |
| Ctrl + arrows | Move focus **without** selecting. |
| Space | Select (check) the focused item. Key down → Pressed, key up → check. A checked radio stays checked. |
| Enter | Not handled (RadioButton turns AcceptsReturn off). |
| Pointer click | Check that item (ClickMode Release); focus goes to it without a visible focus ring. |
| Gamepad D-pad at an edge | Leaves the group (normal XY focus). |
| Access key on the group | Focuses the selected item (or the first item). |
| Disabled item | Cannot be focused, so arrows skip it. |
| Group disabled | Every item is disabled and the header uses `text.disabled`. |

Selection state: `SelectedIndex` (default −1 = none) and `SelectedItem`. Checking an item unchecks the previous one. Clicking the checked item again does nothing: RadioButton's toggle always sets `IsChecked = true`.

### Bare radios grouped by `GroupName` or parent (compatibility only)

Up/Left and Down/Right move **focus only** to the previous/next radio in the same group, and **wrap** at the ends. They do not select. Space checks. *(Use the `RadioButtons` model above for every new UI.)*

## 4. Accessibility (UIA)

| Element | Property | Value |
|---|---|---|
| Group | ControlType | `Group` (`RadioButtonsAutomationPeer`) |
| Group | Name | Explicit name, or else the Header text |
| Item | ControlType | `RadioButton` |
| Item | Name | Label text (explicit name required if there is no label) |
| Item | Patterns | `SelectionItem`. `IsSelected` = IsChecked. `Select()` checks the item. `AddToSelection` fails unless the item is already checked; `RemoveFromSelection` fails if it is checked. |
| Item | SelectionContainer | WinUI returns null. *(Our addition: return the group, so that screen readers can announce the group.)* |
| Item | PositionInSet / SizeOfSet | Set by the group: index + 1, and the item count. Update both when items change. |
| Item | Events | `IsSelected` property-changed on check and uncheck (WinUI). *(Our addition: also raise `SelectionItem_ElementSelectedEvent` on the newly checked item.)* |
| Item | IsKeyboardFocusable / IsEnabled | false / false when disabled |

**High contrast** (per-control HC dictionary; `ButtonFace` = our `button` slot):

| State | Outer fill | Outer stroke | Dot fill | Dot stroke | Label |
|---|---|---|---|---|---|
| Unchecked rest | `button` | `buttonText` | — | — | `buttonText` |
| Unchecked hover | `highlightText` | `highlight` | — | — | `buttonText` |
| Unchecked pressed | `highlightText` | `highlightText` | pressed dot `highlight` | — | `buttonText` |
| Unchecked disabled | `window` | `grayText` | — | — | `grayText` |
| Checked rest | `highlightText` | `highlight` | `highlight` | none | `buttonText` |
| Checked hover | `button` | `buttonText` | `buttonText` | `buttonText` | `buttonText` |
| Checked pressed | `button` | `button` | `buttonText` | `highlightText` | `buttonText` |
| Checked disabled | `window` | `grayText` | `grayText` | `grayText` | `grayText` |

Group header in HC: `buttonText` (`SystemControlForegroundBaseHighBrush`), or `grayText` when disabled. Control background: transparent. Focus visual: outer `windowText`, inner `window`.

## 5. Edge cases

- **Multi-line labels:** the label wraps; the circle stays centred on the **first line's** 32 band (it does not centre on the whole block, unlike CheckBox).
- **Uneven item widths:** every column is as wide as the widest item, so short labels leave space. Columns drop to fewer when the width cannot fit `cell + 7` per extra column.
- **No selection:** the group is allowed to have none (`SelectedIndex = −1`). Tab lands on the first item but does not select it. Only an arrow key (selection follows focus) or Space/click selects.
- **Selected item disabled:** Tab cannot land on it; focus goes to the first focusable item. *(Verify in Gallery.)*
- **Items added or removed:** keep the selection on the same item when it still exists, and recompute PositionInSet/SizeOfSet. When the selected item is removed, the selection becomes −1.
- **Reference:** WinUI 3 Gallery → Basic input → RadioButtons.

Sources: microsoft-ui-xaml `controls/dev/CommonStyles/RadioButton_themeresources.xaml` (brushes, glyph sizes 12/14/10, template, storyboards), `controls/dev/CommonStyles/CommonStyles.vcxitems` and `controls/dev/dll/XamlControlsResources.cpp` (resource-set selection), `controls/dev/CommonStyles/Common_themeresources_any.xaml` (ControlNormal/Fast durations, FastOutSlowIn spline, CircleElevationBorderBrush), `controls/dev/RadioButtons/RadioButtons.xaml`, `controls/dev/RadioButtons/RadioButtons_themeresources.xaml` (header margin 8, spacing 8/7), `controls/dev/RadioButtons/RadioButtons.cpp` (focus entry, selection-follows-focus, Ctrl, edge handling, PositionInSet), `controls/dev/RadioButtons/ColumnMajorUniformToLargestGridLayout.cpp` (column maths), `controls/dev/RadioButtons/RadioButtonsAutomationPeer.cpp`, `controls/dev/RadioButtons/RadioButtons.idl` and `controls/dev/Generated/RadioButtons.properties.cpp` (MaxColumns 1, SelectedIndex −1), `dxaml/xcp/dxaml/lib/RadioButton_Partial.cpp` (AcceptsReturn false, GroupName arrow wrap, OnToggle), `dxaml/xcp/dxaml/lib/RadioButtonAutomationPeer_Partial.cpp`, `dxaml/xcp/dxaml/themes/generic.xaml` (HC `SystemControlForegroundBaseHighBrush` / `SystemControlDisabledBaseMediumLowBrush`).
