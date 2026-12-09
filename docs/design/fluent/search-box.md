# Search box (AutoSuggestBox with QueryIcon)

Not on the kit pages that were read. Every value is *(WinUI)* unless marked otherwise.
Token names refer to `tokens.json`. Light and Dark use the same token names.
The edit area **is** a TextBox. Its fill, border, focus underline, caret, selection, placeholder and header follow `text-field.md`. This file covers only what the search box adds.

Theme resources: from `AutoSuggestBox_themeresources.xaml` (plain; the `_perf2026` variant is opt-in and has the same values, see `date-picker.md`).

## 1. Anatomy & geometry (DIPs)

### Box

| Part | Value |
|---|---|
| Height / min width | 32 / 64 (`TextControlThemeMinHeight` / `MinWidth`) |
| Corner radius | 4. While the list is open, the corners facing the list become square (bottom corners when it opens below, top when above). |
| Columns, left → right | text (fills) · Delete button (32 wide, only when shown) · Query button (2 gap + 32) · 4 right inset |
| Delete button | 32 wide, full row height, margin 0 / 4 so the visual is 32 × 24, radius 4. Glyph U+E894 at 12 DIP (`AutoSuggestBoxIconFontSize`). Shown only while focused and not empty. Not a tab stop. |
| Query button | 32 × 28, vertically centred, 2 DIP left margin. Inner margin 1 / 3, so the visual is 30 × 22 at radius 4. Glyph = `QueryIcon`, usually Find U+E721, at 12 DIP. Not a tab stop. Collapsed if there is no QueryIcon. |
| Header | Above the box, 8 gap (`AutoSuggestBoxTopHeaderMargin`), as `text-field.md` |

This Delete button differs from `text-field.md`'s Clear button (WinUI ASB: 32 × 24 visual; kit TextBox: 28 × 24). Keep the ASB numbers here.

### Suggestion list popup

| Part | Value |
|---|---|
| Position | Directly below the box, no gap. Opens above instead when there is not enough room below; the item order is then reversed, so the first suggestion is still nearest the box. |
| Width | Equal to the box's width |
| Max height | 374 (`AutoSuggestListMaxHeight`; app-adjustable with `MaxSuggestionListHeight`), also capped to the space available. Scrolls beyond that. |
| Frame | Border 1 `stroke.surface.flyout`, background `material.acrylic.default`, radius 8 (`radius.overlay`), with interior corners squared as above |
| Padding | 0 / 2 / 0 / 2 (`AutoSuggestListMargin`). The list's margin of −1 / 0 / −1 / 0 lets items run under the side borders. |
| Shadow | None in the template *(verify against Gallery)* |
| Item | Min height 40, content padding 16 / 0 / 12 / 0, text `typography.ramp.body`, vertically centred |
| Item backplate | Inset 4 / 2 / 4 / 2 inside the item (a 36-high rounded rect at radius 4) |
| Selection indicator | 3 × 16 pill, radius 1.5, 4 from the item's left edge, vertically centred. Shrinks by 6 (to 10 high) while pressed. |

## 2. State matrix

### Box
As `text-field.md` (Rest / Hover / Focused / Disabled).

### Delete and Query buttons

| State | Fill | Glyph |
|---|---|---|
| Rest | `subtle.transparent` | `text.secondary` |
| Hover | `subtle.secondary` | `text.secondary` |
| Pressed | `subtle.tertiary` | `text.tertiary` |
| Box disabled | hidden (opacity 0) | — |

No border (`TextControlButtonBorderBrush` = transparent).

### Suggestion item

The highlighted suggestion (keyboard or pointer) is the ListView's *selected* item.

| State | Backplate | Text | Indicator |
|---|---|---|---|
| Rest | `subtle.transparent` | `text.primary` | — |
| Hover | `subtle.secondary` | `text.primary` | — |
| Pressed | `subtle.tertiary` | `text.primary` | — |
| Selected | `subtle.secondary` | `text.primary` | `accent.default` |
| Selected + hover | `subtle.tertiary` | `text.primary` | `accent.default` |
| Selected + pressed | `subtle.secondary` | `text.primary` | `accent.default`, shrunk |

### Transitions
Button and item brushes snap (discrete keyframes in WinUI). *Our rule:* `motion.duration_ms.controlFaster`, as `button.md`. The popup opens and closes with no transition (the item container transitions are empty in the template). Squaring the corners happens at the moment the popup opens or closes.

## 3. Interaction & keyboard

Focus stays in the edit while the user arrows through suggestions: the caret remains, and the list never takes keyboard focus.

| Input | Behaviour |
|---|---|
| Typing | `TextChanged` (reason `UserInput`) fires **150 ms** after the last change. The app supplies suggestions. The list opens when it has ≥ 1 item and max height > 0, and closes when it is empty. |
| Down (list open) | No highlight → first item. Otherwise the next item. Past the last item → back to the edit: highlight cleared, text restored to what the user typed. |
| Up (list open) | No highlight → last item. Otherwise the previous item. Past the first item → back to the edit, typed text restored. |
| Up / Down with a single item already highlighted | No change |
| Up / Down (list closed) | Not handled (caret behaviour as in TextBox) |
| Highlight changes | The edit text becomes the suggestion's text (`UpdateTextOnSelect`, default on), reason `SuggestionChosen`; `SuggestionChosen` fires. |
| Enter | `QuerySubmitted(QueryText = edit text, ChosenSuggestion = highlighted item or none)`. The list closes. Handled. |
| Click a suggestion | `SuggestionChosen`, text set, then `QuerySubmitted` with that item. The list closes. |
| Query button click | `QuerySubmitted` with the current text, no chosen suggestion |
| Escape (list open) | Restore the typed text, close the list, keep focus. Handled. |
| Escape (list closed) | WinUI: no visible effect, but handled. *Our rule:* if the text is not empty, clear it (as the Windows search boxes do); if it is empty, leave Escape unhandled so a dialog can close. |
| Tab (list open) | Restore the typed text, close the list, then move focus normally |
| Left / Right | Caret movement as in TextBox |
| Delete button | Clear the text, keep focus. TextChanged fires. |
| Focus lost | The list closes *(verify: light-dismiss popup)* |

## 4. Accessibility (UIA)

| Element | ControlType | Name | Patterns / notes |
|---|---|---|---|
| AutoSuggestBox | `Group` (ClassName `AutoSuggestBox`) | Header or explicit name | `Invoke`: submits the current query, like Enter |
| Edit | `Edit` | Inherits the box's name (`text-field.md` rules) | `Value`, `Text`. While the list is open, **ControllerFor** = the suggestion list; raise property-changed for ControllerFor on open and close. |
| Suggestion list | `List` | — | `Selection`. Items cannot take focus from UIA (WinUI disables it). |
| Suggestion | `ListItem` | Display text | `SelectionItem`. Raise `SelectionItem_ElementSelected` as the highlight moves, so screen readers read it while focus stays in the edit. |
| Query button | Hidden from UIA (`AccessibilityView = Raw`). Its default name is "Search" (localised, `UIA_AUTOSUGGESTBOX_QUERY`). The box's `Invoke` covers it. | | |
| Delete button | Hidden from UIA (Raw) | | |

### Result count announcement *(Our addition)*
WinUI announces nothing when suggestions arrive; the Gallery only shows a "No results found" item. We raise a UIA notification from the Edit using the Gallery's `AnnounceActionForAccessibility` pattern: `UiaRaiseNotificationEvent(NotificationKind_ActionCompleted, NotificationProcessing_ImportantMostRecent, "<n> suggestions available" | "No suggestions", activityId = "SearchBoxResults")`. Raise it when the list opens or its count changes, at most once per TextChanged cycle (after the 150 ms debounce). The app can override the localised strings.

### High contrast

| Part | Mapping |
|---|---|
| Box | As `text-field.md` |
| Delete / Query buttons | Glyph `buttonText`. Hover: glyph `highlight`. Pressed: fill `highlight`, glyph `highlightText`. Fill otherwise transparent. |
| Popup | Background `button`, border 1 DIP `buttonText` (`SystemControlTransientBorderBrush`) |
| Item | Rest text `buttonText`. Hover / selected: fill `highlight`, text `highlightText`. Focus visual outer `windowText`, inner `window`. |

## 5. Edge cases

- **No QueryIcon:** the Query button collapses and the text area extends to the 4 DIP inset (plus the Delete button when shown).
- **Long suggestions:** single line, ellipsis at the item's right padding; the full text stays as the UIA name.
- **IME composition:** the candidate window aligns to the box's bottom edge (`DesiredCandidateWindowAlignment = BottomEdge`), and the suggestion list is moved down to avoid it.
- **Stale results:** a TextChanged older than the latest is ignored (WinUI counts them). Apps should check that the text still matches before showing results.
- **Popup overflow:** the popup may extend outside the window (`ShouldConstrainToRootBounds = false`) but stays on the monitor's work area.
- **RTL:** the button columns mirror to the left. The selection-indicator pill moves to the right edge.
- **Reference:** WinUI 3 Gallery → Text → AutoSuggestBox; the Gallery's own title-bar search (`MainWindow.xaml.cs`).

Sources: microsoft-ui-xaml `controls/dev/AutoSuggestBox/{AutoSuggestBox_themeresources.xaml, AutoSuggestBox_themeresources_perf2026.xaml, AutoSuggestBoxHelper.cpp, AutoSuggestBox.vcxitems}`; `controls/dev/CommonStyles/{TextBox_themeresources.xaml, ListViewItem_themeresources.xaml, Common_themeresources.xaml, Common_themeresources_any.xaml, CornerRadius_themeresources.xaml}`; `controls/dev/Materials/Acrylic/AcrylicBrush_themeresources.xaml`; `dxaml/xcp/dxaml/themes/generic.xaml` (`AutoSuggestList*`, `TextControlThemeMin*`, HC legacy brushes); `dxaml/xcp/dxaml/lib/{AutoSuggestBox_Partial.cpp, AutoSuggestBoxAutomationPeer_Partial.cpp, TextBoxAutomationPeer_Partial.cpp}`; `dxaml/xcp/core/core/elements/ListViewBaseItemChrome.cpp` (backplate, selection indicator); `dxaml/xcp/dxaml/dllsrv/winrt/Microsoft.UI.Xaml.Common.rc`; WinUI-Gallery `WinUIGallery/MainWindow.xaml.cs`, `WinUIGallery/Helpers/UIHelper.cs`, `WinUIGallery/Samples/AutoSuggestBox`.
