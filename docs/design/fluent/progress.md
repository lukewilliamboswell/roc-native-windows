# Progress (ProgressBar, ProgressRing)

Not on the kit pages that were read. Every value is *(WinUI)* unless marked otherwise.
Token names refer to `tokens.json`. Light and Dark use the same token names.

## 1. Anatomy & geometry (DIPs)

### ProgressBar

| Part | Value |
|---|---|
| Control height | 3 (`ProgressBarMinHeight`). Vertically centred in its layout slot. |
| Width | No intrinsic width: stretches to its slot. Gallery samples use 130. |
| Track | 1 high (`ProgressBarTrackHeight`), full width, vertically centred in the 3-DIP box, radius 0.5 |
| Indicator | 3 high, radius 1.5 (`ProgressBarCornerRadius`), left-aligned (mirrors in RTL) |
| Border | 0 in Light/Dark; 1 in high contrast (`ProgressBarBorderThemeThickness`) |
| Clip | Track and indicators are clipped to the content box (width − padding, height − padding) |
| Range | Minimum 0, Maximum 100 by default |

Determinate indicator width = `(W − padding − border) × (Value − Min) / (Max − Min)`. If `Max == Min`, the width is 0.

Indeterminate uses two indicators, sized from the control width `W`:

| Indicator | Width | TranslateX keyframes (one 2.0 s loop, repeats forever) |
|---|---|---|
| 1 | 0.4 W | t=0: −0.4 W (jump) → t=1.5 s: 1.2 W, spline (0.4, 0, 0.6, 1) → held until 2.0 s |
| 2 | 0.6 W | t=0 to 0.75 s: held at −0.9 W → t=2.0 s: ≈ 1.0 W (0.6 W × 1.66), spline (0.4, 0, 0.6, 1) |

The track is hidden (opacity 0) in every indeterminate state, so only the moving 3-DIP segments show.

### ProgressRing

| Part | Value |
|---|---|
| Default size | 32 × 32. Minimum 16 × 16. The animation stretches to fill the box. |
| Common sizes | 16, 32 (default), 64 *(unverified: Fluent guidance, not in source)*. Gallery's determinate sample uses 60. |
| Indeterminate geometry | Authored at 80 × 80: ring radius 35, stroke 7.5, round caps. As a fraction of size `S`: centre-line radius 0.4375 S, stroke 0.09375 S. At 32: radius 14, stroke 3. |
| Determinate geometry | Authored at 32 × 32: radius 14.16, stroke 2.66 (8 × 1.77 and 1.5 × 1.77), round caps. Scale linearly with size. |
| Track ring | Full circle with the same geometry, painted with the Background brush (transparent by default) |
| Hit testing | None: `IsHitTestVisible = false`, not a tab stop |

The ring is a Lottie / AnimatedVisual (`ProgressRingIndeterminate`, `ProgressRingDeterminate`). Reproduce it with two arcs:

| Indeterminate (2.0 s loop, `PlayAsync(0, 1, loop)`) | Value |
|---|---|
| Whole arc rotation | 0° → 450° (0–1 s) → 900° (1–2 s), easing cubic-bezier(0.167, 0.167, 0.833, 0.833) |
| 0–1 s | Arc head grows: trim end 0 → 0.5 (0° → 180° sweep), tail fixed at 0. Same easing. |
| 1–2 s | Arc tail catches up: trim start 0 → 0.5, head fixed at 0.5. Same easing. |

| Determinate | Value |
|---|---|
| Sweep | Trim end = `(Value − Min) / (Max − Min)`. The arc starts at 12 o'clock and runs clockwise *(unverified: read from the Lottie geometry)*. |
| Value increases | Animate from the old fraction to the new one at the Lottie's rate: a full 0 → 1 sweep takes 2.0 s, so a Δ of 0.25 takes 0.5 s. |
| Value decreases | Snap to the new value (`SetProgress`), no animation. |

## 2. State matrix

### ProgressBar

| State | Indicator | Track |
|---|---|---|
| Determinate | `accent.default` | `stroke.controlStrong.default` † |
| Paused (`ShowPaused`) | `system.caution` | `stroke.controlStrong.default` |
| Error (`ShowError`, wins over Paused) | `system.critical` | `stroke.controlStrong.default` |
| Indeterminate | `accent.default` (two moving segments) | hidden |
| Indeterminate + Paused | One full-width 3-DIP bar in `system.caution` | hidden |
| Indeterminate + Error | One full-width 3-DIP bar in `system.critical` | hidden |

† WinUI uses the *Color* `ControlStrongStrokeColorDefault` = `stroke.controlStrong.default` (#00000072 light, #FFFFFF8B dark).

There is no focus visual: a ProgressBar is not a tab stop.

### ProgressRing

| State | Arc | Track ring | Visible |
|---|---|---|---|
| `IsActive = true`, indeterminate | `accent.default` | `control.transparent` | yes, looping |
| `IsActive = true`, determinate | `accent.default` | `control.transparent` | yes |
| `IsActive = false` | — | — | opacity 0, player stopped, hidden from UIA |

### Transitions (ProgressBar)

| From → To | Animation |
|---|---|
| Determinate value change | Indicator slides from its old width (`RepositionThemeAnimation`, system theme timing *(unverified duration)*) |
| Determinate → Paused / Error, and back | Indicator colour, 167 ms (= `motion.duration_ms.controlFast`), linear |
| Indeterminate → Indeterminate Paused / Error | Indicator 2 widens to 100 %, runs off to its end position (≈ 1.0 W) by 167 ms (spline (1, 1, 0, 1)), jumps to −0.9 W, then slides in to x = 0 by 750 ms, spline (0, 0, 0, 1). Colour → caution / critical in 167 ms. |
| Indeterminate Paused / Error → Indeterminate | Indicator 1 hidden at once. Indicator 2 slides off to 1.2 W in 333 ms, spline (1, 0, 1, 1). Then the loop restarts. |
| Indeterminate → Determinate | Indicators and track fade in (`FadeInThemeAnimation`, system timing *(unverified duration)*) |

### Reduced motion
WinUI does not check the system animation setting in ProgressBar, ProgressRing or AnimatedVisualPlayer (searched the source for it). *Our rule:* when `SPI_GETCLIENTAREAANIMATION` is FALSE, snap every **transition** (colour, reposition, fade) to its end state. Keep the indeterminate loops: they are the only signal that work is in progress. If an app needs a static busy indicator, show a determinate bar or text instead.

## 3. Interaction & keyboard

| Input | Behaviour |
|---|---|
| Pointer | None. Both controls are display-only (ring: `IsHitTestVisible = false`). |
| Keyboard | Not tab stops (`IsTabStop = false`). No keys. |
| Value updates | The app sets Value / IsIndeterminate / ShowPaused / ShowError. Error takes priority over Paused. |

## 4. Accessibility (UIA)

| Property | ProgressBar | ProgressRing |
|---|---|---|
| ControlType | `ProgressBar` | `ProgressBar` (LocalizedControlType "ProgressRing") |
| ClassName | `ProgressBar` | `ProgressRing` |
| Name | App name, prefixed with "Error" / "Paused" / "Busy" for error, paused and indeterminate. WinUI joins them with no separator. *Our rule:* use "Busy, " + name (comma and space). | Active + indeterminate: "Busy " + name. Otherwise the app name. |
| Patterns | `RangeValue` only when determinate: Value, Minimum, Maximum, `IsReadOnly = true`, SmallChange / LargeChange = NaN. Indeterminate: no pattern. | Same rule |
| Events | Raise `RangeValue.Value` property-changed on value change. Raise `Name` property-changed when the status prefix changes. *(Our rule: WinUI does not raise the Name change.)* | Same. When `IsActive` goes false, the ring leaves the Control and Content views (`AccessibilityView = Raw`). |
| IsKeyboardFocusable | false | false |
| High contrast | Indicator `highlight`; track `window`; border 1 DIP `windowText` (it appears only in HC); paused `windowText`; error `hotlight`. | Arc `highlight`; track ring `button` |

Error and paused colours collapse to non-colour cues in HC (`windowText`, `hotlight`). Expose the state through the Name prefix, never by colour alone.

## 5. Edge cases

- **Max == Min:** determinate width 0 (WinUI treats it as an error case). No exception.
- **Value outside [Min, Max]:** clamp to the range (RangeBase coercion).
- **Hidden bar:** WinUI updates the indeterminate state only while the bar is visible. Stop the loop timer while hidden or minimised to save power. *(Our rule.)*
- **Width changes while indeterminate:** recompute the 0.4 W / 0.6 W sizes and keyframe positions from the new width.
- **Ring sizes below 16** are clamped by MinWidth / MinHeight. Keep the stroke proportional; never draw thinner than 1 device pixel.
- **RTL:** the bar fills from the right, and the indeterminate segments travel right to left.
- **Reference:** WinUI 3 Gallery → Status and info → ProgressBar / ProgressRing.

Sources: microsoft-ui-xaml `controls/dev/ProgressBar/{ProgressBar.xaml, ProgressBar_themeresources.xaml, ProgressBar.cpp, ProgressBarAutomationPeer.cpp, ProgressBarAutomationPeer.h, Strings/en-us/Resources.resw}`; `controls/dev/ProgressRing/{ProgressRing.xaml, ProgressRing_themeresources.xaml, ProgressRing.cpp, ProgressRingAutomationPeer.cpp, ProgressRingAutomationPeer.h, AnimatedVisuals/ProgressRingIndeterminate.cpp, AnimatedVisuals/ProgressRingDeterminate.cpp, Strings/en-us/Resources.resw}`; `controls/dev/CommonStyles/Common_themeresources_any.xaml`; `dxaml/xcp/dxaml/themes/generic.xaml` (HC `SystemControlHighlightAccentBrush`, `SystemControlBackgroundBaseLowBrush`); WinUI-Gallery `WinUIGallery/Samples/ProgressBar`, `Samples/ProgressRing`.
