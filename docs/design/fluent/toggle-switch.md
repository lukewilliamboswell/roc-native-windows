# ToggleSwitch

WinUI control: `ToggleSwitch` (Header, OnContent / OffContent, IsOn).
Token names refer to `tokens.json`. Light and Dark use the same token names. All values are *(WinUI provenance)*. This spec uses the plain `ToggleSwitch_themeresources.xaml`, which is the default set. `*_perf2026.xaml` is opt-in (`XamlChangeId::DefaultStyleOptimizations`), and its values are the same; only the mechanics differ.

## 1. Anatomy & geometry (DIPs)

```
Header text                     ← body; 4 below (only when Header is set)
┌─────────────────────────────────────────┐ ↑ 10
│ ╭──────────────╮      On                 │   track row 20, content centred over all 40
│ │ ●            │ 12                      │
│ ╰──────────────╯                         │ ↓ 10
└─────────────────────────────────────────┘
  track 40 × 20       OnContent / OffContent
```

| Part | Value |
|---|---|
| Min width | 154 (`ToggleSwitchThemeMinWidth`) |
| Header | Optional; collapsed when null. `typography.ramp.body`, wraps, bottom margin **4** (`ToggleSwitchTopHeaderMargin`). Not hit-testable. |
| Switch row | Rows of 10 (`ToggleSwitchPreContentMargin`) + 20 + 10 (`ToggleSwitchPostContentMargin`) = **40 high** |
| Track | **40 × 20**, corner radius 10 (pill). Off: 1 DIP stroke (`ToggleSwitchOuterBorderStrokeThickness`). On: a separate fill rectangle with **0** stroke (`ToggleSwitchOnStrokeThickness`; 1 in HC). |
| Gap track → content | **12** (fixed column, MaxWidth 12) |
| On/Off content | Body text, vertically centred over the 40-high row, left-aligned. Shows OnContent when on and OffContent when off. Defaults are the localized strings "On" / "Off" (`TEXT_TOGGLESWITCH_ON/OFF`). |
| Knob box | 20 × 20 at the track's left end. It moves by **TranslateX 0 (off) → 20 (on)**. |
| Knob size per state | Rest **12 × 12**; Hover **14 × 14**; Pressed / dragging **17 × 14** (wide pill); Disabled **12 × 12**. Corner radius 7, so it is always a circle or pill. |
| Knob position at Rest / Hover | Centred in the knob box, 0.5 DIP left of centre. Off: margin −1,0,0,0 puts its centre at x 9.5. On: margin 0,0,1,0 puts its centre at 20 + 9.5 = 29.5. |
| Knob position when Pressed | Pinned toward the middle of the track. Off: left-aligned with a 3 DIP inset, spanning x 3–20. On: right-aligned with a 3 DIP inset, spanning x 23–40 (after translation). |
| Knob stroke (on) | Brush `elevationBorder.circle`, but WinUI leaves the Border's thickness at 0, so **no stroke is visible**. *(Our rule: do not paint it.)* |
| Focus target | `SwitchAreaGrid`: the whole switch row (track + gap + content) inset 5 top and bottom, so **30 high**, corner radius 4. Focus visual margin −7, −3, −7, −3 around that. |
| Hit / drag target | The whole switch row (track + gap + content), through a transparent Thumb. The header is not a target. |

## 2. State matrix

Columns: **Track fill**, **Track stroke**, **Knob**, **Content** (On/Off text), **Header**. The container behind the row stays `subtle.transparent`.

### Off

| State | Track fill | Track stroke | Knob | Content | Header |
|---|---|---|---|---|---|
| Rest | `controlAlt.secondary` | `stroke.controlStrong.default` | `text.secondary` | `text.primary` | `text.primary` |
| Hover | `controlAlt.tertiary` | `stroke.controlStrong.default` | `text.secondary` | `text.primary` | `text.primary` |
| Pressed | `controlAlt.quaternary` | `stroke.controlStrong.default` | `text.secondary` | `text.primary` | `text.primary` |
| Disabled | `controlAlt.disabled` | `stroke.controlStrong.disabled` | `text.disabled` | `text.disabled` | `text.disabled` |

### On

| State | Track fill (= stroke) | Knob | Content | Header |
|---|---|---|---|---|
| Rest | `accent.default` | `textOnAccent.primary` | `text.primary` | `text.primary` |
| Hover | `accent.secondary` | `textOnAccent.primary` | `text.primary` | `text.primary` |
| Pressed | `accent.tertiary` | `textOnAccent.primary` | `text.primary` | `text.primary` |
| Disabled | `accent.disabled` | `textOnAccent.disabled` | `text.disabled` | `text.disabled` |

### Dragging

Uses the **Pressed** colours. The knob is 17 × 14 and follows the pointer. The track shows On colours on top of Off ones: the On layer (`SwitchKnobBounds`) is at opacity 1 when the drag started from On, and 0 when it started from Off.

### Focus (keyboard only)

The two-ring focus visual from `button.md` around the 30-high focus target, using the margin from section 1. The ring's corner radius is *(unverified)*; use `radius.focusVisual`.

### Transitions

| Change | Duration / curve |
|---|---|
| Knob size (Rest ↔ Hover ↔ Pressed) | `controlFaster` 83 ms, `fastOutSlowIn` (0,0,0,1) |
| Knob size → Disabled | `controlNormal` 250 ms, `fastOutSlowIn` |
| Off-track fill / stroke, container colour (Rest ↔ Hover ↔ Pressed) | 83 ms **linear** colour animation |
| Knob colour, On-track colour, content colour | Snap (discrete) |
| **Off → On** | Knob slides 20 DIP (`RepositionThemeAnimation` from `KnobOffToOnOffset`). At the same time, over 83 ms linear: the On track fades in (0 → 1), the Off track fades out (1 → 0), the On knob fades in and the Off knob fades out. |
| **On → Off** | Knob slides back (`RepositionThemeAnimation`, `KnobOnToOffOffset`). The On layers **snap** to opacity 0 (the transition has no fade). |
| Drag released → On / Off | Knob slides from where it is now (`KnobCurrentToOnOffset` / `…ToOffOffset`) and the layers fade over 83 ms as above. |
| On ↔ Off content text | Snap (opacity, `Duration="0"`) |
| Reduced motion | Snap every animation |

The knob slide duration and easing come from the OS theme (`TAS_REPOSITION` in the uxtheme `Animations` class), not from WinUI source. *(Unverified. Our rule until it is measured: `controlNormal` 250 ms, `fastOutSlowIn`.)*

## 3. Interaction & keyboard

| Input | Behaviour |
|---|---|
| Tap / click on the row | Toggle (`IsOn = !IsOn`), raise `Toggled`. Hover state while the pointer is over the row. |
| Drag (horizontal) | Drag starts: enter Pressed + Dragging and take focus (pointer focus, no ring). Each horizontal delta moves the knob, clamped to 0–20 DIP. Vertical movement is allowed but ignored, which stops the parent from scrolling. |
| Drag released | If the knob moved, it toggles when it crossed the half-way point (≥ 10 from Off, ≤ 10 from On); otherwise it springs back. With no horizontal movement the drag path does not toggle, and the tap handler toggles instead. *(Event order unverified.)* |
| Drag cancelled | No change. |
| Drag start threshold | System drag threshold *(unverified: WinUI `Thumb` default; use `SM_CXDRAG`)* |
| Space | Key down is consumed (so a parent ScrollViewer does not scroll). Key up toggles. Nothing happens while dragging. |
| Gamepad A | Toggle on key up. |
| Arrows / Home / End | **Not handled.** WinUI's KeyUp code has branches for these (Left/Down/Home → off, Right/Up/End → on, mirrored in RTL), but `HandlesKey` only accepts Space and Gamepad A, so those branches never run. *(Our rule: match WinUI and leave the arrows to focus navigation.)* |
| Enter | Not handled. |
| Tab / Shift+Tab | One tab stop. Disabled switches are skipped. |
| RTL | Mirror the layout: the track goes on the right and On travels toward the left. |

## 4. Accessibility (UIA)

| Property | Value |
|---|---|
| ControlType | `Button` (WinUI: there is no dedicated type) |
| LocalizedControlType | "toggle switch" (`UIA_AP_TOGGLESWITCH`) |
| Name | Explicit name, or else Header text. Custom On/Off content is appended after a space ("Wi-Fi Connected"). The default "On"/"Off" strings are **not** appended, because ToggleState already says it. |
| Patterns | `Toggle`. `ToggleState` On / Off (never Indeterminate). `Toggle()` flips IsOn. |
| Events | `ToggleState` property-changed on every change |
| Header / content presenters | Raw view; not separate UIA nodes. |
| IsKeyboardFocusable / IsEnabled | false / false when Disabled |

**High contrast** (per-control HC dictionary; `ButtonFace` = our `button` slot):

| State | Track fill | Track stroke | Knob | Content / header |
|---|---|---|---|---|
| Off rest | `button` | `buttonText` | `buttonText` | `windowText` |
| Off hover | `highlightText` | `highlight` | `highlight` | `windowText` |
| Off pressed | `highlightText` | `highlight` | `highlight` | `windowText` |
| Off disabled | `window` | `grayText` | `grayText` | `grayText` |
| On rest | `highlight` | `highlight` | `highlightText` | `windowText` |
| On hover | `button` | `buttonText` | `buttonText` | `windowText` |
| On pressed | `button` | `buttonText` | `buttonText` | `windowText` |
| On disabled | `window` | `grayText` | `grayText` | `grayText` |

In HC the On track gets a 1 DIP stroke, and the knob stroke is transparent. Focus visual: outer `windowText`, inner `window`.

## 5. Edge cases

- **Long On/Off content:** the control grows wider. Content does not wrap (only the header wraps). Keep On and Off strings about the same length so the layout does not jump.
- **Empty content:** the row is still 40 high and the 12 gap remains. The min width stays 154 unless the layout overrides it.
- **Header absent:** the switch row starts at the top of the control and there is no 4 DIP gap.
- **IsOn changed while dragging:** the drag wins. Visual state updates after release.
- **Disabled while on:** the knob stays at x = 20 with `textOnAccent.disabled` on `accent.disabled`.
- **Reference:** WinUI 3 Gallery → Basic input → ToggleSwitch.

Sources: microsoft-ui-xaml `controls/dev/CommonStyles/ToggleSwitch_themeresources.xaml` (brushes, sizes 40×20 / 12 / 14 / 17×14, margins 10/12/4, min width 154, storyboards, transitions), `controls/dev/CommonStyles/ToggleSwitch_themeresources_perf2026.xaml`, `controls/dev/CommonStyles/CommonStyles.vcxitems` and `controls/dev/dll/XamlControlsResources.cpp` (resource-set selection), `controls/dev/CommonStyles/Common_themeresources_any.xaml` (83/167/250 ms, spline 0,0,0,1, brush → colour), `dxaml/xcp/dxaml/lib/ToggleSwitch_Partial.cpp` (states, drag, half-way toggle, clamping, tap, translation offsets), `dxaml/xcp/components/controls/KeyDownUp/inc/ToggleSwitchKeyProcess.h` (Space key up, unreachable arrow branches), `dxaml/xcp/dxaml/lib/ToggleSwitchAutomationPeer_Partial.cpp` (ControlType, Name rule), `dxaml/xcp/dxaml/lib/ThemeAnimations.cpp` and `dxaml/xcp/dxaml/lib/ThemeGenerator.cpp` (reposition timing from the OS theme), `dxaml/xcp/dxaml/dllsrv/winrt/Microsoft.UI.Xaml.Common.rc` ("On"/"Off", "toggle switch").
