# Date picker (CalendarDatePicker, DatePicker)

Not on the kit pages that were read. Every value is *(WinUI)* unless marked otherwise.
Token names refer to `tokens.json`. Light and Dark use the same token names.

WinUI has two date pickers:

| | **CalendarDatePicker** (recommended) | DatePicker |
|---|---|---|
| Field | Button-styled field: date text + calendar glyph | Button split into Day / Month / Year segments |
| Flyout | CalendarView (month grid, zooms out to year and decade) | Three looping spinner columns + accept / dismiss |
| Fit for desktop | Mouse, keyboard and UIA grid navigation; shows weekdays, today and blackout dates | Touch-first; no weekday context |

*Our decision:* model **CalendarDatePicker** for dates. Build the looping-selector flyout once, for TimePicker (`time-picker.md`), and reuse it if DatePicker is ever needed. WinUI's field is **not editable**. If we later allow typed dates, build the field on `text-field.md` and keep this flyout. *(Our addition.)*

Theme resources: the build compiles the plain `*_themeresources.xaml` files as the default `themeresources.xbf`. The `*_perf2026.xaml` variants load only when the opt-in `DefaultStyleOptimizations` optional change is on, and use the same resource values (Storyboards rewritten as Setters). Values here come from the plain files.

## 1. Anatomy & geometry (DIPs)

### CalendarDatePicker field

| Part | Value |
|---|---|
| Height | min 32 (field border box) |
| Width | Sizes to content (left-aligned by default). No template minimum *(unverified: no MinWidth in the template)*. |
| Corner radius / border | 4 (`radius.control`) / 1 |
| Columns | text (fills) · glyph column 32 wide |
| Date text | `typography.ramp.body`, left padding 12, bottom padding 2, vertically centred. Placeholder "select a date" (localised). |
| Calendar glyph | U+E787, 12 DIP (`icon.small_dip`), centred in the 32-wide column |
| Header (optional) | Above the field, 8 gap (`CalendarDatePickerTopHeaderMargin`). Left-header placement is also supported. |
| Focus visual | System focus visual, 3 DIP outside the border box (FocusVisualMargin −3), as `button.md` |
| Date format | `DateFormat` pattern if set, else the system short-date formatter |

### Flyout (CalendarView)

| Part | Value |
|---|---|
| Placement | Below the field (`Placement = Bottom`), may leave the window (`ShouldConstrainToRootBounds = false`) |
| Flyout presenter | Padding 0, border 0, radius 8 (`radius.overlay`), default shadow on (`shadow.flyout`) |
| CalendarView frame | Border 1, radius 4. Background `control.inputActive`, border `stroke.control.default` |
| Header row | Header button ("December 2026"), then Previous and Next buttons. ≈ 48 high *(derived from the margins below; verify)*. |
| Header button | Margin 7 / 6 / 3 / 7, padding 8 / 7 / 8 / 8, 14 DIP SemiBold (`bodyStrong`), left-aligned, radius 4 |
| Previous / Next buttons | Glyphs U+EDDB / U+EDDC (caret up / down), 8 DIP. Padding 12 / 11.5 / 12 / 11.5, radius 4. Margins: Previous 3 / 6 / 3 / 7, Next 3 / 6 / 7 / 7. Focus margin −2. |
| Divider | 1 DIP below the header, `stroke.control.default` (CalendarView BorderBrush) |
| Weekday names | `typography.ramp.caption` (12/16) SemiBold, centred, padding 12, margin 1. Row margin 2 / 2 / 2 / 0. |
| Day grid | 7 columns × 6 weeks (`NumberOfWeeksInView`, 2–8). Grid margin 2. Scrolls vertically and snaps by week. |
| Day cell | 40 × 40 min, margin 1 (42 pitch), padding 0 / 0 / 0 / 4. Text 14 (`body`), margin 0 / 3 / 0 / 0. Circle chrome: radius = min(w, h) / 2 = 20. Ring 1 DIP (`CalendarItemBorderThickness`). |
| First-of-month label (optional, `IsGroupLabelVisible`) | 8 DIP, margin 0 / 2 / 0 / 0 |
| Overall | 300 wide (7 × 42 + 4 + 2) × ≈ 351 high *(derived; verify)* |
| Year / decade views | Month or year cells at 14 DIP; first-of-year / first-of-decade label 8 DIP, margin 0 / 9 / 0 / 0. Grid 4 × 4 *(unverified)*. |

### DatePicker (spinner) field and flyout

| Part | Value |
|---|---|
| Field width | 296 min, 456 max (`DatePickerThemeMinWidth` / `MaxWidth`) |
| Field height | Content-derived: 1 + 3 + 20 + 6 + 1 ≈ 31–32 *(verify)* |
| Segments | Day / Month / Year at star widths 78 : 132 : 78, separated by 1-DIP dividers (`stroke.control.default`). Day and Year centred; Month left-aligned with left padding 9. Text padding 0 / 3 / 0 / 6. Order and visibility follow the locale and `DayVisible` / `MonthVisible` / `YearVisible`. |
| Header | 4 gap above (`DatePickerTopHeaderMargin`), unlike the 8 of TextBox and CalendarDatePicker |
| Flyout width | Equal to the field width (≥ 296). MaxHeight 398. |
| Flyout frame | Border 1 `stroke.surface.flyout`, background `material.acrylic.default`, radius 4 (`ControlCornerRadius`), padding 0 |
| Columns | Same 78 : 132 : 78 ratio. Dividers 1 DIP `stroke.divider.default`. |
| Selection highlight | 40 high, vertically centred, margin 4 / 2 / 4 / 2, radius 4, fill `accent.default`. Text inside it is recoloured to `textOnAccent.primary`. |
| Item | 40 high, margin 4 / 2 / 4 / 2, padding 0 / 3 / 0 / 6, radius 4 |
| Up / down buttons | 34 high, full column width, glyphs U+EDDB / U+EDDC at 8 DIP. Shown while the pointer is over the column; glyph scales to 0.875 when pressed. |
| Accept / dismiss row | 41 high: a 1-DIP top divider, then two equal buttons. Accept U+E8FB, Dismiss U+E711, both 16 DIP. Margins 4 / 4 / 2 / 4 and 2 / 4 / 4 / 4, padding 4, radius 4. |
| Placement | The flyout is positioned so the highlight row is centred over the field. |
| Looping | Day and Month columns loop; Year does not. |

## 2. State matrix

### CalendarDatePicker field

| State | Fill | Border | Date text | Glyph |
|---|---|---|---|---|
| Rest | `control.default` | `elevationBorder.control` | `text.primary` | `text.secondary` |
| Hover | `control.secondary` | `elevationBorder.control` | `text.primary` | `text.secondary` |
| Pressed | `control.tertiary` | `stroke.control.default` | `text.secondary` | `text.secondary` |
| Disabled | `control.disabled` | `stroke.control.default` | `text.disabled` | `text.disabled` |
| Date selected | — | — | `text.primary` | — |

WinUI paints the placeholder in `text.primary` too. *Our rule:* use `text.secondary` for the placeholder, to match `text-field.md`. Mark it as a deliberate difference.

### Day cell (CalendarView month view)

| State | Fill | Ring (1 DIP) | Text |
|---|---|---|---|
| Rest | `subtle.transparent` | none | `text.primary` |
| Hover | `subtle.secondary` | `subtle.secondary` | `text.primary` |
| Pressed | `subtle.tertiary` | `subtle.tertiary` | `text.secondary` |
| Selected | `subtle.transparent` | `accent.default` | `accentText.primary` |
| Selected + hover | `subtle.secondary` | `accent.secondary` | `accentText.primary` |
| Selected + pressed | `subtle.tertiary` | `subtle.tertiary` | `accentText.tertiary` |
| Selected + disabled | — | `accent.disabled` | `accentText.disabled` |
| Today | `accent.default` | — | `textOnAccent.primary`, Regular weight |
| Today + hover / pressed / disabled | `accent.secondary` / `accent.tertiary` / `accent.disabled` | — | `textOnAccent.primary` |
| Today + selected | Today fill, outer ring `accent.default`, plus an inner 2-DIP ring `textOnAccent.primary` | | `textOnAccent.primary` |
| Blackout | `subtle.transparent` | — | `text.primary` with a 1-DIP strike-through in `stroke.controlStrong.default` (strike length 1.25 × font size) |
| Today + blackout | `accent.tertiary`, content opacity 0.40 | — | `textOnAccent.primary` |
| Out of scope (adjacent month) | `subtle.transparent` | — | `text.secondary`; hover `text.primary`; pressed `text.tertiary` |
| Control disabled | — | — | `text.disabled` (weekday names too) |

Focus (keyboard only): system focus visual 3 DIP outside the cell (margin −3), outer 2 DIP `stroke.focus.outer`, inner 1 DIP `stroke.focus.inner`.

Header / Previous / Next buttons: fill `subtle.transparent` → hover `subtle.secondary` → pressed `subtle.tertiary`, no border. Header text `text.primary` (pressed `text.secondary`, disabled `text.disabled`). Arrow glyphs `controlStrong.default` (disabled `controlStrong.disabled`).

### DatePicker spinner

| Part | Rest | Hover | Pressed | Disabled |
|---|---|---|---|---|
| Field | As CalendarDatePicker field. Unset segments show placeholder text in `text.secondary`. | | | |
| Flyout item | transparent, `text.primary` | `subtle.secondary` | `subtle.tertiary`, `text.secondary` | — |
| Up / down button | glyph `text.secondary` on acrylic | glyph `text.primary` | glyph `text.primary` | — |
| Accept / dismiss | `subtle.transparent` | `subtle.secondary`, `text.primary` | `subtle.tertiary` | — |

### Transitions

| What | Timing |
|---|---|
| Field brushes | Snap in WinUI (discrete keyframes). *Our rule:* `motion.duration_ms.controlFaster`, as `button.md`. |
| Month ↔ Year ↔ Decade zoom | Old view: opacity → 0 and scale → 0.84 (zooming out) or 1.29 (zooming in) over 150 ms. New view: starts at 1.29 / 0.84 at 150 ms, reaches opacity 1 and scale 1 at 500 ms. Background layer: held at 0 until 200 ms, then to 1 at 500 ms. All splines (0, 0, 0, 1) = `motion.easing.fastOutSlowIn`. |
| Header text on view change | Opacity 0 → 1, 167 ms |
| Previous / Next | Animated scroll by one month (system ScrollViewer timing *(unverified)*) |
| Spinner step | Animated scroll by one item (Up / Down); Home / End / Page jumps without animation, except PageUp / PageDown which animate |
| Reduced motion | Snap the zoom, the scrolls and the fades (`motion.usage.reducedMotion`) |

## 3. Interaction & keyboard

### CalendarDatePicker

| Input | Behaviour |
|---|---|
| Click / Enter / Space on the field | Open the calendar (`IsCalendarOpen = true`). Focus moves to the selected date, or today. |
| Arrow keys (in the grid) | Move focus by one cell; wraps across rows and scrolls into adjacent months |
| Home / End | First / last date of the current month (year or decade in the other views) |
| PageUp / PageDown | Same position in the previous / next month (year, decade). Clamped to Min / MaxDate. |
| Ctrl+Up / Ctrl+Down | Zoom out (Month → Year → Decade) / zoom in |
| Enter / Space on a day | Select it; the flyout closes and DateChanged fires. In year / decade views, Enter zooms into the item *(verify)*. |
| Header button | Zoom out one level. Disabled at Decade. |
| Previous / Next buttons | Scroll one month (year, decade). Disabled at Min / MaxDate. |
| Tab | Cycles header button → Previous → Next → grid (the grid is one tab stop) |
| Escape / click outside | Close without changing the date. Focus returns to the field. |
| Mouse wheel over the grid | Scroll by weeks (snap) |

### DatePicker

| Input | Behaviour |
|---|---|
| Click / Enter / Space / Alt+Down / Alt+Up on the field | Open the flyout |
| Up / Down | Previous / next value in the focused column (wraps where the column loops) |
| PageUp / PageDown | Move half a viewport |
| Home / End | First / last value |
| Left / Right | Move focus between columns (mirrored in RTL) |
| Enter / Space / Alt+Up / Alt+Down | Accept and close |
| Escape / click outside / Dismiss button | Close without changing the date |

## 4. Accessibility (UIA)

| Element | ControlType | Name | Patterns |
|---|---|---|---|
| CalendarDatePicker | `Button` (LocalizedControlType "calendar date picker") | Header text or explicit name | `Invoke` (opens the calendar), `Value` (formatted date; `IsReadOnly = true`) |
| CalendarView | `Calendar` | — | `Table`, `Grid`, `Value`, `Selection` |
| Day cell | `DataItem` | Full date | `SelectionItem`, `TableItem`, `GridItem` (visible cells), `ScrollItem` |
| Month / year cell | `Button` | Month or year | `Invoke`, `TableItem`, `GridItem`, `ScrollItem` |
| Header, Previous, Next | `Button` | Header text; "Previous" / "Next" *(our rule)* | `Invoke` |
| DatePicker | `Group` | Header, or "date picker" | — |
| DatePicker field | `Button` | "%1 %2 date picker" (header, date), e.g. "Start date 23 Mar 2011 date picker" | `Invoke` |
| Spinner flyout / column / item | `Pane` / `List` / `ListItem` | Column "Day " / "Month " / "Year " + parent name | List: `Selection`, `Scroll`, `ItemContainer`. Item: `SelectionItem`, `ScrollItem`. |

Raise `SelectionItem_ElementSelected` when the selected day changes. Raise `Value` property-changed on the picker when the date is committed.

### High contrast

| Part | Mapping |
|---|---|
| CalendarDatePicker field | Rest: fill `button`, text and border `buttonText`. Hover: fill `highlightText`; text, glyph and border `highlight`. Pressed: fill `window`, text and border `highlight`. Focused: fill `highlight`. Disabled: fill `window`, text and border `grayText`. |
| CalendarView | Background `button`, text `hotlight`, border `buttonText` |
| Day cell | Hover / pressed: fill `window`, ring `highlight`. Selected: ring `highlight`, text `highlight`. Today: fill `highlight`, text `highlightText`. Blackout: text `grayText`, strike `buttonText`. Out of scope: text `hotlight`, fill `button`. |
| DatePicker field | As CalendarDatePicker field. Dividers `buttonText` (disabled `grayText`). |
| Spinner flyout | Background `window`, border and dividers `windowText`. Highlight `highlight`. Selected or hovered item: fill `highlight`, text `highlightText`. Accept / dismiss: 1-DIP border `buttonText` (hover `highlight`). |
| Focus visual | Outer `windowText`, inner `window` |

## 5. Edge cases

- **Min / MaxDate:** out-of-range days are not rendered. Navigation clamps at the limits, and Previous / Next disable there.
- **No date selected:** placeholder text; `Value` returns an empty string.
- **Blackout dates** stay focusable but cannot be selected *(verify)*. Today can also be a blackout (0.40 opacity).
- **First day of week and calendar system** come from the locale (`FirstDayOfWeek`, `CalendarIdentifier`). Weekday names use the locale's abbreviated format.
- **RTL:** columns, arrows and Left / Right navigation mirror. The up / down carets do not.
- **Light-dismiss overlay:** off by default on desktop. If enabled, use `legacy.altMedium` (`SystemControlPageBackgroundMediumAltMediumBrush`).
- **Flyout near the screen edge:** the calendar may leave the window but must stay on the monitor's work area; flip above the field if there is no room below.
- **Reference:** WinUI 3 Gallery → Date and time → CalendarDatePicker / CalendarView / DatePicker.

Sources: microsoft-ui-xaml `controls/dev/CommonStyles/{CalendarDatePicker_themeresources.xaml, CalendarView_themeresources.xaml, DatePicker_themeresources.xaml, DateTimePickerFlyout_themeresources.xaml, Common_themeresources_any.xaml, Common_themeresources.xaml, Deprecated_themeresources_any.xaml, CornerRadius_themeresources.xaml, CommonStyles.vcxitems}`; `controls/dev/dll/Microsoft.UI.Xaml.Common.targets`; `controls/dev/Materials/Acrylic/AcrylicBrush_themeresources.xaml`; `dxaml/xcp/dxaml/lib/{DefaultStyles.cpp, calendardatepicker_partial.cpp, CalendarDatePickerAutomationPeer_Partial.cpp, CalendarView_Partial.h, CalendarView_Partial_Interaction.cpp, CalendarViewDayItem_Partial.cpp, CalendarViewAutomationPeer_Partial.cpp, CalendarViewBaseItemAutomationPeer_Partial.cpp, CalendarViewDayItemAutomationPeer_Partial.cpp, CalendarViewItemAutomationPeer_Partial.cpp, DatePicker_Partial.cpp, DatePickerAutomationPeer_Partial.cpp}`; `dxaml/xcp/components/runtimeEnabledFeatures/inc/OptionalChangeState.h`; `dxaml/xcp/core/core/elements/CalendarViewBaseItemChrome.cpp`; `dxaml/phone/lib/{LoopingSelector_Partial.cpp, DatePickerFlyout_Partial.cpp, DatePickerFlyoutPresenter_Partial.cpp, DateTimePickerFlyoutHelper.cpp, LoopingSelectorAutomationPeer_Partial.cpp, LoopingSelectorItemAutomationPeer_Partial.cpp, DatePickerFlyoutPresenterAutomationPeer_Partial.cpp}`; `dxaml/xcp/dxaml/dllsrv/winrt/Microsoft.UI.Xaml.Common.rc` (UIA strings); `dxaml/xcp/dxaml/themes/generic.xaml` (HC legacy brushes, `DateTimeFlyoutBorderThickness`, `SystemAltMediumColor`).
