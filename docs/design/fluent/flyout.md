# Flyout (shared popup surface)

Rules shared by every light-dismiss popup: Flyout / FlyoutPresenter, and the popups in `menu.md`, `combo-box.md` and `tooltip.md` (each of those files lists its own differences). The Figma kit was not read for this surface except the `shadow.flyout` effect style: values are WinUI provenance unless marked *(Our rule)*.

Citations: `mux:` = microsoft/microsoft-ui-xaml. `FlyoutPresenter_themeresources.xaml` has no `_perf2026` twin; `CommonStyles.vcxitems` includes the same file in both resource sets.

## 1. Anatomy & geometry (DIPs)

```
          [ target ]
              ↕ 4 DIP gap (FlyoutMargin)
╭───────────────────────────────────╮  radius 8, 1 DIP border, shadow.flyout
│  17                               │
│ 17  content (scrolls if larger) 17│  min 96 × 40, max 456 × 758
│  18                               │
╰───────────────────────────────────╯
```

| Part | Value | Source key |
|---|---|---|
| Corner radius | 8 (`radius.overlay`) | `OverlayCornerRadius` |
| Border | 1 DIP `stroke.surface.flyout` | `FlyoutBorderThemeBrush`, `FlyoutBorderThemeThickness` |
| Fill | acrylic `acrylic.default` (material), painted inside the border (`BackgroundSizing=InnerBorderEdge`) | `FlyoutPresenterBackground` = AcrylicInAppFillColorDefaultBrush |
| Padding (border included) | 17 / 16 / 17 / 18 (WinUI 16 / 15 / 16 / 17 inside the 1 DIP border; the extra bottom DIP centres body text optically, as in `button.md`) | `FlyoutContentPadding` |
| Min size | 96 wide × 40 high | `FlyoutThemeMinWidth`, `FlyoutThemeMinHeight` |
| Max size | 456 wide × 758 high, and never larger than the available area | `FlyoutThemeMaxWidth`, `FlyoutThemeMaxHeight` |
| Overflow | Scroll both axes (Auto), zoom disabled | `DefaultFlyoutPresenterStyle` |
| Shadow | `shadow.flyout` (kit). WinUI: ThemeShadow at elevation 32 (+8 per nested level) | `ElevationHelper.cpp` |
| Gap to target | 4, on the side the flyout opens toward only | `FlyoutBase::FlyoutMargin` |
| Gap to window edge | 4 | `FlyoutBase::FlyoutMargin` (comment: "between FlyoutBase and window's edge, AppBar and placement target") |

### Material

WinUI's in-app acrylic blurs the app content behind the flyout. *(Our rule: a flyout that is its own top-level HWND uses `DWMWA_SYSTEMBACKDROP_TYPE = DWMSBT_TRANSIENTWINDOW` on Windows 11; otherwise, and on Windows 10, paint `acrylic.default` with its luminosity/tint/noise layers; if blur is unavailable (battery saver, transparency off, remote session) paint the opaque `material.acrylic.default.fallback`.)*

### Windowing

| Popup | Default |
|---|---|
| Flyout (and most popups) | Constrained to the app window (`ShouldConstrainToRootBounds` default **true**) |
| MenuFlyout | Not constrained (default **false**); always windowed, may extend past the window to the monitor work area |
| ComboBox popup | Constrained to the window (`combo-box.md`) |

## 2. State matrix

The surface has no interactive states. Content follows its own control specs.

| Element | Light / Dark | High contrast |
|---|---|---|
| Fill | acrylic `acrylic.default` | `window` (solid) |
| Border | `stroke.surface.flyout`, 1 DIP | `windowText`, **2 DIP** |
| Shadow | `shadow.flyout` | none *(Our rule)* |
| Light-dismiss overlay | none on desktop | none |

The light-dismiss overlay (`LightDismissOverlayMode`) defaults to `Auto`, which is visible only on Xbox; it is off on desktop (`LightDismissOverlayHelper.h`). If an app turns it `On`, WinUI fills the window with `SystemControlPageBackgroundMediumAltMediumBrush` *(not needed; no token)*.

### Placement

| Mode | Meaning |
|---|---|
| `Top` (**default**), `Bottom`, `Left`, `Right` | Centred on the target along the shared axis, 4 DIP away |
| `…EdgeAlignedLeft/Right/Top/Bottom` | Same side, aligned to one edge of the target instead of centred |
| `Full` | Fills the window; centred if max size is smaller |
| At a point (`ShowAt` with `Position`) | Top-left at the point; shifted left (RTL: right) by up to its own width if it would overflow, flipping Right ↔ Left |

Fallback order when the preferred side does not fit (`CalculatePlacementPrivate`):

| Preferred | Try in order |
|---|---|
| Top | Top, Bottom, Left, Right |
| Bottom | Bottom, Top, Left, Right |
| Left | Left, Right, Top, Bottom |
| Right | Right, Left, Top, Bottom |

If nothing fits, the presenter is resized to fit on the preferred side (not below its min size). Left/Right are mirrored for RTL targets. An app-set `Placement` disables automatic adjustment; the default lets `AutoAdjustPlacement` pick.

### Open / close animation (Flyout)

| What | Value | Source |
|---|---|---|
| Entrance | `PopupThemeTransition`: slides in from 50 DIP on the target side toward its final position, with fade. Top placement starts 50 lower; Bottom 50 higher; Left 50 further right; Right 50 further left; Full no offset. | `FlyoutBase::g_entranceThemeOffset` 50, `SetTransitionParameters` |
| Timing | Taken from the OS theme animation table (`TAS_SHOWPOPUP` / `TAS_HIDEPOPUP`), not from the source *(unverified)*. *(Our rule: translate 250 ms `controlNormal`, spline (0, 0, 0, 1); opacity 0 → 1 over 83 ms linear; close = opacity 1 → 0 over 83 ms linear, no movement, matching the menu transition.)* | `LayoutTransition_partial.cpp` |
| Menus | `MenuPopupThemeTransition` instead (unroll, 250 ms) — `menu.md` | |
| Disabled | `AreOpenCloseAnimationsEnabled=false` or reduced motion: no animation | `FlyoutBase::PreparePopupTheme` |

## 3. Interaction & keyboard

### Light dismiss

| Trigger | Result |
|---|---|
| Pointer press outside the flyout | Close the topmost light-dismiss popup. The press is **consumed** (does not reach what was clicked) unless it lands on the `OverlayInputPassThroughElement` *(Our rule: pass through presses on the flyout's own target button so a second click closes rather than reopens)*. |
| Escape (key **down**, so an IME can consume it first) | Close the topmost popup; focus returns with Keyboard focus state. Nested popups close one level per press. |
| App window deactivates, moves or resizes | Close all light-dismiss popups *(deactivation confirmed by comment in `Popup.cpp`; move/resize unverified)*. |
| Gamepad B | Close (same path as Escape) *(verify)*. |
| Target removed from the tree / hidden | Close *(Our rule)*. |

### Focus

| Moment | Behaviour |
|---|---|
| Open (`ShowMode` Standard) | Focus moves to the first focusable element inside the flyout. The focus state matches the input that opened it: keyboard-opened → Keyboard (focus rings visible); pointer-opened → Pointer. If a UIA client set focus since the last input, Keyboard is used. A target with `AllowFocusOnInteraction=false` keeps focus, except for MenuFlyout. |
| Open (`ShowMode` Transient) | Does not take focus (used for hover / selection flyouts). |
| Inside | Tab / Shift+Tab move through the flyout's content and wrap inside it; focus does not leave an open light-dismiss popup by Tab *(verify)*. Menus swallow Tab entirely (`menu.md`). |
| Close | Focus returns to the element focused before opening, if it is still focusable, with the closing input's focus state (Escape → Keyboard, click outside → Pointer). |

## 4. Accessibility (UIA)

| Element | ControlType | Notes |
|---|---|---|
| FlyoutPresenter | `Pane` | *(Our rule: Name it after the target's label, e.g. "Options"; set `IsDialog` false.)* |
| Popup root (windowed) | `Window` | `Window` pattern. |
| MenuFlyoutPresenter | `Menu` | See `menu.md`. |
| ComboBox popup | via ComboBox `Window` pattern | See `combo-box.md`. |

Raise `MenuOpened` / `MenuClosed` for menus only. For plain flyouts, the focus change into the flyout is the announcement *(Our rule: also raise a structure-changed event on open)*. The target should expose `ExpandCollapse` while it owns an open flyout (DropDownButton, SplitButton, ComboBox do).

High contrast: see §2. Solid `window` fill, 2 DIP `windowText` border, no acrylic or shadow.

## 5. Edge cases

- **Content larger than max (456 × 758):** scroll inside; do not grow the surface.
- **Window smaller than the flyout:** resize to the available area minus the 4 DIP margins; scroll.
- **Target partly off-screen:** place against the visible part of the target; clamp to the window (or monitor for unconstrained popups).
- **Opening a flyout while another is open:** the new one is nested only if its target is inside the open one; otherwise the open one light-dismisses first *(Our rule)*.
- **Second click on the target:** closes the flyout rather than reopening it *(Our rule, see light dismiss)*.
- **DPI or theme change while open:** close and let the user reopen *(Our rule)*.
- **Reference:** WinUI 3 Gallery → Dialogs & flyouts → Flyout.

Sources: `mux:controls/dev/CommonStyles/FlyoutPresenter_themeresources.xaml` (brushes, thicknesses, padding 16,15,16,17, template), `CommonStyles.vcxitems`, `Common_themeresources_any.xaml` (SurfaceStrokeColorFlyout, 83/250 ms, spline), `CornerRadius_themeresources.xaml` (`OverlayCornerRadius` 8); `mux:controls/dev/Materials/Acrylic/AcrylicBrush_themeresources.xaml` (AcrylicInAppFillColorDefault tint/luminosity/fallback); `mux:dxaml/xcp/dxaml/themes/generic.xaml` (`FlyoutThemeMinWidth` 96, `FlyoutThemeMinHeight` 40, `FlyoutThemeMaxWidth` 456, `FlyoutThemeMaxHeight` 758, HC brushes); `mux:dxaml/xcp/dxaml/lib/FlyoutBase_partial.cpp` (`FlyoutMargin` 4, `g_entranceThemeOffset` 50, default placement Top, fallback order, point placement, focus on open, windowing), `LayoutTransition_partial.cpp`, `ElevationHelper.cpp`, `FlyoutPresenterAutomationPeer_Partial.cpp`, `PopupAutomationPeer_Partial.cpp`; `mux:dxaml/xcp/core/core/elements/Popup.cpp` (pointer / Escape light dismiss, focus restore); `mux:dxaml/xcp/components/controls/LightDismissOverlay/inc/LightDismissOverlayHelper.h`; `mux:dxaml/xcp/components/DependencyObject/DependencyProperty.cpp` (`ShouldConstrainToRootBounds` defaults).
