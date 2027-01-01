import cli.Cmd
import cli.Duration
import cli.Env
import cli.OsStr
import cli.Path
import cli.Random
import cli.Stdout
import cli.System
import Command
import Judge
import Observe
import Queries
import SpecFile
import SpecRun

## Materialize the standard SQL files and read a capture with Python sqlite3.
ObserveRun := [].{
	run! : Observe.Invocation => Try({}, Observe.Error)
	run! = |invocation|
		match invocation {
			ListOnly => Stdout.line!(query_list).map_err(|err| QueryFailed({ query: "--list", exit_code: 1, stderr: Str.inspect(err) }))
			Judge(pairs) => ObserveRun.judge_all!(pairs)
			Inspect({ capture, reading }) => {
				primary = check_file!(capture, CaptureNotFound(capture))?
				captures = match reading {
					Compare({ other }) => [primary, check_file!(other, CompareTargetNotFound(other))?]
					Growth({ medium, large }) => [primary, check_file!(medium, CaptureNotFound(medium))?, check_file!(large, CaptureNotFound(large))?]
					_ => [primary]
				}
				write_queries!(captures)?
				verify_capture!(capture, reading)?
				target_scripts = match reading {
					Overview | One(Findings) | Compare(_) => [file_script("${Observe.queries_dir}/targets.sql")]
					_ => []
				}
				attachments = match reading {
					Compare({ other }) => [("other", other)]
					Growth({ medium, large }) => [("medium", medium), ("large", large)]
					_ => []
				}
				seq_param = match reading {
					Around({ seq }) => seq.to_str()
					_ => ""
				}
				for name in Observe.reading_files(reading) {
					file = "${Observe.queries_dir}/${name}.sql"
					scripts = target_scripts.append(file_script(file))
					text = run_python_sql!(capture, "column", attachments, seq_param, scripts, name)?
					if !text.is_empty() {
						Stdout.write!(text) ? |err| QueryFailed({ query: name, exit_code: 1, stderr: Str.inspect(err) })
					}
				}
				Ok({})
			}
		}

	## Judge a spec's recording strictly (enforcing timing freeze budgets).
	judge! : { capture : Str, spec : Str, finished : Bool } => Try(Judge.Judgement, Observe.Error)
	judge! = |{ capture, spec, finished }| ObserveRun.judge_with!({ capture, spec, finished, judge_freezes: Bool.True })

	## Judge a spec's recording with configurable timing freeze enforcement.
	judge_with! : { capture : Str, spec : Str, finished : Bool, judge_freezes : Bool } => Try(Judge.Judgement, Observe.Error)
	judge_with! = |{ capture, spec, finished, judge_freezes }| {
		write_queries!([check_file!(capture, CaptureNotFound(capture))?])?
		loaded = SpecRun.load!(spec) ? |_| MissingSpec(capture)
		parsed = loaded.parsed ? |problem| BadSpec(SpecFile.located(spec, problem))
		scripts = [
			inline_script("SELECT value FROM metadata WHERE key='schema_version';"),
			inline_script("SELECT measure FROM spec_rules WHERE rule='digest';"),
			file_script("${Observe.queries_dir}/checks.sql"),
			file_script("${Observe.queries_dir}/findings.sql"),
		]
		pre = [file_script("${Observe.queries_dir}/targets.sql")]
		answered = match run_python_sql_sections!(capture, [], "", pre, scripts, "findings") {
			Ok(output) => Judge.answers(output)
			Err(problem) => {
				verify_capture!(capture, One(Findings))?
				return Err(problem)
			}
		}
		(recorded, checks, rows) = match answered {
			[[version], digest, failed, found] if version == Queries.capture_schema => (Str.join_with(digest, " "), failed, found)
			_ => {
				verify_capture!(capture, One(Findings))?
				return Err(QueryFailed({ query: "findings", exit_code: 1, stderr: "sqlite3 answered ${answered.len().to_str()} of 4 queries" }))
			}
		}
		shared = !(Env.var_str!(OsStr.from_str("CI")) ?? "").is_empty()
		Ok(Judge.judge(rows, { spec: SpecFile.digest(parsed), recorded, checks, shared, finished, judge_freezes }))
	}

	## Judge each recording, plus 3-size growth for sized specs.
	judge_all! : List({ capture : Str, spec : Str }) => Try({}, Observe.Error)
	judge_all! = |pairs| {
		sized = Observe.sizes(pairs)
		unsized = Observe.unsized(pairs)
		var $failed = 0.U64
		for { capture, spec } in pairs {
			alone = match ObserveRun.judge!({ capture, spec, finished: Bool.True }) {
				Ok(found) => found
				Err(SqliteMissing) => return Err(SqliteMissing)
				Err(QueryFilesFailed(why)) => return Err(QueryFilesFailed(why))
				Err(problem) => { findings: [], problems: [Command.explain_observe(problem)], unsure: Bool.False }
			}
			grown = match sized.find_first(|{ large, .. }| large == capture) {
				Ok({ file, small, medium, large }) => match ObserveRun.growth!(file, { small, medium, large }) {
					Ok(found) => { found, unread: [] }
					Err(problem) => { found: { problems: [], loose: [] }, unread: [Command.explain_observe(problem)] }
				}
				Err(_) => { found: { problems: [], loose: [] }, unread: [] }
			}
			whole = if (grown.unread.is_empty()) alone else { ..alone, problems: alone.problems.concat(grown.unread), unsure: Bool.False }
			judged = Judge.with_growth(whole, grown.found)
			if !judged.problems.is_empty() {
				$failed = $failed + 1
			}
			skipped = match unsized.find_first(|item| item.capture == capture) {
				Ok({ count, .. }) => ["${capture}\tskipped\tIts growth was not judged, because ${count.to_str()} of its spec's three sizes ${if (count == 1) "is" else "are"} here."]
				Err(_) => []
			}
			for line in skipped.concat(Judge.lines(capture, judged)) {
				Stdout.line!(line) ? |err| QueryFailed({ query: "findings", exit_code: 1, stderr: Str.inspect(err) })
			}
		}
		if ($failed == 0) Ok({}) else Err(JudgedToFail($failed))
	}

	## Judge a spec's recordings at its three sizes.
	growth! : Str, { small : Str, medium : Str, large : Str } => Try({ problems : List(Str), loose : List(SpecFile.LooseLimit) }, Observe.Error)
	growth! = |spec, { small, medium, large }| {
		reading = Growth({ medium, large })
		write_queries!([])?
		verify_capture!(small, reading)?
		output = run_python_sql!(small, "tsv", [("medium", medium), ("large", large)], "", [file_script("${Observe.queries_dir}/growth.sql")], "growth")?
		rows = output.split_on("\n").drop_if(Str.is_empty)
		Ok({ problems: rows.keep_oks(|row| SpecFile.growth_problem(spec, row)), loose: rows.keep_oks(SpecFile.loose_limit) })
	}

	## Verify that embedded Queries.all and Queries.schema_sql match the checkout on disk.
	check_repo! : () => Try({}, Str)
	check_repo! = || {
		schema_disk = Path.read_utf8!(Path.utf8("host/src/observe/schema.sql")) ? |e| "Could not read host/src/observe/schema.sql: ${Str.inspect(e)}"
		if schema_disk != Queries.schema_sql {
			return Err("cli/Queries.roc schema_sql differs from host/src/observe/schema.sql")
		}
		for entry in Queries.all {
			disk = Path.read_utf8!(Path.utf8("observatory/queries/${entry.filename}")) ? |e| "Could not read observatory/queries/${entry.filename}: ${Str.inspect(e)}"
			if disk != entry.sql {
				return Err("cli/Queries.roc ${entry.filename} differs from observatory/queries/${entry.filename}")
			}
		}
		Ok({})
	}
}

query_list =
	\\health         Is the capture complete, and what did recording cost?
	\\summary        How long did ticks, turns, syncs and paints take?
	\\launch         Where did the time go until the first window was drawn?
	\\findings       What would a person notice as slow, and what did too much work?
	\\slow_ticks     Which ticks were slow, and where did they spend time?
	\\turns          Which handlers took the most time in total?
	\\syncs          Which window updates did the most work?
	\\mounts         What did Roc allocate for each view it made?
	\\idle_work      What work did layout and audio analysis do between updates?
	\\effects        How long did effects wait, run and take to deliver?
	\\workers        What work ran on other threads?
	\\frames         How regularly did surfaces draw and reach the screen?
	\\input_latency  How long did input take to reach each capture milestone?
	\\resources      How did memory use and queue depths change?
	\\allocations    Where did allocations occur, and did the live heap grow?
	\\spec_steps     What native work did each measured spec step do?
	\\logs           What did the app and the host say, and in what order?
	\\transitions    Which model actions ran, and how often?
	\\native         Which Win32 calls did each sync make, and which messages ran?
	\\compare OTHER  How did timings and work change between captures?
	\\growth MEDIUM LARGE
	\\               Which steps cost more than their size allows, over three sizes?
	\\--judge CAPTURE SPEC
	\\               Is a spec's recording whole, and does all in it pass?
	\\--seq SEQ      What were the ten transitions before this sequence?

inline_script : Str -> { kind : Str, value : Str }
inline_script = |sql| { kind: "sql", value: sql }

file_script : Str -> { kind : Str, value : Str }
file_script = |path| { kind: "file", value: path }

check_file! : Str, Observe.Error => Try(Path.Path, Observe.Error)
check_file! = |name, missing| {
	path = Path.utf8(name)
	resolved = Path.canonicalize!(path) ? |problem| match problem {
		PathErr(NotFound, _) => missing
		other => QueryFailed({ query: "open", exit_code: 1, stderr: Str.inspect(other) })
	}
	match Path.type!(resolved) {
		Ok(IsFile) => Ok(resolved)
		Ok(IsDir) => Err(CaptureIsDirectory(name))
		Err(PathErr(NotFound, _)) => Err(missing)
		other => Err(QueryFailed({ query: "open", exit_code: 1, stderr: "Could not read ${name} (${Str.inspect(other)})" }))
	}
}

write_queries! : List(Path.Path) => Try({}, Observe.Error)
write_queries! = |captures| {
	dir = Path.utf8(Observe.queries_dir)
	Path.create_all!(dir) ? |err| QueryFilesFailed(Str.inspect(err))
	nonce = Random.seed_u64!() ? |err| QueryFilesFailed(Str.inspect(err))
	for entry in Queries.all {
		path = dir.join(entry.filename)
		resolved = Path.canonicalize!(path)
		if captures.any(|capture| resolved == Ok(capture)) {
			return Err(QueryFilesFailed("The capture occupies ${path.display()}"))
		}
		if Path.read_utf8!(path) != Ok(entry.sql) {
			temp = dir.join(".${entry.filename}.${nonce.to_str()}")
			result = publish_query!(temp, path, entry.sql)
			if result.is_err() {
				_ = Path.delete!(temp)
			}
			result ? |err| QueryFilesFailed(Str.inspect(err))
		}
	}
	Ok({})
}

publish_query! : Path.Path, Path.Path, Str => Try({}, _)
publish_query! = |temp, path, sql| {
	Path.write_utf8!(temp, sql)?
	Path.rename!(temp, path)
}

verify_capture_plan : Observe.Reading -> { attachments : List((Str, Str)), sql : Str, expected : Str }
verify_capture_plan = |reading| {
	primary = "SELECT COALESCE((SELECT value FROM main.metadata WHERE key='schema_version'), 'missing')"
	match reading {
		Compare({ other }) => {
			attachments: [("other", Observe.file_arg(other))],
			sql: "${primary} UNION ALL SELECT COALESCE((SELECT value FROM other.metadata WHERE key='schema_version'), 'missing');",
			expected: "${Queries.capture_schema}\n${Queries.capture_schema}",
		}
		Growth({ medium, large }) => {
			attachments: [("medium", Observe.file_arg(medium)), ("large", Observe.file_arg(large))],
			sql: "${primary} UNION ALL SELECT COALESCE((SELECT value FROM medium.metadata WHERE key='schema_version'), 'missing') UNION ALL SELECT COALESCE((SELECT value FROM large.metadata WHERE key='schema_version'), 'missing');",
			expected: "${Queries.capture_schema}\n${Queries.capture_schema}\n${Queries.capture_schema}",
		}
		One(Frames) => {
			attachments: [],
			sql: "${primary} UNION ALL SELECT EXISTS(SELECT 1 FROM pragma_table_info('surface_frames') WHERE name='surface_id');",
			expected: "${Queries.capture_schema}\n1",
		}
		One(SpecSteps) => {
			attachments: [],
			sql: "${primary} UNION ALL ${spec_steps_shape};",
			expected: "${Queries.capture_schema}\n1",
		}
		_ => {
			attachments: [],
			sql: "${primary};",
			expected: Queries.capture_schema,
		}
	}
}

verify_capture! : Str, Observe.Reading => Try({}, Observe.Error)
verify_capture! = |capture, reading| {
	{ attachments, sql, expected } = verify_capture_plan(reading)
	raw = run_python_sql!(capture, "tsv", attachments, "", [inline_script(sql)], "schema_version")?
	lines = raw.replace_each("\r\n", "\n").split_on("\n").drop_if(Str.is_empty)
	versions = Str.join_with(lines, "\n")
	if versions == "3\n0" or versions == "${Queries.capture_schema}\n0" {
		match reading {
			One(Frames) => return Err(FramesUnavailable)
			One(SpecSteps) => return Err(SpecStepsUnavailable)
			_ => {}
		}
	}
	if versions != expected {
		found = match lines.find_first(|version| version != Queries.capture_schema) {
			Ok(version) => version
			Err(_) => if (lines.is_empty()) "empty" else versions
		}
		return Err(OtherSchema({ found, wanted: Queries.capture_schema }))
	}
	Ok({})
}

spec_steps_shape =
	\\SELECT
	\\  (SELECT COUNT(*) FROM pragma_table_xinfo('spec_steps') WHERE name IN
	\\    ('id','spec_file','test_name','step_text','line','col','start_ns','end_ns','peak_rss_bytes','expectation','passed')) = 11
	\\  AND (SELECT COUNT(*) FROM pragma_table_xinfo('spec_step_work') WHERE name IN ('step_id','op','count')) = 3
	\\  AND (SELECT COUNT(*) FROM pragma_table_xinfo('spec_step_spans') WHERE name IN ('step_id','phase','duration_ns')) = 3

run_python_sql! : Str, Str, List((Str, Str)), Str, List({ kind : Str, value : Str }), Str => Try(Str, Observe.Error)
run_python_sql! = |capture, format, attachments, seq_param, scripts, query|
	run_python_driver!(capture, format, attachments, seq_param, [], scripts, Bool.False, query)

run_python_sql_sections! : Str, List((Str, Str)), Str, List({ kind : Str, value : Str }), List({ kind : Str, value : Str }), Str => Try(Str, Observe.Error)
run_python_sql_sections! = |capture, attachments, seq_param, pre, scripts, query|
	run_python_driver!(capture, "tsv", attachments, seq_param, pre, scripts, Bool.True, query)

run_python_driver! : Str, Str, List((Str, Str)), Str, List({ kind : Str, value : Str }), List({ kind : Str, value : Str }), Bool, Str => Try(Str, Observe.Error)
run_python_driver! = |capture, format, attachments, seq_param, pre, scripts, separate, query| {
	python = find_python!()
	payload = encode_payload(attachments, seq_param, pre, scripts, separate)
	result = Cmd.new(OsStr.from_str(python))
		.args(["-c", python_runner, capture, format].map(OsStr.from_str))
		.stdin(Bytes(payload.to_utf8()))
		.timeout(Duration.seconds(60))
		.run!()
	match result {
		Err(CmdErr(StartFailed(NotFound, _))) => Err(SqliteMissing)
		Err(CmdErr(err)) => Err(QueryFailed({ query, exit_code: 1, stderr: err.to_str() }))
		Err(Interrupted) => Err(QueryFailed({ query, exit_code: 1, stderr: "Interrupted" }))
		Ok(output) => match output.status {
			Exited(0) => Ok(Str.from_utf8_lossy(output.stdout_bytes).replace_each("\r\n", "\n"))
			Exited(exit_code) => Err(QueryFailed({ query, exit_code, stderr: Str.from_utf8_lossy(output.stderr_bytes).trim() }))
			Signaled(signal) => Err(QueryFailed({ query, exit_code: 1, stderr: "Terminated by signal ${signal.to_str()}" }))
		}
	}
}

encode_payload : List((Str, Str)), Str, List({ kind : Str, value : Str }), List({ kind : Str, value : Str }), Bool -> Str
encode_payload = |attachments, seq_param, pre, scripts, separate| {
	items = attachments.map(|(alias, path)| { kind: "attach", alias, value: path })
		.concat(if (seq_param.is_empty()) [] else [{ kind: "seq", alias: "", value: seq_param }])
		.concat(pre.map(|s| { kind: "pre_${s.kind}", alias: "", value: s.value }))
		.concat(scripts.map(|s| { kind: s.kind, alias: "", value: s.value }))
	Json.to_str({ separate, items })
}

python_runner =
	\\import json, sqlite3, sys
	\\from pathlib import Path
	\\db_path, fmt = sys.argv[1], sys.argv[2]
	\\spec = json.load(sys.stdin)
	\\con = sqlite3.connect(Path(db_path).resolve().as_uri() + '?mode=ro', uri=True, timeout=30.0)
	\\cur = con.cursor()
	\\params = {}
	\\def exec_script(sql):
	\\    buf = ''
	\\    sets = []
	\\    for line in sql.splitlines(keepends=True):
	\\        buf += line
	\\        if sqlite3.complete_statement(buf):
	\\            st = buf.strip()
	\\            buf = ''
	\\            if st and any(not l.lstrip().startswith('--') for l in st.splitlines()):
	\\                cur.execute(st, params) if params else cur.execute(st)
	\\                if cur.description is not None:
	\\                    sets.append(([d[0] for d in cur.description], cur.fetchall()))
	\\    if buf.strip() and any(not l.lstrip().startswith('--') for l in buf.splitlines()):
	\\        cur.execute(buf.strip(), params) if params else cur.execute(buf.strip())
	\\        if cur.description is not None:
	\\            sets.append(([d[0] for d in cur.description], cur.fetchall()))
	\\    return sets
	\\def format_column(cols, rows):
	\\    str_rows = [['' if v is None else str(v) for v in r] for r in rows]
	\\    widths = [len(c) for c in cols]
	\\    for r in str_rows:
	\\        for i, cell in enumerate(r):
	\\            if len(cell) > widths[i]: widths[i] = len(cell)
	\\    out = ['  '.join(c.ljust(widths[i]) for i, c in enumerate(cols))]
	\\    out.append('  '.join('-' * w for w in widths))
	\\    for r in str_rows:
	\\        out.append('  '.join(cell.ljust(widths[i]) for i, cell in enumerate(r)))
	\\    return '\\n'.join(out) + '\\n\\n'
	\\for item in spec['items']:
	\\    kind = item['kind']
	\\    if kind == 'attach':
	\\        alias = item['alias']
	\\        uri = (Path(item['value']).resolve().as_uri() + '?mode=ro').replace("'", "''")
	\\        cur.execute(f"ATTACH DATABASE '{uri}' AS {alias}")
	\\    elif kind == 'seq':
	\\        params['seq'] = int(item['value'])
	\\    elif kind.startswith('pre_'):
	\\        sql = Path(item['value']).read_text(encoding='utf-8') if kind == 'pre_file' else item['value']
	\\        exec_script(sql)
	\\    else:
	\\        sql = Path(item['value']).read_text(encoding='utf-8') if kind == 'file' else item['value']
	\\        sets = exec_script(sql)
	\\        if fmt == 'column':
	\\            for cols, rows in sets:
	\\                sys.stdout.buffer.write(format_column(cols, rows).encode('utf-8'))
	\\        else:
	\\            for _cols, rows in sets:
	\\                for r in rows:
	\\                    sys.stdout.buffer.write(('\\t'.join('' if v is None else str(v) for v in r) + '\\n').encode('utf-8'))
	\\        if spec['separate']:
	\\            sys.stdout.buffer.write(bytes([30, 10]))
	\\con.close()

find_python! : () => Str
find_python! = || {
	explicit = (Env.var_str!(OsStr.from_str("ROC_WINDOWS_PYTHON")) ?? "").trim()
	if !explicit.is_empty() and (Path.is_file!(Path.utf8(explicit)) ?? Bool.False) {
		return explicit
	}
	match System.target!().os() {
		Windows(_) => "python"
		_ => "python3"
	}
}

expect {
	plan = verify_capture_plan(Growth({ medium: "m's.db", large: "-l.db" }))
	plan.attachments == [("medium", "m's.db"), ("large", "./-l.db")]
		and !plan.sql.contains("ATTACH")
		and plan.expected == "${Queries.capture_schema}\n${Queries.capture_schema}\n${Queries.capture_schema}"
}

expect {
	plan = verify_capture_plan(Compare({ other: "other.db" }))
	plan.attachments == [("other", "other.db")]
		and !plan.sql.contains("ATTACH")
		and plan.expected == "${Queries.capture_schema}\n${Queries.capture_schema}"
}

expect encode_payload([("medium", "m.db"), ("large", "l.db")], "", [], [file_script("growth.sql")], Bool.False).contains("\"kind\":\"attach\",\"value\":\"m.db\"")

expect {
	plan = verify_capture_plan(One(SpecSteps))
	plan.sql.contains("pragma_table_xinfo('spec_step_spans')")
		and !plan.sql.contains("pragma_table_info('spec_step_spans')")
		and Queries.schema_sql.contains("duration_ns INTEGER GENERATED ALWAYS AS (total_ns) VIRTUAL")
		and plan.expected == "${Queries.capture_schema}\n1"
}
