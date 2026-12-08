# Badge (InfoBadge)

Not on the kit pages that were read. Every value is *(WinUI)* unless marked otherwise.
Token names refer to `tokens.json`. Light and Dark use the same token names.

## 1. Anatomy & geometry (DIPs)

A filled pill or circle with no border. Corner radius = `ActualHeight / 2` unless the app sets one. If the measured width is less than the height, the width is raised to the height, so short badges are perfect circles.

| Variant | Chosen when | Size | Content |
|---|---|---|---|
| Dot | `Value = −1` and no icon | 4 × 4 (MinWidth / MinHeight 4). The app may set a larger size. | none |
| Value (number) | `Value ≥ 0` (takes priority over an icon) | Height 16 (`InfoBadgeMaxHeight`). Width = text + 8, never less than 16. | Integer text, 11 DIP (`typography.ramp.badge`), margin L/T/R/B 4 / 0 / 4 / 2 |
| Font icon (Attention, Informational) | `IconSource` is a `FontIconSource` | 16 × 16 | Glyph scaled into the box left by style padding 0 / 4 / 0 / 2 and icon margin 4 / 0 / 4 / 2: about 8 × 8 |
| Symbol icon (Success, Caution, Critical) | other `IconSource` | 16 × 16 | Glyph scaled into an 8 × 8 box (icon margin 4 on every side) |

`Value < −1` is rejected (WinUI throws out-of-bounds). WinUI shows the full integer: there is no "99+" cap. *Our rule:* show values above 99 as "99+" and keep the exact number in UIA.

### Severity glyphs (Segoe Fluent Icons)

| Style | Glyph |
|---|---|
| Attention | U+EA38 |
| Informational | U+F13F |
| Success | Symbol `Accept`, U+E10B |
| Caution | Symbol `Important`, U+E171 |
| Critical | Symbol `Cancel`, U+E10A |

### Placement on another control

| Host | Position |
|---|---|
| NavigationViewItem, expanded pane | Own column after the label, vertically centred |
| NavigationViewItem, closed compact pane | Top-right of the item, margin T 2 / R 2 |
| NavigationViewItem, top navigation | Top-right of the icon, margin L −16 / R 2 / B 13 (overlaps the icon) |
| Arbitrary control (Gallery pattern) | Overlay in the host's content grid, aligned top-right, 0 margin. The host's hit target is unchanged. |

## 2. State matrix

Badges have no interactive states (no hover, press or focus).

| Style | Fill | Text / glyph |
|---|---|---|
| Default (no style) | `accent.default` | `textOnAccent.primary` |
| Attention | `system.attention` | `textOnAccent.primary` |
| Informational | `system.solidNeutral` | `textOnAccent.primary` |
| Success | `system.success` | `textOnAccent.primary` |
| Caution | `system.caution` | `textOnAccent.primary` |
| Critical | `system.critical` | `textOnAccent.primary` |

Notes
- WinUI's Attention brush is the live system accent (`SystemAccentColor` in Light, `SystemAccentColorLight2` in Dark). The kit's `system.attention` is that accent's default value. At runtime substitute the system accent, as for `accent.default`.
- Every style uses the same foreground. Dark-theme text is black on the light fills, by design.

### Transitions
Variant and value changes snap: there is no animation in the template. Show and hide are up to the host (the Gallery fades opacity). *Our rule:* when the host animates showing, use `motion.duration_ms.controlFast` and respect reduced motion.

## 3. Interaction & keyboard

| Input | Behaviour |
|---|---|
| Pointer | None: clicks go to the host control underneath. |
| Keyboard | Not a tab stop (`IsTabStop = false`). |

## 4. Accessibility (UIA)

WinUI's InfoBadge has no automation peer, so it adds nothing useful to the tree (at most a stray Text child holding the number *(verify with Inspect)*). WinUI's guidance (Gallery) is to put the information on the **host**: `AutomationProperties.Name="Inbox, 5 notifications"`.

| Property | Value *(our rules)* |
|---|---|
| Badge element | Not in the Control or Content view (`AccessibilityView = Raw`). |
| Host Name | Host label + ", " + count phrase ("5 notifications"; "New" for a dot; the severity word for an icon badge). The phrase is localised and supplied by the app; the toolkit provides a slot for it. |
| Host FullDescription / HelpText | Optional longer text, such as "Refresh required". |
| Count changes | Raise `Name` property-changed on the host. For an unsolicited change the user should hear, also raise a UIA notification (`ActionCompleted`, `ImportantMostRecent`), as the Gallery's `AnnounceActionForAccessibility` helper does. |
| Colour | Never the only carrier of severity. The Name phrase or the glyph must say it too. |
| High contrast | Default style: fill `highlight`, text `highlightText`. Severity styles: fill `windowText` (all `SystemFillColor*Brush` map to WindowText in HC); keep text `highlightText` as WinUI does, and check contrast against `windowText` (*verify*: could be low in some themes; fall back to `window` text if so). |

## 5. Edge cases

- **Value 0** shows "0" (Value variant). Use −1 to hide the number.
- **Large numbers:** the pill grows; it is never clipped horizontally. With our "99+" rule, width = "99+" text + 8.
- **Host smaller than the badge:** the badge overflows the host's top-right corner. Do not clip it to the host.
- **Custom background** (Gallery uses #C42B1C): accept any fill, but keep the 16 / 4 sizes.
- **RTL:** placement mirrors (top-left), and the glyph is not mirrored.
- **Reference:** WinUI 3 Gallery → Status and info → InfoBadge.

Sources: microsoft-ui-xaml `controls/dev/InfoBadge/{InfoBadge_themeresources.xaml, InfoBadge.cpp, InfoBadge.idl}`; `controls/dev/NavigationView/NavigationView_themeresources.xaml` (InfoBadgePresenter placement); `controls/dev/CommonStyles/Common_themeresources_any.xaml` (SystemFillColor* in Light/Dark/HC); `dxaml/xcp/dxaml/themes/generic.xaml` (HC `SystemControlHighlightAltChromeWhiteBrush`, `SystemControlHighlightAccentBrush`); `dxaml/xcp/tools/XCPTypesAutoGen/XamlOM/Model/Microsoft.UI.Xaml.Controls.cs` (Symbol codepoints); WinUI-Gallery `WinUIGallery/Samples/InfoBadge/*.txt`, `WinUIGallery/Helpers/UIHelper.cs`.
