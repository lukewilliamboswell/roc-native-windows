# Tabs and tab panel

Reference control: WinUI **SelectorBar** (a row of selectable text items over a panel the app swaps). Pivot and TabView are noted for comparison, and §6 covers TabView-style closable tabs as an option.
Not in the Figma kit: every value below is *(WinUI …)* unless marked *(derived)* or *(Our rule)*. Token names refer to `tokens.json`. Light and Dark use the same token names.

Theme-resource variant: SelectorBar ships `SelectorBar_themeresources.xaml` plus a `SelectorBar_perf2026.xaml` style. Perf2026 is opt-in (`XamlOptionalChanges.DefaultStyleOptimizations`, see `XamlControlsResources.cpp`). It only replaces storyboards with setters, and the resource values are identical, so the plain files are the reference.

## 1. Anatomy & geometry (DIPs)

```
 ┌──────────────────────────────────────────────┐  bar: padding 0 / 4 (top / bottom)
 │  Recent      Shared      Favorites           │  items 40 high, adjacent
 │  ──                                          │  indicator 16 × 3, accent
 └──────────────────────────────────────────────┘
 ┌──────────────────────────────────────────────┐
 │ tab panel (the app's content for the selection)│
 └──────────────────────────────────────────────┘
```

| Part | Value |
|---|---|
| Bar padding | 0 left/right, 4 top/bottom (`SelectorBarPadding` 0,4) |
| Bar height | 48 = 4 + 40 + 4 *(derived)* |
| Bar alignment | Left, sized to its content (`HorizontalAlignment=Left`) |
| Item padding L/T/R/B | 12 / 10 / 12 / 7 (`SelectorBarItemPadding`) |
| Item height | 40 = 10 + 20 (text line) + 7, plus a 3-DIP indicator row *(derived)* |
| Item width | 12 + content + 12 |
| Gap between items | 0 (`StackLayout` default spacing) *(derived)* |
| Item corner radius | 4 (`ControlCornerRadius`). It only clips the fill, which is transparent in every state. |
| Label | `typography.ramp.body` (14/20, Regular). Wraps (`TextWrapping=Wrap`). |
| Icon (optional, before label) | Icon element scaled 0.8 with margin −2,0 (`SelectorBarItemIconScale`, `SelectorBarItemIconVisualMargin`). A 20-DIP default glyph renders at 16 *(derived)*. 8 gap to the label (`SelectorBarItemSpacing`). |
| Selection indicator | Rectangle 4 wide × 3 high (`SelectorBarItemPillWidth` / `Height`), shown with ScaleX 4, so **16 × 3** *(derived)*. Centred horizontally (transform origin 0.5,0.5), on the item's bottom edge (row 1, `VerticalAlignment=Bottom`, margin 0). Corner radii X 0.5 / Y 1 before scaling (ends render about 2 × 1 after scaling). |
| Focus visual | Standard 2 + 1 ring (`stroke.focus.*`) around the item bounds inflated by 2 (`SelectorBarItemFocusVisualMargin` −2), radius 7 (`radius.focusVisual`). |
| Panel | No chrome of its own: the app's content fills it. No gap to the bar *(Our rule)*. |

## 2. State matrix

Fill and border are `control.transparent` in every state (SelectorBar maps them all to `SystemControlTransparentBrush`). Only the text/icon colour and the indicator change.

| State | Text + icon | Indicator |
|---|---|---|
| Unselected rest | `text.primary` | hidden (opacity 0, ScaleX 1) |
| Unselected hover | `text.secondary` | hidden |
| Unselected pressed | `text.tertiary` | hidden |
| Selected rest | `text.primary` | `accent.default`, 16 × 3 |
| Selected hover | `text.secondary` | `accent.default` |
| Selected pressed | `text.secondary` (WinUI uses the PointerOver brush here, not tertiary) | `accent.default` |
| Disabled | `text.disabled` | `accent.disabled` if selected |

Focus: the standard ring, keyboard focus only. It combines with any state.

### Transitions *(WinUI)*

| Change | Animation |
|---|---|
| Becomes selected | Indicator ScaleX 1 → 4 and opacity 0 → 1 over 167 ms (`ComboBoxItemScaleAnimationDuration`), spline (0,0,0,1) = `motion.easing.fastOutSlowIn`. Grows from the centre. |
| Becomes unselected | Snaps: the indicator disappears with no animation. |
| Text colour changes | Snap (discrete key frames at time 0). No 83 ms brush transition. |
| Moving between items | **No sliding indicator.** The old one vanishes and the new one grows in place. Don't add a slide *(Our rule: match SelectorBar)*. |
| Reduced motion | Snap (`motion.usage.reducedMotion`). |

## 3. Interaction & keyboard

| Input | Behaviour | Source |
|---|---|---|
| Click / tap an item | Select it and show its panel. | ItemsView single selection |
| Tab / Shift+Tab | The tab row is **one** tab stop (`TabNavigation=Once`). Focus lands on the selected item, then the next Tab goes into the panel. | SelectorBar.xaml |
| Focus enters with nothing selected | Select the current item, else the first focusable item. | SelectorBar.cpp `OnGotFocus` |
| Left / Right | Move focus to the previous / next enabled item **and select it** (selection follows focus). Mirrored in RTL. Stops at the ends with no wrap *(verify in Gallery)*. | SingleSelector.cpp `OnFocusedAction`, ItemsViewInteractions.cpp |
| Ctrl+Left / Ctrl+Right | Move focus without selecting. Space or Enter then selects. | SingleSelector.cpp (`!ctrl` guard) |
| Home / End | Focus and select the first / last enabled item. | ItemsViewInteractions.cpp |
| Ctrl+Tab / Ctrl+Shift+Tab | Select the next / previous tab, **wrapping**, while focus is anywhere in the tab control (row or panel). Focus stays where it is. SelectorBar lacks this; Pivot and TabView both have it. | Pivot_Partial.cpp (`VirtualKey_Tab` + Ctrl), TabView.cpp `MoveSelection` *(Our addition for SelectorBar)* |
| Ctrl+PageDown / Ctrl+PageUp | Same as Ctrl+Tab / Ctrl+Shift+Tab. | Pivot_Partial.cpp (`VirtualKey_PageDown/PageUp` + Ctrl) |
| Disabled item | Skipped by arrows, Home/End and Ctrl+Tab. Can't be clicked. | — |

Selecting a tab raises one SelectionChanged event and swaps the panel. A selection change made in code does not move focus.

## 4. Accessibility (UIA)

WinUI SelectorBar exposes `List` / `ListItem` (via ItemsView and ItemContainer peers). Pivot and TabView expose `Tab` / `TabItem`. A tab strip that drives a panel is semantically tabs, so **we use Tab / TabItem** *(Our rule, matching Pivot and TabView)*.

| Element | ControlType | Patterns / properties |
|---|---|---|
| Tab row | `Tab` | `Selection`: CanSelectMultiple false, IsSelectionRequired true. Name: optional label set by the app. |
| Tab | `TabItem` | `SelectionItem` (IsSelected, SelectionContainer = row). Name = label text; icon-only tabs **must** set a name. PositionInSet / SizeOfSet. IsEnabled false when disabled. |
| Tab panel | `Pane` | Name = selected tab's name. Only the selected panel is in the UIA tree *(Our rule; Pivot puts content under its TabItem)*. |
| Events | `SelectionItem_ElementSelected` on the new tab. Focus-changed when arrows move focus. | |
| High contrast | Fill transparent. Text `buttonText` (`SystemControlForegroundBaseHighBrush`). Hover and pressed text `grayText` (WinUI's choice). Indicator `highlight`. Disabled text `grayText`. *(WinUI maps the disabled indicator to `AccentFillColorDisabledBrush` = `window`, which makes it invisible; we draw it in `grayText` instead.)* Focus: outer `windowText`, inner `window`. | |

## 5. Edge cases

- **Overflow:** SelectorBar puts its items in a ScrollView with horizontal content orientation, so a bar narrower than its items scrolls sideways (`SelectorBar.cpp` OnApplyTemplate). There is no overflow menu. When keyboard focus or selection moves to a clipped item, scroll it fully into view. Scrollbar visibility follows the ScrollView default (Auto) *(verify)*. Pivot instead shows previous/next arrow buttons on hover. We don't use them.
- **Long labels** wrap inside the item, which grows taller. Keep labels short, or set a max item width and truncate with an ellipsis, keeping the full text as the UIA Name *(Our rule)*.
- **No items:** nothing to select; the row is not a tab stop.
- **Removing the selected tab:** select the next tab, else the previous one; keep focus in the row if it was there *(Our rule)*.
- **RTL:** item order and arrow direction mirror; the indicator stays centred.
- **Pivot comparison:** 24-DIP SemiLight headers, 12 / 0 header margins, and a full-width 3-DIP pipe (`SelectedPipe`, radius 1.5, margin 0,0,0,2). This is the older large style; don't use it for new UI.
- **Reference:** WinUI 3 Gallery → Navigation → SelectorBar.

## 6. Optional: TabView-style closable tabs

Use these only if the toolkit grows document tabs. *(WinUI `TabView_themeresources.xaml`.)*

| Part | Value |
|---|---|
| Tab min / max width | 100 / 240 (`TabViewItemMinWidth` / `MaxWidth`) |
| Tab min height | 32 |
| Header padding | 8,3,4,3 with a close button; 8,3,8,3 without; selected 9,3,5,4 |
| Corner radius | 8 top-left / top-right only (`OverlayCornerRadius` through `TopCornerRadiusFilterConverter`) |
| Header font | 12 (`TabViewItemHeaderFontSize`); icon 16, 10 gap |
| Close button | 32 × 24, glyph U+E711 at 12, 4 left margin. Fill `subtle.transparent` / `subtle.secondary` (hover) / `subtle.tertiary` (pressed); glyph `text.primary`. |
| Tab fill | rest `background.layerOnMicaBaseAlt.transparent`, hover `.secondary`, pressed `.default`, **selected `background.solid.tertiary`** |
| Tab text | rest/hover `text.secondary`, pressed `text.tertiary`, selected `text.primary`, disabled `text.disabled` |
| Selected border | 1,1,1,0 in `stroke.card.default` (vertical gradient); 1-DIP separators between unselected tabs in `stroke.divider.default`, margin 0,8 |
| Add (+) button | 32 × 24 |
| Keyboard | Ctrl+Tab / Ctrl+Shift+Tab (wrap), Ctrl+F4 closes the selected closable tab, Left/Right move focus with wrap, Alt+Shift+Arrow reorders (TabView.cpp, TabViewItem.cpp) |
| Pointer | Middle-click closes (TabViewItem.cpp `MiddleButtonPressed` / `Released`) |
| UIA | `Tab` / `TabItem` with `Selection` / `SelectionItem` (TabViewAutomationPeer.cpp, TabViewItemAutomationPeer.cpp) |

Sources (microsoft-ui-xaml, MIT): `controls/dev/SelectorBar/SelectorBar.xaml`, `SelectorBar_themeresources.xaml`, `SelectorBar_perf2026.xaml`, `SelectorBar.vcxitems`, `SelectorBar.cpp`, `SelectorBarItemAutomationPeer.{h,cpp}`; `controls/dev/ComboBox/ComboBox_themeresources.xaml` (`ComboBoxItemPill`, `ComboBoxItemScaleAnimationDuration`); `controls/dev/ItemsView/{SingleSelector.cpp,ItemsViewInteractions.cpp,ItemsViewAutomationPeer.cpp,ItemsView.xaml}`; `controls/dev/ItemContainer/ItemContainerAutomationPeer.cpp`; `controls/dev/TabView/{TabView.cpp,TabViewItem.cpp,TabView.xaml,TabView_themeresources.xaml,TabViewAutomationPeer.cpp,TabViewItemAutomationPeer.cpp}`; `controls/dev/CommonStyles/Pivot_themeresources.xaml`, `CornerRadius_themeresources.xaml`, `Common_themeresources_any.xaml`; `dxaml/phone/lib/{Pivot_Partial.cpp,PivotAutomationPeer_Partial.cpp,PivotItemAutomationPeer_Partial.cpp}`; `dxaml/xcp/dxaml/themes/generic.xaml` (HC `SystemControl*` brushes); `controls/dev/dll/XamlControlsResources.cpp` (perf2026 selection).
