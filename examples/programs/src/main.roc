app [main, native] { pf: platform "../../../platform/main.roc" }

import CmdStyle
import pf.Engine exposing [Elem, Signal]
import pf.Win
import pf.Worker

main : Engine.Program(_)
main = Engine.program_store({}, |_| store, |_| view()).with_workers([follow_tool.registration(), report.registration(), hash_file.registration()])

## `cmd` lets the app run programs; `files` gives it the file picker; `clipboard` copies digests.
native = Win.Features.use([Win.Features.workers, Win.Features.cmd, Win.Features.files, Win.Features.clipboard])

# ── 1. A bundled tool, followed as it runs ─────────────────────────────

## One update from the bundled tool: a line of its output, then its exit
## code.
Progress : [Line(Str), Exited(I32)]

FollowError : [Run(Win.Cmd.RunError), Read(Win.Cmd.LineError), Wait(Win.Cmd.IoError)]

ReportError : [Run(Win.Cmd.RunError), ScriptExited({ exit_code : I32, stderr : Str })]

HashError : [Run(Win.Cmd.RunError), NoDigest, CertutilExited({ exit_code : I32, stdout : Str })]

## Runs `assets/progress.exe` (declared as `progress` in assets.json) and
## sends each line it prints as it arrives, then its exit code. Stopping
## the job, which the page does for Stop, ends the tool.
follow_tool : Worker.StreamTask({}, Progress, FollowError)
follow_tool = Worker.stream({
	name: "roc-native-windows.example/cmd/progress",
	run!: |{}| match Win.Cmd.asset("progress").args(["6", "400"]).stderr(MergeStdout).spawn!() {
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
		command = Win.Cmd.new("powershell.exe")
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
	run!: |file| match Win.Cmd.new("certutil.exe").args(["-hashfile"]).arg_file(file).args(["SHA256"]).output!() {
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
could_not_run : Win.Cmd.RunError -> Str
could_not_run = |problem| match problem {
	NotPermitted => "The app does not register Win.Features.cmd."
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

store = Engine.store(
	Console,
	{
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
	}.Engine.Cells,
)

cells = store.cells()

view : () -> Elem(Engine.StoreRoot(_))
view = || {
	design = CmdStyle.{}
	badges = {
		tool: cells.tool_badge.signal(),
		report: cells.report_badge.signal(),
		hash: cells.hash_badge.signal(),
	}.Signal.map(|state| state)
	status_text = badges.map(window_status_summary)
	status_trailing = badges.map(window_status_trailing)
	content = Win.Ui.vstack(
		design.page,
		[
			Win.Ui.vstack(
				design.header,
				[
					Win.Ui.text_with("Run other programs", design.title),
					Win.Ui.text_with("Three ways an app uses Win.Cmd from a worker task. Each command runs as you, with no shell between the app and the program.", design.subtitle),
				],
			),
			Win.Ui.vstack(design.cards, [tool_card(design), report_card(design), hash_card(design)]),
		],
	)
	Win.Ui.window(
		{
			appearance: Engine.const(design.appearance),
			status_bar: StatusBar({ text: status_text, trailing: [{ text: status_trailing, width: 132 }] }),
		},
		Win.Ui.scroll_view({}, content),
	)
}

## A card: its title and badge, what it runs, an explanation, then its body.
card : CmdStyle, Str, Signal(ctx, CardBadge), Str, Str, List(Elem(ctx)) -> Elem(ctx)
card = |design, title, badge, command_line, explanation, body| Win.Ui.panel(
	design.card,
	Win.Ui.vstack(
		design.card_body,
		[
			Win.Ui.hstack(
				design.card_header,
				[
					Win.Ui.text_with(Engine.const(title), design.card_title),
					Win.Ui.badge(badge.map(badge_label), { tone: badge.map(badge_tone) }),
				],
			),
			Win.Ui.text_with(Engine.const(command_line), design.command_line),
			Win.Ui.text_with(Engine.const(explanation), design.explanation),
		].concat(body),
	),
)

tool_card = |design| {
	run = cells.tool.signal()
	progress = run.map(|now| if (now.running) Win.Ui.Progress.Indeterminate else Win.Ui.Progress.Idle)
	card(
		design,
		"A bundled tool, as it runs",
		cells.tool_badge.signal(),
		"progress.exe 6 400",
		"The tool ships in the app's assets. A streaming task sends each line to the page as the tool prints it.",
		[
			Win.Ui.hstack(
				design.actions,
				[
					Win.Ui.button(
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
								],
							),
						},
					),
					Win.Ui.button(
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
					Win.Ui.progress_ring(progress, { label: "Bundled tool activity", size: 20 }),
				],
			),
			Win.Ui.status_text(cells.tool_status.signal(), { text: design.status }),
			Win.Ui.panel(
				design.well,
				Win.Ui.scroll_view(
					design.output,
					Win.Ui.vstack(
						design.output_lines,
						[
							Engine.each(
								cells.tool_lines.signal(),
								|line| line.key,
								|row| Win.Ui.text_with(row.item().map(|line| line.text), design.output_line),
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
						Ok(Ended) => [cells.tool.update(finish)]
						Err(problem) => [
							cells.tool.update(finish),
							cells.tool_badge.set(Failed),
							cells.tool_status.set(stream_problem(problem)),
						]
					},
				),
			),
		],
	)
}

report_card = |design| {
	run = cells.report.signal()
	progress = run.map(|now| if (now.running) Win.Ui.Progress.Indeterminate else Win.Ui.Progress.Idle)
	card(
		design,
		"A bundled PowerShell script",
		cells.report_badge.signal(),
		"powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File system-report.ps1",
		"The script ships in the app's assets. -File passes its path, not code, and Bypass applies to this one run only.",
		[
			Win.Ui.hstack(
				design.actions,
				[
					Win.Ui.button(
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
								],
							),
						},
					),
					Win.Ui.progress_ring(progress, { label: "PowerShell script activity", size: 20 }),
				],
			),
			Win.Ui.status_text(cells.report_status.signal(), { text: design.status }),
			Win.Ui.panel(
				design.well,
				Win.Ui.vstack(
					design.facts,
					[
						Engine.each(
							cells.report_lines.signal(),
							|line| line.key,
							|row| Win.Ui.text_with(row.item().map(|line| line.text), design.fact),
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
						]
						Err(problem) => [
							cells.report.update(finish),
							cells.report_badge.set(Failed),
							cells.report_status.set(task_problem(problem, format_report_error)),
						]
					},
				),
			),
		],
	)
}

hash_card = |design| {
	hash_progress = cells.hash_badge.signal().map(|state| if (state == Running) Win.Ui.Progress.Indeterminate else Win.Ui.Progress.Idle)
	card(
		design,
		"An installed program, on a file you pick",
		cells.hash_badge.signal(),
		"certutil.exe -hashfile <file> SHA256",
		"certutil comes with Windows. The picked file reaches it by path, as one argument.",
		[
			Win.Ui.hstack(
				design.actions,
				[
					Win.Ui.file_button(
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
									]
									Err(_) => []
								},
							),
						},
					),
					Win.Ui.copy_button(
						"Copy SHA-256",
						{
							icon: Engine.const(IconGlyph(Copy)),
							tooltip: Engine.const("Copy the SHA-256 hex digest to the clipboard"),
							enabled: cells.hash_digest.signal().map(|digest| !digest.is_empty()),
							text: cells.hash_digest.signal(),
							on_result: Engine.handle(|result| [cells.hash_copy_status.set(copy_result_message(result))]),
						},
					),
					Win.Ui.progress_ring(hash_progress, { label: "File hashing activity", size: 20 }),
				],
			),
			Win.Ui.status_text(cells.hash_status.signal(), { text: design.status }),
			Win.Ui.panel(design.well, Win.Ui.text_with(cells.hash_digest.signal(), design.digest)),
			Win.Ui.status_text(cells.hash_copy_status.signal(), { text: design.copy_feedback }),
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
							]
							Err(problem) => [
								cells.hash_badge.set(Failed),
								cells.hash_status.set(task_problem(problem, format_hash_error)),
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

badge_tone : CardBadge -> Win.Ui.SemanticTone
badge_tone = |state| match state {
	Idle => Secondary
	Running => Accent
	Exited(0) => Positive
	Exited(_) => Critical
	Stopped => Warning
	Failed => Critical
}

copy_result_message : Win.Ui.CopyResult -> Str
copy_result_message = |result| match result {
	Copied => "SHA-256 copied to clipboard."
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
		if (done == 0) "Ready · 3 Win.Cmd tasks" else "${done.to_str()} of 3 tasks exited 0"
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
expect Engine.mounts(main) > 0
