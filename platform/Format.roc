import Csv
import System

## Format values and export delimited text in Roc.
##
## **When to use:** Format chart labels, timestamps or currency amounts
## while building a view, or turn a table into CSV or TSV.
## **Where to start:** Choose a preset such as `Format.en_us` or request
## the Windows user's settings with `System.locale_info`. Pass the locale
## in the options for `Format.number` or `Format.currency`.
Format := [].{

	## Windows user locale formatting conventions returned by `System.locale_info`.
	LocaleInfo : System.LocaleInfo

	## United States English locale (`1,234.56`, `$1,234.50`, `M/d/yyyy`).
	en_us : LocaleInfo
	en_us = System.LocaleInfo.{
		locale_tag: "en-US",
		decimal_separator: ".",
		grouping_separator: ",",
		grouping: "3;0",
		currency_symbol: "$",
		currency_decimals: 2,
		currency_positive_format: 0,
		currency_negative_format: 1,
		negative_sign: "-",
		list_separator: ",",
		short_date_pattern: "M/d/yyyy",
		short_time_pattern: "h:mm tt",
		percent_symbol: "%",
		first_day_of_week: 6,
	}

	## United Kingdom English locale (`1,234.56`, `£1,234.50`, `dd/MM/yyyy`).
	en_gb : LocaleInfo
	en_gb = System.LocaleInfo.{
		locale_tag: "en-GB",
		decimal_separator: ".",
		grouping_separator: ",",
		grouping: "3;0",
		currency_symbol: "£",
		currency_decimals: 2,
		currency_positive_format: 0,
		currency_negative_format: 1,
		negative_sign: "-",
		list_separator: ",",
		short_date_pattern: "dd/MM/yyyy",
		short_time_pattern: "HH:mm",
		percent_symbol: "%",
		first_day_of_week: 0,
	}

	## Australian English locale (`1,234.56`, `$1,234.50`, `d/MM/yyyy`).
	en_au : LocaleInfo
	en_au = System.LocaleInfo.{
		locale_tag: "en-AU",
		decimal_separator: ".",
		grouping_separator: ",",
		grouping: "3;0",
		currency_symbol: "$",
		currency_decimals: 2,
		currency_positive_format: 0,
		currency_negative_format: 1,
		negative_sign: "-",
		list_separator: ",",
		short_date_pattern: "d/MM/yyyy",
		short_time_pattern: "h:mm tt",
		percent_symbol: "%",
		first_day_of_week: 0,
	}

	## German locale (`1.234,56`, `1.234,50 €`, `dd.MM.yyyy`).
	de_de : LocaleInfo
	de_de = System.LocaleInfo.{
		locale_tag: "de-DE",
		decimal_separator: ",",
		grouping_separator: ".",
		grouping: "3;0",
		currency_symbol: "€",
		currency_decimals: 2,
		currency_positive_format: 3,
		currency_negative_format: 8,
		negative_sign: "-",
		list_separator: ";",
		short_date_pattern: "dd.MM.yyyy",
		short_time_pattern: "HH:mm",
		percent_symbol: "%",
		first_day_of_week: 0,
	}

	## French locale (`1 234,56`, `1 234,50 €`, `dd/MM/yyyy`).
	fr_fr : LocaleInfo
	fr_fr = System.LocaleInfo.{
		locale_tag: "fr-FR",
		decimal_separator: ",",
		grouping_separator: "\u(00A0)",
		grouping: "3;0",
		currency_symbol: "€",
		currency_decimals: 2,
		currency_positive_format: 3,
		currency_negative_format: 8,
		negative_sign: "-",
		list_separator: ";",
		short_date_pattern: "dd/MM/yyyy",
		short_time_pattern: "HH:mm",
		percent_symbol: "%",
		first_day_of_week: 0,
	}

	## Japanese locale (`1,234`, `¥1,235`, `yyyy/MM/dd`).
	ja_jp : LocaleInfo
	ja_jp = System.LocaleInfo.{
		locale_tag: "ja-JP",
		decimal_separator: ".",
		grouping_separator: ",",
		grouping: "3;0",
		currency_symbol: "¥",
		currency_decimals: 0,
		currency_positive_format: 0,
		currency_negative_format: 1,
		negative_sign: "-",
		list_separator: ",",
		short_date_pattern: "yyyy/MM/dd",
		short_time_pattern: "H:mm",
		percent_symbol: "%",
		first_day_of_week: 6,
	}

	## Locale-neutral ISO preset (dot decimal, no grouping, `yyyy-MM-dd`).
	iso : LocaleInfo
	iso = System.LocaleInfo.{
		locale_tag: "und",
		decimal_separator: ".",
		grouping_separator: "",
		grouping: "0",
		currency_symbol: "",
		currency_decimals: 2,
		currency_positive_format: 0,
		currency_negative_format: 1,
		negative_sign: "-",
		list_separator: ",",
		short_date_pattern: "yyyy-MM-dd",
		short_time_pattern: "HH:mm",
		percent_symbol: "%",
		first_day_of_week: 0,
	}

	## When to render a leading `+` or minus sign.
	SignDisplay : [AutoSign, AlwaysSign, ExceptZeroSign, NeverSign]

	## Minus glyph used for negative numbers: ASCII hyphen (`"-"`) or Unicode minus (`"−"`, U+2212).
	MinusGlyph : [AsciiHyphen, UnicodeMinus]

	## Fractional rounding policy for decimal formatting.
	RoundingMode : [HalfEven, HalfUp, Truncate]

	## Suffix scale for [Format.compact]: SI (`K`/`M`/`G`/`T`) or financial short (`K`/`M`/`B`/`T`).
	CompactBase : [DecimalSi, FinancialShort]

	## Negative currency presentation (`-$12.30` vs `($12.30)`).
	CurrencyNegative : [SignPrefix, AccountingParens]

	## Unit base for [Format.bytes]: binary IEC (`KiB`/`MiB`/`GiB`) or decimal SI (`KB`/`MB`/`GB`).
	ByteUnitBase : [BinaryIec, DecimalSi]

	## Granularity of a formatted time-axis tick label.
	TimeTickUnit : [Millisecond, Second, Minute, Hour, Day, Month, Quarter, Year]

	## Options for [Format.number].
	NumberProps := {
		locale : LocaleInfo ?? Format.en_us,
		min_decimals : U8 ?? 0,
		max_decimals : U8 ?? 2,
		grouping : Bool ?? Bool.True,
		sign : SignDisplay ?? AutoSign,
		minus : MinusGlyph ?? AsciiHyphen,
		rounding : RoundingMode ?? HalfEven,
		non_finite : Str ?? "—",
	}.{
		is_eq : _
	}

	## Options for [Format.integer].
	IntProps := {
		locale : LocaleInfo ?? Format.en_us,
		grouping : Bool ?? Bool.True,
		sign : SignDisplay ?? AutoSign,
		minus : MinusGlyph ?? AsciiHyphen,
	}.{
		is_eq : _
	}

	## Options for [Format.compact].
	CompactProps := {
		locale : LocaleInfo ?? Format.en_us,
		sig_digits : U8 ?? 3,
		max_decimals : U8 ?? 1,
		base : CompactBase ?? FinancialShort,
		sign : SignDisplay ?? AutoSign,
		minus : MinusGlyph ?? AsciiHyphen,
		prefix : Str ?? "",
		suffix : Str ?? "",
		non_finite : Str ?? "—",
	}.{
		is_eq : _
	}

	## Options for [Format.currency].
	CurrencyProps := {
		locale : LocaleInfo ?? Format.en_us,
		symbol : [LocaleSymbol, CustomSymbol(Str)] ?? LocaleSymbol,
		decimals : U8 ?? 2,
		compact : Bool ?? Bool.False,
		negative : CurrencyNegative ?? SignPrefix,
		sign : SignDisplay ?? AutoSign,
		minus : MinusGlyph ?? AsciiHyphen,
		non_finite : Str ?? "—",
	}.{
		is_eq : _
	}

	## Options for [Format.percent].
	PercentProps := {
		locale : LocaleInfo ?? Format.en_us,
		decimals : U8 ?? 1,
		scale : [UnitInterval, AlreadyPercent] ?? UnitInterval,
		sign : SignDisplay ?? AutoSign,
		minus : MinusGlyph ?? AsciiHyphen,
		non_finite : Str ?? "—",
	}.{
		is_eq : _
	}

	## Options for [Format.delta].
	DeltaProps := {
		locale : LocaleInfo ?? Format.en_us,
		kind : [DeltaNumber, DeltaPercent, DeltaCurrency(Str)] ?? DeltaPercent,
		decimals : U8 ?? 1,
		minus : MinusGlyph ?? UnicodeMinus,
		zero_text : Str ?? "",
		non_finite : Str ?? "—",
	}.{
		is_eq : _
	}

	## Options for [Format.bytes].
	BytesProps := {
		locale : LocaleInfo ?? Format.en_us,
		base : ByteUnitBase ?? BinaryIec,
		decimals : U8 ?? 1,
	}.{
		is_eq : _
	}

	## Options for [Format.duration_ms].
	DurationProps := {
		max_parts : U8 ?? 2,
		style : [CompactDuration, ClockDuration] ?? CompactDuration,
	}.{
		is_eq : _
	}

	## Options for [Format.relative_time_ms].
	RelativeTimeProps := {
		style : [ShortRelative, LongRelative] ?? ShortRelative,
	}.{
		is_eq : _
	}

	## Options for [Format.time_tick].
	TimeTickProps := {
		offset_minutes : I32 ?? 0,
		locale : LocaleInfo ?? Format.en_us,
	}.{
		is_eq : _
	}

	## Options for [Format.date_iso].
	DateIsoProps := {
		offset_minutes : I32 ?? 0,
	}.{
		is_eq : _
	}

	## Options for RFC 4180 CSV serialization ([Format.csv_field], [Format.csv_row], [Format.csv_table]).
	CsvProps := {
		delimiter : [Comma, Tab, LocaleListSep(LocaleInfo), CustomDelimiter(Str)] ?? Comma,
		line_ending : [Lf, CrLf] ?? CrLf,
		excel_formula_guard : Bool ?? Bool.False,
	}.{
		is_eq : _
	}

	## Proleptic Gregorian UTC date and time components.
	CivilDateTime := {
		year : I32,
		month : U8,
		day : U8,
		hour : U8,
		minute : U8,
		second : U8,
		millisecond : U16,
	}.{
		is_eq : _
	}

	## Format a floating-point number with locale separators, grouping, sign
	## display, and rounding. `max_decimals` clamps to `12` (`min_decimals`
	## clamps to `max_decimals`); non-finite values (`NaN`, `±Inf`) return
	## `props.non_finite`.
	number : F64, NumberProps -> Str
	number = |value, props| {
		if !value.is_finite() {
			return props.non_finite
		}
		max_d = props.max_decimals.min(12)
		min_d = props.min_decimals.min(max_d)
		is_neg = value < 0.0
		(int_digits, frac_digits, is_zero) = format_abs_decimal(value.abs(), min_d, max_d, props.rounding)
		grouped = if (props.grouping) apply_grouping(int_digits, props.locale) else int_digits
		body = if (frac_digits.is_empty()) grouped else "${grouped}${props.locale.decimal_separator}${frac_digits}"
		sign_str = sign_prefix(is_neg, is_zero, props.sign, props.minus, props.locale.negative_sign)
		"${sign_str}${body}"
	}

	## Format a signed 64-bit integer with locale grouping and sign display.
	integer : I64, IntProps -> Str
	integer = |value, props| {
		is_neg = value < 0
		is_zero = value == 0
		abs_digits = abs_i64_digits(value)
		grouped = if (props.grouping) apply_grouping(abs_digits, props.locale) else abs_digits
		sign_str = sign_prefix(is_neg, is_zero, props.sign, props.minus, props.locale.negative_sign)
		"${sign_str}${grouped}"
	}

	## Format a floating-point number using compact suffixes (`1.2K`, `$4.5M`,
	## `-820`, `1,2K`). `max_decimals` clamps to `6`; rounding uses `HalfUp`
	## and promotes boundary values (for example, `999_950` to `"1M"`).
	compact : F64, CompactProps -> Str
	compact = |value, props| {
		if !value.is_finite() {
			return props.non_finite
		}
		is_neg = value < 0.0
		abs_val = value.abs()
		max_d = props.max_decimals.min(6)
		(scaled, suffix_unit) = compact_scale(abs_val, max_d, props.base)
		eff_max_d = compact_effective_decimals(scaled, max_d, props.sig_digits, suffix_unit.is_empty())
		(int_digits, frac_digits, is_zero) = format_abs_decimal(scaled, 0, eff_max_d, HalfUp)
		body = if (frac_digits.is_empty()) int_digits else "${int_digits}${props.locale.decimal_separator}${frac_digits}"
		sign_str = sign_prefix(is_neg, is_zero, props.sign, props.minus, props.locale.negative_sign)
		"${sign_str}${props.prefix}${body}${suffix_unit}${props.suffix}"
	}

	## Format a monetary amount using locale currency placement, grouping,
	## optional compact suffixes, and sign or accounting parentheses for negatives.
	## `decimals` clamps to `12`; `compact: True` switches to `FinancialShort`
	## suffixes with at most 1 decimal place.
	currency : F64, CurrencyProps -> Str
	currency = |value, props| {
		if !value.is_finite() {
			return props.non_finite
		}
		sym = match props.symbol {
			LocaleSymbol => props.locale.currency_symbol
			CustomSymbol(s) => s
		}
		is_neg = value < 0.0
		abs_val = value.abs()
		(mag_str, is_zero) =
			if props.compact {
				(scaled, unit) = compact_scale(abs_val, 1, FinancialShort)
				eff_d = compact_effective_decimals(scaled, 1, 3, unit.is_empty())
				(int_digits, frac_digits, z) = format_abs_decimal(scaled, 0, eff_d, HalfUp)
				num = if (frac_digits.is_empty()) int_digits else "${int_digits}${props.locale.decimal_separator}${frac_digits}"
				("${num}${unit}", z)
			} else {
				dec = props.decimals.min(12)
				(int_digits, frac_digits, z) = format_abs_decimal(abs_val, dec, dec, HalfEven)
				grouped = apply_grouping(int_digits, props.locale)
				num = if (frac_digits.is_empty()) grouped else "${grouped}${props.locale.decimal_separator}${frac_digits}"
				(num, z)
			}
		placed = place_currency(mag_str, sym, props.locale.currency_positive_format)
		if is_neg and !is_zero {
			match props.negative {
				AccountingParens => "(${placed})"
				SignPrefix => {
					minus_str = minus_glyph_str(props.minus, props.locale.negative_sign)
					match props.sign {
						NeverSign => placed
						_ => "${minus_str}${placed}"
					}
				}
			}
		} else {
			sign_str = sign_prefix(Bool.False, is_zero, props.sign, props.minus, props.locale.negative_sign)
			"${sign_str}${placed}"
		}
	}

	## Format a ratio (`UnitInterval`: `0.124 -> "12.4%"`) or pre-scaled
	## percentage (`AlreadyPercent`: `12.4 -> "12.4%"`).
	percent : F64, PercentProps -> Str
	percent = |value, props| {
		if !value.is_finite() {
			return props.non_finite
		}
		scaled = match props.scale {
			UnitInterval => value * 100.0
			AlreadyPercent => value
		}
		dec = props.decimals.min(12)
		num = Format.number(
			scaled,
			{
				locale: props.locale,
				min_decimals: dec,
				max_decimals: dec,
				grouping: Bool.True,
				sign: props.sign,
				minus: props.minus,
				non_finite: props.non_finite,
			},
		)
		"${num}${props.locale.percent_symbol}"
	}

	## Format a signed KPI delta with an explicit `+` or minus sign and an
	## unsigned zero. `DeltaPercent` expects unit-interval ratios (`0.124` ->
	## `"+12.4%"`), `minus` defaults to `UnicodeMinus`, and a non-empty
	## `zero_text` overrides the formatted zero string.
	delta : F64, DeltaProps -> Str
	delta = |value, props| {
		if !value.is_finite() {
			return props.non_finite
		}
		dec = props.decimals.min(12)
		match props.kind {
			DeltaPercent => {
				scaled = value * 100.0
				(_, _, is_zero) = format_abs_decimal(scaled.abs(), dec, dec, HalfEven)
				if is_zero {
					if (!props.zero_text.is_empty()) props.zero_text else format_zero_percent(dec, props.locale)
				} else {
					Format.percent(
						value,
						{
							locale: props.locale,
							decimals: dec,
							scale: UnitInterval,
							sign: ExceptZeroSign,
							minus: props.minus,
							non_finite: props.non_finite,
						},
					)
				}
			}
			DeltaNumber => {
				(_, _, is_zero) = format_abs_decimal(value.abs(), dec, dec, HalfEven)
				if is_zero {
					if (!props.zero_text.is_empty()) props.zero_text else Format.number(0.0, { locale: props.locale, min_decimals: dec, max_decimals: dec })
				} else {
					Format.number(
						value,
						{
							locale: props.locale,
							min_decimals: dec,
							max_decimals: dec,
							sign: ExceptZeroSign,
							minus: props.minus,
							non_finite: props.non_finite,
						},
					)
				}
			}
			DeltaCurrency(sym) => {
				(_, _, is_zero) = format_abs_decimal(value.abs(), dec, dec, HalfEven)
				if is_zero {
					if (!props.zero_text.is_empty()) props.zero_text else Format.currency(0.0, { locale: props.locale, symbol: CustomSymbol(sym), decimals: dec })
				} else {
					Format.currency(
						value,
						{
							locale: props.locale,
							symbol: CustomSymbol(sym),
							decimals: dec,
							sign: ExceptZeroSign,
							minus: props.minus,
							non_finite: props.non_finite,
						},
					)
				}
			}
		}
	}

	## Format a byte count using binary IEC (`B`, `KiB`, `MiB`, `GiB`, `TiB`, `PiB`)
	## or decimal SI (`B`, `KB`, `MB`, `GB`, `TB`, `PB`) units. Counts under
	## `1024` (IEC) or `1000` (SI) format as whole bytes (`"512 B"`); `decimals`
	## clamps to `6`.
	bytes : U64, BytesProps -> Str
	bytes = |count, props| {
		(divisor, units) = match props.base {
			BinaryIec => (1024.0, ["B", "KiB", "MiB", "GiB", "TiB", "PiB"])
			DecimalSi => (1000.0, ["B", "KB", "MB", "GB", "TB", "PB"])
		}
		if count < (if (props.base == BinaryIec) 1024 else 1000) {
			return "${count.to_str()} B"
		}
		var $val = count.to_f64()
		var $idx = 0.U64
		while $val >= divisor and $idx + 1 < units.len() {
			$val = $val / divisor
			$idx = $idx + 1
		}
		dec = props.decimals.min(6)
		num = Format.number(
			$val,
			{
				locale: props.locale,
				min_decimals: dec,
				max_decimals: dec,
				grouping: Bool.False,
			},
		)
		unit = units.get($idx) ?? "B"
		"${num} ${unit}"
	}

	## Format a duration in milliseconds as compact components (`"2h 14m"`, `"450ms"`)
	## or a zero-padded clock (`"02:14:00"`).
	duration_ms : I64, DurationProps -> Str
	duration_ms = |ms, props| {
		is_neg = ms < 0
		abs_ms = abs_i64_u64(ms)
		sign_word = if (is_neg) "-" else ""
		match props.style {
			ClockDuration => {
				total_secs = abs_ms // 1000
				hours = total_secs // 3600
				mins = (total_secs.rem_by(3600)) // 60
				secs = total_secs.rem_by(60)
				"${sign_word}${pad2(hours)}:${pad2(mins)}:${pad2(secs)}"
			}
			CompactDuration => {
				if abs_ms == 0 {
					return "0ms"
				}
				if abs_ms < 1000 {
					return "${sign_word}${abs_ms.to_str()}ms"
				}
				max_p = props.max_parts.max(1).to_u64()
				days = abs_ms // 86_400_000
				rem_d = abs_ms.rem_by(86_400_000)
				hours = rem_d // 3_600_000
				rem_h = rem_d.rem_by(3_600_000)
				mins = rem_h // 60_000
				rem_m = rem_h.rem_by(60_000)
				secs = rem_m // 1000
				millis = rem_m.rem_by(1000)
				candidates = [
					(days, "d"),
					(hours, "h"),
					(mins, "m"),
					(secs, "s"),
					(millis, "ms"),
				]
				var $parts = []
				for (qty, label) in candidates {
					if qty > 0 and $parts.len() < max_p {
						$parts = $parts.append("${qty.to_str()}${label}")
					}
				}
				"${sign_word}${Str.join_with($parts, " ")}"
			}
		}
	}

	## Format a relative timestamp delta (`"just now"`, `"5m ago"`, `"in 2 hours"`).
	## Deltas under 5 seconds return `"just now"`; month and year buckets use
	## 30-day and 365-day steps.
	relative_time_ms : { now_ms : I64, target_ms : I64 }, RelativeTimeProps -> Str
	relative_time_ms = |{ now_ms, target_ms }, props| {
		diff = target_ms - now_ms
		is_future = diff > 0
		abs_ms = abs_i64_u64(diff)
		if abs_ms < 5_000 {
			return "just now"
		}
		secs = abs_ms // 1000
		mins = secs // 60
		hours = mins // 60
		days = hours // 24
		months = days // 30
		years = days // 365
		(qty, short_u, long_s, long_p) =
			if years >= 1 {
				(years, "y", "year", "years")
			} else if months >= 1 {
				(months, "mo", "month", "months")
			} else if days >= 1 {
				(days, "d", "day", "days")
			} else if hours >= 1 {
				(hours, "h", "hour", "hours")
			} else if mins >= 1 {
				(mins, "m", "minute", "minutes")
			} else {
				(secs, "s", "second", "seconds")
			}
		unit_str = match props.style {
			ShortRelative => "${qty.to_str()}${short_u}"
			LongRelative => "${qty.to_str()} ${if (qty == 1) long_s else long_p}"
		}
		if is_future {
			"in ${unit_str}"
		} else {
			"${unit_str} ago"
		}
	}

	## Convert signed Unix milliseconds (UTC) to proleptic Gregorian civil date
	## and time using Howard Hinnant's O(1) `civil_from_days` algorithm.
	## Exact across leap years, pre-1970 timestamps, and far-future dates.
	utc_from_unix_ms : I64 -> CivilDateTime
	utc_from_unix_ms = |unix_ms| {
		days = floor_div_i64(unix_ms, 86_400_000)
		rem_ms = (unix_ms - days * 86_400_000).to_u64_wrap()
		z = days + 719_468
		era = floor_div_i64(z, 146_097)
		doe = z - era * 146_097
		yoe = (doe - doe // 1460 + doe // 36_524 - doe // 146_096) // 365
		y = yoe + era * 400
		doy = doe - (365 * yoe + yoe // 4 - yoe // 100)
		mp = (5 * doy + 2) // 153
		d = doy - (153 * mp + 2) // 5 + 1
		m = if (mp < 10) mp + 3 else mp - 9
		year = if (m <= 2) y + 1 else y
		hour = (rem_ms // 3_600_000).to_u8_wrap()
		rem_h = rem_ms.rem_by(3_600_000)
		minute = (rem_h // 60_000).to_u8_wrap()
		rem_m = rem_h.rem_by(60_000)
		second = (rem_m // 1000).to_u8_wrap()
		millisecond = rem_m.rem_by(1000).to_u16_wrap()
		CivilDateTime.{
			year: year.to_i32_wrap(),
			month: m.to_u8_wrap(),
			day: d.to_u8_wrap(),
			hour,
			minute,
			second,
			millisecond,
		}
	}

	## Convert proleptic Gregorian UTC civil date and time back to signed Unix
	## milliseconds using Howard Hinnant's O(1) `days_from_civil` algorithm.
	unix_ms_from_utc : CivilDateTime -> I64
	unix_ms_from_utc = |dt| {
		m = dt.month.to_i64()
		d = dt.day.to_i64()
		y = if (m <= 2) dt.year.to_i64() - 1 else dt.year.to_i64()
		era = floor_div_i64(y, 400)
		yoe = y - era * 400
		mp = if (m > 2) m - 3 else m + 9
		doy = (153 * mp + 2) // 5 + d - 1
		doe = yoe * 365 + yoe // 4 - yoe // 100 + doy
		days = era * 146_097 + doe - 719_468
		time_ms = dt.hour.to_i64() * 3_600_000 + dt.minute.to_i64() * 60_000 + dt.second.to_i64() * 1000 + dt.millisecond.to_i64()
		days * 86_400_000 + time_ms
	}

	## Format a Unix millisecond timestamp as a concise chart axis tick label at
	## the given [TimeTickUnit] and optional fixed minute offset from UTC.
	time_tick : I64, TimeTickUnit, TimeTickProps -> Str
	time_tick = |unix_ms, unit, props| {
		shifted = unix_ms + props.offset_minutes.to_i64() * 60_000
		dt = Format.utc_from_unix_ms(shifted)
		is_iso = props.locale.locale_tag == "und"
		match unit {
			Millisecond => "${pad2(dt.hour.to_u64())}:${pad2(dt.minute.to_u64())}:${pad2(dt.second.to_u64())}.${pad3(dt.millisecond.to_u64())}"
			Second => "${pad2(dt.hour.to_u64())}:${pad2(dt.minute.to_u64())}:${pad2(dt.second.to_u64())}"
			Minute => "${pad2(dt.hour.to_u64())}:${pad2(dt.minute.to_u64())}"
			Hour => "${pad2(dt.hour.to_u64())}:00"
			Day =>
				if is_iso {
					"${pad2(dt.month.to_u64())}-${pad2(dt.day.to_u64())}"
				} else {
					"${month_short_name(dt.month)} ${dt.day.to_str()}"
				}
			Month =>
				if is_iso {
					"${format_year(dt.year)}-${pad2(dt.month.to_u64())}"
				} else {
					"${month_short_name(dt.month)} ${format_year(dt.year)}"
				}
			Quarter => {
				q = ((dt.month.to_u64().max(1) - 1) // 3) + 1
				"Q${q.to_str()} ${format_year(dt.year)}"
			}
			Year => format_year(dt.year)
		}
	}

	## Format a Unix millisecond timestamp as an ISO-8601 calendar date (`"YYYY-MM-DD"`).
	date_iso : I64, DateIsoProps -> Str
	date_iso = |unix_ms, props| {
		shifted = unix_ms + props.offset_minutes.to_i64() * 60_000
		dt = Format.utc_from_unix_ms(shifted)
		"${format_year(dt.year)}-${pad2(dt.month.to_u64())}-${pad2(dt.day.to_u64())}"
	}

	## Quote and escape a single CSV field according to RFC 4180. When
	## `excel_formula_guard` is `True`, cells starting with `=`, `+`, `-`, `@`,
	## `\t`, or `\r` are prefixed with `'` and quoted to block spreadsheet
	## formula injection.
	csv_field : Str, CsvProps -> Str
	csv_field = |raw, props| Csv.field(
		raw,
		{
			delimiter: resolve_csv_delimiter(props.delimiter),
			guard: if (props.excel_formula_guard) Guard else Literal,
		},
	)

	## Serialize a list of cell strings into one RFC 4180 CSV row.
	csv_row : List(Str), CsvProps -> Str
	csv_row = |cells, props| {
		delim = resolve_csv_delimiter(props.delimiter)
		Str.join_with(cells.map(|cell| Format.csv_field(cell, props)), delim)
	}

	## Serialize column headers and data rows into an RFC 4180 CSV table string.
	csv_table : List(Str), List(List(Str)), CsvProps -> Str
	csv_table = |headers, rows, props| {
		eol = match props.line_ending {
			Lf => "\n"
			CrLf => "\r\n"
		}
		header_row = Format.csv_row(headers, props)
		body_rows = rows.map(|row| Format.csv_row(row, props))
		all_rows = if (headers.is_empty()) body_rows else [header_row].concat(body_rows)
		Str.join_with(all_rows, eol)
	}

	## Serialize column headers and data rows into a tab-separated (TSV) string
	## with `\n` line endings.
	tsv_table : List(Str), List(List(Str)) -> Str
	tsv_table = |headers, rows| Format.csv_table(headers, rows, { delimiter: Tab, line_ending: Lf })
}

# ---------------------------------------------------------------------------
# Internal helpers

unicode_minus : Str
unicode_minus = "\u(2212)"

minus_glyph_str : Format.MinusGlyph, Str -> Str
minus_glyph_str = |glyph, locale_neg| match glyph {
	AsciiHyphen => if (locale_neg.is_empty()) "-" else locale_neg
	UnicodeMinus => unicode_minus
}

sign_prefix : Bool, Bool, Format.SignDisplay, Format.MinusGlyph, Str -> Str
sign_prefix = |is_neg, is_zero, mode, glyph, locale_neg|
	match mode {
		NeverSign => ""
		AutoSign => if (is_neg and !is_zero) minus_glyph_str(glyph, locale_neg) else ""
		AlwaysSign =>
			if is_neg and !is_zero {
				minus_glyph_str(glyph, locale_neg)
			} else {
				"+"
			}
		ExceptZeroSign =>
			if is_zero {
				""
			} else if is_neg {
				minus_glyph_str(glyph, locale_neg)
			} else {
				"+"
			}
	}

pow10_u64 : U8 -> U64
pow10_u64 = |exp| {
	var $acc = 1.U64
	var $i = 0.U8
	while $i < exp {
		$acc = $acc * 10
		$i = $i + 1
	}
	$acc
}

pow10_f64 : U8 -> F64
pow10_f64 = |exp| pow10_u64(exp).to_f64()

## Floor a non-negative finite F64 that fits within signed I64 range.
floor_non_neg_u64 : F64 -> U64
floor_non_neg_u64 = |x| {
	rounded = x.round_to_i64_try() ?? 0
	floored = if (rounded.to_f64() > x) rounded - 1 else rounded
	if (floored <= 0) 0 else floored.to_u64_wrap()
}

## Round a non-negative finite F64 (assumed < 9e15) to U64 under the requested mode.
round_non_neg_u64 : F64, Format.RoundingMode -> U64
round_non_neg_u64 = |x, mode| {
	fl = floor_non_neg_u64(x)
	frac = x - fl.to_f64()
	eps = 1.0e-11
	match mode {
		Truncate => fl
		HalfUp => if (frac >= 0.5 - eps) fl + 1 else fl
		HalfEven =>
			if (frac - 0.5).abs() <= eps {
				if (fl.rem_by(2) == 0) fl else fl + 1
			} else if frac > 0.5 {
				fl + 1
			} else {
				fl
			}
	}
}

## Format a non-negative finite F64 into `(int_digits, frac_digits, is_zero)`.
format_abs_decimal : F64, U8, U8, Format.RoundingMode -> (Str, Str, Bool)
format_abs_decimal = |abs_val, min_d, max_d, mode| {
	scale_u = pow10_u64(max_d)
	scale_f = scale_u.to_f64()
	scaled = abs_val * scale_f
	if scaled >= 9_000_000_000_000_000.0 and abs_val < 9_000_000_000_000_000.0 {
		# Scaling the whole number can erase the fraction. Round the fraction
		# separately and carry a full unit into the integral part.
		whole = floor_non_neg_u64(abs_val)
		fraction = round_non_neg_u64((abs_val - whole.to_f64()) * scale_f, mode)
		digits = pad_left_zeros((fraction % scale_u).to_str(), max_d.to_u64())
		((whole + fraction // scale_u).to_str(), trim_trailing_zeros(digits, min_d.to_u64()), Bool.False)
	} else if scaled < 9_000_000_000_000_000.0 {
		rounded = round_non_neg_u64(scaled, mode)
		if rounded == 0 {
			zeros = repeat_char('0', min_d.to_u64())
			("0", zeros, Bool.True)
		} else {
			int_part = rounded // scale_u
			frac_part = rounded.rem_by(scale_u)
			frac_str =
				if max_d == 0 {
					""
				} else {
					padded = pad_left_zeros(frac_part.to_str(), max_d.to_u64())
					trim_trailing_zeros(padded, min_d.to_u64())
				}
			(int_part.to_str(), frac_str, Bool.False)
		}
	} else {
		# Very large magnitude: extract integer digits safely without U64 overflow.
		int_digits = large_abs_f64_digits(abs_val)
		zeros = repeat_char('0', min_d.to_u64())
		(int_digits, zeros, int_digits == "0")
	}
}

large_abs_f64_digits : F64 -> Str
large_abs_f64_digits = |abs_val| {
	# Reduce by chunks of 10^9 so every step stays exact in F64 and fits U64.
	var $chunks = []
	var $rem = abs_val
	var $guard = 0.U64
	while $rem >= 1_000_000_000.0 and $guard < 40 {
		q = floor_large_div($rem, 1_000_000_000.0)
		r = ($rem - q * 1_000_000_000.0).max(0.0)
		chunk_val = round_non_neg_u64(r, HalfUp).min(999_999_999)
		$chunks = $chunks.append(pad_left_zeros(chunk_val.to_str(), 9))
		$rem = q
		$guard = $guard + 1
	}
	lead = round_non_neg_u64($rem, HalfUp).to_str()
	Str.join_with([lead].concat(reverse_list($chunks)), "")
}

floor_large_div : F64, F64 -> F64
floor_large_div = |x, divisor| {
	q = x / divisor
	if q < 9_000_000_000_000_000.0 {
		floor_non_neg_u64(q).to_f64()
	} else {
		# Above 2^53, IEEE-754 F64 values are already exact integers.
		q
	}
}

abs_i64_u64 : I64 -> U64
abs_i64_u64 = |v|
	if v >= 0 {
		v.to_u64_wrap()
	} else if v == I64.lowest {
		9_223_372_036_854_775_808.U64
	} else {
		(0 - v).to_u64_wrap()
	}

reverse_list : List(a) -> List(a)
reverse_list = |items| {
	n = items.len()
	var $out = List.with_capacity(n)
	var $i = n
	while $i > 0 {
		$i = $i - 1
		match items.get($i) {
			Ok(item) => {
				$out = $out.append(item)
			}
			Err(_) => {}
		}
	}
	$out
}

abs_i64_digits : I64 -> Str
abs_i64_digits = |v| abs_i64_u64(v).to_str()

## Parse Windows LOCALE_SGROUPING string (e.g. "3;0", "3;2;0", "0", "3").
parse_grouping : Str -> { sizes : List(U64), repeat_last : Bool }
parse_grouping = |spec| {
	if spec.is_empty() or spec == "0" {
		return { sizes: [], repeat_last: Bool.False }
	}
	parts = spec.split_on(";")
	var $sizes = []
	var $repeat = Bool.False
	for part in parts {
		trimmed = part.trim()
		if trimmed == "0" {
			$repeat = Bool.True
		} else {
			match U64.from_str(trimmed) {
				Ok(n) if n > 0 => {
					$sizes = $sizes.append(n)
				}
				_ => {}
			}
		}
	}
	{ sizes: $sizes, repeat_last: $repeat }
}

apply_grouping : Str, Format.LocaleInfo -> Str
apply_grouping = |digits, locale| {
	if locale.grouping_separator.is_empty() {
		return digits
	}
	{ sizes, repeat_last } = parse_grouping(locale.grouping)
	if sizes.is_empty() {
		return digits
	}
	bytes = digits.to_utf8()
	n = bytes.len()
	first_size = sizes.get(0) ?? 3
	if n <= first_size {
		return digits
	}
	sep_bytes = locale.grouping_separator.to_utf8()
	var $rev_out = List.with_capacity(n + n // 3 * sep_bytes.len())
	var $pos = n
	var $group_idx = 0.U64
	var $in_group = 0.U64
	var $active_size = first_size
	var $grouping_active = Bool.True
	while $pos > 0 {
		$pos = $pos - 1
		byte = bytes.get($pos) ?? '0'
		if $grouping_active and $in_group == $active_size {
			var $s = sep_bytes.len()
			while $s > 0 {
				$s = $s - 1
				$rev_out = $rev_out.append(sep_bytes.get($s) ?? ',')
			}
			$in_group = 0
			if $group_idx + 1 < sizes.len() {
				$group_idx = $group_idx + 1
				$active_size = sizes.get($group_idx) ?? $active_size
			} else if !repeat_last {
				$grouping_active = Bool.False
			}
		}
		$rev_out = $rev_out.append(byte)
		$in_group = $in_group + 1
	}
	Str.from_utf8_lossy(reverse_list($rev_out))
}

compact_scale : F64, U8, Format.CompactBase -> (F64, Str)
compact_scale = |abs_val, max_d, base| {
	units = match base {
		DecimalSi => ["", "K", "M", "G", "T", "P"]
		FinancialShort => ["", "K", "M", "B", "T", "Q"]
	}
	var $val = abs_val
	var $idx = 0.U64
	while $val >= 1000.0 and $idx + 1 < units.len() {
		$val = $val / 1000.0
		$idx = $idx + 1
	}
	# Promote boundary cases like 999_950 (999.95K -> 1M) when rounding crosses 1000.
	if $idx + 1 < units.len() {
		scale_f = pow10_f64(max_d)
		rounded = round_non_neg_u64($val * scale_f, HalfUp).to_f64() / scale_f
		if rounded >= 1000.0 {
			$val = $val / 1000.0
			$idx = $idx + 1
		}
	}
	($val, units.get($idx) ?? "")
}

compact_effective_decimals : F64, U8, U8, Bool -> U8
compact_effective_decimals = |scaled, max_d, sig_digits, is_plain| {
	int_digits =
		if scaled >= 100.0 {
			3.U8
		} else if scaled >= 10.0 {
			2.U8
		} else {
			1.U8
		}
	if is_plain and scaled >= 100.0 {
		0
	} else if sig_digits > int_digits {
		(sig_digits - int_digits).min(max_d)
	} else {
		0
	}
}

## Place currency symbol according to Windows LOCALE_ICURRENCY:
## 0 = "$1.1", 1 = "1.1$", 2 = "$ 1.1", 3 = "1.1 $"
place_currency : Str, Str, U8 -> Str
place_currency = |num, sym, pos_fmt|
	if sym.is_empty() {
		num
	} else if pos_fmt == 0 {
		"${sym}${num}"
	} else if pos_fmt == 1 {
		"${num}${sym}"
	} else if pos_fmt == 2 {
		"${sym} ${num}"
	} else {
		"${num} ${sym}"
	}

format_zero_percent : U8, Format.LocaleInfo -> Str
format_zero_percent = |dec, locale| {
	num = Format.number(0.0, { locale, min_decimals: dec, max_decimals: dec, grouping: Bool.False })
	"${num}${locale.percent_symbol}"
}

pad_left_zeros : Str, U64 -> Str
pad_left_zeros = |s, width| {
	len = s.to_utf8().len()
	if len >= width {
		s
	} else {
		"${repeat_char('0', width - len)}${s}"
	}
}

trim_trailing_zeros : Str, U64 -> Str
trim_trailing_zeros = |s, min_len| {
	bytes = s.to_utf8()
	var $end = bytes.len()
	while $end > min_len and bytes.get($end - 1) == Ok('0') {
		$end = $end - 1
	}
	Str.from_utf8_lossy(bytes.take_first($end))
}

repeat_char : U8, U64 -> Str
repeat_char = |ch, count| {
	var $out = List.with_capacity(count)
	var $i = 0.U64
	while $i < count {
		$out = $out.append(ch)
		$i = $i + 1
	}
	Str.from_utf8_lossy($out)
}

pad2 : U64 -> Str
pad2 = |n| if (n < 10) "0${n.to_str()}" else n.to_str()

pad3 : U64 -> Str
pad3 = |n|
	if n < 10 {
		"00${n.to_str()}"
	} else if n < 100 {
		"0${n.to_str()}"
	} else {
		n.to_str()
	}

format_year : I32 -> Str
format_year = |y|
	if y < 0 {
		abs_y = abs_i64_u64(y.to_i64())
		"-${pad_left_zeros(abs_y.to_str(), 4)}"
	} else {
		pad_left_zeros(y.to_i64().to_u64_wrap().to_str(), 4)
	}

month_short_name : U8 -> Str
month_short_name = |m| match m {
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
	_ => "???"
}

## Euclidean floor division for positive divisor `b > 0`.
floor_div_i64 : I64, I64 -> I64
floor_div_i64 = |a, b| {
	q = a // b
	r = a - q * b
	if (r < 0) q - 1 else q
}

resolve_csv_delimiter : [Comma, Tab, LocaleListSep(Format.LocaleInfo), CustomDelimiter(Str)] -> Str
resolve_csv_delimiter = |d| match d {
	Comma => ","
	Tab => "\t"
	LocaleListSep(locale) => if (locale.list_separator.is_empty()) "," else locale.list_separator
	CustomDelimiter(s) => s
}

# ---------------------------------------------------------------------------
# Expect tests

## Locale-aware number formatting handles grouping, negatives, -0.0, NaN/Inf, and rounding modes.
expect {
	nan = 0.0 / 0.0
	pos_inf = 1.0 / 0.0
	neg_inf = -1.0 / 0.0
	Format.number(1_234_567.89, {}) == "1,234,567.89"
		and Format.number(1_234_567.89, { locale: Format.de_de }) == "1.234.567,89"
		and Format.number(1_234_567.89, { locale: Format.iso }) == "1234567.89"
		and Format.number(-42.5, { minus: UnicodeMinus }) == "−42.5"
		and Format.number(-0.0, { min_decimals: 2, max_decimals: 2 }) == "0.00"
		and Format.number(42.0, { sign: AlwaysSign }) == "+42"
		and Format.number(0.0, { sign: ExceptZeroSign }) == "0"
		and Format.number(nan, {}) == "—"
		and Format.number(pos_inf, { non_finite: "N/A" }) == "N/A"
		and Format.number(neg_inf, {}) == "—"
}

## Rounding modes distinguish HalfEven (banker's rounding), HalfUp, and Truncate on exact ties.
expect {
	Format.number(2.5, { max_decimals: 0, rounding: HalfEven }) == "2"
		and Format.number(3.5, { max_decimals: 0, rounding: HalfEven }) == "4"
		and Format.number(2.5, { max_decimals: 0, rounding: HalfUp }) == "3"
		and Format.number(2.9, { max_decimals: 0, rounding: Truncate }) == "2"
}

## Variable digit grouping supports Indian LOCALE_SGROUPING ("3;2;0") as well as standard 3-digit grouping.
expect {
	en_in : Format.LocaleInfo
	en_in = System.LocaleInfo.{
		locale_tag: "en-IN",
		decimal_separator: ".",
		grouping_separator: ",",
		grouping: "3;2;0",
		currency_symbol: "₹",
		currency_decimals: 2,
		currency_positive_format: 0,
		currency_negative_format: 1,
		negative_sign: "-",
		list_separator: ",",
		short_date_pattern: "dd-MM-yyyy",
		short_time_pattern: "HH:mm",
		percent_symbol: "%",
		first_day_of_week: 0,
	}
	Format.integer(1_234_567, { locale: en_in }) == "12,34,567"
		and Format.integer(-1_234_567, {}) == "-1,234,567"
		and Format.integer(0, { sign: AlwaysSign }) == "+0"
		and Format.integer(I64.lowest, { grouping: Bool.False }) == "-9223372036854775808"
}

## Compact formatting produces human-readable financial/SI suffixes and promotes boundary transitions.
expect {
	Format.compact(1_240.0, {}) == "1.2K"
		and Format.compact(4_520_000.0, { prefix: "$" }) == "$4.5M"
		and Format.compact(-820.0, {}) == "-820"
		and Format.compact(1_240.0, { locale: Format.de_de }) == "1,2K"
		and Format.compact(999_950.0, {}) == "1M"
		and Format.compact(2_500_000_000.0, { base: FinancialShort }) == "2.5B"
		and Format.compact(2_500_000_000.0, { base: DecimalSi }) == "2.5G"
}

## Currency supports locale placement, grouping, compact mode, and accounting parentheses.
expect {
	Format.currency(1234.5, {}) == "$1,234.50"
		and Format.currency(-1234.5, {}) == "-$1,234.50"
		and Format.currency(-1234.5, { negative: AccountingParens }) == "($1,234.50)"
		and Format.currency(4_500_000.0, { compact: Bool.True }) == "$4.5M"
		and Format.currency(1234.5, { locale: Format.de_de }) == "1.234,50 €"
		and Format.currency(1234.5, { locale: Format.en_gb }) == "£1,234.50"
		and Format.currency(1234.5, { locale: Format.ja_jp, decimals: 0 }) == "¥1,234"
		and Format.currency(1235.5, { locale: Format.ja_jp, decimals: 0 }) == "¥1,236"
}

## Percent and signed delta format unit intervals, already-scaled percentages, and neutral zeros.
expect {
	Format.percent(0.124, {}) == "12.4%"
		and Format.percent(12.4, { scale: AlreadyPercent }) == "12.4%"
		and Format.delta(0.124, {}) == "+12.4%"
		and Format.delta(-0.032, {}) == "−3.2%"
		and Format.delta(0.0, {}) == "0.0%"
		and Format.delta(15.0, { kind: DeltaNumber, decimals: 0 }) == "+15"
		and Format.delta(-25.5, { kind: DeltaCurrency("$"), decimals: 2 }) == "−$25.50"
}

## Byte counts, durations, and relative times format clearly across IEC/SI and compact/clock styles.
expect {
	Format.bytes(512, {}) == "512 B"
		and Format.bytes(1536, { base: BinaryIec }) == "1.5 KiB"
		and Format.bytes(1_500_000, { base: DecimalSi }) == "1.5 MB"
		and Format.duration_ms(450, {}) == "450ms"
		and Format.duration_ms(8_040_000, {}) == "2h 14m"
		and Format.duration_ms(8_040_000, { style: ClockDuration }) == "02:14:00"
		and Format.relative_time_ms({ now_ms: 1_000_000, target_ms: 998_000 }, {}) == "just now"
		and Format.relative_time_ms({ now_ms: 1_000_000, target_ms: 700_000 }, {}) == "5m ago"
		and Format.relative_time_ms({ now_ms: 1_000_000, target_ms: 700_000 }, { style: LongRelative }) == "5 minutes ago"
		and Format.relative_time_ms({ now_ms: 1_000_000, target_ms: 8_200_000 }, { style: LongRelative }) == "in 2 hours"
}

## Hinnant UTC civil calendar round-trips across Unix epoch, leap years (2000, 2024), pre-1970, and far future.
expect {
	epoch = Format.CivilDateTime.{ year: 1970, month: 1, day: 1, hour: 0, minute: 0, second: 0, millisecond: 0 }
	pre_epoch = Format.CivilDateTime.{ year: 1969, month: 12, day: 31, hour: 23, minute: 59, second: 59, millisecond: 999 }
	leap_2000 = Format.CivilDateTime.{ year: 2000, month: 2, day: 29, hour: 12, minute: 30, second: 45, millisecond: 123 }
	leap_2024 = Format.CivilDateTime.{ year: 2024, month: 2, day: 29, hour: 0, minute: 0, second: 0, millisecond: 0 }
	non_leap_1900 = Format.CivilDateTime.{ year: 1900, month: 3, day: 1, hour: 8, minute: 15, second: 0, millisecond: 0 }
	future_2500 = Format.CivilDateTime.{ year: 2500, month: 12, day: 31, hour: 23, minute: 59, second: 59, millisecond: 0 }
	Format.utc_from_unix_ms(0) == epoch
		and Format.unix_ms_from_utc(epoch) == 0
		and Format.utc_from_unix_ms(-1) == pre_epoch
		and Format.unix_ms_from_utc(pre_epoch) == -1
		and Format.utc_from_unix_ms(Format.unix_ms_from_utc(leap_2000)) == leap_2000
		and Format.utc_from_unix_ms(Format.unix_ms_from_utc(leap_2024)) == leap_2024
		and Format.utc_from_unix_ms(Format.unix_ms_from_utc(non_leap_1900)) == non_leap_1900
		and Format.utc_from_unix_ms(Format.unix_ms_from_utc(future_2500)) == future_2500
		and Format.date_iso(0, {}) == "1970-01-01"
		and Format.date_iso(Format.unix_ms_from_utc(leap_2000), {}) == "2000-02-29"
		and Format.time_tick(Format.unix_ms_from_utc(leap_2000), Hour, {}) == "12:00"
		and Format.time_tick(Format.unix_ms_from_utc(leap_2000), Quarter, {}) == "Q1 2000"
		and Format.time_tick(Format.unix_ms_from_utc(leap_2000), Day, { locale: Format.iso }) == "02-29"
}

## RFC 4180 CSV and TSV serializers quote commas, double-quotes, newlines, and guard Excel formulas.
expect {
	Format.csv_row(["North, East", "12\" pipe", "=SUM(A1)"], { excel_formula_guard: Bool.True }) == "\"North, East\",\"12\"\" pipe\",\"'=SUM(A1)\""
		and Format.csv_field("line1\nline2", {}) == "\"line1\nline2\""
		and Format.csv_row(["a", "b"], { delimiter: LocaleListSep(Format.de_de) }) == "a;b"
		and Format.csv_table(["Name", "Value"], [["Alpha", "10"], ["Beta, Jr", "20"]], { line_ending: Lf }) == "Name,Value\nAlpha,10\n\"Beta, Jr\",20"
		and Format.tsv_table(["K", "V"], [["x", "1"]]) == "K\tV\nx\t1"
}

## Number formatting keeps fractions across the whole-number scaling threshold.
expect {
	values = [8999.25, 9000.25, 12345.25, -12345.75]
	values.map(|x| Format.number(x, { max_decimals: 12 })) == ["8,999.25", "9,000.25", "12,345.25", "-12,345.75"]
}

## Currency preserves all requested places on a five-digit amount.
expect Format.currency(12345.75, { decimals: 12 }) == "$12,345.750000000000"
