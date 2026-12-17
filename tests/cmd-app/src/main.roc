app [grants, main] { pf: platform "../../../platform/main.roc" }

import CmdStyle
import pf.Cmd
import pf.Dashboard
import pf.Engine exposing [Elem, Signal]
import pf.Format
import pf.Grants
import pf.SingleInstance
import pf.System
import pf.Ui
import pf.Worker

main : Engine.Program(_)
main = Engine.program_store(
	{ url_schemes: ["roc-programs"] },
	|boot| store_with_boot(boot),
	|_| view(),
).with_workers([follow_tool.registration(), report.registration(), hash_file.registration()])

## `cmd` lets the app run programs; `files` gives it the file picker; `clipboard` copies digests;
## `single_instance` forwards `roc-programs://` activations to the running window.
grants = Grants.use([
	Grants.workers,
	Grants.cmd,
	Grants.files,
	Grants.clipboard,
	Grants.single_instance({ app_id: "Roc.Programs" }),
])

# ── 1. A bundled tool, followed as it runs ─────────────────────────────

## One update from the bundled tool: a line of its output, then its exit
## code.
Progress : [Line(Str), Exited(I32)]

FollowError : [Run(Cmd.RunError), Read(Cmd.LineError), Wait(Cmd.IoError)]

ReportError : [Run(Cmd.RunError), ScriptExited({ exit_code : I32, stderr : Str })]

HashError : [Run(Cmd.RunError), NoDigest, CertutilExited({ exit_code : I32, stdout : Str })]

## Runs `assets/progress.exe` (declared as `progress` in assets.json) and
## sends each line it prints as it arrives, then its exit code. Stopping
## the job, which the page does for Stop, ends the tool.
follow_tool : Worker.StreamTask({}, Progress, FollowError)
follow_tool = Worker.stream({
	name: "roc-native-windows.example/cmd/progress",
	run!: |{}| match Cmd.asset("progress").args(["6", "400"]).stderr(MergeStdout).spawn!() {
		Ok(process) => {
			# `Stream.map` takes a lambda, not a named function.
			lines = process.stdout_lines().map(|line| line.map_ok(|text| Line(text)).map_err(|problem| Read(problem)))
			Ok(Stream.custom({ rest: lines, exited: Bool.False }, Err(Unknown), |state| then_exit!(process, state)))
		}
		Err(problem) => Err(Run(problem))
	},
})

## The tool's lines, and once they end, its exit code.
then_exit! = |process, { rest, exited }| {
	if exited {
		return Err(NoMore)
	}
	match Stream.next!(rest) {
		One({ item, rest: more }) => Ok((item, { rest: more, exited: Bool.False }))
		Skip({ rest: more }) => then_exit!(process, { rest: more, exited })
		Done => {
			exit = process.wait!().map_ok(|code| Exited(code)).map_err(|problem| Wait(problem))
			Ok((exit, { rest, exited: Bool.True }))
		}
	}
}

# ── 2. A bundled PowerShell script ─────────────────────────────────────

## Runs `assets/system-report.ps1` with Windows PowerShell and answers the
## lines it printed. `-File` runs the script and passes no code;
## `-ExecutionPolicy Bypass` applies to this one PowerShell process and
## changes no setting on the machine.
report : Worker.Task({}, List(Str), ReportError)
report = Worker.task({
	name: "roc-native-windows.example/cmd/report",
	run!: |{}| {
		command = Cmd.new("powershell.exe")
			.args(["-NoProfile", "-NonInteractive", "-ExecutionPolicy", "Bypass", "-File"])
			.arg_asset("system-report")
		match command.output!() {
			Ok({ exit_code: 0, stdout, stderr: _ }) => Ok(text_lines(stdout))
			Ok({ exit_code, stdout: _, stderr }) => Err(ScriptExited({ exit_code, stderr: Str.from_utf8_lossy(stderr).trim() }))
			Err(problem) => Err(Run(problem))
		}
	},
})

# ── 3. An installed program on a file the user picks ───────────────────

## Runs Windows' `certutil.exe -hashfile FILE SHA256` on the picked file
## and answers the digest it printed.
hash_file : Worker.Task(Engine.File, Str, HashError)
hash_file = Worker.task({
	name: "roc-native-windows.example/cmd/hash",
	run!: |file| match Cmd.new("certutil.exe").args(["-hashfile"]).arg_file(file).args(["SHA256"]).output!() {
		Ok({ exit_code: 0, stdout, stderr: _ }) => text_lines(stdout).keep_oks(|line| sha256_digest(line)).first().map_err(|_| NoDigest)
		Ok({ exit_code, stdout, stderr: _ }) => Err(CertutilExited({ exit_code, stdout: Str.from_utf8_lossy(stdout).trim() }))
		Err(problem) => Err(Run(problem))
	},
})

## A line that is a SHA-256 digest in hex, which older versions of
## certutil print with a space between bytes, as lowercase hex.
sha256_digest : Str -> Try(Str, [NotDigest])
sha256_digest = |line| {
	hex = line.replace_each(" ", "").to_utf8().map(|byte| if (byte >= 'A' and byte <= 'F') byte + 32 else byte)
	if hex.len() == 64 and hex.all(|byte| (byte >= '0' and byte <= '9') or (byte >= 'a' and byte <= 'f')) {
		Str.from_utf8(hex).map_err(|_| NotDigest)
	} else {
		Err(NotDigest)
	}
}

# ── Shared ─────────────────────────────────────────────────────────────

## Output as lines, without line endings or blank lines.
text_lines : List(U8) -> List(Str)
text_lines = |bytes| Str.from_utf8_lossy(bytes).split_on("\n").map(|line| line.trim()).drop_if(|line| line.is_empty())

## What the page says about a program that did not run.
could_not_run : Cmd.RunError -> Str
could_not_run = |problem| match problem {
	NotGranted => "The app does not register Grants.cmd."
	NotFound => "The program is not there."
	TooManyProcesses({ limit }) => "The app already runs ${limit.to_str()} programs."
	Unavailable(code) => "Windows could not start the program (error ${code.to_str()})."
	other => "The program could not run: ${Str.inspect(other)}"
}

format_follow_error : FollowError -> Str
format_follow_error = |err| match err {
	Run(problem) => could_not_run(problem)
	Read(problem) => "Reading the tool's output failed: ${Str.inspect(problem)}"
	Wait(problem) => "Waiting for the tool failed: ${Str.inspect(problem)}"
}

format_report_error : ReportError -> Str
format_report_error = |err| match err {
	Run(problem) => could_not_run(problem)
	ScriptExited({ exit_code, stderr }) => "The script exited with code ${exit_code.to_str()}. ${stderr}"
}

format_hash_error : HashError -> Str
format_hash_error = |err| match err {
	Run(problem) => could_not_run(problem)
	NoDigest => "certutil printed no SHA-256 digest."
	CertutilExited({ exit_code, stdout }) => "certutil exited with code ${exit_code.to_str()}. ${stdout}"
}

## What the page says about a task that ended without an answer.
task_problem : Worker.Error(err), (err -> Str) -> Str
task_problem = |problem, format_err| match problem {
	Failed(err) => format_err(err)
	other => "The task stopped: ${Str.inspect(other)}"
}

stream_problem : Worker.StreamError(FollowError) -> Str
stream_problem = |problem| match problem {
	NotStarted(err) => format_follow_error(err)
	Failed(err) => format_follow_error(err)
	other => "The stream stopped: ${Str.inspect(other)}"
}

Run : { serial : U64, running : Bool }

CardBadge : [Idle, Running, Exited(I32), Stopped, Failed]

idle : Run
idle = { serial: 0, running: Bool.False }

start : Run -> Run
start = |run| { serial: run.serial + 1, running: Bool.True }

finish : Run -> Run
finish = |run| { ..run, running: Bool.False }

OutputLine : { key : Str, text : Str }

HashRequest : [NoFile, Chosen(U64, Engine.File)]

TimerPhase : [TimerIdle, TimerStarting(U64), TimerRunning(U64, System.Mark), TimerFinishing(U64, System.Mark)]

initial_timer : TimerPhase
initial_timer = TimerIdle

LaunchCommand : [NoCommand, LaunchTool, LaunchScript]

parse_launch_url : Str -> LaunchCommand
parse_launch_url = |raw| {
	trimmed = raw.trim()
	if trimmed.starts_with("roc-programs://run/tool") {
		LaunchTool
	} else if trimmed.starts_with("roc-programs://run/script") {
		LaunchScript
	} else {
		NoCommand
	}
}

store_with_boot = |boot| {
	boot_url = match Engine.boot_url(boot) {
		Ok(raw) => raw
		Err(NoUrl) => ""
	}
	cmd = parse_launch_url(boot_url)
	Engine.store(
		Console,
		{
			launch_url: Engine.cell(boot_url),
			tool: Engine.cell(if (cmd == LaunchTool) { serial: 1, running: Bool.True } else idle),
			tool_badge: Engine.cell(if (cmd == LaunchTool) Running else Idle),
			tool_lines: Engine.cell([]),
			tool_status: Engine.cell(if (cmd == LaunchTool) "Running…" else "Not run yet."),
			report: Engine.cell(if (cmd == LaunchScript) { serial: 1, running: Bool.True } else idle),
			report_badge: Engine.cell(if (cmd == LaunchScript) Running else Idle),
			report_lines: Engine.cell([]),
			report_status: Engine.cell(if (cmd == LaunchScript) "Running…" else "Not run yet."),
			hash: Engine.cell(NoFile),
			hash_badge: Engine.cell(Idle),
			hash_status: Engine.cell("Choose a file to hash."),
			hash_digest: Engine.cell(""),
			hash_copy_status: Engine.cell(""),
			timer: Engine.cell(initial_timer),
			last_duration: Engine.cell(""),
		}.Engine.Cells,
	)
}

store = Engine.store(
	Console,
	{
		launch_url: Engine.cell(""),
		tool: Engine.cell(idle),
		tool_badge: Engine.cell(Idle),
		tool_lines: Engine.cell([]),
		tool_status: Engine.cell("Not run yet."),
		report: Engine.cell(idle),
		report_badge: Engine.cell(Idle),
		report_lines: Engine.cell([]),
		report_status: Engine.cell("Not run yet."),
		hash: Engine.cell(NoFile),
		hash_badge: Engine.cell(Idle),
		hash_status: Engine.cell("Choose a file to hash."),
		hash_digest: Engine.cell(""),
		hash_copy_status: Engine.cell(""),
		timer: Engine.cell(initial_timer),
		last_duration: Engine.cell(""),
	}.Engine.Cells,
)

cells = store.cells()

start_timer : Engine.Write(_)
start_timer = cells.timer.update(
	|phase| match phase {
		TimerIdle => TimerStarting(1)
		TimerStarting(seq) | TimerRunning(seq, _) | TimerFinishing(seq, _) => TimerStarting(seq + 1)
	},
)

stop_timer : Engine.Write(_)
stop_timer = cells.timer.update(
	|phase| match phase {
		TimerRunning(seq, started) => TimerFinishing(seq, started)
		_ => TimerIdle
	},
)

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	design = CmdStyle.{}
	badges = {
		tool: cells.tool_badge.signal(),
		report: cells.report_badge.signal(),
		hash: cells.hash_badge.signal(),
	}.Signal.map(|state| state)
	status_text = { badges, last_duration: cells.last_duration.signal() }.Signal.map(
		|{ badges: b, last_duration }| {
			base = window_status_summary(b)
			if (last_duration.is_empty()) base else "${base} · Last: ${last_duration}"
		},
	)
	status_trailing = badges.map(window_status_trailing)
	any_running = badges.map(|b| b.tool == Running or b.report == Running or b.hash == Running)
	status_dot = any_running.map(|running| if (running) Dot(Accent) else Dot(Positive))
	content = Ui.vstack(
		design.page,
		[
			Ui.vstack(
				design.header,
				[
					Ui.text_with("Run other programs", design.title),
					Ui.text_with("Three ways an app uses Cmd from a worker task. Each command runs as you, with no shell between the app and the program.", design.subtitle),
				],
			),
			Dashboard.command_bar({
				label: Engine.const("Program actions"),
				primary: [
					Command({
						key: "start-tool",
						label: Engine.const("Start bundled tool"),
						icon: IconGlyph(Codepoint(0xE768)),
						enabled: cells.tool.signal().map(|now| !now.running),
						on_press: Engine.handle(
							|_| [
								cells.tool.update(start),
								cells.tool_badge.set(Running),
								cells.tool_lines.set([]),
								cells.tool_status.set("Running…"),
								start_timer,
							],
						),
					}),
					Command({
						key: "start-script",
						label: Engine.const("Start PowerShell script"),
						icon: IconGlyph(Refresh),
						enabled: cells.report.signal().map(|now| !now.running),
						on_press: Engine.handle(
							|_| [
								cells.report.update(start),
								cells.report_badge.set(Running),
								cells.report_status.set("Running…"),
								start_timer,
							],
						),
					}),
					Separator,
					Command({
						key: "clear-outputs",
						label: Engine.const("Reset outputs"),
						icon: IconGlyph(Delete),
						enabled: any_running.map(|r| !r),
						on_press: Engine.handle(
							|_| [
								cells.tool_lines.set([]),
								cells.tool_badge.set(Idle),
								cells.tool_status.set("Not run yet."),
								cells.report_lines.set([]),
								cells.report_badge.set(Idle),
								cells.report_status.set("Not run yet."),
								cells.hash_digest.set(""),
								cells.hash_badge.set(Idle),
								cells.hash_status.set("Choose a file to hash."),
								cells.last_duration.set(""),
							],
						),
					}),
				],
			}),
			Engine.when(
				cells.launch_url.signal().map(|raw| !raw.is_empty()),
				|| Ui.info_bar({
					severity: Engine.const(Informational),
					title: Engine.const("Launch activation"),
					message: cells.launch_url.signal(),
					dismiss: Dismissible(Engine.handle(|_| [cells.launch_url.set("")])),
				}),
				|| Ui.empty(),
			),
			Ui.vstack(design.cards, [tool_card(design), report_card(design), hash_card(design)]),
			Engine.watch(
				Engine.const({}),
				|_| [SingleInstance.activations({})],
				Engine.react(
					|_, res| match res {
						Ok({ url: Url(raw), .. }) => {
							base = [cells.launch_url.set(raw)]
							match parse_launch_url(raw) {
								LaunchTool => base.concat([
									cells.tool.update(start),
									cells.tool_badge.set(Running),
									cells.tool_lines.set([]),
									cells.tool_status.set("Running…"),
									start_timer,
								])
								LaunchScript => base.concat([
									cells.report.update(start),
									cells.report_badge.set(Running),
									cells.report_status.set("Running…"),
									start_timer,
								])
								NoCommand => base
							}
						}
						_ => []
					},
				),
			),
			Engine.watch_latest(
				cells.timer.signal(),
				|phase| match phase {
					TimerStarting(_) | TimerFinishing(_, _) => [System.monotonic({})]
					TimerIdle | TimerRunning(_, _) => []
				},
				Engine.react(
					|phase, result| match (phase, result) {
						(TimerStarting(seq), Ok(started)) => [cells.timer.set(TimerRunning(seq, started))]
						(TimerFinishing(_, started), Ok(finished)) => match finished.elapsed_ms_since(started) {
							Ok(ms) => [
								cells.last_duration.set(Format.duration_ms(ms.to_i64_wrap(), {})),
								cells.timer.set(TimerIdle),
							]
							Err(_) => [cells.timer.set(TimerIdle)]
						}
						_ => [cells.timer.set(TimerIdle)]
					},
				),
			),
		],
	)
	Ui.window(
		{
			appearance: Engine.const(design.appearance),
			status_bar: StatusBar(
				Dashboard.status_bar({
					text: status_text,
					trailing: [{ text: status_trailing, dot: status_dot, width: 140 }],
				}),
			),
		},
		Ui.scroll_view({}, content),
	)
}

## A card: its title and badge, what it runs, an explanation, then its body.
card : CmdStyle, Str, Signal(ctx, CardBadge), Str, Str, List(Elem(ctx)) -> Elem(ctx)
card = |design, title, badge, command_line, explanation, body| Ui.panel(
	design.card,
	Ui.vstack(
		design.card_body,
		[
			Ui.hstack(
				design.card_header,
				[
					Ui.text_with(Engine.const(title), design.card_title),
					Ui.badge(badge.map(badge_label), { tone: badge.map(badge_tone) }),
				],
			),
			Ui.text_with(Engine.const(command_line), design.command_line),
			Ui.text_with(Engine.const(explanation), design.explanation),
		].concat(body),
	),
)

tool_card = |design| {
	run = cells.tool.signal()
	progress = run.map(|now| if (now.running) Ui.Progress.Indeterminate else Ui.Progress.Idle)
	card(
		design,
		"A bundled tool, as it runs",
		cells.tool_badge.signal(),
		"progress.exe 6 400",
		"The tool ships in the app's assets. A streaming task sends each line to the page as the tool prints it.",
		[
			Ui.hstack(
				design.actions,
				[
					Ui.button(
						"Run tool",
						{
							emphasis: Accent,
							icon: Engine.const(IconGlyph(Codepoint(0xE768))),
							tooltip: Engine.const("Start the bundled progress.exe tool and stream its output"),
							enabled: run.map(|now| !now.running),
							on_press: Engine.handle(
								|_| [
									cells.tool.update(start),
									cells.tool_badge.set(Running),
									cells.tool_lines.set([]),
									cells.tool_status.set("Running…"),
									start_timer,
								],
							),
						},
					),
					Ui.button(
						"Stop",
						{
							emphasis: Subtle,
							icon: Engine.const(IconGlyph(Close)),
							tooltip: Engine.const("Terminate the running tool by closing its job object"),
							enabled: run.map(|now| now.running),
							on_press: Engine.handle_by(
								cells.tool_lines.signal(),
								|lines, _| [
									cells.tool.update(finish),
									cells.tool_badge.set(Stopped),
									cells.tool_status.set("Stopped after ${count(lines.len(), "line")}. Ending the job ended the tool."),
								],
							),
						},
					),
					Ui.progress_ring(progress, { label: "Bundled tool activity", size: 20 }),
				],
			),
			Ui.status_text(cells.tool_status.signal(), { text: design.status }),
			Ui.panel(
				design.well,
				Ui.scroll_view(
					design.output,
					Ui.vstack(
						design.output_lines,
						[
							Engine.each(
								cells.tool_lines.signal().map(|items| Engine.Rows.distinct(items, |line| line.key)),
								|row| Ui.text_with(row.item().map(|line| line.text), design.output_line),
							),
						],
					),
				),
			),
			Engine.watch_latest(
				run,
				|now| if (now.running) [follow_tool.ask({})] else [],
				Engine.react(
					|_, frame| match frame {
						Ok(Update(Line(text))) => [cells.tool_lines.update(|lines| lines.append({ key: lines.len().to_str(), text }))]
						Ok(Update(Exited(code))) => [
							cells.tool_badge.set(Exited(code)),
							cells.tool_status.set("Finished with exit code ${code.to_str()}."),
						]
						Ok(Ended) => [cells.tool.update(finish), stop_timer]
						Err(problem) => [
							cells.tool.update(finish),
							cells.tool_badge.set(Failed),
							cells.tool_status.set(stream_problem(problem)),
							stop_timer,
						]
					},
				),
			),
		],
	)
}

report_card = |design| {
	run = cells.report.signal()
	progress = run.map(|now| if (now.running) Ui.Progress.Indeterminate else Ui.Progress.Idle)
	card(
		design,
		"A bundled PowerShell script",
		cells.report_badge.signal(),
		"powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File system-report.ps1",
		"The script ships in the app's assets. -File passes its path, not code, and Bypass applies to this one run only.",
		[
			Ui.hstack(
				design.actions,
				[
					Ui.button(
						"Run script",
						{
							emphasis: Accent,
							icon: Engine.const(IconGlyph(Refresh)),
							tooltip: Engine.const("Run the bundled PowerShell system report script"),
							enabled: run.map(|now| !now.running),
							on_press: Engine.handle(
								|_| [
									cells.report.update(start),
									cells.report_badge.set(Running),
									cells.report_status.set("Running…"),
									start_timer,
								],
							),
						},
					),
					Ui.progress_ring(progress, { label: "PowerShell script activity", size: 20 }),
				],
			),
			Ui.status_text(cells.report_status.signal(), { text: design.status }),
			Ui.panel(
				design.well,
				Ui.vstack(
					design.facts,
					[
						Engine.each(
							cells.report_lines.signal().map(|items| Engine.Rows.distinct(items, |line| line.key)),
							|row| Ui.text_with(row.item().map(|line| line.text), design.fact),
						),
					],
				),
			),
			Engine.watch_latest(
				run,
				|now| if (now.running) [report.ask({})] else [],
				Engine.react(
					|_, result| match result {
						Ok(lines) => [
							cells.report.update(finish),
							cells.report_badge.set(Exited(0)),
							cells.report_lines.set(keyed(lines)),
							cells.report_status.set("The script printed ${count(lines.len(), "line")}."),
							stop_timer,
						]
						Err(problem) => [
							cells.report.update(finish),
							cells.report_badge.set(Failed),
							cells.report_status.set(task_problem(problem, format_report_error)),
							stop_timer,
						]
					},
				),
			),
		],
	)
}

hash_card = |design| {
	hash_progress = cells.hash_badge.signal().map(|state| if (state == Running) Ui.Progress.Indeterminate else Ui.Progress.Idle)
	card(
		design,
		"An installed program, on a file you pick",
		cells.hash_badge.signal(),
		"certutil.exe -hashfile <file> SHA256",
		"certutil comes with Windows. The picked file reaches it by path, as one argument.",
		[
			Ui.hstack(
				design.actions,
				[
					Ui.file_button(
						"Choose a file…",
						{
							emphasis: Accent,
							icon: Engine.const(IconGlyph(File)),
							tooltip: Engine.const("Pick a file to compute its SHA-256 digest with certutil.exe"),
							on_files: Engine.handle_by(
								cells.hash.signal(),
								|before, { files, refused: _ }| match files.first() {
									Ok(file) => [
										cells.hash.set(Chosen(serial_of(before) + 1, file)),
										cells.hash_badge.set(Running),
										cells.hash_status.set("Hashing ${file.name()}…"),
										cells.hash_digest.set(""),
										cells.hash_copy_status.set(""),
										start_timer,
									]
									Err(_) => []
								},
							),
						},
					),
					Ui.copy_button(
						"Copy SHA-256",
						{
							icon: Engine.const(IconGlyph(Copy)),
							tooltip: Engine.const("Copy the SHA-256 hex digest to the clipboard"),
							enabled: cells.hash_digest.signal().map(|digest| !digest.is_empty()),
							text: cells.hash_digest.signal(),
							on_result: Engine.handle(|result| [cells.hash_copy_status.set(copy_result_message(result))]),
						},
					),
					Ui.progress_ring(hash_progress, { label: "File hashing activity", size: 20 }),
				],
			),
			Ui.status_text(cells.hash_status.signal(), { text: design.status }),
			Ui.panel(design.well, Ui.text_with(cells.hash_digest.signal(), design.digest)),
			Ui.status_text(cells.hash_copy_status.signal(), { text: design.copy_feedback }),
			Engine.watch_latest(
				cells.hash.signal(),
				|request| match request {
					Chosen(_, file) => [hash_file.ask(file)]
					NoFile => []
				},
				Engine.react(
					|request, result| {
						name = match request {
							Chosen(_, file) => file.name()
							NoFile => ""
						}
						match result {
							Ok(digest) => [
								cells.hash_badge.set(Exited(0)),
								cells.hash_status.set("SHA-256 of ${name}"),
								cells.hash_digest.set(digest),
								stop_timer,
							]
							Err(problem) => [
								cells.hash_badge.set(Failed),
								cells.hash_status.set(task_problem(problem, format_hash_error)),
								stop_timer,
							]
						}
					},
				),
			),
		],
	)
}

badge_label : CardBadge -> Str
badge_label = |state| match state {
	Idle => "Idle"
	Running => "Running"
	Exited(code) => "Exit ${code.to_str()}"
	Stopped => "Stopped"
	Failed => "Failed"
}

badge_tone : CardBadge -> Ui.SemanticTone
badge_tone = |state| match state {
	Idle => Secondary
	Running => Accent
	Exited(0) => Positive
	Exited(_) => Critical
	Stopped => Warning
	Failed => Critical
}

copy_result_message : Ui.CopyResult -> Str
copy_result_message = |result| match result {
	Copied => "SHA-256 copied to clipboard."
	NotGranted => "Clipboard copy requires Grants.clipboard."
	NotAllowed => "Clipboard copy requires a user action."
	TooLarge => "Digest is too large to copy."
	InvalidText => "Digest could not be copied."
	Unavailable => "Clipboard is busy; try again."
}

window_status_summary : { tool : CardBadge, report : CardBadge, hash : CardBadge } -> Str
window_status_summary = |{ tool, report: report_state, hash }| {
	active = [
		if (tool == Running) ["bundled tool"] else [],
		if (report_state == Running) ["PowerShell script"] else [],
		if (hash == Running) ["certutil hash"] else [],
	].join_map(|items| items)
	if !active.is_empty() {
		"Running ${Str.join_with(active, ", ")}…"
	} else {
		done = [tool, report_state, hash].count_if(|state| state == Exited(0))
		if (done == 0) "Ready · 3 Cmd tasks" else "${done.to_str()} of 3 tasks exited 0"
	}
}

window_status_trailing : { tool : CardBadge, report : CardBadge, hash : CardBadge } -> Str
window_status_trailing = |{ tool, report: report_state, hash }| {
	running = [tool, report_state, hash].count_if(|state| state == Running)
	if (running > 0) "${count(running, "task")} running" else "All idle"
}

serial_of : HashRequest -> U64
serial_of = |request| match request {
	Chosen(serial, _) => serial
	NoFile => 0
}

keyed : List(Str) -> List(OutputLine)
keyed = |lines| lines.fold([], |out, text| out.append({ key: out.len().to_str(), text }))

## `n` of a thing, as a person would write it.
count : U64, Str -> Str
count = |n, thing| if (n == 1) "1 ${thing}" else "${n.to_str()} ${thing}s"

expect count(1, "line") == "1 line"
expect count(2, "line") == "2 lines"
expect badge_label(Exited(0)) == "Exit 0"
expect badge_tone(Exited(0)) == Positive
expect badge_tone(Failed) == Critical
expect copy_result_message(Copied) == "SHA-256 copied to clipboard."
expect sha256_digest("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855") == Ok("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
expect sha256_digest("E3 B0 C4 42 98 FC 1C 14 9A FB F4 C8 99 6F B9 24 27 AE 41 E4 64 9B 93 4C A4 95 99 1B 78 52 B8 55") == Ok("e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
expect sha256_digest("SHA256 hash of notes.txt:") == Err(NotDigest)
expect text_lines("one\r\n\r\ntwo".to_utf8()) == ["one", "two"]
expect parse_launch_url("roc-programs://run/tool") == LaunchTool
expect parse_launch_url("roc-programs://run/script") == LaunchScript
expect parse_launch_url("roc-programs://home") == NoCommand
expect Format.duration_ms(1450, {}) == "1s 450ms"
expect Engine.mounts(main) > 0
