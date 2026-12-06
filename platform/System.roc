import engine.EngineHost
import Engine
import ServiceWire

## Native Windows clocks, regional presentation, secure entropy, and machine identity.
System := [].{

	## `Unavailable`: Windows could not supply the value. `Refused`: the request
	## was not admitted or the host could not run it.
	Failure : [Unavailable, Refused]

	## Regional settings run off the UI thread; `TimedOut` means Windows took
	## longer than 15 seconds to answer.
	RegionalFailure : [Unavailable, Refused, TimedOut]

	## Formatting runs off the UI thread; `TimedOut` means Windows took longer
	## than 15 seconds to answer.
	FormatFailure : [Unavailable, Refused, TimedOut, TooLarge, OutsideRange]
	RandomFailure : [Unavailable, Refused, TooLarge]

	## An elapsed-time mark valid within the current app process.
	Mark :: U64.{
		is_eq : Mark, Mark -> Bool
		is_eq = |Mark.(first), Mark.(second)| first == second

		elapsed_ms_since : Mark, Mark -> Try(U64, [OutOfOrder])
		elapsed_ms_since = |Mark.(later), Mark.(earlier)|
			if (later < earlier) Err(OutOfOrder) else Ok(later - earlier)
	}

	RegionalSettings : { format_locale : Str, zone : [WindowsZone(Str), UnnamedZone] }
	FormattedTime : { date : Str, time : Str }
	TimestampProps := { zone : [Local, Utc] ?? Local, date : [ShortDate, LongDate] ?? ShortDate }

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

read_regional : EngineHost.ServiceOutcome -> Try(System.RegionalSettings, System.RegionalFailure)
read_regional = |outcome| match outcome {
	Answered({ tag: 45, payload: [0, .. as rest], handles: [] }) =>
		Ok(decode_regional(rest) ?? crash "contract: malformed regional settings result")
	Answered({ tag: 45, payload: [1], handles: [] }) => Err(Unavailable)
	Answered({ tag: 45, payload: [2], handles: [] }) | Refused => Err(Refused)
	Answered({ tag: 45, payload: [5], handles: [] }) => Err(TimedOut)
	_ => crash "contract: regional settings received an unrelated result"
}

decode_regional : List(U8) -> Try(System.RegionalSettings, Str)
decode_regional = |bytes| {
	(locale, after_locale) = ServiceWire.get_str(bytes, 0)?
	(zone, end) = ServiceWire.get_str(bytes, after_locale)?
	if end != bytes.len() {
		return Err("trailing regional settings bytes")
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

decode_formatted_times : List(U8) -> Try(List(System.FormattedTime), Str)
decode_formatted_times = |bytes| {
	count = ServiceWire.get_u32(bytes, 0)?.to_u64()
	var $at = 4.U64
	var $parts = []
	while $parts.len() < count {
		(date, after_date) = ServiceWire.get_str(bytes, $at)?
		(time, after_time) = ServiceWire.get_str(bytes, after_date)?
		$parts = $parts.append({ date, time })
		$at = after_time
	}
	if $at != bytes.len() {
		return Err("trailing formatted timestamp bytes")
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

decode_machine_id : List(U8) -> Try(Str, Str)
decode_machine_id = |bytes| {
	(fingerprint, end) = ServiceWire.get_str(bytes, 0)?
	if end != bytes.len() {
		return Err("trailing machine id bytes")
	}
	Ok(fingerprint)
}

expect System.Mark.elapsed_ms_since(System.Mark.(12), System.Mark.(3)) == Ok(9)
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
	formatted = [1, 2, 3, 4, 5].map(|code| read_formatted_times(answer(46, code)))
	machine = [read_machine_id(answer(86, 1)), read_machine_id(answer(86, 2)), read_machine_id(Refused)]
	regional == [Err(Unavailable), Err(Refused), Err(TimedOut)]
		and formatted == [Err(Unavailable), Err(Refused), Err(TooLarge), Err(OutsideRange), Err(TimedOut)]
		and read_monotonic(answer(44, 1)) == Err(Unavailable)
		and machine == [Err(Unavailable), Err(Refused), Err(Refused)]
		and [1, 2, 5, 6].map(|code| read_random(answer(30, code))) == [Err(Unavailable), Err(TooLarge), Err(Refused), Err(Unavailable)]
}
