app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import pf.Grants
import pf.System
import pf.Trace
import pf.Ui
import pf.Worker

# A fixture for the observatory's trace: jobs that sleep, answer, record an
# event of their own and crash, with a way to stop one that is running and
# a handler that crashes the page. `tests/star/observatory` checks captures
# of its specs against the host's models.

main = Engine.program_store({}, |_| store, |_| view()).with_workers([nap.registration(), count.registration(), boom.registration()])

grants = Grants.use([Grants.workers])

## A job that sleeps for three seconds.
nap : Worker.Task({}, Str, Worker.Never)
nap = Worker.task({
	name: "roc-native-windows.test/trace-fixture/nap",
	run!: |{}| Ok(
		match System.sleep!(3000) {
			Ok({}) => "Slept"
			Err(problem) => Str.inspect(problem)
		},
	),
})

## What the counting job records of itself in the trace.
Counted : { total : U64, items : List(Str) }

## A job that answers at once, and records an event of its own first.
count : Worker.Task({}, Str, Worker.Never)
count = Worker.task({
	name: "roc-native-windows.test/trace-fixture/count",
	run!: |{}| {
		counted : Counted
		counted = { total: 3, items: ["one", "two", "three"] }
		Trace.event!("fixture.counted", counted)
		Ok("Counted")
	},
})

## A job that crashes after it starts.
boom : Worker.Task({}, Str, Worker.Never)
boom = Worker.task({
	name: "roc-native-windows.test/trace-fixture/boom",
	run!: |{}| {
		_ = System.sleep!(1)
		crash "the job crashed"
	},
})

store = Engine.store(
	TraceJig,
	{
		napping: Engine.cell(Bool.False),
		counting: Engine.cell(Bool.False),
		booming: Engine.cell(Bool.False),
		presses: Engine.cell(0.U64),
		events: Engine.cell(Trace.log({})),
	}.Engine.Cells,
)

cells = store.cells()

## Count a press and record it in the trace, from the handler's own turn.
pressed : Str -> List(Engine.Write(_))
pressed = |label| [
	cells.presses.update(|presses| presses + 1),
	cells.events.update(|log| Trace.write(log, [Trace.event("fixture.pressed", { button: label })])),
]

view = || {
	Ui.window(
		{ title: Engine.const(Title("Trace fixture")) },
		Ui.vstack(
			{ padding: 16 },
			[
				Trace.record(cells.events.signal()),
				Ui.text(cells.presses.signal().map(|presses| "Pressed ${presses.to_str()}")),
				Ui.button("Nap", { on_press: Engine.handle(|_| pressed("Nap").append(cells.napping.set(Bool.True))) }),
				Ui.button("Wake", { on_press: Engine.handle(|_| pressed("Wake").append(cells.napping.set(Bool.False))) }),
				Worker.resource_when(
					nap,
					cells.napping.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "Not slept")),
				),
				Ui.button("Count", { on_press: Engine.handle(|_| pressed("Count").append(cells.counting.set(Bool.True))) }),
				Worker.resource_when(
					count,
					cells.counting.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "Not counted")),
				),
				Ui.button("Boom", { on_press: Engine.handle(|_| pressed("Boom").append(cells.booming.set(Bool.True))) }),
				Worker.resource_when(
					boom,
					cells.booming.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "Not boomed")),
				),
				Ui.button("Crash page", { on_press: Engine.handle(|_| crash "the page crashed") }),
			],
		),
	)
}
