import Effect
import FluentControls
import FluentLayout
import FluentOverlays
import FluentTokens
import Primitive
import Program
import Signals exposing [Attr, Elem, Handler, HandlerOf, Signal]
import SystemFacts

## Pure-Roc Fluent 2 date and time pickers composed from `Primitive` and
## `FluentTokens`, plus the pure Gregorian civil-date and clock-time domain
## they validate against. Decoupled from `Ui` to avoid circular imports.
FluentPickers := [].{

	## A Gregorian calendar date in the inclusive range 1753-01-01 through 9999-12-31.
	CivilDate := { year : U16, month : U8, day : U8 }.{

		## Construct a date without applying a locale, offset or timezone.
		from_parts : { year : U16, month : U8, day : U8 } -> Try(CivilDate, [YearOutOfRange, InvalidCalendarDate])
		from_parts = |fields| {
			if (fields.year < 1753 or fields.year > 9999) return Err(YearOutOfRange)
			if fields.day == 0 or fields.day > month_length(fields.year, fields.month) {
				Err(InvalidCalendarDate)
			} else {
				Ok(CivilDate.{ year: fields.year, month: fields.month, day: fields.day })
			}
		}

		## The original Gregorian components.
		parts : CivilDate -> { year : U16, month : U8, day : U8 }
		parts = |date| { year: date.year, month: date.month, day: date.day }

		## ISO `YYYY-MM-DD` text for interchange and app-defined summaries.
		to_iso : CivilDate -> Str
		to_iso = |date| "${pad_number(date.year.to_u64(), 4)}-${pad_number(date.month.to_u64(), 2)}-${pad_number(date.day.to_u64(), 2)}"

		is_eq : CivilDate, CivilDate -> Bool
		is_eq = |a, b| a.year == b.year and a.month == b.month and a.day == b.day
	}

	## An optional Gregorian civil date.
	DateSelection : [NoDate, Date(CivilDate)]

	## An optional inclusive limit on selectable dates (`NoLimit` keeps the supported range end).
	DateLimit : [NoLimit, Limit(CivilDate)]

	## Resolved inclusive selectable range, guaranteed to satisfy `min <= max`.
	DateBounds : { min : CivilDate, max : CivilDate }

	## A displayed calendar month.
	MonthView : { year : U16, month : U8 }

	## Day of the week in the Gregorian calendar.
	Weekday : [Sunday, Monday, Tuesday, Wednesday, Thursday, Friday, Saturday]

	## Where a calendar grid cell sits relative to the displayed month.
	DayOverflow : [Leading, InMonth, Trailing]

	## One of the 42 cells of a 6-week calendar grid. Leading and trailing cells may
	## fall outside the supported range (for example 1752-12-31 before January 1753),
	## so a cell carries raw Gregorian parts; `CivilDate.from_parts` validates them.
	DayCell : { year : U16, month : U8, day : U8, overflow : DayOverflow }

	## Why date text is not a valid civil date.
	DateParseError : [Empty, BadFormat, YearOutOfRange, InvalidCalendarDate]

	## Why a date is outside the selectable bounds.
	DateBoundsError : [BeforeMin, AfterMax]

	## Zoom level of the calendar flyout (`DayGrid` → `MonthGrid` → `YearGrid`).
	CalendarZoom : [DayGrid, MonthGrid, YearGrid]

	## Display and editing precision of a time picker.
	TimePrecision : [Minutes, Seconds]

	## Why committed date text was rejected.
	DateError : [Empty, BadFormat, YearOutOfRange, InvalidCalendarDate, BeforeMin, AfterMax, DateDisabled]

	## Input parts for constructing a [CivilTime] (`second` defaults to `0`).
	CivilTimeParts := { hour : U8, minute : U8, second : U8 ?? 0 }

	## A local clock reading with optional second precision (`second` defaults to `0`).
	CivilTime := { hour : U8, minute : U8, second : U8 ?? 0 }.{

		## Construct a 24-hour clock time.
		from_parts : CivilTimeParts -> Try(CivilTime, [HourOutOfRange, MinuteOutOfRange, SecondOutOfRange])
		from_parts = |fields|
			if fields.hour > 23 {
				Err(HourOutOfRange)
			} else if fields.minute > 59 {
				Err(MinuteOutOfRange)
			} else if fields.second > 59 {
				Err(SecondOutOfRange)
			} else {
				Ok(CivilTime.{ hour: fields.hour, minute: fields.minute, second: fields.second })
			}

		## The original 24-hour components.
		parts : CivilTime -> { hour : U8, minute : U8, second : U8 }
		parts = |time| { hour: time.hour, minute: time.minute, second: time.second }

		## 24-hour `HH:MM` text when `second == 0`, or `HH:MM:SS` when `second > 0`.
		to_iso : CivilTime -> Str
		to_iso = |time|
			if time.second == 0 {
				"${pad_number(time.hour.to_u64(), 2)}:${pad_number(time.minute.to_u64(), 2)}"
			} else {
				"${pad_number(time.hour.to_u64(), 2)}:${pad_number(time.minute.to_u64(), 2)}:${pad_number(time.second.to_u64(), 2)}"
			}

		## Explicit 24-hour ISO text at `Minutes` (`HH:MM`) or `Seconds` (`HH:MM:SS`) precision.
		to_iso_with : CivilTime, TimePrecision -> Str
		to_iso_with = |time, precision| match precision {
			Minutes => "${pad_number(time.hour.to_u64(), 2)}:${pad_number(time.minute.to_u64(), 2)}"
			Seconds => "${pad_number(time.hour.to_u64(), 2)}:${pad_number(time.minute.to_u64(), 2)}:${pad_number(time.second.to_u64(), 2)}"
		}

		is_eq : CivilTime, CivilTime -> Bool
		is_eq = |a, b| a.hour == b.hour and a.minute == b.minute and a.second == b.second
	}

	## An optional time of day without a timezone or offset.
	TimeSelection : [NoTime, Time(CivilTime)]

	## Why time text is not a valid clock time.
	TimeError : [Empty, BadFormat, HourOutOfRange, MinuteOutOfRange, SecondOutOfRange]

	## Half of a 12-hour clock day.
	Period : [Am, Pm]

	## A clock time on the 12-hour dial (`hour` is `1..=12`).
	TwelveHourTime : { hour : U8, minute : U8, period : Period }

	## One looping-selector column of the time flyout.
	TimeColumn : [HourColumn, MinuteColumn, SecondColumn, PeriodColumn]

	## Visible items of one looping-selector column (empty where the column does not loop).
	ColumnItems : { previous : Str, current : Str, next : Str }

	## Keyboard intent inside the editable picker field.
	FieldKeyAction : [Commit, Revert, OpenPicker, Ignored]

	## Keyboard intent inside the calendar grid.
	CalendarKeyAction : [MoveTo(CivilDate), Choose(CivilDate), Dismiss, Ignored]

	## Keyboard intent inside a time-flyout column.
	ColumnKeyAction : [Step(I64), First, Last, Accept, Dismiss, Ignored]

	## Outcome of committing an editable field draft.
	DraftOutcome(sel, err) : [Unchanged, Commit(sel), Reject(err)]

	## Everything one calendar day cell renders.
	DayCellModel : {
		label : Str,
		name : Str,
		overflow : DayOverflow,
		selectable : Bool,
		blacked_out : Bool,
		selected : Bool,
		today : Bool,
		cursor : Bool,
	}

	## Calendar day-cell colors across Light, Dark, and High Contrast themes.
	DayTokens : FluentTokens.PickerDayTokens

	## Looping-selector item colors for date and time spinners.
	ItemTokens : FluentTokens.PickerItemTokens

	## Flat surface colors (fill, border, and the text drawn on it).
	SurfaceTokens : FluentTokens.PickerSurfaceTokens

	## Picker tokens resolved from [FluentTokens.Tokens] for Light, Dark, and the
	## 8-slot High Contrast palette.
	PickerTokens : {
		high_contrast : Bool,
		reduced_motion : Bool,
		field : FluentTokens.FieldTokens,
		toggle : FluentTokens.ButtonVariantTokens,
		calendar : SurfaceTokens,
		nav : FluentTokens.ButtonVariantTokens,
		weekday_text : FluentTokens.Rgba,
		day : DayTokens,
		flyout : SurfaceTokens,
		item : ItemTokens,
		spinner_arrow : FluentTokens.ButtonVariantTokens,
		command : FluentTokens.ButtonVariantTokens,
		label : FluentTokens.Rgba,
		label_disabled : FluentTokens.Rgba,
		error_text : FluentTokens.Rgba,
		focus_outer : FluentTokens.Rgba,
		focus_inner : FluentTokens.Rgba,
		typography : FluentTokens.Typography,
	}

	## Props for `FluentPickers.date_picker` and `FluentPickers.hosted_date_picker`.
	## `min` / `max` limit the selectable range; `today` marks the current date in
	## the calendar (the view has no clock of its own). `on_change` receives the
	## committed selection; an event that commits nothing (another key, a focus
	## change, calendar navigation) re-delivers the current selection, so the
	## handler must be idempotent.
	DatePickerProps(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, DateSelection),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		min : Signal(ctx, DateLimit) ?? Signals.const(NoLimit),
		max : Signal(ctx, DateLimit) ?? Signals.const(NoLimit),
		today : Signal(ctx, DateSelection) ?? Signals.const(NoDate),
		is_date_disabled : (CivilDate -> Bool) ?? |_| Bool.False,
		first_day_of_week : Weekday ?? Sunday,
		show_today : Bool ?? Bool.True,
		show_clear : Bool ?? Bool.True,
		feedback : Signal(ctx, FluentControls.Feedback) ?? Signals.const(Clear),
		placeholder : Str ?? "YYYY-MM-DD",
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Props for `FluentPickers.time_picker` and `FluentPickers.hosted_time_picker`.
	## `minute_increment` maps 0 to 60 (only `:00`), keeps 1–59, and falls back
	## to 1 for values above 59. `on_change` re-delivers the current selection
	## for events that commit nothing, as for the date picker.
	TimePickerProps(ctx) := {
		label : Signal(ctx, Str),
		on_change : HandlerOf(ctx, TimeSelection),
		enabled : Signal(ctx, Bool) ?? Signals.const(Bool.True),
		minute_increment : U8 ?? 1,
		second_increment : U8 ?? 1,
		precision : TimePrecision ?? Minutes,
		use_24_hour : Bool ?? Bool.True,
		placeholder : Str ?? "HH:MM",
		reference : Str ?? "",
		extra_attrs : List(Attr(ctx)) ?? [],
		on_system_facts : [NoHandler, Handle(Handler(ctx))] ?? NoHandler,
	}

	## Pure-Roc Fluent 2 date picker: an editable 32 DIP field for
	## ISO `YYYY-MM-DD` entry (Enter or leaving the field commits, Escape reverts,
	## invalid text keeps the draft and shows `system.critical` feedback) with a
	## trailing calendar toggle (U+E787) that expands a keyboard-navigable 6×7 month
	## calendar. The picker's root `prim-box` carries `spec-kind="date-picker"`,
	## `a11y-name`, `a11y-disabled`, `spec-value` and `spec-invalid`; it sits in a
	## plain layout `prim-box` that takes `extra_attrs` (attributes cannot enter the
	## picker's local-state context).
	date_picker : Signal(ctx, DateSelection), DatePickerProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	date_picker = |value, props, tokens| picker_shell(props.extra_attrs, date_picker_view(value, props, tokens))

	## Self-hosted date picker: a single outer `prim-box` (so it can be a table-view
	## row template) around a token-styled picker resolved directly by `SceneTokens`
	## (zero `roc-system-facts` / zero Roc turns on theme or hover). The outer box
	## takes `extra_attrs`; the picker inside it is the spec root.
	hosted_date_picker : Signal(ctx, DateSelection), DatePickerProps(ctx) -> Elem(ctx)
	hosted_date_picker = |value, props| picker_shell(
		props.extra_attrs,
		hosted_date_picker_view(value, props),
	)

	## Pure-Roc Fluent 2 time picker: an editable 32 DIP field for
	## `HH:MM` (or `h:MM AM`) entry with the same commit / revert / invalid rules as
	## the date picker, and a trailing clock toggle (U+E823) that expands the
	## looping hour / minute / period selector with Accept (U+E8FB) and Dismiss
	## (U+E711). The root `prim-box` carries `spec-kind="time-picker"`, `spec-value`
	## (24-hour `HH:MM`) and `spec-invalid`, inside a layout `prim-box` that takes
	## `extra_attrs`.
	time_picker : Signal(ctx, TimeSelection), TimePickerProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
	time_picker = |value, props, tokens| picker_shell(props.extra_attrs, time_picker_view(value, props, tokens))

	## Self-hosted time picker: a single outer `prim-box` around a token-styled
	## picker resolved directly by `SceneTokens` (zero `roc-system-facts`). The
	## outer box takes `extra_attrs`.
	hosted_time_picker : Signal(ctx, TimeSelection), TimePickerProps(ctx) -> Elem(ctx)
	hosted_time_picker = |value, props| picker_shell(
		props.extra_attrs,
		hosted_time_picker_view(value, props),
	)

	# --- Civil date domain ---

	## Earliest supported date (1753-01-01).
	earliest_date : CivilDate
	earliest_date = CivilDate.{ year: 1753, month: 1, day: 1 }

	## Latest supported date (9999-12-31).
	latest_date : CivilDate
	latest_date = CivilDate.{ year: 9999, month: 12, day: 31 }

	## Gregorian leap-year rule.
	is_leap_year : U16 -> Bool
	is_leap_year = |year| year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)

	## Days in a Gregorian month (`0` for a month outside `1..=12`).
	days_in_month : U16, U8 -> U8
	days_in_month = |year, month| month_length(year, month)

	## Days since 1970-01-01 (negative before).
	date_to_days : CivilDate -> I64
	date_to_days = |date| days_from_parts(date.year.to_i64(), date.month.to_i64(), date.day.to_i64())

	## The civil date `days` after 1970-01-01, if it is in the supported range.
	date_from_days : I64 -> Try(CivilDate, [YearOutOfRange])
	date_from_days = |days| {
		{ year, month, day } = parts_from_days(days)
		if year < 1753 or year > 9999 {
			Err(YearOutOfRange)
		} else {
			Ok(CivilDate.{ year: year.to_u16_wrap(), month: month.to_u8_wrap(), day: day.to_u8_wrap() })
		}
	}

	## Day of the week of a civil date.
	day_of_week : CivilDate -> Weekday
	day_of_week = |date| weekday_from_index(floor_mod(date_to_days(date) + 4, 7))

	## Sunday-first column index (`0..=6`) of a weekday.
	weekday_index : Weekday -> U64
	weekday_index = |weekday| match weekday {
		Sunday => 0
		Monday => 1
		Tuesday => 2
		Wednesday => 3
		Thursday => 4
		Friday => 5
		Saturday => 6
	}

	## English weekday name.
	weekday_name : Weekday -> Str
	weekday_name = |weekday| match weekday {
		Sunday => "Sunday"
		Monday => "Monday"
		Tuesday => "Tuesday"
		Wednesday => "Wednesday"
		Thursday => "Thursday"
		Friday => "Friday"
		Saturday => "Saturday"
	}

	## Two-letter English weekday abbreviation for the calendar header row.
	weekday_short : Weekday -> Str
	weekday_short = |weekday| match weekday {
		Sunday => "Su"
		Monday => "Mo"
		Tuesday => "Tu"
		Wednesday => "We"
		Thursday => "Th"
		Friday => "Fr"
		Saturday => "Sa"
	}

	## English month name (`""` for a month outside `1..=12`).
	month_name : U8 -> Str
	month_name = |month| match month {
		1 => "January"
		2 => "February"
		3 => "March"
		4 => "April"
		5 => "May"
		6 => "June"
		7 => "July"
		8 => "August"
		9 => "September"
		10 => "October"
		11 => "November"
		12 => "December"
		_ => ""
	}

	## Long English date name for assistive technology, e.g. "Wednesday, December 9, 2026".
	date_long_name : CivilDate -> Str
	date_long_name = |date| "${weekday_name(day_of_week(date))}, ${month_name(date.month)} ${date.day.to_str()}, ${date.year.to_str()}"

	## Move a date by whole days.
	add_days : CivilDate, I64 -> Try(CivilDate, [YearOutOfRange])
	add_days = |date, days| date_from_days(date_to_days(date) + days)

	## Move a date by whole months, clamping the day to the target month's length
	## (2024-01-31 plus one month is 2024-02-29).
	add_months : CivilDate, I64 -> Try(CivilDate, [YearOutOfRange])
	add_months = |date, months| {
		view = step_month({ year: date.year, month: date.month }, months)?
		day = date.day.min(month_length(view.year, view.month))
		Ok(CivilDate.{ year: view.year, month: view.month, day })
	}

	## Step a displayed month across year boundaries.
	step_month : MonthView, I64 -> Try(MonthView, [YearOutOfRange])
	step_month = |view, months| {
		total = view.year.to_i64() * 12 + view.month.to_i64() - 1 + months
		year = floor_div(total, 12)
		month = floor_mod(total, 12) + 1
		if year < 1753 or year > 9999 {
			Err(YearOutOfRange)
		} else {
			Ok({ year: year.to_u16_wrap(), month: month.to_u8_wrap() })
		}
	}

	## The month a date falls in.
	month_of : CivilDate -> MonthView
	month_of = |date| { year: date.year, month: date.month }

	## Order two displayed months.
	compare_months : MonthView, MonthView -> [Lt, Eq, Gt]
	compare_months = |a, b| {
		ka = a.year.to_u32() * 12 + a.month.to_u32()
		kb = b.year.to_u32() * 12 + b.month.to_u32()
		if ka < kb {
			Lt
		} else if ka > kb {
			Gt
		} else {
			Eq
		}
	}

	## Order two civil dates.
	compare_dates : CivilDate, CivilDate -> [Lt, Eq, Gt]
	compare_dates = |a, b| {
		ka = date_key(a)
		kb = date_key(b)
		if ka < kb {
			Lt
		} else if ka > kb {
			Gt
		} else {
			Eq
		}
	}

	## Convert Windows `LOCALE_IFIRSTDAYOFWEEK` (`0` = Monday .. `6` = Sunday) to [Weekday].
	weekday_from_windows : U8 -> Weekday
	weekday_from_windows = |win_day| match win_day {
		0 => Monday
		1 => Tuesday
		2 => Wednesday
		3 => Thursday
		4 => Friday
		5 => Saturday
		_ => Sunday
	}

	## Seven weekdays ordered starting from `first_day_of_week`.
	weekdays_from : Weekday -> List(Weekday)
	weekdays_from = |start| {
		base = weekday_index(start)
		var $out = List.with_capacity(7)
		var $i = 0.U64
		while $i < 7 {
			$out = $out.append(weekday_from_index(((base + $i) % 7).to_i64_wrap()))
			$i = $i + 1
		}
		$out
	}

	## Three-letter English month abbreviation (`"Jan"`..`"Dec"`).
	month_short_name : U8 -> Str
	month_short_name = |month| match month {
		1 => "Jan"
		2 => "Feb"
		3 => "Mar"
		4 => "Apr"
		5 => "May"
		6 => "Jun"
		7 => "Jul"
		8 => "Aug"
		9 => "Sep"
		10 => "Oct"
		11 => "Nov"
		12 => "Dec"
		_ => ""
	}

	## Zoom out one calendar level (`DayGrid -> MonthGrid -> YearGrid`).
	zoom_out : CalendarZoom -> CalendarZoom
	zoom_out = |zoom| match zoom {
		DayGrid => MonthGrid
		MonthGrid | YearGrid => YearGrid
	}

	## Zoom in one calendar level (`YearGrid -> MonthGrid -> DayGrid`).
	zoom_in : CalendarZoom -> CalendarZoom
	zoom_in = |zoom| match zoom {
		YearGrid => MonthGrid
		MonthGrid | DayGrid => DayGrid
	}

	## Start year of the decade containing `year` (e.g. `2026 -> 2020`).
	decade_start : U16 -> U16
	decade_start = |year| (year // 10) * 10

	## Twelve year cells for the 4×3 decade grid starting at `decade_start(year)`.
	year_grid_years : U16 -> List(U16)
	year_grid_years = |year| {
		start = decade_start(year).to_u32()
		var $out = List.with_capacity(12)
		var $i = 0.U32
		while $i < 12 {
			$out = $out.append((start + $i).min(9999).to_u16_wrap())
			$i = $i + 1
		}
		$out
	}

	## Header button label for the active `CalendarZoom` level.
	calendar_header_title : MonthView, CalendarZoom -> Str
	calendar_header_title = |view, zoom| match zoom {
		DayGrid => "${month_name(view.month)} ${view.year.to_str()}"
		MonthGrid => view.year.to_str()
		YearGrid => {
			start = decade_start(view.year)
			end = (start.to_u32() + 9).min(9999)
			"${start.to_str()} – ${end.to_str()}"
		}
	}

	## The cell for `index` (`0..=41`) of the 6×7 calendar grid starting on `first_day_of_week`.
	grid_cell_with_start : MonthView, Weekday, U64 -> DayCell
	grid_cell_with_start = |view, first_day_of_week, index| {
		first = days_from_parts(view.year.to_i64(), view.month.to_i64(), 1)
		first_wd = floor_mod(first + 4, 7)
		start_wd = weekday_index(first_day_of_week).to_i64_wrap()
		leading = floor_mod(first_wd - start_wd, 7)
		offset = index.to_i64_wrap() - leading
		length = month_length(view.year, view.month).to_i64()
		if offset < 0 {
			previous = step_month_raw(view, -1)
			{ year: previous.year, month: previous.month, day: (month_length(previous.year, previous.month).to_i64() + offset + 1).to_u8_wrap(), overflow: Leading }
		} else if offset >= length {
			following = step_month_raw(view, 1)
			{ year: following.year, month: following.month, day: (offset - length + 1).to_u8_wrap(), overflow: Trailing }
		} else {
			{ year: view.year, month: view.month, day: (offset + 1).to_u8_wrap(), overflow: InMonth }
		}
	}

	## All 42 cells (6 weeks × 7 days) of a month's calendar grid starting on `first_day_of_week`.
	calendar_month_grid_with_start : U16, U8, Weekday -> List(DayCell)
	calendar_month_grid_with_start = |year, month, first_day_of_week| {
		view = { year, month }
		var $cells = List.with_capacity(grid_cell_count)
		var $index = 0.U64
		while $index < grid_cell_count {
			$cells = $cells.append(grid_cell_with_start(view, first_day_of_week, $index))
			$index = $index + 1
		}
		$cells
	}

	## The cell for `index` (`0..=41`) of the 6×7 Sunday-first grid of a month.
	grid_cell : MonthView, U64 -> DayCell
	grid_cell = |view, index| grid_cell_with_start(view, Sunday, index)

	## All 42 cells (6 weeks × 7 days, Sunday first) of a month's calendar grid,
	## with leading and trailing overflow days from the adjacent months.
	calendar_month_grid : U16, U8 -> List(DayCell)
	calendar_month_grid = |year, month| calendar_month_grid_with_start(year, month, Sunday)

	## Resolve optional limits into inclusive bounds inside the supported range.
	## A `max` earlier than `min` collapses to `min`.
	date_bounds : DateLimit, DateLimit -> DateBounds
	date_bounds = |min_limit, max_limit| {
		min = match min_limit {
			NoLimit => earliest_date
			Limit(date) => date
		}
		max = match max_limit {
			NoLimit => latest_date
			Limit(date) => date
		}
		if compare_dates(max, min) == Lt {
			{ min, max: min }
		} else {
			{ min, max }
		}
	}

	## Check that a date lies inside inclusive bounds.
	check_bounds : CivilDate, DateBounds -> Try(CivilDate, DateBoundsError)
	check_bounds = |date, bounds|
		if compare_dates(date, bounds.min) == Lt {
			Err(BeforeMin)
		} else if compare_dates(date, bounds.max) == Gt {
			Err(AfterMax)
		} else {
			Ok(date)
		}

	## Clamp a date into inclusive bounds.
	clamp_date : CivilDate, DateBounds -> CivilDate
	clamp_date = |date, bounds|
		if compare_dates(date, bounds.min) == Lt {
			bounds.min
		} else if compare_dates(date, bounds.max) == Gt {
			bounds.max
		} else {
			date
		}

	## Parse ISO `YYYY-MM-DD` text (surrounding whitespace ignored; month and day
	## may have one or two digits).
	parse_date : Str -> Try(CivilDate, DateParseError)
	parse_date = |text| {
		trimmed = text.trim()
		if trimmed.is_empty() {
			return Err(Empty)
		}
		match trimmed.split_on("-") {
			[year_text, month_text, day_text] => {
				if !(is_digits(year_text, 1, 9) and is_digits(month_text, 1, 2) and is_digits(day_text, 1, 2)) {
					return Err(BadFormat)
				}
				year = U32.from_str(year_text) ? |_| BadFormat
				month = U8.from_str(month_text) ? |_| BadFormat
				day = U8.from_str(day_text) ? |_| BadFormat
				if year < 1753 or year > 9999 {
					return Err(YearOutOfRange)
				}
				CivilDate.from_parts({ year: year.to_u16_wrap(), month, day })
					.map_err(
						|err| match err {
							YearOutOfRange => YearOutOfRange
							InvalidCalendarDate => InvalidCalendarDate
						},
					)
			}
			_ => Err(BadFormat)
		}
	}

	## Format an optional date as ISO `YYYY-MM-DD` (`""` for no date).
	format_date_selection : DateSelection -> Str
	format_date_selection = |selection| match selection {
		NoDate => ""
		Date(date) => date.to_iso()
	}

	## Validate committed field text against bounds and a blackout predicate.
	commit_date_text_with : Str, DateBounds, (CivilDate -> Bool) -> Try(DateSelection, DateError)
	commit_date_text_with = |text, bounds, is_disabled|
		match parse_date(text) {
			Err(Empty) => Ok(NoDate)
			Err(BadFormat) => Err(BadFormat)
			Err(YearOutOfRange) => Err(YearOutOfRange)
			Err(InvalidCalendarDate) => Err(InvalidCalendarDate)
			Ok(date) =>
				match check_bounds(date, bounds) {
					Err(BeforeMin) => Err(BeforeMin)
					Err(AfterMax) => Err(AfterMax)
					Ok(valid) => if (is_disabled(valid)) Err(DateDisabled) else Ok(Date(valid))
				}
		}

	## Validate committed field text: empty text clears the date, otherwise it must
	## parse and lie inside the bounds.
	commit_date_text : Str, DateBounds -> Try(DateSelection, DateError)
	commit_date_text = |text, bounds| commit_date_text_with(text, bounds, |_| Bool.False)

	## Resolve an editable date draft with bounds and a blackout predicate.
	resolve_date_draft_with : [Clean, Dirty(Str)], DateBounds, (CivilDate -> Bool) -> DraftOutcome(DateSelection, DateError)
	resolve_date_draft_with = |draft, bounds, is_disabled| match draft {
		Clean => Unchanged
		Dirty(text) =>
			match commit_date_text_with(text, bounds, is_disabled) {
				Ok(selection) => Commit(selection)
				Err(err) => Reject(err)
			}
	}

	## Resolve an editable date draft: `Unchanged` when nothing was typed.
	resolve_date_draft : [Clean, Dirty(Str)], DateBounds -> DraftOutcome(DateSelection, DateError)
	resolve_date_draft = |draft, bounds| resolve_date_draft_with(draft, bounds, |_| Bool.False)

	## Inline validation message for a rejected date.
	date_error_message : DateError, DateBounds -> Str
	date_error_message = |err, bounds| match err {
		Empty => "Enter a date as YYYY-MM-DD."
		BadFormat => "Enter a date as YYYY-MM-DD."
		YearOutOfRange => "Enter a year from 1753 through 9999."
		InvalidCalendarDate => "That date is not on the calendar."
		BeforeMin => "Choose a date on or after ${bounds.min.to_iso()}."
		AfterMax => "Choose a date on or before ${bounds.max.to_iso()}."
		DateDisabled => "That date is unavailable."
	}

	## Where the calendar opens: a valid draft, else the selected date, else today,
	## else 2000-01-01, clamped into the bounds.
	calendar_anchor : [Clean, Dirty(Str)], DateSelection, DateSelection, DateBounds -> CivilDate
	calendar_anchor = |draft, value, today, bounds| {
		drafted = match draft {
			Dirty(text) => parse_date(text) ?? fallback_anchor(value, today)
			Clean => fallback_anchor(value, today)
		}
		clamp_date(drafted, bounds)
	}

	## Everything one calendar cell renders for the displayed month with custom weekday start and blackout predicate.
	day_cell_model_with : {
		view : MonthView,
		first_day_of_week : Weekday,
		index : U64,
		value : DateSelection,
		today : DateSelection,
		cursor : CivilDate,
		bounds : DateBounds,
		is_date_disabled : CivilDate -> Bool,
	} -> DayCellModel
	day_cell_model_with = |input| {
		cell = grid_cell_with_start(input.view, input.first_day_of_week, input.index)
		label = cell.day.to_str()
		check_disabled = input.is_date_disabled
		match CivilDate.from_parts({ year: cell.year, month: cell.month, day: cell.day }) {
			Err(_) => { label, name: "", overflow: cell.overflow, selectable: Bool.False, blacked_out: Bool.False, selected: Bool.False, today: Bool.False, cursor: Bool.False }
			Ok(date) => {
				in_bounds = check_bounds(date, input.bounds).is_ok()
				blacked_out = in_bounds and check_disabled(date)
				{
					label,
					name: date_long_name(date),
					overflow: cell.overflow,
					selectable: in_bounds and !blacked_out,
					blacked_out,
					selected: input.value == Date(date),
					today: input.today == Date(date),
					cursor: date == input.cursor,
				}
			}
		}
	}

	## Everything one calendar cell renders for the displayed month.
	day_cell_model : { view : MonthView, index : U64, value : DateSelection, today : DateSelection, cursor : CivilDate, bounds : DateBounds } -> DayCellModel
	day_cell_model = |input| day_cell_model_with({
		view: input.view,
		first_day_of_week: Sunday,
		index: input.index,
		value: input.value,
		today: input.today,
		cursor: input.cursor,
		bounds: input.bounds,
		is_date_disabled: |_| Bool.False,
	})

	## The selectable date in grid cell `index` with custom weekday start and blackout predicate.
	grid_cell_date_with : MonthView, Weekday, U64, DateBounds, (CivilDate -> Bool) -> Try(CivilDate, [NotSelectable])
	grid_cell_date_with = |view, first_day_of_week, index, bounds, is_disabled| {
		cell = grid_cell_with_start(view, first_day_of_week, index)
		date = CivilDate.from_parts({ year: cell.year, month: cell.month, day: cell.day }) ? |_| NotSelectable
		valid = check_bounds(date, bounds) ? |_| NotSelectable
		if (is_disabled(valid)) Err(NotSelectable) else Ok(valid)
	}

	## The selectable date in grid cell `index`, if any.
	grid_cell_date : MonthView, U64, DateBounds -> Try(CivilDate, [NotSelectable])
	grid_cell_date = |view, index, bounds| grid_cell_date_with(view, Sunday, index, bounds, |_| Bool.False)

	## Classify a key press in the editable picker field (Enter commits, Escape
	## reverts, Alt+Down / Alt+Up opens the picker).
	field_key_action : Primitive.KeyEvent -> FieldKeyAction
	field_key_action = |ev|
		if ev.mods.ctrl or ev.mods.meta {
			Ignored
		} else if ev.mods.alt and (ev.key == "ArrowDown" or ev.key == "ArrowUp") {
			OpenPicker
		} else if ev.mods.alt {
			Ignored
		} else if ev.key == "Enter" {
			Commit
		} else if ev.key == "Escape" {
			Revert
		} else {
			Ignored
		}

	## Classify a key press in the calendar grid: arrows move by day or week,
	## PageUp / PageDown by month, Home / End to the month's ends, all clamped to
	## the bounds; Enter / Space choose; Escape dismisses.
	calendar_key_action : CivilDate, Primitive.KeyEvent, DateBounds -> CalendarKeyAction
	calendar_key_action = |cursor, ev, bounds| {
		if ev.mods.ctrl or ev.mods.alt or ev.mods.meta {
			return Ignored
		}
		by_days = |days| MoveTo(clamp_date(add_days(cursor, days) ?? (if (days < 0) bounds.min else bounds.max), bounds))
		by_months = |months| MoveTo(clamp_date(add_months(cursor, months) ?? (if (months < 0) bounds.min else bounds.max), bounds))
		match ev.key {
			"ArrowLeft" => by_days(-1)
			"ArrowRight" => by_days(1)
			"ArrowUp" => by_days(-7)
			"ArrowDown" => by_days(7)
			"PageUp" => by_months(-1)
			"PageDown" => by_months(1)
			"Home" => MoveTo(clamp_date({ ..cursor, day: 1 }, bounds))
			"End" => MoveTo(clamp_date({ ..cursor, day: month_length(cursor.year, cursor.month) }, bounds))
			"Enter" | " " | "Space" => Choose(cursor)
			"Escape" => Dismiss
			_ => Ignored
		}
	}

	# --- Civil time domain ---

	## Parse `HH:MM` or `HH:MM:SS` on the 24-hour clock, or `h:MM AM` / `h:MM PM`
	## on the 12-hour clock (case-insensitive, optional space). Seconds are
	## validated, then floored away: the picker has minute precision.
	parse_time : Str -> Try(CivilTime, TimeError)
	parse_time = |text| {
		trimmed = text.trim()
		if trimmed.is_empty() {
			return Err(Empty)
		}
		{ body, period } = split_period(trimmed)
		fields = match body.split_on(":") {
			[h, m] => { hour_text: h, minute_text: m, second_text: "00" }
			[h, m, s] => { hour_text: h, minute_text: m, second_text: s }
			_ => return Err(BadFormat)
		}
		if !(is_digits(fields.hour_text, 1, 2) and is_digits(fields.minute_text, 2, 2) and is_digits(fields.second_text, 2, 2)) {
			return Err(BadFormat)
		}
		hour = U8.from_str(fields.hour_text) ? |_| BadFormat
		minute = U8.from_str(fields.minute_text) ? |_| BadFormat
		second = U8.from_str(fields.second_text) ? |_| BadFormat
		hour24 = match period {
			NoPeriod => hour
			Period(p) => {
				if hour < 1 or hour > 12 {
					return Err(HourOutOfRange)
				}
				hour_from_twelve(hour, p)
			}
		}
		if hour24 > 23 {
			Err(HourOutOfRange)
		} else if minute > 59 {
			Err(MinuteOutOfRange)
		} else if second > 59 {
			Err(SecondOutOfRange)
		} else {
			Ok(CivilTime.{ hour: hour24, minute, second })
		}
	}

	## Format an optional time as 24-hour `HH:MM` (or `HH:MM:SS` when seconds are non-zero).
	format_time_selection : TimeSelection -> Str
	format_time_selection = |selection| match selection {
		NoTime => ""
		Time(time) => time.to_iso()
	}

	## Format a time on the 12-hour dial at explicit precision, e.g. "9:05 AM" or "9:05:30 AM".
	format_time_12_with : CivilTime, TimePrecision -> Str
	format_time_12_with = |time, precision| {
		twelve = to_12_hour(time)
		match precision {
			Minutes => "${twelve.hour.to_str()}:${pad_number(time.minute.to_u64(), 2)} ${period_word(twelve.period)}"
			Seconds => "${twelve.hour.to_str()}:${pad_number(time.minute.to_u64(), 2)}:${pad_number(time.second.to_u64(), 2)} ${period_word(twelve.period)}"
		}
	}

	## Format a time on the 12-hour dial, e.g. "9:05 AM", "12:00 PM".
	format_time_12 : CivilTime -> Str
	format_time_12 = |time| format_time_12_with(time, if (time.second == 0) Minutes else Seconds)

	## Field text for a time on the chosen clock and precision.
	format_time_display_with : CivilTime, Bool, TimePrecision -> Str
	format_time_display_with = |time, use_24_hour, precision|
		if (use_24_hour) time.to_iso_with(precision) else format_time_12_with(time, precision)

	## Field text for a time on the chosen clock.
	format_time_display : CivilTime, Bool -> Str
	format_time_display = |time, use_24_hour| if (use_24_hour) time.to_iso() else format_time_12(time)

	## Convert a 24-hour time to the 12-hour dial (00:xx is 12 AM, 12:xx is 12 PM).
	to_12_hour : CivilTime -> TwelveHourTime
	to_12_hour = |time| {
		period = if (time.hour < 12) Am else Pm
		dial = time.hour % 12
		{ hour: if (dial == 0) 12 else dial, minute: time.minute, period }
	}

	## Convert a 12-hour dial reading to a 24-hour time.
	from_12_hour : TwelveHourTime -> Try(CivilTime, [HourOutOfRange, MinuteOutOfRange])
	from_12_hour = |twelve|
		if twelve.hour < 1 or twelve.hour > 12 {
			Err(HourOutOfRange)
		} else {
			match CivilTime.from_parts({ hour: hour_from_twelve(twelve.hour, twelve.period), minute: twelve.minute }) {
				Ok(t) => Ok(t)
				Err(HourOutOfRange) => Err(HourOutOfRange)
				Err(MinuteOutOfRange) | Err(SecondOutOfRange) => Err(MinuteOutOfRange)
			}
		}

	## Normalize `MinuteIncrement`: 0 means 60 (only ":00"),
	## 1–59 are kept, anything else falls back to the default 1.
	normalize_increment : U8 -> U8
	normalize_increment = |increment|
		if increment == 0 {
			60
		} else if increment <= 59 {
			increment
		} else {
			1
		}

	## Floor a time's minutes to the (normalized) increment: `minute − minute mod n`.
	floor_to_increment : CivilTime, U8 -> CivilTime
	floor_to_increment = |time, increment| {
		n = normalize_increment(increment)
		{ ..time, minute: time.minute - time.minute % n }
	}

	## The minute column values `0, n, 2n, … < 60`.
	minute_values : U8 -> List(U8)
	minute_values = |increment| {
		n = normalize_increment(increment)
		var $values = []
		var $minute = 0.U8
		while $minute < 60 {
			$values = $values.append($minute)
			$minute = $minute + n
		}
		$values
	}

	## Step the hour column. The 24-hour column loops 0…23; the 12-hour column loops
	## 12, 1…11 and keeps the period, as WinUI's looping selector does.
	step_hour : CivilTime, I64, Bool -> CivilTime
	step_hour = |time, steps, use_24_hour|
		if use_24_hour {
			{ ..time, hour: floor_mod(time.hour.to_i64() + steps, 24).to_u8_wrap() }
		} else {
			base = if (time.hour < 12) 0 else 12
			dial = floor_mod((time.hour % 12).to_i64() + steps, 12).to_u8_wrap()
			{ ..time, hour: base + dial }
		}

	## Step the minute column over the increment's values. It loops without
	## carrying into the hour; with an increment of 60 it holds still.
	step_minute : CivilTime, I64, U8 -> CivilTime
	step_minute = |time, steps, increment| {
		values = minute_values(increment)
		floored = floor_to_increment(time, increment)
		count = values.len().to_i64_wrap()
		position = floored.minute.to_i64() // normalize_increment(increment).to_i64()
		next = values.get(floor_mod(position + steps, count).to_u64_wrap()) ?? floored.minute
		{ ..time, minute: next }
	}

	## Move a time into the other half of the day.
	toggle_period : CivilTime -> CivilTime
	toggle_period = |time| { ..time, hour: if (time.hour < 12) time.hour + 12 else time.hour - 12 }

	## Put a time into the given half of the day.
	set_period : CivilTime, Period -> CivilTime
	set_period = |time, period| match (period, time.hour < 12) {
		(Am, Bool.True) | (Pm, Bool.False) => time
		_ => toggle_period(time)
	}

	## Floor a time's seconds to the (normalized) second increment.
	floor_to_second_increment : CivilTime, U8 -> CivilTime
	floor_to_second_increment = |time, second_increment| {
		n = normalize_increment(second_increment)
		{ ..time, second: time.second - time.second % n }
	}

	## The second column values `0, n, 2n, … < 60`.
	second_values : U8 -> List(U8)
	second_values = |second_increment| minute_values(second_increment)

	## Step the second column over `second_increment`'s values (loops without carrying into minute).
	step_second : CivilTime, I64, U8 -> CivilTime
	step_second = |time, steps, second_increment| {
		values = second_values(second_increment)
		floored = floor_to_second_increment(time, second_increment)
		count = values.len().to_i64_wrap()
		position = floored.second.to_i64() // normalize_increment(second_increment).to_i64()
		next = values.get(floor_mod(position + steps, count).to_u64_wrap()) ?? floored.second
		{ ..time, second: next }
	}

	## Validate committed field text with explicit precision and minute/second increments.
	commit_time_text_with : Str, U8, U8, TimePrecision -> Try(TimeSelection, TimeError)
	commit_time_text_with = |text, minute_increment, second_increment, precision|
		match parse_time(text) {
			Err(Empty) => Ok(NoTime)
			Err(err) => Err(err)
			Ok(time) => {
				floored_min = floor_to_increment(time, minute_increment)
				final_time = match precision {
					Minutes => { ..floored_min, second: 0 }
					Seconds => floor_to_second_increment(floored_min, second_increment)
				}
				Ok(Time(final_time))
			}
		}

	## Validate committed field text: empty text clears the time, otherwise it must
	## parse; the result is floored to the minute increment (with seconds floored to 0).
	commit_time_text : Str, U8 -> Try(TimeSelection, TimeError)
	commit_time_text = |text, increment| commit_time_text_with(text, increment, 1, Minutes)

	## Resolve an editable time draft with explicit precision and increments.
	resolve_time_draft_with : [Clean, Dirty(Str)], U8, U8, TimePrecision -> DraftOutcome(TimeSelection, TimeError)
	resolve_time_draft_with = |draft, minute_increment, second_increment, precision| match draft {
		Clean => Unchanged
		Dirty(text) =>
			match commit_time_text_with(text, minute_increment, second_increment, precision) {
				Ok(selection) => Commit(selection)
				Err(err) => Reject(err)
			}
	}

	## Resolve an editable time draft: `Unchanged` when nothing was typed.
	resolve_time_draft : [Clean, Dirty(Str)], U8 -> DraftOutcome(TimeSelection, TimeError)
	resolve_time_draft = |draft, increment| resolve_time_draft_with(draft, increment, 1, Minutes)

	## Inline validation message for a rejected time.
	time_error_message : TimeError -> Str
	time_error_message = |err| match err {
		Empty => "Enter a time as HH:MM."
		BadFormat => "Enter a time as HH:MM."
		HourOutOfRange => "Enter an hour from 0 through 23, or 1 through 12 with AM or PM."
		MinuteOutOfRange => "Enter minutes from 00 through 59."
		SecondOutOfRange => "Enter seconds from 00 through 59."
	}

	## The previous, current, and next items of a looping-selector column (including `SecondColumn`).
	column_items_with : CivilTime, TimeColumn, U8, U8, Bool -> ColumnItems
	column_items_with = |time, column, increment, second_increment, use_24_hour| match column {
		HourColumn => {
			previous: hour_label(step_hour(time, -1, use_24_hour), use_24_hour),
			current: hour_label(time, use_24_hour),
			next: hour_label(step_hour(time, 1, use_24_hour), use_24_hour),
		}
		MinuteColumn => {
			loops = normalize_increment(increment) < 60
			{
				previous: if (loops) pad_number(step_minute(time, -1, increment).minute.to_u64(), 2) else "",
				current: pad_number(floor_to_increment(time, increment).minute.to_u64(), 2),
				next: if (loops) pad_number(step_minute(time, 1, increment).minute.to_u64(), 2) else "",
			}
		}
		SecondColumn => {
			loops = normalize_increment(second_increment) < 60
			{
				previous: if (loops) pad_number(step_second(time, -1, second_increment).second.to_u64(), 2) else "",
				current: pad_number(floor_to_second_increment(time, second_increment).second.to_u64(), 2),
				next: if (loops) pad_number(step_second(time, 1, second_increment).second.to_u64(), 2) else "",
			}
		}
		PeriodColumn =>
			if time.hour < 12 {
				{ previous: "", current: "AM", next: "PM" }
			} else {
				{ previous: "AM", current: "PM", next: "" }
			}
	}

	## The previous, current, and next items of a looping-selector column.
	column_items : CivilTime, TimeColumn, U8, Bool -> ColumnItems
	column_items = |time, column, increment, use_24_hour| column_items_with(time, column, increment, 1, use_24_hour)

	## Classify a key press in a time-flyout column.
	column_key_action : Primitive.KeyEvent -> ColumnKeyAction
	column_key_action = |ev|
		if ev.mods.ctrl or ev.mods.meta {
			Ignored
		} else if ev.mods.alt {
			if (ev.key == "ArrowDown" or ev.key == "ArrowUp") Accept else Ignored
		} else {
			match ev.key {
				"ArrowUp" => Step(-1)
				"ArrowDown" => Step(1)
				"PageUp" => Step(-page_items)
				"PageDown" => Step(page_items)
				"Home" => First
				"End" => Last
				"Enter" | " " | "Space" => Accept
				"Escape" => Dismiss
				_ => Ignored
			}
		}

	## Apply a column step / jump to a pending flyout time (including `SecondColumn`).
	apply_column_action_with : CivilTime, TimeColumn, ColumnKeyAction, U8, U8, Bool -> CivilTime
	apply_column_action_with = |time, column, action, increment, second_increment, use_24_hour| match (column, action) {
		(HourColumn, Step(steps)) => step_hour(time, steps, use_24_hour)
		(MinuteColumn, Step(steps)) => step_minute(time, steps, increment)
		(SecondColumn, Step(steps)) => step_second(time, steps, second_increment)
		(PeriodColumn, Step(steps)) => if (steps < 0) set_period(time, Am) else if (steps > 0) set_period(time, Pm) else time
		(HourColumn, First) => if (use_24_hour) { ..time, hour: 0 } else { ..time, hour: if (time.hour < 12) 0 else 12 }
		(HourColumn, Last) => if (use_24_hour) { ..time, hour: 23 } else { ..time, hour: if (time.hour < 12) 11 else 23 }
		(MinuteColumn, First) => { ..time, minute: 0 }
		(MinuteColumn, Last) => { ..time, minute: minute_values(increment).last() ?? 0 }
		(SecondColumn, First) => { ..time, second: 0 }
		(SecondColumn, Last) => { ..time, second: second_values(second_increment).last() ?? 0 }
		(PeriodColumn, First) => set_period(time, Am)
		(PeriodColumn, Last) => set_period(time, Pm)
		_ => time
	}

	## Apply a column step / jump to a pending flyout time.
	apply_column_action : CivilTime, TimeColumn, ColumnKeyAction, U8, Bool -> CivilTime
	apply_column_action = |time, column, action, increment, use_24_hour| apply_column_action_with(time, column, action, increment, 1, use_24_hour)

	# --- Tokens ---

	## Resolve picker colors from the shared [FluentTokens.Tokens] set (`t.picker`).
	picker_tokens : FluentTokens.Tokens -> PickerTokens
	picker_tokens = |t| {
		p = t.picker
		{
			high_contrast: t.high_contrast,
			reduced_motion: t.reduced_motion,
			field: t.field,
			toggle: t.inline_button,
			calendar: p.calendar,
			nav: p.nav,
			weekday_text: p.weekday_text,
			day: p.day,
			flyout: p.flyout,
			item: p.item,
			spinner_arrow: p.spinner_arrow,
			command: p.command,
			label: t.field.label_text,
			label_disabled: t.text_disabled,
			error_text: t.field.error_text,
			focus_outer: t.focus_outer,
			focus_inner: t.focus_inner,
			typography: t.typography,
		}
	}
}

grid_cell_count : U64
grid_cell_count = 42

page_items : I64
page_items = 4

pad_number : U64, U64 -> Str
pad_number = |value, width| {
	digits = value.to_str()
	missing = width - digits.count_utf8_bytes().min(width)
	"${Str.repeat("0", missing)}${digits}"
}

month_length : U16, U8 -> U8
month_length = |year, month| match month {
	1 | 3 | 5 | 7 | 8 | 10 | 12 => 31
	4 | 6 | 9 | 11 => 30
	2 => if (FluentPickers.is_leap_year(year)) 29 else 28
	_ => 0
}

floor_div : I64, I64 -> I64
floor_div = |a, b| {
	q = a // b
	if (a % b != 0 and (a < 0) != (b < 0)) q - 1 else q
}

floor_mod : I64, I64 -> I64
floor_mod = |a, b| a - floor_div(a, b) * b

## Howard Hinnant's `days_from_civil` (proleptic Gregorian, days since 1970-01-01).
days_from_parts : I64, I64, I64 -> I64
days_from_parts = |year, month, day| {
	y = if (month <= 2) year - 1 else year
	era = floor_div(y, 400)
	yoe = y - era * 400
	mp = if (month > 2) month - 3 else month + 9
	doy = (153 * mp + 2) // 5 + day - 1
	doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
	era * 146097 + doe - 719468
}

## Howard Hinnant's `civil_from_days`.
parts_from_days : I64 -> { year : I64, month : I64, day : I64 }
parts_from_days = |days| {
	z = days + 719468
	era = floor_div(z, 146097)
	doe = z - era * 146097
	yoe = (doe - doe // 1460 + doe // 36524 - doe // 146096) // 365
	doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
	mp = (5 * doy + 2) // 153
	day = doy - (153 * mp + 2) // 5 + 1
	month = if (mp < 10) mp + 3 else mp - 9
	year = yoe + era * 400 + (if (month <= 2) 1 else 0)
	{ year, month, day }
}

weekday_from_index : I64 -> FluentPickers.Weekday
weekday_from_index = |index| match index {
	0 => Sunday
	1 => Monday
	2 => Tuesday
	3 => Wednesday
	4 => Thursday
	5 => Friday
	_ => Saturday
}

step_month_raw : FluentPickers.MonthView, I64 -> { year : U16, month : U8 }
step_month_raw = |view, months| {
	total = view.year.to_i64() * 12 + view.month.to_i64() - 1 + months
	{ year: floor_div(total, 12).to_u16_wrap(), month: (floor_mod(total, 12) + 1).to_u8_wrap() }
}

date_key : FluentPickers.CivilDate -> U32
date_key = |date| date.year.to_u32() * 10000 + date.month.to_u32() * 100 + date.day.to_u32()

fallback_anchor : FluentPickers.DateSelection, FluentPickers.DateSelection -> FluentPickers.CivilDate
fallback_anchor = |value, today| match (value, today) {
	(Date(date), _) => date
	(NoDate, Date(date)) => date
	(NoDate, NoDate) => FluentPickers.CivilDate.{ year: 2000, month: 1, day: 1 }
}

is_digits : Str, U64, U64 -> Bool
is_digits = |text, min_len, max_len| {
	bytes = text.to_utf8()
	len = bytes.len()
	len >= min_len and len <= max_len and bytes.all(|byte| byte >= '0' and byte <= '9')
}

split_period : Str -> { body : Str, period : [NoPeriod, Period(FluentPickers.Period)] }
split_period = |text| {
	bytes = text.to_utf8()
	len = bytes.len()
	if len < 2 {
		return { body: text, period: NoPeriod }
	}
	suffix = bytes.sublist({ start: len - 2, len: 2 }).map(ascii_upper)
	period = if suffix == ['A', 'M'] {
		Period(Am)
	} else if suffix == ['P', 'M'] {
		Period(Pm)
	} else {
		return { body: text, period: NoPeriod }
	}
	body = Str.from_utf8(bytes.sublist({ start: 0, len: len - 2 })) ?? text
	{ body: body.trim(), period }
}

ascii_upper : U8 -> U8
ascii_upper = |byte| if (byte >= 'a' and byte <= 'z') byte - 32 else byte

hour_from_twelve : U8, FluentPickers.Period -> U8
hour_from_twelve = |hour, period| match period {
	Am => if (hour == 12) 0 else hour
	Pm => if (hour == 12) 12 else hour + 12
}

period_word : FluentPickers.Period -> Str
period_word = |period| match period {
	Am => "AM"
	Pm => "PM"
}

hour_label : FluentPickers.CivilTime, Bool -> Str
hour_label = |time, use_24_hour|
	if use_24_hour {
		pad_number(time.hour.to_u64(), 2)
	} else {
		FluentPickers.to_12_hour(time).hour.to_str()
	}

# --- Shared view helpers ---

## The single outer layout element of every picker variant; it carries the
## caller's `extra_attrs` and lets a picker be a table-view row template.
picker_shell : List(Attr(ctx)), Elem(ctx) -> Elem(ctx)
picker_shell = |extra_attrs, picker| Primitive.static_box(
	{
		layout: Primitive.Layout.{ dir: Column, w: Pct(100.0) },
		extra_attrs,
	},
	[picker],
)

bool_word : Bool -> Str
bool_word = |value| if (value) "true" else "false"

empty_box : {} -> Elem(ctx)
empty_box = |{}| Primitive.static_box({ layout: Primitive.Layout.{ w: Px(0.0), h: Px(0.0) } }, [])

facts_attrs : [NoHandler, Handle(Handler(ctx))] -> List(Attr(Signals.In(ctx, local)))
facts_attrs = |binding| match binding {
	NoHandler => []
	Handle(handler) => [Signals.on("roc-system-facts", handler.lift())]
}

glyph_paint : F32, FluentTokens.Rgba -> Primitive.TextPaint
glyph_paint = |size, color| Primitive.TextPaint.{
	font_family: "Segoe Fluent Icons",
	font_size: size,
	font_weight: 400,
	color,
	align: Center,
	wrap: NoWrap,
}

text_paint : FluentTokens.TextStyle, FluentTokens.Rgba, Primitive.TextAlign, Primitive.TextWrap -> Primitive.TextPaint
text_paint = |preset, color, align, wrap| Primitive.TextPaint.{
	font_family: preset.font_family,
	font_size: preset.font_size,
	font_weight: preset.font_weight,
	color,
	align,
	wrap,
}

variant_state : FluentTokens.ButtonVariantTokens, FluentControls.ControlVisualState -> FluentTokens.ButtonStateTokens
variant_state = |variant, state| match state {
	Rest => variant.rest
	Hover => variant.hover
	Pressed => variant.pressed
	Disabled => variant.disabled
}

field_state : FluentPickers.PickerTokens, { enabled : Bool, hovered : Bool, focused : Bool, invalid : Bool } -> FluentTokens.FieldStateTokens
field_state = |picker, flags|
	if !flags.enabled {
		picker.field.disabled
	} else if flags.invalid {
		picker.field.error
	} else if flags.focused {
		picker.field.focused
	} else if flags.hovered {
		picker.field.hover
	} else {
		picker.field.rest
	}

brush_transitions : Bool -> List(Primitive.Transition)
brush_transitions = |reduced_motion|
	if reduced_motion {
		[]
	} else {
		[{ prop: "fill", duration_ms: FluentTokens.control_faster_ms, ease: EaseOut }]
	}

fill_of : FluentTokens.Rgba -> [NoFill, Color(FluentTokens.Rgba)]
fill_of = |color| if (color.a > 0) Color(color) else NoFill

prefixed_ref : Str, Str -> Str
prefixed_ref = |reference, part| if (reference.is_empty()) "" else "${reference}-${part}"

## Move keyboard focus into an opened flyout and back to the field when it closes.
## Needs a non-empty `reference` (references must be unique among live elements).
focus_site : Signal(ctx, Bool), Str, Str -> Elem(ctx)
focus_site = |open, reference, part|
	if reference.is_empty() {
		empty_box({})
	} else {
		Signals.watch_changes(
			open,
			|is_open| if (is_open) [Effect.command(Focus(prefixed_ref(reference, part)))] else [Effect.command(Focus(reference))],
			Signals.ignore({}),
		)
	}

## A subtle glyph-only push button with hover / pressed / disabled states.
glyph_button_view : {
	glyph : Str,
	glyph_size : F32,
	name : Str,
	enabled : Signal(ctx, Bool),
	focusable : Bool,
	expanded : Signal(ctx, [Unset, Expanded(Bool)]),
	on_press : HandlerOf(ctx, Signals.Click),
	on_a11y_action : [NoHandler, Handle(HandlerOf(ctx, Try(Primitive.A11yActionEvent, Primitive.A11yActionDecodeError)))],
	variant : Signal(ctx, FluentTokens.ButtonVariantTokens),
	reduced_motion : Signal(ctx, Bool),
	layout : Primitive.Layout,
	radius : F32,
} -> Elem(ctx)
glyph_button_view = |cfg| Signals.state(
	{ hovered: Bool.False, pressed: Bool.False },
	|local| {
		enabled = cfg.enabled.lift()
		on_a11y_l = match cfg.on_a11y_action {
			NoHandler => NoHandler
			Handle(handler) => Handle(handler.lift())
		}
		on_hover = local.set_value(|s, hovered| { ..s, hovered, pressed: if (hovered) s.pressed else Bool.False })
		on_down = local.set_value(
			|s, ev| match ev {
				Ok(ptr) if ptr.button == 0 => { ..s, pressed: Bool.True }
				_ => s
			},
		)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })
		look = { local: local.signal(), enabled, variant: cfg.variant.lift() }.Signals.Signal.map(
			|{ local: s, enabled: en, variant }| variant_state(variant, FluentControls.control_visual_state(en, s.hovered, s.pressed)),
		)
		paint = { look, enabled, reduced: cfg.reduced_motion.lift() }.Signals.Signal.map(
			|{ look: st, enabled: en, reduced }| {
				outlined = st.border.a > 0 and st.border != st.fill
				Primitive.Paint.{
					fill: fill_of(st.fill),
					border_color: if (outlined) Color(st.border) else NoBorder,
					border_width: Uniform(if (outlined) 1.0 else 0.0),
					radius: cfg.radius,
					cursor: if (en) Pointer else Default,
					transitions: brush_transitions(reduced),
				}
			},
		)
		a11y = { enabled, expanded: cfg.expanded.lift() }.Signals.Signal.map(
			|{ enabled: en, expanded }| Primitive.A11y.{
				role: Role(Button),
				name: cfg.name,
				disabled: !en,
				expanded,
				actions: if (!en) [] else if (cfg.focusable) [Click, Focus] else [Click],
			},
		)
		Primitive.box(
			{
				layout: Signals.const(cfg.layout),
				paint,
				a11y,
				input: {
					focusable: if (cfg.focusable) enabled else Signals.const(Bool.False),
					capture_pointer: CaptureOnPress,
					on_click: OnClick(cfg.on_press.lift()),
					on_hover_change: Handle(on_hover),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
					on_a11y_action: on_a11y_l,
				},
			},
			[Primitive.text(Signals.const(cfg.glyph), { style: look.map(|st| glyph_paint(cfg.glyph_size, st.text)) })],
		)
	},
)

## The optional header label above a picker field (8 DIP gap).
label_view : Signal(ctx, Str), Signal(ctx, Bool), Signal(ctx, FluentPickers.PickerTokens) -> Elem(ctx)
label_view = |label, enabled, picker| Signals.when(
	label.map(|text| !text.is_empty()),
	|| Primitive.text(
		label,
		{
			layout: Signals.const(Primitive.Layout.{ layout_margin: Primitive.Edges.{ bottom: 8.0 } }),
			style: { enabled, picker }.Signals.Signal.map(
				|{ enabled: en, picker: p }| text_paint(p.typography.body, if (en) p.label else p.label_disabled, Start, Wrap),
			),
			a11y: label.map(|text| Primitive.A11y.{ id: FluentControls.text_field_a11y_id(text, "label") }),
		},
	),
	|| empty_box({}),
)

## Inline validation feedback below a picker field.
error_view : Signal(ctx, Bool), Signal(ctx, Str), Signal(ctx, Str), Signal(ctx, FluentLayout.AnnouncementEvent), Signal(ctx, FluentPickers.PickerTokens) -> Elem(ctx)
error_view = |invalid, message, label, announce, picker| Signals.when(
	invalid,
	|| Primitive.text(
		message,
		{
			layout: Signals.const(Primitive.Layout.{ layout_margin: Primitive.Edges.{ top: 4.0 } }),
			style: picker.map(|p| text_paint(p.typography.caption, p.error_text, Start, Wrap)),
			a11y: label.map(
				|text| Primitive.A11y.{
					id: FluentControls.text_field_a11y_id(text, "feedback"),
					role: Role(Status),
					live: Assertive,
				},
			),
			extra_attrs: [FluentLayout.announce_attr(announce)],
		},
	),
	|| empty_box({}),
)

## The 32 DIP editable field: `prim-text-edit` plus the trailing toggle glyph button.
picker_field_view : {
	display : Signal(ctx, Str),
	placeholder : Str,
	label : Signal(ctx, Str),
	enabled : Signal(ctx, Bool),
	invalid : Signal(ctx, Bool),
	hovered : Signal(ctx, Bool),
	focused : Signal(ctx, Bool),
	open : Signal(ctx, Bool),
	picker : Signal(ctx, FluentPickers.PickerTokens),
	on_input : Handler(ctx),
	on_key : HandlerOf(ctx, Try(Primitive.KeyEvent, Primitive.KeyDecodeError)),
	on_focus : HandlerOf(ctx, Bool),
	on_hover : HandlerOf(ctx, Bool),
	on_toggle : HandlerOf(ctx, Signals.Click),
	on_toggle_a11y : HandlerOf(ctx, Try(Primitive.A11yActionEvent, Primitive.A11yActionDecodeError)),
	glyph : Str,
	toggle_name : Str,
	reference : Str,
} -> Elem(ctx)
picker_field_view = |cfg| {
	flags = { enabled: cfg.enabled, invalid: cfg.invalid, hovered: cfg.hovered, focused: cfg.focused }.Signals.Signal
	visual = { flags, picker: cfg.picker }.Signals.Signal
	state = visual.map(|{ flags: f, picker: p }| field_state(p, f))
	box_paint = { visual, state }.Signals.Signal.map(
		|{ visual: { flags: f, picker: p }, state: st }| Primitive.Paint.{
			fill: Color(st.fill),
			border_color: Color(st.border),
			border_width: Uniform(if (p.high_contrast and (f.focused or f.invalid)) 2.0 else 1.0),
			radius: 4.0,
			clip: Bool.True,
		},
	)
	bar_layout = visual.map(
		|{ flags: f, picker: p }| Primitive.Layout.{
			pos: Absolute,
			inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) },
			h: Px(if (p.high_contrast) 0.0 else if (f.focused or f.invalid) 2.0 else 1.0),
		},
	)
	bar_paint = state.map(|st| Primitive.Paint.{ fill: Color(st.bottom_border) })
	edit_style = { state, picker: cfg.picker }.Signals.Signal.map(
		|{ state: st, picker: p }| Primitive.TextEditStyle.{
			font_family: p.typography.body.font_family,
			font_size: p.typography.body.font_size,
			color: st.text,
			placeholder_color: st.placeholder,
			selection_color: st.selection,
			caret_color: st.caret,
		},
	)
	edit_a11y = { label: cfg.label, invalid: cfg.invalid, enabled: cfg.enabled }.Signals.Signal.map(
		|{ label: name, invalid, enabled }| Primitive.A11y.{
			role: Role(TextInput),
			name,
			disabled: !enabled,
			invalid,
			labelled_by: if (name.is_empty()) "" else FluentControls.text_field_a11y_id(name, "label"),
			described_by: if (invalid) FluentControls.text_field_a11y_id(name, "feedback") else "",
		},
	)
	toggle = glyph_button_view({
		glyph: cfg.glyph,
		glyph_size: 12.0,
		name: cfg.toggle_name,
		enabled: cfg.enabled,
		focusable: Bool.True,
		expanded: cfg.open.map(|open| Expanded(open)),
		on_press: cfg.on_toggle,
		on_a11y_action: Handle(cfg.on_toggle_a11y),
		variant: cfg.picker.map(|p| p.toggle),
		reduced_motion: cfg.picker.map(|p| p.reduced_motion),
		layout: Primitive.Layout.{ dir: Stack, align: Center, justify: Center, w: Px(32.0), h: Pct(100.0), shrink: 0.0 },
		radius: 4.0,
	})
	Primitive.box(
		{
			layout: Signals.const(Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), h: Px(32.0), min_h: Px(32.0) }),
			paint: box_paint,
			input: { on_hover_change: Handle(cfg.on_hover) },
		},
		[
			Primitive.box(
				{ layout: Signals.const(Primitive.Layout.{ dir: Row, align: Center, w: Pct(100.0), h: Pct(100.0) }) },
				[
					Primitive.text_edit({
						value: cfg.display,
						placeholder: cfg.placeholder,
						enabled: cfg.enabled,
						layout: Signals.const(
							Primitive.Layout.{
								pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 10.0 },
								grow: 1.0,
								shrink: 1.0,
								min_h: Px(30.0),
							},
						),
						style: edit_style,
						a11y: edit_a11y,
						on_input: cfg.on_input,
						on_focus_change: Handle(cfg.on_focus),
						on_key_down: Handle(cfg.on_key),
						reference: cfg.reference,
					}),
					toggle,
				],
			),
			Primitive.box({ layout: bar_layout, paint: bar_paint }, []),
		],
	)
}

# --- Date picker view ---

DateLocal : {
	draft : [Clean, Dirty(Str)],
	draft_base : FluentPickers.DateSelection,
	error : [Valid, Invalid(FluentPickers.DateError)],
	error_seq : U64,
	hovered : Bool,
	focused : Bool,
	open : Bool,
	zoom : FluentPickers.CalendarZoom,
	view : FluentPickers.MonthView,
	cursor : FluentPickers.CivilDate,
	grid_focused : Bool,
}

DateReading : {
	state : DateLocal,
	value : FluentPickers.DateSelection,
	today : FluentPickers.DateSelection,
	bounds : FluentPickers.DateBounds,
	enabled : Bool,
}

initial_date_local : DateLocal
initial_date_local = {
	draft: Clean,
	draft_base: NoDate,
	error: Valid,
	error_seq: 0,
	hovered: Bool.False,
	focused: Bool.False,
	open: Bool.False,
	zoom: DayGrid,
	view: { year: 2000, month: 1 },
	cursor: FluentPickers.CivilDate.{ year: 2000, month: 1, day: 1 },
	grid_focused: Bool.False,
}

active_date_draft : DateLocal, FluentPickers.DateSelection -> [Clean, Dirty(Str)]
active_date_draft = |s, current| match s.draft {
	Clean => Clean
	Dirty(text) => if (s.draft_base == current) Dirty(text) else Clean
}

active_date_error : DateLocal, FluentPickers.DateSelection -> [Valid, Invalid(FluentPickers.DateError)]
active_date_error = |s, current| match active_date_draft(s, current) {
	Clean => Valid
	Dirty(_) => s.error
}

## The selection `on_change` receives for a field key: the committed draft on a
## valid Enter, otherwise the unchanged current value.
date_key_selection : DateReading, Try(Primitive.KeyEvent, Primitive.KeyDecodeError) -> FluentPickers.DateSelection
date_key_selection = |reading, event| match event {
	Ok(key) if FluentPickers.field_key_action(key) == Commit => committed_date(reading)
	_ => reading.value
}

date_key_state : DateLocal, DateReading, Try(Primitive.KeyEvent, Primitive.KeyDecodeError) -> DateLocal
date_key_state = |s, reading, event| match event {
	Err(_) => s
	Ok(key) =>
		match FluentPickers.field_key_action(key) {
			Commit => commit_date_state(s, reading, Bool.True)
			Revert => { ..s, draft: Clean, error: Valid, open: Bool.False }
			OpenPicker => if (reading.enabled) open_calendar(s, reading) else s
			Ignored => s
		}
}

## Leaving the field commits a valid draft, like Enter.
date_focus_selection : DateReading, Bool -> FluentPickers.DateSelection
date_focus_selection = |reading, focused| if (focused) reading.value else committed_date(reading)

date_focus_state : DateLocal, DateReading, Bool -> DateLocal
date_focus_state = |s, reading, focused|
	if focused {
		{ ..s, focused }
	} else {
		committed = commit_date_state(s, reading, Bool.False)
		{ ..committed, focused }
	}

committed_date : DateReading -> FluentPickers.DateSelection
committed_date = |reading| match FluentPickers.resolve_date_draft(active_date_draft(reading.state, reading.value), reading.bounds) {
	Commit(selection) => selection
	Unchanged | Reject(_) => reading.value
}

commit_date_state : DateLocal, DateReading, Bool -> DateLocal
commit_date_state = |s, reading, force_reannounce| match FluentPickers.resolve_date_draft(active_date_draft(s, reading.value), reading.bounds) {
	Unchanged => { ..s, draft: Clean, error: Valid }
	Commit(_) => { ..s, draft: Clean, error: Valid }
	Reject(err) => {
		next_seq = if (force_reannounce or active_date_error(s, reading.value) != Invalid(err)) s.error_seq + 1 else s.error_seq
		{ ..s, error: Invalid(err), error_seq: next_seq }
	}
}

date_error_announce : DateLocal, FluentPickers.DateSelection, Str, Str -> FluentLayout.AnnouncementEvent
date_error_announce = |s, current, label, msg|
	if active_date_error(s, current) == Valid or s.error_seq == 0 {
		FluentLayout.AnnouncementEvent.{ seq: s.error_seq, text: "" }
	} else {
		FluentLayout.AnnouncementEvent.{
			seq: s.error_seq,
			text: msg,
			politeness: Assertive,
			kind: ActionAborted,
			activity: FluentControls.validation_activity_id(label),
		}
	}

open_calendar : DateLocal, DateReading -> DateLocal
open_calendar = |s, reading| {
	cursor = FluentPickers.calendar_anchor(active_date_draft(s, reading.value), reading.value, reading.today, reading.bounds)
	{ ..s, open: Bool.True, zoom: DayGrid, cursor, view: FluentPickers.month_of(cursor) }
}

toggle_calendar_state : DateLocal, DateReading -> DateLocal
toggle_calendar_state = |s, reading|
	if s.open {
		{ ..s, open: Bool.False }
	} else if reading.enabled {
		open_calendar(s, reading)
	} else {
		s
	}

## Apply a UIA `a11y-action` (`Expand`, `Collapse`, `Click`) to the date picker popup trigger.
date_toggle_a11y_state : DateLocal, DateReading, Try(Primitive.A11yActionEvent, Primitive.A11yActionDecodeError) -> DateLocal
date_toggle_a11y_state = |s, reading, ev|
	if !reading.enabled {
		s
	} else {
		match ev {
			Ok(Expand) => if (s.open) s else open_calendar(s, reading)
			Ok(Collapse) => if (s.open) { ..s, open: Bool.False } else s
			Ok(Click) => toggle_calendar_state(s, reading)
			_ => s
		}
	}

grid_key_selection : DateReading, Try(Primitive.KeyEvent, Primitive.KeyDecodeError) -> FluentPickers.DateSelection
grid_key_selection = |reading, event| match event {
	Ok(key) =>
		match FluentPickers.calendar_key_action(reading.state.cursor, key, reading.bounds) {
			Choose(date) => Date(date)
			_ => reading.value
		}
	Err(_) => reading.value
}

grid_key_state : DateLocal, FluentPickers.DateBounds, Try(Primitive.KeyEvent, Primitive.KeyDecodeError) -> DateLocal
grid_key_state = |s, bounds, event| match event {
	Ok(key) =>
		match FluentPickers.calendar_key_action(s.cursor, key, bounds) {
			MoveTo(date) => { ..s, cursor: date, view: FluentPickers.month_of(date) }
			Choose(_) => { ..s, open: Bool.False, draft: Clean, error: Valid }
			Dismiss => { ..s, open: Bool.False }
			Ignored => s
		}
	Err(_) => s
}

pick_selection : DateReading, U64 -> FluentPickers.DateSelection
pick_selection = |reading, index| match FluentPickers.grid_cell_date(reading.state.view, index, reading.bounds) {
	Ok(date) => Date(date)
	Err(_) => reading.value
}

pick_state : DateLocal, FluentPickers.DateBounds, U64 -> DateLocal
pick_state = |s, bounds, index| match FluentPickers.grid_cell_date(s.view, index, bounds) {
	Ok(date) => { ..s, open: Bool.False, draft: Clean, error: Valid, cursor: date }
	Err(_) => s
}

## Previous / Next scroll the calendar one month, never past the bounds' months.
nav_state : DateLocal, FluentPickers.DateBounds, I64 -> DateLocal
nav_state = |s, bounds, months| match FluentPickers.step_month(s.view, months) {
	Err(_) => s
	Ok(view) =>
		if FluentPickers.compare_months(view, FluentPickers.month_of(bounds.min)) == Lt or FluentPickers.compare_months(view, FluentPickers.month_of(bounds.max)) == Gt {
			s
		} else {
			moved = FluentPickers.add_months(s.cursor, months) ?? s.cursor
			{ ..s, view, cursor: FluentPickers.clamp_date(moved, bounds) }
		}
}

date_picker_view : Signal(ctx, FluentPickers.DateSelection), FluentPickers.DatePickerProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
date_picker_view = |value, props, tokens| Signals.state(
	initial_date_local,
	|local| {
		value_l = value.lift()
		label_l = props.label.lift()
		enabled_l = props.enabled.lift()
		today_l = props.today.lift()
		on_change_l = props.on_change.lift()
		state = local.signal()
		bounds = { min: props.min.lift(), max: props.max.lift() }.Signals.Signal.map(|{ min, max }| FluentPickers.date_bounds(min, max))
		picker = tokens.lift().map(FluentPickers.picker_tokens)
		reading = { state, value: value_l, today: today_l, bounds, enabled: enabled_l }.Signals.Signal

		invalid = { state, value: value_l }.Signals.Signal.map(|{ state: s, value: current }| active_date_error(s, current) != Valid)
		open = { state, enabled: enabled_l }.Signals.Signal.map(|{ state: s, enabled }| s.open and enabled)
		display = { state, value: value_l }.Signals.Signal.map(
			|{ state: s, value: current }| match active_date_draft(s, current) {
				Dirty(text) => text
				Clean => FluentPickers.format_date_selection(current)
			},
		)
		message = { state, value: value_l, bounds }.Signals.Signal.map(
			|{ state: s, value: current, bounds: b }| match active_date_error(s, current) {
				Valid => ""
				Invalid(err) => FluentPickers.date_error_message(err, b)
			},
		)
		error_announce = { state, value: value_l, label: label_l, message }.Signals.Signal.map(
			|{ state: s, value: current, label, message: msg }| date_error_announce(s, current, label, msg),
		)

		on_input = local.set_value_by(value_l, |s, current, text| { ..s, draft: Dirty(text), draft_base: current, error: Valid })
		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_key = on_change_l.from_payload_by(reading, date_key_selection).also(local.set_value_by(reading, date_key_state))
		on_focus = on_change_l.from_payload_by(reading, date_focus_selection).also(local.set_value_by(reading, date_focus_state))
		on_toggle = local.set_value_by(reading, |s, r, _| toggle_calendar_state(s, r))
		on_toggle_a11y = local.set_value_by(reading, date_toggle_a11y_state)
		on_grid_key = on_change_l.from_payload_by(reading, grid_key_selection).also(local.set_value_by(bounds, grid_key_state))
		on_grid_focus = local.set_value(|s, grid_focused| { ..s, grid_focused })
		on_prev = local.set_value_by(bounds, |s, b, _| nav_state(s, b, -1))
		on_next = local.set_value_by(bounds, |s, b, _| nav_state(s, b, 1))
		on_pick = |index|
			on_change_l
				.from_payload_by(reading, |r, _| pick_selection(r, index))
				.also(local.set_value_by(bounds, |s, b, _| pick_state(s, b, index)))

		root_a11y = { label: label_l, enabled: enabled_l, invalid }.Signals.Signal.map(
			|{ label: name, enabled, invalid: bad }| Primitive.A11y.{
				role: Role(Group),
				name,
				disabled: !enabled,
				invalid: bad,
			},
		)
		spec_attrs = [
			Signals.attr("spec-kind", "date-picker"),
			Signals.attr_s("spec-value", value_l.map(FluentPickers.format_date_selection)),
			Signals.attr_s("spec-invalid", invalid.map(bool_word)),
		]
		Primitive.box(
			{
				layout: Signals.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
				a11y: root_a11y,
				extra_attrs: spec_attrs.concat(facts_attrs(props.on_system_facts)),
			},
			[
				label_view(label_l, enabled_l, picker),
				picker_field_view({
					display,
					placeholder: props.placeholder,
					label: label_l,
					enabled: enabled_l,
					invalid,
					hovered: state.map(|s| s.hovered),
					focused: state.map(|s| s.focused),
					open,
					picker,
					on_input,
					on_key,
					on_focus,
					on_hover,
					on_toggle,
					on_toggle_a11y,
					glyph: "\u(E787)",
					toggle_name: "Choose date",
					reference: props.reference,
				}),
				error_view(invalid, message, label_l, error_announce, picker),
				Signals.when(
					open,
					|| calendar_view({
						state,
						value: value_l,
						today: today_l,
						bounds,
						picker,
						on_prev,
						on_next,
						on_grid_key,
						on_grid_focus,
						on_pick,
						reference: props.reference,
					}),
					|| empty_box({}),
				),
				focus_site(open, props.reference, "calendar"),
			],
		)
	},
)

## The month calendar flyout: header with
## Previous / Next, weekday row, and a single-tab-stop 6×7 day grid.
calendar_view : {
	state : Signal(ctx, DateLocal),
	value : Signal(ctx, FluentPickers.DateSelection),
	today : Signal(ctx, FluentPickers.DateSelection),
	bounds : Signal(ctx, FluentPickers.DateBounds),
	picker : Signal(ctx, FluentPickers.PickerTokens),
	on_prev : HandlerOf(ctx, Signals.Click),
	on_next : HandlerOf(ctx, Signals.Click),
	on_grid_key : HandlerOf(ctx, Try(Primitive.KeyEvent, Primitive.KeyDecodeError)),
	on_grid_focus : HandlerOf(ctx, Bool),
	on_pick : U64 -> HandlerOf(ctx, Signals.Click),
	reference : Str,
} -> Elem(ctx)
calendar_view = |cfg| {
	view = cfg.state.map(|s| s.view)
	title = view.map(|v| "${FluentPickers.month_name(v.month)} ${v.year.to_str()}")
	nav = { view, bounds: cfg.bounds }.Signals.Signal.map(
		|{ view: v, bounds: b }| {
			previous: FluentPickers.compare_months(v, FluentPickers.month_of(b.min)) == Gt,
			next: FluentPickers.compare_months(v, FluentPickers.month_of(b.max)) == Lt,
		},
	)
	reduced = cfg.picker.map(|p| p.reduced_motion)
	nav_variant = cfg.picker.map(|p| p.nav)
	nav_layout = |margin| Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		pad: Primitive.Edges.{ top: 11.5, right: 12.0, bottom: 11.5, left: 12.0 },
		layout_margin: margin,
		shrink: 0.0,
	}
	header = Primitive.box(
		{ layout: Signals.const(Primitive.Layout.{ dir: Row, align: Center }) },
		[
			Primitive.text(
				title,
				{
					layout: Signals.const(
						Primitive.Layout.{
							grow: 1.0,
							layout_margin: Primitive.Edges.{ top: 6.0, right: 3.0, bottom: 7.0, left: 7.0 },
							pad: Primitive.Edges.{ top: 7.0, right: 8.0, bottom: 8.0, left: 8.0 },
						},
					),
					style: cfg.picker.map(|p| text_paint(p.typography.body_strong, p.calendar.text, Start, NoWrap)),
					a11y: title.map(|name| Primitive.A11y.{ role: Role(Heading), name, live: Polite }),
				},
			),
			glyph_button_view({
				glyph: "\u(EDDB)",
				glyph_size: 8.0,
				name: "Previous month",
				enabled: nav.map(|n| n.previous),
				focusable: Bool.True,
				expanded: Signals.const(Unset),
				on_press: cfg.on_prev,
				on_a11y_action: NoHandler,
				variant: nav_variant,
				reduced_motion: reduced,
				layout: nav_layout(Primitive.Edges.{ top: 6.0, right: 3.0, bottom: 7.0, left: 3.0 }),
				radius: 4.0,
			}),
			glyph_button_view({
				glyph: "\u(EDDC)",
				glyph_size: 8.0,
				name: "Next month",
				enabled: nav.map(|n| n.next),
				focusable: Bool.True,
				expanded: Signals.const(Unset),
				on_press: cfg.on_next,
				on_a11y_action: NoHandler,
				variant: nav_variant,
				reduced_motion: reduced,
				layout: nav_layout(Primitive.Edges.{ top: 6.0, right: 7.0, bottom: 7.0, left: 3.0 }),
				radius: 4.0,
			}),
		],
	)
	divider = Primitive.box(
		{
			layout: Signals.const(Primitive.Layout.{ h: Px(1.0) }),
			paint: cfg.picker.map(|p| Primitive.Paint.{ fill: Color(p.calendar.divider) }),
		},
		[],
	)
	weekday_style = cfg.picker.map(
		|p| {
			caption = p.typography.caption
			text_paint({ ..caption, font_weight: 600 }, p.weekday_text, Center, NoWrap)
		},
	)
	weekdays = Primitive.box(
		{
			layout: Signals.const(Primitive.Layout.{ dir: Row, layout_margin: Primitive.Edges.{ top: 2.0, right: 2.0, left: 2.0 } }),
			a11y: Signals.const(Primitive.A11y.{ role: Role(Group), name: "Days of the week" }),
		},
		[Sunday, Monday, Tuesday, Wednesday, Thursday, Friday, Saturday].map(
			|weekday| Primitive.text(
				Signals.const(FluentPickers.weekday_short(weekday)),
				{
					layout: Signals.const(
						Primitive.Layout.{
							w: Px(40.0),
							h: Px(40.0),
							layout_margin: Primitive.edges_all(1.0),
							pad: Primitive.Edges.{ top: 12.0, bottom: 12.0 },
							shrink: 0.0,
						},
					),
					style: weekday_style,
					a11y: Signals.const(Primitive.A11y.{ name: FluentPickers.weekday_name(weekday) }),
				},
			),
		),
	)
	grid_focused = cfg.state.map(|s| s.grid_focused)
	pick = cfg.on_pick
	cell_reading = { state: cfg.state, value: cfg.value, today: cfg.today, bounds: cfg.bounds }.Signals.Signal
	cell = |index| day_cell_view(
		cell_reading.map(
			|r| FluentPickers.day_cell_model({
				view: r.state.view,
				index,
				value: r.value,
				today: r.today,
				cursor: r.state.cursor,
				bounds: r.bounds,
			}),
		),
		pick(index),
		grid_focused,
		cfg.picker,
	)
	week = |row| Primitive.box(
		{ layout: Signals.const(Primitive.Layout.{ dir: Row }) },
		[0, 1, 2, 3, 4, 5, 6].map(|column| cell(row * 7 + column)),
	)
	grid_a11y = { title, cursor: cfg.state.map(|s| s.cursor) }.Signals.Signal.map(
		|{ title: name, cursor }| Primitive.A11y.{
			role: Role(ListBox),
			name,
			description: FluentPickers.date_long_name(cursor),
			actions: [Focus],
		},
	)
	grid = Primitive.box(
		{
			layout: Signals.const(Primitive.Layout.{ dir: Column, layout_margin: Primitive.edges_all(2.0) }),
			a11y: grid_a11y,
			input: {
				focusable: Signals.const(Bool.True),
				on_key_down: Handle(cfg.on_grid_key),
				on_focus_change: Handle(cfg.on_grid_focus),
			},
			reference: prefixed_ref(cfg.reference, "calendar"),
		},
		[0, 1, 2, 3, 4, 5].map(week),
	)
	Primitive.box(
		{
			layout: Signals.const(
				Primitive.Layout.{
					dir: Column,
					w: Px(300.0),
					layout_margin: Primitive.Edges.{ top: 4.0 },
				},
			),
			paint: cfg.picker.map(
				|p| Primitive.Paint.{
					fill: Color(p.calendar.fill),
					border_color: Color(p.calendar.border),
					border_width: Uniform(1.0),
					radius: 4.0,
					clip: Bool.True,
				},
			),
			a11y: Signals.const(Primitive.A11y.{ role: Role(Group), name: "Calendar" }),
		},
		[header, divider, weekdays, grid],
	)
}

## Resolved paint for a calendar day cell.
DayLook : {
	fill : FluentTokens.Rgba,
	ring : [NoRing, Ring(FluentTokens.Rgba)],
	inner_ring : [NoRing, Ring(FluentTokens.Rgba)],
	text : FluentTokens.Rgba,
}

## Day-cell state precedence: disabled > today > selected > rest,
## each with its hover / pressed variants.
day_look : FluentPickers.PickerTokens, FluentPickers.DayCellModel, { hovered : Bool, pressed : Bool } -> DayLook
day_look = |picker, model, pointer| {
	day = picker.day
	clear = FluentTokens.with_alpha(day.hover_fill, 0)
	if !model.selectable {
		{ fill: clear, ring: NoRing, inner_ring: NoRing, text: day.disabled_text }
	} else if model.today {
		fill = if (pointer.pressed) day.today_pressed_fill else if (pointer.hovered) day.today_hover_fill else day.today_fill
		if model.selected {
			{ fill, ring: Ring(day.selected_ring), inner_ring: Ring(day.today_text), text: day.today_text }
		} else {
			{ fill, ring: NoRing, inner_ring: NoRing, text: day.today_text }
		}
	} else if model.selected {
		if pointer.pressed {
			{ fill: day.pressed_fill, ring: Ring(day.pressed_fill), inner_ring: NoRing, text: day.selected_text }
		} else if pointer.hovered {
			{ fill: day.hover_fill, ring: Ring(day.selected_hover_ring), inner_ring: NoRing, text: day.selected_text }
		} else {
			{ fill: clear, ring: Ring(day.selected_ring), inner_ring: NoRing, text: day.selected_text }
		}
	} else {
		in_month = model.overflow == InMonth
		resting = if (in_month) day.text else day.out_of_scope_text
		if pointer.pressed {
			{ fill: day.pressed_fill, ring: Ring(day.pressed_fill), inner_ring: NoRing, text: if (in_month) day.pressed_text else day.out_of_scope_pressed_text }
		} else if pointer.hovered {
			{ fill: day.hover_fill, ring: Ring(day.hover_ring), inner_ring: NoRing, text: day.text }
		} else {
			{ fill: clear, ring: NoRing, inner_ring: NoRing, text: resting }
		}
	}
}

## One 40×40 calendar day (42 DIP pitch) with a circular fill / ring and the
## keyboard focus visual 3 DIP outside the cell.
day_cell_view : Signal(ctx, FluentPickers.DayCellModel), HandlerOf(ctx, Signals.Click), Signal(ctx, Bool), Signal(ctx, FluentPickers.PickerTokens) -> Elem(ctx)
day_cell_view = |model, on_pick, grid_focused, picker| Signals.state(
	{ hovered: Bool.False, pressed: Bool.False },
	|local| {
		model_l = model.lift()
		picker_l = picker.lift()
		on_hover = local.set_value(|s, hovered| { ..s, hovered, pressed: if (hovered) s.pressed else Bool.False })
		on_down = local.set_value(
			|s, ev| match ev {
				Ok(ptr) if ptr.button == 0 => { ..s, pressed: Bool.True }
				_ => s
			},
		)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })
		look = { local: local.signal(), model: model_l, picker: picker_l }.Signals.Signal.map(
			|{ local: s, model: m, picker: p }| day_look(p, m, { hovered: s.hovered and m.selectable, pressed: s.pressed and m.selectable }),
		)
		paint = { look, model: model_l, picker: picker_l }.Signals.Signal.map(
			|{ look: l, model: m, picker: p }| Primitive.Paint.{
				fill: fill_of(l.fill),
				border_color: match l.ring {
					NoRing => NoBorder
					Ring(color) => Color(color)
				},
				border_width: Uniform(
					match l.ring {
						NoRing => 0.0
						Ring(_) => 1.0
					},
				),
				radius: 20.0,
				cursor: if (m.selectable) Pointer else Default,
				transitions: brush_transitions(p.reduced_motion),
			},
		)
		inner_paint = look.map(
			|l| match l.inner_ring {
				NoRing => Primitive.Paint.{}
				Ring(color) => Primitive.Paint.{ border_color: Color(color), border_width: Uniform(2.0), radius: 19.0 }
			},
		)
		focus = { focused: grid_focused.lift(), model: model_l, picker: picker_l }.Signals.Signal.map(
			|{ focused, model: m, picker: p }| { visible: focused and m.cursor, outer: p.focus_outer, inner: p.focus_inner },
		)
		ring_box = |inset, width, radius, color_of| Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						pos: Absolute,
						inset: Primitive.Insets.{ top: Px(inset), right: Px(inset), bottom: Px(inset), left: Px(inset) },
					},
				),
				paint: focus.map(
					|f| if f.visible {
						Primitive.Paint.{ border_color: Color(color_of(f)), border_width: Uniform(width), radius }
					} else {
						Primitive.Paint.{}
					},
				),
			},
			[],
		)
		a11y = model_l.map(
			|m| Primitive.A11y.{
				role: Role(ListBoxOption),
				name: m.name,
				selected: Selected(m.selected),
				disabled: !m.selectable,
				actions: if (m.selectable) [Click] else [],
			},
		)
		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Stack,
						align: Center,
						justify: Center,
						w: Px(40.0),
						h: Px(40.0),
						layout_margin: Primitive.edges_all(1.0),
						shrink: 0.0,
					},
				),
				paint,
				a11y,
				input: {
					capture_pointer: CaptureOnPress,
					on_click: OnClick(on_pick.lift()),
					on_hover_change: Handle(on_hover),
					on_pointer_down: Handle(on_down),
					on_pointer_up: Handle(on_up),
				},
			},
			[
				Primitive.box(
					{
						layout: Signals.const(Primitive.Layout.{ pos: Absolute, inset: Primitive.Insets.{ top: Px(1.0), right: Px(1.0), bottom: Px(1.0), left: Px(1.0) } }),
						paint: inner_paint,
					},
					[],
				),
				Primitive.text(
					model_l.map(|m| m.label),
					{ style: { look, picker: picker_l }.Signals.Signal.map(|{ look: l, picker: p }| text_paint(p.typography.body, l.text, Center, NoWrap)) },
				),
				ring_box(-3.0, 2.0, 23.0, |f| f.outer),
				ring_box(-1.0, 1.0, 21.0, |f| f.inner),
			],
		)
	},
)

# --- Time picker view ---

TimeLocal : {
	draft : [Clean, Dirty(Str)],
	draft_base : FluentPickers.TimeSelection,
	error : [Valid, Invalid(FluentPickers.TimeError)],
	error_seq : U64,
	hovered : Bool,
	focused : Bool,
	open : Bool,
	pending : FluentPickers.CivilTime,
}

TimeReading : {
	state : TimeLocal,
	value : FluentPickers.TimeSelection,
	enabled : Bool,
}

## Static clock configuration of one time picker.
ClockConfig : { increment : U8, second_increment : U8, precision : FluentPickers.TimePrecision, use_24_hour : Bool }

initial_time_local : TimeLocal
initial_time_local = {
	draft: Clean,
	draft_base: NoTime,
	error: Valid,
	error_seq: 0,
	hovered: Bool.False,
	focused: Bool.False,
	open: Bool.False,
	pending: noon,
}

active_time_draft : TimeLocal, FluentPickers.TimeSelection -> [Clean, Dirty(Str)]
active_time_draft = |s, current| match s.draft {
	Clean => Clean
	Dirty(text) => if (s.draft_base == current) Dirty(text) else Clean
}

active_time_error : TimeLocal, FluentPickers.TimeSelection -> [Valid, Invalid(FluentPickers.TimeError)]
active_time_error = |s, current| match active_time_draft(s, current) {
	Clean => Valid
	Dirty(_) => s.error
}

noon : FluentPickers.CivilTime
noon = FluentPickers.CivilTime.{ hour: 12, minute: 0 }

## Where the time flyout opens: a valid draft, else the selected time, else noon,
## floored to the minute increment.
time_anchor : [Clean, Dirty(Str)], FluentPickers.TimeSelection, U8 -> FluentPickers.CivilTime
time_anchor = |draft, value, increment| {
	fallback = match value {
		Time(time) => time
		NoTime => noon
	}
	anchored = match draft {
		Dirty(text) => FluentPickers.parse_time(text) ?? fallback
		Clean => fallback
	}
	FluentPickers.floor_to_increment(anchored, increment)
}

committed_time : TimeReading, U8 -> FluentPickers.TimeSelection
committed_time = |reading, increment| match FluentPickers.resolve_time_draft(active_time_draft(reading.state, reading.value), increment) {
	Commit(selection) => selection
	Unchanged | Reject(_) => reading.value
}

commit_time_state : TimeLocal, TimeReading, U8, Bool -> TimeLocal
commit_time_state = |s, reading, increment, force_reannounce| match FluentPickers.resolve_time_draft(active_time_draft(s, reading.value), increment) {
	Unchanged => { ..s, draft: Clean, error: Valid }
	Commit(_) => { ..s, draft: Clean, error: Valid }
	Reject(err) => {
		next_seq = if (force_reannounce or active_time_error(s, reading.value) != Invalid(err)) s.error_seq + 1 else s.error_seq
		{ ..s, error: Invalid(err), error_seq: next_seq }
	}
}

time_error_announce : TimeLocal, FluentPickers.TimeSelection, Str, Str -> FluentLayout.AnnouncementEvent
time_error_announce = |s, current, label, msg|
	if active_time_error(s, current) == Valid or s.error_seq == 0 {
		FluentLayout.AnnouncementEvent.{ seq: s.error_seq, text: "" }
	} else {
		FluentLayout.AnnouncementEvent.{
			seq: s.error_seq,
			text: msg,
			politeness: Assertive,
			kind: ActionAborted,
			activity: FluentControls.validation_activity_id(label),
		}
	}

open_time_panel : TimeLocal, TimeReading, U8 -> TimeLocal
open_time_panel = |s, reading, increment| { ..s, open: Bool.True, pending: time_anchor(active_time_draft(s, reading.value), reading.value, increment) }

time_key_selection : TimeReading, Try(Primitive.KeyEvent, Primitive.KeyDecodeError), U8 -> FluentPickers.TimeSelection
time_key_selection = |reading, event, increment| match event {
	Ok(key) if FluentPickers.field_key_action(key) == Commit => committed_time(reading, increment)
	_ => reading.value
}

time_key_state : TimeLocal, TimeReading, Try(Primitive.KeyEvent, Primitive.KeyDecodeError), U8 -> TimeLocal
time_key_state = |s, reading, event, increment| match event {
	Err(_) => s
	Ok(key) =>
		match FluentPickers.field_key_action(key) {
			Commit => commit_time_state(s, reading, increment, Bool.True)
			Revert => { ..s, draft: Clean, error: Valid, open: Bool.False }
			OpenPicker => if (reading.enabled) open_time_panel(s, reading, increment) else s
			Ignored => s
		}
}

time_focus_selection : TimeReading, Bool, U8 -> FluentPickers.TimeSelection
time_focus_selection = |reading, focused, increment| if (focused) reading.value else committed_time(reading, increment)

time_focus_state : TimeLocal, TimeReading, Bool, U8 -> TimeLocal
time_focus_state = |s, reading, focused, increment|
	if focused {
		{ ..s, focused }
	} else {
		committed = commit_time_state(s, reading, increment, Bool.False)
		{ ..committed, focused }
	}

toggle_time_state : TimeLocal, TimeReading, U8 -> TimeLocal
toggle_time_state = |s, reading, increment|
	if s.open {
		{ ..s, open: Bool.False }
	} else if reading.enabled {
		open_time_panel(s, reading, increment)
	} else {
		s
	}

## Apply a UIA `a11y-action` (`Expand`, `Collapse`, `Click`) to the time picker popup trigger.
time_toggle_a11y_state : TimeLocal, TimeReading, Try(Primitive.A11yActionEvent, Primitive.A11yActionDecodeError), U8 -> TimeLocal
time_toggle_a11y_state = |s, reading, ev, increment|
	if !reading.enabled {
		s
	} else {
		match ev {
			Ok(Expand) => if (s.open) s else open_time_panel(s, reading, increment)
			Ok(Collapse) => if (s.open) { ..s, open: Bool.False } else s
			Ok(Click) => toggle_time_state(s, reading, increment)
			_ => s
		}
	}

column_key_selection : TimeReading, Try(Primitive.KeyEvent, Primitive.KeyDecodeError) -> FluentPickers.TimeSelection
column_key_selection = |reading, event| match event {
	Ok(key) if FluentPickers.column_key_action(key) == Accept => Time(reading.state.pending)
	_ => reading.value
}

column_key_state : TimeLocal, FluentPickers.TimeColumn, Try(Primitive.KeyEvent, Primitive.KeyDecodeError), ClockConfig -> TimeLocal
column_key_state = |s, column, event, clock| match event {
	Err(_) => s
	Ok(key) =>
		when_action(s, column, FluentPickers.column_key_action(key), clock)
}

when_action : TimeLocal, FluentPickers.TimeColumn, FluentPickers.ColumnKeyAction, ClockConfig -> TimeLocal
when_action = |s, column, action, clock| match action {
	Accept => { ..s, open: Bool.False, draft: Clean, error: Valid }
	Dismiss => { ..s, open: Bool.False }
	Ignored => s
	Step(_) | First | Last => { ..s, pending: FluentPickers.apply_column_action_with(s.pending, column, action, clock.increment, clock.second_increment, clock.use_24_hour) }
}

time_picker_view : Signal(ctx, FluentPickers.TimeSelection), FluentPickers.TimePickerProps(ctx), Signal(ctx, FluentTokens.Tokens) -> Elem(ctx)
time_picker_view = |value, props, tokens| Signals.state(
	initial_time_local,
	|local| {
		increment = props.minute_increment
		clock = { increment, second_increment: props.second_increment, precision: props.precision, use_24_hour: props.use_24_hour }
		value_l = value.lift()
		label_l = props.label.lift()
		enabled_l = props.enabled.lift()
		on_change_l = props.on_change.lift()
		state = local.signal()
		picker = tokens.lift().map(FluentPickers.picker_tokens)
		reading = { state, value: value_l, enabled: enabled_l }.Signals.Signal

		invalid = { state, value: value_l }.Signals.Signal.map(|{ state: s, value: current }| active_time_error(s, current) != Valid)
		open = { state, enabled: enabled_l }.Signals.Signal.map(|{ state: s, enabled }| s.open and enabled)
		display = { state, value: value_l }.Signals.Signal.map(
			|{ state: s, value: current }| match (active_time_draft(s, current), current) {
				(Dirty(text), _) => text
				(Clean, NoTime) => ""
				(Clean, Time(time)) => FluentPickers.format_time_display(time, props.use_24_hour)
			},
		)
		message = { state, value: value_l }.Signals.Signal.map(
			|{ state: s, value: current }| match active_time_error(s, current) {
				Valid => ""
				Invalid(err) => FluentPickers.time_error_message(err)
			},
		)
		error_announce = { state, value: value_l, label: label_l, message }.Signals.Signal.map(
			|{ state: s, value: current, label, message: msg }| time_error_announce(s, current, label, msg),
		)

		on_input = local.set_value_by(value_l, |s, current, text| { ..s, draft: Dirty(text), draft_base: current, error: Valid })
		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_key =
			on_change_l
				.from_payload_by(reading, |r, ev| time_key_selection(r, ev, increment))
				.also(local.set_value_by(reading, |s, r, ev| time_key_state(s, r, ev, increment)))
		on_focus =
			on_change_l
				.from_payload_by(reading, |r, focused| time_focus_selection(r, focused, increment))
				.also(local.set_value_by(reading, |s, r, focused| time_focus_state(s, r, focused, increment)))
		on_toggle = local.set_value_by(reading, |s, r, _| toggle_time_state(s, r, increment))
		on_toggle_a11y = local.set_value_by(reading, |s, r, ev| time_toggle_a11y_state(s, r, ev, increment))
		on_step = |column, steps| local.set_value(|s, _| when_action(s, column, Step(steps), clock))
		on_column_key = |column|
			on_change_l
				.from_payload_by(reading, column_key_selection)
				.also(local.set_value(|s, ev| column_key_state(s, column, ev, clock)))
		on_accept =
			on_change_l
				.from_payload_by(state, |s, _| Time(s.pending))
				.also(local.update(|s| { ..s, open: Bool.False, draft: Clean, error: Valid }))
		on_dismiss = local.update(|s| { ..s, open: Bool.False })

		root_a11y = { label: label_l, enabled: enabled_l, invalid }.Signals.Signal.map(
			|{ label: name, enabled, invalid: bad }| Primitive.A11y.{
				role: Role(Group),
				name,
				disabled: !enabled,
				invalid: bad,
			},
		)
		spec_attrs = [
			Signals.attr("spec-kind", "time-picker"),
			Signals.attr_s("spec-value", value_l.map(FluentPickers.format_time_selection)),
			Signals.attr_s("spec-invalid", invalid.map(bool_word)),
		]
		Primitive.box(
			{
				layout: Signals.const(Primitive.Layout.{ dir: Column, w: Pct(100.0) }),
				a11y: root_a11y,
				extra_attrs: spec_attrs.concat(facts_attrs(props.on_system_facts)),
			},
			[
				label_view(label_l, enabled_l, picker),
				picker_field_view({
					display,
					placeholder: props.placeholder,
					label: label_l,
					enabled: enabled_l,
					invalid,
					hovered: state.map(|s| s.hovered),
					focused: state.map(|s| s.focused),
					open,
					picker,
					on_input,
					on_key,
					on_focus,
					on_hover,
					on_toggle,
					on_toggle_a11y,
					glyph: "\u(E823)",
					toggle_name: "Choose time",
					reference: props.reference,
				}),
				error_view(invalid, message, label_l, error_announce, picker),
				Signals.when(
					open,
					|| time_panel_view({
						pending: state.map(|s| s.pending),
						clock,
						picker,
						on_step,
						on_column_key,
						on_accept,
						on_dismiss,
						reference: props.reference,
					}),
					|| empty_box({}),
				),
				focus_site(open, props.reference, "hour"),
			],
		)
	},
)

time_column_name : FluentPickers.TimeColumn -> Str
time_column_name = |column| match column {
	HourColumn => "Hour"
	MinuteColumn => "Minute"
	SecondColumn => "Second"
	PeriodColumn => "Period"
}

time_column_ref : FluentPickers.TimeColumn -> Str
time_column_ref = |column| match column {
	HourColumn => "hour"
	MinuteColumn => "minute"
	SecondColumn => "second"
	PeriodColumn => "period"
}

## The looping-selector time flyout: equal-width hour /
## minute (/ period) columns, then the Accept / Dismiss row.
time_panel_view : {
	pending : Signal(ctx, FluentPickers.CivilTime),
	clock : ClockConfig,
	picker : Signal(ctx, FluentPickers.PickerTokens),
	on_step : FluentPickers.TimeColumn, I64 -> HandlerOf(ctx, Signals.Click),
	on_column_key : FluentPickers.TimeColumn -> HandlerOf(ctx, Try(Primitive.KeyEvent, Primitive.KeyDecodeError)),
	on_accept : HandlerOf(ctx, Signals.Click),
	on_dismiss : HandlerOf(ctx, Signals.Click),
	reference : Str,
} -> Elem(ctx)
time_panel_view = |cfg| {
	columns = if (cfg.clock.use_24_hour) [HourColumn, MinuteColumn] else [HourColumn, MinuteColumn, PeriodColumn]
	step = cfg.on_step
	column_key = cfg.on_column_key
	divider_paint = cfg.picker.map(|p| Primitive.Paint.{ fill: Color(p.flyout.divider) })
	vertical_divider = |{}| Primitive.box({ layout: Signals.const(Primitive.Layout.{ w: Px(1.0), shrink: 0.0 }), paint: divider_paint }, [])
	column_elems = columns.map(
		|column| time_column_view({
			column,
			items: cfg.pending.map(|time| FluentPickers.column_items(time, column, cfg.clock.increment, cfg.clock.use_24_hour)),
			on_previous: step(column, -1),
			on_next: step(column, 1),
			on_key: column_key(column),
			picker: cfg.picker,
			reference: prefixed_ref(cfg.reference, time_column_ref(column)),
		}),
	)
	var $with_dividers = []
	for elem in column_elems {
		$with_dividers = if ($with_dividers.is_empty()) [elem] else $with_dividers.append(vertical_divider({})).append(elem)
	}
	with_dividers = $with_dividers
	reduced = cfg.picker.map(|p| p.reduced_motion)
	command_variant = cfg.picker.map(|p| p.command)
	command_layout = |margin| Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		grow: 1.0,
		pad: Primitive.edges_all(4.0),
		layout_margin: margin,
	}
	commands = Primitive.box(
		{ layout: Signals.const(Primitive.Layout.{ dir: Row, h: Px(40.0) }) },
		[
			glyph_button_view({
				glyph: "\u(E8FB)",
				glyph_size: 16.0,
				name: "Accept",
				enabled: Signals.const(Bool.True),
				focusable: Bool.True,
				expanded: Signals.const(Unset),
				on_press: cfg.on_accept,
				on_a11y_action: NoHandler,
				variant: command_variant,
				reduced_motion: reduced,
				layout: command_layout(Primitive.Edges.{ top: 4.0, right: 2.0, bottom: 4.0, left: 4.0 }),
				radius: 4.0,
			}),
			glyph_button_view({
				glyph: "\u(E711)",
				glyph_size: 16.0,
				name: "Dismiss",
				enabled: Signals.const(Bool.True),
				focusable: Bool.True,
				expanded: Signals.const(Unset),
				on_press: cfg.on_dismiss,
				on_a11y_action: NoHandler,
				variant: command_variant,
				reduced_motion: reduced,
				layout: command_layout(Primitive.Edges.{ top: 4.0, right: 4.0, bottom: 4.0, left: 2.0 }),
				radius: 4.0,
			}),
		],
	)
	Primitive.box(
		{
			layout: Signals.const(
				Primitive.Layout.{
					dir: Column,
					w: Pct(100.0),
					min_w: Px(242.0),
					max_w: Px(456.0),
					layout_margin: Primitive.Edges.{ top: 4.0 },
				},
			),
			paint: cfg.picker.map(
				|p| Primitive.Paint.{
					fill: Color(p.flyout.fill),
					border_color: Color(p.flyout.border),
					border_width: Uniform(1.0),
					radius: 4.0,
					clip: Bool.True,
				},
			),
			a11y: Signals.const(Primitive.A11y.{ role: Role(Group), name: "Time" }),
		},
		[
			Primitive.box({ layout: Signals.const(Primitive.Layout.{ dir: Row }) }, with_dividers),
			Primitive.box({ layout: Signals.const(Primitive.Layout.{ h: Px(1.0) }), paint: divider_paint }, []),
			commands,
		],
	)
}

## One looping-selector column: up button, previous / current / next items, down
## button. The up / down buttons show while the pointer is over the column.
time_column_view : {
	column : FluentPickers.TimeColumn,
	items : Signal(ctx, FluentPickers.ColumnItems),
	on_previous : HandlerOf(ctx, Signals.Click),
	on_next : HandlerOf(ctx, Signals.Click),
	on_key : HandlerOf(ctx, Try(Primitive.KeyEvent, Primitive.KeyDecodeError)),
	picker : Signal(ctx, FluentPickers.PickerTokens),
	reference : Str,
} -> Elem(ctx)
time_column_view = |cfg| Signals.state(
	{ hovered: Bool.False, focused: Bool.False },
	|local| {
		items = cfg.items.lift()
		picker = cfg.picker.lift()
		on_previous = cfg.on_previous.lift()
		on_next = cfg.on_next.lift()
		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_focus = local.set_value(|s, focused| { ..s, focused })
		arrows_paint = local.signal().map(|s| Primitive.Paint.{ opacity: if (s.hovered) 1.0 else 0.0 })
		arrow = |glyph, name, handler| Primitive.box(
			{ layout: Signals.const(Primitive.Layout.{ dir: Column }), paint: arrows_paint },
			[
				glyph_button_view({
					glyph,
					glyph_size: 8.0,
					name,
					enabled: Signals.const(Bool.True),
					focusable: Bool.False,
					expanded: Signals.const(Unset),
					on_press: handler,
					on_a11y_action: NoHandler,
					variant: picker.map(|p| p.spinner_arrow),
					reduced_motion: picker.map(|p| p.reduced_motion),
					layout: Primitive.Layout.{ dir: Stack, align: Center, justify: Center, h: Px(34.0) },
					radius: 0.0,
				}),
			],
		)
		name = time_column_name(cfg.column)
		a11y = items.map(
			|i| Primitive.A11y.{
				role: Role(ListBox),
				name,
				value_text: i.current,
				actions: [Focus],
			},
		)
		Primitive.box(
			{
				layout: Signals.const(Primitive.Layout.{ dir: Column, grow: 1.0, shrink: 1.0, w: Px(0.0) }),
				a11y,
				input: {
					focusable: Signals.const(Bool.True),
					on_hover_change: Handle(on_hover),
					on_focus_change: Handle(on_focus),
					on_key_down: Handle(cfg.on_key.lift()),
				},
				reference: cfg.reference,
			},
			[
				arrow("\u(EDDB)", "Previous ${name}", on_previous),
				spinner_item_view(items.map(|i| i.previous), Press(on_previous), Signals.const(Bool.False), picker),
				spinner_item_view(items.map(|i| i.current), Highlight, local.signal().map(|s| s.focused), picker),
				spinner_item_view(items.map(|i| i.next), Press(on_next), Signals.const(Bool.False), picker),
				arrow("\u(EDDC)", "Next ${name}", on_next),
			],
		)
	},
)

## One 40 DIP looping-selector item: the highlighted current value, or a
## neighbour that scrolls under the highlight when clicked.
spinner_item_view : Signal(ctx, Str), [Highlight, Press(HandlerOf(ctx, Signals.Click))], Signal(ctx, Bool), Signal(ctx, FluentPickers.PickerTokens) -> Elem(ctx)
spinner_item_view = |text, role, focused, picker| Signals.state(
	{ hovered: Bool.False, pressed: Bool.False },
	|local| {
		text_l = text.lift()
		picker_l = picker.lift()
		highlighted = match role {
			Highlight => Bool.True
			Press(_) => Bool.False
		}
		on_hover = local.set_value(|s, hovered| { ..s, hovered, pressed: if (hovered) s.pressed else Bool.False })
		on_down = local.set_value(
			|s, ev| match ev {
				Ok(ptr) if ptr.button == 0 => { ..s, pressed: Bool.True }
				_ => s
			},
		)
		on_up = local.set_value(|s, _| { ..s, pressed: Bool.False })
		look = { local: local.signal(), focused: focused.lift(), picker: picker_l, text: text_l }.Signals.Signal.map(
			|{ local: s, focused: has_focus, picker: p, text: label }| {
				item = p.item
				clear = FluentTokens.with_alpha(item.hover_fill, 0)
				if highlighted {
					{ fill: item.highlight_fill, text: item.highlight_text, ring: if (has_focus) Color(p.focus_outer) else NoBorder }
				} else if label.is_empty() {
					{ fill: clear, text: item.text, ring: NoBorder }
				} else if s.pressed {
					{ fill: item.pressed_fill, text: item.pressed_text, ring: NoBorder }
				} else if s.hovered {
					{ fill: item.hover_fill, text: item.text, ring: NoBorder }
				} else {
					{ fill: clear, text: item.text, ring: NoBorder }
				}
			},
		)
		paint = { look, picker: picker_l }.Signals.Signal.map(
			|{ look: l, picker: p }| Primitive.Paint.{
				fill: fill_of(l.fill),
				border_color: l.ring,
				border_width: Uniform(
					match l.ring {
						NoBorder => 0.0
						Color(_) => 2.0
					},
				),
				radius: 4.0,
				transitions: brush_transitions(p.reduced_motion),
			},
		)
		a11y = text_l.map(
			|label| Primitive.A11y.{
				role: Role(ListBoxOption),
				name: label,
				selected: Selected(highlighted),
				actions: if (highlighted or label.is_empty()) [] else [Click],
			},
		)
		input = match role {
			Highlight => Primitive.Input.{}
			Press(handler) => Primitive.Input.{
				capture_pointer: CaptureOnPress,
				on_click: OnClick(handler.lift()),
				on_hover_change: Handle(on_hover),
				on_pointer_down: Handle(on_down),
				on_pointer_up: Handle(on_up),
			}
		}
		Primitive.box(
			{
				layout: Signals.const(
					Primitive.Layout.{
						dir: Stack,
						align: Center,
						justify: Center,
						h: Px(40.0),
						layout_margin: Primitive.Edges.{ top: 2.0, right: 4.0, bottom: 2.0, left: 4.0 },
						pad: Primitive.Edges.{ top: 3.0, bottom: 6.0 },
					},
				),
				paint,
				a11y,
				input,
			},
			[Primitive.text(text_l, { style: { look, picker: picker_l }.Signals.Signal.map(|{ look: l, picker: p }| text_paint(p.typography.body, l.text, Center, NoWrap)) })],
		)
	},
)

# --- Zero-facts host-token picker views (`hosted_date_picker` / `hosted_time_picker`) ---

fresh_map_elems : List(a), (a -> Elem(ctx)) -> List(Elem(ctx))
fresh_map_elems = |items, make| items.fold(List.with_capacity(items.len()), |built, item| built.append(make(item)))

hosted_glyph_button_view : {
	glyph : Str,
	glyph_size : F32,
	glyph_color : Str,
	glyph_hover_color : Str,
	glyph_pressed_color : Str,
	name : Str,
	enabled : Signal(ctx, Bool),
	focusable : Bool,
	expanded : Signal(ctx, [Unset, Expanded(Bool)]),
	on_press : HandlerOf(ctx, Signals.Click),
	on_a11y_action : [NoHandler, Handle(HandlerOf(ctx, Try(Primitive.A11yActionEvent, Primitive.A11yActionDecodeError)))],
	layout : Primitive.Layout,
	radius : F32,
} -> Elem(ctx)
hosted_glyph_button_view = |cfg| Primitive.static_box(
	{
		layout: cfg.layout,
		paint: Primitive.Paint.{
			fill_token: "@subtle.transparent",
			hover_fill: "@subtle.secondary",
			pressed_fill: "@subtle.tertiary",
			disabled_fill: "@subtle.disabled",
			radius: cfg.radius,
			transitions: [{ prop: "fill", duration_ms: FluentTokens.control_faster_ms, ease: EaseOut }],
		},
		a11y: Primitive.A11y.{
			role: Role(Button),
			name: cfg.name,
		},
		input: Primitive.StaticInput.{
			focusable: if (cfg.focusable) FocusableS(cfg.enabled) else NotFocusable,
			capture_pointer: CaptureOnPress,
			on_click: OnClick(cfg.on_press),
			on_a11y_action: cfg.on_a11y_action,
		},
		extra_attrs: [
			Signals.attr_presence("cursor", cfg.enabled.map(|en| if (en) Present("pointer") else Absent)),
			Signals.attr_presence("a11y-disabled", cfg.enabled.map(|en| if (en) Absent else Present("true"))),
			Signals.attr_presence(
				"a11y-expanded",
				cfg.expanded.map(
					|exp| match exp {
						Unset => Absent
						Expanded(open) => Present(bool_word(open))
					},
				),
			),
			Signals.attr_presence(
				"a11y-actions",
				cfg.enabled.map(|en| if (!en) Absent else if (cfg.focusable) Present("click,focus") else Present("click")),
			),
		],
	},
	[
		Primitive.static_text_literal(
			cfg.glyph,
			{
				style: Primitive.TextPaint.{
					font_family: "Segoe Fluent Icons",
					font_size: cfg.glyph_size,
					color_token: cfg.glyph_color,
					hover_color: cfg.glyph_hover_color,
					pressed_color: cfg.glyph_pressed_color,
					disabled_color: "@text.disabled",
					align: Center,
					wrap: NoWrap,
				},
			},
		),
	],
)

hosted_label_view : Signal(ctx, Str), Signal(ctx, Bool) -> Elem(ctx)
hosted_label_view = |label, enabled| Signals.when(
	label.map(|text| !text.is_empty()),
	|| Primitive.static_text(
		label,
		{
			layout: Primitive.Layout.{ layout_margin: Primitive.Edges.{ bottom: 8.0 } },
			style: Primitive.TextPaint.{
				text_style: "body",
				text_tone: "primary",
				disabled_color: "@text.disabled",
			},
			extra_attrs: [
				Signals.attr_presence("a11y-id", label.map(|text| if (text.is_empty()) Absent else Present(FluentControls.text_field_a11y_id(text, "label")))),
				Signals.attr_presence("a11y-disabled", enabled.map(|en| if (en) Absent else Present("true"))),
			],
		},
	),
	|| empty_box({}),
)

hosted_error_view : Signal(ctx, Bool), Signal(ctx, Str), Signal(ctx, Str), Signal(ctx, FluentLayout.AnnouncementEvent) -> Elem(ctx)
hosted_error_view = |invalid, message, label, announce| Signals.when(
	invalid,
	|| Primitive.static_text(
		message,
		{
			layout: Primitive.Layout.{ layout_margin: Primitive.Edges.{ top: 4.0 } },
			style: Primitive.TextPaint.{
				text_style: "caption",
				text_tone: "critical",
			},
			a11y: Primitive.A11y.{
				role: Role(Status),
				live: Assertive,
			},
			extra_attrs: [
				Signals.attr_presence("a11y-id", label.map(|text| if (text.is_empty()) Absent else Present(FluentControls.text_field_a11y_id(text, "feedback")))),
				FluentLayout.announce_attr(announce),
			],
		},
	),
	|| empty_box({}),
)

hosted_picker_field_view : {
	display : Signal(ctx, Str),
	placeholder : Str,
	label : Signal(ctx, Str),
	enabled : Signal(ctx, Bool),
	invalid : Signal(ctx, Bool),
	focused : Signal(ctx, Bool),
	open : Signal(ctx, Bool),
	on_input : Handler(ctx),
	on_key : HandlerOf(ctx, Try(Primitive.KeyEvent, Primitive.KeyDecodeError)),
	on_focus : HandlerOf(ctx, Bool),
	on_toggle : HandlerOf(ctx, Signals.Click),
	on_toggle_a11y : HandlerOf(ctx, Try(Primitive.A11yActionEvent, Primitive.A11yActionDecodeError)),
	glyph : Str,
	toggle_name : Str,
	reference : Str,
} -> Elem(ctx)
hosted_picker_field_view = |cfg| {
	field_flags = { enabled: cfg.enabled, invalid: cfg.invalid, focused: cfg.focused }.Signals.Signal
	toggle = hosted_glyph_button_view({
		glyph: cfg.glyph,
		glyph_size: 12.0,
		glyph_color: "@text.primary",
		glyph_hover_color: "@text.primary",
		glyph_pressed_color: "@text.secondary",
		name: cfg.toggle_name,
		enabled: cfg.enabled,
		focusable: Bool.True,
		expanded: cfg.open.map(|open| Expanded(open)),
		on_press: cfg.on_toggle,
		on_a11y_action: Handle(cfg.on_toggle_a11y),
		layout: Primitive.Layout.{ dir: Stack, align: Center, justify: Center, w: Px(32.0), h: Pct(100.0), shrink: 0.0 },
		radius: 4.0,
	})
	Primitive.static_box(
		{
			layout: Primitive.Layout.{ dir: Stack, w: Pct(100.0), min_w: Px(64.0), h: Px(32.0), min_h: Px(32.0) },
			paint: Primitive.Paint.{
				border_width: Uniform(1.0),
				radius: 4.0,
				clip: Bool.True,
				disabled_fill: "@field.disabled.fill",
				hover_border: "@field.hover.border",
				disabled_border: "@field.disabled.border",
				focus_border: "@field.focused.border",
			},
			extra_attrs: [
				Signals.attr_s(
					"fill",
					{ enabled: cfg.enabled, focused: cfg.focused }.Signals.Signal.map(
						|{ enabled: en, focused: f }| if (!en) "@field.disabled.fill" else if (f) "@field.focused.fill" else "@field.rest.fill",
					),
				),
				Signals.attr_s("hover-fill", cfg.focused.map(|f| if (f) "@field.focused.fill" else "@field.hover.fill")),
				Signals.attr_s(
					"border-color",
					field_flags.map(
						|{ enabled: en, invalid: bad, focused: f }|
							if !en {
								"@field.disabled.border"
							} else if bad {
								"@field.error.border"
							} else if f {
								"@field.focused.border"
							} else {
								"@field.rest.border"
							},
					),
				),
				Signals.attr_presence("a11y-disabled", cfg.enabled.map(|en| if (en) Absent else Present("true"))),
			],
		},
		[
			Primitive.static_box(
				{ layout: Primitive.Layout.{ dir: Row, align: Center, w: Pct(100.0), h: Pct(100.0) } },
				[
					Primitive.static_text_edit({
						value: cfg.display,
						placeholder: cfg.placeholder,
						enabled: EnabledS(cfg.enabled),
						layout: Primitive.Layout.{
							pad: Primitive.Edges.{ top: 5.0, right: 6.0, bottom: 6.0, left: 10.0 },
							grow: 1.0,
							shrink: 1.0,
							min_h: Px(30.0),
						},
						style: Primitive.TextEditStyle.{
							color: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
							placeholder_color_token: "@field.placeholder",
							selection_color_token: "@field.selection",
							caret_color_token: "@field.caret",
						},
						a11y: Primitive.A11y.{ role: Role(TextInput) },
						on_input: cfg.on_input,
						on_focus_change: Handle(cfg.on_focus),
						on_key_down: Handle(cfg.on_key),
						reference: cfg.reference,
						extra_attrs: [
							Signals.attr_s("color", cfg.enabled.map(|en| if (en) "@text.primary" else "@text.disabled")),
							Signals.attr_presence("a11y-name", cfg.label.map(|name| if (name.is_empty()) Absent else Present(name))),
							Signals.attr_presence("a11y-disabled", cfg.enabled.map(|en| if (en) Absent else Present("true"))),
							Signals.attr_presence("a11y-invalid", cfg.invalid.map(|bad| if (bad) Present("true") else Absent)),
							Signals.attr_presence("a11y-labelled-by", cfg.label.map(|name| if (name.is_empty()) Absent else Present(FluentControls.text_field_a11y_id(name, "label")))),
							Signals.attr_presence(
								"a11y-described-by",
								{ label: cfg.label, invalid: cfg.invalid }.Signals.Signal.map(
									|{ label: name, invalid: bad }| if (bad) Present(FluentControls.text_field_a11y_id(name, "feedback")) else Absent,
								),
							),
						],
					}),
					toggle,
				],
			),
			Primitive.static_box(
				{
					layout: Primitive.Layout.{
						pos: Absolute,
						inset: Primitive.Insets.{ bottom: Px(0.0), left: Px(0.0), right: Px(0.0) },
					},
					extra_attrs: [
						Signals.attr_s("layout-h", { focused: cfg.focused, invalid: cfg.invalid }.Signals.Signal.map(|{ focused: f, invalid: bad }| if (f or bad) "2" else "1")),
						Signals.attr_s(
							"fill",
							field_flags.map(
								|{ enabled: en, invalid: bad, focused: f }|
									if !en {
										"@field.disabled.border"
									} else if bad {
										"@field.error.border"
									} else if f {
										"@field.focused.bottom"
									} else {
										"@field.rest.bottom"
									},
							),
						),
					],
				},
				[],
			),
		],
	)
}

hosted_date_picker_view : Signal(ctx, FluentPickers.DateSelection), FluentPickers.DatePickerProps(ctx) -> Elem(ctx)
hosted_date_picker_view = |value, props| Signals.state(
	initial_date_local,
	|local| {
		value_l = value.lift()
		label_l = props.label.lift()
		enabled_l = props.enabled.lift()
		today_l = props.today.lift()
		feedback_l = props.feedback.lift()
		on_change_l = props.on_change.lift()
		state = local.signal()
		bounds = { min: props.min.lift(), max: props.max.lift() }.Signals.Signal.map(|{ min, max }| FluentPickers.date_bounds(min, max))
		reading = { state, value: value_l, today: today_l, bounds, enabled: enabled_l }.Signals.Signal
		is_disabled = props.is_date_disabled
		first_wd = props.first_day_of_week

		draft_invalid = { state, value: value_l }.Signals.Signal.map(|{ state: s, value: current }| active_date_error(s, current) != Valid)
		ext_invalid = feedback_l.map(|fb| FluentControls.is_feedback_invalid(fb))
		invalid = { draft_invalid, ext_invalid }.Signals.Signal.map(|{ draft_invalid: d, ext_invalid: e }| d or e)
		open = { state, enabled: enabled_l }.Signals.Signal.map(|{ state: s, enabled }| s.open and enabled)
		display = { state, value: value_l }.Signals.Signal.map(
			|{ state: s, value: current }| match active_date_draft(s, current) {
				Dirty(text) => text
				Clean => FluentPickers.format_date_selection(current)
			},
		)
		message = { state, value: value_l, bounds, feedback: feedback_l }.Signals.Signal.map(
			|{ state: s, value: current, bounds: b, feedback }| match active_date_error(s, current) {
				Invalid(err) => FluentPickers.date_error_message(err, b)
				Valid => FluentControls.feedback_message(feedback)
			},
		)
		has_msg = { invalid, feedback: feedback_l }.Signals.Signal.map(|{ invalid: bad, feedback }| bad or FluentControls.has_feedback(feedback))
		error_announce = { state, value: value_l, label: label_l, message }.Signals.Signal.map(
			|{ state: s, value: current, label, message: msg }| date_error_announce(s, current, label, msg),
		)

		commit_with = |r| match FluentPickers.resolve_date_draft_with(active_date_draft(r.state, r.value), r.bounds, is_disabled) {
			Commit(selection) => selection
			Unchanged | Reject(_) => r.value
		}
		commit_state_with = |s, r, force| match FluentPickers.resolve_date_draft_with(active_date_draft(s, r.value), r.bounds, is_disabled) {
			Unchanged | Commit(_) => { ..s, draft: Clean, error: Valid }
			Reject(err) => {
				next_seq = if (force or active_date_error(s, r.value) != Invalid(err)) s.error_seq + 1 else s.error_seq
				{ ..s, error: Invalid(err), error_seq: next_seq }
			}
		}

		on_input = local.set_value_by(value_l, |s, current, text| { ..s, draft: Dirty(text), draft_base: current, error: Valid })
		on_key =
			on_change_l
				.from_payload_by(
					reading,
					|r, ev| match ev {
						Ok(key) if FluentPickers.field_key_action(key) == Commit => commit_with(r)
						_ => r.value
					},
				)
				.also(
					local.set_value_by(
						reading,
						|s, r, ev| match ev {
							Err(_) => s
							Ok(key) =>
								match FluentPickers.field_key_action(key) {
									Commit => commit_state_with(s, r, Bool.True)
									Revert => { ..s, draft: Clean, error: Valid, open: Bool.False, zoom: DayGrid }
									OpenPicker => if (r.enabled) open_calendar(s, r) else s
									Ignored => s
								}
						},
					),
				)
		on_focus =
			on_change_l
				.from_payload_by(reading, |r, focused| if (focused) r.value else commit_with(r))
				.also(
					local.set_value_by(
						reading,
						|s, r, focused|
							if focused {
								{ ..s, focused }
							} else {
								committed = commit_state_with(s, r, Bool.False)
								{ ..committed, focused }
							},
					),
				)
		on_toggle = local.set_value_by(reading, |s, r, _| toggle_calendar_state(s, r))
		on_toggle_a11y = local.set_value_by(reading, date_toggle_a11y_state)
		on_dismiss = local.update(|s| { ..s, open: Bool.False, zoom: DayGrid })
		on_zoom_header = local.update(|s| { ..s, zoom: FluentPickers.zoom_out(s.zoom) })
		on_pick_month = |month| local.set_value_by(
			bounds,
			|s, b, _| {
				target = FluentPickers.CivilDate.{ year: s.view.year, month, day: s.cursor.day.min(month_length(s.view.year, month)) }
				clamped = FluentPickers.clamp_date(target, b)
				{ ..s, zoom: DayGrid, view: { year: clamped.year, month: clamped.month }, cursor: clamped }
			},
		)
		on_pick_year = |offset| local.set_value_by(
			bounds,
			|s, b, _| {
				year = (FluentPickers.decade_start(s.view.year).to_u32() + offset).min(9999).to_u16_wrap()
				clamped_year = year.max(b.min.year).min(b.max.year)
				target = FluentPickers.CivilDate.{ year: clamped_year, month: s.view.month, day: s.cursor.day.min(month_length(clamped_year, s.view.month)) }
				clamped = FluentPickers.clamp_date(target, b)
				{ ..s, zoom: MonthGrid, view: { year: clamped.year, month: clamped.month }, cursor: clamped }
			},
		)
		on_grid_key =
			on_change_l
				.from_payload_by(
					reading,
					|r, ev| match ev {
						Ok(key) if r.state.zoom == DayGrid =>
							match FluentPickers.calendar_key_action(r.state.cursor, key, r.bounds) {
								Choose(date) if !is_disabled(date) => Date(date)
								_ => r.value
							}
						_ => r.value
					},
				)
				.also(
					local.set_value_by(
						bounds,
						|s, b, ev| match ev {
							Err(_) => s
							Ok(key) =>
								if key.mods.ctrl and key.key == "ArrowUp" {
									{ ..s, zoom: FluentPickers.zoom_out(s.zoom) }
								} else if key.mods.ctrl and key.key == "ArrowDown" {
									{ ..s, zoom: FluentPickers.zoom_in(s.zoom) }
								} else if key.key == "Escape" and s.zoom != DayGrid {
									{ ..s, zoom: DayGrid }
								} else {
									grid_key_state(s, b, ev)
								}
						},
					),
				)
		on_grid_focus = local.set_value(|s, grid_focused| { ..s, grid_focused })
		on_prev = local.set_value_by(bounds, |s, b, _| nav_zoom_state(s, b, -1))
		on_next = local.set_value_by(bounds, |s, b, _| nav_zoom_state(s, b, 1))
		on_pick = |index|
			on_change_l
				.from_payload_by(
					reading,
					|r, _| match FluentPickers.grid_cell_date_with(r.state.view, first_wd, index, r.bounds, is_disabled) {
						Ok(date) => Date(date)
						Err(_) => r.value
					},
				)
				.also(
					local.set_value_by(
						bounds,
						|s, b, _| match FluentPickers.grid_cell_date_with(s.view, first_wd, index, b, is_disabled) {
							Ok(date) => { ..s, open: Bool.False, zoom: DayGrid, draft: Clean, error: Valid, cursor: date }
							Err(_) => s
						},
					),
				)
		on_today =
			on_change_l
				.from_payload_by(
					reading,
					|r, _| match r.today {
						Date(t) if FluentPickers.check_bounds(t, r.bounds).is_ok() and !is_disabled(t) => Date(t)
						_ => r.value
					},
				)
				.also(
					local.set_value_by(
						reading,
						|s, r, _| match r.today {
							Date(t) if FluentPickers.check_bounds(t, r.bounds).is_ok() and !is_disabled(t) =>
								{ ..s, open: Bool.False, zoom: DayGrid, draft: Clean, error: Valid, view: FluentPickers.month_of(t), cursor: t }
							_ => s
						},
					),
				)
		on_clear =
			on_change_l
				.from_payload_by(Signals.const({}), |_, _| NoDate)
				.also(local.update(|s| { ..s, open: Bool.False, zoom: DayGrid, draft: Clean, error: Valid }))

		Primitive.static_box(
			{
				layout: Primitive.Layout.{ dir: Column, w: Pct(100.0) },
				a11y: Primitive.A11y.{ role: Role(Group) },
				extra_attrs: [
					Signals.attr("spec-kind", "date-picker"),
					Signals.attr_s("spec-value", value_l.map(FluentPickers.format_date_selection)),
					Signals.attr_s("spec-invalid", invalid.map(bool_word)),
					Signals.attr_presence("a11y-name", label_l.map(|name| if (name.is_empty()) Absent else Present(name))),
					Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
					Signals.attr_presence("a11y-invalid", invalid.map(|bad| if (bad) Present("true") else Absent)),
				].concat(facts_attrs(props.on_system_facts)),
			},
			[
				hosted_label_view(label_l, enabled_l),
				hosted_picker_field_view({
					display,
					placeholder: props.placeholder,
					label: label_l,
					enabled: enabled_l,
					invalid,
					focused: state.map(|s| s.focused),
					open,
					on_input,
					on_key,
					on_focus,
					on_toggle,
					on_toggle_a11y,
					glyph: "\u(E787)",
					toggle_name: "Choose date",
					reference: props.reference,
				}),
				hosted_error_view(has_msg, message, label_l, error_announce),
				FluentOverlays.hosted_flyout(
					{
						open,
						on_dismiss,
						label: Signals.const("Calendar"),
						placement: BottomStart,
					},
					hosted_calendar_view({
						state,
						value: value_l,
						today: today_l,
						bounds,
						first_day_of_week: first_wd,
						is_date_disabled: is_disabled,
						show_today: props.show_today,
						show_clear: props.show_clear,
						on_zoom_header,
						on_pick_month,
						on_pick_year,
						on_prev,
						on_next,
						on_grid_key,
						on_grid_focus,
						on_pick,
						on_today,
						on_clear,
						reference: props.reference,
					}),
				),
				focus_site(open, props.reference, "calendar"),
			],
		)
	},
)

nav_zoom_state : DateLocal, FluentPickers.DateBounds, I64 -> DateLocal
nav_zoom_state = |s, bounds, delta| match s.zoom {
	DayGrid => nav_state(s, bounds, delta)
	MonthGrid => nav_state(s, bounds, delta * 12)
	YearGrid => nav_state(s, bounds, delta * 120)
}

hosted_calendar_view : {
	state : Signal(ctx, DateLocal),
	value : Signal(ctx, FluentPickers.DateSelection),
	today : Signal(ctx, FluentPickers.DateSelection),
	bounds : Signal(ctx, FluentPickers.DateBounds),
	first_day_of_week : FluentPickers.Weekday,
	is_date_disabled : FluentPickers.CivilDate -> Bool,
	show_today : Bool,
	show_clear : Bool,
	on_zoom_header : HandlerOf(ctx, Signals.Click),
	on_pick_month : U8 -> HandlerOf(ctx, Signals.Click),
	on_pick_year : U32 -> HandlerOf(ctx, Signals.Click),
	on_prev : HandlerOf(ctx, Signals.Click),
	on_next : HandlerOf(ctx, Signals.Click),
	on_grid_key : HandlerOf(ctx, Try(Primitive.KeyEvent, Primitive.KeyDecodeError)),
	on_grid_focus : HandlerOf(ctx, Bool),
	on_pick : U64 -> HandlerOf(ctx, Signals.Click),
	on_today : HandlerOf(ctx, Signals.Click),
	on_clear : HandlerOf(ctx, Signals.Click),
	reference : Str,
} -> Elem(ctx)
hosted_calendar_view = |cfg| {
	view = cfg.state.map(|s| s.view)
	zoom = cfg.state.map(|s| s.zoom)
	title = cfg.state.map(|s| FluentPickers.calendar_header_title(s.view, s.zoom))
	header_a11y_name = cfg.state.map(
		|s| {
			t = FluentPickers.calendar_header_title(s.view, s.zoom)
			match s.zoom {
				DayGrid => "${t}, switch to month view"
				MonthGrid => "${t}, switch to year view"
				YearGrid => t
			}
		},
	)
	can_zoom_out = zoom.map(|z| z != YearGrid)
	nav = { state: cfg.state, bounds: cfg.bounds }.Signals.Signal.map(
		|{ state: s, bounds: b }| match s.zoom {
			DayGrid => {
				previous: FluentPickers.compare_months(s.view, FluentPickers.month_of(b.min)) == Gt,
				next: FluentPickers.compare_months(s.view, FluentPickers.month_of(b.max)) == Lt,
			}
			MonthGrid => {
				previous: s.view.year > b.min.year,
				next: s.view.year < b.max.year,
			}
			YearGrid => {
				dec = FluentPickers.decade_start(s.view.year)
				{
					previous: dec > FluentPickers.decade_start(b.min.year),
					next: dec + 10 <= b.max.year,
				}
			}
		},
	)
	nav_layout = |margin| Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		pad: Primitive.Edges.{ top: 11.5, right: 12.0, bottom: 11.5, left: 12.0 },
		layout_margin: margin,
		shrink: 0.0,
	}
	header = Primitive.static_box(
		{ layout: Primitive.Layout.{ dir: Row, align: Center } },
		[
			Primitive.static_box(
				{
					layout: Primitive.Layout.{
						dir: Row,
						align: Center,
						grow: 1.0,
						layout_margin: Primitive.Edges.{ top: 6.0, right: 3.0, bottom: 7.0, left: 7.0 },
						pad: Primitive.Edges.{ top: 7.0, right: 8.0, bottom: 8.0, left: 8.0 },
					},
					paint: Primitive.Paint.{
						fill_token: "@subtle.transparent",
						hover_fill: "@subtle.secondary",
						pressed_fill: "@subtle.tertiary",
						radius: 4.0,
					},
					a11y: Primitive.A11y.{ role: Role(Button), live: Polite },
					input: Primitive.StaticInput.{
						focusable: FocusableS(can_zoom_out),
						capture_pointer: CaptureOnPress,
						on_click: OnClick(cfg.on_zoom_header),
					},
					extra_attrs: [
						Signals.attr_s("a11y-name", header_a11y_name),
						Signals.attr_presence("a11y-disabled", can_zoom_out.map(|ok| if (ok) Absent else Present("true"))),
						Signals.attr_presence("cursor", can_zoom_out.map(|ok| if (ok) Present("pointer") else Absent)),
					],
				},
				[
					Primitive.static_text(
						title,
						{
							style: Primitive.TextPaint.{ text_style: "body-strong", text_tone: "primary", wrap: NoWrap },
						},
					),
				],
			),
			hosted_glyph_button_view({
				glyph: "\u(EDDB)",
				glyph_size: 8.0,
				glyph_color: "@text.tertiary",
				glyph_hover_color: "@text.primary",
				glyph_pressed_color: "@text.secondary",
				name: "Previous",
				enabled: nav.map(|n| n.previous),
				focusable: Bool.True,
				expanded: Signals.const(Unset),
				on_press: cfg.on_prev,
				on_a11y_action: NoHandler,
				layout: nav_layout(Primitive.Edges.{ top: 6.0, right: 3.0, bottom: 7.0, left: 3.0 }),
				radius: 4.0,
			}),
			hosted_glyph_button_view({
				glyph: "\u(EDDC)",
				glyph_size: 8.0,
				glyph_color: "@text.tertiary",
				glyph_hover_color: "@text.primary",
				glyph_pressed_color: "@text.secondary",
				name: "Next",
				enabled: nav.map(|n| n.next),
				focusable: Bool.True,
				expanded: Signals.const(Unset),
				on_press: cfg.on_next,
				on_a11y_action: NoHandler,
				layout: nav_layout(Primitive.Edges.{ top: 6.0, right: 7.0, bottom: 7.0, left: 3.0 }),
				radius: 4.0,
			}),
		],
	)
	divider = Primitive.static_box(
		{
			layout: Primitive.Layout.{ h: Px(1.0) },
			paint: Primitive.Paint.{ fill_token: "@menu.separator" },
		},
		[],
	)
	ordered_weekdays = FluentPickers.weekdays_from(cfg.first_day_of_week)
	weekdays = Primitive.static_box(
		{
			layout: Primitive.Layout.{ dir: Row, layout_margin: Primitive.Edges.{ top: 2.0, right: 2.0, left: 2.0 } },
			a11y: Primitive.A11y.{ role: Role(Group), name: "Days of the week" },
		},
		fresh_map_elems(
			ordered_weekdays,
			|weekday| Primitive.static_text_literal(
				FluentPickers.weekday_short(weekday),
				{
					layout: Primitive.Layout.{
						w: Px(40.0),
						h: Px(40.0),
						layout_margin: Primitive.edges_all(1.0),
						pad: Primitive.Edges.{ top: 12.0, bottom: 12.0 },
						shrink: 0.0,
					},
					style: Primitive.TextPaint.{ text_style: "caption", text_tone: "primary", font_weight: 600, align: Center, wrap: NoWrap },
					a11y: Primitive.A11y.{ name: FluentPickers.weekday_name(weekday) },
				},
			),
		),
	)
	grid_focused = cfg.state.map(|s| s.grid_focused)
	pick = cfg.on_pick
	is_disabled = cfg.is_date_disabled
	first_wd = cfg.first_day_of_week
	cell_reading = { state: cfg.state, value: cfg.value, today: cfg.today, bounds: cfg.bounds }.Signals.Signal
	cell = |index| hosted_day_cell_view(
		cell_reading.map(
			|r| FluentPickers.day_cell_model_with({
				view: r.state.view,
				first_day_of_week: first_wd,
				index,
				value: r.value,
				today: r.today,
				cursor: r.state.cursor,
				bounds: r.bounds,
				is_date_disabled: is_disabled,
			}),
		),
		pick(index),
		grid_focused,
	)
	week = |row| Primitive.static_box(
		{ layout: Primitive.Layout.{ dir: Row } },
		fresh_map_elems([0, 1, 2, 3, 4, 5, 6], |column| cell(row * 7 + column)),
	)
	day_grid_body = Primitive.static_box(
		{ layout: Primitive.Layout.{ dir: Column } },
		[
			weekdays,
			Primitive.static_box(
				{
					layout: Primitive.Layout.{ dir: Column, layout_margin: Primitive.edges_all(2.0) },
					a11y: Primitive.A11y.{ role: Role(ListBox), actions: [Focus] },
					input: Primitive.StaticInput.{
						focusable: Focusable,
						on_key_down: Handle(cfg.on_grid_key),
						on_focus_change: Handle(cfg.on_grid_focus),
					},
					reference: prefixed_ref(cfg.reference, "calendar"),
					extra_attrs: [
						Signals.attr_s("a11y-name", title),
						Signals.attr_s("a11y-description", cfg.state.map(|s| FluentPickers.date_long_name(s.cursor))),
					],
				},
				fresh_map_elems([0, 1, 2, 3, 4, 5], week),
			),
		],
	)

	pick_month = cfg.on_pick_month
	month_cell = |m| {
		is_active = view.map(|v| v.month == m)
		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Stack,
					align: Center,
					justify: Center,
					w: Px(68.0),
					h: Px(52.0),
					layout_margin: Primitive.edges_all(2.0),
					shrink: 0.0,
				},
				paint: Primitive.Paint.{
					fill_token: "@subtle.transparent",
					hover_fill: "@subtle.secondary",
					pressed_fill: "@subtle.tertiary",
					radius: 4.0,
					cursor: Pointer,
				},
				a11y: Primitive.A11y.{ role: Role(Button), name: FluentPickers.month_name(m) },
				input: Primitive.StaticInput.{
					focusable: Focusable,
					capture_pointer: CaptureOnPress,
					on_click: OnClick(pick_month(m)),
				},
				extra_attrs: [
					Signals.attr_presence("border-color", is_active.map(|a| if (a) Present("@accent.default") else Absent)),
					Signals.attr_presence("border-width", is_active.map(|a| if (a) Present("1") else Absent)),
				],
			},
			[
				Primitive.static_text_literal(
					FluentPickers.month_short_name(m),
					{ style: Primitive.TextPaint.{ text_style: "body", text_tone: "primary", align: Center, wrap: NoWrap } },
				),
			],
		)
	}
	month_grid_body = Primitive.static_box(
		{
			layout: Primitive.Layout.{ dir: Column, pad: Primitive.edges_all(6.0) },
			a11y: Primitive.A11y.{ role: Role(Group), name: "Months" },
		},
		fresh_map_elems(
			[[1.U8, 2, 3, 4], [5.U8, 6, 7, 8], [9.U8, 10, 11, 12]],
			|row| Primitive.static_box(
				{ layout: Primitive.Layout.{ dir: Row } },
				fresh_map_elems(row, month_cell),
			),
		),
	)

	pick_year = cfg.on_pick_year
	year_cell = |offset| {
		cell_year = view.map(|v| (FluentPickers.decade_start(v.year).to_u32() + offset).min(9999).to_u16_wrap())
		year_label = cell_year.map(|y| y.to_str())
		is_active = { view, cell_year }.Signals.Signal.map(|{ view: v, cell_year: cy }| v.year == cy)
		Primitive.static_box(
			{
				layout: Primitive.Layout.{
					dir: Stack,
					align: Center,
					justify: Center,
					w: Px(68.0),
					h: Px(52.0),
					layout_margin: Primitive.edges_all(2.0),
					shrink: 0.0,
				},
				paint: Primitive.Paint.{
					fill_token: "@subtle.transparent",
					hover_fill: "@subtle.secondary",
					pressed_fill: "@subtle.tertiary",
					radius: 4.0,
					cursor: Pointer,
				},
				a11y: Primitive.A11y.{ role: Role(Button) },
				input: Primitive.StaticInput.{
					focusable: Focusable,
					capture_pointer: CaptureOnPress,
					on_click: OnClick(pick_year(offset)),
				},
				extra_attrs: [
					Signals.attr_s("a11y-name", year_label),
					Signals.attr_presence("border-color", is_active.map(|a| if (a) Present("@accent.default") else Absent)),
					Signals.attr_presence("border-width", is_active.map(|a| if (a) Present("1") else Absent)),
				],
			},
			[
				Primitive.static_text(
					year_label,
					{ style: Primitive.TextPaint.{ text_style: "body", text_tone: "primary", align: Center, wrap: NoWrap, numerals: Tabular } },
				),
			],
		)
	}
	year_grid_body = Primitive.static_box(
		{
			layout: Primitive.Layout.{ dir: Column, pad: Primitive.edges_all(6.0) },
			a11y: Primitive.A11y.{ role: Role(Group), name: "Years" },
		},
		fresh_map_elems(
			[[0.U32, 1, 2, 3], [4.U32, 5, 6, 7], [8.U32, 9, 10, 11]],
			|row| Primitive.static_box(
				{ layout: Primitive.Layout.{ dir: Row } },
				fresh_map_elems(row, year_cell),
			),
		),
	)

	zoom_body = Signals.when(
		zoom.map(|z| z == DayGrid),
		|| day_grid_body,
		|| Signals.when(
			zoom.map(|z| z == MonthGrid),
			|| month_grid_body,
			|| year_grid_body,
		),
	)

	today_enabled = { today: cfg.today, bounds: cfg.bounds }.Signals.Signal.map(
		|{ today, bounds }| match today {
			NoDate => Bool.False
			Date(t) => FluentPickers.check_bounds(t, bounds).is_ok() and !is_disabled(t)
		},
	)
	clear_enabled = cfg.value.map(|v| v != NoDate)
	footer_btn = |text, enabled_sig, on_press| Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Stack,
				align: Center,
				justify: Center,
				pad: Primitive.Edges.{ top: 4.0, right: 10.0, bottom: 4.0, left: 10.0 },
				h: Px(28.0),
			},
			paint: Primitive.Paint.{
				fill_token: "@subtle.transparent",
				hover_fill: "@subtle.secondary",
				pressed_fill: "@subtle.tertiary",
				radius: 4.0,
			},
			a11y: Primitive.A11y.{ role: Role(Button), name: text },
			input: Primitive.StaticInput.{
				focusable: FocusableS(enabled_sig),
				capture_pointer: CaptureOnPress,
				on_click: OnClick(on_press),
			},
			extra_attrs: [
				Signals.attr_presence("a11y-disabled", enabled_sig.map(|en| if (en) Absent else Present("true"))),
				Signals.attr_presence("cursor", enabled_sig.map(|en| if (en) Present("pointer") else Absent)),
			],
		},
		[
			Primitive.static_text_literal(
				text,
				{
					style: Primitive.TextPaint.{ text_style: "caption", text_tone: "primary", disabled_color: "@text.disabled", wrap: NoWrap },
				},
			),
		],
	)
	footer_row = if cfg.show_today or cfg.show_clear {
		Primitive.static_box(
			{ layout: Primitive.Layout.{ dir: Column } },
			[
				divider,
				Primitive.static_box(
					{
						layout: Primitive.Layout.{
							dir: Row,
							justify: Between,
							align: Center,
							h: Px(36.0),
							pad: Primitive.Edges.{ top: 4.0, right: 8.0, bottom: 4.0, left: 8.0 },
						},
					},
					[
						if (cfg.show_today) footer_btn("Today", today_enabled, cfg.on_today) else empty_box({}),
						if (cfg.show_clear) footer_btn("Clear", clear_enabled, cfg.on_clear) else empty_box({}),
					],
				),
			],
		)
	} else {
		empty_box({})
	}

	Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Column,
				w: Px(300.0),
			},
			paint: Primitive.Paint.{
				fill_token: "@menu.fill",
				border_token: "@menu.border",
				border_width: Uniform(1.0),
				radius: 4.0,
				clip: Bool.True,
			},
			a11y: Primitive.A11y.{ role: Role(Group), name: "Calendar" },
		},
		[header, divider, zoom_body, footer_row],
	)
}

hosted_day_cell_view : Signal(ctx, FluentPickers.DayCellModel), HandlerOf(ctx, Signals.Click), Signal(ctx, Bool) -> Elem(ctx)
hosted_day_cell_view = |model, on_pick, grid_focused| {
	focus_visible = { focused: grid_focused, model }.Signals.Signal.map(|{ focused, model: m }| focused and m.cursor)
	ring_box = |inset, width, radius, token| Primitive.static_box(
		{
			layout: Primitive.Layout.{
				pos: Absolute,
				inset: Primitive.Insets.{ top: Px(inset), right: Px(inset), bottom: Px(inset), left: Px(inset) },
			},
			paint: Primitive.Paint.{ radius },
			extra_attrs: [
				Signals.attr_presence("border-color", focus_visible.map(|vis| if (vis) Present(token) else Absent)),
				Signals.attr_presence("border-width", focus_visible.map(|vis| if (vis) Present(width) else Absent)),
			],
		},
		[],
	)
	Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Stack,
				align: Center,
				justify: Center,
				w: Px(40.0),
				h: Px(40.0),
				layout_margin: Primitive.edges_all(1.0),
				shrink: 0.0,
			},
			paint: Primitive.Paint.{
				radius: 20.0,
				transitions: [{ prop: "fill", duration_ms: FluentTokens.control_faster_ms, ease: EaseOut }],
			},
			a11y: Primitive.A11y.{ role: Role(ListBoxOption) },
			input: Primitive.StaticInput.{
				capture_pointer: CaptureOnPress,
				on_click: OnClick(on_pick),
			},
			extra_attrs: [
				Signals.attr_presence("fill", model.map(|m| if (m.selectable and m.today) Present("@accent.default") else Absent)),
				Signals.attr_presence(
					"hover-fill",
					model.map(
						|m| if (!m.selectable) Absent else if (m.today) Present("@accent.secondary") else Present("@subtle.secondary"),
					),
				),
				Signals.attr_presence(
					"pressed-fill",
					model.map(
						|m| if (!m.selectable) Absent else if (m.today) Present("@accent.tertiary") else Present("@subtle.tertiary"),
					),
				),
				Signals.attr_presence(
					"border-color",
					model.map(|m| if (m.selectable and m.selected) Present("@accent.default") else Absent),
				),
				Signals.attr_presence(
					"hover-border-color",
					model.map(
						|m|
							if !m.selectable or m.today {
								Absent
							} else if m.selected {
								Present("@accent.secondary")
							} else {
								Present("@stroke.control.default")
							},
					),
				),
				Signals.attr_presence(
					"pressed-border-color",
					model.map(|m| if (!m.selectable or m.today) Absent else Present("@subtle.tertiary")),
				),
				Signals.attr_presence("border-width", model.map(|m| if (m.selectable and (!m.today or m.selected)) Present("1") else Absent)),
				Signals.attr_presence("cursor", model.map(|m| if (m.selectable) Present("pointer") else Absent)),
				Signals.attr_presence("a11y-name", model.map(|m| if (m.name.is_empty()) Absent else Present(m.name))),
				Signals.attr_presence("a11y-description", model.map(|m| if (m.blacked_out) Present("Unavailable") else Absent)),
				Signals.attr_s("a11y-selected", model.map(|m| bool_word(m.selected))),
				Signals.attr_presence("a11y-disabled", model.map(|m| if (m.selectable) Absent else Present("true"))),
				Signals.attr_presence("a11y-actions", model.map(|m| if (m.selectable) Present("click") else Absent)),
			],
		},
		[
			Primitive.static_box(
				{
					layout: Primitive.Layout.{ pos: Absolute, inset: Primitive.Insets.{ top: Px(1.0), right: Px(1.0), bottom: Px(1.0), left: Px(1.0) } },
					paint: Primitive.Paint.{ radius: 19.0 },
					extra_attrs: [
						Signals.attr_presence("border-color", model.map(|m| if (m.selectable and m.today and m.selected) Present("@text.on-accent") else Absent)),
						Signals.attr_presence("border-width", model.map(|m| if (m.selectable and m.today and m.selected) Present("2") else Absent)),
					],
				},
				[],
			),
			Primitive.static_text(
				model.map(|m| m.label),
				{
					style: Primitive.TextPaint.{
						text_style: "body",
						text_tone: "primary",
						align: Center,
						wrap: NoWrap,
					},
					extra_attrs: [
						Signals.attr_s(
							"color",
							model.map(
								|m|
									if !m.selectable {
										"@text.disabled"
									} else if m.today {
										"@text.on-accent"
									} else if m.selected {
										"@text.accent"
									} else if m.overflow == InMonth {
										"@text.primary"
									} else {
										"@text.secondary"
									},
							),
						),
						Signals.attr_presence(
							"hover-color",
							model.map(|m| if (!m.selectable or m.today or m.selected) Absent else Present("@text.primary")),
						),
						Signals.attr_presence(
							"pressed-color",
							model.map(|m| if (!m.selectable or m.today or m.selected) Absent else Present("@text.secondary")),
						),
					],
				},
			),
			Signals.when(
				model.map(|m| m.blacked_out),
				|| Primitive.static_shape({
					layout: Primitive.Layout.{ w: Px(18.0), h: Px(18.0) },
					shape: Primitive.ShapePaint.{
						kind: Path("M 2 16 L 16 2"),
						stroke_token: "@control.strong.default",
						stroke_width: 1.0,
					},
					a11y: Primitive.A11y.{ hidden: Bool.True },
					input: Primitive.StaticInput.{ pick: Pick(NotPickable) },
				}),
				|| empty_box({}),
			),
			ring_box(-3.0, "2", 23.0, "@stroke.focus.outer"),
			ring_box(-1.0, "1", 21.0, "@stroke.focus.inner"),
		],
	)
}

hosted_time_picker_view : Signal(ctx, FluentPickers.TimeSelection), FluentPickers.TimePickerProps(ctx) -> Elem(ctx)
hosted_time_picker_view = |value, props| Signals.state(
	initial_time_local,
	|local| {
		increment = props.minute_increment
		sec_inc = props.second_increment
		prec = props.precision
		clock = { increment, second_increment: sec_inc, precision: prec, use_24_hour: props.use_24_hour }
		value_l = value.lift()
		label_l = props.label.lift()
		enabled_l = props.enabled.lift()
		on_change_l = props.on_change.lift()
		state = local.signal()
		reading = { state, value: value_l, enabled: enabled_l }.Signals.Signal

		invalid = { state, value: value_l }.Signals.Signal.map(|{ state: s, value: current }| active_time_error(s, current) != Valid)
		open = { state, enabled: enabled_l }.Signals.Signal.map(|{ state: s, enabled }| s.open and enabled)
		display = { state, value: value_l }.Signals.Signal.map(
			|{ state: s, value: current }| match (active_time_draft(s, current), current) {
				(Dirty(text), _) => text
				(Clean, NoTime) => ""
				(Clean, Time(time)) => FluentPickers.format_time_display_with(time, props.use_24_hour, prec)
			},
		)
		message = { state, value: value_l }.Signals.Signal.map(
			|{ state: s, value: current }| match active_time_error(s, current) {
				Valid => ""
				Invalid(err) => FluentPickers.time_error_message(err)
			},
		)
		error_announce = { state, value: value_l, label: label_l, message }.Signals.Signal.map(
			|{ state: s, value: current, label, message: msg }| time_error_announce(s, current, label, msg),
		)

		commit_sel = |r| match FluentPickers.resolve_time_draft_with(active_time_draft(r.state, r.value), increment, sec_inc, prec) {
			Commit(selection) => selection
			Unchanged | Reject(_) => r.value
		}
		commit_st = |s, r, force| match FluentPickers.resolve_time_draft_with(active_time_draft(s, r.value), increment, sec_inc, prec) {
			Unchanged | Commit(_) => { ..s, draft: Clean, error: Valid }
			Reject(err) => {
				next_seq = if (force or active_time_error(s, r.value) != Invalid(err)) s.error_seq + 1 else s.error_seq
				{ ..s, error: Invalid(err), error_seq: next_seq }
			}
		}

		on_input = local.set_value_by(value_l, |s, current, text| { ..s, draft: Dirty(text), draft_base: current, error: Valid })
		on_key =
			on_change_l
				.from_payload_by(
					reading,
					|r, ev| match ev {
						Ok(key) if FluentPickers.field_key_action(key) == Commit => commit_sel(r)
						_ => r.value
					},
				)
				.also(
					local.set_value_by(
						reading,
						|s, r, ev| match ev {
							Err(_) => s
							Ok(key) =>
								match FluentPickers.field_key_action(key) {
									Commit => commit_st(s, r, Bool.True)
									Revert => { ..s, draft: Clean, error: Valid, open: Bool.False }
									OpenPicker => if (r.enabled) open_time_panel(s, r, increment) else s
									Ignored => s
								}
						},
					),
				)
		on_focus =
			on_change_l
				.from_payload_by(reading, |r, focused| if (focused) r.value else commit_sel(r))
				.also(
					local.set_value_by(
						reading,
						|s, r, focused|
							if focused {
								{ ..s, focused }
							} else {
								committed = commit_st(s, r, Bool.False)
								{ ..committed, focused }
							},
					),
				)
		on_toggle = local.set_value_by(reading, |s, r, _| toggle_time_state(s, r, increment))
		on_toggle_a11y = local.set_value_by(reading, |s, r, ev| time_toggle_a11y_state(s, r, ev, increment))
		on_step = |column, steps| local.set_value(|s, _| when_action(s, column, Step(steps), clock))
		on_column_key = |column|
			on_change_l
				.from_payload_by(reading, column_key_selection)
				.also(local.set_value(|s, ev| column_key_state(s, column, ev, clock)))
		on_accept =
			on_change_l
				.from_payload_by(state, |s, _| Time(s.pending))
				.also(local.update(|s| { ..s, open: Bool.False, draft: Clean, error: Valid }))
		on_dismiss_click = local.update(|s| { ..s, open: Bool.False })
		on_dismiss_flyout = local.update(|s| { ..s, open: Bool.False })

		Primitive.static_box(
			{
				layout: Primitive.Layout.{ dir: Column, w: Pct(100.0) },
				a11y: Primitive.A11y.{ role: Role(Group) },
				extra_attrs: [
					Signals.attr("spec-kind", "time-picker"),
					Signals.attr_s("spec-value", value_l.map(FluentPickers.format_time_selection)),
					Signals.attr_s("spec-invalid", invalid.map(bool_word)),
					Signals.attr_presence("a11y-name", label_l.map(|name| if (name.is_empty()) Absent else Present(name))),
					Signals.attr_presence("a11y-disabled", enabled_l.map(|en| if (en) Absent else Present("true"))),
					Signals.attr_presence("a11y-invalid", invalid.map(|bad| if (bad) Present("true") else Absent)),
				].concat(facts_attrs(props.on_system_facts)),
			},
			[
				hosted_label_view(label_l, enabled_l),
				hosted_picker_field_view({
					display,
					placeholder: props.placeholder,
					label: label_l,
					enabled: enabled_l,
					invalid,
					focused: state.map(|s| s.focused),
					open,
					on_input,
					on_key,
					on_focus,
					on_toggle,
					on_toggle_a11y,
					glyph: "\u(E823)",
					toggle_name: "Choose time",
					reference: props.reference,
				}),
				hosted_error_view(invalid, message, label_l, error_announce),
				FluentOverlays.hosted_flyout(
					{
						open,
						on_dismiss: on_dismiss_flyout,
						label: Signals.const("Time"),
						placement: BottomStart,
					},
					hosted_time_panel_view({
						pending: state.map(|s| s.pending),
						clock,
						on_step,
						on_column_key,
						on_accept,
						on_dismiss: on_dismiss_click,
						reference: props.reference,
					}),
				),
				focus_site(open, props.reference, "hour"),
			],
		)
	},
)

hosted_time_panel_view : {
	pending : Signal(ctx, FluentPickers.CivilTime),
	clock : ClockConfig,
	on_step : FluentPickers.TimeColumn, I64 -> HandlerOf(ctx, Signals.Click),
	on_column_key : FluentPickers.TimeColumn -> HandlerOf(ctx, Try(Primitive.KeyEvent, Primitive.KeyDecodeError)),
	on_accept : HandlerOf(ctx, Signals.Click),
	on_dismiss : HandlerOf(ctx, Signals.Click),
	reference : Str,
} -> Elem(ctx)
hosted_time_panel_view = |cfg| {
	columns = match (cfg.clock.precision, cfg.clock.use_24_hour) {
		(Minutes, Bool.True) => [HourColumn, MinuteColumn]
		(Minutes, Bool.False) => [HourColumn, MinuteColumn, PeriodColumn]
		(Seconds, Bool.True) => [HourColumn, MinuteColumn, SecondColumn]
		(Seconds, Bool.False) => [HourColumn, MinuteColumn, SecondColumn, PeriodColumn]
	}
	step = cfg.on_step
	column_key = cfg.on_column_key
	vertical_divider = |{}| Primitive.static_box(
		{
			layout: Primitive.Layout.{ w: Px(1.0), shrink: 0.0 },
			paint: Primitive.Paint.{ fill_token: "@menu.separator" },
		},
		[],
	)
	column_elems = fresh_map_elems(
		columns,
		|column| hosted_time_column_view({
			column,
			items: cfg.pending.map(|time| FluentPickers.column_items_with(time, column, cfg.clock.increment, cfg.clock.second_increment, cfg.clock.use_24_hour)),
			on_previous: step(column, -1),
			on_next: step(column, 1),
			on_key: column_key(column),
			reference: prefixed_ref(cfg.reference, time_column_ref(column)),
		}),
	)
	var $with_dividers = []
	for elem in column_elems {
		$with_dividers = if ($with_dividers.is_empty()) [elem] else $with_dividers.append(vertical_divider({})).append(elem)
	}
	with_dividers = $with_dividers
	command_layout = |margin| Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		grow: 1.0,
		pad: Primitive.edges_all(4.0),
		layout_margin: margin,
	}
	commands = Primitive.static_box(
		{ layout: Primitive.Layout.{ dir: Row, h: Px(40.0) } },
		[
			hosted_glyph_button_view({
				glyph: "\u(E8FB)",
				glyph_size: 16.0,
				glyph_color: "@text.primary",
				glyph_hover_color: "@text.primary",
				glyph_pressed_color: "@text.secondary",
				name: "Accept",
				enabled: Signals.const(Bool.True),
				focusable: Bool.True,
				expanded: Signals.const(Unset),
				on_press: cfg.on_accept,
				on_a11y_action: NoHandler,
				layout: command_layout(Primitive.Edges.{ top: 4.0, right: 2.0, bottom: 4.0, left: 4.0 }),
				radius: 4.0,
			}),
			hosted_glyph_button_view({
				glyph: "\u(E711)",
				glyph_size: 16.0,
				glyph_color: "@text.primary",
				glyph_hover_color: "@text.primary",
				glyph_pressed_color: "@text.secondary",
				name: "Dismiss",
				enabled: Signals.const(Bool.True),
				focusable: Bool.True,
				expanded: Signals.const(Unset),
				on_press: cfg.on_dismiss,
				on_a11y_action: NoHandler,
				layout: command_layout(Primitive.Edges.{ top: 4.0, right: 4.0, bottom: 4.0, left: 2.0 }),
				radius: 4.0,
			}),
		],
	)
	Primitive.static_box(
		{
			layout: Primitive.Layout.{
				dir: Column,
				w: Pct(100.0),
				min_w: Px(242.0),
				max_w: Px(456.0),
				layout_margin: Primitive.Edges.{ top: 4.0 },
			},
			paint: Primitive.Paint.{
				fill_token: "@menu.fill",
				border_token: "@menu.border",
				border_width: Uniform(1.0),
				radius: 4.0,
				clip: Bool.True,
			},
			a11y: Primitive.A11y.{ role: Role(Group), name: "Time" },
		},
		[
			Primitive.static_box({ layout: Primitive.Layout.{ dir: Row } }, with_dividers),
			Primitive.static_box({ layout: Primitive.Layout.{ h: Px(1.0) }, paint: Primitive.Paint.{ fill_token: "@menu.separator" } }, []),
			commands,
		],
	)
}

hosted_time_column_view : {
	column : FluentPickers.TimeColumn,
	items : Signal(ctx, FluentPickers.ColumnItems),
	on_previous : HandlerOf(ctx, Signals.Click),
	on_next : HandlerOf(ctx, Signals.Click),
	on_key : HandlerOf(ctx, Try(Primitive.KeyEvent, Primitive.KeyDecodeError)),
	reference : Str,
} -> Elem(ctx)
hosted_time_column_view = |cfg| Signals.state(
	{ hovered: Bool.False, focused: Bool.False },
	|local| {
		items = cfg.items.lift()
		on_previous = cfg.on_previous.lift()
		on_next = cfg.on_next.lift()
		on_hover = local.set_value(|s, hovered| { ..s, hovered })
		on_focus = local.set_value(|s, focused| { ..s, focused })
		arrow_opacity = local.signal().map(|s| if (s.hovered) "1" else "0")
		arrow = |glyph, name, handler| Primitive.static_box(
			{
				layout: Primitive.Layout.{ dir: Column },
				extra_attrs: [Signals.attr_s("opacity", arrow_opacity)],
			},
			[
				hosted_glyph_button_view({
					glyph,
					glyph_size: 8.0,
					glyph_color: "@text.tertiary",
					glyph_hover_color: "@text.primary",
					glyph_pressed_color: "@text.secondary",
					name,
					enabled: Signals.const(Bool.True),
					focusable: Bool.False,
					expanded: Signals.const(Unset),
					on_press: handler,
					on_a11y_action: NoHandler,
					layout: Primitive.Layout.{ dir: Stack, align: Center, justify: Center, h: Px(34.0) },
					radius: 0.0,
				}),
			],
		)
		name = time_column_name(cfg.column)
		Primitive.static_box(
			{
				layout: Primitive.Layout.{ dir: Column, grow: 1.0, shrink: 1.0, w: Px(0.0) },
				a11y: Primitive.A11y.{ role: Role(ListBox), name, actions: [Focus] },
				input: Primitive.StaticInput.{
					focusable: Focusable,
					on_hover_change: Handle(on_hover),
					on_focus_change: Handle(on_focus),
					on_key_down: Handle(cfg.on_key.lift()),
				},
				reference: cfg.reference,
				extra_attrs: [Signals.attr_s("a11y-value-text", items.map(|i| i.current))],
			},
			[
				arrow("\u(EDDB)", "Previous ${name}", on_previous),
				hosted_spinner_item_view(items.map(|i| i.previous), Press(on_previous), Signals.const(Bool.False)),
				hosted_spinner_item_view(items.map(|i| i.current), Highlight, local.signal().map(|s| s.focused)),
				hosted_spinner_item_view(items.map(|i| i.next), Press(on_next), Signals.const(Bool.False)),
				arrow("\u(EDDC)", "Next ${name}", on_next),
			],
		)
	},
)

hosted_spinner_item_view : Signal(ctx, Str), [Highlight, Press(HandlerOf(ctx, Signals.Click))], Signal(ctx, Bool) -> Elem(ctx)
hosted_spinner_item_view = |text, role, focused| {
	item_layout = Primitive.Layout.{
		dir: Stack,
		align: Center,
		justify: Center,
		h: Px(40.0),
		layout_margin: Primitive.Edges.{ top: 2.0, right: 4.0, bottom: 2.0, left: 4.0 },
		pad: Primitive.Edges.{ top: 3.0, bottom: 6.0 },
	}
	match role {
		Highlight => Primitive.static_box(
			{
				layout: item_layout,
				paint: Primitive.Paint.{
					fill_token: "@accent.default",
					radius: 4.0,
				},
				a11y: Primitive.A11y.{
					role: Role(ListBoxOption),
					selected: Selected(Bool.True),
				},
				extra_attrs: [
					Signals.attr_presence("border-color", focused.map(|has_focus| if (has_focus) Present("@stroke.focus.outer") else Absent)),
					Signals.attr_presence("border-width", focused.map(|has_focus| if (has_focus) Present("2") else Absent)),
					Signals.attr_presence("a11y-name", text.map(|label| if (label.is_empty()) Absent else Present(label))),
				],
			},
			[
				Primitive.static_text(
					text,
					{
						style: Primitive.TextPaint.{
							text_style: "body",
							text_tone: "on-accent",
							align: Center,
							wrap: NoWrap,
						},
					},
				),
			],
		)
		Press(handler) => Primitive.static_box(
			{
				layout: item_layout,
				paint: Primitive.Paint.{
					fill_token: "@subtle.transparent",
					radius: 4.0,
					transitions: [{ prop: "fill", duration_ms: FluentTokens.control_faster_ms, ease: EaseOut }],
				},
				a11y: Primitive.A11y.{
					role: Role(ListBoxOption),
					selected: Selected(Bool.False),
				},
				input: Primitive.StaticInput.{
					capture_pointer: CaptureOnPress,
					on_click: OnClick(handler),
				},
				extra_attrs: [
					Signals.attr_presence("hover-fill", text.map(|label| if (label.is_empty()) Absent else Present("@subtle.secondary"))),
					Signals.attr_presence("pressed-fill", text.map(|label| if (label.is_empty()) Absent else Present("@subtle.tertiary"))),
					Signals.attr_presence("a11y-name", text.map(|label| if (label.is_empty()) Absent else Present(label))),
					Signals.attr_presence("a11y-actions", text.map(|label| if (label.is_empty()) Absent else Present("click"))),
				],
			},
			[
				Primitive.static_text(
					text,
					{
						style: Primitive.TextPaint.{
							text_style: "body",
							text_tone: "primary",
							pressed_color: "@text.secondary",
							align: Center,
							wrap: NoWrap,
						},
					},
				),
			],
		)
	}
}

## Leap-year rule and month lengths: 2000 and 2024 leap, 1900 and 2023 common.
expect {
	FluentPickers.is_leap_year(2000)
		and !FluentPickers.is_leap_year(1900)
		and FluentPickers.is_leap_year(2024)
		and !FluentPickers.is_leap_year(2023)
		and FluentPickers.days_in_month(2000, 2) == 29
		and FluentPickers.days_in_month(1900, 2) == 28
		and FluentPickers.days_in_month(2024, 2) == 29
		and FluentPickers.days_in_month(2023, 2) == 28
		and FluentPickers.days_in_month(2026, 4) == 30
		and FluentPickers.days_in_month(2026, 12) == 31
		and FluentPickers.days_in_month(2026, 0) == 0
		and FluentPickers.days_in_month(2026, 13) == 0
}

## Date parsing accepts the full supported range and rejects invalid calendar dates.
expect {
	iso = |text| FluentPickers.parse_date(text).map_ok(|date| date.to_iso())
	iso("2000-02-29") == Ok("2000-02-29")
		and iso("2024-02-29") == Ok("2024-02-29")
		and iso("1900-02-29") == Err(InvalidCalendarDate)
		and iso("2023-02-29") == Err(InvalidCalendarDate)
		and iso("1753-01-01") == Ok("1753-01-01")
		and iso("9999-12-31") == Ok("9999-12-31")
		and iso("1752-12-31") == Err(YearOutOfRange)
		and iso("10000-01-01") == Err(YearOutOfRange)
		and iso("0999-01-01") == Err(YearOutOfRange)
		and iso("") == Err(Empty)
		and iso("   ") == Err(Empty)
		and iso(" 2026-12-09 ") == Ok("2026-12-09")
		and iso("2026-1-5") == Ok("2026-01-05")
		and iso("2026-13-01") == Err(InvalidCalendarDate)
		and iso("2026-00-10") == Err(InvalidCalendarDate)
		and iso("2026-04-31") == Err(InvalidCalendarDate)
		and iso("2026/12/09") == Err(BadFormat)
		and iso("2026-001-05") == Err(BadFormat)
		and iso("2026-12-xx") == Err(BadFormat)
		and iso("+2026-12-09") == Err(BadFormat)
		and iso("2026-12-09-01") == Err(BadFormat)
}

## `CivilDate.from_parts` and formatting mirror `Ui.CivilDate`.
expect {
	FluentPickers.CivilDate.from_parts({ year: 1752, month: 12, day: 31 }) == Err(YearOutOfRange)
		and FluentPickers.CivilDate.from_parts({ year: 10000, month: 1, day: 1 }) == Err(YearOutOfRange)
		and FluentPickers.CivilDate.from_parts({ year: 2026, month: 4, day: 31 }) == Err(InvalidCalendarDate)
		and FluentPickers.CivilDate.from_parts({ year: 2026, month: 0, day: 1 }) == Err(InvalidCalendarDate)
		and FluentPickers.CivilDate.from_parts({ year: 2026, month: 3, day: 7 }).map_ok(|d| d.to_iso()) == Ok("2026-03-07")
		and FluentPickers.CivilDate.from_parts({ year: 2026, month: 3, day: 7 }).map_ok(|d| d.parts()) == Ok({ year: 2026, month: 3, day: 7 })
		and FluentPickers.format_date_selection(NoDate) == ""
		and FluentPickers.format_date_selection(Date(FluentPickers.earliest_date)) == "1753-01-01"
		and FluentPickers.format_date_selection(Date(FluentPickers.latest_date)) == "9999-12-31"
}

## Min / max bounds validate, clamp, and turn committed text into structured errors.
expect {
	date = |y, m, d| FluentPickers.CivilDate.{ year: y, month: m, day: d }
	bounds = FluentPickers.date_bounds(Limit(date(2026, 1, 10)), Limit(date(2026, 3, 20)))
	unbounded = FluentPickers.date_bounds(NoLimit, NoLimit)
	collapsed = FluentPickers.date_bounds(Limit(date(2026, 5, 1)), Limit(date(2026, 4, 1)))
	bounds == { min: date(2026, 1, 10), max: date(2026, 3, 20) }
		and unbounded == { min: FluentPickers.earliest_date, max: FluentPickers.latest_date }
		and collapsed == { min: date(2026, 5, 1), max: date(2026, 5, 1) }
		and FluentPickers.check_bounds(date(2026, 1, 9), bounds) == Err(BeforeMin)
		and FluentPickers.check_bounds(date(2026, 3, 21), bounds) == Err(AfterMax)
		and FluentPickers.check_bounds(date(2026, 1, 10), bounds) == Ok(date(2026, 1, 10))
		and FluentPickers.check_bounds(date(2026, 3, 20), bounds) == Ok(date(2026, 3, 20))
		and FluentPickers.clamp_date(date(2025, 12, 31), bounds) == date(2026, 1, 10)
		and FluentPickers.clamp_date(date(2027, 1, 1), bounds) == date(2026, 3, 20)
		and FluentPickers.clamp_date(date(2026, 2, 14), bounds) == date(2026, 2, 14)
		and FluentPickers.commit_date_text("", bounds) == Ok(NoDate)
		and FluentPickers.commit_date_text("2026-02-14", bounds) == Ok(Date(date(2026, 2, 14)))
		and FluentPickers.commit_date_text("2026-01-09", bounds) == Err(BeforeMin)
		and FluentPickers.commit_date_text("2026-03-21", bounds) == Err(AfterMax)
		and FluentPickers.commit_date_text("1900-02-29", unbounded) == Err(InvalidCalendarDate)
		and FluentPickers.commit_date_text("nope", unbounded) == Err(BadFormat)
		and FluentPickers.commit_date_text("1700-01-01", unbounded) == Err(YearOutOfRange)
		and FluentPickers.resolve_date_draft(Clean, unbounded) == Unchanged
		and FluentPickers.resolve_date_draft(Dirty("2000-02-29"), unbounded) == Commit(Date(date(2000, 2, 29)))
		and FluentPickers.resolve_date_draft(Dirty(""), unbounded) == Commit(NoDate)
		and FluentPickers.resolve_date_draft(Dirty("1900-02-29"), unbounded) == Reject(InvalidCalendarDate)
		and FluentPickers.date_error_message(BeforeMin, bounds) == "Choose a date on or after 2026-01-10."
		and FluentPickers.date_error_message(AfterMax, bounds) == "Choose a date on or before 2026-03-20."
}

## Day arithmetic, weekdays, and ordinal round trips across the supported range.
expect {
	date = |y, m, d| FluentPickers.CivilDate.{ year: y, month: m, day: d }
	FluentPickers.date_to_days(date(1970, 1, 1)) == 0
		and FluentPickers.date_from_days(0) == Ok(date(1970, 1, 1))
		and FluentPickers.date_from_days(FluentPickers.date_to_days(date(1753, 1, 1))) == Ok(date(1753, 1, 1))
		and FluentPickers.date_from_days(FluentPickers.date_to_days(date(9999, 12, 31))) == Ok(date(9999, 12, 31))
		and FluentPickers.date_from_days(FluentPickers.date_to_days(date(2000, 2, 29))) == Ok(date(2000, 2, 29))
		and FluentPickers.day_of_week(date(1970, 1, 1)) == Thursday
		and FluentPickers.day_of_week(date(1753, 1, 1)) == Monday
		and FluentPickers.day_of_week(date(2000, 1, 1)) == Saturday
		and FluentPickers.day_of_week(date(2026, 12, 9)) == Wednesday
		and FluentPickers.day_of_week(date(9999, 12, 31)) == Friday
		and FluentPickers.add_days(date(2026, 12, 31), 1) == Ok(date(2027, 1, 1))
		and FluentPickers.add_days(date(2027, 1, 1), -1) == Ok(date(2026, 12, 31))
		and FluentPickers.add_days(date(2024, 2, 28), 1) == Ok(date(2024, 2, 29))
		and FluentPickers.add_days(date(2023, 2, 28), 1) == Ok(date(2023, 3, 1))
		and FluentPickers.add_days(date(1753, 1, 1), -1) == Err(YearOutOfRange)
		and FluentPickers.add_days(date(9999, 12, 31), 1) == Err(YearOutOfRange)
		and FluentPickers.date_long_name(date(2026, 12, 9)) == "Wednesday, December 9, 2026"
}

## Month stepping clamps the day and crosses year boundaries in both directions.
expect {
	date = |y, m, d| FluentPickers.CivilDate.{ year: y, month: m, day: d }
	FluentPickers.add_months(date(2024, 1, 31), 1) == Ok(date(2024, 2, 29))
		and FluentPickers.add_months(date(2023, 1, 31), 1) == Ok(date(2023, 2, 28))
		and FluentPickers.add_months(date(2026, 12, 15), 1) == Ok(date(2027, 1, 15))
		and FluentPickers.add_months(date(2027, 1, 15), -1) == Ok(date(2026, 12, 15))
		and FluentPickers.add_months(date(2027, 1, 15), -13) == Ok(date(2025, 12, 15))
		and FluentPickers.add_months(date(2026, 3, 31), 25) == Ok(date(2028, 4, 30))
		and FluentPickers.add_months(date(1753, 1, 1), -1) == Err(YearOutOfRange)
		and FluentPickers.add_months(date(9999, 12, 1), 1) == Err(YearOutOfRange)
		and FluentPickers.step_month({ year: 2026, month: 12 }, 1) == Ok({ year: 2027, month: 1 })
		and FluentPickers.step_month({ year: 2027, month: 1 }, -1) == Ok({ year: 2026, month: 12 })
		and FluentPickers.step_month({ year: 2026, month: 6 }, -18) == Ok({ year: 2024, month: 12 })
		and FluentPickers.step_month({ year: 9999, month: 12 }, 1) == Err(YearOutOfRange)
		and FluentPickers.step_month({ year: 1753, month: 1 }, -1) == Err(YearOutOfRange)
		and FluentPickers.compare_months({ year: 2026, month: 12 }, { year: 2027, month: 1 }) == Lt
		and FluentPickers.compare_months({ year: 2027, month: 1 }, { year: 2027, month: 1 }) == Eq
		and FluentPickers.compare_dates(date(2027, 1, 2), date(2027, 1, 1)) == Gt
}

## The 6×7 month grid has 42 Sunday-first cells with leading and trailing overflow.
expect {
	december = FluentPickers.calendar_month_grid(2026, 12)
	count = |cells, overflow| cells.keep_if(|cell| cell.overflow == overflow).len()
	february = FluentPickers.calendar_month_grid(2026, 2)
	january_1753 = FluentPickers.calendar_month_grid(1753, 1)
	december_9999 = FluentPickers.calendar_month_grid(9999, 12)
	leap_february = FluentPickers.calendar_month_grid(2024, 2)
	december.len() == 42
		and december.first() == Ok({ year: 2026, month: 11, day: 29, overflow: Leading })
		and december.get(2) == Ok({ year: 2026, month: 12, day: 1, overflow: InMonth })
		and december.get(32) == Ok({ year: 2026, month: 12, day: 31, overflow: InMonth })
		and december.get(33) == Ok({ year: 2027, month: 1, day: 1, overflow: Trailing })
		and december.last() == Ok({ year: 2027, month: 1, day: 9, overflow: Trailing })
		and count(december, Leading) == 2
		and count(december, InMonth) == 31
		and count(december, Trailing) == 9
		and february.first() == Ok({ year: 2026, month: 2, day: 1, overflow: InMonth })
		and count(february, Leading) == 0
		and count(february, InMonth) == 28
		and count(february, Trailing) == 14
		and count(leap_february, InMonth) == 29
		and january_1753.first() == Ok({ year: 1752, month: 12, day: 31, overflow: Leading })
		and december_9999.last() == Ok({ year: 10000, month: 1, day: 8, overflow: Trailing })
}

## Calendar cells resolve selection, today, cursor, and out-of-range state.
expect {
	date = |y, m, d| FluentPickers.CivilDate.{ year: y, month: m, day: d }
	bounds = FluentPickers.date_bounds(Limit(date(2026, 12, 3)), NoLimit)
	model = |index| FluentPickers.day_cell_model({
		view: { year: 2026, month: 12 },
		index,
		value: Date(date(2026, 12, 9)),
		today: Date(date(2026, 12, 10)),
		cursor: date(2026, 12, 9),
		bounds,
	})
	selected = model(10)
	today = model(11)
	before_min = model(3)
	edge = FluentPickers.day_cell_model({
		view: { year: 1753, month: 1 },
		index: 0,
		value: NoDate,
		today: NoDate,
		cursor: FluentPickers.earliest_date,
		bounds: FluentPickers.date_bounds(NoLimit, NoLimit),
	})
	selected.label == "9"
		and selected.name == "Wednesday, December 9, 2026"
		and selected.selected
		and selected.cursor
		and !selected.today
		and selected.selectable
		and today.today
		and !today.selected
		and !before_min.selectable
		and before_min.label == "2"
		and !edge.selectable
		and edge.label == "31"
		and FluentPickers.grid_cell_date({ year: 2026, month: 12 }, 10, bounds) == Ok(date(2026, 12, 9))
		and FluentPickers.grid_cell_date({ year: 2026, month: 12 }, 3, bounds) == Err(NotSelectable)
		and FluentPickers.calendar_anchor(Clean, NoDate, NoDate, bounds) == date(2026, 12, 3)
		and FluentPickers.calendar_anchor(Dirty("2027-05-06"), Date(date(2026, 12, 9)), NoDate, bounds) == date(2027, 5, 6)
		and FluentPickers.calendar_anchor(Dirty("garbage"), NoDate, Date(date(2026, 12, 25)), bounds) == date(2026, 12, 25)
}

## Calendar keyboard navigation moves by day, week, and month, clamped to the bounds.
expect {
	date = |y, m, d| FluentPickers.CivilDate.{ year: y, month: m, day: d }
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	open = FluentPickers.date_bounds(NoLimit, NoLimit)
	tight = FluentPickers.date_bounds(Limit(date(2026, 12, 5)), Limit(date(2026, 12, 20)))
	act = |cursor, k, bounds| FluentPickers.calendar_key_action(cursor, key(k), bounds)
	act(date(2026, 12, 31), "ArrowRight", open) == MoveTo(date(2027, 1, 1))
		and act(date(2027, 1, 1), "ArrowLeft", open) == MoveTo(date(2026, 12, 31))
		and act(date(2026, 12, 9), "ArrowUp", open) == MoveTo(date(2026, 12, 2))
		and act(date(2026, 12, 9), "ArrowDown", open) == MoveTo(date(2026, 12, 16))
		and act(date(2024, 1, 31), "PageDown", open) == MoveTo(date(2024, 2, 29))
		and act(date(2026, 1, 15), "PageUp", open) == MoveTo(date(2025, 12, 15))
		and act(date(2026, 12, 9), "Home", open) == MoveTo(date(2026, 12, 1))
		and act(date(2026, 2, 9), "End", open) == MoveTo(date(2026, 2, 28))
		and act(date(2026, 12, 6), "ArrowUp", tight) == MoveTo(date(2026, 12, 5))
		and act(date(2026, 12, 18), "PageDown", tight) == MoveTo(date(2026, 12, 20))
		and act(date(2026, 12, 9), "Home", tight) == MoveTo(date(2026, 12, 5))
		and act(date(1753, 1, 1), "ArrowLeft", open) == MoveTo(date(1753, 1, 1))
		and act(date(9999, 12, 31), "PageDown", open) == MoveTo(date(9999, 12, 31))
		and act(date(2026, 12, 9), "Enter", open) == Choose(date(2026, 12, 9))
		and act(date(2026, 12, 9), "Space", open) == Choose(date(2026, 12, 9))
		and act(date(2026, 12, 9), "Escape", open) == Dismiss
		and act(date(2026, 12, 9), "Tab", open) == Ignored
		and FluentPickers.calendar_key_action(date(2026, 12, 9), Primitive.KeyEvent.{ key: "ArrowRight", mods: Primitive.KeyMods.{ ctrl: Bool.True } }, open) == Ignored
}

## Field keys: Enter commits, Escape reverts, Alt+Down / Alt+Up open the picker.
expect {
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	alt = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{ alt: Bool.True } }
	FluentPickers.field_key_action(key("Enter")) == Commit
		and FluentPickers.field_key_action(key("Escape")) == Revert
		and FluentPickers.field_key_action(alt("ArrowDown")) == OpenPicker
		and FluentPickers.field_key_action(alt("ArrowUp")) == OpenPicker
		and FluentPickers.field_key_action(key("ArrowDown")) == Ignored
		and FluentPickers.field_key_action(alt("Enter")) == Ignored
		and FluentPickers.field_key_action(Primitive.KeyEvent.{ key: "Enter", mods: Primitive.KeyMods.{ ctrl: Bool.True } }) == Ignored
}

## Time parsing covers 24-hour, 12-hour, midnight, noon, seconds, and invalid input.
expect {
	iso = |text| FluentPickers.parse_time(text).map_ok(|time| time.to_iso())
	iso("00:00") == Ok("00:00")
		and iso("23:59") == Ok("23:59")
		and iso("9:15") == Ok("09:15")
		and iso("12:30:59") == Ok("12:30:59")
		and iso("12:30:00") == Ok("12:30")
		and iso("24:00") == Err(HourOutOfRange)
		and iso("24:01") == Err(HourOutOfRange)
		and iso("25:00") == Err(HourOutOfRange)
		and iso("12:60") == Err(MinuteOutOfRange)
		and iso("12:30:60") == Err(SecondOutOfRange)
		and iso("12:00 AM") == Ok("00:00")
		and iso("12:00 PM") == Ok("12:00")
		and iso("12:15am") == Ok("00:15")
		and iso("1:05 pm") == Ok("13:05")
		and iso("11:59 PM") == Ok("23:59")
		and iso("13:00 PM") == Err(HourOutOfRange)
		and iso("0:30 AM") == Err(HourOutOfRange)
		and iso("") == Err(Empty)
		and iso("noon") == Err(BadFormat)
		and iso("9:5") == Err(BadFormat)
		and iso("123:00") == Err(BadFormat)
		and iso("12-30") == Err(BadFormat)
		and iso("12:30:00:00") == Err(BadFormat)
		and iso("PM") == Err(BadFormat)
}

## 12-hour formatting and conversion round trip, including midnight and noon.
expect {
	time = |h, m| FluentPickers.CivilTime.{ hour: h, minute: m }
	FluentPickers.format_time_12(time(0, 0)) == "12:00 AM"
		and FluentPickers.format_time_12(time(12, 0)) == "12:00 PM"
		and FluentPickers.format_time_12(time(13, 5)) == "1:05 PM"
		and FluentPickers.format_time_12(time(9, 30)) == "9:30 AM"
		and FluentPickers.format_time_display(time(13, 5), Bool.True) == "13:05"
		and FluentPickers.format_time_display(time(13, 5), Bool.False) == "1:05 PM"
		and FluentPickers.format_time_selection(NoTime) == ""
		and FluentPickers.format_time_selection(Time(time(7, 4))) == "07:04"
		and FluentPickers.to_12_hour(time(0, 15)) == { hour: 12, minute: 15, period: Am }
		and FluentPickers.to_12_hour(time(23, 45)) == { hour: 11, minute: 45, period: Pm }
		and FluentPickers.from_12_hour({ hour: 12, minute: 0, period: Am }) == Ok(time(0, 0))
		and FluentPickers.from_12_hour({ hour: 12, minute: 0, period: Pm }) == Ok(time(12, 0))
		and FluentPickers.from_12_hour({ hour: 7, minute: 30, period: Pm }) == Ok(time(19, 30))
		and FluentPickers.from_12_hour({ hour: 0, minute: 30, period: Pm }) == Err(HourOutOfRange)
		and FluentPickers.from_12_hour({ hour: 7, minute: 60, period: Pm }) == Err(MinuteOutOfRange)
		and FluentPickers.CivilTime.from_parts({ hour: 24, minute: 0 }) == Err(HourOutOfRange)
		and FluentPickers.CivilTime.from_parts({ hour: 12, minute: 60 }) == Err(MinuteOutOfRange)
		and FluentPickers.toggle_period(time(9, 0)) == time(21, 0)
		and FluentPickers.toggle_period(time(21, 0)) == time(9, 0)
		and FluentPickers.set_period(time(9, 0), Am) == time(9, 0)
		and FluentPickers.set_period(time(9, 0), Pm) == time(21, 0)
}

## Minute increments normalize, floor, and loop the minute and hour columns.
expect {
	time = |h, m| FluentPickers.CivilTime.{ hour: h, minute: m }
	FluentPickers.normalize_increment(0) == 60
		and FluentPickers.normalize_increment(1) == 1
		and FluentPickers.normalize_increment(15) == 15
		and FluentPickers.normalize_increment(59) == 59
		and FluentPickers.normalize_increment(60) == 1
		and FluentPickers.normalize_increment(200) == 1
		and FluentPickers.minute_values(15) == [0, 15, 30, 45]
		and FluentPickers.minute_values(0) == [0]
		and FluentPickers.minute_values(25) == [0, 25, 50]
		and FluentPickers.minute_values(1).len() == 60
		and FluentPickers.floor_to_increment(time(9, 17), 15) == time(9, 15)
		and FluentPickers.floor_to_increment(time(9, 59), 0) == time(9, 0)
		and FluentPickers.step_minute(time(9, 45), 1, 15) == time(9, 0)
		and FluentPickers.step_minute(time(9, 0), -1, 15) == time(9, 45)
		and FluentPickers.step_minute(time(9, 17), 1, 15) == time(9, 30)
		and FluentPickers.step_minute(time(9, 59), 1, 1) == time(9, 0)
		and FluentPickers.step_minute(time(9, 0), 5, 0) == time(9, 0)
		and FluentPickers.step_hour(time(23, 10), 1, Bool.True) == time(0, 10)
		and FluentPickers.step_hour(time(0, 10), -1, Bool.True) == time(23, 10)
		and FluentPickers.step_hour(time(11, 0), 1, Bool.False) == time(0, 0)
		and FluentPickers.step_hour(time(23, 0), 1, Bool.False) == time(12, 0)
		and FluentPickers.step_hour(time(12, 0), -1, Bool.False) == time(23, 0)
		and FluentPickers.step_hour(time(9, 0), 27, Bool.True) == time(12, 0)
		and FluentPickers.commit_time_text("09:17", 15) == Ok(Time(time(9, 15)))
		and FluentPickers.commit_time_text("", 15) == Ok(NoTime)
		and FluentPickers.commit_time_text("24:01", 1) == Err(HourOutOfRange)
		and FluentPickers.commit_time_text("12:60", 1) == Err(MinuteOutOfRange)
		and FluentPickers.resolve_time_draft(Clean, 1) == Unchanged
		and FluentPickers.resolve_time_draft(Dirty("23:15"), 1) == Commit(Time(time(23, 15)))
		and FluentPickers.resolve_time_draft(Dirty("25:00"), 1) == Reject(HourOutOfRange)
}

## Looping-selector columns show neighbours where they loop, and keys map to steps.
expect {
	time = |h, m| FluentPickers.CivilTime.{ hour: h, minute: m }
	key = |k| Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} }
	FluentPickers.column_items(time(0, 0), HourColumn, 1, Bool.True) == { previous: "23", current: "00", next: "01" }
		and FluentPickers.column_items(time(0, 0), HourColumn, 1, Bool.False) == { previous: "11", current: "12", next: "1" }
		and FluentPickers.column_items(time(9, 45), MinuteColumn, 15, Bool.True) == { previous: "30", current: "45", next: "00" }
		and FluentPickers.column_items(time(9, 45), MinuteColumn, 0, Bool.True) == { previous: "", current: "00", next: "" }
		and FluentPickers.column_items(time(9, 0), PeriodColumn, 1, Bool.False) == { previous: "", current: "AM", next: "PM" }
		and FluentPickers.column_items(time(21, 0), PeriodColumn, 1, Bool.False) == { previous: "AM", current: "PM", next: "" }
		and FluentPickers.column_key_action(key("ArrowUp")) == Step(-1)
		and FluentPickers.column_key_action(key("ArrowDown")) == Step(1)
		and FluentPickers.column_key_action(key("PageDown")) == Step(4)
		and FluentPickers.column_key_action(key("Home")) == First
		and FluentPickers.column_key_action(key("End")) == Last
		and FluentPickers.column_key_action(key("Enter")) == Accept
		and FluentPickers.column_key_action(key("Escape")) == Dismiss
		and FluentPickers.column_key_action(key("Tab")) == Ignored
		and FluentPickers.apply_column_action(time(9, 0), HourColumn, Step(1), 1, Bool.True) == time(10, 0)
		and FluentPickers.apply_column_action(time(9, 0), PeriodColumn, Step(1), 1, Bool.False) == time(21, 0)
		and FluentPickers.apply_column_action(time(21, 0), PeriodColumn, Step(1), 1, Bool.False) == time(21, 0)
		and FluentPickers.apply_column_action(time(21, 0), PeriodColumn, Step(-1), 1, Bool.False) == time(9, 0)
		and FluentPickers.apply_column_action(time(21, 30), HourColumn, First, 1, Bool.False) == time(12, 30)
		and FluentPickers.apply_column_action(time(9, 30), HourColumn, Last, 1, Bool.True) == time(23, 30)
		and FluentPickers.apply_column_action(time(9, 30), MinuteColumn, Last, 15, Bool.True) == time(9, 45)
		and FluentPickers.apply_column_action(time(9, 30), MinuteColumn, First, 15, Bool.True) == time(9, 0)
}

## Picker tokens map Light / Dark WinUI resources and all eight High Contrast slots.
expect {
	aquatic = SystemFacts.ContrastPalette.{
		window: SystemFacts.rgb(0x20, 0x20, 0x20),
		window_text: SystemFacts.rgb(0xFF, 0xFF, 0xFF),
		highlight: SystemFacts.rgb(0x8E, 0xE3, 0xF0),
		highlight_text: SystemFacts.rgb(0x26, 0x3B, 0x50),
		button: SystemFacts.rgb(0x20, 0x20, 0x21),
		button_text: SystemFacts.rgb(0xFE, 0xFE, 0xFE),
		hotlight: SystemFacts.rgb(0x75, 0xE9, 0xFC),
		gray_text: SystemFacts.rgb(0xA6, 0xA6, 0xA6),
	}
	light = FluentPickers.picker_tokens(FluentTokens.default_light)
	dark = FluentPickers.picker_tokens(FluentTokens.default_dark)
	hc = FluentPickers.picker_tokens(FluentTokens.derive({ ..SystemFacts.default_dark, high_contrast: HighContrast(aquatic) }))
	fmt = FluentTokens.format_rgba
	!light.high_contrast
		and fmt(light.day.selected_ring) == "#005FB8FF"
		and fmt(light.day.selected_text) == "#003E92FF"
		and fmt(light.day.today_fill) == "#005FB8FF"
		and fmt(light.day.today_text) == "#FFFFFFFF"
		and fmt(light.day.hover_fill) == "#00000009"
		and fmt(light.day.out_of_scope_text) == "#0000009E"
		and fmt(light.calendar.fill) == "#FFFFFFFF"
		and fmt(light.calendar.border) == "#0000000F"
		and fmt(light.nav.rest.text) == "#00000072"
		and fmt(light.nav.disabled.text) == "#00000051"
		and fmt(light.flyout.fill) == "#F9F9F9FF"
		and fmt(light.item.highlight_fill) == "#005FB8FF"
		and fmt(light.field.error.border) == "#C42B1CFF"
		and fmt(dark.day.selected_ring) == "#60CDFFFF"
		and fmt(dark.day.today_text) == "#000000FF"
		and fmt(dark.calendar.fill) == "#1E1E1EB3"
		and fmt(dark.flyout.fill) == "#2C2C2CFF"
		and hc.high_contrast
		and hc.calendar.fill == aquatic.button
		and hc.calendar.border == aquatic.button_text
		and hc.calendar.text == aquatic.hotlight
		and hc.day.text == aquatic.button_text
		and hc.day.hover_fill == aquatic.window
		and hc.day.hover_ring == aquatic.highlight
		and hc.day.selected_ring == aquatic.highlight
		and hc.day.selected_text == aquatic.highlight
		and hc.day.today_fill == aquatic.highlight
		and hc.day.today_text == aquatic.highlight_text
		and hc.day.out_of_scope_text == aquatic.hotlight
		and hc.day.disabled_text == aquatic.gray_text
		and hc.flyout.fill == aquatic.window
		and hc.flyout.border == aquatic.window_text
		and hc.item.highlight_fill == aquatic.highlight
		and hc.item.highlight_text == aquatic.highlight_text
		and hc.command.rest.border == aquatic.button_text
		and hc.command.hover.fill == aquatic.highlight_text
		and hc.field.focused.border == aquatic.highlight
}

## Day cells follow the state matrix: disabled, today (+selected), selected, out of scope.
expect {
	light = FluentPickers.picker_tokens(FluentTokens.default_light)
	base = {
		label: "9",
		name: "Wednesday, December 9, 2026",
		overflow: InMonth,
		selectable: Bool.True,
		blacked_out: Bool.False,
		selected: Bool.False,
		today: Bool.False,
		cursor: Bool.False,
	}
	rest = { hovered: Bool.False, pressed: Bool.False }
	hover = { hovered: Bool.True, pressed: Bool.False }
	press = { hovered: Bool.True, pressed: Bool.True }
	plain = day_look(light, base, rest)
	hovered = day_look(light, base, hover)
	selected = day_look(light, { ..base, selected: Bool.True }, rest)
	today = day_look(light, { ..base, today: Bool.True }, rest)
	today_selected = day_look(light, { ..base, today: Bool.True, selected: Bool.True }, rest)
	today_pressed = day_look(light, { ..base, today: Bool.True }, press)
	outside = day_look(light, { ..base, overflow: Trailing }, rest)
	outside_pressed = day_look(light, { ..base, overflow: Leading }, press)
	disabled = day_look(light, { ..base, selectable: Bool.False, today: Bool.True }, hover)
	plain.ring == NoRing
		and plain.text == light.day.text
		and plain.fill.a == 0
		and hovered.fill == light.day.hover_fill
		and selected.ring == Ring(light.day.selected_ring)
		and selected.text == light.day.selected_text
		and today.fill == light.day.today_fill
		and today.text == light.day.today_text
		and today.ring == NoRing
		and today_selected.ring == Ring(light.day.selected_ring)
		and today_selected.inner_ring == Ring(light.day.today_text)
		and today_pressed.fill == light.day.today_pressed_fill
		and outside.text == light.day.out_of_scope_text
		and outside_pressed.text == light.day.out_of_scope_pressed_text
		and disabled.text == light.day.disabled_text
		and disabled.fill.a == 0
}

## Date field transitions follow the civil-entry contract: Enter commits a valid
## draft, an invalid draft is kept and flagged, Escape reverts, blur commits.
expect {
	date = |y, m, d| FluentPickers.CivilDate.{ year: y, month: m, day: d }
	key = |k| Ok(Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} })
	reading = |state, value| { state, value, today: NoDate, bounds: FluentPickers.date_bounds(NoLimit, NoLimit), enabled: Bool.True }
	typed = { ..initial_date_local, draft: Dirty("2000-02-29"), draft_base: NoDate }
	committed_state = date_key_state(typed, reading(typed, NoDate), key("Enter"))
	bad = { ..initial_date_local, draft: Dirty("1900-02-29"), draft_base: Date(date(2000, 2, 29)) }
	bad_state = date_key_state(bad, reading(bad, Date(date(2000, 2, 29))), key("Enter"))
	reverted = date_key_state(bad_state, reading(bad_state, Date(date(2000, 2, 29))), key("Escape"))
	cleared = { ..initial_date_local, draft: Dirty(""), draft_base: Date(date(2000, 2, 29)) }
	blurred = { ..initial_date_local, focused: Bool.True, draft: Dirty("2028-02-29"), draft_base: NoDate }
	date_key_selection(reading(typed, NoDate), key("Enter")) == Date(date(2000, 2, 29))
		and committed_state.draft == Clean
		and committed_state.error == Valid
		and date_key_selection(reading(typed, NoDate), key("a")) == NoDate
		and date_key_selection(reading(bad, Date(date(2000, 2, 29))), key("Enter")) == Date(date(2000, 2, 29))
		and bad_state.error == Invalid(InvalidCalendarDate)
		and bad_state.draft == Dirty("1900-02-29")
		and active_date_draft(bad_state, NoDate) == Clean
		and active_date_error(bad_state, NoDate) == Valid
		and reverted.error == Valid
		and reverted.draft == Clean
		and date_key_selection(reading(cleared, Date(date(2000, 2, 29))), key("Enter")) == NoDate
		and date_focus_selection(reading(blurred, NoDate), Bool.False) == Date(date(2028, 2, 29))
		and date_focus_selection(reading(blurred, NoDate), Bool.True) == NoDate
		and (date_focus_state(blurred, reading(blurred, NoDate), Bool.False)).draft == Clean
		and !(date_focus_state(blurred, reading(blurred, NoDate), Bool.False)).focused
}

## Calendar transitions: open at the anchor, navigate, pick, choose with Enter, and
## never scroll past the bounds.
expect {
	date = |y, m, d| FluentPickers.CivilDate.{ year: y, month: m, day: d }
	key = |k| Ok(Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} })
	bounds = FluentPickers.date_bounds(Limit(date(2026, 11, 15)), Limit(date(2027, 1, 10)))
	reading = |state| { state, value: Date(date(2026, 12, 9)), today: NoDate, bounds, enabled: Bool.True }
	opened = toggle_calendar_state(initial_date_local, reading(initial_date_local))
	closed = toggle_calendar_state(opened, reading(opened))
	disabled = toggle_calendar_state(initial_date_local, { ..reading(initial_date_local), enabled: Bool.False })
	moved = grid_key_state(opened, bounds, key("ArrowRight"))
	chosen = grid_key_state(moved, bounds, key("Enter"))
	next = nav_state(opened, bounds, 1)
	past_max = nav_state(next, bounds, 1)
	previous = nav_state(opened, bounds, -1)
	past_min = nav_state(previous, bounds, -1)
	picked = pick_state(opened, bounds, 10)
	opened.open
		and opened.cursor == date(2026, 12, 9)
		and opened.view == { year: 2026, month: 12 }
		and !closed.open
		and !disabled.open
		and moved.cursor == date(2026, 12, 10)
		and grid_key_selection(reading(moved), key("Enter")) == Date(date(2026, 12, 10))
		and grid_key_selection(reading(moved), key("ArrowDown")) == Date(date(2026, 12, 9))
		and !chosen.open
		and !(grid_key_state(opened, bounds, key("Escape"))).open
		and next.view == { year: 2027, month: 1 }
		and next.cursor == date(2027, 1, 9)
		and past_max.view == { year: 2027, month: 1 }
		and previous.view == { year: 2026, month: 11 }
		and previous.cursor == date(2026, 11, 15)
		and past_min.view == { year: 2026, month: 11 }
		and !picked.open
		and picked.cursor == date(2026, 12, 9)
		and pick_selection(reading(opened), 10) == Date(date(2026, 12, 9))
		and pick_selection(reading(previous), 0) == Date(date(2026, 12, 9))
		and (date_key_state(initial_date_local, reading(initial_date_local), Ok(Primitive.KeyEvent.{ key: "ArrowDown", mods: Primitive.KeyMods.{ alt: Bool.True } }))).open
}

## Time field and flyout transitions: Enter commits, invalid drafts are kept, the
## flyout opens at the floored anchor, steps columns, and Accept commits.
expect {
	time = |h, m| FluentPickers.CivilTime.{ hour: h, minute: m }
	key = |k| Ok(Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} })
	reading = |state, value| { state, value, enabled: Bool.True }
	clock = { increment: 15, second_increment: 1, precision: Minutes, use_24_hour: Bool.False }
	typed = { ..initial_time_local, draft: Dirty("23:15"), draft_base: NoTime }
	bad = { ..initial_time_local, draft: Dirty("24:01"), draft_base: Time(time(23, 15)) }
	bad_state = time_key_state(bad, reading(bad, Time(time(23, 15))), key("Enter"), 1)
	opened = toggle_time_state(initial_time_local, reading(initial_time_local, Time(time(9, 20))), 15)
	stepped = column_key_state(opened, MinuteColumn, key("ArrowDown"), clock)
	period = column_key_state(stepped, PeriodColumn, key("ArrowDown"), clock)
	accepted = column_key_state(period, HourColumn, key("Enter"), clock)
	time_key_selection(reading(typed, NoTime), key("Enter"), 1) == Time(time(23, 15))
		and (time_key_state(typed, reading(typed, NoTime), key("Enter"), 1)).draft == Clean
		and time_key_selection(reading(bad, Time(time(23, 15))), key("Enter"), 1) == Time(time(23, 15))
		and bad_state.error == Invalid(HourOutOfRange)
		and active_time_draft(bad_state, NoTime) == Clean
		and active_time_error(bad_state, NoTime) == Valid
		and (time_key_state(bad_state, reading(bad_state, Time(time(23, 15))), key("Escape"), 1)).error == Valid
		and time_focus_selection(reading(typed, NoTime), Bool.False, 1) == Time(time(23, 15))
		and opened.open
		and opened.pending == time(9, 15)
		and stepped.pending == time(9, 30)
		and period.pending == time(21, 30)
		and column_key_selection(reading(period, NoTime), key("Enter")) == Time(time(21, 30))
		and column_key_selection(reading(period, NoTime), key("ArrowUp")) == NoTime
		and !accepted.open
		and !(column_key_state(opened, HourColumn, key("Escape"), clock)).open
		and time_anchor(Dirty("7:50 PM"), NoTime, 15) == time(19, 45)
		and time_anchor(Clean, NoTime, 1) == time(12, 0)
}

## Every picker variant and both flyouts compose and mount cleanly via Signals.mounts.
expect {
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ date: Date(FluentPickers.CivilDate.{ year: 2026, month: 12, day: 9 }), time: Time(FluentPickers.CivilTime.{ hour: 9, minute: 15 }) },
				|local| {
					tokens = Signals.const(FluentTokens.default_light)
					on_date = local.set_value(|s, date| { ..s, date })
					on_time = local.set_value(|s, time| { ..s, time })
					date_signal = local.signal().map(|s| s.date)
					time_signal = local.signal().map(|s| s.time)
					Primitive.box(
						{ layout: Signals.const(Primitive.Layout.{ dir: Column, gap: 12.0 }) },
						[
							FluentPickers.hosted_date_picker(
								date_signal,
								{
									label: Signals.const("New due date"),
									on_change: on_date,
									min: Signals.const(Limit(FluentPickers.CivilDate.{ year: 2026, month: 1, day: 1 })),
									today: Signals.const(Date(FluentPickers.CivilDate.{ year: 2026, month: 12, day: 10 })),
									reference: "due-date",
									extra_attrs: [Signals.attr("data-test", "due")],
								},
							),
							FluentPickers.hosted_time_picker(
								time_signal,
								{
									label: Signals.const("New due time"),
									on_change: on_time,
									minute_increment: 15,
									use_24_hour: Bool.False,
									reference: "due-time",
								},
							),
							FluentPickers.date_picker(
								date_signal,
								{ label: Signals.const(""), on_change: on_date, enabled: Signals.const(Bool.False) },
								Signals.const(FluentTokens.default_dark),
							),
							FluentPickers.time_picker(time_signal, { label: Signals.const("Alarm"), on_change: on_time }, tokens),
						],
					)
				},
			),
		),
	)
	bytes > 0
}

## UIA `Expand`, `Collapse`, and `Click` actions control date and time picker popups while
## respecting `enabled`, and validation rejections emit monotonic assertive `a11y-announce`
## payloads on entry and repeated invalid submits.
expect {
	date = |y, m, d| FluentPickers.CivilDate.{ year: y, month: m, day: d }
	time = |h, m| FluentPickers.CivilTime.{ hour: h, minute: m }
	key = |k| Ok(Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} })
	bounds = FluentPickers.date_bounds(NoLimit, NoLimit)
	date_reading = |state, enabled| { state, value: Date(date(2026, 12, 9)), today: NoDate, bounds, enabled }
	time_reading = |state, enabled| { state, value: Time(time(9, 20)), enabled }

	d_expanded = date_toggle_a11y_state(initial_date_local, date_reading(initial_date_local, Bool.True), Ok(Expand))
	d_reexpanded = date_toggle_a11y_state(d_expanded, date_reading(d_expanded, Bool.True), Ok(Expand))
	d_collapsed = date_toggle_a11y_state(d_expanded, date_reading(d_expanded, Bool.True), Ok(Collapse))
	d_toggled_on = date_toggle_a11y_state(initial_date_local, date_reading(initial_date_local, Bool.True), Ok(Click))
	d_toggled_off = date_toggle_a11y_state(d_toggled_on, date_reading(d_toggled_on, Bool.True), Ok(Click))
	d_disabled = date_toggle_a11y_state(initial_date_local, date_reading(initial_date_local, Bool.False), Ok(Expand))

	t_expanded = time_toggle_a11y_state(initial_time_local, time_reading(initial_time_local, Bool.True), Ok(Expand), 15)
	t_collapsed = time_toggle_a11y_state(t_expanded, time_reading(t_expanded, Bool.True), Ok(Collapse), 15)
	t_toggled_on = time_toggle_a11y_state(initial_time_local, time_reading(initial_time_local, Bool.True), Ok(Click), 15)
	t_toggled_off = time_toggle_a11y_state(t_toggled_on, time_reading(t_toggled_on, Bool.True), Ok(Click), 15)
	t_disabled = time_toggle_a11y_state(initial_time_local, time_reading(initial_time_local, Bool.False), Ok(Expand), 15)

	d_bad_draft = { ..initial_date_local, draft: Dirty("1900-02-29"), draft_base: NoDate }
	d_err1 = date_key_state(d_bad_draft, { state: d_bad_draft, value: NoDate, today: NoDate, bounds, enabled: Bool.True }, key("Enter"))
	d_err2 = date_key_state(d_err1, { state: d_err1, value: NoDate, today: NoDate, bounds, enabled: Bool.True }, key("Enter"))
	d_blur_same = date_focus_state(d_err2, { state: d_err2, value: NoDate, today: NoDate, bounds, enabled: Bool.True }, Bool.False)
	d_reverted = date_key_state(d_err2, { state: d_err2, value: NoDate, today: NoDate, bounds, enabled: Bool.True }, key("Escape"))
	d_bad_draft2 = { ..d_reverted, draft: Dirty("nope"), draft_base: NoDate }
	d_err3 = date_focus_state(d_bad_draft2, { state: d_bad_draft2, value: NoDate, today: NoDate, bounds, enabled: Bool.True }, Bool.False)

	t_bad_draft = { ..initial_time_local, draft: Dirty("24:01"), draft_base: NoTime }
	t_err1 = time_key_state(t_bad_draft, { state: t_bad_draft, value: NoTime, enabled: Bool.True }, key("Enter"), 1)
	t_err2 = time_key_state(t_err1, { state: t_err1, value: NoTime, enabled: Bool.True }, key("Enter"), 1)
	t_reverted = time_key_state(t_err2, { state: t_err2, value: NoTime, enabled: Bool.True }, key("Escape"), 1)

	d_msg1 = FluentPickers.date_error_message(InvalidCalendarDate, bounds)
	d_msg3 = FluentPickers.date_error_message(BadFormat, bounds)
	t_msg1 = FluentPickers.time_error_message(HourOutOfRange)

	d_expanded.open
		and d_reexpanded == d_expanded
		and !d_collapsed.open
		and d_toggled_on.open
		and !d_toggled_off.open
		and !d_disabled.open
		and t_expanded.open
		and t_expanded.pending == time(9, 15)
		and !t_collapsed.open
		and t_toggled_on.open
		and !t_toggled_off.open
		and !t_disabled.open
		and d_err1.error_seq == 1
		and FluentLayout.encode_a11y_announce(date_error_announce(d_err1, NoDate, "New due date", d_msg1))
			== "1|assertive|action-aborted|roc.validation.new-due-date|That date is not on the calendar."
		and d_err2.error_seq == 2
		and FluentLayout.encode_a11y_announce(date_error_announce(d_err2, NoDate, "New due date", d_msg1))
			== "2|assertive|action-aborted|roc.validation.new-due-date|That date is not on the calendar."
		and d_blur_same.error_seq == 2
		and d_reverted.error_seq == 2
		and FluentLayout.encode_a11y_announce(date_error_announce(d_reverted, NoDate, "New due date", "")) == ""
		and d_err3.error_seq == 3
		and FluentLayout.encode_a11y_announce(date_error_announce(d_err3, NoDate, "New due date", d_msg3))
			== "3|assertive|action-aborted|roc.validation.new-due-date|Enter a date as YYYY-MM-DD."
		and t_err1.error_seq == 1
		and FluentLayout.encode_a11y_announce(time_error_announce(t_err1, NoTime, "New due time", t_msg1))
			== "1|assertive|action-aborted|roc.validation.new-due-time|Enter an hour from 0 through 23, or 1 through 12 with AM or PM."
		and t_err2.error_seq == 2
		and FluentLayout.encode_a11y_announce(time_error_announce(t_err2, NoTime, "New due time", t_msg1))
			== "2|assertive|action-aborted|roc.validation.new-due-time|Enter an hour from 0 through 23, or 1 through 12 with AM or PM."
		and t_reverted.error_seq == 2
		and FluentLayout.encode_a11y_announce(time_error_announce(t_reverted, NoTime, "New due time", "")) == ""
}

## The calendar and the 12-hour time flyout mount with every cell and column.
expect {
	date = |y, m, d| FluentPickers.CivilDate.{ year: y, month: m, day: d }
	bytes = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ ..initial_date_local, open: Bool.True, view: { year: 2026, month: 12 }, cursor: date(2026, 12, 9), grid_focused: Bool.True },
				|local| {
					picker = Signals.const(FluentPickers.picker_tokens(FluentTokens.default_light))
					same = local.set_value(|s, _| s)
					Primitive.box(
						{},
						[
							calendar_view({
								state: local.signal(),
								value: Signals.const(Date(date(2026, 12, 9))),
								today: Signals.const(Date(date(2026, 12, 10))),
								bounds: Signals.const(FluentPickers.date_bounds(Limit(date(2026, 12, 3)), NoLimit)),
								picker,
								on_prev: same,
								on_next: same,
								on_grid_key: local.set_value(|s, _| s),
								on_grid_focus: local.set_value(|s, _| s),
								on_pick: |_| local.set_value(|s, _| s),
								reference: "due-date",
							}),
							time_panel_view({
								pending: Signals.const(FluentPickers.CivilTime.{ hour: 21, minute: 45 }),
								clock: { increment: 15, second_increment: 1, precision: Minutes, use_24_hour: Bool.False },
								picker,
								on_step: |_, _| local.set_value(|s, _| s),
								on_column_key: |_| local.set_value(|s, _| s),
								on_accept: same,
								on_dismiss: same,
								reference: "",
							}),
							hosted_calendar_view({
								state: local.signal(),
								value: Signals.const(Date(date(2026, 12, 9))),
								today: Signals.const(Date(date(2026, 12, 10))),
								bounds: Signals.const(FluentPickers.date_bounds(Limit(date(2026, 12, 3)), NoLimit)),
								first_day_of_week: Sunday,
								is_date_disabled: |_| Bool.False,
								show_today: Bool.True,
								show_clear: Bool.True,
								on_zoom_header: same,
								on_pick_month: |_| same,
								on_pick_year: |_| same,
								on_prev: same,
								on_next: same,
								on_grid_key: local.set_value(|s, _| s),
								on_grid_focus: local.set_value(|s, _| s),
								on_pick: |_| local.set_value(|s, _| s),
								on_today: same,
								on_clear: same,
								reference: "hosted-due-date",
							}),
							hosted_time_panel_view({
								pending: Signals.const(FluentPickers.CivilTime.{ hour: 21, minute: 45 }),
								clock: { increment: 15, second_increment: 1, precision: Minutes, use_24_hour: Bool.False },
								on_step: |_, _| local.set_value(|s, _| s),
								on_column_key: |_| local.set_value(|s, _| s),
								on_accept: same,
								on_dismiss: same,
								reference: "hosted-due-time",
							}),
						],
					)
				},
			),
		),
	)
	bytes > 0
}

## UIA `Expand`, `Collapse`, and `Click` actions control date and time picker popups while
## respecting `enabled`, and validation rejections emit monotonic assertive `a11y-announce`
## payloads on entry and repeated invalid submits.
expect {
	date = |y, m, d| FluentPickers.CivilDate.{ year: y, month: m, day: d }
	time = |h, m| FluentPickers.CivilTime.{ hour: h, minute: m }
	key = |k| Ok(Primitive.KeyEvent.{ key: k, mods: Primitive.KeyMods.{} })
	bounds = FluentPickers.date_bounds(NoLimit, NoLimit)
	date_reading = |state, enabled| { state, value: Date(date(2026, 12, 9)), today: NoDate, bounds, enabled }
	time_reading = |state, enabled| { state, value: Time(time(9, 20)), enabled }

	d_expanded = date_toggle_a11y_state(initial_date_local, date_reading(initial_date_local, Bool.True), Ok(Expand))
	d_reexpanded = date_toggle_a11y_state(d_expanded, date_reading(d_expanded, Bool.True), Ok(Expand))
	d_collapsed = date_toggle_a11y_state(d_expanded, date_reading(d_expanded, Bool.True), Ok(Collapse))
	d_toggled_on = date_toggle_a11y_state(initial_date_local, date_reading(initial_date_local, Bool.True), Ok(Click))
	d_toggled_off = date_toggle_a11y_state(d_toggled_on, date_reading(d_toggled_on, Bool.True), Ok(Click))
	d_disabled = date_toggle_a11y_state(initial_date_local, date_reading(initial_date_local, Bool.False), Ok(Expand))

	t_expanded = time_toggle_a11y_state(initial_time_local, time_reading(initial_time_local, Bool.True), Ok(Expand), 15)
	t_collapsed = time_toggle_a11y_state(t_expanded, time_reading(t_expanded, Bool.True), Ok(Collapse), 15)
	t_toggled_on = time_toggle_a11y_state(initial_time_local, time_reading(initial_time_local, Bool.True), Ok(Click), 15)
	t_toggled_off = time_toggle_a11y_state(t_toggled_on, time_reading(t_toggled_on, Bool.True), Ok(Click), 15)
	t_disabled = time_toggle_a11y_state(initial_time_local, time_reading(initial_time_local, Bool.False), Ok(Expand), 15)

	d_bad_draft = { ..initial_date_local, draft: Dirty("1900-02-29"), draft_base: NoDate }
	d_err1 = date_key_state(d_bad_draft, { state: d_bad_draft, value: NoDate, today: NoDate, bounds, enabled: Bool.True }, key("Enter"))
	d_err2 = date_key_state(d_err1, { state: d_err1, value: NoDate, today: NoDate, bounds, enabled: Bool.True }, key("Enter"))
	d_blur_same = date_focus_state(d_err2, { state: d_err2, value: NoDate, today: NoDate, bounds, enabled: Bool.True }, Bool.False)
	d_reverted = date_key_state(d_err2, { state: d_err2, value: NoDate, today: NoDate, bounds, enabled: Bool.True }, key("Escape"))
	d_bad_draft2 = { ..d_reverted, draft: Dirty("nope"), draft_base: NoDate }
	d_err3 = date_focus_state(d_bad_draft2, { state: d_bad_draft2, value: NoDate, today: NoDate, bounds, enabled: Bool.True }, Bool.False)

	t_bad_draft = { ..initial_time_local, draft: Dirty("24:01"), draft_base: NoTime }
	t_err1 = time_key_state(t_bad_draft, { state: t_bad_draft, value: NoTime, enabled: Bool.True }, key("Enter"), 1)
	t_err2 = time_key_state(t_err1, { state: t_err1, value: NoTime, enabled: Bool.True }, key("Enter"), 1)
	t_reverted = time_key_state(t_err2, { state: t_err2, value: NoTime, enabled: Bool.True }, key("Escape"), 1)

	d_msg1 = FluentPickers.date_error_message(InvalidCalendarDate, bounds)
	d_msg3 = FluentPickers.date_error_message(BadFormat, bounds)
	t_msg1 = FluentPickers.time_error_message(HourOutOfRange)

	d_expanded.open
		and d_reexpanded == d_expanded
		and !d_collapsed.open
		and d_toggled_on.open
		and !d_toggled_off.open
		and !d_disabled.open
		and t_expanded.open
		and t_expanded.pending == time(9, 15)
		and !t_collapsed.open
		and t_toggled_on.open
		and !t_toggled_off.open
		and !t_disabled.open
		and d_err1.error_seq == 1
		and FluentLayout.encode_a11y_announce(date_error_announce(d_err1, NoDate, "New due date", d_msg1))
			== "1|assertive|action-aborted|roc.validation.new-due-date|That date is not on the calendar."
		and d_err2.error_seq == 2
		and FluentLayout.encode_a11y_announce(date_error_announce(d_err2, NoDate, "New due date", d_msg1))
			== "2|assertive|action-aborted|roc.validation.new-due-date|That date is not on the calendar."
		and d_blur_same.error_seq == 2
		and d_reverted.error_seq == 2
		and FluentLayout.encode_a11y_announce(date_error_announce(d_reverted, NoDate, "New due date", "")) == ""
		and d_err3.error_seq == 3
		and FluentLayout.encode_a11y_announce(date_error_announce(d_err3, NoDate, "New due date", d_msg3))
			== "3|assertive|action-aborted|roc.validation.new-due-date|Enter a date as YYYY-MM-DD."
		and t_err1.error_seq == 1
		and FluentLayout.encode_a11y_announce(time_error_announce(t_err1, NoTime, "New due time", t_msg1))
			== "1|assertive|action-aborted|roc.validation.new-due-time|Enter an hour from 0 through 23, or 1 through 12 with AM or PM."
		and t_err2.error_seq == 2
		and FluentLayout.encode_a11y_announce(time_error_announce(t_err2, NoTime, "New due time", t_msg1))
			== "2|assertive|action-aborted|roc.validation.new-due-time|Enter an hour from 0 through 23, or 1 through 12 with AM or PM."
		and t_reverted.error_seq == 2
		and FluentLayout.encode_a11y_announce(time_error_announce(t_reverted, NoTime, "New due time", "")) == ""
}

## `CalendarZoom` transitions, decade grids, `first_day_of_week`, and blackout dates work end-to-end.
expect {
	d = |y, m, day| FluentPickers.CivilDate.{ year: y, month: m, day }
	bounds = FluentPickers.date_bounds(NoLimit, NoLimit)
	is_weekend = |dt| FluentPickers.day_of_week(dt) == Saturday or FluentPickers.day_of_week(dt) == Sunday
	sat = d(2026, 12, 12)
	mon = d(2026, 12, 14)

	mon_grid = FluentPickers.calendar_month_grid_with_start(2026, 12, Monday)
	cell_sat = FluentPickers.day_cell_model_with({
		view: { year: 2026, month: 12 },
		first_day_of_week: Monday,
		index: 12,
		value: NoDate,
		today: NoDate,
		cursor: mon,
		bounds,
		is_date_disabled: is_weekend,
	})
	picked_sat = FluentPickers.grid_cell_date_with({ year: 2026, month: 12 }, Monday, 12, bounds, is_weekend)
	typed_sat = FluentPickers.commit_date_text_with("2026-12-12", bounds, is_weekend)
	typed_mon = FluentPickers.commit_date_text_with("2026-12-14", bounds, is_weekend)

	FluentPickers.zoom_out(DayGrid) == MonthGrid
		and FluentPickers.zoom_out(MonthGrid) == YearGrid
		and FluentPickers.zoom_out(YearGrid) == YearGrid
		and FluentPickers.zoom_in(YearGrid) == MonthGrid
		and FluentPickers.zoom_in(MonthGrid) == DayGrid
		and FluentPickers.decade_start(1975) == 1970
		and FluentPickers.year_grid_years(1975).len() == 12
		and FluentPickers.year_grid_years(1975).first() == Ok(1970)
		and FluentPickers.calendar_header_title({ year: 2026, month: 12 }, DayGrid) == "December 2026"
		and FluentPickers.calendar_header_title({ year: 2026, month: 12 }, MonthGrid) == "2026"
		and FluentPickers.calendar_header_title({ year: 1975, month: 6 }, YearGrid) == "1970 – 1979"
		and FluentPickers.weekday_from_windows(0) == Monday
		and FluentPickers.weekday_from_windows(6) == Sunday
		and FluentPickers.weekdays_from(Monday).first() == Ok(Monday)
		and FluentPickers.weekdays_from(Monday).last() == Ok(Sunday)
		and mon_grid.len() == 42
		and mon_grid.first().map_ok(|c| c.day) == Ok(30)
		and cell_sat.blacked_out
		and !cell_sat.selectable
		and picked_sat == Err(NotSelectable)
		and typed_sat == Err(DateDisabled)
		and typed_mon == Ok(Date(mon))
		and is_weekend(sat)
}

## `CivilTime` seconds, `SecondColumn`, and `hosted_date_picker` / `hosted_time_picker` flyouts work cleanly.
expect {
	t_min = FluentPickers.CivilTime.from_parts({ hour: 14, minute: 30 })
	t_sec = FluentPickers.CivilTime.from_parts({ hour: 14, minute: 30, second: 45 })
	t_bad = FluentPickers.CivilTime.from_parts({ hour: 14, minute: 30, second: 60 })
	stepped = match t_sec {
		Ok(t) => FluentPickers.step_second(t, 1, 15)
		Err(_) => FluentPickers.CivilTime.{ hour: 0, minute: 0 }
	}
	col_items = match t_sec {
		Ok(t) => FluentPickers.column_items_with(t, SecondColumn, 1, 15, Bool.True)
		Err(_) => { previous: "", current: "", next: "" }
	}
	committed_sec = FluentPickers.commit_time_text_with("09:15:37", 1, 15, Seconds)
	mounted = Program.mounts(
		Signals.program(
			|| Signals.state(
				{ d: NoDate, t: NoTime },
				|local| Primitive.static_box(
					{ layout: { dir: Column, gap: 8.0 } },
					[
						FluentPickers.hosted_date_picker(
							local.signal().map(|s| s.d),
							{
								label: Signals.const("Start date"),
								first_day_of_week: Monday,
								is_date_disabled: |dt| FluentPickers.day_of_week(dt) == Sunday,
								show_today: Bool.True,
								show_clear: Bool.True,
								feedback: Signals.const(Info("Weekdays preferred")),
								on_change: local.set_value(|s, d| { ..s, d }),
							},
						),
						FluentPickers.hosted_time_picker(
							local.signal().map(|s| s.t),
							{
								label: Signals.const("Cut-off time"),
								precision: Seconds,
								second_increment: 15,
								use_24_hour: Bool.True,
								on_change: local.set_value(|s, t| { ..s, t }),
							},
						),
					],
				),
			),
		),
	)

	t_min.map_ok(|t| t.to_iso()) == Ok("14:30")
		and t_min.map_ok(|t| t.to_iso_with(Seconds)) == Ok("14:30:00")
		and t_sec.map_ok(|t| t.to_iso()) == Ok("14:30:45")
		and t_sec.map_ok(|t| t.to_iso_with(Minutes)) == Ok("14:30")
		and t_bad == Err(SecondOutOfRange)
		and stepped.second == 0
		and col_items == { previous: "30", current: "45", next: "00" }
		and committed_sec.map_ok(
			|sel| match sel {
				Time(tm) => tm.to_iso()
				NoTime => ""
			},
		) == Ok("09:15:30")
		and mounted > 0
}
