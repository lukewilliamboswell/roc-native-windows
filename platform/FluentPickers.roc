import Primitive

## The pure Gregorian civil-date and clock-time domain behind the Fluent 2 date
## and time pickers (`docs/design/fluent/date-picker.md`,
## `docs/design/fluent/time-picker.md`). Decoupled from `Ui` to avoid circular
## imports.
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

	## Why committed date text was rejected.
	DateError : [Empty, BadFormat, YearOutOfRange, InvalidCalendarDate, BeforeMin, AfterMax]

	## A local clock reading with minute precision.
	CivilTime := { hour : U8, minute : U8 }.{

		## Construct a 24-hour clock time.
		from_parts : { hour : U8, minute : U8 } -> Try(CivilTime, [HourOutOfRange, MinuteOutOfRange])
		from_parts = |fields|
			if fields.hour > 23 {
				Err(HourOutOfRange)
			} else if fields.minute > 59 {
				Err(MinuteOutOfRange)
			} else {
				Ok(CivilTime.{ hour: fields.hour, minute: fields.minute })
			}

		## The original 24-hour components.
		parts : CivilTime -> { hour : U8, minute : U8 }
		parts = |time| { hour: time.hour, minute: time.minute }

		## 24-hour `HH:MM` text for interchange and app-defined summaries.
		to_iso : CivilTime -> Str
		to_iso = |time| "${pad_number(time.hour.to_u64(), 2)}:${pad_number(time.minute.to_u64(), 2)}"

		is_eq : CivilTime, CivilTime -> Bool
		is_eq = |a, b| a.hour == b.hour and a.minute == b.minute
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
	TimeColumn : [HourColumn, MinuteColumn, PeriodColumn]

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
		selected : Bool,
		today : Bool,
		cursor : Bool,
	}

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

	## The cell for `index` (`0..=41`) of the 6×7 Sunday-first grid of a month.
	grid_cell : MonthView, U64 -> DayCell
	grid_cell = |view, index| {
		first = days_from_parts(view.year.to_i64(), view.month.to_i64(), 1)
		leading = floor_mod(first + 4, 7)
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

	## All 42 cells (6 weeks × 7 days, Sunday first) of a month's calendar grid,
	## with leading and trailing overflow days from the adjacent months.
	calendar_month_grid : U16, U8 -> List(DayCell)
	calendar_month_grid = |year, month| {
		view = { year, month }
		var $cells = List.with_capacity(grid_cell_count)
		var $index = 0.U64
		while $index < grid_cell_count {
			$cells = $cells.append(grid_cell(view, $index))
			$index = $index + 1
		}
		$cells
	}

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

	## Validate committed field text: empty text clears the date, otherwise it must
	## parse and lie inside the bounds.
	commit_date_text : Str, DateBounds -> Try(DateSelection, DateError)
	commit_date_text = |text, bounds|
		match parse_date(text) {
			Err(Empty) => Ok(NoDate)
			Err(BadFormat) => Err(BadFormat)
			Err(YearOutOfRange) => Err(YearOutOfRange)
			Err(InvalidCalendarDate) => Err(InvalidCalendarDate)
			Ok(date) =>
				match check_bounds(date, bounds) {
					Ok(valid) => Ok(Date(valid))
					Err(BeforeMin) => Err(BeforeMin)
					Err(AfterMax) => Err(AfterMax)
				}
		}

	## Resolve an editable date draft: `Unchanged` when nothing was typed.
	resolve_date_draft : [Clean, Dirty(Str)], DateBounds -> DraftOutcome(DateSelection, DateError)
	resolve_date_draft = |draft, bounds| match draft {
		Clean => Unchanged
		Dirty(text) =>
			match commit_date_text(text, bounds) {
				Ok(selection) => Commit(selection)
				Err(err) => Reject(err)
			}
	}

	## Inline validation message for a rejected date.
	date_error_message : DateError, DateBounds -> Str
	date_error_message = |err, bounds| match err {
		Empty => "Enter a date as YYYY-MM-DD."
		BadFormat => "Enter a date as YYYY-MM-DD."
		YearOutOfRange => "Enter a year from 1753 through 9999."
		InvalidCalendarDate => "That date is not on the calendar."
		BeforeMin => "Choose a date on or after ${bounds.min.to_iso()}."
		AfterMax => "Choose a date on or before ${bounds.max.to_iso()}."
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

	## Everything one calendar cell renders for the displayed month.
	day_cell_model : { view : MonthView, index : U64, value : DateSelection, today : DateSelection, cursor : CivilDate, bounds : DateBounds } -> DayCellModel
	day_cell_model = |input| {
		cell = grid_cell(input.view, input.index)
		label = cell.day.to_str()
		match CivilDate.from_parts({ year: cell.year, month: cell.month, day: cell.day }) {
			Err(_) => { label, name: "", overflow: cell.overflow, selectable: Bool.False, selected: Bool.False, today: Bool.False, cursor: Bool.False }
			Ok(date) => {
				label,
				name: date_long_name(date),
				overflow: cell.overflow,
				selectable: check_bounds(date, input.bounds).is_ok(),
				selected: input.value == Date(date),
				today: input.today == Date(date),
				cursor: date == input.cursor,
			}
		}
	}

	## The selectable date in grid cell `index`, if any.
	grid_cell_date : MonthView, U64, DateBounds -> Try(CivilDate, [NotSelectable])
	grid_cell_date = |view, index, bounds| {
		cell = grid_cell(view, index)
		date = CivilDate.from_parts({ year: cell.year, month: cell.month, day: cell.day }) ? |_| NotSelectable
		check_bounds(date, bounds).map_err(|_| NotSelectable)
	}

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
			Ok(CivilTime.{ hour: hour24, minute })
		}
	}

	## Format an optional time as 24-hour `HH:MM` (`""` for no time).
	format_time_selection : TimeSelection -> Str
	format_time_selection = |selection| match selection {
		NoTime => ""
		Time(time) => time.to_iso()
	}

	## Format a time on the 12-hour dial, e.g. "9:05 AM", "12:00 PM".
	format_time_12 : CivilTime -> Str
	format_time_12 = |time| {
		twelve = to_12_hour(time)
		"${twelve.hour.to_str()}:${pad_number(time.minute.to_u64(), 2)} ${period_word(twelve.period)}"
	}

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
			CivilTime.from_parts({ hour: hour_from_twelve(twelve.hour, twelve.period), minute: twelve.minute })
		}

	## Normalize `MinuteIncrement` (`time-picker.md` §1): 0 means 60 (only ":00"),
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

	## Validate committed field text: empty text clears the time, otherwise it must
	## parse; the result is floored to the minute increment.
	commit_time_text : Str, U8 -> Try(TimeSelection, TimeError)
	commit_time_text = |text, increment|
		match parse_time(text) {
			Err(Empty) => Ok(NoTime)
			Err(err) => Err(err)
			Ok(time) => Ok(Time(floor_to_increment(time, increment)))
		}

	## Resolve an editable time draft: `Unchanged` when nothing was typed.
	resolve_time_draft : [Clean, Dirty(Str)], U8 -> DraftOutcome(TimeSelection, TimeError)
	resolve_time_draft = |draft, increment| match draft {
		Clean => Unchanged
		Dirty(text) =>
			match commit_time_text(text, increment) {
				Ok(selection) => Commit(selection)
				Err(err) => Reject(err)
			}
	}

	## Inline validation message for a rejected time.
	time_error_message : TimeError -> Str
	time_error_message = |err| match err {
		Empty => "Enter a time as HH:MM."
		BadFormat => "Enter a time as HH:MM."
		HourOutOfRange => "Enter an hour from 0 through 23, or 1 through 12 with AM or PM."
		MinuteOutOfRange => "Enter minutes from 00 through 59."
		SecondOutOfRange => "Enter seconds from 00 through 59."
	}

	## The previous, current, and next items of a looping-selector column.
	column_items : CivilTime, TimeColumn, U8, Bool -> ColumnItems
	column_items = |time, column, increment, use_24_hour| match column {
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
		PeriodColumn =>
			if time.hour < 12 {
				{ previous: "", current: "AM", next: "PM" }
			} else {
				{ previous: "AM", current: "PM", next: "" }
			}
	}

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

	## Apply a column step / jump to a pending flyout time.
	apply_column_action : CivilTime, TimeColumn, ColumnKeyAction, U8, Bool -> CivilTime
	apply_column_action = |time, column, action, increment, use_24_hour| match (column, action) {
		(HourColumn, Step(steps)) => step_hour(time, steps, use_24_hour)
		(MinuteColumn, Step(steps)) => step_minute(time, steps, increment)
		(PeriodColumn, Step(steps)) => if (steps < 0) set_period(time, Am) else if (steps > 0) set_period(time, Pm) else time
		(HourColumn, First) => if (use_24_hour) { ..time, hour: 0 } else { ..time, hour: if (time.hour < 12) 0 else 12 }
		(HourColumn, Last) => if (use_24_hour) { ..time, hour: 23 } else { ..time, hour: if (time.hour < 12) 11 else 23 }
		(MinuteColumn, First) => { ..time, minute: 0 }
		(MinuteColumn, Last) => { ..time, minute: minute_values(increment).last() ?? 0 }
		(PeriodColumn, First) => set_period(time, Am)
		(PeriodColumn, Last) => set_period(time, Pm)
		_ => time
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
		and iso("12:30:59") == Ok("12:30")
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
