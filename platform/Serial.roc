import engine.EngineHost
import engine.WireCodec
import DeviceHost
import DeviceWire
import Effect
import HandleWire
import ServiceWire

## Discover COM ports and exchange bytes with serial peripherals.
##
## **When to use:** Configure baud, framing and flow control in a worker task.
## **Where to start:** Grant `Grants.workers` and `Grants.serial({ ports: Named(["COM3"]) })`.
## Use `list_ports!` before `open!`. A port moves with each worker send and
## closes when the last reference drops.
Serial := [].{

	## A task can fail because of the grant, the driver or the caller.
	## Disconnected closes the handle. TimedOut leaves it open.
	Error : DeviceWire.Error

	## Busy includes unavailable access and the limit of 32 sessions per job.
	OpenError : Error

	## Closed includes handles already moved to another job.
	IoError : Error

	## An arrival or removal names an endpoint visible under this grant.
	Change : DeviceWire.Change

	## Missing grants, unavailable notifications and host admission failures.
	WatchError : DeviceWire.WatchError

	## Windows can omit USB identifiers or the manufacturer for a COM port.
	PortDescription : {
		port_name : Str,
		friendly_name : Str,
		vendor_id : [UnknownVendor, VendorId(U16)],
		product_id : [UnknownProduct, ProductId(U16)],
		manufacturer : [UnknownManufacturer, Manufacturer(Str)],
	}

	## The default is 115200 baud, 8N1. Timeouts range from 1 to 600000 ms.
	## OnePointFive requires five data bits, which cannot use two stop bits.
	OpenProps := {
		port : Str,
		baud : U32 ?? 115_200,
		data_bits : [Five, Six, Seven, Eight] ?? Eight,
		parity : [NoParity, Odd, Even] ?? NoParity,
		stop_bits : [One, OnePointFive, Two] ?? One,
		flow_control : [NoFlowControl, RtsCts, XonXoff] ?? NoFlowControl,
		read_timeout_ms : U32 ?? 1_000,
	}

	## Leave unspecified output lines unchanged. With RtsCts, let the driver manage RTS.
	Lines := { dtr : [Unchanged, Asserted, Cleared] ?? Unchanged, rts : [Unchanged, Asserted, Cleared] ?? Unchanged }

	## Exclusive, movable connection to a COM port.
	Port :: { handle : EngineHost.HostHandle }.{

		## Read between one byte and `max` bytes. Each read is limited to 1 MiB.
		read! : Port, U32 => Try(List(U8), IoError)
		read! = |port, max| DeviceWire.bytes(DeviceHost.serial!(port.handle.token(), ServiceWire.put_u32([2], max)))

		## Write all bytes, up to 1 MiB per call.
		write! : Port, List(U8) => Try({}, IoError)
		write! = |port, bytes| DeviceWire.done(DeviceHost.serial!(port.handle.token(), [3].concat(bytes)))

		## Change DTR, RTS, or both.
		set_lines! : Port, Lines => Try({}, IoError)
		set_lines! = |port, lines| DeviceWire.done(DeviceHost.serial!(port.handle.token(), [5, line_code(lines.dtr), line_code(lines.rts)]))

		## Wait until the driver has transmitted queued output.
		flush! : Port => Try({}, IoError)
		flush! = |port| DeviceWire.done(DeviceHost.serial!(port.handle.token(), [6]))

		## Stream 64 KiB chunks. A read failure, including a timeout, is the final item.
		chunks : Port -> Stream(Try(List(U8), IoError))
		chunks = |port| Stream.custom(
			Reading,
			Err(Unknown),
			|state| match state {
				Ended => Err(NoMore)
				Reading => match port.read!(65_536) {
					Ok(bytes) => Ok((Ok(bytes), Reading))
					Err(error) => Ok((Err(error), Ended))
				}
			},
		)

		## Close the port now. A later read or write answers Closed.
		close! : Port => Try({}, IoError)
		close! = |port| DeviceWire.done(DeviceHost.serial!(port.handle.token(), [4]))

		encoder_for : encoding -> (Port, state -> Try(state, err))
			where [encoding.encode_handle : encoding, { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, state -> Try(state, err)]
		encoder_for = |encoding| {
			Encoding : encoding
			|device, encoder_state| Encoding.encode_handle(encoding, { attachment: HandleWire.attach(device.handle, []), metadata: [] }, encoder_state)
		}

		parser_for : encoding -> (state -> Try({ value : Port, rest : state }, err))
			where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
		parser_for = |encoding| {
			Encoding : encoding
			|parser_state| {
				{ value: { attachment, metadata: _ }, rest } = Encoding.parse_handle(encoding, { fields: [], state: parser_state })?
				{ handle, reach: _ } = HandleWire.take(attachment, 82) ? |_| Encoding.invalid_value(encoding, rest)
				Ok({ value: { handle }, rest })
			}
		}

		is_eq : Port, Port -> Bool
		is_eq = |a, b| a.handle.is_eq(b.handle)
	}

	## Discover the serial ports listed by the app grant.
	list_ports! : () => Try(List(PortDescription), Error)
	list_ports! = || {
		rows = DeviceWire.descriptors(DeviceHost.serial!(0, [0]))?
		Ok(
			rows.map(
				|row| {
					port_name: row.path,
					friendly_name: row.name,
					vendor_id: if (row.vendor == U32.highest) UnknownVendor else VendorId(row.vendor.to_u16_wrap()),
					product_id: if (row.product == U32.highest) UnknownProduct else ProductId(row.product.to_u16_wrap()),
					manufacturer: if (row.maker.is_empty()) UnknownManufacturer else Manufacturer(row.maker),
				},
			),
		)
	}

	## Open a granted COM name with exclusive access.
	open! : OpenProps => Try(Port, OpenError)
	open! = |props| {
		token = DeviceWire.opened(DeviceHost.serial!(0, request(props)))?
		Ok(Port.({ handle: EngineHost.handle_from_box(DeviceHost.boxed!(token)) }))
	}

	## Watch arrivals and removals with `Signals.watch_latest` or `Tea.sub`. Each event names a COM port.
	watch_devices : {} -> Effect.Ask(Change, WatchError)
	watch_devices = |_| DeviceWire.watch(320)
}

line_code : [Unchanged, Asserted, Cleared] -> U8
line_code = |line| match line {
	Unchanged => 0
	Asserted => 1
	Cleared => 2
}

request : Serial.OpenProps -> List(U8)
request = |props| {
	name = ServiceWire.put_str([1], props.port)
	head = ServiceWire.put_u32(ServiceWire.put_u32(name, props.baud), props.read_timeout_ms)
	bits = match props.data_bits {
		Five => 5
		Six => 6
		Seven => 7
		Eight => 8
	}
	parity = match props.parity {
		NoParity => 0
		Odd => 1
		Even => 2
	}
	stops = match props.stop_bits {
		One => 0
		OnePointFive => 1
		Two => 2
	}
	flow = match props.flow_control {
		NoFlowControl => 0
		RtsCts => 1
		XonXoff => 2
	}
	head.concat([bits, parity, stops, flow])
}

## 115200 baud and a one-second timeout precede the 8N1 defaults.
expect request({ port: "COM1" }) == [1, 4, 0, 0, 0, 'C', 'O', 'M', '1', 0, 194, 1, 0, 232, 3, 0, 0, 8, 0, 0, 0]

## Manual line changes use distinct codes.
expect [Unchanged, Asserted, Cleared].map(line_code) == [0, 1, 2]
