# Button

Kit component: `Button / Button` (Basic input page, 200 variants: Mode × Style × Layout × Size × Focus × State).
Token names refer to `tokens.json` (`color.<theme>.*`, `elevationBorder.<theme>.*`). Light and Dark use the same token names.
WinUI cross-check: `Button_themeresources.xaml` (the default dictionary; the `_perf2026` variant is only loaded when the app opts into `XamlChangeId::DefaultStyleOptimizations`, see `controls/dev/dll/XamlControlsResources.cpp`, and has the same resource keys and values).

## 1. Anatomy & geometry (DIPs)

All values are measured from the outer border box (border included).

| Part | Standard | Compact touch (custom) | WinUI check |
|---|---|---|---|
| Height | 32 (no MinHeight: 6 + ≈19 + 7) | 24 visual, centred in a 40-high hit target (9 transparent above and below) *(kit)* | ✔ derived from `ButtonPadding` + text line. |
| Min width | 120 (96 content + 2 × 12) *(kit)* | content + 24 *(kit)* | WinUI has no value (`DefaultButtonStyle` sets no MinWidth). |
| Padding L/T/R/B (border included) | 12 / 6 / 12 / 7 (`ButtonPadding` 11,5,11,6 + 1 DIP border). Label line box ≈ 19 (Segoe UI Variable 14, no LineHeight set) → height 32. Kit: 12 / 5 / 12 / 7 around a 20 line. | 12 / 1 / 12 / 3 *(kit)* | ✔ WinUI. |
| Corner radius | 4 (`radius.control`) | 4 | ✔ `ControlCornerRadius` = 4. |
| Border | 1 DIP, see state matrix | same | ✔ `ButtonBorderThemeThickness` = 1. |
| Label | `typography.ramp.body` (14/20), centred horizontally | same | ✔ `ControlContentThemeFontSize` = 14, FontWeight Normal. |
| Icon (Icon Before / Icon After) | 16 × 16 glyph, `icon.standard_dip`; 8 gap to label; label row gets 2 DIP bottom padding, so icon + label row is 22 high and top/bottom padding is 5 / 5 *(kit)* | — | WinUI has no value (ContentPresenter only; the app lays out icon + text). |
| Icon only | 32 × 32 visual (radius 4), 16 glyph centred, inside a 40 × 40 hit target *(kit visual; the hit target is Our rule)* | — | WinUI does not enlarge the hit target. |
| Fill extent | Standard / Subtle: fill stops at the inner border edge | — | ✔ `BackgroundSizing` = `InnerBorderEdge`. |
| Fill extent (Accent) | Fill runs to the outer border edge, and the translucent elevation border is painted over it | — | ✔ `AccentButtonStyle` sets `BackgroundSizing` = `OuterBorderEdge`. |

Notes
- The 1 DIP top/bottom padding asymmetry (6 / 7) comes straight from WinUI's `ButtonPadding` (5 top, 6 bottom); do not re-derive it from the line box.

## 2. State matrix

`Text` also colours the icon glyph. Every row below was checked against the `Default`/`Light` ThemeDictionary of `Button_themeresources.xaml` (WinUI resource → our token).

### Standard (`DefaultButtonStyle`)

| State | Fill | Border | Text |
|---|---|---|---|
| Rest | `control.default` | `elevationBorder.control` | `text.primary` |
| Hover | `control.secondary` | `elevationBorder.control` | `text.primary` |
| Pressed | `control.tertiary` | `stroke.control.default` (flat) | `text.secondary` |
| Disabled | `control.disabled` | `stroke.control.default` (flat) | `text.disabled` |

All ✔ (`ButtonBackground*` → `ControlFillColor{Default,Secondary,Tertiary,Disabled}`; `ButtonBorderBrush*` → `ControlElevationBorderBrush`, `ControlStrokeColorDefault`; `ButtonForeground*` → `TextFillColor{Primary,Primary,Secondary,Disabled}`).

### Accent (`AccentButtonStyle`)

| State | Fill | Border | Text |
|---|---|---|---|
| Rest | `accent.default` | `elevationBorder.accentControl` | `textOnAccent.primary` |
| Hover | `accent.secondary` | `elevationBorder.accentControl` | `textOnAccent.primary` |
| Pressed | `accent.tertiary` | none (transparent) | `textOnAccent.secondary` |
| Disabled | `accent.disabled` | none (transparent) | `textOnAccent.disabled` |

WinUI `AccentButtonBorderBrushPressed` = `ControlFillColorTransparentBrush`. Kit: `stroke.control.onAccentDefault`.

### Subtle (`SubtleButtonStyle`)

WinUI ships this style, so it is not custom. Border = fill in every state.

| State | Fill (= border colour) | Text |
|---|---|---|
| Rest | `subtle.transparent` | `text.primary` |
| Hover | `subtle.secondary` | `text.primary` |
| Pressed | `subtle.tertiary` | `text.secondary` |
| Disabled | `subtle.transparent` | `text.disabled` |

WinUI `SubtleButtonBackgroundDisabled` = `SubtleFillColorTransparentBrush`.

### Focus (any style, keyboard focus only)

| Ring | Colour | Width | Position |
|---|---|---|---|
| Inner | `stroke.focus.inner` | 1 | touching the border box, outside it |
| Outer | `stroke.focus.outer` | 2 | outside the inner ring |
| Corner radius | — | — | 7 at the outermost edge (`radius.focusVisual`) |

✔ The button sets `FocusVisualMargin` = -3. The default `FocusVisualPrimaryThickness` is 2 (outer) and `FocusVisualSecondaryThickness` is 1 (inner) (`dxaml/xcp/components/DependencyObject/DependencyProperty.cpp`). The brushes are `FocusStrokeColorOuter`/`Inner` (`Common_themeresources.xaml`). The focus rect's radius is the control radius minus half the summed margin: 4 + 3 = 7 (`dxaml/xcp/components/FocusRect/FocusRectManager.cpp`, `AdjustCornerRadius`).

The focus visual does not change the fill. It combines with the current state (for example Hover + Focus).

### Transitions

| Property | Timing | Source |
|---|---|---|
| Fill (Background) | `motion.duration_ms.controlFaster` (83 ms) on every change, Disabled included | `<BrushTransition Duration="0:0:0.083" />` on the ContentPresenter (all three styles) |
| Border, Text | Snap (no transition) | `DiscreteObjectKeyFrame KeyTime="0"` |

Corrected: the old text said border and text also fade over 83 ms and that Disabled changes snap. WinUI animates only the fill, and it animates it into Disabled too.

## 3. Interaction & keyboard

WinUI source: `dxaml/xcp/dxaml/lib/ButtonBase_Partial.cpp` and `dxaml/xcp/components/controls/KeyDownUp/inc/ButtonBaseKeyProcess.h`. Default `ClickMode` = Release.

| Input | Behaviour |
|---|---|
| Pointer down (left) | Take focus with `FocusState_Pointer`, capture the pointer, enter Pressed. ✔ `OnPointerPressed`. |
| Pointer moves off while captured | Leave Pressed (show Rest); back inside → Pressed. ✔ `OnPointerMoved` sets `IsPressed` from `IsValidPointerPosition`. |
| Pointer up inside | Invoke once, then Hover. ✔ `OnPointerReleased` → `PerformPointerUpAction`. |
| Pointer up outside / capture lost | No invoke; Rest. ✔ `OnPointerCaptureLost` clears `IsPressed`. |
| Space | Key down → Pressed. Key up → invoke. Auto-repeat is ignored. Any other key down before the key up (Escape included) cancels with no invoke; so does focus loss. ✔ `KeyPress::ButtonBase::KeyDown/KeyUp`, `OnLostFocus`. |
| Enter | Invoke on key down. Do not re-invoke on auto-repeat. *(Our rule: no wait for key up.)* **WinUI:** Enter works exactly like Space (Pressed on key down, invoke on key up), because `ButtonBase` calls `SetAcceptsReturn(true)`. WinUI moved Enter to key up so that click handlers can open dialogs without re-entrancy. |
| Space/Enter while the pointer is captured | Ignored. ✔ (`KeyDown` checks `m_bIsPointerCaptured`.) |
| Tab / Shift+Tab | Focus is reached in tab order. Disabled buttons are skipped. |
| Default button in a dialog | Enter key down that the focused control does not handle invokes the dialog's default button, if that button is enabled. ✔ `ContentDialog_Partial.cpp` (`VirtualKey_Enter` → `ProgrammaticClick`). Escape runs the close action. |

Invoke never fires while Disabled (every handler checks `IsEnabled`). Clicking gives focus without showing the focus visual: it appears only after keyboard navigation (`FocusState_Pointer` versus `Keyboard`; in Win32, the `WM_UPDATEUISTATE` / UISF_HIDEFOCUS rules).

## 4. Accessibility (UIA)

| Property | Value |
|---|---|
| ControlType | `Button` ✔ (`ButtonAutomationPeer_Partial.cpp`) |
| Name | Explicit name, else LabeledBy, else the label text (`ButtonBaseAutomationPeer::GetNameCore` falls back to string Content). Icon-only buttons **must** set an explicit name. *(Our rule: use the tooltip text. WinUI does not fall back to the tooltip.)* |
| HelpText | Optional, from `AutomationProperties.HelpText` (`FrameworkElementAutomationPeer::GetHelpTextCore`). |
| Patterns | `Invoke`. Every click (pointer, keyboard or UIA) raises `Invoke_Invoked` ✔ (`Button_Partial.cpp` `OnClick`). A UIA Invoke on a disabled button returns `UIA_E_ELEMENTNOTENABLED`. |
| IsKeyboardFocusable / IsEnabled | false / false when Disabled. |

### High contrast

From the `HighContrast` ThemeDictionary of `Button_themeresources.xaml`, with SystemControl* brushes resolved through `dxaml/xcp/dxaml/themes/generic.xaml`. Token keys are `color.highContrast.<theme>.*`.

| Style / state | Fill | Border | Text |
|---|---|---|---|
| Standard & Subtle Rest | `button` | `buttonText` (Subtle: same) | `buttonText` |
| Hover | `highlightText` | `highlight` | `highlight` |
| Pressed | `highlightText` | `highlightText` | `highlight` |
| Disabled | `button` | `grayText` | `grayText` |
| Accent Rest | `highlight` | `highlight` | `highlightText` |
| Accent Hover | `buttonText` | `highlight` | `button` |
| Accent Pressed | `button` | `highlight` | `highlight` |
| Accent Disabled | `button` | `grayText` | `grayText` |
| Focus visual | — | outer 2 DIP `windowText`, inner 1 DIP `window` | — |

Corrected: Hover and Pressed were "fill `highlight`, text `highlightText`". WinUI inverts this: fill `highlightText`, text `highlight`. Disabled border was `grayText` and stays so. The focus visual uses `FocusStrokeColorOuterBrush` = WindowText and `Inner` = Window (`Common_themeresources_any.xaml`). Never use alpha in HC. Every state draws a solid 1 DIP border.

## 5. Edge cases

- **Long labels:** single line, no wrapping by default; truncate with an ellipsis when width is constrained, and keep the full label as the UIA Name. *(Our rule. WinUI clips the content and does not add an ellipsis by default.)*
- **Width:** grows with content above 120; never shrinks below 120 unless the layout forces it (then truncate, keep the 12 DIP side padding). *(kit: WinUI has no minimum)*
- **Icon glyph colour** follows the Text column in every state.
- **Narrow / icon-only:** hit target stays at least 40 × 40 even when the visual is 32 × 32. *(Our rule.)*
- **Disabled while pressed:** clear Pressed, PointerOver and the key-down flags immediately (`ButtonBase::ClearStateFlags`).
- **Reference:** WinUI 3 Gallery → Basic input → Button.

Sources: `controls/dev/CommonStyles/Button_themeresources.xaml`, `Button_themeresources_perf2026.xaml` (diffed only), `Common_themeresources.xaml`, `Common_themeresources_any.xaml`, `CornerRadius_themeresources.xaml`; `controls/dev/dll/XamlControlsResources.cpp`; `dxaml/xcp/dxaml/themes/generic.xaml`; `dxaml/xcp/dxaml/lib/ButtonBase_Partial.cpp`, `Button_Partial.cpp`, `ButtonAutomationPeer_Partial.cpp`, `ButtonBaseAutomationPeer_Partial.cpp`, `FrameworkElementAutomationPeer_Partial.cpp`, `ContentDialog_Partial.cpp`; `dxaml/xcp/components/controls/KeyDownUp/inc/ButtonBaseKeyProcess.h`; `dxaml/xcp/components/FocusRect/FocusRectManager.cpp`; `dxaml/xcp/components/DependencyObject/DependencyProperty.cpp` (all in microsoft-ui-xaml, MIT).
