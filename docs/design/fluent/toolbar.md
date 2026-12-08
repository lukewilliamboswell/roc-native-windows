# Toolbar

Reference controls: WinUI **CommandBar**, **AppBarButton**, **AppBarToggleButton**, **AppBarSeparator**. Our toolbar has buttons (icon, title, tooltip, enabled) and separators.
Not in the Figma kit: every value below is *(WinUI …)* unless marked *(derived)* or *(Our rule)*. Token names refer to `tokens.json`. Light and Dark use the same token names.

Theme-resource variant: `CommonStyles.vcxitems` builds both `*_themeresources.xaml` (type `ThemeResources`) and `*_themeresources_perf2026.xaml` (type `ThemeResourcesPerf2026`). At runtime the perf2026 set loads only when the app opts into `XamlOptionalChanges.DefaultStyleOptimizations` and isn't using compact resources (`XamlControlsResources.cpp` lines 10–21 and 62). **The plain files are the current default.** The resource values in both sets are identical for AppBarButton, AppBarToggleButton and CommandBar (diffed). AppBarSeparator has only a plain file.

## 1. Anatomy & geometry (DIPs)

Every button is a fixed-width cell with an inset hover/press plate (`AppBarButtonInnerBorder`). The plate is the visible shape; the cell is the hit target.

| Layout (WinUI name) | Cell W × H | Plate inset L/T/R/B → plate size | Icon | Label |
|---|---|---|---|---|
| **Compact, icon only** (`LabelCollapsed`) | 68 × 48 (`Width` 68, `AppBarThemeCompactHeight` 48). Width 68 *(verify in Gallery)*. | 2/6/2/6 → 64 × 36 | 16 (`AppBarButtonContentHeight`), top 16, centred horizontally | none |
| **Label right** (`LabelOnRight`) | auto × 48. Width is reset to auto (`AppBarButton_Partial.cpp`): 12 + 16 + 8 + label + 12 *(derived)* | 2/6/2/6 → (W − 4) × 36 | 16, margin 12,16,0,10 | 12 DIP (`AppBarButtonLabelFontSize`, `typography.ramp.caption` 12/16), margin 8,16,12,10, left-aligned |
| **Label bottom** (`FullSize`, bar open) | 68 × 64 (`AppBarThemeMinHeight`) | 2/6/2/6 → 64 × 52 | 16, margin 0,16,0,2 | 12 DIP, centred, margin 2,0,2,8, wraps |
| Label bottom, bar closed (`Compact` state) | 68 × 48 visible (the bar clips to 48) | 2/6/2/22 → 64 × 36 | as above | clipped out |
| **"…" (More) button** | 48 × 48 (`AppBarExpandButtonThemeWidth`) | 2/6/6/6 → 40 × 36 | glyph U+E712 (More), `Segoe Fluent Icons`, size 20 in the template *(verify the rendered size)* | none |
| **Separator** | 1 wide (`AppBarSeparatorWidth`), padding 2,8,2,8 → 5-DIP slot; 48 high in a compact bar, line 32 high *(derived)* | — | — | — |

| Part | Value |
|---|---|
| Plate corner radius | 4 (`ControlCornerRadius`) |
| Plate border | none: every border brush is `control.transparent` |
| Bar padding | 4 left, 0 elsewhere (`CommandBar.Padding` 4,0,0,0) |
| Bar fill | `control.transparent` (the bar takes its parent's surface) |
| Gap between buttons | 0: the 2-DIP plate insets give 4 between neighbouring plates *(derived)* |
| Separator line | radius 0.5, colour `stroke.divider.default` |
| Focus visual | Standard 2 + 1 ring (`stroke.focus.*`), drawn 3 outside the **cell** (`FocusVisualMargin` −3), radius 7 |
| Flyout chevron (button with a menu) | U+E974 at 8 DIP, margin −23,20,12,0 (label right −7,20,12,0). CommandBar hides it in the bar (`AppBarButtonHasFlyoutChevronVisibility` Collapsed). |
| Keyboard-accelerator text | Hidden in the bar; shown in overflow rows as `typography.ramp.caption`, `text.secondary` |

### Overflow menu ("…")

| Part | Value |
|---|---|
| Width | min 160 (touch 240), max 480 (`CommandBarOverflowMinWidth` / `TouchMinWidth` / `MaxWidth`) |
| Max height | 198 (`CommandBarOverflowMaxHeight`); scrolls vertically beyond that |
| Surface | `material.acrylic.default` (`AcrylicInAppFillColorDefaultBrush`), radius 8 (`radius.overlay`), shadow `shadow.flyout` |
| Border | 1 DIP, `stroke.transient.default` (`SystemControlTransientBorderBrush`) |
| Items inset | 0,4 top/bottom (`CommandBarOverflowPresenterMargin`) |
| Row | plate inset 4,0,4,0; label `typography.ramp.body` (14/20), margin 12,0,12,0, padding 0,5,0,8 → about 33 high *(derived)* (touch padding 0,9,0,12) |
| Row with icons | 16 × 16 icon at x 12, label at x 38 (76 when toggle items also need a check column) |
| Separator row | 1 high, full width, margin 0,4 (`AppBarOverflowSeparatorMargin`) |

## 2. State matrix

`Text` colours both the icon and the label.

### AppBarButton (and AppBarToggleButton unchecked)

| State | Plate fill | Text |
|---|---|---|
| Rest | `subtle.transparent` | `text.primary` |
| Hover | `subtle.secondary` | `text.primary` |
| Pressed | `subtle.tertiary` | `text.secondary` |
| Disabled | `subtle.disabled` | `text.disabled` |
| Overflow submenu open | `subtle.secondary` | `text.primary` |

### AppBarToggleButton checked

| State | Plate fill | Border | Text |
|---|---|---|---|
| Checked | `accent.default` | `elevationBorder.accentControl` | `textOnAccent.primary` |
| Checked hover | `accent.secondary` | `elevationBorder.accentControl` | `textOnAccent.primary` |
| Checked pressed | `accent.tertiary` | none | `textOnAccent.secondary` |
| Checked disabled | `accent.disabled` | none | `textOnAccent.disabled` |

The "…" button uses the AppBarButton rows. Separators have no states.

### Transitions *(WinUI)*

| Change | Animation |
|---|---|
| Plate fill | `BrushTransition` 83 ms (`motion.duration_ms.controlFaster`) |
| Text colour | Snap (setters) |
| Overflow open | Menu slides from behind the bar (TranslateY from −menu height to 0, with a matching clip) over 250 ms (`controlNormal`), spline (0,0,0,1) |
| Overflow close | Slides back over 167 ms (`controlFast`), same spline; opacity snaps to 0 at 167 ms |
| Reduced motion | Snap |

## 3. Interaction & keyboard

| Input | Behaviour | Source |
|---|---|---|
| Click | Invoke, as in `button.md`. **Clicking doesn't take focus** (`AllowFocusOnInteraction=False`), so focus stays in the document. | AppBarButton style |
| Tab / Shift+Tab | **Every enabled button is a tab stop** (CommandBar keeps the default `TabNavigation=Local`; the bar itself is `IsTabStop=False`). Separators are never stops. | CommandBar style |
| Left / Right | Move focus to the previous / next enabled command, including the "…" button. **No wrap**: stops at the ends. Mirrored in RTL. Ignored while Alt is held. | CommandBar_Partial.cpp `OnLeftRightKeyDown`, `ShiftFocusHorizontally` |
| Space / Enter | Invoke the focused button (Space on key up, Enter on key down; see `button.md`). Toggle buttons flip IsChecked. | ButtonBase |
| Up / Down on "…" while open | Move into the menu: Down → first item, Up → last item, wrapping (no wrap for gamepad). | `OnUpDownKeyDown` |
| In the overflow menu | Up/Down move with wrap; Left/Right do nothing; Esc closes the menu and returns focus to "…" (Tab navigation is `Once`). | `OnOverflowContentKeyDown` |
| Activating "…" | Toggle the menu open/closed. | — |
| Tooltip | Show the button's tooltip (title for icon-only buttons) on hover and on keyboard focus. | AppBarButton `Label` → ToolTip convention *(verify)* |

*(Our rule)* We keep WinUI's model: one tab stop per button plus arrow navigation. We don't use the ARIA single-tab-stop toolbar pattern.

## 4. Accessibility (UIA)

| Element | ControlType | Patterns / properties |
|---|---|---|
| Toolbar | `ToolBar` *(Our rule: WinUI CommandBar reports `AppBar`, a WinRT-only type (`AppBarAutomationPeer_Partial.cpp`); Win32 hosts expect ToolBar)* | Name optional; Orientation Horizontal |
| Button | `Button` | `Invoke`. Name = title; icon-only buttons **must** have one. HelpText = tooltip if it differs. `ExpandCollapse` when the button opens a menu (`AppBarButtonAutomationPeer_Partial.cpp`). |
| Toggle button | `Button` (ToggleButton peer) | `Toggle` (On/Off) |
| Separator | `Separator` *(Our rule)*, not focusable | — |
| "…" button | `Button` | Name "More options" (`UIA_MORE_BUTTON`, `Microsoft.UI.Xaml.Common.rc`), `ExpandCollapse` |
| Overflow menu | `Menu` with `MenuItem` children *(Our rule, verify)* | |
| High contrast | Rest: fill transparent, text `buttonText`. Hover and pressed: fill `highlight`, text `highlightText`. Disabled: text `grayText`. Checked: fill `highlight`, text `highlightText`, border `highlight`. Checked hover **inverts** to fill `highlightText`, text `highlight`. Separator `buttonText`. Overflow menu: fill `button` (`SystemControlBackgroundChromeMediumLowBrush`), 1 DIP border `buttonText` (`SystemControlTransientBorderBrush` → `SystemControlForegroundChromeHighBrush`). Focus: outer `windowText`, inner `window`. | AppBar*_themeresources.xaml HC dictionaries via generic.xaml |

## 5. Edge cases

- **Not enough width:** with `IsDynamicOverflowEnabled` (the WinUI default), primary commands move into the overflow menu from the end (or in `DynamicOverflowOrder`). Moved commands sit above any secondary commands, with a separator between them. Separators at the cut move with their neighbours, so no separator is left dangling at the edge of the bar or the top of the menu (`CommandBar_Partial.cpp` `FindMovableSeparators*`, `TrimPrimaryCommandSeparatorInOverflow`).
- **"…" visibility:** show it only when the menu has items (`EffectiveOverflowButtonVisibility`) *(Our rule: no empty menu)*.
- **Long titles:** label-bottom labels wrap; label-right labels stay on one line and the cell grows; overflow rows clip (`TextTrimming=Clip`) *(prefer an ellipsis: Our rule)*.
- **Consecutive separators** collapse to one; leading and trailing separators are hidden *(Our rule)*.
- **All commands disabled:** the toolbar has no tab stops.
- **Reference:** WinUI 3 Gallery → Menus & toolbars → CommandBar.

Sources (microsoft-ui-xaml, MIT): `controls/dev/CommonStyles/{AppBarButton,AppBarToggleButton,CommandBar}_themeresources.xaml` and their `_perf2026` twins, `AppBarSeparator_themeresources.xaml`, `CommonStyles.vcxitems`, `Common_themeresources_any.xaml`, `CornerRadius_themeresources.xaml`; `controls/dev/dll/XamlControlsResources.cpp`, `controls/dev/dll/Microsoft.UI.Xaml.Common.targets`; `dxaml/xcp/dxaml/themes/generic.xaml` (`AppBarButtonContentHeight` 16, `AppBarExpandButtonThemeWidth` 48, `SystemControlTransientBorderBrush`, HC `SystemControl*` brushes); `dxaml/xcp/dxaml/lib/{CommandBar_Partial.cpp,AppBarButton_Partial.cpp,AppBarButtonAutomationPeer_Partial.cpp,AppBarAutomationPeer_Partial.cpp,ToggleButtonAutomationPeer_Partial.cpp}`; `dxaml/xcp/dxaml/dllsrv/winrt/Microsoft.UI.Xaml.Common.rc`.
