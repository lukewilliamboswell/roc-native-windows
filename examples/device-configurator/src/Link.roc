import logic.Protocol
import pf.Hid
import pf.Serial
import pf.Worker

## Each operation moves the session from the window into a worker and back.
Link :: [].{
	Target : [Virtual, Port(Str), Collection(Str)]
	Endpoint : { key : Str, target : Target, name : Str, ids : Str }
	Settings : { baud : Str, bits : Str, parity : Str, stops : Str, flow : Str, dtr : Bool, rts : Bool }
	Connection : [Offline, Echo(List(U8)), Adapter(Serial.Port), Controller(Hid.Device)]
	Command : [Connect(Target, Settings), Exchange(List(U8)), Read, Flush, Get(U8), Set(List(U8)), Close]
	Request : { connection : Connection, command : Command }
	Response : { connection : Connection, result : [Done, Received(List(U8)), Timeout] }

	## A refresh never opens a data channel.
	discover : Worker.Task({}, List(Endpoint), Serial.Error)
	discover = Worker.task({
		name: "roc-native-windows.example/devices/discover",
		run!: |_| {
			ports = Serial.list_ports!()?
			devices = Hid.list_devices!()?
			Ok(ports.map(describe_port).concat(devices.map(describe_hid)))
		},
	})

	## The same task handles a virtual session and physical I/O.
	perform : Worker.Task(Request, Response, Serial.Error)
	perform = Worker.task({
		name: "roc-native-windows.example/devices/perform",
		run!: |request| run!(request),
	})
}

describe_port : Serial.PortDescription -> Link.Endpoint
describe_port = |row| {
	ids = match (row.vendor_id, row.product_id) {
		(VendorId(v), ProductId(p)) => "${Protocol.id(v)}:${Protocol.id(p)}"
		_ => row.port_name
	}
	name = if (row.friendly_name.is_empty()) row.port_name else row.friendly_name
	{ key: "serial/${row.port_name}", target: Port(row.port_name), name, ids }
}

describe_hid : Hid.DeviceDescriptor -> Link.Endpoint
describe_hid = |row| {
	name = match row.product_name {
		ProductName(text) => text
		UnknownProductName => "HID · ${Protocol.id(row.usage_page)}/${Protocol.id(row.usage)}"
	}
	{ key: "hid/${row.path}", target: Collection(row.path), name, ids: "${Protocol.id(row.vendor_id)}:${Protocol.id(row.product_id)}" }
}

close! : Link.Connection => Try({}, Serial.Error)
close! = |connection| match connection {
	Adapter(port) => port.close!()
	Controller(device) => device.close!()
	Echo(_) | Offline => Ok({})
}

connect! : Link.Target, Link.Settings => Try(Link.Connection, Serial.Error)
connect! = |target, settings| {
	match target {
		Virtual => {
			if settings.bits == "5" and settings.stops == "2" or settings.bits != "5" and settings.stops == "1.5" {
				return Err(InvalidSettings)
			}
			Ok(Echo([1, 0, 0, 0]))
		}
		Collection(path) => {
			device = Hid.open!({ path: path })?
			Ok(Controller(device))
		}
		Port(name) => {
			baud = U32.from_str(settings.baud) ? |_| InvalidSettings
			port = Serial.open!({
				port: name,
				baud,
				data_bits: match settings.bits {
					"5" => Five
					"6" => Six
					"7" => Seven
					_ => Eight
				},
				parity: match settings.parity {
					"Odd" => Odd
					"Even" => Even
					_ => NoParity
				},
				stop_bits: match settings.stops {
					"1.5" => OnePointFive
					"2" => Two
					_ => One
				},
				flow_control: match settings.flow {
					"RTS/CTS" => RtsCts
					"XON/XOFF" => XonXoff
					_ => NoFlowControl
				},
				read_timeout_ms: 500,
			})?
			port.set_lines!({
				dtr: if (settings.dtr) Asserted else Cleared,
				rts: if (settings.flow == "RTS/CTS") Unchanged else if (settings.rts) Asserted else Cleared,
			})?
			Ok(Adapter(port))
		}
	}
}

received : Link.Connection, Try(List(U8), Serial.Error) -> Try(Link.Response, Serial.Error)
received = |connection, result| match result {
	Ok(bytes) => Ok({ connection, result: Received(bytes) })
	Err(TimedOut) => Ok({ connection, result: Timeout })
	Err(problem) => Err(problem)
}

run! : Link.Request => Try(Link.Response, Serial.Error)
run! = |{ connection, command }| match (connection, command) {
	(_, Connect(target, settings)) => {
		close!(connection)?
		opened = connect!(target, settings)?
		Ok({ connection: opened, result: Done })
	}
	(_, Close) => {
		close!(connection)?
		Ok({ connection: Offline, result: Done })
	}
	(Echo(_), Exchange(bytes)) => received(connection, Ok(bytes))
	(Echo(report), Get(id)) => {
		if (report.first() != Ok(id)) return Err(InvalidSettings)
		received(connection, Ok(report))
	}
	(Echo(_), Set(report)) => Ok({ connection: Echo(report), result: Done })
	(Adapter(port), Exchange(bytes)) => {
		port.write!(bytes)?
		received(connection, port.read!(4096))
	}
	# Yield after a chunk so the UI can stop listening and reuse this port.
	(Adapter(port), Read) => match Stream.next!(port.chunks()) {
		One({ item, rest: _ }) => received(connection, item)
		Skip(_) | Done => Err(Closed)
	}
	(Adapter(port), Flush) => {
		port.flush!()?
		Ok({ connection, result: Done })
	}
	(Controller(device), Exchange(report)) => {
		device.write_report!(report)?
		received(connection, device.read_report!())
	}
	(Controller(device), Read) => received(connection, device.read_report!())
	(Controller(device), Get(id)) => received(connection, device.read_feature_report!(id))
	(Controller(device), Set(report)) => {
		device.write_feature_report!(report)?
		Ok({ connection, result: Done })
	}
	_ => Err(InvalidSettings)
}
