app [grants, main] { logic: "../logic/main.roc", pf: platform "../../../platform/main.roc" }

import Screen
import logic.VtGrid
import pf.Canvas
import pf.Clipboard
import pf.Grants
import pf.Program
import pf.Pty
import pf.Signals as Engine exposing [Elem, Signal]
import pf.SignalsUi as Ui
import pf.Wire
import pf.Worker

grants = Grants.use([
	Grants.workers,
	Grants.pty,
	Grants.clipboard,
	Grants.clipboard_read,
])

main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([
	launch.registration(),
	output.registration(),
	send.registration(),
])

Profile : [PowerShell, CommandPrompt, Wsl]

Launch : { session : Pty.Session, control : Pty.Control }

LaunchError : [Start(Pty.SpawnError), Split(Pty.SplitError)]

Operation : [Write(Wire.Bytes), Resize(Pty.Size), Stop]

Input : { control : Pty.Control, operation : Operation }

Reader : [Offline, Read(Pty.Session)]

Writer : [Disconnected, Waiting, Ready(Pty.Control), Sending(Input)]

Tab : {
	id : Str,
	profile : Profile,
	reader : Reader,
	writer : Writer,
	pending : List(Operation),
	grid : VtGrid,
	status : Str,
}

Workspace : { tabs : List(Tab), selected : Str, profile : Profile, next : U64, size : Pty.Size }

launch : Worker.Task(Profile, Launch, LaunchError)
launch = Worker.task({
	name: "terminal/start",
	run!: |profile| {
		started = match profile {
			PowerShell => match Pty.spawn!({ program: "pwsh.exe", args: ["-NoLogo"] }) {
				Err(NotFound) => Pty.spawn!({ program: "powershell.exe", args: ["-NoLogo"] })
				result => result
			}
			CommandPrompt => Pty.spawn!({ program: "cmd.exe", args: ["/d"] })
			Wsl => Pty.spawn!({ program: "wsl.exe" })
		}
		session = started ? |error| Start(error)
		control = session.writer!() ? |error| Split(error)
		Ok({ session, control })
	},
})

Frame : [Bytes(Wire.Bytes), Exit(I32)]

output : Worker.StreamTask(Pty.Session, Frame, Pty.IoError)
output = Worker.stream({
	name: "terminal/output",
	run!: |session| Ok(
		Stream.custom(
			Reading(session.output()),
			Err(Unknown),
			|state| match state {
				Done => Err(NoMore)
				Reading(stream) => {
					var $reader = stream
					while Bool.True {
						match Stream.next!($reader) {
							Skip({ rest }) => {
								$reader = rest
							}
							One({ item, rest }) => return Ok((
								item.map_ok(
									|list| Bytes({ list: list }),
								),
								Reading(rest),
							))
							Done => return Ok((session.wait!().map_ok(|code| Exit(code)), Done))
						}
					}
				}
			},
		),
	),
})

send : Worker.Task(Input, Pty.Control, Pty.IoError)
send = Worker.task({
	name: "terminal/input",
	run!: |{ control, operation }| {
		match operation {
			Write(bytes) => control.write!(bytes.to_list())?
			Resize(size) => control.resize!(size)?
			Stop => control.kill!() ? |WrongContext| WrongContext
		}
		Ok(control)
	},
})

profile_name : Profile -> Str
profile_name = |profile| match profile {
	PowerShell => "PowerShell"
	CommandPrompt => "Command Prompt"
	Wsl => "WSL"
}

dimensions : Pty.Size -> VtGrid.Size
dimensions = |size| { columns: size.columns.to_u64(), rows: size.rows.to_u64() }

add : Workspace -> Workspace
add = |workspace| {
	if workspace.tabs.len() >= 6 {
		return workspace
	}
	id = workspace.next.to_str()
	tab : Tab
	tab = {
		id,
		profile: workspace.profile,
		reader: Offline,
		writer: Waiting,
		pending: [Resize(workspace.size)],
		grid: VtGrid.new(dimensions(workspace.size)),
		status: "Starting",
	}
	{ ..workspace, next: workspace.next + 1, selected: id, tabs: workspace.tabs.append(tab) }
}

close : Workspace, Str -> Workspace
close = |workspace, id| {
	tabs = workspace.tabs.drop_if(|tab| tab.id == id)
	if workspace.selected != id {
		return { ..workspace, tabs }
	}
	selected = tabs.last().map_ok(|tab| tab.id) ?? ""
	{ ..workspace, tabs, selected }
}

current : Workspace -> Try(Tab, [NoTab])
current = |workspace| workspace.tabs.find_first(|tab| tab.id == workspace.selected).map_err(|_| NoTab)

change : Str, (Tab -> Tab) -> Engine.Write(_)
change = |id, update| cells.workspace.update(
	|workspace| {
		..workspace,
		tabs: workspace.tabs.map(|tab| if (tab.id == id) update(tab) else tab),
	},
)

## A write consumes the control handle and returns it. Only the pending
## queue changes while the worker holds the handle.
pump : Tab -> Tab
pump = |tab| match (tab.writer, tab.pending) {
	(Ready(control), [operation, .. as pending]) => { ..tab, writer: Sending({ control, operation }), pending }
	_ => tab
}

queue : Tab, Operation -> Tab
queue = |tab, operation| {
	if tab.writer == Disconnected {
		return tab
	}
	pending = match operation {
		Stop => []
		Resize(_) => tab.pending.drop_if(
			|item| match item {
				Resize(_) => Bool.True
				_ => Bool.False
			},
		)
		Write(_) if tab.pending.len() >= 256 => return { ..tab, status: "Input queue full" }
		_ => tab.pending
	}
	pump({ ..tab, pending: pending.append(operation) })
}

resize : Workspace, Canvas.Size -> Workspace
resize = |workspace, box| {
	size : Pty.Size
	size = { columns: ((box.width.max(16) - 16) // 9).max(1).min(320).to_u16_wrap(), rows: ((box.height.max(16) - 16) // 19).max(1).min(120).to_u16_wrap() }
	if size == workspace.size {
		return workspace
	}
	tabs = workspace.tabs.map(|tab| queue({ ..tab, grid: tab.grid.resize(dimensions(size)) }, Resize(size)))
	{ ..workspace, size, tabs }
}

initial : Workspace
initial = add({ tabs: [], selected: "", next: 1, size: { columns: 120, rows: 30 }, profile: PowerShell })

paste_request : [Idle, Paste(Str)]
paste_request = Idle

store = Engine.store(
	WorkspaceStore,
	{
		workspace: Engine.cell(initial),
		paste: Engine.cell(paste_request),
		message: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

## Mount a set of jobs once per tab. Switching the displayed screen leaves
## the other shells running. Removing a row cancels all of its jobs.
sessions : Signal(Engine.StoreRoot(_), Workspace) -> Elem(Engine.StoreRoot(_))
sessions = |workspace| Engine.each(
	workspace.map(|state| Engine.Rows.distinct(state.tabs, |tab| tab.id)),
	|row| {
		start = Engine.watch(
			row.item().map(|tab| { id: tab.id, profile: tab.profile }),
			|request| [launch.ask(request.profile)],
			Engine.react(
				|request, result| [
					change(
						request.id,
						|tab| match result {
							Ok({ session, control }) => pump({ ..tab, reader: Read(session), writer: Ready(control), status: "Running" })
							Err(error) => { ..tab, writer: Disconnected, pending: [], status: "Could not start: ${Str.inspect(error)}" }
						},
					),
				],
			),
		)
		listen = Engine.watch_latest(
			row.item().map(|tab| { id: tab.id, reader: tab.reader }),
			|request| match request.reader {
				Read(session) => [output.ask(session)]
				Offline => []
			},
			Engine.react(
				|request, frame| [
					change(
						request.id,
						|tab| match frame {
							Ok(Update(Bytes(bytes))) => { ..tab, grid: tab.grid.feed(bytes.to_list()) }
							Ok(Update(Exit(code))) => { ..tab, writer: Disconnected, pending: [], status: "Exited (${code.to_str()})" }
							Ok(Ended) => { ..tab, reader: Offline }
							Err(error) => { ..tab, reader: Offline, writer: Disconnected, pending: [], status: "Stream ended: ${Str.inspect(error)}" }
						},
					),
				],
			),
		)
		write = Engine.watch_latest(
			row.item().map(|tab| { id: tab.id, writer: tab.writer }),
			|request| match request.writer {
				Sending(input) => [send.ask(input)]
				_ => []
			},
			Engine.react(
				|request, result| [
					change(
						request.id,
						|tab| match result {
							Ok(control) => pump({ ..tab, writer: Ready(control) })
							Err(error) => { ..tab, writer: Disconnected, pending: [], status: "Input failed: ${Str.inspect(error)}" }
						},
					),
				],
			),
		)
		Engine.element("prim-box", [Engine.attr("layout-h", "0")], [start, listen, write])
	},
)

terminal_keys : Engine.Keymap
terminal_keys = {
	keys = "abcdefghijklmnopqrstuvwxyz0123456789;=,-./`[\\]' ".to_utf8().map(|byte| Str.from_utf8_lossy([byte]))
	navigation = ["Enter", "Escape", "Tab", "Backspace", "Delete", "Home", "End", "ArrowUp", "ArrowDown", "ArrowLeft", "ArrowRight", "PageUp", "PageDown"]
	plain = keys.concat(navigation).map(Engine.Chord.plain)
	Engine.Keymap.prevent(
		plain.concat(plain.map(|chord| chord.with_shift())).concat(plain.map(|chord| chord.with_ctrl())).append(Engine.Chord.plain("v").with_ctrl().with_shift()),
	).outside_text()
}

key_bytes : Engine.Key -> List(U8)
key_bytes = |event| {
	if event.ctrl {
		return match event.key.to_utf8() {
			[value] if value >= 'a' and value <= 'z' => [value - 'a' + 1]
			[value] if value >= 'A' and value <= 'Z' => [value - 'A' + 1]
			_ => []
		}
	}
	match event.key {
		"Enter" => [13]
		"Tab" if event.shift => [27, '[', 'Z']
		"Tab" => [9]
		"Escape" => [27]
		"Backspace" => [127]
		"Delete" => [27, '[', '3', '~']
		"Home" => [27, '[', 'H']
		"End" => [27, '[', 'F']
		"ArrowUp" => [27, '[', 'A']
		"ArrowDown" => [27, '[', 'B']
		"ArrowRight" => [27, '[', 'C']
		"ArrowLeft" => [27, '[', 'D']
		"PageUp" => [27, '[', '5', '~']
		"PageDown" => [27, '[', '6', '~']
		text => text.to_utf8()
	}
}

input : Str, List(U8) -> Engine.Write(_)
input = |id, bytes| change(id, |tab| queue(tab, Write({ list: bytes })))

paste : () -> Elem(Engine.StoreRoot(_))
paste = || Engine.watch(
	cells.paste.signal(),
	|request| match request {
		Idle => []
		Paste(_) => [Clipboard.read_text({})]
	},
	Engine.react(
		|request, result| match (request, result) {
			(Paste(_), Ok(text)) if text.to_utf8().len() > 65536 => [cells.paste.set(Idle), cells.message.set("Paste limit is 64 KiB")]
			(Paste(id), Ok(text)) => [
				input(id, text.replace_each("\r\n", "\n").replace_each("\n", "\r").to_utf8()),
				cells.paste.set(Idle),
				cells.message.set("Pasted"),
			]
			(_, Err(error)) => [cells.paste.set(Idle), cells.message.set("Paste: ${Str.inspect(error)}")]
			_ => []
		},
	),
)

## A tab strip has a fixed list of keys. Only the strip remounts when
## the count changes. The workers use stable session ids.
strip : Signal(Engine.StoreRoot(_), Workspace) -> Elem(Engine.StoreRoot(_))
strip = |workspace| Engine.switch(
	workspace.map(|state| state.tabs.len()),
	[0, 1, 2, 3, 4, 5, 6],
	|count| {
		if count == 0 {
			return Ui.text("Choose a profile and open a tab.")
		}
		var $items = []
		for index in 0.U64..<count {
			tab = workspace.map(|state| state.tabs.get(index))
			$items = $items.append(
				Ui.tab_with(
					index.to_str(),
					tab.map(|entry| entry.map_ok(|value| profile_name(value.profile)) ?? ""),
					{
						closable: Bool.True,
						on_close: OnClose(
							Engine.handle_by(
								tab,
								|entry, _| match entry {
									Ok(value) => [cells.workspace.update(|state| close(state, value.id))]
									Err(_) => []
								},
							),
						),
					},
				),
			)
		}
		Ui.tabs(
			{
				label: "Terminal sessions",
				label_visibility: AccessibleOnly,
				selected: workspace.map(|state| (state.tabs.find_first_index(|tab| tab.id == state.selected) ?? 0).to_str()),
				on_select: Engine.handle_by(
					workspace,
					|state, key| match state.tabs.get(U64.from_str(key) ?? 0) {
						Ok(tab) => [cells.workspace.update(|latest| { ..latest, selected: tab.id })]
						Err(_) => []
					},
				),
				style: Document,
				overflow_picker: Bool.True,
			},
			$items,
			Ui.empty(),
		)
	},
)

sidebar : Signal(Engine.StoreRoot(_), Workspace) -> Elem(Engine.StoreRoot(_))
sidebar = |workspace| {
	selected = workspace.map(|state| state.selected)
	Ui.vstack(
		{ spacing: 12, padding: 8, align: Stretch },
		[
			Ui.text_with("Profiles", { style: Subtitle }),
			Ui.combo_box(
				{
					label: "Shell",
					selected: workspace.map(|state| Selected(profile_name(state.profile))),
					on_select: Engine.handle(
						|choice| [
							cells.workspace.update(
								|state| {
									..state,
									profile: match choice {
										Selected("Command Prompt") => CommandPrompt
										Selected("WSL") => Wsl
										_ => PowerShell
									},
								},
							),
						],
					),
				},
				Ui.options([PowerShell, CommandPrompt, Wsl].map(|profile| { key: profile_name(profile), label: profile_name(profile) })),
			),
			Ui.button(
				"New tab",
				{
					enabled: workspace.map(|state| state.tabs.len() < 6),
					on_press: Engine.handle(|_| [cells.workspace.update(add)]),
					emphasis: Accent,
				},
			),
			Ui.button(
				"Close tab",
				{
					enabled: selected.map(|id| !id.is_empty()),
					on_press: Engine.handle_by(selected, |id, _| [cells.workspace.update(|state| close(state, id))]),
				},
			),
			Ui.button(
				"End session",
				{
					enabled: workspace.map(|state| current(state).map_ok(|tab| tab.writer != Disconnected) ?? Bool.False),
					on_press: Engine.handle_by(selected, |id, _| [change(id, |tab| queue(tab, Stop))]),
				},
			),
			Ui.text_with("Shortcuts", { style: Subtitle }),
			Ui.vstack(
				{ spacing: 4, align: Stretch },
				[
					("Ctrl+Shift+C", "Copy screen"),
					("Ctrl+Shift+V", "Paste"),
					("Ctrl+C", "Interrupt"),
					("Tab", "Complete"),
				].map(
					|(keys, action)| Ui.hstack(
						{ spacing: 8, align: Center },
						[
							Ui.panel({ surface: Transparent, padding: 0, width: Fixed(86) }, Ui.text_with(Engine.const(keys), { style: Caption })),
							Ui.text_with(Engine.const(action), { style: Caption, tone: SecondaryText }),
						],
					),
				),
			),
			Ui.text_with("Paste sends each line straight to the shell.", { style: Caption, tone: SecondaryText }),
		],
	)
}

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	workspace = cells.workspace.signal()
	selected = workspace.map(|state| state.selected)
	accepts_input = workspace.map(|state| current(state).map_ok(|tab| tab.writer != Disconnected) ?? Bool.False)
	screen = workspace.map(|state| current(state).map_ok(|tab| tab.grid) ?? VtGrid.new(dimensions(state.size)))
	status = workspace.map(
		|state| match current(state) {
			Err(_) => "No active session"
			Ok(tab) => "${profile_name(tab.profile)}  /  ${tab.status}  /  ${state.size.columns.to_str()} x ${state.size.rows.to_str()}"
		},
	)
	Ui.window(
		{
			title: Engine.const(Title("Terminal Workspace")),
			appearance: Engine.const({ backdrop: Mica, corners: Rounded }),
			min_size: Engine.const(Constrained({ width: Dip(720), height: Dip(480) })),
		},
		Engine.element(
			"prim-box",
			[
				Engine.attr("layout-dir", "column"),
				Engine.attr("layout-align", "stretch"),
				Engine.attr("layout-w", "100%"),
				Engine.attr("layout-h", "100%"),
				Engine.attr("layout-pad", "12"),
				Engine.attr("layout-gap", "8"),
				Engine.on_document_key(
					{ keymap: Engine.const(terminal_keys) },
					Engine.handle_by(
						selected,
						|id, event| {
							if id.is_empty() {
								return []
							}
							if event.ctrl and event.shift {
								return [cells.paste.set(Paste(id))]
							}
							bytes = key_bytes(event)
							if (bytes.is_empty()) [] else [input(id, bytes)]
						},
					),
				),
			],
			[
				sessions(workspace),
				paste(),
				Ui.hstack(
					{ spacing: 8, align: Center },
					[
						Ui.text_with("Terminal Workspace", { style: Title }),
						Ui.spacer(),
						Ui.copy_button(
							"Copy screen",
							{
								enabled: selected.map(|id| !id.is_empty()),
								shortcut: CtrlShiftC,
								text: screen.map(|grid| grid.copy()),
								on_result: Engine.handle(|result| [cells.message.set(Str.inspect(result))]),
								tooltip: Engine.const("Ctrl+Shift+C"),
							},
						),
						Ui.button(
							"Paste",
							{
								enabled: accepts_input,
								tooltip: Engine.const("Ctrl+Shift+V"),
								on_press: Engine.handle_by(selected, |id, _| [cells.paste.set(Paste(id))]),
							},
						),
						Ui.button(
							"Interrupt",
							{
								enabled: accepts_input,
								on_press: Engine.handle_by(selected, |id, _| [input(id, [3])]),
							},
						),
					],
				),
				strip(workspace),
				Ui.flex(
					1,
					Ui.split_pane(
						{ orientation: Horizontal, initial_primary: 210, min_primary: 180, min_secondary: 320, height: Fill },
						sidebar(workspace),
						Engine.element(
							"prim-box",
							[
								Engine.attr("layout-dir", "column"),
								Engine.attr("layout-align", "stretch"),
								Engine.attr("layout-w", "100%"),
								Engine.attr("layout-h", "100%"),
								Engine.attr("fill", "@layer.default"),
								Engine.attr("border-color", "@stroke.card.default"),
								Engine.attr("border-width", "1"),
								Engine.attr("radius", "8"),
								Engine.attr("clip", "true"),
							],
							[Screen.view(screen, Engine.handle(|box| [cells.workspace.update(|state| resize(state, box))]))],
						),
					),
				),
				Ui.hstack({ align: Center }, [Ui.status_text(status, {}), Ui.spacer(), Ui.text(cells.message.signal())]),
			],
		),
	)
}

## Closing a background tab preserves the active id.
expect close(add(initial), "1").selected == "2"

## Repeated layout events coalesce before the terminal starts.
expect {
	state = resize(initial, { width: 916, height: 491 })
	active = current(state)?
	active.pending == [Resize({ columns: 100, rows: 25 })]
}

## Terminal keys use VT bytes. Ctrl+C interrupts the child.
expect {
	event : Engine.Key
	event = { key: "c", code: "KeyC", ctrl: Bool.True, alt: Bool.False, shift: Bool.False, meta: Bool.False, repeat: Bool.False, composing: Bool.False, heard: Engine.Chord.plain("c").with_ctrl() }
	key_bytes(event) == [3]
}
