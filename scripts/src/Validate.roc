import cli.Cmd
import cli.Duration
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stdout
import cli.System
import CaptureModels
import Evaluator
import Trace

## Read the SQLite contract and replay the recorded transitions through the
## models' capture drivers, `models/captures/`.
Validate := [].{
	Options : { evaluator : [Pinned, At(Str)], paths : List(Str), truncated : Bool, from_seq : U64, windows : [All, Take(U64)] }

	defaults : Options
	defaults = { evaluator: Pinned, paths: [], truncated: Bool.False, from_seq: 0, windows: All }

	output_dir : Str
	output_dir = "build/model-validation"

	parse : List(Str), Options -> Try(Options, Str)
	parse = |args, options| match args {
		[] if options.paths.is_empty() => Err("Give validate at least one capture path.")
		[] => Ok(options)
		["--truncated", .. as rest] => Validate.parse(rest, { ..options, truncated: Bool.True })
		["--evaluator", path, .. as rest] if !path.is_empty() and !path.starts_with("-") => Validate.parse(rest, { ..options, evaluator: At(path) })
		["--evaluator", ..] => Err("Give --evaluator the path to a Quint evaluator.")
		[flag, text, .. as rest] if flag == "--from-seq" or flag == "--windows" => {
			n = U64.from_str(text) ? |_| "Give ${flag} an unsigned integer."
			if flag == "--from-seq" {
				Validate.parse(rest, { ..options, from_seq: n })
			} else if n == 0 {
				Err("Give --windows a positive integer.")
			} else {
				Validate.parse(rest, { ..options, windows: Take(n) })
			}
		}
		[flag, ..] if flag.starts_with("-") => Err("Unknown or incomplete validation option ${Str.inspect(flag)}.")
		[path, .. as rest] => Validate.parse(rest, { ..options, paths: options.paths.append(path) })
	}

	run! : Options, [Uncapped, Capped(U64)] => Try({}, Str)
	run! = |options, cap| {
		var $totals = []
		var $captures = []
		var $problems = []
		for path in options.paths {
			match Validate.read_windows!(path, options.truncated) {
				Err(message) => {
					$problems = $problems.append("${path}: ${message}")
				}
				Ok(windows) => {
					requested = Validate.slice(windows, options.from_seq, options.windows)
					if requested.is_empty() {
						$problems = $problems.append("${path}: No windows include or follow seq ${options.from_seq.to_str()}.")
					} else {
						selection = Validate.limit(requested, cap, $totals)
						$totals = selection.totals
						$captures = $captures.append({ path, windows, selection })
					}
				}
			}
		}
		dir = Validate.invocation_dir!()?
		selected = $captures.map(|{ path, selection, .. }| selection.windows.map(|window| { path, window })).join()
		evaluator = match options.evaluator {
			Pinned => Evaluator.install!()?
			At(path) => path
		}
		match Validate.test_windows!(evaluator, Validate.batches(selected, 2000), dir) {
			Ok({}) => {}
			Err(message) => {
				$problems = $problems.append(message)
			}
		}
		if !$problems.is_empty() {
			return Err(Str.join_with($problems, "\n\n"))
		}
		for { path, windows, selection } in $captures {
			steps = selection.windows.map(|window| window.steps).join()
			actions = steps.map(|row| row.action).sort_with(Trace.compare)
			var $counts = []
			var $name = ""
			var $count = 0.U64
			for action in actions {
				if action == $name {
					$count = $count + 1
				} else {
					if $count > 0 {
						$counts = $counts.append("${$name}=${$count.to_str()}")
					}
					$name = action
					$count = 1
				}
			}
			if $count > 0 {
				$counts = $counts.append("${$name}=${$count.to_str()}")
			}
			skipped = windows.fold(0, |n, window| n + window.steps.len()) - steps.len()
			Validate.note!("${path}: ${steps.len().to_str()} transitions validated in ${selection.windows.len().to_str()} windows, ${skipped.to_str()} skipped; ${Str.join_with($counts, ", ")}")?
		}
		Path.delete_all!(Path.utf8(dir)).map_err(|_| "Could not remove the completed validation from ${dir}.")
	}

	invocation_dir! : () => Try(Str, Str)
	invocation_dir! = || {
		Validate.create_dir!(Validate.output_dir)?
		created = Env.create_temp_dir_in!(Path.utf8(Validate.output_dir), "validate.")
			.map_err(|_| "Could not create a directory for this validation.")?
		Ok(Path.display(created))
	}

	slice : List(Trace.Window), U64, [All, Take(U64)] -> List(Trace.Window)
	slice = |windows, from_seq, count| {
		if from_seq == 0 and count == All {
			return windows
		}
		ordered = windows.keep_if(|window| (window.steps.last() ?? window.start).seq >= from_seq)
			.sort_with(|a, b| if (a.start.seq < b.start.seq) Before else if (a.start.seq > b.start.seq) After else Same)
		match count {
			All => ordered
			Take(n) => ordered.take_first(n)
		}
	}

	Totals : List({ model : Str, steps : U64 })

	limit : List(Trace.Window), [Uncapped, Capped(U64)], Validate.Totals -> { windows : List(Trace.Window), totals : Validate.Totals }
	limit = |windows, cap, totals| match cap {
		Uncapped => { windows, totals }
		Capped(n) => {
			var $totals = totals
			var $kept = []
			var $skipped_instance = []
			for window in windows {
				start = window.start
				identity = (start.model, start.instance)
				used = ($totals.find_first(|entry| entry.model == start.model) ?? { model: start.model, steps: 0 }).steps
				if $skipped_instance != [identity] and used + window.steps.len() <= n {
					$kept = $kept.append(window)
					$totals = $totals.drop_if(|entry| entry.model == start.model).append({ model: start.model, steps: used + window.steps.len() })
				} else {
					$skipped_instance = [identity]
				}
			}
			{ windows: $kept, totals: $totals }
		}
	}

	read_windows! : Str, Bool => Try(List(Trace.Window), Str)
	read_windows! = |path, truncated| {
		health = Validate.read_health!(path, truncated)?
		Trace.check_status(health.status).map_err(Trace.explain)?
		stop = health.stop.to_str()
		(boundaries, source) = if health.mode == AllowTruncated {
			(
				"WITH closed AS (SELECT model, instance, max(seq) AS last_seq FROM transitions WHERE kind='snapshot' AND seq <= ${stop} GROUP BY model COLLATE BINARY, instance COLLATE BINARY HAVING count(*) >= 2)",
				"FROM transitions t JOIN closed c ON t.model = c.model COLLATE BINARY AND t.instance = c.instance COLLATE BINARY WHERE t.seq <= c.last_seq",
			)
		} else {
			("", "FROM transitions t WHERE seq <= ${stop}")
		}
		# Reject embedded line and field separators in SQL so a malformed
		# text column cannot be read as a different transition.
		row_sql = Str.join_with(
			[
				boundaries,
				"SELECT seq, thread_id, turn_id, kind,",
				"CASE WHEN t.model GLOB '*[^a-zA-Z0-9_-]*' OR instr(t.model, char(0)) > 0 THEN '' ELSE t.model END,",
				"CASE WHEN t.instance GLOB '*[^a-zA-Z0-9_-]*' OR instr(t.instance, char(0)) > 0 THEN '' ELSE t.instance END,",
				"CASE WHEN action GLOB '*[^a-zA-Z0-9_]*' OR instr(action, char(0)) > 0 THEN '?' ELSE action END,",
				"CASE WHEN args GLOB '*[^0-9 -]*' OR instr(args, char(0)) > 0 THEN '?' ELSE args END",
				source,
				"ORDER BY t.model COLLATE BINARY, t.instance COLLATE BINARY, seq",
			],
			"\n",
		)
		output = Validate.sqlite!(path, row_sql)?
		if output.is_empty() and health.mode == AllowTruncated {
			return Err(Trace.explain(UnclosedCapture))
		}
		var $rows = []
		for line in output.split_on("\n").drop_last(1) {
			row = Trace.parse_row(line).map_err(Trace.explain)?
			$rows = $rows.append(row)
		}
		Trace.convert(CaptureModels.schemas, { rows: $rows, status: Complete, stopped_seq: At(health.stop), crash_mode: health.mode, window_size: 2000 }).map_err(Trace.explain)
	}

	Health : { status : Trace.Status, stop : U64, mode : [Strict, AllowTruncated] }

	read_health! : Str, Bool => Try(Validate.Health, Str)
	read_health! = |path, truncated| {
		text = Validate.sqlite!(
			path,
			Str.join_with(
				[
					"WITH shutdown AS (SELECT value AS stop FROM metadata WHERE key = 'stopped_seq'),",
					"transition_gaps AS (SELECT seq_start, seq_end, dropped, lost FROM gaps WHERE family = 'transitions')",
					"SELECT coalesce((SELECT status FROM measurement_status WHERE family = 'transitions'), 'missing'),",
					"coalesce((SELECT dropped FROM measurement_status WHERE family = 'transitions'), 0),",
					"coalesce((SELECT stop FROM shutdown), '?'),",
					"coalesce((SELECT value FROM metadata WHERE key = 'final_state'), '?'),",
					"coalesce((SELECT sum(dropped) FROM transition_gaps), 0),",
					"coalesce((SELECT sum(dropped) FROM transition_gaps WHERE seq_start > CAST((SELECT stop FROM shutdown) AS INTEGER)), 0),",
					"(SELECT count(*) FROM transition_gaps WHERE seq_start <= 0 OR typeof(seq_end) <> 'integer' OR seq_end < seq_start",
					" OR typeof(dropped) <> 'integer' OR dropped <= 0 OR dropped > seq_end - seq_start + 1",
					" OR typeof(lost) <> 'integer' OR lost <> dropped)",
				],
				"\n",
			),
		)?
		Validate.parse_health(text, truncated)
	}

	parse_health : Str, Bool -> Try(Validate.Health, Str)
	parse_health = |text, truncated| match text.drop_suffix("\n").split_on("\t") {
		[raw, lost_text, stop_text, state, total_text, late_text, bad_gaps_text] => {
			bad = "The capture returned malformed transitions status or shutdown metadata."
			lost = U64.from_str(lost_text) ? |_| bad
			stop = U64.from_str(stop_text) ? |_| bad
			total = U64.from_str(total_text) ? |_| bad
			late = U64.from_str(late_text) ? |_| bad
			if bad_gaps_text != "0" or late > total {
				return Err("The transitions family has a malformed gap.")
			}
			if total != lost {
				return Err("Transition gaps give a loss count of ${total.to_str()} but measurement_status reports ${lost.to_str()}.")
			}
			if raw == "complete" and lost != 0 {
				return Err("The transitions family reports complete with ${lost.to_str()} lost records.")
			}
			if raw == "not_recorded" or raw == "missing" or raw == "unavailable" {
				if lost != 0 {
					return Err("The ${raw} transitions family reports ${lost.to_str()} lost records.")
				}
				status = if (raw == "not_recorded") SummaryOnly else Missing
				return Ok({ status, stop, mode: Strict })
			}
			if state == "app_crashed" and !truncated {
				return Err("The app crashed. Use --truncated to check complete snapshot-bounded windows.")
			}
			mode = if (state == "app_crashed") AllowTruncated else Strict
			status = match raw {
				"partial" if (state == "complete" and lost > 0 and late == lost) or (state == "app_crashed" and late == lost) => Complete
				"complete" if state == "complete" or state == "app_crashed" => Complete
				"partial" | "complete" => Partial(lost)
				_ => return Err(bad)
			}
			Ok({ status, stop, mode })
		}
		_ => Err("The capture returned malformed transitions status or shutdown metadata.")
	}

	## A window and the capture it came from. One process checks the windows of
	## many captures that share a model and its constants.
	Source : { path : Str, window : Trace.Window }

	## Fill each batch with whole windows up to a number of steps. A longer
	## window has its own batch. Windows with different constants never share
	## one, because Quint gives two instances of a nested module the same state
	## when only a constant tells them apart, and a wrong recording could pass.
	batches : List(Validate.Source), U64 -> List(List(Validate.Source))
	batches = |sources, size| {
		var $full = []
		var $open = []
		for source in sources {
			key = (source.window.start.model, source.window.bindings)
			steps = source.window.steps.len()
			batch = $open.find_first(|entry| entry.key == key) ?? { key, count: 0, sources: [] }
			$open = $open.drop_if(|entry| entry.key == key)
			if !batch.sources.is_empty() and batch.count + steps > size {
				$full = $full.append(batch.sources)
				$open = $open.append({ key, count: steps, sources: [source] })
			} else {
				$open = $open.append({ key, count: batch.count + steps, sources: batch.sources.append(source) })
			}
		}
		$full.concat($open.map(|entry| entry.sources))
	}

	## A hung evaluator must not hang the gate.
	time_limit : Duration.Duration
	time_limit = Duration.seconds(120)

	## The most refusals that a batch reports. Each needs a run of what is left.
	max_refusals : U64
	max_refusals = 10

	## Judge the windows, and report each that the model refuses. The evaluator
	## stops a batch at its first refusal, so the windows after it go again.
	test_windows! : Str, List(List(Validate.Source)), Str => Try({}, Str)
	test_windows! = |evaluator, work, dir| {
		models = Set.from_list(work.map(|batch| batch.map(|{ window, .. }| window.start.model)).join()).to_list()
		drivers = Evaluator.load!(models.map(|model| "captures/${model}"))?
		var $left = work
		var $round = 0.U64
		var $problems = []
		while !$left.is_empty() and $round < Validate.max_refusals {
			var $checks = []
			for batch in $left {
				file = "${dir}/windows-${$round.to_str()}-${$checks.len().to_str()}"
				$checks = $checks.append(Validate.run_batch!(evaluator, drivers, batch, file)?)
			}
			$left = []
			for check in $checks {
				result = match check.run_err {
					Ok({}) => Validate.refusal!(check)
					Err(message) => Err(message)
				}
				match result {
					Ok(Passed) => {}
					Ok(Refused({ report, after })) => {
						$problems = $problems.append(report)
						if !after.is_empty() {
							$left = $left.append(after)
						}
					}
					Err(message) => {
						$problems = $problems.append(message)
					}
				}
			}
			$round = $round + 1
		}
		if !$left.is_empty() {
			windows = $left.map(|batch| batch.len()).sum()
			$problems = $problems.append("${windows.to_str()} more windows were not judged, because their batches have ${Validate.max_refusals.to_str()} refusals.")
		}
		if ($problems.is_empty()) Ok({}) else Err(Str.join_with($problems, "\n\n"))
	}

	run_batch! = |evaluator, drivers, batch, file| {
		first = batch.first() ? |_| "A validation batch is empty."
		driver = drivers.find_first(|{ name, .. }| name == "captures/${first.window.start.model}") ? |_| "There is no capture driver for ${first.window.start.model}."
		witness = driver.witnesses.first() ? |_| "${driver.name} has no test."
		checks = Trace.checks(batch.map(|{ window, .. }| window))
		constants = first.window.bindings.map(|(name, value)| (name, value.to_str()))
		table = Evaluator.fill(driver.table, constants.append(("rows", Evaluator.rows(checks.map(|{ name, args, .. }| { name, args })))))?
		{ head, tail } = Evaluator.witness_input(witness)
		payload = Str.join_with([head, table, tail], "")
		Path.write_utf8!(Path.utf8("${file}.json"), payload) ? |_| "Could not write ${file}.json."
		run_err = match Cmd.new(OsStr.from_str(evaluator))
			.args([OsStr.from_str("test-from-stdin")])
			.stdin(Bytes(payload.to_utf8()))
			.stdout(Capture)
			.stderr(Capture)
			.timeout(Validate.time_limit)
			.run!() {
			Ok(output) => {
				if output.status != Exited(0) {
					err = Str.from_utf8_lossy(output.stderr_bytes).trim()
					Err("${evaluator} test-from-stdin < ${file}.json failed (${Str.inspect(output.status)})${if (err.is_empty()) "" else ": ${err}"}")
				} else {
					out_text = Str.from_utf8(output.stdout_bytes) ? |_| "Evaluator output for ${file}.json is not valid UTF-8."
					Path.write_utf8!(Path.utf8("${file}.out"), out_text) ? |_| "Could not write ${file}.out."
					Ok({})
				}
			}
			Err(error) => Err("Could not run ${evaluator} for ${file}.json: ${Str.inspect(error)}")
		}
		Ok({ file, driver, batch, checks, run_err })
	}

	## The first window that the model refuses, and those after it.
	refusal! = |{ file, driver, batch, checks, .. }| {
		output = Path.read_utf8!(Path.utf8("${file}.out")) ? |_| "Could not read ${file}.out."
		match Evaluator.verdict(output) {
			Passed => Ok(Passed)
			Failed({ code, message, step, .. }) => {
				check = checks.get(Validate.failed_check(message, step)) ? |_| "${file}.json: The evaluator failed outside the recorded rows. ${code}: ${message}"
				source = batch.get(check.window) ? |_| "${file}.json: The evaluator failed on an unknown window."
				report = match check.name {
					"matches" => "${Evaluator.place(driver, "matches")}: the recorded snapshot differs from the model"
					"checkpoint" => "${Evaluator.place(driver, "checkpoint")}: the model's invariants do not hold after this row"
					"restore" => "${Evaluator.place(driver, "restore")}: the model cannot start from this snapshot. ${code}: ${message}"
					name => "${Evaluator.place(driver, "capture_${name}")}: the model does not allow this action here. ${code}: ${message}"
				}
				Ok(
					Refused({
						report: Validate.row_report!(source.path, check.row, "${report}\nThe evaluator's input is ${file}.json."),
						after: batch.drop_first(check.window + 1),
					}),
				)
			}
			_ => Err("${file}.json: The evaluator gave no verdict.")
		}
	}

	## Self-test: replay valid Windows M1 transitions across all emitted models
	## (`service_requests`, `handle_table`, `effect_records`, `stream_delivery`,
	## `tcp_connection`, `worker_scheduler`) and confirm wrong steps, wrong
	## closing snapshots, and wrong arities are refused at the expected seq.
	check! : () => Try({}, Str)
	check! = || {
		base = { seq: 1, turn_id: 0, thread_id: 0, kind: Snapshot, model: "service_requests", instance: "7", action: "", args: [1, 1, 7, 8, 0, 0, 0, 0] }
		step = |seq, action, args| { ..base, seq, kind: Step, action, args }
		req_window = |delivered_id, closing| {
			path: "synthetic",
			window: {
				start: base,
				steps: [step(2, "effect", [7]), step(3, "answer", [7, 10, 1, 2, delivered_id])],
				end: At({ ..base, seq: 4, args: [1, 1, 7, 8, 0, closing, 0, 0] }),
				bindings: [("SITES", 1), ("POSTED_BOUND", 1)],
			},
		}
		good_req = req_window(7, 2)

		ht_start = |seq, cap| { ..base, seq, model: "handle_table", instance: "kind-1", args: [cap, 0, 0, 0] }
		ht_step = |seq, action, args| { ..ht_start(seq, 4), kind: Step, action, args }
		good_ht_small = {
			path: "synthetic",
			window: {
				start: ht_start(1, 2),
				steps: [ht_step(2, "mint", [0, 1, 0]), ht_step(3, "send", [1, 1, 1]), ht_step(4, "releaseUnsent", [0, 1, 0])],
				end: Open,
				bindings: [("CAPACITY", 2)],
			},
		}
		good_ht_large = {
			path: "synthetic",
			window: {
				start: ht_start(10, 4096),
				steps: [ht_step(11, "mint", [0, 1, 0]), ht_step(12, "releaseUnsent", [0, 1, 0])],
				end: Open,
				bindings: [("CAPACITY", 4096)],
			},
		}
		bad_ht_step = {
			path: "synthetic",
			window: {
				start: ht_start(20, 2),
				steps: [ht_step(21, "releaseUnsent", [0, 1, 0])],
				end: Open,
				bindings: [("CAPACITY", 2)],
			},
		}

		ws_row = |seq, action, args| { seq, turn_id: 0, thread_id: 0, kind: Step, model: "worker_scheduler", instance: "main", action, args }
		good_ws = {
			path: "synthetic",
			window: {
				start: { ..ws_row(1, "", []), kind: Snapshot, args: [] },
				steps: [ws_row(1, "request", [7, 1024]), ws_row(2, "gate", [7, 4096, 0]), ws_row(3, "finish", [7, 4096, 0])],
				end: Open,
				bindings: [],
			},
		}
		bad_ws = {
			path: "synthetic",
			window: {
				start: { ..ws_row(1, "", []), kind: Snapshot, args: [] },
				steps: [ws_row(1, "request", [7, 1024]), ws_row(2, "finish", [7, 1024, 0]), ws_row(3, "gate", [7, 4096, 0])],
				end: Open,
				bindings: [],
			},
		}

		evaluator = Evaluator.install!()?
		cases = [
			([good_req, good_ht_small, good_ht_large, good_ws], []),
			([good_req, req_window(8, 2)], ["answer failed at seq 3,"]),
			([good_req, req_window(7, 1)], ["snapshot failed at seq 4,"]),
			([good_req, bad_ht_step], ["releaseUnsent failed at seq 21,"]),
			([good_ws, bad_ws], ["gate failed at seq 3,"]),
		]
		for (sources, expected) in cases {
			dir = Validate.invocation_dir!()?
			match Validate.test_windows!(evaluator, Validate.batches(sources, 2000), dir) {
				Ok({}) if expected.is_empty() => {}
				Err(message) if message.split_on(" failed at seq ").len() == expected.len() + 1 and expected.all(|part| message.contains(part)) => {}
				Ok({}) => return Err("The capture validator accepted a recording that should give ${Str.inspect(expected)}.")
				Err(message) => return Err("The capture validator misjudged a recording: ${message}")
			}
			Path.delete_all!(Path.utf8(dir)) ? |_| "Could not remove ${dir}."
		}
		Validate.note!("PASS the capture validator refuses wrong steps, snapshots and arguments")
	}

	## The position of the row that failed. The driver restores row 0 and then
	## loops over the rest, and the evaluator counts the iterations from 1. An
	## error inside a row has no count, but the trace ends with that row's state.
	failed_check : Str, U64 -> U64
	failed_check = |message, step| match message.split_first("after iteration #") {
		Ok({ after, .. }) => U64.from_str(after.split_on(" ").first() ?? "") ?? 0
		Err(_) => step
	}

	row_report! : Str, Trace.Row, Str => Str
	row_report! = |path, row, report| {
		at = row.seq.to_str()
		turn = row.turn_id.to_str()
		thread = row.thread_id.to_str()
		context = Validate.sqlite!(
			path,
			Str.join_with(
				[
					"SELECT 'Thread ' || name || ' (' || role || ').' FROM threads WHERE id = ${thread};",
					"SELECT coalesce(",
					"(SELECT 'Turn ' || kind || ' on node ' || node || ' with handler ' || handler || '.' FROM turns WHERE id = ${turn} AND thread_id = ${thread}),",
					"(SELECT 'Worker job ' || id || ' ran task ' || task || ' with outcome ' || outcome || '.' FROM worker_jobs WHERE id = ${turn} AND thread_id = ${thread}),",
					"CASE WHEN ${turn} = 0 THEN 'This transition has no turn or job id.'",
					"WHEN EXISTS(SELECT 1 FROM threads WHERE id = ${thread} AND role = 'worker')",
					"THEN 'Worker job ${turn} details are unavailable in this capture.'",
					"ELSE 'Turn ${turn} details are unavailable in this capture.' END);",
					"SELECT 'Preceding transitions (oldest first)';",
					"SELECT seq, thread_id, turn_id, model, instance, coalesce(nullif(action, ''), kind), args",
					"FROM (SELECT * FROM transitions WHERE seq < ${at} ORDER BY seq DESC LIMIT 10)",
					"ORDER BY seq;",
				],
				"\n",
			),
		) ?? "(context query failed)"
		action = if (row.kind == Snapshot) "snapshot" else row.action
		"${path}: ${row.model}/${row.instance} ${action} failed at seq ${at}, thread_id ${thread}, turn_id ${turn}.\n${context}\n${report}"
	}

	sqlite! : Str, Str => Try(Str, Str)
	sqlite! = |path, sql| Validate.sql!(path, sql, ["-readonly"])

	sql! : Str, Str, List(Str) => Try(Str, Str)
	sql! = |path, sql, flags| {
		mode = if (flags.contains("-readonly")) "ro" else "rw"
		python = find_python!()
		py = Str.join_with(
			[
				"import sqlite3, sys",
				"from pathlib import Path",
				"p, m = sys.argv[1], sys.argv[2]",
				"s = sys.stdin.read()",
				"con = sqlite3.connect(Path(p).resolve().as_uri() + '?mode=ro', uri=True, timeout=30.0) if m == 'ro' else sqlite3.connect(p, timeout=30.0)",
				"cur = con.cursor()",
				"def emit(rows):",
				"    for r in rows:",
				"        sys.stdout.buffer.write(('\\t'.join('' if v is None else str(v) for v in r) + '\\n').encode('utf-8'))",
				"buf = ''",
				"for line in s.splitlines(keepends=True):",
				"    buf += line",
				"    if sqlite3.complete_statement(buf):",
				"        st = buf.strip()",
				"        buf = ''",
				"        if st:",
				"            cur.execute(st)",
				"            if cur.description: emit(cur.fetchall())",
				"if buf.strip():",
				"    cur.execute(buf.strip())",
				"    if cur.description: emit(cur.fetchall())",
				"if m != 'ro': con.commit()",
				"con.close()",
			],
			"\n",
		)
		result = Cmd.new(OsStr.from_str(python))
			.args(["-c", py, path, mode].map(OsStr.from_str))
			.stdin(Bytes(sql.to_utf8()))
			.timeout(Duration.seconds(30))
			.run!() ? |_| "Could not start ${python} for ${path}."
		if result.status != Exited(0) {
			return Err("SQLite could not query ${path}: ${Str.from_utf8_lossy(result.stderr_bytes).trim()}")
		}
		text = Str.from_utf8(result.stdout_bytes) ? |_| "SQLite returned invalid UTF-8."
		if !text.is_empty() and !text.ends_with("\n") {
			return Err("SQLite returned an incomplete row.")
		}
		Ok(text)
	}

	create_dir! : Str => Try({}, Str)
	create_dir! = |dir| Path.create_all!(Path.utf8(dir)).map_err(|_| "Could not create ${dir}.")

	note! : Str => Try({}, Str)
	note! = |line| Stdout.line!(line).map_err(|_| "Could not print the validation result.")
}

find_python! : () => Str
find_python! = || {
	explicit = (Env.var_str!("ROC_WINDOWS_PYTHON") ?? "").trim()
	if !explicit.is_empty() and (Path.is_file!(Path.utf8(explicit)) ?? Bool.False) {
		return explicit
	}
	match System.target!().os() {
		Windows(_) => "python"
		_ => "python3"
	}
}

expect {
	start : Trace.Row
	start = { seq: 40, turn_id: 1, thread_id: 2, kind: Snapshot, model: "handle_table", instance: "a", action: "", args: [1, 1, 1, 0, 1, 0, 1, 0] }
	later = { start, steps: [{ ..start, seq: 50, kind: Step, action: "discard", args: [] }], end: Open, bindings: [("CAPACITY", 1)] }
	earlier_start = { ..start, seq: 10, instance: "z" }
	earlier = { start: earlier_start, steps: [{ ..earlier_start, seq: 20, kind: Step, action: "discard", args: [] }], end: Open, bindings: [("CAPACITY", 1)] }
	Validate.slice([later, earlier], 15, Take(1)) == [earlier] and
		Validate.slice([later, earlier], 21, Take(1)) == [later]
}

## Batches split only between windows and share one set of constants.
expect {
	row = { seq: 1, turn_id: 1, thread_id: 2, kind: Snapshot, model: "handle_table", instance: "a", action: "", args: [] }
	source = |path, steps, capacity| { path, window: { start: row, steps: List.repeat({ ..row, kind: Step }, steps), end: Open, bindings: [("CAPACITY", capacity)] } }
	shape = |sources| Validate.batches(sources, 250).map(|batch| batch.map(|item| item.path))
	shape([source("a", 200, 1), source("b", 50, 1), source("c", 1, 1), source("d", 300, 1), source("e", 1, 1)]) == [["a", "b"], ["c"], ["d"], ["e"]] and
		shape([source("a", 1, 1), source("b", 1, 2), source("c", 1, 1)]) == [["b"], ["a", "c"]] and shape([]) == []
}

expect Validate.failed_check("Reps loop could not continue after iteration #4 evaluated to false", 9) == 4 and Validate.failed_check("Out of bounds, nth(7)", 2) == 2

expect Validate.parse_health("complete\t0\t100\tcomplete\t1\t0\t0\n", Bool.False).is_err()
expect Validate.parse_health("complete\t1\t100\tcomplete\t1\t1\t0\n", Bool.False).is_err()
expect Validate.parse_health("partial\t1\t100\tcomplete\t1\t1\t0\n", Bool.False) == Ok({ stop: 100, status: Complete, mode: Strict })
expect Validate.parse_health("partial\t2\t100\tcomplete\t2\t1\t0\n", Bool.False) == Ok({ stop: 100, status: Partial(2), mode: Strict })
