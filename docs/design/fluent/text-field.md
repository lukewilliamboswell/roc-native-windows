# Text field (TextBox)

Kit component: `Text Box / Text Box` (Text fields page, 26 variants: Mode × Typing × Text Entered × Text Selected × Focus × Header × State × "State 2" (clear-button state)).
Token names refer to `tokens.json`.
WinUI cross-check: `TextBox_themeresources.xaml` (the default dictionary; `_perf2026` has the same keys and values but replaces storyboards with setters, and loads only on opt-in), with fallbacks from `dxaml/xcp/dxaml/themes/generic.xaml`.

## 1. Anatomy & geometry (DIPs)

| Part | Value | WinUI check |
|---|---|---|
| Height | 32 (single line) | ✔ `TextControlThemeMinHeight` = 32. |
| Default width | No intrinsic width; size to the layout. Minimum 64. Kit: 160 default. | ✔ `TextControlThemeMinWidth` = 64. |
| Corner radius | 4 | ✔ `ControlCornerRadius`. |
| Border | 1 DIP | ✔ `TextControlBorderThemeThickness` = 1. |
| Text inset (border included) | L 11 / T 6 / R 7 / B 7; R 39 while the clear button shows (32 button column + 1 border + 6). Line box ≈ 19 → height 32. Kit: L 12 / T 5 / B 7, R 12 or 36. | ✔ `TextControlThemePadding` = 10,5,6,6 inside the 1 DIP border; text column excludes the `DeleteButton` column. |
| Text | `typography.ramp.body` (14/20) | ✔ 14, `ContentControlThemeFontFamily`. |
| Header (optional) | Above the box: `typography.ramp.body` (Normal weight), header colour in §2, wraps; 8 gap to the box. | ✔ `TextBoxTopHeaderMargin` = 0,0,0,8; FontWeight Normal; `TextWrapping` = Wrap. |
| Clear button (hit area) | Square: width = box height (32 × 32), flush with the right edge, full height. | `DeleteButton` Width 30 in the template, then resized to its height (`TextBox::OnDeleteButtonSizeChanged`). Kit: 32 × 28 at (right − 34, 2). |
| Clear button (visual) | 28 × 24 at radius 4, inset 4 from top, right and bottom, 0 on the left (so x = right − 32 … right − 4, y = 4 … 28). `Clear` glyph U+E894 at 12 DIP (`icon.small_dip`) centred. | ✔ `TextBoxInnerButtonMargin` = 0,4,4,4; `TextBoxIconFontSize` = 12. Same visual rect as the kit. |
| Focus underline | 2 DIP at the bottom edge, inside the border box, following the bottom corners (radius 4). The text does not move. | ✔ Focused sets `BorderThickness` = `TextControlBorderThemeThicknessFocused` (1,1,1,2). The content margin binds to the control's own BorderThickness (1), so the text stays put. |
| Focus visual | None. The underline is the focus indicator. | ✔ `UseSystemFocusVisuals` = `IsApplicationFocusVisualKindReveal` (false by default). |
| Selection highlight | Text line height × selected glyph run. | — |

## 2. State matrix

"Focused" means keyboard focus (caret visible). Hover over a focused box does not change it.

| State | Fill | Border | Placeholder | Entered text |
|---|---|---|---|---|
| Rest | `control.default` | `elevationBorder.textControl` (1 DIP `stroke.control.default`; bottom 1 DIP `stroke.controlStrong.default`) | `text.secondary` | `text.primary` |
| Hover | `control.secondary` | `elevationBorder.textControl` | `text.secondary` | `text.primary` |
| Focused (incl. Pressed while focused) | `control.inputActive` | top and sides 1 DIP `stroke.control.default`; bottom: 2 DIP `accent.default` underline (`elevationBorder.textControlFocused`) | `text.secondary` | `text.primary` |
| Disabled | `control.disabled` | `stroke.control.default` (flat, all sides) | `text.disabled` | `text.disabled` |

All ✔ against `TextControl{Background,BorderBrush,PlaceholderForeground,Foreground}{,PointerOver,Focused,Disabled}`.
- Rest bottom edge: the stroke resource `ControlStrongStrokeColorDefault` (#72000000 light) = `stroke.controlStrong.default`; `elevationBorder.textControl` already encodes it. (Was `controlStrong.default`, a fill token.)
- Disabled text: WinUI `TemporaryTextFillColorDisabled` (#5C010101 light, #5DFEFEFE dark); renders identically to `text.disabled`, so use that token.

| Header state | Colour | WinUI resource |
|---|---|---|
| Enabled | `legacy.baseHigh` (`SystemControlForegroundBaseHighBrush`): #000000FF light / #FFFFFFFF dark. Kit: `text.primary` (#000000E4 light; same in dark). | `TextControlHeaderForeground` |
| Disabled | `legacy.baseMediumLow` (`SystemControlDisabledBaseMediumLowBrush`): #00000066 / #FFFFFF66. Closest existing: `text.disabled` (#5C alpha). | `TextControlHeaderForegroundDisabled` |

Text selection: fill `accent.selectedTextBackground` ✔ (`TextControlSelectionHighlightColor` → `AccentFillColorSelectedTextBackgroundBrush`), selected glyphs `textOnAccent.selectedText` *(kit: WinUI has no XAML value; RichEdit draws them)*. When the box loses focus, the selection is hidden ✔: `TXTBIT_HIDESELECTION` is on unless `SelectionHighlightColorWhenNotFocused` is set (`dxaml/xcp/core/native/text/Controls/TextBoxBase.cpp`).

Caret: 1 DIP wide, `text.primary`, system blink rate (GetCaretBlinkTime). *(Not in WinUI XAML; RichEdit draws it.)*

The focus underline uses the **system accent** ✔ (the kit hard-codes blue): Light uses `SystemAccentColorDark1` and Dark/Default uses `SystemAccentColorLight2` (`TextControlElevationBorderFocusedBrush`), matching `accent.default`.

Read-only: WinUI's template has no read-only state, so a read-only box shows the normal Rest, Hover and Focused visuals, including the accent underline.

### Clear button ("State 2")

Shown only while all of these hold: the box is focused, not empty, not read-only, `TextWrapping` = NoWrap, not `AcceptsReturn`, and wider than 5 × font size (70 DIP at 14). ✔ `CTextBox::CanInvokeDeleteButton` and `ArrangeOverride` (`dxaml/xcp/core/native/text/Controls/TextBox.cpp`).

| State | Fill | Glyph |
|---|---|---|
| Rest | `subtle.transparent` | `text.secondary` |
| Hover | `subtle.secondary` | `text.secondary` |
| Pressed | `subtle.tertiary` | `text.tertiary` |

✔ `TextControlButton{Background,Foreground}{,PointerOver,Pressed}`. The border is always transparent.

### Transitions

None. Every TextBox and clear-button state change snaps: the template uses only `DiscreteObjectKeyFrame KeyTime="0"` and has no `BrushTransition`. Corrected: was "`motion.duration_ms.controlFaster`". The focus underline appears immediately ✔.

## 3. Interaction & keyboard

| Input | Behaviour |
|---|---|
| Pointer down | Focus, place the caret at the hit glyph, start selection; capture the pointer. Drag extends the selection (auto-scrolls horizontally past the edges). *(RichEdit behaviour, not checked in source.)* |
| Double-click / triple-click | Select word / select all. *(verify: RichEdit-internal, not in WinUI source)* |
| Left / Right | Move the caret one grapheme. With Shift, extend the selection. With Ctrl, move by word. |
| Home / End | Caret to line start / end (with Shift: extend). |
| Backspace / Delete | Delete one grapheme. With Ctrl, delete a word. |
| Ctrl+A / C / X / V / Z / Y | Select all / copy / cut / paste (plain text, newlines stripped in single-line) / undo / redo. *(verify newline stripping: RichEdit-internal)* |
| Escape | No effect on the box. It bubbles to the parent; a `ContentDialog` closes on Escape key down (`ContentDialog_Partial.cpp`). *(verify that RichEdit does not consume it)* |
| Enter | Single-line: not consumed; a dialog's default button may take it (`ContentDialog_Partial.cpp`). Multi-line (`AcceptsReturn`): inserts a newline. `TextBoxBase::ShouldProcessKeyMessage` explicitly blocks Enter when `TextWrapping` = Wrap and `AcceptsReturn` = false. |
| Tab | Leaves the box. The clear button is **not** a tab stop ✔ (`IsTabStop="False"`). |
| Clear button click | Empties the text, keeps focus, raises TextChanged ✔ (`CTextBox::OnDeleteButtonClick` → `SetTextServicesBuffer(null)`; it re-checks `CanInvokeDeleteButton`, so a UIA invoke on a hidden button does nothing). Arrow cursor over the button. |
| IME | Composition text gets an underline (system IME colours). Candidate window anchored at the caret. |
| Right-click / Shift+F10 / Menu key | Context menu ✔ (`TextBoxBase.cpp` maps Shift+F10 to the context-menu key). Items (`TextCommandBarFlyout::GetTextBoxButtonsToAdd`): Cut (editable + selection), Copy (selection), Paste (editable + clipboard has content), Undo / Redo (editable + available), Select All (text not empty). Corrected: the old list had no Redo and showed items unconditionally. |

## 4. Accessibility (UIA)

| Property | Value |
|---|---|
| ControlType | `Edit` ✔ (`TextBoxAutomationPeer_Partial.cpp`); ClassName `TextBox`. |
| Name | Header text. Otherwise an explicit accessible name. **Never** the placeholder. *(Our rule.)* **WinUI:** explicit name, then LabeledBy, then Header, then **PlaceholderText** (`TextBox::GetPlainText`). |
| HelpText | Placeholder text, when the app gives no description. *(Our rule.)* **WinUI:** HelpText is only `AutomationProperties.HelpText`. The placeholder TextBlock is added to **DescribedBy** while it is visible (`TextBoxPlaceholderTextHelper.cpp`). |
| Patterns | `Value` (Value = text; IsReadOnly), `Text` (document range, selection, caret). `Text2`: *(verify)*. Password fields: no `Value` getter; `IsPassword = true`. |
| Events | `Text_TextChanged`, Value `ValueProperty` changed, `Text_TextSelectionChanged` ✔ (`dxaml/xcp/core/native/text/Controls/TextBox.cpp`), `AutomationFocusChanged`. |
| Clear button | **WinUI:** `AutomationProperties.AccessibilityView="Raw"`, so it is absent from the Control and Content views. It still gets ControlType `Button`, the localised Name "Delete" (`UIA_TEXTBOX_DELETE`) and the Invoke pattern, and it is not keyboard focusable. Corrected: Name was "Clear" and the button was implied to be exposed. *(Our rule: match WinUI and keep it Raw.)* |

### High contrast

From the `HighContrast` dictionary of `TextBox_themeresources.xaml`, falling back to `generic.xaml` HighContrast for keys it does not override. Token keys are `color.highContrast.<theme>.*`.

| State | Fill | Border | Text | Placeholder | Header |
|---|---|---|---|---|---|
| Rest | `button` | 1 DIP `buttonText` | `buttonText` | `windowText` | `buttonText` |
| Hover | `button` | 1 DIP `highlight` | `buttonText` | `windowText` | `buttonText` |
| Focused | `button` | **2 DIP all sides** `highlight` | `buttonText` | `buttonText` | `buttonText` |
| Disabled | `button` | 1 DIP `grayText` | `grayText` | `grayText` | `grayText` |
| Selection | `highlight` fill (`TextControlSelectionHighlightColor` → `SystemControlHighlightAccentBrush`) | — | glyphs: *(verify, RichEdit)* | — | — |
| Clear button | Rest / Hover transparent, Pressed `highlight` | none | glyph Rest `buttonText`, Hover `highlight`, Pressed `highlightText` | — | — |

Corrected from the old guess, which had fill `window`, text `windowText`, a 2 DIP `highlight` bottom-only focus border and a `grayText` placeholder. In HC the focused border is 2 DIP on every side (`TextControlBorderThemeThicknessFocused` = 2 in `Common_themeresources.xaml`). The placeholder is `windowText`, not `grayText`.

## 5. Edge cases

- **Overflow:** single-line text scrolls horizontally to keep the caret visible. No ellipsis while focused. When unfocused, scroll back to the start. *(verify the scroll-back: RichEdit)*
- **Placeholder** shows only while the text is empty, even when focused.
- **Read-only:** normal (not Disabled) visuals, including the Focused underline. The caret is shown for selection *(verify)*. No clear button ✔. The context menu offers only Copy and Select All ✔.
- **Narrow width:** hide the clear button when the box is ≤ 5 × font size (70 DIP) wide ✔ (`CTextBox::ArrangeOverride`). Corrected: the old rule was "narrower than 12 + 36 + some text".
- **Multi-line / wrapping:** never show the clear button ✔.
- **Header with a required marker:** append " *" in `system.critical`. *(Kit has no such variant; Fluent 2 convention.)*
- **Reference:** WinUI 3 Gallery → Text → TextBox.

Sources: `controls/dev/CommonStyles/TextBox_themeresources.xaml`, `TextBox_themeresources_perf2026.xaml` (diffed only), `TextControlsCommon_themeresources.xaml`, `Common_themeresources.xaml`, `Common_themeresources_any.xaml`, `CornerRadius_themeresources.xaml`; `controls/dev/CommandBarFlyout/TextCommandBarFlyout.cpp`; `dxaml/xcp/dxaml/themes/generic.xaml`; `dxaml/xcp/dxaml/lib/TextBox_Partial.cpp`, `TextBoxAutomationPeer_Partial.cpp`, `TextBoxPlaceholderTextHelper.cpp`, `FrameworkElementAutomationPeer_Partial.cpp`, `ContentDialog_Partial.cpp`; `dxaml/xcp/core/native/text/Controls/TextBox.cpp`, `TextBoxBase.cpp`; `dxaml/xcp/dxaml/dllsrv/winrt/Microsoft.UI.Xaml.Common.rc` (all in microsoft-ui-xaml, MIT).
