# Menu (MenuFlyout, context menu, MenuBar, DropDownButton)

Covers the MenuFlyout surface and its items, context menus, the menu bar, and the buttons that open a menu (DropDownButton; SplitButton notes). The Figma kit was not read for these controls: values are WinUI provenance unless marked *(Our rule)*. Generic popup rules (light dismiss, focus return, placement fallbacks) live in `flyout.md`.

Citations: `mux:` = microsoft/microsoft-ui-xaml, `gallery:` = WinUI-Gallery. WinUI loads `MenuFlyout_themeresources.xaml` by default; `MenuFlyout_themeresources_perf2026.xaml` only loads after the `DefaultStyleOptimizations` opt-in (`mux:controls/dev/dll/XamlControlsResources.cpp`). The two files' theme dictionaries and shared sizes are identical (diffed).

## 1. Anatomy & geometry (DIPs)

```
╭──────────────────────────────────────────╮  radius 8, 1 DIP border
│ ┌──────────────────────────────────────┐ │  2 DIP presenter padding top
│ │ ✓  [ic]  Label text          Ctrl+S  │ │  item: margin 4/2/4/2, radius 4
│ │          Label text               ›  │ │  sub-item chevron
│ └──────────────────────────────────────┘ │
│ ──────────────────────────────────────── │  separator 1 DIP
│ │ ●        Radio item                  │ │
╰──────────────────────────────────────────╯
```

### Presenter (menu surface)

| Part | Value | Source key |
|---|---|---|
| Fill | Transparent fill over the **system backdrop** `DesktopAcrylicBackdrop` on the popup window. *(Our rule: on Windows 11 set `DWMWA_SYSTEMBACKDROP_TYPE = DWMSBT_TRANSIENTWINDOW` on the menu HWND; fallback / Windows 10: paint acrylic `acrylic.default` (material).)* | `MenuFlyoutPresenterBackground` = DesktopAcrylicTransparentBrush, `MenuFlyoutSystemBackdrop` = AcrylicBackgroundFillColorDefaultBackdrop |
| Border | 1 DIP `stroke.surface.flyout` | `MenuFlyoutPresenterBorderBrush`, `…BorderThemeThickness` |
| Corner radius | 8 (`radius.overlay`) | `OverlayCornerRadius` |
| Padding | 0 / 2 / 0 / 2 | `MenuFlyoutPresenterThemePadding` |
| Min width / height | 96 / 32 | `FlyoutThemeMinWidth`, `MenuFlyoutThemeMinHeight` |
| Max size | Available monitor work area; scrolls vertically (Auto), never horizontally | template `ScrollViewer` |
| Shadow | `shadow.flyout`. WinUI: ThemeShadow at elevation 32 + 8 per submenu level | `ElevationHelper.cpp` (`s_elevationBaseDepth` 32, `s_elevationIterativeDepth` 8) |
| Windowing | Menus are always windowed popups: they may extend outside the app window, constrained to the monitor | `FlyoutBase_partial.cpp` (`m_openingWindowedInProgress`) |

### MenuFlyoutItem

| Part | Value | Source |
|---|---|---|
| Outer margin | 4 / 2 / 4 / 2 (so 4 DIP inset from the presenter sides) | `MenuFlyoutItemMargin` |
| Corner radius | 4 | `ControlCornerRadius` |
| Padding (opened by mouse, pen, keyboard) | 11 / 4 / 11 / 5 → visual height 29 with a 20 DIP line, pitch 33 *(computed)* | `MenuFlyoutItemThemePaddingNarrow` |
| Padding (touch, programmatic) | 11 / 8 / 11 / 9 → visual height 37, pitch 41 *(computed)* | `MenuFlyoutItemThemePadding` |
| Label | `body` (14/20), left-aligned, trimming **Clip** (no ellipsis) | `MenuFlyoutItemTextTrimming` |
| Icon | 16 × 16 box at the left of the content area, vertically centred | `IconRoot` |
| Label indent | 0 with nothing; 28 when any item in the menu has an icon **or** a check (`IconPlaceholder` / `CheckPlaceholder`); 56 when the menu has both (icon then moves to 28) | `MenuFlyoutItemPlaceholderThemeThickness`, `…DoublePlaceholderThemeThickness` |
| Accelerator text | `caption` (12/16), right-aligned in a second column, 24 DIP gap from the label, top margin 4 (plain item) / 0 (toggle item); column min width shared across items so accelerators align | `KeyboardAcceleratorTextBlock`, `TemplateSettings.KeyboardAcceleratorTextMinWidth` |
| Check glyph (ToggleMenuFlyoutItem) | U+E73E (CheckMark), 12, in the indent column, 16 DIP right margin; hidden when unchecked | `DefaultToggleMenuFlyoutItemStyle` |
| Radio glyph (RadioMenuFlyoutItem) | U+E915 (bullet), 12, same slot | `RadioMenuFlyoutItem_themeresources.xaml` |
| Sub-item chevron | U+E974 (ChevronRightSmall), 12, margin 24 / 0 / 0 / −1, mirrored in RTL. (`RadioMenuFlyoutSubItemStyle` uses U+E76C.) | `MenuFlyoutItemChevronMargin` |

### Separator

| Part | Value | Source |
|---|---|---|
| Line | 1 DIP, `stroke.divider.default` | `MenuFlyoutSeparatorHeight`, `MenuFlyoutSeparatorBackground` = DividerStrokeColorDefault |
| Margin | −4 / 1 / −4 / 1, so the row is 3 DIP and the line overhangs the item column by 4 each side, reaching the presenter's inner edges *(our reading; verify)* | `MenuFlyoutSeparatorThemePadding` |

### Submenu placement

- Opens to the right: `x = subItem.right − 4` (4 DIP overlap), top aligned with the sub-item's top.
- Not enough room on the right: opens to the left, overlapping 4 DIP. Neither side fits: aligns with the monitor edge.
- Not enough room below: bottom-aligns with the sub-item; still not enough: top of the available bounds.
- Source: `CascadingMenuHelper.cpp` (`m_subMenuOverlapPixels` 4, `GetPositionAndDirection`).

### Context menu placement

| Trigger | Placement |
|---|---|
| Right-click / pen barrel | Top-left corner at the pointer. Would overflow right → shift left by up to its width (opens leftwards); would overflow bottom → opens upward *(vertical flip verify)*. |
| Touch press-and-hold | Same, after a 500 ms hold (`CONTEXT_REQUEST_ON_HOLD_DELAY_MSEC`). |
| Shift+F10, Menu (Application) key, gamepad Menu | `ContextRequested` with no point (−1, −1): the menu uses the element-relative placement. *(Our rule: `BottomEdgeAlignedLeft` of the focused element, or of the caret / selection for text.)* |

### MenuButton / DropDownButton

| Part | Value | Source |
|---|---|---|
| Body | A Standard button (`button.md`): same fill, border, focus, height 32, radius 4 | `DropDownButton.xaml` (Button brushes) |
| Chevron | Animated `AnimatedChevronDownSmall` 12 × 12 (fallback U+E96E at 8), right column, 8 DIP gap after the label; same press motion as `combo-box.md` | `DropDownButton.xaml` |
| Menu placement | WinUI default is `Top`, but every Gallery sample sets `BottomEdgeAlignedLeft`. *(Our rule: `BottomEdgeAlignedLeft`, 4 DIP gap, flip per `flyout.md`.)* | `FlyoutBase_partial.cpp` (`g_defaultPlacementMode`), `gallery:WinUIGallery/Samples/DropDownButton/DropDownButtonPage.xaml` |
| SplitButton (note) | Primary area min 35 + 1 DIP divider + 35 DIP chevron area; chevron 12 × 12 | `SplitButton_themeresources.xaml` |

### MenuBar

| Part | Value | Source |
|---|---|---|
| Bar | Height 40, transparent (`subtle.transparent`) | `MenuBarHeight`, `MenuBarBackground` |
| Item | Margin 4, padding 10 / 4 / 10 / 4, radius 4, `body` text `text.primary` | `MenuBarItemMargin`, `MenuBarItemButtonPadding` |
| Item menu | Opens `Bottom` of the item | `MenuBarItem.cpp` |

## 2. State matrix

### Menu items (MenuFlyoutItem, Toggle, Radio, SubItem)

| State | Fill | Label + icon | Accelerator | Check / radio glyph | Chevron (sub-item) |
|---|---|---|---|---|---|
| Rest | `subtle.transparent` | `text.primary` | `text.secondary` | `text.secondary` | `text.secondary` |
| Hover / keyboard focus | `subtle.secondary` | `text.primary` | `text.secondary` | `text.primary` | `text.secondary` |
| Pressed | `subtle.tertiary` | `text.primary` | `text.secondary` | `text.primary` | `text.tertiary` |
| Sub-menu open (sub-item) | `subtle.secondary` | `text.primary` | — | — | `text.secondary` |
| Disabled | `subtle.transparent` | `text.disabled` | `text.disabled` | `text.disabled` | `text.disabled` |

Keyboard focus also draws the standard focus rings (`button.md`) on the item's rounded rect.

### DropDownButton chevron

| State | Chevron colour |
|---|---|
| Rest | `text.secondary` |
| Hover | `text.tertiary` |
| Pressed | `text.tertiary` |
| Disabled | `text.disabled` *(inherits button foreground; verify)* |

### MenuBar item

| State | Fill |
|---|---|
| Rest | `subtle.transparent` |
| Hover | `subtle.secondary` |
| Pressed | `subtle.tertiary` |
| Selected (its menu is open) | `subtle.tertiary` |

Border thickness 0 in Light/Dark (the border brushes are defined but unused).

### Transitions

| What | Timing | Source |
|---|---|---|
| Item fill / text | Snap in WinUI (`Setter`s, no storyboard). *(Our rule: 83 ms `controlFaster`.)* | `MenuFlyout_themeresources.xaml` |
| Menu open | 250 ms, spline (0, 0, 0, 1). Content starts offset by 50 % of the menu height toward the target (up when opening downward) and slides to 0 while a counter-moving clip reveals it, so it appears to unroll from the edge nearest the target; the presenter border scales Y from 0.5 to 1 (origin at that edge). Overlay (if any) fades in over 83 ms linear. | `MenuPopupThemeTransition_Partial.h` (`s_OpenDuration` 250, `s_OpacityChangeDuration` 83), `LayoutTransition_partial.cpp`, `MenuFlyout_Partial.cpp` (closed ratio 0.5) |
| Submenu open | Same, closed ratio 0.67, always unrolling downward unless the submenu was placed upward | `MenuFlyoutSubItem_Partial.cpp` |
| Menu close | Opacity 1 → 0 over 83 ms linear, no movement | `LayoutTransition_partial.cpp` |
| Submenu hover open / close delay | `HKCU\Control Panel\Desktop\MenuShowDelay` (default **400 ms**) for both opening on hover and closing when the pointer moves to a sibling | `CascadingMenuHelper.cpp`, `MenuFlyout_Partial.h` (`DefaultMenuShowDelay`) |
| Reduced motion | Snap | tokens `motion.usage.reducedMotion` |

## 3. Interaction & keyboard

### Inside an open menu

| Input | Behaviour |
|---|---|
| Down / Up | Next / previous focusable item (separators and disabled items skipped). **Wraps** at the ends (no wrap for gamepad). First Down after opening focuses the first item; first Up the last. |
| Home / End | Not handled by WinUI. *(Our rule: first / last focusable item, as Win32 menus do.)* |
| Enter / Space | Press on key down (Pressed visual), invoke on key up. Another key before release cancels. On a sub-item: open the submenu and focus its first item. |
| Right | Sub-item: open submenu. Elsewhere: nothing (in a MenuBar, move to the next bar menu). |
| Left | In a submenu: close it and return focus to its sub-item. Top level: nothing (in a MenuBar, previous bar menu). |
| Escape | In a submenu: close that level only. Top level: close the menu (popup light dismiss), focus returns to the previously focused element. |
| Tab / Shift+Tab | Swallowed: focus stays in the menu. |
| Letter keys | WinUI: access keys only (`AccessKey`, shown after Alt). *(Our rule: Win32 mnemonics — underline `&` letters when keyboard cues are on; pressing a unique mnemonic invokes, a shared one cycles focus.)* |
| Pointer hover | Moves the hover state; hovering a sub-item opens its submenu after `MenuShowDelay`; leaving to a sibling closes it after the same delay. |
| Click / tap item | Invoke on release, then close the whole menu chain. Toggle items flip `IsChecked` first; radio items check themselves and uncheck their group. |
| Click outside / window deactivates | Close all levels (light dismiss); the outside click is consumed. |

### Opening

| Input | Behaviour |
|---|---|
| Right-click, press-and-hold (500 ms), Shift+F10, Menu key | Raise `ContextRequested`; show the element's context menu (placement in §1). |
| DropDownButton: click, Space/Enter (key up) | Open the menu. |
| DropDownButton: Alt+Down, F4 | Not handled by WinUI's DropDownButton (SplitButton handles both). *(Our rule: open, matching SplitButton and ComboBox.)* |
| MenuBar item: Down, Enter, Space | Open its menu. Left/Right move between bar items, switching the open menu if one is open. |
| Focus on open | Menu takes focus even if the target has `AllowFocusOnInteraction=false`. Opened by keyboard: focus state Keyboard (focus rings visible on the first item reached). Opened by pointer: no item focused until an arrow key. |

## 4. Accessibility (UIA)

| Element | ControlType | Patterns / properties |
|---|---|---|
| Menu presenter | `Menu` | Raise `MenuOpened` when shown, `MenuClosed` when hidden. |
| MenuFlyoutItem | `MenuItem` | `Invoke`. `AcceleratorKey` = accelerator text if not set explicitly. `PositionInSet` / `SizeOfSet` computed over items, separators excluded. |
| ToggleMenuFlyoutItem | `MenuItem` | `Toggle` (On/Off). Same AcceleratorKey / set rules. |
| RadioMenuFlyoutItem | `MenuItem` | `Toggle` (it secretly derives from ToggleMenuFlyoutItem, `RadioMenuFlyoutItem.h`). |
| MenuFlyoutSubItem | `MenuItem` | `ExpandCollapse` (Expanded while submenu open). |
| Separator | `Separator` *(verify: no dedicated peer found)* | none |
| MenuBar / MenuBarItem | `MenuBar` / `MenuItem` | Item: `Invoke`, `ExpandCollapse`. |
| DropDownButton | `Button` | `Invoke`, `ExpandCollapse`. |
| SplitButton | `SplitButton` | `Invoke`, `ExpandCollapse`. |

Name = item text; icon-only items need an explicit Name. The chevron and check glyphs are not exposed.

### High contrast

| Part | Value |
|---|---|
| Presenter | Fill `window`, border **2 DIP** `windowText`; no backdrop |
| Item rest | Fill transparent, label/icon/chevron `buttonText`, accelerator `windowText` |
| Item hover / pressed | Fill `highlight`; label, icon, accelerator, chevron, check `highlightText` |
| Sub-item with submenu open | Fill transparent; label and chevron `highlight` |
| Disabled | Fill transparent; all text `grayText` |
| Separator | `windowText` |
| Focus | Standard HC focus rings (`button.md`) |
| MenuBar item | Border 2 DIP in HC *(colours unverified; follow button HC)* |
| DropDownButton chevron | `buttonText`; hover / pressed `highlight` |

## 5. Edge cases

- **Long labels:** WinUI clips (no ellipsis). The menu grows to fit up to the monitor width *(Our rule: cap at the work area and ellipsize; keep the full text as UIA Name)*.
- **Tall menus:** scroll vertically inside the presenter; arrow-key focus scrolls the item into view.
- **All items disabled:** the menu still opens; arrow keys find nothing to focus.
- **Mixed icons/checks:** the indent is per menu, not per item, so labels always align.
- **Nested depth:** each level adds 8 to the shadow elevation; keep at most 3 levels *(Our rule)*.
- **RTL:** mirror columns, chevron and submenu direction.
- **Menu over the window edge:** allowed (windowed popup); clamp to the monitor work area, not the app window.
- **Reference:** WinUI 3 Gallery → Menus & toolbars → MenuFlyout, MenuBar; Basic input → DropDownButton, SplitButton.

Sources: `mux:controls/dev/CommonStyles/MenuFlyout_themeresources.xaml` (brushes, sizes, templates), `MenuFlyout_themeresources_perf2026.xaml` (diffed only), `CommonStyles.vcxitems`, `Common_themeresources_any.xaml`, `CornerRadius_themeresources.xaml`; `mux:controls/dev/Materials/Acrylic/AcrylicBrush_themeresources.xaml` (`DesktopAcrylicTransparentBrush`, `AcrylicBackgroundFillColorDefaultBackdrop`); `mux:controls/dev/RadioMenuFlyoutItem/{RadioMenuFlyoutItem_themeresources.xaml,RadioMenuFlyoutItem.h}`; `mux:controls/dev/DropDownButton/{DropDownButton.xaml,DropDownButton_themeresources.xaml,DropDownButton.cpp,DropDownButtonAutomationPeer.cpp}`; `mux:controls/dev/SplitButton/{SplitButton_themeresources.xaml,SplitButton.xaml,SplitButton.cpp,SplitButtonAutomationPeer.cpp}`; `mux:controls/dev/MenuBar/{MenuBar_themeresources.xaml,MenuBarItem.xaml,MenuBarItem.cpp,MenuBarAutomationPeer.cpp,MenuBarItemAutomationPeer.cpp}`; `mux:controls/dev/dll/XamlControlsResources.cpp`; `mux:dxaml/xcp/dxaml/lib/{MenuFlyout_Partial.cpp,MenuFlyout_Partial.h,MenuFlyoutPresenter_Partial.cpp,MenuFlyoutSubItem_Partial.cpp,CascadingMenuHelper.cpp,CascadingMenuHelper.h,MenuPopupThemeTransition_Partial.h,LayoutTransition_partial.cpp,ElevationHelper.cpp,FlyoutBase_partial.cpp,MenuFlyoutItemAutomationPeer_Partial.cpp,ToggleMenuFlyoutItemAutomationPeer_Partial.cpp,MenuFlyoutSubItemAutomationPeer_Partial.cpp,MenuFlyoutPresenterAutomationPeer_Partial.cpp}`; `mux:dxaml/xcp/components/controls/KeyDownUp/inc/MenuFlyoutKeyPressProcess.h`; `mux:dxaml/xcp/components/ContentRoot/ContextMenuProcessor.cpp`; `mux:dxaml/xcp/dxaml/themes/generic.xaml` (`FlyoutThemeMinWidth`); `gallery:WinUIGallery/Samples/DropDownButton/DropDownButtonPage.xaml`.
