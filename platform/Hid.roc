import engine.EngineHost
import engine.WireCodec
import DeviceHost
import DeviceWire
import Engine
import HandleWire
import ServiceWire

## Enumerate and use Windows HID collections.
##
## **When to use:** Send and receive protocol reports on a permitted collection.
## **Where to start:** Add `Grants.workers` and `Grants.hid`. Choose a path from
## `list_devices!`. Every report includes its first byte, the report ID
## (zero when the device has no numbered reports).
Hid := [].{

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

	## A top-level collection and the VID, PID and usage that identify it.
	DeviceDescriptor : {
		path : Str,
		vendor_id : U16,
		product_id : U16,
		usage_page : U16,
		usage : U16,
		product_name : [UnknownProductName, ProductName(Str)],
		manufacturer : [UnknownManufacturer, Manufacturer(Str)],
	}

	## A movable collection handle. Sending it to a worker moves ownership.
	Device :: { handle : EngineHost.HostHandle }.{

		## Read one input report, with a one-second timeout.
		read_report! : Device => Try(List(U8), IoError)
		read_report! = |device| DeviceWire.bytes(DeviceHost.hid!(device.handle.token(), [2]))

		## Write one complete output report. A size mismatch answers WrongReportSize.
		write_report! : Device, List(U8) => Try({}, IoError)
		write_report! = |device, report| DeviceWire.done(DeviceHost.hid!(device.handle.token(), [3].concat(report)))

		## Read the collection's feature report by report ID.
		read_feature_report! : Device, U8 => Try(List(U8), IoError)
		read_feature_report! = |device, id| DeviceWire.bytes(DeviceHost.hid!(device.handle.token(), [5, id]))

		## Write one complete feature report. Include padding required by the device.
		write_feature_report! : Device, List(U8) => Try({}, IoError)
		write_feature_report! = |device, report| DeviceWire.done(DeviceHost.hid!(device.handle.token(), [6].concat(report)))

		## Release the handle now. The last drop also closes it.
		close! : Device => Try({}, IoError)
		close! = |device| DeviceWire.done(DeviceHost.hid!(device.handle.token(), [4]))

		encoder_for : encoding -> (Device, state -> Try(state, err))
			where [encoding.encode_handle : encoding, { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, state -> Try(state, err)]
		encoder_for = |encoding| {
			Encoding : encoding
			|device, encoder_state| Encoding.encode_handle(encoding, { attachment: HandleWire.attach(device.handle, []), metadata: [] }, encoder_state)
		}

		parser_for : encoding -> (state -> Try({ value : Device, rest : state }, err))
			where [encoding.parse_handle : encoding, { fields : List(WireCodec.FieldKind), state : state } -> Try({ value : { attachment : HandleWire.Attachment, metadata : List(WireCodec.Field) }, rest : state }, err), encoding.invalid_value : encoding, state -> err]
		parser_for = |encoding| {
			Encoding : encoding
			|parser_state| {
				{ value: { attachment, metadata: _ }, rest } = Encoding.parse_handle(encoding, { fields: [], state: parser_state })?
				{ handle, reach: _ } = HandleWire.take(attachment, 83) ? |_| Encoding.invalid_value(encoding, rest)
				Ok({ value: { handle }, rest })
			}
		}

		is_eq : Device, Device -> Bool
		is_eq = |a, b| a.handle.is_eq(b.handle)
	}

	## Enumerate only collections matching an app filter.
	list_devices! : () => Try(List(DeviceDescriptor), Error)
	list_devices! = || {
		rows = DeviceWire.descriptors(DeviceHost.hid!(0, [0]))?
		Ok(
			rows.map(
				|row| {
					path: row.path,
					vendor_id: row.vendor.to_u16_wrap(),
					product_id: row.product.to_u16_wrap(),
					usage_page: row.page.to_u16_wrap(),
					usage: row.usage.to_u16_wrap(),
					product_name: if (row.name.is_empty()) UnknownProductName else ProductName(row.name),
					manufacturer: if (row.maker.is_empty()) UnknownManufacturer else Manufacturer(row.maker),
				},
			),
		)
	}

	## Recheck a discovered path and open the matching collection for report I/O.
	open! : { path : Str } => Try(Device, OpenError)
	open! = |{ path }| {
		token = DeviceWire.opened(DeviceHost.hid!(0, ServiceWire.put_str([1], path)))?
		Ok(Device.({ handle: EngineHost.handle_from_box(DeviceHost.boxed!(token)) }))
	}

	## Subscribe to arrival and removal of granted collection paths.
	watch_devices : {} -> Engine.Ask(Change, WatchError)
	watch_devices = |_| DeviceWire.watch(321)
}
