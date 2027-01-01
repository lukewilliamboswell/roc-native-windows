import cli.Cmd
import cli.Duration
import cli.Env
import cli.Monotonic
import cli.OsStr
import cli.Path
import cli.Sleep
import cli.Stdout
import Icon
import Repo
import Spec
import SpecFile

## Run one Windows app's spec and keep its recording. Code that only judges
## a finished recording belongs in `CaptureRun` or the check script.
SpecCase := [].{

	## `dir` and `program` are paths from the checkout's root.
	Run : { dir : Str, spec : Str, program : Str, bounds : Spec.Bounds, metrics : Bool, how : [Built, Update, RunMode] }

	## The database a spec's run leaves behind.
	Recording : { example : Str, spec : Str, capture_path : Str }

	directory : Str
	directory = "build/observatory"

	## The recording's file name. Escape the escape character and separator
	## before flattening, so that no two specs share one.
	capture : Str, Str -> Str
	capture = |dir, spec| "${"${dir}/${spec.drop_prefix("tests/specs/").drop_suffix(".scm")}".replace_each("%", "%25").replace_each("+", "%2B").replace_each("/", "+")}.db"

	metadata : Str, Str, Str -> Recording
	metadata = |root, example, spec| { example, spec, capture_path: "${root.replace_each("\\", "/")}/${SpecCase.directory}/${SpecCase.capture(example, spec)}" }

	settings : Recording -> (Str, Str)
	settings = |run| ("ROC_HOST_OBSERVE", "lossless,sentry,to=${run.capture_path}")

	## Query an SQLite recording using Python's built-in `sqlite3` module,
	## returning tab-separated rows with double-quoted string literals off.
	query! : Str, Str => Try(List(Str), Str)
	query! = |path, sql| {
		py =
			\\import pathlib, sqlite3, sys
			\\db_arg = sys.argv[1]
			\\sql_text = sys.stdin.read()
			\\def split_sql(s):
			\\    out, buf, i, n = [], [], 0, len(s)
			\\    in_sq = in_dq = in_lc = in_bc = False
			\\    while i < n:
			\\        c = s[i]
			\\        nxt = s[i + 1] if i + 1 < n else ''
			\\        if in_lc:
			\\            buf.append(c)
			\\            if c == '\n': in_lc = False
			\\        elif in_bc:
			\\            buf.append(c)
			\\            if c == '*' and nxt == '/':
			\\                buf.append(nxt); i += 1; in_bc = False
			\\        elif in_sq:
			\\            buf.append(c)
			\\            if c == "'":
			\\                if nxt == "'": buf.append(nxt); i += 1
			\\                else: in_sq = False
			\\        elif in_dq:
			\\            buf.append(c)
			\\            if c == '"':
			\\                if nxt == '"': buf.append(nxt); i += 1
			\\                else: in_dq = False
			\\        else:
			\\            if c == '-' and nxt == '-':
			\\                buf.append(c); buf.append(nxt); i += 1; in_lc = True
			\\            elif c == '/' and nxt == '*':
			\\                buf.append(c); buf.append(nxt); i += 1; in_bc = True
			\\            elif c == "'":
			\\                buf.append(c); in_sq = True
			\\            elif c == '"':
			\\                buf.append(c); in_dq = True
			\\            elif c == ';':
			\\                stmt = ''.join(buf).strip()
			\\                if stmt: out.append(stmt)
			\\                buf = []
			\\            else:
			\\                buf.append(c)
			\\        i += 1
			\\    tail = ''.join(buf).strip()
			\\    if tail: out.append(tail)
			\\    return out
			\\if db_arg.startswith('file:'):
			\\    con = sqlite3.connect(db_arg, uri=True)
			\\elif sql_text.lstrip().upper().startswith('VACUUM'):
			\\    con = sqlite3.connect(db_arg)
			\\else:
			\\    con = sqlite3.connect(pathlib.Path(db_arg).resolve().as_uri() + '?mode=ro', uri=True)
			\\for attr in ('SQLITE_DBCONFIG_DQS_DML', 'SQLITE_DBCONFIG_DQS_DDL'):
			\\    if hasattr(sqlite3, attr):
			\\        con.setconfig(getattr(sqlite3, attr), False)
			\\try:
			\\    for stmt in split_sql(sql_text):
			\\        cur = con.execute(stmt)
			\\        if cur.description:
			\\            for row in cur.fetchall():
			\\                print('\t'.join('' if v is None else str(v) for v in row))
			\\finally:
			\\    con.close()
		result = Cmd.new("python").args(["-c", py, path].map(OsStr.from_str)).stdin(Bytes(sql.to_utf8())).timeout(Duration.seconds(60)).run!() ? |_| "could not start python sqlite3"
		if result.status != Exited(0) {
			detail = Str.from_utf8_lossy(result.stderr_bytes).trim().split_on("\n").last() ?? "query failed"
			return Err("sqlite3 ${detail}")
		}
		raw = Str.from_utf8_lossy(result.stdout_bytes).replace_each("\r\n", "\n").drop_suffix("\n")
		Ok(if (raw.is_empty()) [] else raw.split_on("\n"))
	}

	## The ordinary recorded run and control runs must report the same peak
	## on stderr as recorded in their database.
	check_peak! : Str, Str => Try({}, Str)
	check_peak! = |path, stderr| {
		peak = match SpecCase.query!(path, "SELECT value FROM metadata WHERE key='roc_peak_bytes';")? {
			[value] => value
			_ => return Err("Expected one recorded peak in ${path}.")
		}
		actual = stderr.replace_each("\r\n", "\n").split_on("\n").keep_if(|line| line.starts_with("  memory        ") and line.contains("peak Roc heap ")).map(|line| Str.join_with((line.split_on("peak Roc heap ").last() ?? "").drop_suffix(" bytes").split_on(","), ""))
		if (U64.from_str(peak) ?? 0) == 0 or actual != [peak] {
			return Err("The peak in the exit summary did not match the ${peak} bytes recorded in ${path}.")
		}
		Ok({})
	}

	Verdict : Try([Passed, Recorded, NotRun(Str)], Str)

	Kept : { file : Str, held : List(Spec.Held) }

	## Run specs at most `limit` at once.
	run_all! : U64, List(Run), Bool => Try({ problems : List(Str), kept : List(Kept) }, _)
	run_all! = |limit, runs, colour| {
		began = Monotonic.now!()
		var $problems = []
		var $not_run = []
		var $kept = []
		var $ended = 0
		var $waiting = runs
		var $running = []
		while !$waiting.is_empty() or !$running.is_empty() {
			while $running.len() < limit and !$waiting.is_empty() {
				for run in $waiting.take_first(1) {
					started = Monotonic.now!()
					$running = $running.append((run, start!(run, $ended)?, started))
					$ended = $ended + 1
				}
				$waiting = $waiting.drop_first(1)
			}
			var $still = []
			for (run, child, started) in $running {
				if is_running!(child) {
					$still = $still.append((run, child, started))
				} else {
					ms = Monotonic.elapsed!(started).to_millis()
					{ verdict, held } = end!(run, child)?
					$kept = $kept.append({ file: "${run.dir}/${SpecFile.source_file(run.spec)}", held })
					name = "${run.dir}/${run.spec}"
					label = match verdict {
						Ok(Passed) => "PASS"
						Ok(Recorded) => "SAVE"
						Ok(NotRun(_)) => "SKIP"
						Err(_) => "FAIL"
					}
					Stdout.line!(Repo.progress({ index: $kept.len(), total: runs.len(), name, outcome: Repo.paint(label, colour), ms }))?
					match verdict {
						Ok(NotRun(why)) => {
							$not_run = $not_run.append("  ${name}: ${why}")
						}
						Ok(_) => {}
						Err(problem) => {
							$problems = $problems.append("${name}: ${problem}")
						}
					}
				}
			}
			$running = $still
			if !$running.is_empty() {
				Sleep.millis!(5)?
			}
		}
		missed = if ($not_run.is_empty()) "" else ", ${$not_run.len().to_str()} skipped"
		Stdout.line!("Summary: ${(runs.len() - $problems.len() - $not_run.len()).to_str()} passed, ${$problems.len().to_str()} failed${missed} in ${Repo.millis(Monotonic.elapsed!(began).to_millis())}")?
		for line in $not_run {
			Stdout.line!(line)?
		}
		Ok({ problems: $problems, kept: $kept })
	}
}

StartedCase(child) : [
	Unbuilt(Str),
	Spawned({ child : child, plan_path : Path.Path, out_dir : Path.Path, recording : SpecCase.Recording, capture_expected : Bool }),
]

is_running! : StartedCase(_) => Bool
is_running! = |started|
	match started {
		Spawned({ child, .. }) => match child.poll!() {
			Ok(Running) => Bool.True
			_ => Bool.False
		}
		_ => Bool.False
	}

start! : SpecCase.Run, U64 => Try(StartedCase(_), _)
start! = |{ dir, spec, program, how, .. }, index| {
	root = (Env.cwd!().map_ok(|cwd| cwd.display()) ?? ".").replace_each("\\", "/")
	if how != RunMode and !(Path.exists!(Path.utf8(program))?) {
		return Ok(Unbuilt("${program} is not built: run the `build` stage first"))
	}
	source = Path.read_utf8!(Path.utf8("${dir}/${SpecFile.source_file(spec)}"))?
	scenario = match SpecFile.parse("${dir}/${spec}", source) {
		Ok(parsed) => parsed
		Err(issue) => return Ok(Unbuilt(SpecFile.located("${dir}/${spec}", issue)))
	}
	recording = SpecCase.metadata(root, dir, spec)
	out_dir = Path.utf8("${root}/build/specs/case-${index.to_str()}")
	Path.create_all!(out_dir)?
	plan_path = out_dir.join("plan.bin")
	capture_expected = how != RunMode
	plan_bytes = if capture_expected {
		Spec.spec_encode_observed(scenario, { file: "${dir}/${spec}", digest: SpecFile.digest(scenario) })
	} else {
		Spec.spec_encode(scenario)
	}
	Path.write_bytes!(plan_path, plan_bytes)?
	(runner, args) = if (how == RunMode) ("roc", ["src/main.roc"]) else ("${root}/${program}", [])
	app_dir = Path.utf8("${root}/${dir}")
	(obs_key, obs_val) = if (capture_expected) SpecCase.settings(recording) else ("ROC_HOST_OBSERVE", "")
	child = Cmd.new(OsStr.from_str(runner))
		.cwd(app_dir)
		.args(args.map(OsStr.from_str))
		.env("ROC_WINDOWS_SPEC", plan_path.to_os_str())
		.env("ROC_WINDOWS_SPEC_OUT", out_dir.to_os_str())
		.env("ROC_WINDOWS_SPEC_FILE", OsStr.from_str("${dir}/${spec}"))
		.env("ROC_WINDOWS_SPEC_RECORD", OsStr.from_str(""))
		.env(OsStr.from_str(obs_key), OsStr.from_str(obs_val))
		.stdin(Null)
		.stdout(Capture)
		.stderr(Capture)
		.timeout(Duration.seconds(120))
		.output_limit(MaxBytes(1_000_000))
		.spawn!()?
	Ok(Spawned({ child, plan_path, out_dir, recording, capture_expected }))
}

end! : SpecCase.Run, StartedCase(_) => Try({ verdict : SpecCase.Verdict, held : List(Spec.Held) }, _)
end! = |_, started| {
	{ child, plan_path, out_dir, recording, capture_expected } = match started {
		Unbuilt(problem) => return Ok({ verdict: Err(problem), held: [] })
		Spawned(info) => info
	}
	output = child.wait!()?
	Path.delete!(plan_path) ?? {}
	Path.delete_all!(out_dir.join("storage")) ?? {}
	remaining = Path.list!(out_dir) ?? []
	if remaining.is_empty() {
		Path.delete_all!(out_dir) ?? {}
	}
	stdout = Str.from_utf8_lossy(output.stdout_bytes)
	stderr = Str.from_utf8_lossy(output.stderr_bytes)
	done = stdout.trim().split_on("\n").last().map_ok(Str.trim)
	if output.status != Exited(0) or done != Ok("roc-windows-spec 1 done") {
		details = [stderr.trim(), stdout.trim()].drop_if(Str.is_empty)
		why = if (details.is_empty()) "exited with ${Str.inspect(output.status)} without `roc-windows-spec 1 done`" else Str.join_with(details, "\n  ")
		return Ok({ verdict: Err(why), held: [] })
	}
	if capture_expected {
		match SpecCase.check_peak!(recording.capture_path, stderr) {
			Ok({}) => {}
			Err(message) => return Ok({ verdict: Err(message), held: [] })
		}
	}
	Ok({ verdict: Ok(Passed), held: [] })
}

expect SpecCase.metadata(".", "examples/foo-bar", "tests/specs/baz--qux.scm").capture_path != SpecCase.metadata(".", "examples/foo-bar--baz", "tests/specs/qux.scm").capture_path
expect SpecCase.metadata(".", "examples/foo+bar", "tests/specs/baz%2Bqux.scm").capture_path == "./build/observatory/examples+foo%2Bbar+baz%252Bqux.db"
