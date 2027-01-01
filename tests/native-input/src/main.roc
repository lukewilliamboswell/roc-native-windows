app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Cmd
import pf.Grants
import pf.Look
import pf.Signals as Engine
import pf.SignalsUi as Ui
import pf.System
import pf.Tcp
import pf.Worker

main = Engine.program_store({}, |_| store, |_| view()).with_workers([draw.registration(), nap.registration(), count.registration(), run.registration(), ticks.registration(), dial.registration(), follow.registration(), missing.registration(), stop.registration()])

grants = Grants.use([
	Grants.workers,
	Grants.cmd,
	Grants.tcp({ endpoints: [Exact("echo.test", 7), Exact("unscripted.test", 636)] }),
])

## A job that reads its clocks and random bytes, which a spec makes
## deterministic: its own random stream or a `job-inputs` fixture, and
## the spec's virtual clocks.
draw : Worker.Task({}, Str, Worker.Never)
draw = Worker.task({
	name: "roc-native-windows.test/native-input/draw",
	run!: |{}| {
		bytes = match System.random_bytes!(8) {
			Ok(drawn) => hex(drawn)
			Err(problem) => Str.inspect(problem)
		}
		now = match System.now_ms!() {
			Ok(ms) => ms.to_str()
			Err(problem) => Str.inspect(problem)
		}
		elapsed = match (System.monotonic_ms!(), System.monotonic_ms!()) {
			(Ok(first), Ok(second)) => Str.inspect(second.elapsed_ms_since(first))
			_ => "no mark"
		}
		Ok("Drew ${bytes} at ${now}, ${elapsed}")
	},
})

## A job that sleeps, and one that answers at once: with one worker
## thread, the second answers while the first sleeps.
nap : Worker.Task({}, Str, Worker.Never)
nap = Worker.task({
	name: "roc-native-windows.test/native-input/nap",
	run!: |{}| Ok(
		match System.sleep!(3000) {
			Ok({}) => "Slept"
			Err(problem) => Str.inspect(problem)
		},
	),
})

## A job that runs programs: `cmd.exe` to its end with `output!`, then
## again with `spawn!`, reading its output line by line. In a spec without
## `(live-effects cmd)` the first answers that no fixture simulates it.
run : Worker.Task({}, Str, Worker.Never)
run = Worker.task({
	name: "roc-native-windows.test/native-input/run",
	run!: |{}| {
		ran = match Cmd.new("cmd.exe").args(["/d", "/c", "echo ran& exit 7"]).output!() {
			Ok({ exit_code, stdout, stderr: _ }) => "Exited ${exit_code.to_str()} saying ${Str.from_utf8_lossy(stdout).trim()}"
			Err(problem) => return Ok(Str.inspect(problem))
		}
		lines = match Cmd.new("cmd.exe").args(["/d", "/c", "echo one& echo two"]).spawn!() {
			Ok(process) => {
				read = drain!(process.stdout_lines(), [])
				waited = match process.wait!() {
					Ok(code) => code.to_str()
					Err(problem) => Str.inspect(problem)
				}
				"lines ${Str.join_with(read, ", ")}; waited ${waited}"
			}
			Err(problem) => Str.inspect(problem)
		}
		Ok("${ran}; ${lines}")
	},
})

FollowError : [Run(Cmd.RunError), Line(Cmd.LineError)]

## A streaming task that follows a program's output line by line: each
## line is an update as it arrives. In a spec, a fixture paces the lines on
## virtual time.
follow : Worker.StreamTask({}, Str, FollowError)
follow = Worker.stream({
	name: "roc-native-windows.test/native-input/follow",
	run!: |{}| match Cmd.new("tool").args(["--paced"]).spawn!() {
		Ok(process) => Ok(process.stdout_lines().map(|line| line.map_err(|problem| Line(problem))))
		Err(problem) => Err(Run(problem))
	},
})

## A program that is not there.
missing : Worker.Task({}, Str, Worker.Never)
missing = Worker.task({
	name: "roc-native-windows.test/native-input/missing",
	run!: |{}| Ok(
		match Cmd.new("missing-tool").output!() {
			Ok({ exit_code, .. }) => "Ran, exit ${exit_code.to_str()}"
			Err(problem) => Str.inspect(problem)
		},
	),
})

## A program that would run until killed: read its first line, kill it,
## and wait for its exit.
stop : Worker.Task({}, Str, Worker.Never)
stop = Worker.task({
	name: "roc-native-windows.test/native-input/stop",
	run!: |{}| match Cmd.new("looper").spawn!() {
		Ok(process) => {
			first = match Stream.next!(process.stdout_lines()) {
				One({ item: Ok(line), rest: _ }) => line
				_ => "nothing"
			}
			_ = process.kill!()
			exit = match process.wait!() {
				Ok(code) => code.to_str()
				Err(problem) => Str.inspect(problem)
			}
			Ok("Killed after ${first}, exit ${exit}")
		}
		Err(problem) => Ok(Str.inspect(problem))
	},
})

format_follow_error : FollowError -> Str
format_follow_error = |err| match err {
	Run(problem) => Str.inspect(problem)
	Line(problem) => Str.inspect(problem)
}

## A line stream's view as text.
following : Worker.Streaming(Str, FollowError) -> Str
following = |stream| {
	latest = match stream.latest {
		Ok(line) => "Line ${line}"
		Err(NoUpdate) => "No line"
	}
	state = match stream.state {
		Unasked => "unasked"
		Open => "open"
		Ended => "ended"
		NotStarted(why) => "not started: ${format_follow_error(why)}"
		Failed(why) => "failed: ${format_follow_error(why)}"
		_ => "stopped"
	}
	"${latest} after ${stream.updates.to_str()} lines, ${state}"
}

drain! : Stream(Try(Str, _)), List(Str) => List(Str)
drain! = |stream, read| match Stream.next!(stream) {
	Done => read
	Skip({ rest }) => drain!(rest, read)
	One({ item: Ok(line), rest }) => drain!(rest, read.append(line))
	One({ item: Err(problem), rest: _ }) => read.append(Str.inspect(problem))
}

count : Worker.Task({}, Str, Worker.Never)
count = Worker.task({
	name: "roc-native-windows.test/native-input/count",
	run!: |{}| Ok("Counted"),
})

TickError : [NoTicksAsked, BrokeAt(U64), WrongContext]

format_tick_error : TickError -> Str
format_tick_error = |err| match err {
	NoTicksAsked => "no ticks asked for"
	BrokeAt(n) => "broke at ${n.to_str()}"
	WrongContext => "ticks must run in a worker"
}

## A streaming task: `wanted` updates, paced by sleeps, then the end. The
## fourth tick is an item error, so asking for more fails part way, and
## asking for none never starts.
ticks : Worker.StreamTask(U64, U64, TickError)
ticks = Worker.stream({
	name: "roc-native-windows.test/native-input/ticks",
	run!: |wanted| {
		if wanted == 0 {
			return Err(NoTicksAsked)
		}
		paced = Stream.custom(
			0.U64,
			Ok(wanted),
			|n| if (n >= wanted) Err(NoMore) else {
				item = System.sleep!(100).map_ok(|_| n + 1)
				Ok((item, n + 1))
			},
		)
		# A lambda, not a named function: `Stream.map` takes an effectful one.
		Ok(paced.map(|item| checked(item?)))
	},
})

checked : U64 -> Try(U64, TickError)
checked = |n| if (n == 4) Err(BrokeAt(4)) else Ok(n)

## A stream's view as text.
ticking : Worker.Streaming(U64, TickError) -> Str
ticking = |stream| {
	latest = match stream.latest {
		Ok(n) => "Tick ${n.to_str()}"
		Err(NoUpdate) => "No tick"
	}
	state = match stream.state {
		Unasked => "unasked"
		Open => "open"
		Ended => "ended"
		NotStarted(why) => "not started: ${format_tick_error(why)}"
		Failed(why) => "failed: ${format_tick_error(why)}"
		_ => "stopped"
	}
	"${latest} after ${stream.updates.to_str()} updates, ${state}"
}

## A job that dials a granted endpoint the spec scripted nothing for,
## and one the grant does not list. In a spec no real socket opens: the
## first answers the simulation's code, and the second is refused by the
## grant before the simulation is asked.
dial : Worker.Task({}, Str, Worker.Never)
dial = Worker.task({
	name: "roc-native-windows.test/native-input/dial",
	run!: |{}| {
		granted = match Tcp.connect_tls!({ host: "unscripted.test", port: 636 }) {
			Ok(_) => "connected"
			Err(problem) => Str.inspect(problem)
		}
		denied = match Tcp.connect!({ host: "denied.test", port: 7 }) {
			Ok(_) => "connected"
			Err(problem) => Str.inspect(problem)
		}
		Ok("Dialled ${granted}, ${denied}")
	},
})

hex : List(U8) -> Str
hex = |bytes| {
	digits = "0123456789abcdef".to_utf8()
	digit = |n| digits.get(n.to_u64()) ?? '?'
	Str.from_utf8(bytes.fold([], |out, b| out.append(digit(b // 16)).append(digit(b % 16)))) ?? "?"
}

store = Engine.store(
	InputJig,
	{
		trace: Engine.cell(""),
		value: Engine.cell(35.I32),
		open: Engine.cell(Bool.False),
		row: Engine.cell(1.U64),
		uncaptured: Engine.cell(Bool.True),
		drawing: Engine.cell(Bool.False),
		napping: Engine.cell(Bool.False),
		counting: Engine.cell(Bool.False),
		commanding: Engine.cell(Bool.False),
		ticks_asked: Engine.cell(NotAsked),
		dialling: Engine.cell(Bool.False),
		following: Engine.cell(Bool.False),
		missing: Engine.cell(Bool.False),
		stopping: Engine.cell(Bool.False),
	}.Engine.Cells,
)

cells = store.cells()

view = || {
	Ui.window(
		{ title: Engine.const(Title("Input fixture")) },
		Ui.vstack(
			{ padding: 16 },
			[
				Ui.text(cells.trace.signal()),
				Ui.slider(
					cells.value.signal(),
					{
						label: "Divider",
						step: 7,
						range: { min: -10, max: 100 },
						on_change: Engine.handle(|value| if (value == 99) [] else [cells.value.set(value)]),
					},
				),
				Ui.button("Remount", { on_press: Engine.handle(|_| [cells.row.update(|value| value + 1)]) }),
				Ui.button("Draw", { on_press: Engine.handle(|_| [cells.drawing.set(Bool.True)]) }),
				Worker.resource_when(
					draw,
					cells.drawing.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "")),
				),
				Ui.button("Nap", { on_press: Engine.handle(|_| [cells.napping.set(Bool.True)]) }),
				Worker.resource_when(
					nap,
					cells.napping.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "Not slept")),
				),
				Ui.button("Count", { on_press: Engine.handle(|_| [cells.counting.set(Bool.True)]) }),
				Worker.resource_when(
					count,
					cells.counting.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "Not counted")),
				),
				Ui.button("Run", { on_press: Engine.handle(|_| [cells.commanding.set(Bool.True)]) }),
				Worker.resource_when(
					run,
					cells.commanding.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "Not run")),
				),
				Ui.button("Tick 3", { on_press: Engine.handle(|_| [cells.ticks_asked.set(Asked(3))]) }),
				Ui.button("Tick 5", { on_press: Engine.handle(|_| [cells.ticks_asked.set(Asked(5))]) }),
				Ui.button("Tick 0", { on_press: Engine.handle(|_| [cells.ticks_asked.set(Asked(0))]) }),
				Worker.stream_resource_when(
					ticks,
					cells.ticks_asked.signal().map(
						|asked| match asked {
							Asked(n) => Run(n)
							NotAsked => Skip
						},
					),
					|stream| Ui.text(stream.map(|s| ticking(s))),
				),
				Ui.button("Dial", { on_press: Engine.handle(|_| [cells.dialling.set(Bool.True)]) }),
				Worker.resource_when(
					dial,
					cells.dialling.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "Not dialled")),
				),
				Ui.button("Lines", { on_press: Engine.handle(|_| [cells.following.set(Bool.True)]) }),
				Worker.stream_resource_when(
					follow,
					cells.following.signal().map(|on| if (on) Run({}) else Skip),
					|stream| Ui.text(stream.map(|s| following(s))),
				),
				Ui.button("Missing", { on_press: Engine.handle(|_| [cells.missing.set(Bool.True)]) }),
				Worker.resource_when(
					missing,
					cells.missing.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "Not looked")),
				),
				Ui.button("Kill", { on_press: Engine.handle(|_| [cells.stopping.set(Bool.True)]) }),
				Worker.resource_when(
					stop,
					cells.stopping.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "Not killed")),
				),
				Ui.button("Open modal", { on_press: Engine.handle(|_| [cells.open.set(Bool.True)]) }),
				Engine.each(cells.row.signal().map(|row| Engine.Rows.distinct([row], U64.to_str)), |_| pointer_view()),
				Engine.when(cells.uncaptured.signal(), || uncaptured_view(), || Ui.vstack({}, [])),
				Ui.dialog(
					{
						title: "Modal",
						open: cells.open.signal(),
						on_close_request: Engine.handle(|_| [cells.open.set(Bool.False)]),
					},
					Ui.text("A modal owner guard"),
				),
			],
		),
	)
}

pointer_view = || {
	input : Ui.SurfaceInput(_)
	input = Interactive({
		pointer: Pointer({
			zone: "compare",
			capture: CaptureOnPress,
			move_policy: LatestMove,
			down: Handle(Engine.handle(|event| pointer("D", event))),
			move: Handle(Engine.handle(|event| pointer("M", event))),
			up: Handle(Engine.handle(|event| pointer("U", event))),
			cancel: Handle(Engine.handle(|event| pointer("C", event))),
		}),
		keys: FocusedKeys({
			key: { keymap: Engine.const(Engine.Keymap.prevent([Engine.Chord.plain("ArrowRight")])) },
			handle: Engine.handle(|event| [record(event.key)]),
		}),
	})
	bitmap("Pointer", input)
}

uncaptured_view = || bitmap(
	"Uncaptured",
	Interactive({
		pointer: Pointer({
			zone: "free",
			move: Handle(Engine.handle(uncaptured_move)),
		}),
	}),
)

bitmap = |label, input| {
	raster = Look.raster({ width: 1, height: 1, rgba: [48, 98, 144, 255] })
	Ui.image(Engine.const(raster.map_ok(|value| RasterImage(value)) ?? NoImage), { description: Described({ label: Engine.const(label) }), width: 101, height: 103, input })
}

uncaptured_move : Engine.Pointer -> List(Engine.Write(_))
uncaptured_move = |event| match event.at {
	In({ x: 1000, .. }) =>
		[cells.trace.set("first buttons: ${event.buttons.to_str()}"), cells.uncaptured.set(Bool.False)]
	_ => [cells.trace.set("stale move delivered")]
}

pointer : Str, Engine.Pointer -> List(Engine.Write(_))
pointer = |kind, event|
	match event.at {
		In({ zone: "compare", x, .. }) =>
			[record("${kind}${x.to_str()}")].concat(if (kind == "M") [cells.value.set(x.to_i32() // 100)] else [])
		_ => [record("${kind}O")]
	}

record : Str -> Engine.Write(_)
record = |entry| cells.trace.update(|trace| if (trace.is_empty()) entry else "${trace} ${entry}")
