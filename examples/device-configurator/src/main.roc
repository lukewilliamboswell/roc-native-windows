app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import Link
import logic.Protocol
import pf.Grants
import pf.Hid
import pf.Program
import pf.Serial
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Worker

main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([Link.discover.registration(), Link.perform.registration()])

## Use a single vendor-defined HID collection. Keep the filter narrow when
## adapting this example to the IDs and usage page of your own board.
grants = Grants.use([
	Grants.workers,
	Grants.serial({ ports: AnyPort }),
	Grants.hid({ filters: [{ vendor_id: 0x1209, product_id: Product(1), usage_page: Page(0xFF00) }] }),
])

Choice : [Choose, Chosen(Link.Target)]

Phase : [Ready(Link.Connection), Working(U64, Link.Request)]

Row : { key : Str, side : Str, count : Str, hex : Str, ascii : Str }

History : { sequence : U64, rows : List(Row) }

initial : Phase
initial = Ready(Offline)

initial_choice : Choice
initial_choice = Chosen(Virtual)

no_selection : Ui.Selection
no_selection = NoSelection

empty_devices : List(Link.Endpoint)
empty_devices = []

empty_log : History
empty_log = { sequence: 0, rows: [] }

store = Engine.store(
	DeviceConfigurator,
	{
		choice: Engine.cell(initial_choice),
		phase: Engine.cell(initial),
		refresh: Engine.cell(0.U64),
		devices: Engine.cell(empty_devices),
		badge: Engine.cell("Scanning"),
		status: Engine.cell("Apply the settings to connect. Virtual Echo works offline."),
		problem: Engine.cell(""),
		saved: Engine.cell(""),
		baud: Engine.cell("115200"),
		bits: Engine.cell("8"),
		parity: Engine.cell("None"),
		stops: Engine.cell("1"),
		flow: Engine.cell("None"),
		dtr: Engine.cell(Bool.True),
		rts: Engine.cell(Bool.False),
		listening: Engine.cell(Bool.False),
		payload: Engine.cell("PING"),
		format: Engine.cell("ASCII"),
		feature: Engine.cell("01 00 00 00"),
		history: Engine.cell(empty_log),
		selected: Engine.cell(no_selection),
	}.Engine.Cells,
)

cells = store.cells()

refresh : Engine.Write(_)
refresh = cells.refresh.update(|n| n + 1)

## Only completed writes belong in the transcript. Keep the preview bounded
## even for devices whose input reports contain thousands of bytes.
append : History, Str, List(U8) -> History
append = |history, side, bytes| {
	sequence = history.sequence + 1
	preview = bytes.take_first(32)
	suffix = if (bytes.len() > 32) "…" else ""
	row = {
		key: sequence.to_str(),
		side,
		count: bytes.len().to_str(),
		hex: Str.concat(Protocol.hex(preview), suffix),
		ascii: Str.concat(Protocol.ascii(preview), suffix),
	}
	{ sequence, rows: Protocol.record(history.rows, row) }
}

log_result : History, Link.Command, Link.Response -> History
log_result = |history, command, response| {
	sent = match command {
		Exchange(bytes) | Set(bytes) => append(history, "TX", bytes)
		_ => history
	}
	match response.result {
		Received(bytes) => append(sent, "RX", bytes)
		_ => sent
	}
}

stop : Str -> List(Engine.Write(_))
stop = |reason| [
	cells.phase.set(initial),
	cells.listening.set(Bool.False),
	cells.problem.set(reason),
	cells.status.set("Connection closed"),
]

describe : Worker.Error(Serial.Error) -> Str
describe = |problem| match problem {
	Failed(NotGranted) => "NotGranted · Choose a granted port or a matching HID collection."
	Failed(Disconnected) => "Disconnected · Check the cable and reconnect."
	Failed(Busy) => "Busy · Close other applications using this device."
	Failed(WrongReportSize) => "Wrong report size · Include the report ID and all padding."
	Failed(InvalidSettings) => "Invalid settings · Check the report ID or framing. Only five data bits allow 1.5 stops."
	Failed(error) => Str.inspect(error)
	_ => "Worker stopped · Reconnect before retrying."
}

completed : Bool, Phase, Try(Link.Response, Worker.Error(Serial.Error)) -> List(Engine.Write(_))
completed = |listening, phase, result| match (phase, result) {
	(Working(seq, request), Ok(response)) => {
		message = match (request.command, response.result) {
			(Connect(_, _), _) => "Connected · Settings applied"
			(Close, _) => "Connection closed"
			(Flush, _) => "Output flushed"
			(Set(_), _) => "Feature report written"
			(_, Received(bytes)) => "Received ${bytes.len().to_str()} bytes"
			(_, Timeout) => if (listening) "Listening for input…" else "Read timed out · Connection still open"
			_ => "Done"
		}
		next = if (listening) Working(seq + 1, { connection: response.connection, command: Read }) else Ready(response.connection)
		report = match (request.command, response.result) {
			(Get(_), Received(bytes)) => [cells.feature.set(Protocol.hex(bytes))]
			_ => []
		}
		[
			cells.status.set(message),
			cells.phase.set(next),
			cells.history.update(|history| log_result(history, request.command, response)),
		].concat(report)
	}
	(_, Err(problem)) => stop(describe(problem))
	(Ready(_), _) => []
}

changed : Choice, {}, Try(Serial.Change, Serial.WatchError) -> List(Engine.Write(_))
changed = |choice, _, result| match result {
	Err(problem) => [cells.problem.set("Device notifications · ${Str.inspect(problem)}")]
	Ok(Arrived(_)) => [refresh, cells.badge.set("Arrived")]
	Ok(Removed(path)) => {
		reset = match choice {
			Chosen(Port(key)) | Chosen(Collection(key)) if key == path => stop("Disconnected · Device removed").append(cells.choice.set(Choose))
			_ => []
		}
		[refresh, cells.badge.set("Removed")].concat(reset)
	}
}

start : Phase, Link.Command -> List(Engine.Write(_))
start = |phase, command| match phase {
	Ready(connection) => [
		cells.phase.set(Working(0, { connection, command })),
		cells.status.set("Working…"),
		cells.problem.set(""),
	]
	Working(_, _) => []
}

online : Phase -> Bool
online = |phase| match phase {
	Ready(Offline) | Working(_, _) => Bool.False
	Ready(_) => Bool.True
}

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	phase = cells.phase.signal()
	choice = cells.choice.signal()
	scan = Engine.watch_latest(
		cells.refresh.signal(),
		|_| [Link.discover.ask({})],
		Engine.react(
			|n, result| match result {
				Ok(rows) => {
					badge = if (n == 0) [cells.badge.set("Ready")] else []
					[cells.devices.set(rows)].concat(badge)
				}
				Err(problem) => [cells.problem.set(describe(problem)), cells.badge.set("Scan failed")]
			},
		),
	)
	serial = Engine.watch_latest(Engine.const({}), |_| [Serial.watch_devices({})], Engine.react_by(choice, changed))
	hid = Engine.watch_latest(Engine.const({}), |_| [Hid.watch_devices({})], Engine.react_by(choice, changed))
	perform = Engine.watch_latest(
		phase,
		|state| match state {
			Working(_, request) => [Link.perform.ask(request)]
			Ready(_) => []
		},
		Engine.react_by(cells.listening.signal(), completed),
	)
	Ui.window(
		{
			title: Engine.const(Title("Device Configurator")),
			appearance: Engine.const({ scheme: FollowSystem, accent: SystemAccent, backdrop: Mica }),
			startup: { size: Size({ width: 1170, height: 760 }) },
		},
		Ui.vstack(
			{ spacing: 12, padding: 16, align: Stretch },
			[
				scan,
				serial,
				hid,
				perform,
				Ui.hstack(
					{ spacing: 12, align: Center },
					[
						Ui.text_with("Device Configurator", { style: Title }),
						Ui.spacer(),
						Ui.badge(
							phase.map(
								|state| match state {
									Ready(Offline) => "Offline"
									Ready(_) => "Connected"
									Working(_, _) => "Active"
								},
							),
							{ tone: phase.map(|state| if (state == initial) Secondary else Positive) },
						),
					],
				),
				Engine.when(
					cells.problem.signal().map(|s| !s.is_empty()),
					|| Ui.info_bar({ severity: Engine.const(Critical), title: "Device error", message: cells.problem.signal(), dismiss: Dismissible(Engine.handle(|_| [cells.problem.set("")])) }),
					|| Ui.vstack({}, []),
				),
				Ui.flex(
					1,
					Ui.split_pane(
						{ orientation: Horizontal, initial_primary: 374, min_primary: 300, min_secondary: 600, height: Fill },
						sidebar(),
						Ui.vstack({ spacing: 12, align: Stretch }, [configuration(), Ui.flex(1, console())]),
					),
				),
				Ui.status_text(cells.status.signal(), { announcement: Polite, text: { style: Caption, tone: SecondaryText } }),
			],
		),
	)
}

sidebar : () -> Elem(Engine.StoreRoot(_))
sidebar = || {
	devices = cells.devices.signal()
	choice = cells.choice.signal()
	offline = cells.phase.signal().map(|phase| phase == initial)
	selected = choice.map(
		|pick| match pick {
			Chosen(Port(name)) => Selected("serial/${name}")
			Chosen(Collection(path)) => Selected("hid/${path}")
			_ => NoSelection
		},
	)
	rows = devices.map(
		|endpoints| endpoints.map(
			|device| {
				kind = match device.target {
					Port(_) => "COM"
					_ => "HID"
				}
				Ui.list_row(
					{ key: device.key },
					[
						Ui.list_cell(kind, { presentation: Pill, tone: if (kind == "COM") Accent else Positive }),
						Ui.list_cell(device.name, {}),
						Ui.list_cell(device.ids, { tone: Secondary }),
					],
				)
			},
		),
	)
	Ui.panel(
		{ surface: Elevated, border: Subtle, width: Fill, height: Fill, radius: 8 },
		Ui.vstack(
			{ spacing: 12, align: Stretch },
			[
				Ui.hstack(
					{ spacing: 8, align: Center },
					[
						Ui.text_with("Devices", { style: Subtitle }),
						Ui.badge(cells.badge.signal(), { tone: cells.badge.signal().map(|s| if (s == "Removed") Warning else Accent) }),
						Ui.spacer(),
						Ui.button("Refresh", { on_press: Engine.does([refresh, cells.badge.set("Ready")]) }),
					],
				),
				Ui.toggle_switch(
					"Virtual Echo Device",
					{
						checked: choice.map(|pick| pick == Chosen(Virtual)),
						enabled: offline,
						on_change: Engine.handle(|on| [cells.choice.set(if (on) Chosen(Virtual) else Choose)]),
					},
				),
				Ui.text_with("Disconnect to switch devices.", { style: Caption, tone: SecondaryText }),
				Ui.flex(
					1,
					Engine.element(
						"prim-box",
						[
							Engine.attr("layout-dir", "stack"),
							Engine.attr("layout-align", "stretch"),
							Engine.attr("layout-w", "100%"),
							Engine.attr("layout-h", "100%"),
						],
						[
							Ui.list_view(
								{
									label: "Available devices",
									visible_rows: 12,
									label_visibility: AccessibleOnly,
									columns: [{ key: "kind", heading: "Bus", width: Fixed(82) }, { key: "name", heading: "Device", width: Fill }, { key: "id", heading: "VID:PID", width: Fixed(98), font: Monospace }],
									selected,
									enabled: offline,
									height: Fill,
									on_select: Engine.handle_by(
										devices,
										|endpoints, selection| match selection {
											Selected(key) => match endpoints.find_first(|item| item.key == key) {
												Ok(device) => [cells.choice.set(Chosen(device.target)), cells.status.set(device.name), cells.problem.set("")]
												Err(_) => []
											}
											NoSelection => [cells.choice.set(Choose)]
										},
									),
								},
								rows,
							),
							Engine.when(
								devices.map(List.is_empty),
								|| Engine.element(
									"prim-box",
									[
										Engine.attr("layout-pos", "absolute"),
										Engine.attr("layout-inset", "36,12,12,12"),
										Engine.attr("layout-align", "center"),
										Engine.attr("layout-justify", "center"),
										Engine.attr("pick", "none"),
									],
									[Ui.text_with("No serial or HID devices detected", { style: Caption, tone: SecondaryText, align: Center })],
								),
								|| Ui.empty(),
							),
						],
					),
				),
				Ui.text_with("Open a saved HID collection", { style: BodyStrong }),
				Ui.text_with("Allowed · 1209:0001 on page FF00", { style: Caption, tone: SecondaryText }),
				Ui.text_field(cells.saved.signal(), { label: "Saved HID path", label_visibility: AccessibleOnly, placeholder: "Paste collection path", enabled: offline, on_input: Engine.handle(|path| [cells.saved.set(path)]) }),
				Ui.button(
					"Use saved path",
					{
						enabled: { offline, path: cells.saved.signal() }.Signal.map(|state| state.offline and !state.path.is_empty()),
						on_press: Engine.handle_by(cells.saved.signal(), |path, _| [cells.choice.set(Chosen(Collection(path))), cells.status.set("Saved HID path selected")]),
					},
				),
			],
		),
	)
}

configuration : () -> Elem(Engine.StoreRoot(_))
configuration = || {
	choice = cells.choice.signal()
	phase = cells.phase.signal()
	settings = {
		baud: cells.baud.signal(),
		bits: cells.bits.signal(),
		stops: cells.stops.signal(),
		parity: cells.parity.signal(),
		flow: cells.flow.signal(),
		dtr: cells.dtr.signal(),
		rts: cells.rts.signal(),
	}.Signal.map(|s| s)
	ready = phase.map(
		|state| match state {
			Ready(_) => Bool.True
			_ => Bool.False
		},
	)
	Ui.panel(
		{ surface: Elevated, border: Subtle, width: Fill, radius: 8 },
		Ui.vstack(
			{ spacing: 12, align: Stretch },
			[
				Ui.hstack(
					{ spacing: 10, align: Center },
					[
						Ui.text_with(
							choice.map(
								|selected| match selected {
									Choose => "Select a device"
									Chosen(Virtual) => "Virtual Echo Device"
									Chosen(Port(port)) => "Serial · ${port}"
									Chosen(Collection(_)) => "HID collection"
								},
							),
							{ style: Subtitle },
						),
						Ui.spacer(),
						Ui.button("Disconnect", { enabled: phase.map(online), on_press: Engine.handle_by(phase, |state, _| start(state, Close)) }),
						Ui.button(
							"Apply & connect",
							{
								emphasis: Accent,
								enabled: { ready, choice }.Signal.map(|state| state.ready and state.choice != Choose),
								on_press: Engine.handle_by(
									{ phase, choice, settings }.Signal.map(|s| s),
									|state, _| match state.choice {
										Chosen(target) => start(state.phase, Connect(target, state.settings))
										Choose => []
									},
								),
							},
						),
					],
				),
				Engine.when(
					choice.map(
						|selected| match selected {
							Chosen(Collection(_)) => Bool.False
							_ => Bool.True
						},
					),
					|| Ui.vstack(
						{ spacing: 10, align: Stretch },
						[
							Ui.hstack(
								{ spacing: 10, align: Center, stack_below: 530 },
								[
									dropdown("Baud", cells.baud, ["9600", "19200", "38400", "57600", "115200", "230400", "460800", "921600"]),
									dropdown("Data bits", cells.bits, ["5", "6", "7", "8"]),
									dropdown("Parity", cells.parity, ["None", "Odd", "Even"]),
									dropdown("Stop bits", cells.stops, ["1", "1.5", "2"]),
									dropdown("Flow control", cells.flow, ["None", "RTS/CTS", "XON/XOFF"]),
								],
							),
							Ui.hstack(
								{ spacing: 16, align: Center },
								[
									Ui.toggle_switch("DTR", { checked: cells.dtr.signal(), on_change: Engine.handle(|value| [cells.dtr.set(value)]) }),
									Ui.toggle_switch("RTS", { checked: cells.rts.signal(), enabled: cells.flow.signal().map(|flow| flow != "RTS/CTS"), on_change: Engine.handle(|value| [cells.rts.set(value)]) }),
									Ui.spacer(),
									Ui.text_with("Applying reopens the port.", { style: Caption, tone: SecondaryText }),
								],
							),
						],
					),
					|| Ui.text_with("Include the report ID as byte one. Use 00 for unnumbered reports.", { style: Caption, tone: SecondaryText }),
				),
				Engine.when(
					choice.map(
						|pick| match pick {
							Chosen(Virtual) | Chosen(Collection(_)) => Bool.True
							_ => Bool.False
						},
					),
					|| Ui.hstack(
						{ spacing: 10, align: End },
						[
							Ui.flex(1, Ui.text_field(cells.feature.signal(), { label: "HID feature report · hex", on_input: Engine.handle(|value| [cells.feature.set(value)]) })),
							feature_button("Get feature", Inspect),
							feature_button("Set feature", Update),
						],
					),
					|| Ui.button("Flush output", { enabled: phase.map(online), on_press: Engine.handle_by(phase, |state, _| start(state, Flush)) }),
				),
			],
		),
	)
}

dropdown : Str, Engine.Cell(_, Str), List(Str) -> Elem(Engine.StoreRoot(_))
dropdown = |label, cell, options| Ui.flex(
	1,
	Ui.combo_box(
		{
			label: Engine.const(label),
			selected: cell.signal().map(|key| Selected(key)),
			on_select: Engine.handle(
				|selection| match selection {
					Selected(key) => [cell.set(key)]
					NoSelection => []
				},
			),
		},
		Ui.options(options.map(|key| { key, label: key })),
	),
)

feature_button : Str, [Inspect, Update] -> Elem(Engine.StoreRoot(_))
feature_button = |label, action| {
	phase = cells.phase.signal()
	Ui.button(
		Engine.const(label),
		{
			enabled: phase.map(online),
			on_press: Engine.handle_by(
				{ phase, text: cells.feature.signal() }.Signal.map(|s| s),
				|state, _| match Protocol.parse(state.text, Hex) {
					Ok([id, ..] as bytes) => start(state.phase, if (action == Inspect) Get(id) else Set(bytes))
					_ => [cells.problem.set("Enter a report ID followed by any data bytes in hex.")]
				},
			),
		},
	)
}

console : () -> Elem(Engine.StoreRoot(_))
console = || {
	phase = cells.phase.signal()
	listening = cells.listening.signal()
	history = cells.history.signal()
	selected = cells.selected.signal()
	enabled = phase.map(online)
	can_listen = { phase, listening }.Signal.map(
		|state| match state.phase {
			Ready(Adapter(_)) | Ready(Controller(_)) => Bool.True
			_ => state.listening
		},
	)
	rows = history.map(
		|log| log.rows.map(
			|row|
				Ui.list_row(
					{ key: row.key },
					[
						Ui.list_cell(row.key, { tone: Secondary }),
						Ui.list_cell(row.side, { tone: if (row.side == "RX") Positive else Accent, presentation: Pill }),
						Ui.list_cell(row.count, {}),
						Ui.list_cell(row.hex, {}),
						Ui.list_cell(row.ascii, {}),
					],
				),
		),
	)
	detail = { history, selected }.Signal.map(
		|state| {
			row = match state.selected {
				Selected(key) => state.history.rows.find_first(|item| item.key == key).map_err(|_| Empty)
				NoSelection => state.history.rows.first().map_err(|_| Empty)
			}
			match row {
				Ok(item) => "${item.side} · ${item.hex} · ${item.ascii}"
				Err(_) => "Send a command to see the reply here."
			}
		},
	)
	Ui.panel(
		{ surface: Elevated, border: Subtle, width: Fill, height: Fill, radius: 8 },
		Ui.vstack(
			{ spacing: 10, align: Stretch },
			[
				Ui.hstack(
					{ spacing: 12, align: Center },
					[
						Ui.text_with("Console", { style: Subtitle }),
						Ui.badge(history.map(|log| "${log.sequence.to_str()} frames"), { tone: Engine.const(Accent) }),
						Ui.spacer(),
						Ui.toggle_switch(
							"Listen",
							{
								checked: listening,
								enabled: can_listen,
								on_change: Engine.handle_by(phase, |state, on| if (on) start(state, Read).append(cells.listening.set(Bool.True)) else [cells.listening.set(Bool.False)]),
							},
						),
						Ui.button("Read", { enabled: { enabled, can_listen }.Signal.map(|state| state.enabled and state.can_listen), on_press: Engine.handle_by(phase, |state, _| start(state, Read)) }),
						Ui.button("Clear", { on_press: Engine.does([cells.history.set(empty_log), cells.selected.set(no_selection)]) }),
					],
				),
				Ui.hstack(
					{ spacing: 10, align: End },
					[
						dropdown("Format", cells.format, ["ASCII", "Hex"]),
						Ui.flex(
							4,
							Ui.text_field(
								cells.payload.signal(),
								{
									label: "Command",
									placeholder: "PING or 50 49 4E 47",
									on_input: Engine.handle(|text| [cells.payload.set(text)]),
								},
							),
						),
						Ui.button(
							"Send",
							{
								enabled,
								emphasis: Accent,
								on_press: Engine.handle_by(
									{ phase, format: cells.format.signal(), text: cells.payload.signal() }.Signal.map(|s| s),
									|state, _| {
										mode = if (state.format == "Hex") Hex else Ascii
										match Protocol.parse(state.text, mode) {
											Ok(bytes) => start(state.phase, Exchange(bytes))
											Err(NonAscii) => [cells.problem.set("ASCII accepts bytes 00 through 7F. Use Hex for binary data.")]
											Err(TooLong) => [cells.problem.set("Commands are limited to 4096 bytes.")]
											Err(Empty) => [cells.problem.set("Enter a command first.")]
											Err(InvalidDigit) | Err(IncompleteByte) => [cells.problem.set("Enter complete hex pairs such as 50 49 4E 47.")]
										}
									},
								),
							},
						),
					],
				),
				Ui.text_with(detail, { style: Monospace, tone: SecondaryText, width: Fill, overflow: EllipsizeEnd }),
				Ui.flex(
					1,
					Ui.list_view(
						{
							label: "Traffic",
							label_visibility: AccessibleOnly,
							columns: [
								{ key: "seq", heading: "#", width: Fixed(54), numerals: Tabular },
								{ key: "side", heading: "I/O", width: Fixed(60) },
								{ key: "count", heading: "Bytes", width: Fixed(68), numerals: Tabular },
								{ key: "hex", heading: "Hex", width: Fill, font: Monospace },
								{ key: "ascii", heading: "ASCII", width: Fill, font: Monospace },
							],
							selected,
							height: Fill,
							on_select: Engine.handle(|sel| [cells.selected.set(sel)]),
						},
						rows,
					),
				),
			],
		),
	)
}
