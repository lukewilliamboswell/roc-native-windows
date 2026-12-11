import engine.EngineHost
import Engine
import ServiceWire

DeviceWire :: [].{
	Error : [Closed, InvalidSettings, Disconnected, TimedOut, Busy, TooLarge, Unavailable, WrongReportSize, NotGranted, WrongContext]
	Change : [Arrived(Str), Removed(Str)]
	WatchError : [NotGranted, Unavailable, Refused]
	Descriptor : { path : Str, name : Str, maker : Str, vendor : U32, product : U32, page : U32, usage : U32 }

	bytes : List(U8) -> Try(List(U8), Error)
	bytes = |reply| match reply {
		[0, .. as body] => Ok(body)
		[48] => Err(Closed)
		[220] => Err(InvalidSettings)
		[221] => Err(Disconnected)
		[222] => Err(TimedOut)
		[223] => Err(Busy)
		[224] => Err(TooLarge)
		[225] => Err(Unavailable)
		[226] => Err(WrongReportSize)
		[253] => Err(NotGranted)
		[254] => Err(WrongContext)
		_ => crash "contract: unknown device reply"
	}

	done : List(U8) -> Try({}, Error)
	done = |reply| {
		payload = bytes(reply)?
		if (!payload.is_empty()) crash "contract: trailing device bytes"
		Ok({})
	}

	opened : List(U8) -> Try(U64, Error)
	opened = |reply| {
		payload = bytes(reply)?
		if (payload.len() != 8) crash "contract: invalid device token"
		Ok(ServiceWire.get_u64(payload, 0) ?? crash "contract: missing device token")
	}

	descriptors : List(U8) -> Try(List(Descriptor), Error)
	descriptors = |reply| {
		payload = bytes(reply)?
		Ok(decode(payload) ?? crash "contract: malformed device list")
	}

	watch : U16 -> Engine.Ask(Change, WatchError)
	watch = |kind| EngineHost.service_ask(
		{
			kind,
			payload: [],
			handles: [],
			policy: { dispose: Cancel, supersede: Cancel, keep_current: Forbid, delivery: Subscription, exclusive: 0 },
			local_refusal: None,
		},
		read_change,
	)
}

decode : List(U8) -> Try(List(DeviceWire.Descriptor), _)
decode = |payload| {
	count = ServiceWire.get_u32(payload, 0)?.to_u64()
	var $at = 4.U64
	var $rows = []
	while $rows.len() < count {
		(path, after_path) = ServiceWire.get_str(payload, $at)?
		(name, after_name) = ServiceWire.get_str(payload, after_path)?
		(maker, offset) = ServiceWire.get_str(payload, after_name)?
		vendor = ServiceWire.get_u32(payload, offset)?
		product = ServiceWire.get_u32(payload, offset + 4)?
		page = ServiceWire.get_u32(payload, offset + 8)?
		usage = ServiceWire.get_u32(payload, offset + 12)?
		$rows = $rows.append({ path, name, maker, vendor, product, page, usage })
		$at = offset + 16
	}
	if ($at != payload.len()) return Err(TrailingBytes)
	Ok($rows)
}

read_change : EngineHost.ServiceOutcome -> Try(DeviceWire.Change, DeviceWire.WatchError)
read_change = |result| match result {
	Answered({ tag: 320, payload: [action, .. as bytes], handles: [] }) => {
		(path, end) = ServiceWire.get_str(bytes, 0) ?? crash "contract: invalid device change"
		if (end != bytes.len()) crash "contract: trailing device change bytes"
		match action {
			0 => Ok(Removed(path))
			1 => Ok(Arrived(path))
			_ => crash "contract: unknown device change"
		}
	}
	Answered({ tag: 321, payload: [253], handles: [] }) => Err(NotGranted)
	Answered({ tag: 321, payload: [225], handles: [] }) => Err(Unavailable)
	Refused => Err(Refused)
	_ => crash "contract: unknown device watch error"
}

## A short descriptor list is rejected.
expect decode([1, 0, 0, 0]).is_err()

## Windows answers with the same codes for serial and HID grants.
expect DeviceWire.bytes([253]) == Err(NotGranted)

## The subscribed name stays intact through a removal event.
expect {
	change = read_change(Answered({ tag: 320, payload: ServiceWire.put_str([0], "COM10"), handles: [] }))?
	change == Removed("COM10")
}
