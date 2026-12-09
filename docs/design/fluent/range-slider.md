# Range slider

WinUI 3 and the Figma kit have no range slider. This spec reuses the kit's `Slider / Slider`, `Slider / Parts / Slider Track` and `Slider / Parts / Slider Rail` visuals (Basic input page) and adds a second thumb. The behaviour follows the Windows Community Toolkit `RangeSelector` (MIT) where it is sound, and our own rules where it is not; each row says which. Single-value Slider rules are included because the range slider inherits them.

Token names refer to `tokens.json`.

Citations use repo-root-relative paths: `mux:` = microsoft/microsoft-ui-xaml, `ctk:` = CommunityToolkit/Windows. WinUI Slider values come from the default `mux:controls/dev/CommonStyles/Slider_themeresources.xaml`; `Slider_themeresources_perf2026.xaml` loads only when an app opts in to `XamlChangeId::DefaultStyleOptimizations` (`mux:controls/dev/dll/XamlControlsResources.cpp`) and has the same sizes. Slider behaviour is in `mux:dxaml/xcp/dxaml/lib/Slider_Partial.cpp`; keys in `mux:dxaml/xcp/components/controls/KeyDownUp/inc/SliderKeyProcess.h`.

## 1. Anatomy & geometry (DIPs, horizontal)

```
        lower thumb               upper thumb
            ◉━━━━━━━━━━━━━━━━━━━━━━━━━◉
  ──────────┘  value track (accent)    └──────────   rail
```

| Part | Value | Source (WinUI / Toolkit); kit note |
|---|---|---|
| Control height | 32. The rail is vertically centred. | Confirmed: `SliderHorizontalHeight` 32; rows 14 / rail / 14 (`SliderPreContentMargin`, `SliderPostContentMargin`). Toolkit uses the same resource. |
| Horizontal margin | None: the rail spans the full control width. The thumb's 18 DIP layout box stays inside it, so the 22 DIP thumb visual overhangs each rail end by 2 at min/max. | WinUI `HorizontalTrackRect` spans all columns (`Grid.ColumnSpan=3`), no padding. Kit: 4 DIP inset each side. |
| Rail | 4 DIP thick, fully rounded (radius 2), `controlStrong.default`. Spans the full width. | Confirmed: `SliderTrackThemeHeight` 4, `SliderTrackCornerRadius` 2, `SliderTrackFill` = ControlStrongFillColorDefault. HC: 2 DIP. |
| Value track | 4 DIP thick, `accent.*`. Single slider: from the rail start to under the thumb (width = ratio × (W − 18)), radius 2. Range: from the lower thumb centre to the upper thumb centre, both ends square (hidden under the thumbs). | WinUI: `HorizontalDecreaseRect`, radius 2 at both ends, width = ratio × (W − 18), so it ends at the thumb's left layout edge (under the thumb). Toolkit: `ActiveRectangle`, 4 high, square. |
| Thumb (outer) | 20 DIP fill, `controlSolid.default`, 1 DIP border **outside** (visual 22). Centred on the value position. | Confirmed: layout 18 × 18 (`SliderHorizontalThumbWidth/Height`); the template's Border has `Margin=-2`, `BorderThickness` 1, `SliderThumbCornerRadius` 10, so the visual is 22 with a 20 DIP fill. `SliderOuterThumbBackground` = ControlSolidFillColorDefault. |
| Thumb (inner) | Accent circle centred in the outer, as WinUI renders it: **10.32** rest, **14** hover, **8.52** pressed, **14** disabled (12 DIP ellipse × 0.86 / 1.167 / 0.71 / 1.167). | WinUI and Toolkit: 12 DIP ellipse (`SliderInnerThumbWidth/Height`) with absolute `CompositeTransform` scales Normal 0.86, PointerOver 1.167, Pressed 0.71, Disabled 1.167. The source comments state an intent of 12 / 14 / 10. Kit: 12 / 14 / 10 / 12. |
| Value position | Thumb centre `x = 9 + (value − min) / (max − min) × (W − 18)`. A pointer maps back with `(x − 9) / (W − 18)`, clamped to [0, 1]. | WinUI `Slider::UpdateTrackLayout`, `MoveThumbToPoint`. Toolkit: thumb left = ratio × (canvas width − thumb width), the same thing. Kit: `x = 4 + ratio × (W − 8)`. |
| Header (optional) | `typography.ramp.body`, `text.primary`, 4 DIP above the control; wraps. Disabled: `text.disabled`. | WinUI: `ControlContentThemeFontSize` 14, `SliderHeaderThemeFontWeight` Normal, `SliderHeaderForeground` = TextFillColorPrimary, disabled TextFillColorDisabled, `SliderTopHeaderMargin` 0,0,0,4, `TextWrapping=Wrap`. Hidden when there is no header. *(Known gap resolved.)* |
| Tick marks (optional) | 1 **physical pixel** wide (1 / rasterisation scale DIP), 4 DIP long, `controlStrong.default` (disabled `controlStrong.disabled`). Outside ticks sit 4 DIP from the rail, above (TopLeft), below (BottomRight) or both (Outside). Inline ticks are rail-high (4) in `control.inputActive`. Ticks span W − thumb length (first tick at the min thumb centre) and draw only when `tickFrequency > 0`. | WinUI: `SliderOutsideTickBarThemeHeight` 4, TickBar margin 4 from the rail, `SliderTickBarFill` = ControlStrongFillColorDefault, `SliderInlineTickBarFill` = ControlFillColorInputActive (`mux:dxaml/xcp/dxaml/lib/TickBar_Partial.cpp` for width and spacing). *(Known gap resolved.)* |
| Value tooltip | Shown while dragging a thumb or changing it with the keyboard, centred above that thumb: 30 high (15 DIP text, padding 8,3,8,5), 20 DIP above the thumb for mouse, 12 for keyboard, 44 for touch. | Kit: 36 × 30, bottom 17 above the thumb. | WinUI Slider: a code-built ToolTip, placement Top, text 15 DIP Normal, padding 8,3,8,5 (`SLIDER_TOOLTIP_*` in `Slider_Partial.h`), so 30 high with a 20 DIP line. Offset from the thumb: 20 mouse, 12 keyboard, 44 touch (`mux:dxaml/xcp/dxaml/lib/ToolTip_Partial.h`). Toolkit: its own Grid, margin 0,−52,0,16, text margin 8,7,8,5. |
| Tooltip visuals | Fill acrylic `acrylic.default` (material); 1 DIP `stroke.surface.flyout`; radius 4; text `text.primary`; shadow `shadow.*.tooltip`. Fades in/out. | WinUI ToolTip style: `ToolTipBackgroundBrush` = AcrylicInAppFillColorDefault, `ToolTipBorderBrush` = SurfaceStrokeColorFlyout, thickness 1, `ControlCornerRadius` 4, foreground TextFillColorPrimary, Fade-in / Fade-out theme animations (`mux:controls/dev/CommonStyles/ToolTip_themeresources.xaml`). Toolkit uses `ToolTipBackground` (SystemControlBackgroundChromeMediumLow) instead. *(Known gap resolved.)* |
| Focus visual | Single slider: around the slider row (not the header), 7 DIP past each end and 0 above and below, radius 4, 2 DIP `stroke.focus.outer` + 1 DIP `stroke.focus.inner`. Range: *(our addition)* the focus rect is the same, and the focused thumb also gets the Hover inner size so the user can tell which thumb has focus. | WinUI single Slider: the focus rect is the slider row only (`FocusBorder`, excluding the header), radius 4, `FocusVisualMargin` −7,0,−7,0 (7 DIP past each end, 0 above and below). In gamepad focus-engagement mode it moves to the thumb (−14,−6,−14,−6). Toolkit: each Thumb is the focus target, with the default focus visual. |

## 2. State matrix

**Colours follow the control, size follows the thumb.** In WinUI the Slider's own CommonStates (pointer anywhere over the control) switch the rail, value track and inner-thumb fill. The Thumb's own states (pointer over that thumb) switch only the inner-thumb scale. Toolkit: the control's PointerOver switches the value track; each thumb's own states switch its inner fill and scale. *(Our rule for range: inner fill and size follow that thumb's own state; the value track and rail follow the control.)*

| State | Rail | Value track | Thumb border | Inner thumb (size, fill) |
|---|---|---|---|---|
| Rest | `controlStrong.default` | `accent.default` | `elevationBorder.control` | 10.32, `accent.default` |
| Hover | `controlStrong.default` | `accent.secondary` | `elevationBorder.control` | 14, `accent.secondary` |
| Pressed / dragging | `controlStrong.default` | `accent.tertiary` | `elevationBorder.control` | 8.52, `accent.tertiary` |
| Disabled | `controlStrong.disabled` | `accent.disabled` | `elevationBorder.control` | 14, `accent.disabled` |

WinUI brush names: `SliderTrackFill*`, `SliderTrackValueFill*` (AccentFillColorDefault / Secondary / Tertiary / Disabled), `SliderThumbBackground*`. Rail and track rows are confirmed. Thumb border: `SliderThumbBorderBrush` = ControlElevationBorderBrush (`elevationBorder.control`) in every state. Kit: `elevationBorder.circle`, flat `stroke.control.default` when pressed. Inner sizes are the rendered WinUI sizes (see section 1).

The outer thumb fill is always `controlSolid.default`. Confirmed.

### Transitions

| Change | WinUI | Our rule |
|---|---|---|
| Inner thumb → Rest, → Disabled | `ControlFastAnimationDuration` 167 ms, key spline (0, 0, 0, 1) | same (`motion.duration_ms.controlFast`, `fastOutSlowIn`) |
| Inner thumb → Hover, → Pressed | `ControlNormalAnimationDuration` **250 ms**, same spline | 250 ms (`motion.duration_ms.controlNormal`). Corrected from 167 ms. |
| Rail / track / inner fill colour | Discrete (`DiscreteObjectKeyFrame` at 0); no tween | Snap (no tween), as WinUI. This overrides `tokens.json` `motion.usage.brushTransition` for the slider. |
| Keyboard / programmatic value change | Thumb moves instantly | same |

Source: `mux:controls/dev/CommonStyles/Slider_themeresources.xaml`, durations from `mux:controls/dev/CommonStyles/Common_themeresources_any.xaml`.

## 3. Interaction & keyboard

### Pointer

| Input | Our rule | WinUI Slider / Toolkit RangeSelector |
|---|---|---|
| Down on a thumb | Press that thumb, capture the pointer, keep the grab offset (the thumb does not jump to the pointer). | Both: Thumb drag uses deltas from the drag start, so the grab offset is kept. Toolkit raises *ThumbDragStarted* and raises the dragged thumb to Z-index 10. |
| Down on the rail / track | Move the **nearest** thumb to the pointer (snapped to `step`), press it and keep dragging. | WinUI: the single thumb jumps to the pointer and follows it until release (`MoveThumbToPoint` on press and move). Toolkit: the nearest thumb by value distance; on a **tie it always picks the lower thumb** (`upperDiff < lowerDiff` → upper, else lower; `ctk:components/RangeSelector/src/RangeSelector.Input.Pointer.cs`). We use: on a tie, the lower thumb when the pointer is left of it, otherwise the upper *(our rule)*. |
| Drag | Value = position → value, snapped to `step`, clamped to `[min, upper]` / `[lower, max]`. Thumbs may touch (lower = upper) but never cross. | Toolkit drag: clamped at the other thumb's position (`DragThumb`). Toolkit property coercion pushes the other value when one is *set* past it (e.g. setting RangeStart > RangeEnd raises RangeEnd; `RangeSelector.Properties.cs`). We always clamp and never push. |
| Up / capture lost | Release. Raise the committed-value event once, in addition to live value events during the drag. | Toolkit: *ValueChanged* (old, new, which thumb) fires only on drag complete / pointer release / pointer exit, plus *ThumbDragCompleted*; live changes surface only as RangeStart/RangeEnd property changes. WinUI Slider raises ValueChanged live and has no commit event. |
| Pointer exits during a track drag | Keep the capture (our rule). | Toolkit ends the manipulation and commits on `PointerExited`. |
| Hover | Only the thumb under the pointer gets the Hover size; colours switch for pointer anywhere over the control. | WinUI Slider shows the value tooltip on thumb hover too (ToolTipService); Toolkit shows it only while dragging or keying. |
| Wheel | Not handled (the parent scrolls). | Confirmed: neither WinUI Slider nor Toolkit handles the wheel. |
| Right-button / touch | Left button only starts a drag. | WinUI handles the press only when `IsLeftButtonPressed`; touch never enters PointerOver. |

### Keyboard (applies to the focused thumb)

| Key | Our rule | WinUI Slider / Toolkit RangeSelector |
|---|---|---|
| Tab / Shift+Tab | Focus the lower thumb, then the upper thumb, then leave. Each thumb is a tab stop. | Toolkit: confirmed, `MinThumb` TabIndex 0, `MaxThumb` TabIndex 1, both `IsTabStop=True`. WinUI single Slider: the Slider itself is the tab stop (the thumb is `AccessibilityView=Raw`). |
| Right / Up | + `smallChange` (defaults to `step`) | WinUI: + SmallChange (default 1), result snapped to the closest step. Left/Right are swapped when `FlowDirection=RightToLeft` XOR `IsDirectionReversed`. Up increases unless `IsDirectionReversed`. Toolkit: ± StepFrequency; horizontal handles Left/Right only (RTL swaps), vertical Up/Down only. |
| Left / Down | − `smallChange` | as above |
| Page Up / Page Down | ± `largeChange` (default 10 % of the range). *(Our addition.)* | **Not handled by WinUI Slider** (`SliderKeyProcess.h` has no PageUp/PageDown; `LargeChange` default 10 is unused by keys) **or Toolkit**. |
| Home / End | Lower thumb: `min` / the upper value. Upper thumb: the lower value / `max`. *(Our rule.)* | WinUI single Slider: Home = Minimum, End = Maximum (also gamepad shoulders). Toolkit: not handled. |
| Escape (while dragging) | Cancel the drag and restore the value from before pointer down. *(Our addition.)* | Neither handles it. |
| Value tooltip | Shown while a key changes the value; hidden 1 s after the last arrow key-up. | Toolkit: exactly this (`TimeToHideToolTipOnKeyUp` 1 s). WinUI: shown on keyboard focus, hidden on lost focus. |

Values always snap to `step` and clamp; a key press that changes nothing raises no event. When the value sits at `max` and max isn't a step multiple, a decrease goes to the last step below max (WinUI `Slider::Step`).

## 4. Accessibility (UIA)

| Element | ControlType | Name | Patterns |
|---|---|---|---|
| Control (container) | `Group` | Header text or an explicit name | none |
| Lower thumb | `Slider` | "Minimum <name>" (localised) | `RangeValue`: Value = lower; Minimum = `min`; Maximum = upper value; SmallChange; LargeChange; IsReadOnly = false |
| Upper thumb | `Slider` | "Maximum <name>" (localised) | `RangeValue`: Value = upper; Minimum = lower value; Maximum = `max` |

*(Our rule.)* The Toolkit ships no automation peer: its thumbs are plain `Thumb` elements (ControlType `Thumb`, no RangeValue) named "Min thumb" / "Max thumb" (hard-coded English, `ctk:components/RangeSelector/src/RangeSelector.xaml`). Our model is deliberately richer.

- Raise `RangeValue` Value property-changed events on each change, and Minimum/Maximum changed on the *other* thumb when its limit moves.
- A single-value Slider is one element: ControlType `Slider` (`mux:dxaml/xcp/dxaml/lib/SliderAutomationPeer_Partial.cpp`), ClassName `Slider`, `RangeValue` (from RangeBase), orientation from the control, no clickable point; Name from the header.
- Focus moves between the thumb elements, not the container.
- **High contrast (WinUI Slider):** rail `buttonText` (HC rail is **2 DIP**); value track `highlight`; outer thumb fill and border `buttonText`; inner thumb `buttonText` at rest, `highlight` on hover, `hotlight` when pressed; header `buttonText`; disabled rail, track, thumb, header and ticks `grayText`; ticks `buttonText`, inline ticks `button`; focus visual `windowText` / `window`. This corrects the earlier `grayText`-rail / `button`-thumb guess.

## 5. Edge cases

- **min = max:** the rail draws, both thumbs sit at the start, and the control is effectively read-only (keys do nothing). WinUI maps range ≤ 0 to ratio 0 (`UpdateTrackLayout`).
- **lower = upper:** the thumbs overlap. *(Our rule)* Pointer down on the overlap picks by drag direction: moving toward max takes the upper thumb, toward min the lower. Toolkit: the thumb last dragged is on top (Z-index 10) and gets the press; a track click on a tie moves the lower thumb.
- **Narrow width (< 2 × thumb + 8):** thumbs may overlap visually; keep both hit-testable (topmost = the last focused or dragged, as in the Toolkit).
- **Vertical orientation:** swap axes; min at the bottom; Up increases. Confirmed for both (Toolkit `CalculateNormalizedPosition` uses `Maximum − ratio × range`; WinUI vertical width 32, thumb focus margin −6,−14,−6,−14). Toolkit vertical tooltip placement defaults to Right and can be None.
- **Tooltip near window edge:** keep it inside the work area (flip or clamp) rather than clipping it. WinUI's `ToolTip::PerformPlacement` does this; the Toolkit's canvas tooltip does not.
- **Reference:** WinUI 3 Gallery → Basic input → Slider (single thumb visuals); Community Toolkit Gallery → RangeSelector (behaviour).

Sources: `mux:controls/dev/CommonStyles/Slider_themeresources.xaml`, `ToolTip_themeresources.xaml`, `Common_themeresources_any.xaml`; `mux:dxaml/xcp/dxaml/lib/Slider_Partial.cpp`, `Slider_Partial.h`, `SliderAutomationPeer_Partial.cpp`, `TickBar_Partial.cpp`, `ToolTip_Partial.h`; `mux:dxaml/xcp/components/controls/KeyDownUp/inc/SliderKeyProcess.h`; `mux:dxaml/xcp/dxaml/themes/generic.xaml` (HC brushes); `mux:controls/dev/dll/XamlControlsResources.cpp`; `ctk:components/RangeSelector/src/` (`RangeSelector.xaml`, `RangeSelector.cs`, `RangeSelector.Properties.cs`, `RangeSelector.Input.Pointer.cs`, `RangeSelector.Input.Drag.cs`, `RangeSelector.Input.Key.cs`, `RangeSelector.Events.cs`); Figma Windows UI kit ("Kit:" notes).
