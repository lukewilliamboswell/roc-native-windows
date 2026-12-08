app [main, native] { pf: platform "../../../platform/main.roc" }

import pf.Engine
import pf.Ui
import pf.Win
import pf.Worker

## An app that uses `Win.Cmd` without the grant: it registers workers but
## not `Win.Features.cmd`, so every launch answers `NotPermitted`, even one
## a spec scripts with a process fixture.
main = Engine.program_store({}, |_| store, |_| view()).with_workers([run.registration()])

native = Win.Features.use([Win.Features.workers])

run : Worker.Task({}, Str, Worker.Never)
run = Worker.task({
	name: "roc-native-windows.test/cmd-ungranted/run",
	run!: |{}| Ok(
		match Win.Cmd.new("tool").output!() {
			Ok({ exit_code, .. }) => "Ran, exit ${exit_code.to_str()}"
			Err(problem) => Str.inspect(problem)
		},
	),
})

store = Engine.store(
	Ungranted,
	{
		running: Engine.cell(Bool.False),
		note: Engine.cell("This app does not register Win.Features.cmd."),
	}.Engine.Cells,
)

cells = store.cells()

view = || {
	Ui.window(
		{ title: Engine.const(Title("Ungranted Cmd")) },
		Ui.vstack(
			{ padding: 16 },
			[
				Ui.text(cells.note.signal()),
				Ui.button("Run", { on_press: Engine.handle(|_| [cells.running.set(Bool.True)]) }),
				Worker.resource_when(
					run,
					cells.running.signal().map(|on| if (on) Run({}) else Skip),
					|remote| Ui.text(remote.map(|r| r.answered() ?? "Not run")),
				),
			],
		),
	)
}
