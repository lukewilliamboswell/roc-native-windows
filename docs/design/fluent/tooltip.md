# ToolTip

Automatic tooltips shown by pointer hover, keyboard focus or touch. The Figma kit was not read for this control (only its `shadow.tooltip` effect style is in `tokens.json`); everything else is WinUI provenance unless marked *(Our rule)*. The Slider value tooltip is specified in `range-slider.md`.

Citations: `mux:` = microsoft/microsoft-ui-xaml. `ToolTip_themeresources.xaml` has no `_perf2026` twin; `CommonStyles.vcxitems` includes the same file in both resource sets.

## 1. Anatomy & geometry (DIPs)

```
        ╭───────────────────────────╮
        │ Save the document (Ctrl+S)│   radius 4, 1 DIP border
        ╰───────────────────────────╯
                     ↕ 20 (mouse) / 12 (keyboard) / 44 (touch)
                     ✛ pointer   or   [ owner ]
```

| Part | Value | Source key |
|---|---|---|
| Padding (border included) | 10 / 7 / 10 / 9 (WinUI padding 9 / 6 / 9 / 8 inside a 1 DIP border) | `ToolTipBorderPadding`, `ToolTipBorderThemeThickness` |
| Single-line height | 32 (7 + 16 + 9) *(computed)* | — |
| Max width | 320, including border and padding; text wraps beyond it | `ToolTipMaxWidth`, template `TextWrapping="Wrap"` |
| Min width | none (content width) | — |
| Corner radius | 4 (`radius.control`) | `ControlCornerRadius` |
| Text | `typography.ramp.caption` (12/16, Small optical size) | `ToolTipContentThemeFontSize` 12 |
| Fill | acrylic `acrylic.default` (material); fallback `material.acrylic.default.fallback` | `ToolTipBackgroundBrush` = AcrylicInAppFillColorDefaultBrush |
| Border | 1 DIP `stroke.surface.flyout` | `ToolTipBorderBrush` = SurfaceStrokeColorFlyout |
| Shadow | `shadow.tooltip` (kit). WinUI: ThemeShadow at elevation 16 in drop-shadow mode, 32 otherwise | `ToolTip_Partial.cpp` (`ApplyElevationEffect(…, 16)`), `ElevationHelper.cpp` |
| Hit testing | Not focusable and not in the tab order | — |

### Placement & offset

Default placement is **Top**. The anchor and the offset depend on how the tooltip was triggered. The offset is applied by inflating the anchor rect on all sides before positioning, so it is the gap between the anchor and the tooltip edge.

| Trigger | Anchor | Gap | Horizontal |
|---|---|---|---|
| Mouse / pen hover | The pointer position (a point) | 20 | Centred on the pointer |
| Keyboard focus | The owner's bounds | 12 | Centred on the owner |
| Touch | The touch point, raised by 5 (`CONTEXT_MENU_HINT_VERTICAL_OFFSET` −5) | 44 | Centred on the touch point |
| `Placement="Mouse"` (explicit) | Pointer, tooltip below it | 11 + `VerticalOffset` | Left edge at the pointer |

- If the tooltip does not fit above, the system positioning (`QueryRelativePosition`) flips to the opposite side, then the other axis. Clamp 2 DIP (`TOOLTIP_TOLERANCE`) inside the screen / work area.
- RTL swaps Left and Right placements.
- `HorizontalOffset` / `VerticalOffset`, if set by the app, replace the per-input defaults.

Source: `mux:dxaml/xcp/dxaml/lib/ToolTip_Partial.h` (`DEFAULT_MOUSE_OFFSET` 20, `DEFAULT_KEYBOARD_OFFSET` 12, `DEFAULT_TOUCH_OFFSET` 44, `TOOLTIP_TOLERANCE` 2, `m_mousePlacementVerticalOffset` 11, `DefaultPlacementMode` Top), `ToolTip_Partial.cpp`.

## 2. State matrix

A tooltip has no interactive states. Light and Dark use the same keys.

| Element | Light / Dark | High contrast |
|---|---|---|
| Fill | acrylic `acrylic.default` | `window` (solid) |
| Border | `stroke.surface.flyout`, 1 DIP | `windowText`, 1 DIP |
| Text | `text.primary` | `windowText` |
| Shadow | `shadow.tooltip` | none *(Our rule)* |

### Timing

`x` = `SPI_GETMOUSEHOVERTIME` (default **400 ms**). Re-show applies when another automatic tooltip closed less than **200 ms** ago (`BETWEEN_SHOW_DELAY_MS`).

| Input | Initial delay | Re-show delay |
|---|---|---|
| Mouse / pen | 2x = **800 ms** | Commented as 1.5x (600 ms), but the code computes `static_cast<INT64>(1.5)` = 1, so **400 ms** in practice. *(Our rule: 600 ms, the documented intent.)* |
| Keyboard | 2x = 800 ms | 2x = 800 ms |
| Touch | 1x = 400 ms | 0 (immediate) |

| What | Value |
|---|---|
| Visible duration | No auto-hide: the tooltip stays while the pointer is in the safe zone or the owner keeps keyboard focus. (`SPI_GETMESSAGEDURATION`, default 5 s, is read but not used to close it.) |
| Fade in / out | `FadeInThemeAnimation` / `FadeOutThemeAnimation` on the root: opacity only. Durations come from the OS theme animation table (`TAS_FADEIN` / `TAS_FADEOUT`), not from the source *(unverified)*. *(Our rule: fade in over `controlFast` 167 ms, out over `controlFaster` 83 ms, linear; snap under reduced motion.)* |
| Safe-zone poll | Every 1 s while open, plus on pointer moves (`s_safeZoneCheckTimerDuration`) |

## 3. Interaction & keyboard

| Event | Behaviour |
|---|---|
| Pointer enters owner | Start the open timer (mouse/pen/touch row above). Moving within the owner does not restart it. |
| Pointer leaves owner before open | Cancel the timer. |
| Pointer leaves owner after open | Stay open while the pointer is inside the **safe zone** = convex hull of the owner bounds and the tooltip bounds, so the user can move onto the tooltip (WCAG 1.4.13 hoverable). Close once outside. |
| Pointer capture lost / cancelled | Same as leaving. |
| Owner gets **keyboard** focus (or programmatic focus set by a UIA client) | Start the keyboard timer; anchor to the owner. Pointer focus does not show a tooltip. |
| Owner loses focus | Close. |
| Key down while open | Close, except Alt, Backspace, Delete, Insert, Home, End, PageUp, PageDown, arrows and Space (`IsSpecialKey`), which leave it open. Escape therefore closes it. |
| Pointer press on the owner | *(Our rule: close and suppress re-open until the pointer leaves, as Win32 tooltips do. Not traced in WinUI.)* |
| Owner disabled, removed or hidden | Close. |
| Another tooltip opens | Only one automatic tooltip exists at a time; the previous closes first. |
| Touch | Shows after 400 ms of contact, 44 DIP above the finger; closes when the finger lifts or leaves *(verify)*. |

Xbox: automatic tooltips never open (not relevant to desktop).

## 4. Accessibility (UIA)

| Property | Value |
|---|---|
| ControlType | `ToolTip` (localized type "tool tip") |
| Name | The tooltip text. |
| Events | Raise `ToolTipOpened` when shown and `ToolTipClosed` when hidden (only if a listener exists). |
| Owner relationship | *(Our rule: the owner's `HelpText` is the tooltip text when the owner has a visible label; for icon-only owners the tooltip text is the owner's `Name`, per `button.md`. WinUI does not do this automatically.)* |
| Keyboard reachability | The keyboard-focus trigger above is what makes tooltip text reachable without a mouse; keep it. |

High contrast: see §2. Use solid fills only; no acrylic, no alpha.

## 5. Edge cases

- **Long text:** wraps at 320 total width; no maximum line count. Do not put interactive content in a tooltip.
- **Owner near the top edge:** flips below the anchor with the same gap. Below a mouse pointer, make sure the tooltip clears the cursor (the 20 DIP gap covers a standard 32 px cursor at 100 % only) *(Our rule: use the cursor height when larger)*.
- **Owner partly off-screen:** anchor to the visible part of the owner (keyboard) or the pointer (mouse).
- **Empty / null content:** do not show.
- **Rapid scanning across a toolbar:** the re-show timer makes later tooltips appear faster; each hover replaces the previous tooltip.
- **Multi-monitor / DPI:** position in the owner's monitor DPI; clamp to that monitor's work area.
- **Reference:** WinUI 3 Gallery → Status & info → ToolTip.

Sources: `mux:controls/dev/CommonStyles/ToolTip_themeresources.xaml` (brushes, padding 9,6,9,8, max width 320, font 12, radius, fade storyboards), `CommonStyles.vcxitems`, `Common_themeresources_any.xaml` (SurfaceStrokeColorFlyout), `CornerRadius_themeresources.xaml`; `mux:controls/dev/Materials/Acrylic/AcrylicBrush_themeresources.xaml` (AcrylicInAppFillColorDefault); `mux:dxaml/xcp/dxaml/lib/ToolTip_Partial.h`, `ToolTip_Partial.cpp` (offsets, placement, elevation, UIA events), `ToolTipService_Partial.h` (`BETWEEN_SHOW_DELAY_MS` 200, `DEFAULT_SPI_GETMOUSEHOVERTIME` 400, `DEFAULT_SHOW_DURATION_SECONDS` 5, safe-zone 1 s), `ToolTipService_Partial.cpp` (`GetInitialShowDelay`, `IsSpecialKey`, safe-zone hull, keyboard-focus rule), `ToolTipAutomationPeer_Partial.cpp`, `AutomationPeer_Partial.cpp`, `ElevationHelper.cpp`, `ThemeAnimations.cpp` (Fade theme animations); `mux:dxaml/xcp/dxaml/themes/generic.xaml` (HC brushes).
