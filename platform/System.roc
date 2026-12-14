import engine.EngineHost
import Engine
import JobInputHost
import ServiceWire
import WaitHost

## Read clocks and regional settings, measure text and generate random bytes.
##
## **When to use:** Measure elapsed time, format timestamps or size a layout
## using the Windows UI font.
## **Where to start:** Call `System.monotonic` or `System.regional_settings`
## without a grant. Run `System.measure_labels!` and `System.sleep!` in a
## worker with `Grants.workers`.
System := [].{

	## Shape a batch of labels in a worker using the system UI face and tabular
	## digits. The output follows input order in DIPs. Use one batch per layout,
	## with up to 4096 single-line labels and a total encoded size of 1 MiB.
	measure_labels! : List({ text : Str, size : F32 }) => Try(List(F32), [WrongContext, InvalidBatch])
	measure_labels! = |labels| {
		if labels.is_empty() {
			return Ok([])
		}
		if labels.len() > 4096 {
			return Err(InvalidBatch)
		}
		var $packet = []
		for label in labels {
			if !label.size.is_finite() or label.size < 1 or label.size > 512 or label.text.to_utf8().len() + $packet.len() + 8 > 1048576 {
				return Err(InvalidBatch)
			}
			$packet = ServiceWire.put_str(ServiceWire.put_u32($packet, label.size.to_bits()), label.text)
		}
		reply = JobInputHost.label_widths!($packet)
		match reply {
			[0, ..] if reply.len() == 1 + labels.len() * 4 => Ok(labels.map_with_index(|_, i| F32.from_bits(U32.from_le_bytes(reply, 1 + i * 4) ?? 0)))
			[254] => Err(WrongContext)
			_ => Err(InvalidBatch)
		}
	}

	## `Unavailable`: Windows could not supply the value. `Refused`: the request
	## was not admitted or the host could not run it.
	Failure : [Unavailable, Refused]

	## Regional settings run off the UI thread; `TimedOut` means Windows took
	## longer than 15 seconds to answer.
	RegionalFailure : [Unavailable, Refused, TimedOut]

	## Formatting runs off the UI thread; `TimedOut` means Windows took longer
	## than 15 seconds to answer. `TooLarge` means more than 64 instants were
	## passed; `OutsideRange` means a timestamp fell outside Windows' supported
	## date range.
	FormatFailure : [Unavailable, Refused, TimedOut, TooLarge, OutsideRange]

	## Why `secure_random` failed. `TooLarge` means more than 65,536 bytes were requested.
	RandomFailure : [Unavailable, Refused, TooLarge]

	## Why a worker task's clock reading failed: Windows could not supply it
	## (`Unavailable`), or the caller is not a worker task (`WrongContext`).
	JobFailure : [Unavailable, WrongContext]

	## Why a worker task's random bytes were not drawn: more than 65,536 were
	## asked for (`TooLarge`), Windows could not supply them (`Unavailable`),
	## or the caller is not a worker task (`WrongContext`).
	JobRandomFailure : [TooLarge, Unavailable, WrongContext]

	## An elapsed-time mark valid within the current app process. A mark
	## from `monotonic` on the page and one from `monotonic_ms!` in a job
	## share a scale, so either may be compared with the other.
	Mark :: U64.{
		is_eq : Mark, Mark -> Bool
		is_eq = |Mark.(first), Mark.(second)| first == second

		## Measure `later.elapsed_ms_since(earlier)`. Reversing the marks returns `Err(OutOfOrder)`.
		elapsed_ms_since : Mark, Mark -> Try(U64, [OutOfOrder])
		elapsed_ms_since = |Mark.(later), Mark.(earlier)|
			if (later < earlier) Err(OutOfOrder) else Ok(later - earlier)
	}

	## User format locale tag (for example `"en-AU"`) and active Windows time zone name.
	RegionalSettings : { format_locale : Str, zone : [WindowsZone(Str), UnnamedZone] }

	## Formatted date and time strings returned for one timestamp.
	FormattedTime : { date : Str, time : Str }

	## Formatting options for `format_timestamps` (defaults to `Local` and `ShortDate`).
	TimestampProps := { zone : [Local, Utc] ?? Local, date : [ShortDate, LongDate] ?? ShortDate }

	## Windows user locale formatting conventions returned by `GetLocaleInfoEx`.
	## Query once and keep in state so numbers, currencies, CSV delimiters, and
	## short date/time patterns can be formatted synchronously in pure Roc.
	LocaleInfo := {
		locale_tag : Str,
		decimal_separator : Str,
		grouping_separator : Str,
		grouping : Str,
		currency_symbol : Str,
		currency_decimals : U8,
		currency_positive_format : U8,
		currency_negative_format : U8,
		negative_sign : Str,
		list_separator : Str,
		short_date_pattern : Str,
		short_time_pattern : Str,
		percent_symbol : Str,

		## Windows `LOCALE_IFIRSTDAYOFWEEK` convention: `0` = Monday .. `6` = Sunday.
		first_day_of_week : U8,
	}.{

		## Compare all locale formatting conventions for equality.
		is_eq : _
	}

	## Sample Windows' monotonic millisecond clock.
	monotonic : {} -> Engine.Ask(Mark, Failure)
	monotonic = |_| EngineHost.service_ask(
		{
			kind: monotonic_kind,
			payload: [],
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_monotonic,
	)

	## Read Windows' current user format locale and time zone name.
	regional_settings : {} -> Engine.Ask(RegionalSettings, RegionalFailure)
	regional_settings = |_| EngineHost.service_ask(
		{
			kind: regional_kind,
			payload: [],
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_regional,
	)

	## Read Windows' current user locale formatting conventions (`GetLocaleInfoEx`),
	## including numeric separators, digit grouping, currency formatting, negative
	## sign, list/CSV separator, and short date/time patterns.
	locale_info : {} -> Engine.Ask(LocaleInfo, RegionalFailure)
	locale_info = |_| EngineHost.service_ask(
		{
			kind: locale_info_kind,
			payload: [],
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_locale_info,
	)

	## Format up to 64 signed Unix millisecond values in Windows regional settings.
	format_timestamps : List(I64), TimestampProps -> Engine.Ask(List(FormattedTime), FormatFailure)
	format_timestamps = |instants, { zone, date }| {
		too_many = instants.len() > 64
		payload = if too_many {
			[]
		} else {
			zone_byte : U8
			zone_byte = if (zone == Utc) 1 else 0
			date_byte : U8
			date_byte = if (date == LongDate) 1 else 0
			head = ServiceWire.put_u32([zone_byte, date_byte], instants.len().to_u32_wrap())
			instants.fold(head, ServiceWire.put_i64)
		}
		EngineHost.service_ask(
			{
				kind: format_time_kind,
				payload,
				handles: [],
				policy: one_shot_policy,
				local_refusal: if (too_many) Refused([3]) else None,
			},
			read_formatted_times,
		)
	}

	## Draw up to 65,536 fresh bytes from Windows CNG. Zero yields an empty list.
	secure_random : U64 -> Engine.Ask(List(U8), RandomFailure)
	secure_random = |count| EngineHost.service_ask(
		{
			kind: 21,
			payload: if (count > 65_536) [] else ServiceWire.put_u64([1], count),
			handles: [],
			policy: one_shot_policy,
			local_refusal: if (count > 65_536) Refused([2]) else None,
		},
		read_random,
	)

	## In a worker task, draw `count` fresh bytes from Windows CNG, up to
	## 65,536. Zero yields an empty list. The page asks with
	## `secure_random` instead.
	##
	## These job effects (`random_bytes!`, `now_ms!` and `monotonic_ms!`)
	## answer at once and never wait. A worker preparation and the page get
	## `WrongContext`, and nothing happens. A job that calls one is no longer
	## a function of its input alone: run again, it may answer differently.
	## In a spec they are deterministic: each job draws from its own stream,
	## or from a `job-inputs` fixture, and the clocks read the spec's
	## virtual time.
	random_bytes! : U64 => Try(List(U8), JobRandomFailure)
	random_bytes! = |count| job_random(JobInputHost.random!(count))

	## In a worker task, wait at least `ms` milliseconds (at most about 49.7
	## days). While it waits the job holds no worker thread, so other jobs
	## run. A worker preparation and the page get `WrongContext` at once.
	##
	## Sleeping is an effect that waits on the outside world: a job that has
	## slept is never run again from the start, and if the host must stop it
	## for memory it answers `Lost(Interrupted)` (see `Worker`). In a spec the
	## sleep takes real time; the spec's virtual clocks do not move.
	sleep! : U64 => Try({}, [WrongContext])
	sleep! = |ms| job_slept(WaitHost.sleep!(ms))

	## In a worker task, read the wall clock in signed Unix milliseconds.
	now_ms! : () => Try(I64, JobFailure)
	now_ms! = || job_now(JobInputHost.now!())

	## In a worker task, sample the monotonic millisecond clock, as
	## `monotonic` does on the page.
	monotonic_ms! : () => Try(Mark, JobFailure)
	monotonic_ms! = || job_monotonic(JobInputHost.monotonic!())

	## Read a stable 64-character lowercase hex SHA-256 digest derived from
	## Windows' `HKLM\SOFTWARE\Microsoft\Cryptography\MachineGuid` (opened
	## with `KEY_READ | KEY_WOW64_64KEY` so 32-bit and 64-bit views match).
	## Returns `Unavailable` if the registry value cannot be read.
	machine_id : {} -> Engine.Ask(Str, Failure)
	machine_id = |_| EngineHost.service_ask(
		{
			kind: machine_id_kind,
			payload: [],
			handles: [],
			policy: one_shot_policy,
			local_refusal: None,
		},
		read_machine_id,
	)
}

monotonic_kind : U16
monotonic_kind = 42

regional_kind : U16
regional_kind = 43

format_time_kind : U16
format_time_kind = 44

machine_id_kind : U16
machine_id_kind = 61

locale_info_kind : U16
locale_info_kind = 62

one_shot_policy : EngineHost.ServicePolicy
one_shot_policy = { dispose: Cancel, supersede: Cancel, keep_current: Allow, delivery: OneShot, exclusive: 0 }

read_monotonic : EngineHost.ServiceOutcome -> Try(System.Mark, System.Failure)
read_monotonic = |outcome| match outcome {
	Answered({ tag: 44, payload: [0, .. as rest], handles: [] }) if rest.len() == 8 =>
		Ok(System.Mark.(ServiceWire.get_u64(rest, 0) ?? crash "contract: malformed monotonic result"))
	Answered({ tag: 44, payload: [1], handles: [] }) => Err(Unavailable)
	Answered({ tag: 44, payload: [2], handles: [] }) | Refused => Err(Refused)
	_ => crash "contract: monotonic clock received an unrelated result"
}

## What a job's clock or random effect answered when it did not answer a
## value: a spec's simulation code (160-175) reads as `Unavailable`.
job_failure : List(U8), Str -> [TooLarge, Unavailable, WrongContext]
job_failure = |answer, what| match answer {
	[108] => TooLarge
	[109] => Unavailable
	[code] if code >= 160 and code <= 175 => Unavailable
	[254] => WrongContext
	_ => crash "contract: ${what} received an unrelated answer"
}

job_slept : List(U8) -> Try({}, [WrongContext])
job_slept = |answer| match answer {
	[] => Ok({})
	[254] => Err(WrongContext)
	_ => crash "contract: System.sleep! received an unrelated answer"
}

job_random : List(U8) -> Try(List(U8), System.JobRandomFailure)
job_random = |answer| match answer {
	[0, .. as bytes] => Ok(bytes)
	_ => Err(job_failure(answer, "System.random_bytes!"))
}

job_now : List(U8) -> Try(I64, System.JobFailure)
job_now = |answer| match answer {
	[0, .. as rest] if rest.len() == 8 => Ok(ServiceWire.get_i64(rest, 0) ?? crash "contract: malformed wall clock answer")
	_ =>
		match job_failure(answer, "System.now_ms!") {
			WrongContext => Err(WrongContext)
			Unavailable => Err(Unavailable)
			TooLarge => crash "contract: System.now_ms! received an unrelated answer"
		}
}

job_monotonic : List(U8) -> Try(System.Mark, System.JobFailure)
job_monotonic = |answer| match answer {
	[0, .. as rest] if rest.len() == 8 => Ok(System.Mark.(ServiceWire.get_u64(rest, 0) ?? crash "contract: malformed monotonic answer"))
	_ =>
		match job_failure(answer, "System.monotonic_ms!") {
			WrongContext => Err(WrongContext)
			Unavailable => Err(Unavailable)
			TooLarge => crash "contract: System.monotonic_ms! received an unrelated answer"
		}
}

read_regional : EngineHost.ServiceOutcome -> Try(System.RegionalSettings, System.RegionalFailure)
read_regional = |outcome| match outcome {
	Answered({ tag: 45, payload: [0, .. as rest], handles: [] }) =>
		Ok(decode_regional(rest) ?? crash "contract: malformed regional settings result")
	Answered({ tag: 45, payload: [1], handles: [] }) => Err(Unavailable)
	Answered({ tag: 45, payload: [2], handles: [] }) | Refused => Err(Refused)
	Answered({ tag: 45, payload: [5], handles: [] }) => Err(TimedOut)
	_ => crash "contract: regional settings received an unrelated result"
}

WireDecodeError : [Wire(ServiceWire.WireError), TrailingBytes]

decode_regional : List(U8) -> Try(System.RegionalSettings, WireDecodeError)
decode_regional = |bytes| {
	(locale, after_locale) = ServiceWire.get_str(bytes, 0) ? |err| Wire(err)
	(zone, end) = ServiceWire.get_str(bytes, after_locale) ? |err| Wire(err)
	if end != bytes.len() {
		return Err(TrailingBytes)
	}
	Ok({ format_locale: locale, zone: if (zone.is_empty()) UnnamedZone else WindowsZone(zone) })
}

read_formatted_times : EngineHost.ServiceOutcome -> Try(List(System.FormattedTime), System.FormatFailure)
read_formatted_times = |outcome| match outcome {
	LocalRefused([3]) | Answered({ tag: 46, payload: [3], handles: [] }) => Err(TooLarge)
	Answered({ tag: 46, payload: [0, .. as rest], handles: [] }) =>
		Ok(decode_formatted_times(rest) ?? crash "contract: malformed formatted timestamps result")
	Answered({ tag: 46, payload: [1], handles: [] }) => Err(Unavailable)
	Answered({ tag: 46, payload: [2], handles: [] }) | Refused => Err(Refused)
	Answered({ tag: 46, payload: [4], handles: [] }) => Err(OutsideRange)
	Answered({ tag: 46, payload: [5], handles: [] }) => Err(TimedOut)
	_ => crash "contract: timestamp formatting received an unrelated result"
}

decode_formatted_times : List(U8) -> Try(List(System.FormattedTime), WireDecodeError)
decode_formatted_times = |bytes| {
	count = (ServiceWire.get_u32(bytes, 0) ? |_| Wire(ShortOperand)).to_u64()
	var $at = 4.U64
	var $parts = []
	while $parts.len() < count {
		(date, after_date) = ServiceWire.get_str(bytes, $at) ? |err| Wire(err)
		(time, after_time) = ServiceWire.get_str(bytes, after_date) ? |err| Wire(err)
		$parts = $parts.append({ date, time })
		$at = after_time
	}
	if $at != bytes.len() {
		return Err(TrailingBytes)
	}
	Ok($parts)
}

read_random : EngineHost.ServiceOutcome -> Try(List(U8), System.RandomFailure)
read_random = |outcome| match outcome {
	Answered({ tag: 28, payload, handles: [] }) => Ok(payload)
	LocalRefused([2]) | Answered({ tag: 30, payload: [2], handles: [] }) => Err(TooLarge)
	Refused | Answered({ tag: 30, payload: [5], handles: [] }) => Err(Refused)
	Answered({ tag: 30, payload: [1], handles: [] }) | Answered({ tag: 30, payload: [6], handles: [] }) => Err(Unavailable)
	_ => crash "contract: secure random received an unrelated result"
}

read_machine_id : EngineHost.ServiceOutcome -> Try(Str, System.Failure)
read_machine_id = |outcome| match outcome {
	Answered({ tag: 86, payload: [0, .. as rest], handles: [] }) =>
		Ok(decode_machine_id(rest) ?? crash "contract: malformed machine id result")
	Answered({ tag: 86, payload: [1], handles: [] }) => Err(Unavailable)
	Answered({ tag: 86, payload: [2], handles: [] }) | Refused => Err(Refused)
	_ => crash "contract: machine id received an unrelated result"
}

decode_machine_id : List(U8) -> Try(Str, WireDecodeError)
decode_machine_id = |bytes| {
	(fingerprint, end) = ServiceWire.get_str(bytes, 0) ? |err| Wire(err)
	if end != bytes.len() {
		return Err(TrailingBytes)
	}
	Ok(fingerprint)
}

read_locale_info : EngineHost.ServiceOutcome -> Try(System.LocaleInfo, System.RegionalFailure)
read_locale_info = |outcome| match outcome {
	Answered({ tag: 87, payload: [0, .. as rest], handles: [] }) =>
		Ok(decode_locale_info(rest) ?? crash "contract: malformed locale info result")
	Answered({ tag: 87, payload: [1], handles: [] }) => Err(Unavailable)
	Answered({ tag: 87, payload: [2], handles: [] }) | Refused => Err(Refused)
	Answered({ tag: 87, payload: [5], handles: [] }) => Err(TimedOut)
	_ => crash "contract: locale info received an unrelated result"
}

decode_locale_info : List(U8) -> Try(System.LocaleInfo, WireDecodeError)
decode_locale_info = |bytes| {
	(locale_tag, at1) = ServiceWire.get_str(bytes, 0) ? |err| Wire(err)
	(decimal_separator, at2) = ServiceWire.get_str(bytes, at1) ? |err| Wire(err)
	(grouping_separator, at3) = ServiceWire.get_str(bytes, at2) ? |err| Wire(err)
	(grouping, at4) = ServiceWire.get_str(bytes, at3) ? |err| Wire(err)
	(currency_symbol, at5) = ServiceWire.get_str(bytes, at4) ? |err| Wire(err)
	currency_decimals = bytes.get(at5) ? |_| Wire(ShortOperand)
	currency_positive_format = bytes.get(at5 + 1) ? |_| Wire(ShortOperand)
	currency_negative_format = bytes.get(at5 + 2) ? |_| Wire(ShortOperand)
	(negative_sign, at6) = ServiceWire.get_str(bytes, at5 + 3) ? |err| Wire(err)
	(list_separator, at7) = ServiceWire.get_str(bytes, at6) ? |err| Wire(err)
	(short_date_pattern, at8) = ServiceWire.get_str(bytes, at7) ? |err| Wire(err)
	(short_time_pattern, at9) = ServiceWire.get_str(bytes, at8) ? |err| Wire(err)
	(percent_symbol, at10) = ServiceWire.get_str(bytes, at9) ? |err| Wire(err)
	first_day_of_week = bytes.get(at10) ? |_| Wire(ShortOperand)
	end = at10 + 1
	if end != bytes.len() {
		return Err(TrailingBytes)
	}
	Ok({
		locale_tag,
		decimal_separator,
		grouping_separator,
		grouping,
		currency_symbol,
		currency_decimals,
		currency_positive_format,
		currency_negative_format,
		negative_sign,
		list_separator,
		short_date_pattern,
		short_time_pattern,
		percent_symbol,
		first_day_of_week,
	})
}

expect System.Mark.elapsed_ms_since(System.Mark.(12), System.Mark.(3)) == Ok(9)

## A job's clock and random answers decode to their value or the failure
## the host reported; a spec's simulation code reads as `Unavailable`.
expect {
	random = [job_random([0, 1, 2]), job_random([0]), job_random([108]), job_random([109]), job_random([163]), job_random([254])]
	now = [job_now(ServiceWire.put_i64([0], -5)), job_now([109]), job_now([254])]
	mono = [job_monotonic(ServiceWire.put_u64([0], 42)), job_monotonic([109]), job_monotonic([254])]
	slept = [job_slept([]), job_slept([254])]
	random == [Ok([1, 2]), Ok([]), Err(TooLarge), Err(Unavailable), Err(Unavailable), Err(WrongContext)]
		and slept == [Ok({}), Err(WrongContext)]
		and now == [Ok(-5), Err(Unavailable), Err(WrongContext)]
		and mono == [Ok(System.Mark.(42)), Err(Unavailable), Err(WrongContext)]
}
expect System.Mark.elapsed_ms_since(System.Mark.(3), System.Mark.(12)) == Err(OutOfOrder)

expect read_monotonic(Answered({ tag: 44, payload: ServiceWire.put_u64([0], 98765), handles: [] })) == Ok(System.Mark.(98765))
expect read_regional(Answered({ tag: 45, payload: ServiceWire.put_str(ServiceWire.put_str([0], "en-AU"), "AUS Eastern Standard Time"), handles: [] })) == Ok({ format_locale: "en-AU", zone: WindowsZone("AUS Eastern Standard Time") })
expect read_formatted_times(Answered({ tag: 46, payload: ServiceWire.put_str(ServiceWire.put_str(ServiceWire.put_u32([0], 1), "1/12/2026"), "9:30 AM"), handles: [] })) == Ok([{ date: "1/12/2026", time: "9:30 AM" }])
expect {
	fingerprint = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
	read_machine_id(Answered({ tag: 86, payload: ServiceWire.put_str([0], fingerprint), handles: [] })) == Ok(fingerprint)
}

## Failures decode to the case the host reported, including timeouts.
expect {
	answer = |tag, code| Answered({ tag, payload: [code], handles: [] })
	regional = [1, 2, 5].map(|code| read_regional(answer(45, code)))
	locale = [read_locale_info(answer(87, 1)), read_locale_info(answer(87, 2)), read_locale_info(Refused), read_locale_info(answer(87, 5))]
	formatted = [1, 2, 3, 4, 5].map(|code| read_formatted_times(answer(46, code)))
	machine = [read_machine_id(answer(86, 1)), read_machine_id(answer(86, 2)), read_machine_id(Refused)]
	regional == [Err(Unavailable), Err(Refused), Err(TimedOut)]
		and locale == [Err(Unavailable), Err(Refused), Err(Refused), Err(TimedOut)]
		and formatted == [Err(Unavailable), Err(Refused), Err(TooLarge), Err(OutsideRange), Err(TimedOut)]
		and read_monotonic(answer(44, 1)) == Err(Unavailable)
		and machine == [Err(Unavailable), Err(Refused), Err(Refused)]
		and [1, 2, 5, 6].map(|code| read_random(answer(30, code))) == [Err(Unavailable), Err(TooLarge), Err(Refused), Err(Unavailable)]
}

## A locale info answer decodes all fourteen Windows formatting fields including UTF-8 currency symbols.
expect {
	body =
		[]
			|> ServiceWire.put_str("de-DE")
			|> ServiceWire.put_str(",")
			|> ServiceWire.put_str(".")
			|> ServiceWire.put_str("3;0")
			|> ServiceWire.put_str("€")
			|> List.append(2)
			|> List.append(3)
			|> List.append(8)
			|> ServiceWire.put_str("-")
			|> ServiceWire.put_str(";")
			|> ServiceWire.put_str("dd.MM.yyyy")
			|> ServiceWire.put_str("HH:mm")
			|> ServiceWire.put_str("%")
			|> List.append(0)
	expected : System.LocaleInfo
	expected = {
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
	read_locale_info(Answered({ tag: 87, payload: [0].concat(body), handles: [] })) == Ok(expected)
}

## Malformed locale info wire payloads return structured decode errors rather than silently truncating.
expect {
	valid =
		[]
			|> ServiceWire.put_str("en-AU")
			|> ServiceWire.put_str(".")
			|> ServiceWire.put_str(",")
			|> ServiceWire.put_str("3;0")
			|> ServiceWire.put_str("$")
			|> List.append(2)
			|> List.append(0)
			|> List.append(1)
			|> ServiceWire.put_str("-")
			|> ServiceWire.put_str(",")
			|> ServiceWire.put_str("d/MM/yyyy")
			|> ServiceWire.put_str("h:mm tt")
			|> ServiceWire.put_str("%")
			|> List.append(0)
	short_numeric =
		[]
			|> ServiceWire.put_str("en-AU")
			|> ServiceWire.put_str(".")
			|> ServiceWire.put_str(",")
			|> ServiceWire.put_str("3;0")
			|> ServiceWire.put_str("$")
			|> List.append(2)
	invalid_utf8 = ServiceWire.put_u32([], 2).concat([0xff, 0xfe])
	decode_locale_info([]) == Err(Wire(ShortOperand))
		and decode_locale_info(short_numeric) == Err(Wire(ShortOperand))
		and decode_locale_info(invalid_utf8) == Err(Wire(InvalidUtf8))
		and decode_locale_info(valid.drop_last(1)) == Err(Wire(ShortOperand))
		and decode_locale_info(valid.drop_last(2)) == Err(Wire(ShortText))
		and decode_locale_info(valid.append(0)) == Err(TrailingBytes)
}
