# CheckBox

WinUI control: `CheckBox` (two-state, or three-state with `IsThreeState`). Our element: `Ui.checkbox`, plus `Ui.aggregate_checkbox` for the tri-state parent (`CheckState : [Unchecked, Checked, Mixed]`).
Token names refer to `tokens.json`. Light and Dark use the same token names.
All values are *(WinUI provenance)*: the Figma kit was not read for this control. WinUI ships two resource sets. The plain `CheckBox_themeresources.xaml` is the default. `*_perf2026.xaml` loads only when `XamlChangeId::DefaultStyleOptimizations` is opted in (`controls/dev/dll/XamlControlsResources.cpp`). The two differ only in mechanics (Setters instead of zero-length storyboards), so this spec uses the plain file.

## 1. Anatomy & geometry (DIPs)

```
┌──────────────────────────────────────────┐  min 120 wide, min 32 high
│ ┌────┐                                     │
│ │ ✓  │ 8  Label text, wraps onto more     │  label: top padding 5
│ └────┘    lines and stays left-aligned     │
└──────────────────────────────────────────┘
  20×20 box
```

| Part | Value |
|---|---|
| Control min size | 120 wide × 32 high (`CheckBoxMinWidth`, `CheckBoxHeight`) |
| Control background / border | Transparent, no visible border (`subtle.transparent`). The whole control is the hit target, label included. |
| Box | 20 × 20 (`CheckBoxSize`), corner radius 4 (`radius.control`). Stroke 1 DIP **inside** the box (`CheckBoxBorderThickness`). |
| Box vertical position | Centred on the control's full height (`VerticalAlignment="Center"`). With a one-line label the box sits at y 6–26. |
| Label | Starts 8 right of the box. Top padding 5 (`CheckBoxPadding` = 8,5,0,0). Top-aligned. `typography.ramp.body` (14/20). Wraps (`TextWrapping="Wrap"`). |
| Check glyph (Checked) | Segoe Fluent Icons **U+E73E**, 12 DIP (`CheckBoxGlyphSize`), centred in the box and moved **1 DIP down** (glyph margin 0,1,0,−1). |
| Indeterminate glyph | Segoe Fluent Icons **U+E9AE**, 12 DIP, centred, no offset (margin 0). |
| Animated glyph | WinUI draws the glyph with `AnimatedAcceptVisualSource` (Lottie, 160 frames at 60 fps). The font glyphs above are its fallback and are what we paint. The animated path geometry is *(unverified)*. |
| Focus visual margin | −7, −3, −7, −3: the ring sits 7 outside the control left and right, and 3 outside top and bottom. |

## 2. State matrix

Columns: **Box fill**, **Box stroke**, **Glyph** (check or dash colour), **Label**. The control background and border stay `subtle.transparent` in every state.

### Unchecked

| State | Box fill | Box stroke | Glyph | Label |
|---|---|---|---|---|
| Rest | `controlAlt.secondary` | `stroke.controlStrong.default` | none | `text.primary` |
| Hover | `controlAlt.tertiary` | `stroke.controlStrong.default` | none | `text.primary` |
| Pressed | `controlAlt.quaternary` | `stroke.controlStrong.disabled` | none | `text.primary` |
| Disabled | `controlAlt.disabled` | `stroke.controlStrong.disabled` | none | `text.disabled` |

### Checked

| State | Box fill | Box stroke | Glyph | Label |
|---|---|---|---|---|
| Rest | `accent.default` | `accent.default` | `textOnAccent.primary` | `text.primary` |
| Hover | `accent.secondary` | `accent.secondary` | `textOnAccent.primary` | `text.primary` |
| Pressed | `accent.tertiary` | `accent.tertiary` | `textOnAccent.secondary` | `text.primary` |
| Disabled | `accent.disabled` | `stroke.controlStrong.disabled` | `textOnAccent.disabled` | `text.disabled` |

### Indeterminate (Mixed)

Same tokens as Checked in every state. Only the glyph changes (U+E9AE dash).

| State | Box fill | Box stroke | Glyph | Label |
|---|---|---|---|---|
| Rest | `accent.default` | `accent.default` | `textOnAccent.primary` | `text.primary` |
| Hover | `accent.secondary` | `accent.secondary` | `textOnAccent.primary` | `text.primary` |
| Pressed | `accent.tertiary` | `accent.tertiary` | `textOnAccent.secondary` | `text.primary` |
| Disabled | `accent.disabled` | `stroke.controlStrong.disabled` | `textOnAccent.disabled` | `text.disabled` |

### Focus (keyboard only)

The same two-ring system focus visual as `button.md` (`stroke.focus.inner` 1 DIP, `stroke.focus.outer` 2 DIP), drawn around the **whole control** (box + label) with the margin from section 1. The ring's corner radius is *(unverified)*. Use `radius.focusVisual` (7) until it is checked in Gallery.

### Transitions

| Change | Timing |
|---|---|
| Box fill / stroke / label colour | **Snap.** Every brush change uses `DiscreteObjectKeyFrame KeyTime="0"`. There is no BrushTransition. |
| Off → On check draw-in (Normal, PointerOver, PressedOff→NormalOn, PressedOff→PointerOverOn) | 317 ms (19 frames: marker span 0.11875 × 2.667 s) |
| PressedOff → PressedOn | 150 ms (9 frames) |
| On → Off, and Rest ↔ Hover ↔ Pressed in the same check state | 67 ms (4 frames) |
| Into or out of Indeterminate | Snap (the Indeterminate markers are single frames) |
| Reduced motion (`SPI_GETCLIENTAREAANIMATION` FALSE) | Snap to the end state |

The Lottie easing curves are *(unverified)*. *(Our rule: while we paint the font glyph, reveal the check left to right over the durations above with `motion.easing.fastOutSlowIn`, or snap.)*

## 3. Interaction & keyboard

Toggle order (WinUI `ToggleButton::OnToggle`): Unchecked → Checked → (three-state ? Indeterminate : Unchecked); Indeterminate → Unchecked.

| Input | Behaviour |
|---|---|
| Pointer down (left) | Pressed; capture the pointer. Hit target = whole control, label included. |
| Pointer up inside | Toggle once (ClickMode Release), then Hover. |
| Pointer up outside / capture lost | No toggle; Rest. |
| Space | Key down → Pressed. Key up → toggle. Another key pressed in between cancels the press. Auto-repeat is ignored while held. |
| Enter | **Not handled.** CheckBox turns AcceptsReturn off, so Enter reaches the default button. |
| Numpad `+` / `−` | Two-state only: set Checked / Unchecked directly. Ignored when `IsThreeState`. |
| Gamepad A | Same as Space. |
| Tab / Shift+Tab | One tab stop per checkbox. Disabled checkboxes are skipped. |

Clicking gives focus without showing the focus visual, the same rule as `button.md`.

### Tri-state parent pattern (`aggregate_checkbox`)

The parent shows its children's combined state. The user never selects "Mixed" directly.

| Children | Parent `CheckState` |
|---|---|
| All checked | `Checked` |
| None checked | `Unchecked` |
| Some checked | `Mixed` (Indeterminate visuals) |

| Rule | Value |
|---|---|
| Activating the parent | From `Unchecked` or `Mixed`, request `true` (check every child). From `Checked`, request `false` (uncheck every child). *(Our rule, `platform/Ui.roc`.)* WinUI's own three-state cycle (Checked → Indeterminate) is not what users expect here. The Gallery's "Select all" sample works around it by turning Indeterminate straight back into Unchecked when all children are checked. |
| State source | The parent's state is derived from the children and never stored separately. The parent cycles only two-state on input. |
| Disabled children | Count toward the state. The parent does not change disabled children. *(Our rule.)* |
| Layout | Children are indented **24 DIP** under the parent (Gallery sample `Margin="24,0,0,0"`). |

## 4. Accessibility (UIA)

| Property | Value |
|---|---|
| ControlType | `CheckBox` (`CheckBoxAutomationPeer`) |
| Name | Label text. A checkbox without a label must set an explicit name. |
| Patterns | `Toggle`. `ToggleState`: `On` = Checked, `Off` = Unchecked, `Indeterminate` = Mixed/null. `Toggle()` follows the toggle order in section 3. The aggregate parent follows its own rule instead. |
| Events | Raise `ToggleState` property-changed on every change, including programmatic and child-driven ones. |
| Aggregate parent | ControlType `CheckBox`. Its Name should say what it controls (for example "Select all"). *(Our rule.)* |
| IsKeyboardFocusable / IsEnabled | false / false when Disabled |
| Label element | Raw view (`AccessibilityView="Raw"`); not a separate UIA node. |

**High contrast** (per-control `HighContrast` dictionary; WinUI `ButtonFace` = our `button` slot):

| State | Box fill | Box stroke | Glyph | Label |
|---|---|---|---|---|
| Unchecked rest | `button` | `buttonText` | — | `buttonText` |
| Unchecked hover | `highlightText` | `highlight` | — | `buttonText` |
| Unchecked pressed | `highlight` | `highlight` | — | `buttonText` |
| Unchecked disabled | `window` | `grayText` | — | `grayText` |
| Checked rest | `highlight` | `highlight` | `highlightText` | `buttonText` |
| Checked hover | `buttonText` | `buttonText` | `button` | `buttonText` |
| Checked pressed | `button` | `button` | `buttonText` | `buttonText` |
| Checked disabled | `grayText` | `grayText` | `window` | `grayText` |
| Indeterminate rest | `highlight` | `highlight` | `highlightText` | `windowText` |
| Indeterminate hover | `highlightText` | `highlight` | `highlight` | `windowText` |
| Indeterminate pressed | `highlight` | `highlight` | `highlightText` | `windowText` |
| Indeterminate disabled | `grayText` | `grayText` | `window` | `grayText` |

Control background and border: `window`. Focus visual: outer `windowText`, inner `window`. In HC, never paint with alpha.

## 5. Edge cases

- **Multi-line labels:** the label wraps inside the available width and stays left-aligned at x = 28 (20 box + 8). The box stays vertically **centred** on the whole control (WinUI). RadioButton keeps its circle on the first line instead (see `radio-group.md`). *(Verify in Gallery before writing expect checks.)*
- **No label:** the control is still 120 × 32 minimum unless the layout overrides MinWidth. The hit target stays the full control.
- **Programmatic Indeterminate on a two-state box:** WinUI allows `IsChecked = null` even when `IsThreeState` is false. It renders Indeterminate, and the next user toggle goes to Unchecked.
- **Long single words:** wrap at character level only if the layout forces it; otherwise the control grows wider.
- **Aggregate with zero children:** report `Unchecked`. *(Our rule.)*
- **Reference:** WinUI 3 Gallery → Basic input → CheckBox ("Select all" sample).

Sources: microsoft-ui-xaml `controls/dev/CommonStyles/CheckBox_themeresources.xaml` (all brushes, sizes, glyphs, template), `controls/dev/CommonStyles/CheckBox_themeresources_perf2026.xaml` and `controls/dev/CommonStyles/CommonStyles.vcxitems`, `controls/dev/dll/XamlControlsResources.cpp` (which resource set loads), `controls/dev/CommonStyles/Common_themeresources_any.xaml` (brush → colour), `controls/dev/AnimatedIcon/AnimatedVisuals/AnimatedAcceptVisualSource.cpp` (markers, 160 frames @ 60 fps), `dxaml/xcp/dxaml/lib/CheckBox_Partial.cpp` (AcceptsReturn false, +/−), `dxaml/xcp/dxaml/lib/ToggleButton_Partial.cpp` (toggle order), `dxaml/xcp/components/controls/KeyDownUp/inc/ButtonBaseKeyProcess.h` (Space press/release), `dxaml/xcp/dxaml/lib/CheckBoxAutomationPeer_Partial.cpp`, `dxaml/xcp/dxaml/lib/ToggleButtonAutomationPeer_Partial.cpp`; WinUI-Gallery `WinUIGallery/Samples/CheckBox/CheckBoxPage.xaml(.cs)` (select-all pattern, 24 DIP indent); this repo `platform/Ui.roc` (`aggregate_checkbox`).
