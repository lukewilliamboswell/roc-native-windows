# Link: Hyperlink (inline) and HyperlinkButton

WinUI has two link controls:

- **Hyperlink:** an inline text element inside a TextBlock or RichTextBlock. It flows and wraps with the surrounding text and has no box.
- **HyperlinkButton:** a standalone button-shaped control that looks like link text. It uses the same box geometry as `button.md` and shows a subtle fill on Hover and Pressed.

Token names refer to `tokens.json`. Light and Dark use the same token names. All values are *(WinUI provenance)*. This spec uses the plain `HyperlinkButton_themeresources.xaml` (the default set; `*_perf2026.xaml` is opt-in via `XamlChangeId::DefaultStyleOptimizations`, has the same values and differs only in mechanics). `Hyperlink_themeresources.xaml` is the one file in both sets.

| Use | Control |
|---|---|
| Link inside a sentence or paragraph | Hyperlink |
| Standalone action or navigation ("Learn more", "Privacy statement") | HyperlinkButton |

## 1. Anatomy & geometry (DIPs)

### Hyperlink (inline)

| Part | Value |
|---|---|
| Box | None. Takes the font, size and line height of the surrounding text run, and wraps with it. |
| Underline | `UnderlineStyle` default **Single**. Drawn at **Rest** only (see section 2). Thickness and offset come from the font's underline metrics *(unverified)*. |
| Cursor | Hand (`MouseCursorHand`) over the link runs |
| Hit target | The glyph runs of the link, on every line it wraps onto |
| Focus visual | System focus rectangle around the link's text runs; geometry *(unverified)*. *(Our rule: the two-ring visual from `button.md` around each line fragment's bounds, radius 0.)* |

### HyperlinkButton

| Part | Value |
|---|---|
| Height / padding / radius | Same as Button: padding `ButtonPadding` 11,5,11,6 inside a 1 DIP border, which is **12 / 6 / 12 / 7 measured from the border box**. Corner radius 4. *(Our rule: use the `button.md` box, 32 high, so link buttons line up with buttons.)* |
| Min width | None (WinUI sets none), unlike Button's 120 |
| Border | 1 DIP, always `subtle.transparent` |
| Label | `typography.ramp.body` (14/20). **No underline** in any state (the template has none). |
| Focus visual margin | −3 (the ring sits 3 outside the border box, like Button) |

## 2. State matrix

### Hyperlink (inline)

| State | Text | Underline |
|---|---|---|
| Rest | `accentText.primary` | Yes |
| Hover | `accentText.secondary` | **No** (`HyperlinkUnderlineVisible` = False) |
| Pressed | `accentText.tertiary` | **No** |
| Keyboard focus | Rest colours plus focus visual | Yes |
| Disabled | WinUI has no disabled state for Hyperlink. *(Our addition: `accentText.disabled`, no underline, not focusable.)* | — |

- **Underline rule (WinUI 21H1+):** the underline appears only at Rest. It disappears on Hover and Pressed, except in High Contrast, where it always shows. `UnderlineStyle = None` turns it off everywhere.
- **Custom foreground:** if the app sets `Foreground`, Rest uses it, but Hover and Pressed still use the theme colours.
- **Visited:** there is no visited state and no visited colour, ever.

### HyperlinkButton

| State | Fill | Border | Text |
|---|---|---|---|
| Rest | `subtle.transparent` | `subtle.transparent` | `accentText.primary` |
| Hover | `subtle.secondary` | `subtle.transparent` | `accentText.secondary` |
| Pressed | `subtle.tertiary` | `subtle.transparent` | `accentText.tertiary` |
| Disabled | `subtle.disabled` | `subtle.transparent` | `accentText.disabled` |

### Focus (keyboard only)

HyperlinkButton uses the same focus visual as `button.md` (inner `stroke.focus.inner` 1, outer `stroke.focus.outer` 2, `radius.focusVisual` 7). For Hyperlink, see section 1.

### Transitions

| Change | Duration |
|---|---|
| HyperlinkButton fill | `controlFaster` 83 ms (`BrushTransition Duration="0:0:0.083"` on Background) |
| HyperlinkButton text colour | Snap (discrete) |
| Hyperlink text colour and underline | Snap |
| Reduced motion | Snap |

## 3. Interaction & keyboard

| Input | Hyperlink | HyperlinkButton |
|---|---|---|
| Pointer hover | Hover colour, underline off, hand cursor | Hover fill + colour |
| Pointer down | Pressed colour | Pressed; capture the pointer |
| Pointer up inside | Navigate: raise Click, then launch `NavigateUri` if set | Click (ClickMode Release), then launch `NavigateUri` if set |
| Enter | Key down → Pressed colour; **key up → navigate** | Key down → Pressed; key up → click (ButtonBase accepts Enter) |
| Space | Same as Enter | Same as Enter |
| Tab / Shift+Tab | Focusable (`IsTabStop` default true), in text order | One tab stop; skipped when disabled |
| Another key / focus loss before key up | *(Our rule: no navigation)* | No click (another key cancels the press) |

- Both navigate on **key up**, not key down, to avoid re-entrancy. Auto-repeat never fires more than once.
- Launching a URI calls the shell (`ShellExecute`-style launcher); the app's Click handler runs first.
- On focus, a TextBlock selection that lies outside the link collapses to the link start. *(Read from `Hyperlink.cpp`; verify the trigger in Gallery.)*

## 4. Accessibility (UIA)

| Property | Hyperlink | HyperlinkButton |
|---|---|---|
| ControlType | `Hyperlink` | `Hyperlink` |
| ClassName | "Hyperlink" | "Hyperlink" (WinUI reports the same class name for both) |
| Name | Link text (or explicit name) | Content text (or explicit name). Icon-only content needs an explicit name. |
| Patterns | `Invoke` | `Invoke` |
| Value / HelpText | *(Our addition: expose `NavigateUri` as HelpText or Value so screen readers can read the target.)* | same |
| Content element | Yes, unless AccessibilityView is overridden | Yes |
| IsEnabled | No disabled state in WinUI *(unverified)* | false when Disabled |

**High contrast:**

| State | Hyperlink text | HyperlinkButton text | HyperlinkButton fill / border |
|---|---|---|---|
| Rest | `hotlight` | `hotlight` | transparent / transparent |
| Hover | `windowText` | `windowText` | transparent / transparent |
| Pressed | `highlight` | `highlight` | transparent / transparent |
| Disabled | — | `grayText` | transparent / transparent |

In HC the inline Hyperlink keeps its underline in **every** state. HyperlinkButton has no underline in HC either (template). *(Our addition: in HC, also underline HyperlinkButton on Hover so the hover state reads without colour.)* Focus visual: outer `windowText`, inner `window`.

## 5. Edge cases

- **Wrapping inline link:** hover and pressed apply to every fragment of the link at once. Each fragment gets its own focus rectangle.
- **Adjacent links:** keep at least one space between them. Two links with no space between them read as one.
- **Link on accent or coloured backgrounds:** `accentText.*` assumes a neutral surface. On accent fills, use `textOnAccent.primary` and keep the underline. *(Our rule.)*
- **HyperlinkButton with long text:** single line by default; truncate with an ellipsis and keep the full text as the UIA Name. The hit target is at least 32 high.
- **Visited links:** none (see section 2). Do not add a visited colour.
- **Reference:** WinUI 3 Gallery → Basic input → HyperlinkButton; Text → TextBlock (inline Hyperlink).

Sources: microsoft-ui-xaml `controls/dev/CommonStyles/Hyperlink_themeresources.xaml` (`HyperlinkForeground*`, `HyperlinkUnderlineVisible` False), `controls/dev/CommonStyles/HyperlinkButton_themeresources.xaml` (brushes, template, 83 ms BrushTransition, FocusVisualMargin −3), `controls/dev/CommonStyles/HyperlinkButton_themeresources_perf2026.xaml`, `controls/dev/CommonStyles/CommonStyles.vcxitems` and `controls/dev/dll/XamlControlsResources.cpp` (resource-set selection), `controls/dev/CommonStyles/Button_themeresources.xaml` (`ButtonPadding` 11,5,11,6), `controls/dev/CommonStyles/CornerRadius_themeresources.xaml` (4), `controls/dev/CommonStyles/Common_themeresources_any.xaml` (AccentText* brushes), `dxaml/xcp/dxaml/themes/generic.xaml` (HC `SystemControlHyperlinkTextBrush` = Hotlight, `…PageTextBaseMedium` = WindowText, `…HighlightBaseMediumLow` = Highlight, `…DisabledBaseMediumLow` = GrayText), `dxaml/xcp/core/text/TextBlock/Hyperlink.cpp` (state colours, underline rule, Enter/Space on key up, custom foreground), `dxaml/xcp/core/text/TextBlock/TextBlock.cpp` (hand cursor), `dxaml/xcp/components/DependencyObject/DependencyProperty.cpp` (UnderlineStyle default Single), `dxaml/xcp/dxaml/lib/HyperLinkButton_Partial.cpp` (Click then NavigateUri), `dxaml/xcp/dxaml/lib/ButtonBase_Partial.cpp` and `dxaml/xcp/components/controls/KeyDownUp/inc/ButtonBaseKeyProcess.h` (Enter/Space), `dxaml/xcp/dxaml/lib/HyperlinkAutomationPeer_Partial.cpp`, `dxaml/xcp/dxaml/lib/HyperlinkButtonAutomationPeer_Partial.cpp`.
