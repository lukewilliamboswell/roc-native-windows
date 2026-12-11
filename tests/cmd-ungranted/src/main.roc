app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Cmd
import pf.Engine
import pf.Grants
import pf.Pty
import pf.Ui
import pf.Worker

## A process fixture cannot grant permission to run a program. This app
## registers workers alone. Both launch paths must answer `NotGranted`.
main = Engine.program_store({}, |_| store, |_| view()).with_workers([run.registration()])

grants = Grants.use([Grants.workers])

run : Worker.Task({}, Str, Worker.Never)
run = Worker.task({
	name: "roc-native-windows.test/cmd-ungranted/run",
	run!: |{}| {
		pty = match Pty.spawn!({ program: "tool" }) {
			Ok(_) => "Started"
			Err(problem) => Str.inspect(problem)
		}
		cmd = match Cmd.new("tool").output!() {
			Ok({ exit_code, .. }) => "Ran, exit ${exit_code.to_str()}"
			Err(problem) => Str.inspect(problem)
		}
		Ok("Cmd ${cmd}, Pty ${pty}")
	},
})

store = Engine.store(
	Ungranted,
	{
		running: Engine.cell(Bool.False),
		note: Engine.cell("This app does not register Grants.cmd."),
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
