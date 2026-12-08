# Time picker (TimePicker)

Not on the kit pages that were read. Every value is *(WinUI)* unless marked otherwise.
Token names refer to `tokens.json`. Light and Dark use the same token names.
The flyout is the same looping-selector flyout as DatePicker. `date-picker.md` §1 "DatePicker (spinner)" has the shared item, highlight, up / down button and accept / dismiss geometry; this file lists only what differs.

Theme resources: values come from the plain `TimePicker_themeresources.xaml` and `DateTimePickerFlyout_themeresources.xaml`, which form the default compiled theme. The `*_perf2026` variants are opt-in and carry the same values (see `date-picker.md`).

## 1. Anatomy & geometry (DIPs)

### Field

| Part | Value |
|---|---|
| Width | 242 min, 456 max (`TimePickerThemeMinWidth` / `MaxWidth`). Left-aligned by default. |
| Height | Content-derived: 1 + 3 + 20 + 6 + 1 ≈ 31–32 *(verify)* |
| Corner radius / border | 4 / 1 |
| Segments | Hour · Minute · Period (AM/PM), equal star widths, text centred, padding 0 / 3 / 0 / 6, `typography.ramp.body` |
| Dividers | 1 DIP wide, full height, `stroke.control.default`, between visible segments |
| 24-hour clock | The Period column collapses to width 0, and its divider hides. Two equal segments remain. |
| Segment order | From the locale's time pattern: hosts fill first / second / third in pattern order (Period first in, for example, ja-JP and ko-KR *(verify)*). Unused hosts collapse. |
| Placeholders (no time set) | "hour", "minute", "AM" (localised) in `text.secondary` |
| Header (optional) | 4 gap above (`TimePickerTopHeaderMargin`). Left-header placement is also supported. |
| Focus visual | System focus visual, 3 DIP outside the border box (FocusVisualMargin −3) |

### Flyout

| Part | Value |
|---|---|
| Width | Equal to the field width (≥ 242). MaxHeight 398. |
| Frame | Border 1 `stroke.surface.flyout`, background `material.acrylic.default`, radius 4 (`ControlCornerRadius`), padding 0 |
| Columns | Hour · Minute · Period, equal star widths, 1-DIP dividers `stroke.divider.default` |
| Selection highlight | Spans all columns: 40 high, vertically centred, margin 4 / 2 / 4 / 2, radius 4, fill `accent.default`; the text inside is recoloured to `textOnAccent.primary` |
| Items | 40 high (`TimePickerFlyoutPresenterItemHeight`), margin 4 / 2 / 4 / 2, padding 0 / 3 / 0 / 6, radius 4 |
| Up / down buttons | 34 high, glyphs U+EDDB / U+EDDC, 8 DIP. Shown while the pointer is over a column. |
| Accept / dismiss row | 41 high: a 1-DIP top divider `stroke.divider.default`, then two equal buttons. Accept U+E8FB, Dismiss U+E711, 16 DIP, padding 4, radius 4. **Both** buttons use margin 2 / 4 / 4 / 4 in WinUI's TimePicker template (DatePicker gives Accept 4 / 4 / 2 / 4). *Our rule:* use the DatePicker margins (4 / 4 / 2 / 4 and 2 / 4 / 4 / 4) so the pair is symmetric. |
| Placement | The highlight row is centred over the field, so the current time appears in place |

### Clock and minute increment

| Property | Rule |
|---|---|
| `ClockIdentifier` | "12HourClock" or "24HourClock". Default: the user's locale setting (re-read when the system setting changes). |
| Hour column | 12-hour: 12, 1 … 11 (loops). 24-hour: 0 … 23 (loops). Hour formatting follows the locale (leading zero or not). |
| Minute column | 0, n, 2n … < 60 for `MinuteIncrement` = n. Default n = 1. Valid range 0–59; other values are rejected (the old value is kept). |
| `MinuteIncrement = 0` | Treated as 60: only ":00" is offered, and the minute column does not loop. |
| Coercion | A set time is floored to the increment: `minute − minute mod n`. |
| Period column | AM / PM strings from the locale. Never loops. |

## 2. State matrix

### Field

TimePicker reuses DatePicker's button brushes.

| State | Fill | Border | Text |
|---|---|---|---|
| Rest | `control.default` | `elevationBorder.control` | `text.primary` (placeholder `text.secondary`) |
| Hover | `control.secondary` | `elevationBorder.control` | `text.primary` |
| Pressed | `control.tertiary` | `stroke.control.default` | `text.secondary` |
| Disabled | `control.disabled` | `stroke.control.default` | `text.disabled` |

### Flyout

| Part | Rest | Hover | Pressed |
|---|---|---|---|
| Looping item | transparent, `text.primary` | `subtle.secondary`, `text.primary` | `subtle.tertiary`, `text.secondary` |
| Item under the highlight | `textOnAccent.primary` on `accent.default` | — | — |
| Up / down glyph | `text.secondary` on acrylic | `text.primary` | `text.primary`, glyph scaled to 0.875 |
| Accept / dismiss | `subtle.transparent`, `text.primary` | `subtle.secondary` | `subtle.tertiary` |

Accept / dismiss have no border in Light/Dark (`DateTimeFlyoutButtonBorderThickness` 0).

### Transitions
Field brushes snap in WinUI. *Our rule:* `motion.duration_ms.controlFaster`, as `button.md`. Column steps scroll with animation (Up / Down, PageUp / PageDown); Home / End jump. Under reduced motion every scroll snaps.

## 3. Interaction & keyboard

| Input | Behaviour |
|---|---|
| Click / Enter / Space on the field | Open the flyout. Focus goes to the first column. |
| Alt+Down / Alt+Up on the field | Open the flyout |
| Up / Down | Previous / next value in the focused column (wraps where the column loops) |
| PageUp / PageDown | Move half a viewport |
| Home / End | First / last value |
| Left / Right | Move focus to the previous / next column (mirrored in RTL) |
| Mouse wheel / drag | Scroll the column; the item that settles under the highlight becomes the value |
| Click an item | Scroll it under the highlight |
| Enter / Space / Alt+Up / Alt+Down in the flyout | Accept and close; `SelectedTimeChanged` fires if the time changed |
| Accept button | Accept and close |
| Escape / click outside / Dismiss button | Close without changing the time. Focus returns to the field. |
| Tab | Moves through the columns, then Accept and Dismiss *(verify order)* |

The time is committed only on Accept. Scrolling the columns changes nothing until then.

## 4. Accessibility (UIA)

| Element | ControlType | Name | Patterns |
|---|---|---|---|
| TimePicker | `Group` | Header, or "time picker" | — |
| Field button | `Button` | "%1 %2 time picker": header + formatted time, e.g. "End time 11:30 AM time picker". With no time, the time part is empty. | `Invoke` |
| Flyout presenter | `Pane` | — | — |
| Column | `List` | "Hour " / "Minute " / "Period " + parent name | `Selection`, `Scroll`, `ItemContainer` |
| Column item | `ListItem` | Item text | `SelectionItem`, `ScrollItem`, `VirtualizedItem` |
| Accept / Dismiss | `Button` | "Accept" / "Dismiss" *(our rule: localised; WinUI's glyph buttons need explicit names)* | `Invoke` |

Raise `SelectionItem_ElementSelected` as an item settles under the highlight. Update the field button's Name and raise Name property-changed after a commit.

### High contrast

| Part | Mapping |
|---|---|
| Field | Rest: fill `button`, text, dividers and border `buttonText`. Hover: fill `highlightText`, text and border `highlight`. Pressed: fill `window`, text and border `highlight`. Disabled: fill `window`, text, dividers and border `grayText`. |
| Flyout | Background `window`; border and dividers `windowText`; highlight `highlight` (no text recolour: overlay colour Transparent) |
| Items | Rest text `buttonText`. Selected / hover: fill `highlight`, text `highlightText`. Pressed: fill `window`, text `highlight`. |
| Up / down | Glyph `buttonText` on `window`. Hover: fill `highlight`, glyph `highlightText`. |
| Accept / dismiss | Fill `window`, 1-DIP border `buttonText`. Hover: fill `highlightText`, border and glyph `highlight`. |
| Focus visual | Outer `windowText`, inner `window` |

## 5. Edge cases

- **No time set** (`SelectedTime` null): placeholders show, and the flyout opens at the current time *(verify)*.
- **Clock change while open:** rebuild the columns; keep the same instant.
- **MinuteIncrement change:** regenerate the minute column and floor the current value.
- **Narrow layout:** do not shrink below 242; let the layout scroll instead.
- **RTL:** column order mirrors, and Left / Right navigation follows the visual order.
- **Seconds:** not supported by WinUI TimePicker. Out of scope.
- **Reference:** WinUI 3 Gallery → Date and time → TimePicker.

Sources: microsoft-ui-xaml `controls/dev/CommonStyles/{TimePicker_themeresources.xaml, DatePicker_themeresources.xaml, DateTimePickerFlyout_themeresources.xaml, Common_themeresources_any.xaml, Deprecated_themeresources_any.xaml, CommonStyles.vcxitems}`; `dxaml/xcp/dxaml/lib/{TimePicker_Partial.cpp, TimePickerAutomationPeer_Partial.cpp}`; `dxaml/phone/lib/{TimePickerFlyout_Partial.cpp, TimePickerFlyoutPresenter_Partial.cpp, LoopingSelector_Partial.cpp, DateTimePickerFlyoutHelper.cpp, LoopingSelectorAutomationPeer_Partial.cpp, LoopingSelectorItemAutomationPeer_Partial.cpp, LoopingSelectorItemDataAutomationPeer_Partial.cpp, PickerFlyoutPresenterAutomationPeer_Partial.cpp}`; `dxaml/xcp/dxaml/dllsrv/winrt/Microsoft.UI.Xaml.Common.rc` (UIA_NAME_TIMEPICKER, UIA_TIMEPICKER_*, TEXT_TIMEPICKER_*_PLACEHOLDER); `dxaml/xcp/dxaml/themes/generic.xaml` (`DateTimeFlyoutButtonBorderThickness`); `dxaml/xcp/components/DependencyObject/DependencyProperty.cpp` (MinuteIncrement default 1).
