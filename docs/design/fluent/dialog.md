# Dialog

Reference control: WinUI **ContentDialog**, a modal dialog centred over the owner window on a smoke layer.
Not in the Figma kit except the dialog shadow (`shadow.dialog`). Every other value is *(WinUI …)* unless marked *(derived)* or *(Our rule)*. Token names refer to `tokens.json`. Light and Dark use the same token names.

Theme-resource variant: ContentDialog has only `ContentDialog_themeresources.xaml` (no perf2026 twin), and it's built as `ThemeResources` in `CommonStyles.vcxitems`.

## 1. Anatomy & geometry (DIPs)

```
┌──────────────────────── owner client area ────────────────────────┐
│░░░░░░░░░░░░░░░░░░░░░░ smoke layer ░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░░│
│░░░░░░░░ ┌──────────────────────────────────────────┐ ░░░░░░░░░░░░│
│░░░░░░░░ │ 24  Title (20/28 Semibold, ≤ 2 lines)    │ content area│
│░░░░░░░░ │     12                                   │ (layer.alt) │
│░░░░░░░░ │     Body content (14/20, wraps)          │             │
│░░░░░░░░ │ 24                                       │             │
│░░░░░░░░ ├──────────────────────────────────────────┤ 1 separator │
│░░░░░░░░ │ 24 [ Primary ] 8 [ Secondary ] 8 [ Close ]│ command area│
│░░░░░░░░ │ 24                                       │ (solid.base)│
│░░░░░░░░ └──────────────────────────────────────────┘ ░░░░░░░░░░░░│
└────────────────────────────────────────────────────────────────────┘
```

| Part | Value |
|---|---|
| Smoke layer | Covers the owner's whole client area; fill `background.smoke.default` |
| Dialog position | Centred horizontally and vertically in the owner (`HorizontalAlignment` / `VerticalAlignment` Center) |
| Width | min 320, max 548 (`ContentDialogMinWidth` / `MaxWidth`); sized to content in between |
| Height | min 184, max 756 (`ContentDialogMinHeight` / `MaxHeight`); also capped by the owner's height |
| Full sizing (`FullDialogSizing`) | Stretches vertically to the max height |
| Corner radius | 8 (`radius.overlay`), clipping both areas |
| Border | 1 DIP, `stroke.surface.default`; 2 DIP in high contrast |
| Shadow | `shadow.dialog` (kit). WinUI uses a ThemeShadow at elevation 128 in drop-shadow mode, otherwise 32 (`ContentDialog_Partial.cpp`, `ElevationHelper.cpp`). |
| Content area | Padding 24 on all sides (`ContentDialogPadding`); fill `background.layer.alt` (`LayerFillColorAlt`); 1-DIP bottom separator `stroke.card.default` (`ContentDialogSeparatorThickness` 0,0,0,1). Scrolls when the content is too tall *(WinUI disables its ScrollViewer's scrollbars, so the app supplies scrolling: Our rule, show a vertical scrollbar)*. |
| Title | `typography.ramp.subtitle` (20 / Semibold; 28 line height from the ramp), `text.primary`, at most 2 lines with wrapping, 12 below it (`ContentDialogTitleMargin` 0,0,0,12) |
| Body | `typography.ramp.body` (14/20), `text.primary`, wraps |
| Command area | Padding 24 (`ContentDialogPadding`); fill = the dialog's fill, `background.solid.base` (`SolidBackgroundFillColorBase`). Hidden when there are no buttons. |
| Buttons | Standard `button.md` buttons stretched to fill equal-width columns, 8 between them (`ContentDialogButtonSpacing`). The default button uses the Accent style. |

### Button-row layout (`ButtonsVisibilityStates`)

The row is a 5-column grid: `Primary *` · `8` · `Secondary *` · `8` · `Close *`. Unused columns collapse.

| Buttons shown | Layout |
|---|---|
| Primary + Secondary + Close | three equal columns: Primary, Secondary, Close |
| Primary + Close | two equal halves: Primary (left), Close (right) |
| Primary + Secondary | two halves: Primary, Secondary |
| Secondary + Close | two halves: Secondary, Close |
| One button only (any) | the **right** half; the left half stays empty |
| None | command area hidden |

Button width = (dialog width − 48 − 8 × (columns − 1)) / columns *(derived)*. At the 320 minimum that is 132 for two buttons and about 85 for three. Dialog buttons ignore the 120 minimum from `button.md`.

## 2. State matrix

The dialog surface has no hover or press states; only the buttons do (see `button.md`).

| Element | Light / Dark token |
|---|---|
| Smoke | `background.smoke.default` |
| Dialog border | `stroke.surface.default` (`SurfaceStrokeColorDefault`) |
| Content area fill | `background.layer.alt` (`LayerFillColorAlt`) |
| Command area fill | `background.solid.base` (`SolidBackgroundFillColorBase`) |
| Separator | `stroke.card.default` (`CardStrokeColorDefault`) |
| Title and body text | `text.primary` |
| Default button | `button.md` Accent |
| Other buttons | `button.md` Standard |
| Optional accent border (`AccentColorBorder` state) | system accent (`SystemControlForegroundAccentBrush`) |

### Open / close animation *(WinUI)*

| Phase | Dialog surface | Smoke |
|---|---|---|
| Open | Scale 1.05 → 1.0 about the centre over **250 ms**, spline (0,0,0,1) (`controlNormal`, `fastOutSlowIn`). Opacity 0 → 1 over **83 ms**, linear. | Opacity 0 → 1 over 83 ms, linear |
| Close | Scale 1.0 → 1.05 over **167 ms**, spline (0,0,0,1). Opacity 1 → 0 over 83 ms, linear. Hit-testing off from the start. | Opacity 1 → 0 over 83 ms, linear |
| Shadow | Elevation rises over 125 ms (`ElevationHelper.cpp` `s_durationTime`) | — |
| Reduced motion | Show and hide immediately | same |

These timings are the same in `ContentDialogOpenCloseThemeTransition_Partial.h` (250 / 167 / 83) and in the template's VisualTransitions (`ControlNormal`, `ControlFast`, `ControlFaster`).

## 3. Interaction & keyboard

| Input | Behaviour | Source |
|---|---|---|
| Show | Save the focused element, then put focus on: (1) the first focusable element in the content, else (2) the default button, else (3) the first command button. Initial focus is programmatic, so no focus ring until the user presses a key. | `ContentDialog_Partial.cpp` `SetInitialFocusElement` |
| Tab / Shift+Tab | **Focus is trapped**: it cycles through the dialog's focusable elements, including the buttons (`TabFocusNavigation=Cycle`, buttons become tab stops only while showing). | template `DialogShowing` state |
| Arrow keys in the button row | Move between buttons (`XYFocusKeyboardNavigation=Enabled`) | template |
| Enter (key down) | Invoke the default button if there is one and it's enabled, unless the focused element handled Enter first (e.g. a multi-line text box). | `ProcessLayoutRootKey` |
| Esc (key down) | If a Close button exists and is enabled, invoke it. Otherwise dismiss with result None. Esc always dismisses, unless the app cancels the Closing event. | `ExecuteCloseAction` |
| Other keys / accelerators | Swallowed at the dialog, so nothing reaches the owner (accelerators inside the dialog still work). Text input is unaffected. | `ProcessKeyboardAccelerators` handler |
| Click on the smoke | Nothing: **no light dismiss** | (no handler attached) |
| Pointer on the owner | Blocked by the smoke | — |
| Close | Restore focus to the element saved on open | `m_spFocusedElementBeforeContentDialogShows` |
| Button click | Raise the Primary/Secondary/Close event, then close with that result unless the handler defers or cancels | — |
| Gamepad B | Same as Esc (on key up) | `ProcessLayoutRootKey` |

Only one dialog can be open per owner. Queue or reject a second one *(Our rule: WinUI throws)*.

## 4. Accessibility (UIA)

WinUI hosts the dialog in a Popup. The popup's peer is ControlType `Window` with the `Window` pattern; IsModal = true while open; IsTopmost = true; InteractionState Running / Closing. ContentDialog sets `AutomationProperties.IsDialog = true` on the popup.

| Property | Value |
|---|---|
| ControlType | `Window` |
| IsDialog | true (UIA_IsDialogPropertyId) |
| Window pattern | IsModal true, IsTopmost true, CanMaximize / CanMinimize false, WindowVisualState Normal, InteractionState Running (Closing during the close animation) |
| Name | Title text *(Our rule: WinUI leaves it to the popup's content, unverified)*. FullDescription / HelpText: body text when it's plain text *(Our rule)*. |
| Landmark | None: UIA has no dialog landmark; IsDialog is the signal. |
| Events | `Window_WindowOpened` after the open animation starts, with focus-changed to the initial element; `Window_WindowClosed` on close *(Our rule)*. |
| Owner content | Stays in the tree but disabled for input; don't let UIA Invoke reach it while the dialog is open *(Our rule)*. |
| Buttons | `Button` + `Invoke`, named by their text. UIA has no "is default" property; the Accent style is the only signal *(unverified whether Narrator announces it)*. |
| High contrast | Surface fill `window`, text `windowText`, border **2 DIP** `windowText`, separator `windowText`, content area fill transparent (so `window`). Smoke `window` at **80 % opacity**: the one alpha WinUI keeps in HC. Buttons per `button.md` HC. |

## 5. Edge cases

- **Owner smaller than the minimum size:** the dialog shrinks to the owner minus a margin and the content scrolls *(Our rule: keep at least 12 DIP of smoke visible on each side)*.
- **Long title:** wraps to 2 lines, then trims with an ellipsis *(the ellipsis is Our rule; WinUI sets `MaxLines=2`)*.
- **Tall content:** the content area scrolls; the title and command area stay fixed *(Our rule; WinUI scrolls title and body together)*.
- **No buttons and no Close:** only Esc dismisses. Avoid it: always give at least one button *(Our rule)*.
- **Default button disabled:** Enter does nothing; initial focus skips it.
- **Owner window resized or moved while open:** re-centre the dialog and resize the smoke.
- **Owner DPI change:** re-layout in DIPs.
- **Top-level alternative:** if a dialog must be its own HWND (e.g. bigger than the owner), use an owned popup window with the same geometry, disable the owner (`EnableWindow(owner, FALSE)`) while it's open, and drop the smoke *(Our rule)*.
- **Reference:** WinUI 3 Gallery → Dialogs & flyouts → ContentDialog.

Sources (microsoft-ui-xaml, MIT): `controls/dev/CommonStyles/ContentDialog_themeresources.xaml`, `CommonStyles.vcxitems`, `Common_themeresources_any.xaml` (`SmokeFillColorDefault` #4D000000, `LayerFillColorAlt`, `SolidBackgroundFillColorBase`, `SurfaceStrokeColorDefault`, `CardStrokeColorDefault`; `ControlFastOutSlowInKeySpline` 0,0,0,1; durations 250 / 167 / 83), `CornerRadius_themeresources.xaml` (`OverlayCornerRadius` 8); `dxaml/xcp/dxaml/lib/ContentDialog_Partial.cpp`, `ContentDialogOpenCloseThemeTransition_Partial.h`, `LayoutTransition_partial.cpp` (`ContentDialogOpenCloseThemeTransition::CreateStoryboardImpl`), `ElevationHelper.cpp`, `PopupAutomationPeer_Partial.cpp`; Figma kit (`shadow.dialog` in `tokens.json`).
