# Expander

Kit component: `Expander / Expander` (Lists & collections page, 16 variants: Mode × Expanded × State).
Token names refer to `tokens.json`.

Citations use repo-root-relative paths: `mux:` = microsoft/microsoft-ui-xaml, `gallery:` = WinUI-Gallery. WinUI values come from the default `Expander.xaml` / `Expander_themeresources.xaml`. The `_perf2026` variants load only when an app opts in to `XamlChangeId::DefaultStyleOptimizations` (`mux:controls/dev/dll/XamlControlsResources.cpp`); their sizes, glyphs and storyboard timings are identical.

## 1. Anatomy & geometry (DIPs)

```
┌───────────────────────────────────────────────────────┐
│  [icon]  Header text                             [ ⌄ ]│  header, min 48 (kit example 64)
│          Optional secondary line                       │
├───────────────────────────────────────────────────────┤
│                                                        │  content (expanded only)
│      Content…                                          │
└───────────────────────────────────────────────────────┘
```

WinUI is authoritative. Values are measured from the outer border box; "Kit:" notes record the Figma kit where it differs.

| Part | Value (outer box) | Source; kit note |
|---|---|---|
| Header height | 48 minimum; grows with the header content | `ExpanderMinHeight` 48 (header `MinHeight`). Kit example: 64 (icon + two lines). |
| Header border / fill | 1 DIP `stroke.card.default` / `background.card.default` | `ExpanderHeaderBorderBrush` = CardStrokeColorDefault, `ExpanderHeaderBorderThickness` 1, `ExpanderHeaderBackground` = CardBackgroundFillColorDefault |
| Header corner radius | collapsed: 4 on all corners; expanded: 4 top, 0 bottom | `ExpandDown` state applies `TopCornerRadiusFilterConverter` |
| Header left content | 17 left inset (16 padding inside the border); no top/bottom padding, content vertically centred. The header is free content: any leading icon and its gap are app layout. | `ExpanderHeaderPadding` 16,0,0,0; `ExpanderHeaderVerticalContentAlignment` Center. Kit: 16 inset, 14 top/bottom, 16 icon → text gap. |
| Header text | `typography.ramp.body`, `text.primary`. No built-in description line; the Settings-card convention adds an optional `typography.ramp.caption` `text.secondary` line as app content. | ToggleButton default font (14 Regular); `ExpanderHeaderForeground` = TextFillColorPrimary |
| Chevron box | 32 × 32, radius 4, 20 gap from the header content, right edge 9 from the outer edge (8 inside the border), vertically centred. Not a separate hit target: the whole header toggles. | `ExpanderChevronButtonSize` 32, `ControlCornerRadius`, `ExpanderChevronMargin` 20,0,8,0. Kit: 40 hit area around the 32 visual, 4 from the right edge. |
| Chevron glyph | 12 DIP. Animated: a down-chevron that turns 180° when expanded. Static: `U+E70D` ChevronDown, rotated 180° when expanded (`U+E70E` ChevronUp is the static glyph for `ExpandDirection=Up`). | `AnimatedIcon` with `AnimatedChevronUpDownSmallVisualSource`; fallback `ExpanderChevronDownGlyph` / `ExpanderChevronUpGlyph`, `ExpanderChevronGlyphSize` 12. Kit: 16 DIP, layer `ChevronUpMed`. |
| Content border / fill | 1 DIP `stroke.card.default` on the left, right and bottom only / `background.card.secondary` | `ExpanderContentDownBorderThickness` 1,0,1,1; `ExpanderContentBorderBrush` = CardStrokeColorDefault; `ExpanderContentBackground` = CardBackgroundFillColorSecondary |
| Content corner radius | 0 top, 4 bottom | `BottomCornerRadiusFilterConverter` |
| Content padding | 16 on all sides; content min height 48 | `ExpanderContentPadding` 16; content `MinHeight` bound to 48. Kit example: 48 left/right, 8 top/bottom (Settings style, aligning with text after a 16 DIP icon). |
| Width | Left-aligned by default, min width 96; apps usually stretch it | `HorizontalAlignment=Left`, `MinWidth` = `FlyoutThemeMinWidth` (96) |

## 2. State matrix

Hover, Pressed and Disabled change **only the chevron box and the text foreground**. The header fill and border stay the same in Light/Dark (all `ExpanderHeaderBorder*Brush` = CardStrokeColorDefault). The whole header is the hit target.

| State | Header fill | Chevron box fill | Chevron glyph | Header text |
|---|---|---|---|---|
| Rest | `background.card.default` | `subtle.transparent` | `text.primary` | `text.primary` |
| Hover (anywhere on header) | `background.card.default` | `subtle.secondary` | `text.primary` | `text.primary` |
| Pressed | `background.card.default` | `subtle.tertiary` | `text.primary` | `text.primary` |
| Disabled | `background.card.default` | `subtle.transparent` | `text.disabled` | `text.disabled` |

WinUI values are from `ExpanderChevron*` / `ExpanderHeader*` in `mux:controls/dev/Expander/Expander_themeresources.xaml`. Kit: Pressed glyph `text.secondary`, Disabled box `subtle.disabled`. Checked (expanded) states use the same brushes as their unchecked counterparts.

Focus: the standard focus visual (`stroke.focus.*`, 2 + 1 DIP, radius 7) around the **header** bounds only. Confirmed: focus goes to the header ToggleButton (the Expander has `IsTabStop=False`), which uses system focus visuals.

### Transitions *(WinUI, `mux:controls/dev/Expander/Expander.xaml`)*

| Change | Animation |
|---|---|
| Expand (`ExpandDown` state) | Content becomes visible at 0 and slides from `translateY = −contentHeight` to 0 over **333 ms**, key spline (0, 0, 0, 1) = `fastOutSlowIn`. It is clipped by a composition inset clip on `ExpanderContentClip`, so it appears from behind the header. The header's bottom corners square off at once. Confirmed. |
| Collapse (`CollapseUp` state, used for `ExpandDirection=Down`) | Content slides from 0 to `−contentHeight` over **167 ms**, key spline (1, 1, 0, 1) = `expanderCollapse`; `Visibility=Collapsed` at 167 ms. The header's bottom corners return to radius 4 **at the start** (the `ExpandDown` setter is removed when the state changes), not at the end as this spec said before. |
| Collapse, `ExpandDirection=Up` (`CollapseDown`) | Same slide toward +height over 167 ms, but the content collapses at **200 ms**. |
| Chevron | Lottie segments on `AnimatedIcon.State` (NormalOff → NormalOn and so on). The 180° turn itself takes 10 frames at 60 fps (**167 ms**, = `controlFast`), easing cubic-bezier (0.167, 0.167, 0, 1), and plays as part of the transition segment (for example PressedOff → PointerOverOn, 317 ms in total, `mux:controls/dev/AnimatedIcon/AnimatedVisuals/AnimatedChevronUpDownSmallVisualSource.cpp`). Static-glyph implementations: rotate 0 → 180° over 167 ms. |
| Reduced motion | Snap. *(Our rule; WinUI storyboards don't check the setting themselves.)* |

## 3. Interaction & keyboard

| Input | Behaviour |
|---|---|
| Click anywhere on the header | Toggle `isExpanded` (header `IsChecked` is two-way bound to `IsExpanded`). WinUI raises *Expanding* before the visual state change, and *Collapsed* right after the state change starts (before the animation ends) (`mux:controls/dev/Expander/Expander.cpp`, `OnIsExpandedPropertyChanged`). |
| Space / Enter on the focused header | Toggle. **Both fire on key up** (ButtonBase uses `ClickMode.Release` for Enter as well as Space; `mux:dxaml/xcp/dxaml/lib/ButtonBase_Partial.cpp`). Corrected from "Enter on key down". |
| Tab | The header is one tab stop. When expanded, Tab continues into the content's focusable children. When collapsed, the content is `Visibility=Collapsed` and is skipped. Confirmed. |
| Interactive controls in the header (e.g. a toggle switch) | They take their own clicks and do not toggle the expander. |
| Collapsing while focus is inside the content | *(Our rule)* Move focus to the header. WinUI has no explicit handling; the content just collapses after 167 ms. |
| `ExpandDirection = Up` | The content opens above the header (`Up` state: header in row 1, `ExpanderHeaderUpStyle`, content border 1,1,1,0 and top-rounded corners). Confirmed. |

## 4. Accessibility (UIA)

WinUI exposes **one** element for the expander, not a Group with a Button child (corrected).

| Property | Value |
|---|---|
| Expander element | ControlType **`Button`** (`ExpanderAutomationPeer::GetAutomationControlTypeCore`), ClassName `Expander`. Pattern `ExpandCollapse` (Expanded / Collapsed). Keyboard focusable and focused state are taken from the header ToggleButton. Name: `AutomationProperties.Name`, or else the header's name (copied in `OnApplyTemplate`, as WPF does). |
| Header ToggleButton | Not a separate UIA element: the peer removes it from its children and lifts the header's own children into the expander. Its events source is the expander peer, so Narrator hears expand/collapse, not "on/off". *(Our rule: do the same; don't expose a separate Invoke/Toggle child.)* |
| Events | `ExpandCollapseState` property-changed (old → new) on every toggle, raised from `UpdateExpandState` (and from `Expand()` / `Collapse()`). Confirmed. |
| Touch + Narrator | Hit-testing the expander returns the header peer and focuses the header (`GetPeerFromPointCore`). |
| Content | When collapsed: removed from the UIA tree (`Visibility=Collapsed`, after the 167 ms animation). Confirmed. |
| High contrast | WinUI: header fill `button` (ButtonFace), text `buttonText`, border **2 DIP** `buttonText`; hover/pressed: header text and border `highlight`. Chevron box: rest fill `button`, glyph `buttonText`, **2 DIP** `buttonText` border; hover/pressed: fill transparent, glyph and border `highlight`. Content fill `window`, border `windowText`. Disabled: text, chevron and borders `grayText` (TextFillColorDisabled in HC). Corrected from the earlier 1 DIP `windowText` / `highlight`-fill guess. |

## 5. Edge cases

- **Long header text:** wraps (the header height grows). The chevron stays vertically centred on the whole header.
- **Narrow width:** the left content shrinks; the chevron never moves or shrinks.
- **Empty content:** still expands; WinUI's content area keeps its 48 DIP `MinHeight` and 16 DIP padding.
- **Content height changes while expanded:** WinUI recomputes `ContentHeight` / `NegativeContentHeight` on `SizeChanged`, so the next animation uses the new height.
- **Nested expanders:** each adds its own border, so the inner one reads as a card inside the content area. No extra indent beyond the content padding.
- **Stacked list (Settings style):** consecutive expanders have 4 DIP vertical spacing. Confirmed from Windows Settings convention as used by the Gallery (`gallery:WinUIGallery/Pages/SettingsPage.xaml`, `SettingsCardSpacing` = 4).
- **Reference:** WinUI 3 Gallery → Layout → Expander.

Sources: `mux:controls/dev/Expander/Expander.xaml`, `Expander_themeresources.xaml`, `Expander.cpp`, `ExpanderAutomationPeer.cpp`; `mux:controls/dev/AnimatedIcon/AnimatedVisuals/AnimatedChevronUpDownSmallVisualSource.cpp`; `mux:dxaml/xcp/dxaml/lib/ButtonBase_Partial.cpp`; `mux:dxaml/xcp/dxaml/themes/generic.xaml` (`FlyoutThemeMinWidth`); `mux:controls/dev/dll/XamlControlsResources.cpp`; `gallery:WinUIGallery/Pages/SettingsPage.xaml`; Figma Windows UI kit (kit column).
