# ComboBox (choice dropdown)

Covers the non-editable ComboBox (our "choice" dropdown) and the editable ComboBox. The Figma kit was not read for this control: every value here is WinUI provenance unless marked *(Our rule)*. The popup surface follows `flyout.md` except where this file says otherwise.

Citations use repo-root-relative paths: `mux:` = microsoft/microsoft-ui-xaml. WinUI loads `ComboBox_themeresources.xaml` by default; the `_perf2026` twin is listed in `ComboBox.vcxitems` as `ThemeResourcesPerf2026` and only loads when an app opts in to `XamlChangeId::DefaultStyleOptimizations` (`mux:controls/dev/dll/XamlControlsResources.cpp`). The two files have identical brush mappings and shared sizes (diffed).

## 1. Anatomy & geometry (DIPs)

```
 Header (optional, body, 8 below)
┌──────────────────────────────────────┬──────┐
│▌ Selected item text / placeholder    │  ⌄   │  32 high, radius 4
└──────────────────────────────────────┴──────┘
 ▲ pill (keyboard focus only)           38 wide glyph column
```

### Closed box

| Part | Value | Source key |
|---|---|---|
| Height | 32 min (glyph column `MinHeight`) | `ComboBoxMinHeight` |
| Min width | 64 | `ComboBoxThemeMinWidth` |
| Corner radius | 4 (`radius.control`) | `ControlCornerRadius` |
| Border | 1 | `ComboBoxBorderThemeThickness` |
| Content padding L/T/R/B | 12 / 5 / 0 / 7 (text column only) | `ComboBoxPadding` |
| Text | `typography.ramp.body` (14/20), single line | `ControlContentThemeFontSize` |
| Glyph column | 38 wide, right-hand | template `ColumnDefinition Width="38"` |
| Chevron | 12 × 12, right margin 14, vertically centred. Animated `AnimatedChevronDownSmall`; fallback Segoe Fluent Icons U+E70D at 12 | template `DropDownGlyph` |
| Chevron press motion | Moves down 1.9 DIP over ~150 ms on press; on release overshoots 0.75 DIP up, then settles (~300 ms). Lottie: 48 × 48 canvas, 483 ms total; y 24 → 31.5 (press, 0 → 0.312); 31.5 → 21 → 24 (release, 0.347 → 0.967); splines (0.167,0.167,0,1), (0.55,0,0.75,1), (0.35,0,0,1) | `AnimatedChevronDownSmallVisualSource.cpp` |
| Header | `body`, weight Normal, line height 20, 8 DIP gap below, wraps | `ComboBoxTopHeaderMargin`, `ComboBoxHeaderThemeFontWeight` |
| Description (optional) | Below the box, `legacy.baseMedium` (`SystemControlDescriptionTextForegroundBrush`) | template `DescriptionPresenter` |
| Keyboard-focus highlight | Rect at −4 outset (so 4 DIP outside the border box), 2 DIP ring, radius 7, filled `control.default` beneath the box | `HighlightBackground`, `ComboBoxBackgroundBorderThicknessFocused`, `ComboBoxHiglightBorderCornerRadius` |
| Focus pill | 3 × 16, radius 1.5, `accent.default`, 1 DIP in from the left edge, vertically centred | `Pill`, `ComboBoxItemPill*` |

### Editable box (extra parts)

| Part | Value | Source |
|---|---|---|
| Text box | Spans both columns; padding 11 / 5 / 38 / 6; styled as `text-field.md` (focus underline etc.) | `ComboBoxEditableTextPadding`, `ComboBoxTextBoxStyle` |
| Drop-down button overlay | 30 wide, inset 4 on all sides inside the glyph column, radius 4; transparent until hovered | `DropDownOverlay`, `ComboBoxDropDownButtonBackgroundCornerRadius` |

### Popup (open list)

| Part | Value | Source |
|---|---|---|
| Surface | Fill acrylic `acrylic.default` (material); border 1 DIP `stroke.surface.flyout`; radius 8 (`radius.overlay`); shadow `shadow.flyout` | `ComboBoxDropDownBackground` = AcrylicInAppFillColorDefault; `ComboBoxDropDownBorderBrush` = SurfaceStrokeColorFlyout; `OverlayCornerRadius` |
| Popup padding | 0 border padding; items presenter margin 0 / 4 (top and bottom) | `ComboBoxDropdownBorderPadding`, `ComboBoxDropdownContentMargin` |
| Width | max(box width, widest item); never wider than the window; left edge aligned with the box, shifted left only if it would overflow (mirrored in RTL) | `ComboBox::ArrangePopup` |
| Min height | box height | `ArrangePopup` (`put_MinHeight(cbHeight)`) |
| Max height | `MaxDropDownHeight` 504 (= 14 rows × 36); at most 15 items laid out before the list becomes scrollable | `DefaultComboBoxStyle`, `ComboBoxPopupMaxNumberOfItems` 15 |
| Scrolling | Vertical only, scroll bar Auto, snap points `OptionalSingle` / Near | template `ScrollViewer` |
| Item row | Margin 5 / 2 / 5 / 2 inside the popup; radius 3 (`radius.controlInner`); padding 11 / 5 / 11 / 7 (mouse/keyboard), 11 / 11 / 11 / 13 (touch, gamepad). Visual height 32, pitch 36 | `ComboBoxItemThemePadding`, `…TouchPadding`, `ComboBoxItemCornerRadius` |
| Item text | `body` (14/20) | — |
| Selected pill | 3 × 16, radius 1.5, `accent.default`, flush with the item's left edge (5 DIP from the popup inner edge), vertically centred | `ComboBoxItemPill` style |
| Item focus visual | Standard focus rings (`button.md`) with −3 margin, i.e. drawn 3 DIP inside the item edge *(Our reading of `FocusVisualMargin="-3"`; verify)* | `DefaultComboBoxItemStyle` |

### Popup placement (non-editable)

- The popup opens **over the box**, positioned so the selected item sits exactly on top of the closed box's text: `popupTop = boxCentreY − itemHeight/2 − contentMarginTop − (heights of items laid out above)`.
- Items above the selected one: up to 7 (`ComboBoxPopupMaxNumberOfItemsThatCanBeShownOnOneSide`), fewer if they would cross the upper limit `boxCentreY − popupMaxHeight/2` or the window top; the rest go below; total ≤ 15.
- If the popup would cross the window bottom, it moves up (clamped at 0). Popups are constrained to the XAML window bounds.
- No selection: centre on item 0 *(verify: `centerItemIndex` = `SelectedIndex`; behaviour for −1 not traced)*.
- Touch-opened and scrollable (more than 15 items or taller than max): content margin drops to 0 and a carousel layout is used *(Our rule: we do not implement the carousel; use a normal scrolling list)*.

### Popup placement (editable)

Opens **below** the box (plus the IME candidate window height, if any), never over the text box. Height = up to 15 items + content margins. If it would cross the window bottom and fits above, it opens above (`m_openedUp`).

## 2. State matrix

Light and Dark use the same keys. `Text` colours selected-item text; `Glyph` is the chevron.

### Closed box

| State | Fill | Border | Text | Placeholder | Glyph |
|---|---|---|---|---|---|
| Rest | `control.default` | `elevationBorder.control` | `text.primary` | `text.secondary` | `text.secondary` |
| Hover | `control.secondary` | `elevationBorder.control` | `text.primary` | `text.secondary` | `text.secondary` |
| Pressed | `control.tertiary` | `stroke.control.default` (flat) | `text.secondary` | `text.tertiary` | `text.secondary` |
| Disabled | `control.disabled` | `stroke.control.default` (flat) | `text.disabled` | `text.disabled` | `text.disabled` |
| Open | unchanged box (behind the popup); the closed content fades to 50 % opacity | — | — | — | — |

Header text: `text.primary`; disabled `text.disabled`. Description: `legacy.baseMedium` (WinUI `SystemControlPageTextBaseMediumBrush`).

### Keyboard focus (closed box; combines with the rows above)

| Element | Value |
|---|---|
| Halo (`HighlightBackground`) | Fill `control.default`, 2 DIP ring `stroke.focus.outer`, radius 7, 4 DIP outside the border box. Replaces the standard two-ring focus visual. |
| Pill | Visible, `accent.default` |
| Text | `text.primary` (also while pressed) |
| Glyph | `text.secondary`; Focused + Pressed: `legacy.baseMediumHigh` (WinUI `SystemControlHighlightAltBaseMediumHighBrush`) |
| Pointer focus | No halo, no pill (`PointerFocused` is empty). |

*(Verify the halo and pill against WinUI 3 Gallery before writing expect checks: they come from the template, not from observed rendering.)*

### Editable drop-down button overlay

| State | Overlay fill | Glyph |
|---|---|---|
| Rest | transparent | `text.secondary` |
| Hover | `subtle.secondary` | `text.secondary` |
| Pressed | `subtle.tertiary` (text box unfocused) / `controlAlt.quaternary` (text box focused) | `text.secondary` |

The text box itself uses the `text-field.md` matrix.

### Popup items

| State | Fill | Text | Pill |
|---|---|---|---|
| Rest | `subtle.transparent` | `text.primary` | — |
| Hover | `subtle.secondary` | `text.primary` | — |
| Pressed | `subtle.tertiary` | `text.secondary` | — |
| Disabled | `subtle.disabled` | `text.disabled` | — |
| Selected | `subtle.secondary` | `text.primary` | `accent.default` |
| Selected, list unfocused | `subtle.tertiary` | `text.primary` | `accent.default` |
| Selected + Hover | `subtle.tertiary` | `text.primary` | `accent.default` |
| Selected + Pressed | `subtle.secondary` | `text.secondary` | `accent.default`, ScaleY 1 → 0.625 |
| Selected + Disabled | `subtle.secondary` | `text.disabled` | `accent.default` |

Item border brushes equal the fill and the item border thickness is 0, so items have no visible border.

### Transitions

| What | Timing | Source |
|---|---|---|
| Box / item fills, text | Snap (discrete keyframes, `KeyTime=0`) in WinUI. *(Our rule: use `motion.duration_ms.controlFaster` 83 ms like `button.md` for consistency.)* | template |
| Pill press scale | 167 ms, spline (0, 0, 0, 1), to ScaleY 0.625; snaps back on release | `ComboBoxItemScaleAnimationDuration` |
| Open (SplitOpen) | 250 ms, spline (0,0,0,1): popup clip grows vertically from the selected row (closed ratio 0.5, offset from centre = `DropDownOffset`); item panel translates to rest over 250 ms; closed content fades 1 → 0.5 over 83 ms linear | `SplitOpenThemeAnimation_Partial.h`, `ThemeAnimations.cpp` |
| Close (SplitClose) | 167 ms, spline (0,0,0,1), closed ratio 0.15; popup and items hold opacity 1 for 84 ms then fade to 0 over 83 ms linear; closed content fades back in over the same 83 ms | `SplitCloseThemeAnimation_Partial.h`, `ThemeAnimations.cpp` |
| Reduced motion | Snap to the end state (tokens `motion.usage.reducedMotion`) | — |

## 3. Interaction & keyboard

### Closed (focus on the box)

| Input | Non-editable | Editable |
|---|---|---|
| Click / tap box | Open | Click in text: focus text box. Click drop-down button: open |
| Enter | Open (unless type-ahead in progress) | Commit text (`TextSubmitted`), do not open |
| Space | Open; during type-ahead, appended to the search string | Types a space |
| F4 (no modifiers) | Open | Open |
| Alt+Down / Alt+Up | Open | Open |
| Down / Up | Select next / previous **without opening** | Open |
| Home / End | Select first / last without opening | Text caret (text box) |
| Mouse wheel (focused, closed) | Select next (wheel down) / previous; always marked handled when focused | — |
| Printable character | Type-ahead (below) | Types; prefix search updates selection |
| Escape | Not handled (bubbles) | Revert text to the last committed value |
| Tab | Moves focus (box is one tab stop, `TabNavigation=Once`) | Commits text, then moves focus |

### Open (focus in the list)

| Input | Behaviour |
|---|---|
| Down / Up | Move focus to next / previous item; no wrap. Default `SelectionChangedTrigger` is `Committed`: selection visuals follow focus but `SelectedIndex` changes only on commit |
| Home / End, PageUp / PageDown | First / last item; page by viewport |
| Left / Right | Swallowed (no-op) |
| Enter, Space | Select the focused item and close. Ctrl+Enter / Ctrl+Space on the selected item clears the selection (−1) |
| Escape | Close as a cancel (`m_isClosingDueToCancel`): keep the previously committed selection; focus returns to the box. Further Escape key-downs are ignored until key-up (prevents auto-repeat closing an outer surface) |
| F4, Alt+Up / Alt+Down | Close *(whether the focused item is committed is not traced; verify)* |
| Tab | Focus the box and close |
| Click item | Select and close |
| Click outside, window deactivates | Close (light dismiss) *(commit-or-revert on light dismiss not traced; verify)* |
| Editable, text focused: Down / Up | Move the search-result index; text box shows that item with all text selected |
| Editable, text focused: Enter | Close |

### Type-ahead (non-editable)

- Characters append to a search string; a gap of more than **1000 ms** starts a new string. Max 256 characters.
- A new string starts searching at the item **after** the current selection (wraps); an extended string searches from the current item, so "ab" refines rather than skips.
- Match = prefix, case-, kana-, width- and diacritic-insensitive (`CompareStringEx` with `FIND_STARTSWITH | NORM_IGNORECASE | NORM_IGNOREKANATYPE | NORM_IGNOREWIDTH | NORM_LINGUISTIC_CASING | LINGUISTIC_IGNOREDIACRITIC`), leading spaces of items trimmed.
- Works open or closed; when open it moves focus/selection visuals to the match.
- Editable: the whole text box text is the search string; Backspace only matches exactly (so auto-complete does not fight deletion).

## 4. Accessibility (UIA)

| Element | ControlType | Patterns / properties |
|---|---|---|
| ComboBox | `ComboBox` | `ExpandCollapse` (Collapsed/Expanded, raise `ExpandCollapseStatePropertyChanged` on open/close); `Selection` (`CanSelectMultiple` false, `IsSelectionRequired` **true**); `Value` only when editable; `Window` only while open (`IsModal` true). Name from header / label. |
| Item | `ListItem` | `SelectionItem`, `ScrollItem`. Name = item text. |
| List container | Structure *(Our rule: expose `List` between ComboBox and items, as Win32 ComboBox does; WinUI's popup ScrollViewer is `AccessibilityView=Raw`)* | — |
| Chevron | not exposed (`AccessibilityView=Raw`) | — |

Focus events: raise `AutomationFocusChanged` on the focused item while open so screen readers announce it.

### High contrast

| Part | Rest | Hover | Pressed | Disabled |
|---|---|---|---|---|
| Box fill | `button` | `window` | `button` | `button` |
| Box border | `buttonText` | `highlight` | `highlight` | `grayText` |
| Text / glyph | `buttonText` | `buttonText` | `buttonText` | `grayText` |
| Placeholder | `windowText` | `windowText` | `windowText` | `grayText` |
| Keyboard focus halo | fill `highlight`, ring `highlight` | | | |
| Popup | fill `button`, border 1 DIP `buttonText` | | | |
| Item | transparent / `buttonText` | `highlight` / `highlightText` | `highlight` / `highlightText` | transparent / `grayText` |
| Selected item | `highlight` / `highlightText` (all selected states except disabled: transparent / `grayText`) | | | |
| Pill | `highlight` (invisible on a `highlight` row; selection is carried by the row fill) | | | |

No alpha in HC. Acrylic is replaced by the solid `button` fill.

## 5. Edge cases

- **Long item text:** single line in the box, ellipsis when constrained; the popup may grow wider than the box up to the window width. Keep the full text as the UIA Name.
- **Empty list:** opening shows a popup the height of the box (editable) or nothing to select; Down/Up do nothing.
- **Disabled items:** skipped by keyboard focus (not focusable); type-ahead may still match them *(verify)*.
- **No selection:** box shows `PlaceholderText` in the placeholder colour.
- **Near window edges:** the non-editable popup slides vertically to stay inside the window; horizontally it shifts left (RTL: right). It never flips to a separate "above" mode.
- **More than 15 items or taller than 504:** scroll; the selected item is still placed over the box when possible.
- **DPI change while open:** close the popup *(Our rule)*.
- **Reference:** WinUI 3 Gallery → Basic input → ComboBox.

Sources: `mux:controls/dev/ComboBox/ComboBox_themeresources.xaml` (all brushes, sizes, template, storyboards), `ComboBox_themeresources_perf2026.xaml` (diffed only), `ComboBox.vcxitems`; `mux:controls/dev/CommonStyles/CommonStyles.vcxitems`, `Common_themeresources_any.xaml` (brush → colour, 83/167/250 ms, spline 0,0,0,1), `CornerRadius_themeresources.xaml`; `mux:controls/dev/Materials/Acrylic/AcrylicBrush_themeresources.xaml` (AcrylicInAppFillColorDefault); `mux:controls/dev/dll/XamlControlsResources.cpp`, `controls/dev/dll/Microsoft.UI.Xaml.Common.targets` (perf2026 selection); `mux:controls/dev/AnimatedIcon/AnimatedVisuals/AnimatedChevronDownSmallVisualSource.cpp`; `mux:dxaml/xcp/dxaml/lib/ComboBox_Partial.cpp` (keys, type-ahead 1000 ms, `ArrangePopup`, `GetNonPannablePopupLayout`, `GetEditableComboBoxPopupLayout`, focus states), `ComboBoxAutomationPeer_Partial.cpp`, `ComboBoxItemAutomationPeer_Partial.cpp`, `SelectorAutomationPeer_Partial.cpp`, `SelectorItemAutomationPeer_Partial.cpp`, `SplitOpenThemeAnimation_Partial.h`, `SplitCloseThemeAnimation_Partial.h`, `ThemeAnimations.cpp`; `mux:dxaml/xcp/dxaml/themes/generic.xaml` (HC `SystemControl*` → `SystemColor*`, `SystemBaseMediumHighColor`, `SystemControlDescriptionTextForegroundBrush`).
