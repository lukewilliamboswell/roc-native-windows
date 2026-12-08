# Scroll view and scroll bar

WinUI controls: `ScrollViewer` (with `ScrollBar`) and the newer `ScrollView` (same `ScrollBar` template through `ScrollBarController`).
The Figma kit was not read for this control. Every value here is *(WinUI …)* unless marked *(derived)*, *(Our rule)* or *(unverified)*.
Token names refer to `tokens.json`. Light and Dark use the same token names.

**Resource variant.** `ScrollBar_themeresources.xaml` / `ScrollViewer_themeresources.xaml` are the default. The `*_perf2026.xaml` files load only when the opt-in `XamlChangeId::DefaultStyleOptimizations` is enabled (`XamlControlsResources.cpp`), and they carry the same sizes and timings.

## 1. Anatomy & geometry (DIPs)

A scroll bar has three looks, chosen by the input that last moved the content:

| Indicator mode | When | Look |
|---|---|---|
| None (`NoIndicator`) | 2 s after the last scroll or pointer activity | Nothing drawn |
| Panning (`TouchIndicator`) | Touch / pen panning | 2 DIP bar, min length 32, 2 DIP from the edge; no track, no arrows, not hit-testable |
| Mouse (`MouseIndicator`), collapsed | Mouse movement over the scroller, wheel, keyboard | Thin thumb, no track, no arrows (hit-testable) |
| Mouse, expanded ("conscious") | Pointer over the scroll bar | Wide thumb, track and arrow buttons |

Vertical bar (horizontal is the same, rotated; the panning bar sits at the bottom):

| Part | Value |
|---|---|
| Bar width | 12 (`ScrollBarSize`), inside a 1 DIP margin (`ScrollViewerScrollBarMargin`), right-aligned. **Overlays** the content: the content presenter spans the bar's column and row. |
| Arrow buttons | 12 × 12 at each end. 4 DIP padding on the outer side (`ScrollBarVerticalDecreaseMargin` 0,4,0,0 / `IncreaseMargin` 0,0,0,4), so the glyph sits in the inner 12 × 8. |
| Arrow glyphs | Segoe Fluent Icons, 8 DIP (`ScrollBarButtonArrowIconFontSize`): up `U+EDDB`, down `U+EDDC`, left `U+EDD9`, right `U+EDDA` (left/right mirror in RTL). |
| Track | Full bar length, 12 wide, radius 6 (2 × `ScrollBarCornerRadius` 3), border 0. Visible only when expanded. |
| Thumb box | Collapsed: 8 wide (`ScrollBarVerticalThumbMinWidth`), shifted 2 DIP towards the outer edge (`ScrollBarThumbOffset`). Expanded: 12 wide, no shift. Min length 30 (`ScrollBarVerticalThumbMinHeight`). Radius 3. |
| Visible thumb | The thumb is a Rectangle with a 6 DIP **transparent** stroke (`ScrollBarThumbStrokeThickness`, `ControlFillColorTransparentBrush`), so its fill is inset 3 DIP on each side: **2 wide collapsed** (3 DIP from the outer edge) and **6 wide expanded** (centred), fully rounded ends *(derived from the template; verify against Gallery)*. |
| Thumb length | track length between the arrows × viewport / extent, at least 30 *(derived: standard ScrollBar layout)*. |
| Corner square | When both bars show, a 12 × 12 corner filler (`ScrollBarSeparator`) fades in with the expanded bars; fill `control.transparent` (transparent). |
| Large-change regions | The track on either side of the thumb: click pages by one viewport. |

## 2. State matrix

| Part | Rest (collapsed) | Expanded | Hover | Pressed | Disabled |
|---|---|---|---|---|---|
| Thumb fill | `controlStrong.default` | `controlStrong.default` | same | same | `controlStrong.disabled`, then fades out |
| Track fill | hidden | in-app acrylic: `material.acrylic.default` (fallback `material.acrylic.default.fallback`) | same | same | same |
| Arrow glyph | hidden | `controlStrong.default` | `text.secondary` | `text.secondary`, scaled to 0.875 | `controlStrong.disabled` |
| Arrow button fill | — | `subtle.transparent` | `subtle.transparent` (the button states only change the glyph) | same | same |
| Whole bar | — | — | — | — | opacity 0.5 |

The thumb has no separate hover or pressed colour in the default template (the `ScrollBarThumbFill*` brushes all map to `ControlStrongFillColorDefault`).

### Transitions *(WinUI `ScrollBar_themeresources.xaml`, `ScrollViewer_themeresources.xaml`, `ScrollView.h`)*

| Change | Delay | Duration | Curve |
|---|---|---|---|
| Collapsed → Expanded (pointer enters the bar): thumb 8 → 12 wide, offset 2 → 0 | 400 ms (`ScrollBarExpandBeginTime`) | 167 ms (`ScrollBarExpandDuration`) | (0, 0, 0, 1) |
| … track and arrows fade in | 400 ms | 83 ms (`ScrollBarOpacityChangeDuration`) | linear |
| Expanded → Collapsed (pointer leaves): thumb 12 → 8, offset 0 → 2 | 500 ms (`ScrollBarContractBeginTime`) | 167 ms (`ScrollBarContractDuration`) | (0, 0, 0, 1) |
| … track and arrows fade out | 500 ms | 83 ms | linear |
| Mouse / panning indicator → none | 2 s after the last activity (`ScrollViewerSeparatorContractDelay`; ScrollView `s_noIndicatorCountdown` = 2000 ms). Never while the pointer is over a bar. | thumb fades over 83 ms | linear |
| Corner square in / out | 400 ms in / 2 s out | 100 ms (`ScrollViewerSeparatorExpandDuration`) | linear |
| Disabled | — | thumb colour at 83 ms, thumb opacity → 0 over 83 ms | linear |
| Arrow press scale | 16 ms after press | held while pressed | discrete |
| Reduced motion | `ExpandedWithoutAnimation`: expand and fade instantly (still after the 400 ms delay); hiding still waits 2 s. | | |

## 3. Interaction & keyboard

| Input | Behaviour |
|---|---|
| Wheel (ScrollViewer) | Per 120 wheel units: `min(floor(viewport), round(delta × max(48, round(0.15 × viewport)) / 120))` DIPs (`GetVerticalScrollWheelDelta`); horizontal wheel and Shift+wheel use the width. A 600-high viewport scrolls 90 per notch; anything under 320 high scrolls 48. |
| Arrow button | Scrolls one line (16 DIP, `ScrollViewerLineDelta`); auto-repeats every 50 ms (`Interval`) after the RepeatButton delay (WinUI default 250 ms *(unverified)*). |
| Click on the track | One viewport towards the click, repeating every 50 ms while held (`Interval`); stops when the thumb reaches the pointer *(derived: the large-change RepeatButton shrinks to zero)*. |
| Thumb drag | Moves the content proportionally. The bar stays expanded while dragging *(unverified)*. |
| Up / Down, Left / Right (ScrollViewer focused) | One line, 16 DIP (Left / Right swap in RTL). |
| Up / Down (ScrollView) | 15 % of the viewport (`smallScrollProportion`). |
| Page Up / Page Down | One viewport (ScrollViewer subtracts sticky header height; at least 16). |
| Home / End | Top / bottom (vertical), else left / right edge. |
| Tab | The scroll bars are never tab stops (`IsTabStop` False). The scroller takes focus only when it has no focusable content *(Our rule)*. |
| Focus change inside | Bring the newly focused element into view (`BringIntoViewOnFocusChange` true). |

Keyboard and wheel scrolling animate in WinUI (DirectManipulation). *(Our rule)*: animate keyboard and wheel scrolls over `motion.duration_ms.controlNormal` (250 ms) with `fastOutSlowIn`, and snap under reduced motion; dragging the thumb never animates.

## 4. Accessibility (UIA)

| Element | ControlType | Patterns / properties |
|---|---|---|
| ScrollViewer / ScrollView | `Pane` | `Scroll`: `HorizontallyScrollable` / `VerticallyScrollable`, `Horizontal/VerticalScrollPercent` (0–100, or −1 when not scrollable), `Horizontal/VerticalViewSize` (viewport / extent × 100), `Scroll(…)` and `SetScrollPercent`. Raise property changes for the percentages when the view changes. |
| ScrollBar | `ScrollBar` | `RangeValue` (from RangeBase). `IsContentElement` false. Orientation Vertical / Horizontal. Arrow buttons and thumb are not separate UIA elements (thumb is Raw). |

**High contrast:** thumb `buttonText` in every state (the HC `ScrollBarThumbFillPointerOver/Pressed` brushes, `highlight`, are not referenced by the default template); disabled thumb `grayText`. Track `window` (1 DIP stroke, transparent). Arrows `buttonText`, hover and pressed `highlight`, disabled `grayText`; arrow button fill stays transparent (the HC hover/pressed button brushes are also unreferenced). Panning bar: `buttonText` (disabled `grayText`). *(Our rule)*: draw the thumb `highlight` while hovered or dragged so HC users see the affordance. Drop the acrylic and the 0.5 opacity.

## 5. Edge cases

- **Content fits:** the bar's computed visibility is Collapsed (`Auto` visibility); no bar, no corner square, `…Scrollable` false.
- **Very long content:** the thumb stops shrinking at 30; the ratio between thumb position and offset still holds.
- **Both bars:** each bar's track ends before the 12 × 12 corner *(derived)*.
- **Scroll chaining:** at the edge, wheel input passes to the outer scroller (`ScrollingChainMode` Auto).
- **Disabled scroller:** bars draw at 0.5 opacity and the thumb fades out; wheel and keys do nothing.
- **Overlay over content:** content under the bar stays hit-testable while the bar is in the panning or none state; reserve 14 DIP (12 + 2 × 1 margin) of padding in list-like content only if items have trailing controls *(Our rule)*.

Sources: microsoft-ui-xaml (MIT) `controls/dev/CommonStyles/ScrollBar_themeresources.xaml`, `controls/dev/CommonStyles/ScrollBar_themeresources_perf2026.xaml`, `controls/dev/CommonStyles/ScrollViewer_themeresources.xaml`, `controls/dev/CommonStyles/CommonStyles.vcxitems`, `controls/dev/CommonStyles/CornerRadius_themeresources.xaml`, `controls/dev/CommonStyles/Common_themeresources_any.xaml`, `controls/dev/Materials/Acrylic/AcrylicBrush_themeresources.xaml`, `controls/dev/dll/XamlControlsResources.cpp`, `controls/dev/ScrollView/ScrollView.h`, `controls/dev/ScrollView/ScrollView.cpp`, `controls/dev/ScrollView/ScrollView_themeresources.xaml`, `dxaml/xcp/dxaml/lib/ScrollViewer_Partial.h`, `dxaml/xcp/dxaml/lib/ScrollViewer_Partial.cpp`, `dxaml/xcp/dxaml/lib/ScrollContentPresenter_Partial.cpp`, `dxaml/xcp/dxaml/lib/ScrollBar_Partial.cpp`, `dxaml/xcp/dxaml/lib/ScrollViewerAutomationPeer_Partial.cpp`, `dxaml/xcp/dxaml/lib/ScrollBarAutomationPeer_Partial.cpp`, `dxaml/xcp/dxaml/themes/generic.xaml` (HighContrast `SystemControl*` brushes).
