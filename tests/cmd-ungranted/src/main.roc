app [grants, main] { pf: platform "../../../platform/main.roc" }

import pf.Audio
import pf.Cmd
import pf.Grants
import pf.Hid
import pf.Program
import pf.Pty
import pf.Serial
import pf.Signals as Engine
import pf.SignalsUi as Ui
import pf.Sqlite
import pf.Telemetry
import pf.Worker

## Workers run, but neither a worker nor a fixture can grant extra authority.
main : Program.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([run.registration()])

grants = Grants.use([Grants.workers])

Report : { processes : Str, devices : Str, local : Str }

run : Worker.Task({}, Report, Worker.Never)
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
		serial = denial(Serial.list_ports!())
		hid = denial(Hid.list_devices!())
		sql = denial(Sqlite.open_memory!())
		pcm = denial(Audio.open_pcm!({ device: DeviceId("spec-speakers") }))
		Ok({
			processes: "Cmd ${cmd}, Pty ${pty}",
			devices: "Serial ${serial}, HID ${hid}",
			local: "SQLite ${sql}, PCM ${pcm}",
		})
	},
})

denial : Try(a, error) -> Str
denial = |answer| match answer {
	Ok(_) => "Allowed"
	Err(problem) => Str.inspect(problem)
}

store = Engine.store(
	Ungranted,
	{
		running: Engine.cell(Bool.False),
		sample: Engine.cell("No sample"),
		track: Engine.cell("No track"),
	}.Engine.Cells,
)

cells = store.cells()

view = || {
	Ui.window(
		{ title: Engine.const(Title("Worker grant checks")) },
		Ui.vstack(
			{ padding: 16 },
			[
				Engine.watch_latest(
					cells.running.signal(),
					|on| if (on) [Telemetry.sample_system({})] else [],
					Engine.react(|_, result| [cells.sample.set("Telemetry ${denial(result)}")]),
				),
				Engine.watch_latest(
					cells.running.signal(),
					|on| if (on) [Audio.open(AssetSource("missing"))] else [],
					Engine.react(|_, result| [cells.track.set("Audio ${denial(result)}")]),
				),
				Ui.text(cells.sample.signal()),
				Ui.text(cells.track.signal()),
				Ui.button("Run", { on_press: Engine.handle(|_| [cells.running.set(Bool.True)]) }),
				Worker.resource_when(
					run,
					cells.running.signal().map(|on| if (on) Run({}) else Skip),
					|remote| {
						report = remote.map(|r| r.answered() ?? { processes: "Not run", devices: "", local: "" })
						Ui.vstack({}, [Ui.text(report.map(|r| r.processes)), Ui.text(report.map(|r| r.devices)), Ui.text(report.map(|r| r.local))])
					},
				),
			],
		),
	)
}
