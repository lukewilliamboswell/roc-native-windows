# InfoBar

Kit component: `Info Bar / Info Bar` (Status & info page, 48 variants: Mode × Layout {Single Line, Multi Line} × Severity × Action {None, HyperLink Button, Button}).
Token names refer to `tokens.json`.

Citations use repo-root-relative paths: `mux:` = microsoft/microsoft-ui-xaml, `ctk:` = CommunityToolkit/Windows, `gallery:` = WinUI-Gallery. WinUI values come from the default (non-`_perf2026`) resources, which are what WinUI loads unless an app opts in to `XamlChangeId::DefaultStyleOptimizations` (`mux:controls/dev/dll/XamlControlsResources.cpp`). InfoBar has no `_perf2026` variant.

## 1. Anatomy & geometry (DIPs)

Measured from the outer border box (1 DIP border included). WinUI is authoritative; WinUI resource values are inside the border, so the values below add 1 where that matters. "Kit:" notes record the Figma kit where it differs.

```
┌──────────────────────────────────────────────────────────────┐
│ [●] Title  Message text…  [ Action ]                  [ ✕ ] │   single line, 50 high
└──────────────────────────────────────────────────────────────┘
┌──────────────────────────────────────────────────────────────┐
│ [●] Title                                             [ ✕ ] │
│     Message text that wraps onto as many lines as it         │   multi line
│     needs…                                                    │
│     [ Action ]                                                │
└──────────────────────────────────────────────────────────────┘
```

| Part | Value (outer box) | Source; kit note |
|---|---|---|
| Border | 1, `stroke.card.default`; radius 4 | `InfoBarBorderBrush` = CardStrokeColorDefault, `InfoBarBorderThickness` 1, `ControlCornerRadius` 4 (`mux:controls/dev/InfoBar/InfoBar_themeresources.xaml`, `InfoBar.xaml`) |
| Single-line height | 50 minimum (48 inside the border); grows with content | `InfoBarMinHeight` 48 |
| Left inset (border → icon) | 17 | `InfoBarContentRootPadding` 16,0,0,0 inside the border. Kit: 16. |
| Top inset (border → title) | 15 | Title margin top 14 inside the border (`InfoBarTitleHorizontalOrientationMargin`, `…VerticalOrientationMargin`). Kit: 14. |
| Severity icon | Two stacked 16 DIP symbol-font glyphs: background circle `U+F136` in the severity colour, severity glyph on top. Icon top 17 from the outer edge, which centres it on the 20 DIP title line (15 + 10 = 17 + 8). | `InfoBarIconFontSize` 16, `InfoBarIconMargin` 0,16,14,16. Kit draws the same position as a 14 fill + 1 border circle with a 12 DIP glyph. |
| Icon → text gap | 14 | `InfoBarIconMargin` right 14. Kit: 13. |
| Title | `typography.ramp.bodyStrong`, `text.primary`, wraps on whole words | 14 SemiBold, `InfoBarTitleForeground` = TextFillColorPrimary, `WrapWholeWords` |
| Message | `typography.ramp.body`, `text.primary`, wraps on whole words | 14 Normal, TextFillColorPrimary |
| Title → message gap | single line: 12 horizontal; multi line: 4 vertical | `InfoBarMessageHorizontalOrientationMargin` 12,14,0,0; `…VerticalOrientationMargin` 0,4,0,0. Kit multi line: 0. |
| Text block top / bottom padding (multi line) | 15 top (to the title), 19 bottom | `InfoBarPanelVerticalOrientationPadding` 0,14,0,18 + border. Kit bottom: 15. |
| Action row (multi line) | 12 below the message, then the 19 bottom padding. Standard Button (see button.md) or Hyperlink Button; a Hyperlink Button gets a −12 left margin so its text lines up with the message, foreground `accentText.primary`. | `InfoBarActionVerticalOrientationMargin` 0,12,0,0; `InfoBarHyperlinkButtonMargin` −12,0,0,0; `InfoBarHyperlinkButtonForeground` = AccentTextFillColorPrimary. WinUI hosts one `ActionButton`; spacing between several actions is the app's layout (kit example: 8). Kit gap above: 1. |
| Action (single line) | After the message on the same row: 16 gap, top 8 inside the border (a 32 DIP button is centred in the 48 DIP row) | `InfoBarActionHorizontalOrientationMargin` 16,8,0,0 |
| Text column → close button | 16 | `InfoBarPanelMargin` 0,0,16,0 |
| Close button | 38 × 38 button in a 48 × 48 slot (5 margin all round), top-aligned, so centred on the first 48 DIPs; 6 from the top and right outer edges. Glyph `Cancel` (`U+E711`) in a 16 × 16 box. | `InfoBarCloseButtonSize` 38, `InfoBarCloseButtonGlyphSize` 16, `InfoBarCloseButtonStyle` (Margin 5). Kit: 40 visual, 12 glyph, 15 right inset. |
| Text column | Fills the space between icon and close button | `InfoBarPanel` in a `*` column |
| Custom content | Second row under the text column | `ContentArea`, Grid.Row 1, column 1 |

## 2. State matrix

### Severity (the bar itself has no hover/pressed states)

| Severity | Background | Icon circle (`U+F136`) | Icon glyph (kit layer name / WinUI codepoint) |
|---|---|---|---|
| Informational | `system.attentionBackground` (WinUI `InfoBarInformationalSeverityBackgroundBrush` = SystemFillColorAttentionBackground). The kit paints `background.card.secondary`; the two have the same values in Light and Dark in `tokens.json`. | `system.attention` | kit `AsteriskBadge12` / WinUI `U+F13F` (`InfoBarInformationalIconGlyph`, an "i") |
| Success | `system.successBackground` | `system.success` | kit `CheckmarkBadge12` / WinUI `U+F13E` |
| Warning | `system.cautionBackground` | `system.caution` | kit `ImportantBadge12` / WinUI `U+F13C` |
| Critical (Error) | `system.criticalBackground` | `system.critical` | kit `ErrorBadge12` / WinUI `U+F13D` |

At runtime use the WinUI codepoints in Segoe Fluent Icons (the kit's names are placeholder-font layer names). Source: `mux:controls/dev/InfoBar/InfoBar_themeresources.xaml`.

The icon glyph is `text.inverse` for every severity (WinUI `TextFillColorInverseBrush`: `#FFFFFFFF` Light, `#000000E4` Dark, matching `tokens.json`). Kit: `textOnAccent.primary`. Title and message are always `text.primary`. If the app sets `Foreground`, title and message use it (`ForegroundSet` state).

### Child controls
- **Close button:** WinUI uses the default Button template re-brushed with the AppBarButton brushes: Rest `subtle.transparent` → Hover `subtle.secondary` → Pressed `subtle.tertiary` → Disabled `subtle.disabled`; glyph `text.primary` / `text.primary` / `text.secondary` / `text.disabled` (`mux:controls/dev/CommonStyles/AppBarButton_themeresources.xaml`). This is the same as button.md's Subtle matrix. Plus the focus visual. Tooltip "Close" (localised).
- **Action button:** Standard Button matrix; Hyperlink Button uses `accentText.primary`.

### Transitions
Open and close: no animation. WinUI swaps the `InfoBarVisible` / `InfoBarCollapsed` states without transitions (`useTransitions=false`) and the layout jumps (`mux:controls/dev/InfoBar/InfoBar.cpp`, `UpdateVisibility`). Confirmed.

## 3. Interaction & keyboard

| Input | Behaviour |
|---|---|
| Tab | The bar takes no focus (`IsTabStop=False`). Tab order follows the template: action button, then any custom content, then the close button. |
| Close (click, Space, Enter on ✕) | Raises *CloseButtonClick*, sets the close reason to CloseButton and sets `IsOpen = false`, which raises *Closing* (cancellable). If cancelled, `IsOpen` goes back to true. Otherwise the bar collapses and raises *Closed* (`InfoBar.cpp`, `OnCloseButtonClick`, `RaiseClosingEvent`). Confirmed. |
| Focus after close | *(Our rule)* Move focus to the next focusable element. WinUI has no explicit focus handling here; it only collapses the element. |
| Programmatic close | Closing/Closed raised with reason = Programmatic (the reason resets to Programmatic each time the bar opens). Confirmed. |
| Open | WinUI's *Opened* event exists only in prerelease builds (`#ifdef MUX_PRERELEASE`). |
| `IsClosable = false` | No close button (`CloseButtonCollapsed` state); the text column takes its width. Confirmed. |
| Pointer | No hover effect on the bar body. Confirmed (no CommonStates group). |

## 4. Accessibility (UIA)

| Property | Value |
|---|---|
| ControlType | `StatusBar` (`InfoBarAutomationPeer::GetAutomationControlTypeCore`). Confirmed. ClassName `InfoBar`. |
| Landmark / dialog | WinUI sets `LandmarkType = Custom`, localised landmark type "InfoBar", and `IsDialog = True` (`InfoBar.xaml`, `InfoBar.cpp`). Mirror these. |
| Name | *(Our rule)* Title; when the title is empty, the message. WinUI does not override the name; it is empty unless the app sets `AutomationProperties.Name`. |
| Severity | Not shown visually. WinUI names the icon element "Error icon" / "Warning icon" / "Success icon" / "Informational icon" (localised) and puts that name at the start of the announcement. |
| Announcement on open | WinUI raises a UIA **Notification** event: kind `Other`, activity ID `InfoBarOpenedActivityId`, text "<icon name> <title> <message>" (format `%1 %2 %3`, e.g. "Error icon Title Message"). Processing `ImportantAll` for Error and Warning, `CurrentThenMostRecent` for Informational and Success (`InfoBarAutomationPeer.cpp`, `GetProcessingForSeverity`). Confirmed. *(Our rule: we may format it as "Error: Title, Message"; keep the processing kinds.)* No LiveRegion. |
| Announcement on close | WinUI also raises a Notification on close: text "InfoBar dismissed" (localised), activity ID `InfoBarClosedActivityId`, same processing-by-severity rule. Then the element is removed from the control view (`AccessibilityView = Raw`). |
| Close button | ControlType `Button`, Name "Close" (localised, unless the app named it), Invoke pattern, tooltip "Close". |
| High contrast | WinUI: background `window` for every severity; border **2 DIP** `buttonText` (`SystemControlTransientBorderBrush` → ButtonText); icon circle `highlight` with `highlightText` glyph; title and message `windowText`; hyperlink action `hotlight`. Close button: rest transparent with `buttonText` glyph, hover and pressed `highlight` fill with `highlightText` glyph, disabled `grayText`. The severity colour is lost, so the glyph shapes must stay distinct. |

## 5. Edge cases

- **Long message, single-line layout:** *(Our rule)* truncate with an ellipsis; apps that need the full text choose multi line. WinUI decides automatically: `InfoBarPanel` stacks vertically when the items' total width exceeds the space, when only one item is present, or when any item is taller than 48 DIPs in the horizontal layout (`mux:controls/dev/InfoBar/InfoBarPanel.cpp`, `MeasureOverride`). It never truncates.
- **Narrow width:** the icon and close button keep their size. *(Our rule)* the message shrinks first and the title truncates last. WinUI instead switches to the stacked layout and wraps title and message (`WrapWholeWords`).
- **No title:** the message starts where the title would, with no leading gap. Confirmed: `InfoBarPanel` ignores the leading margin of the first visible child.
- **Only one of title / message / action:** WinUI uses the stacked layout (one item counts as vertical).
- **No title, message or action:** WinUI moves custom content up into the first row (`NoBannerContent` state).
- **Hidden icon (`IsIconVisible = false`):** the text column starts at the left inset. A custom `IconSource` replaces the standard icon in the same 16 DIP slot.
- **Stacking:** several bars stack vertically with no gap (each brings its own border).
- **Reference:** WinUI 3 Gallery → Status & info → InfoBar.

Sources: `mux:controls/dev/InfoBar/InfoBar.xaml`, `InfoBar_themeresources.xaml`, `InfoBar.cpp`, `InfoBarPanel.cpp`, `InfoBarAutomationPeer.cpp`, `Strings/en-us/Resources.resw`; `mux:controls/dev/CommonStyles/AppBarButton_themeresources.xaml`; `mux:dxaml/xcp/dxaml/themes/generic.xaml` (HC brushes); `mux:controls/dev/dll/XamlControlsResources.cpp` (perf2026 selection); Figma Windows UI kit (geometry, kit column).
