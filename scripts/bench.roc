#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Cmd
import cli.Duration
import cli.Env
import cli.Monotonic
import cli.OsStr
import cli.Path
import cli.Sqlite
import cli.Stderr
import cli.Stdout
import cli.System

# Sweep the host's work counters as apps grow. Each scenario spec in
# bench/app/tests/specs is a template: the harness rewrites its
# `bench-size` setup, adds a passing `expect-work` probe after each step and
# runs it once with ROC_HOST_OBSERVE, which makes the host record every
# probe's step in the observatory's spec_steps table: the measured step's
# identity, its counters, span timings and handle counts. The harness reads
# those rows with basic-cli's Sqlite module. See docs/contributing.adoc#benchmark-the-host.

usage = "Usage: scripts/bench.roc -- --charts BASELINE_CHECKOUT [--repeat N] [--only NAME] | [--large] [--repeat N] [--sizes N,N,...] [--only SCENARIO] [--no-examples | --examples-only] [--tea-only | --no-tea] [--update-baseline] [--target x64mingw|arm64mingw]"

examples = [
	("media-player", "examples/media-player"),
	("counter", "examples/counter"),
	("todos", "tests/todos-fixture"),
	("workers", "tests/workers-fixture"),
	("files", "examples/files"),
	("http", "examples/http"),
	("fluent", "examples/fluent"),
]

baseline_path = "bench/baseline.json"

out_dir = "build/bench"

Options : {
	large : Bool,
	repeats : U64,
	sizes : List(U64),
	only : Str,
	sweep : Bool,
	tea : Bool,
	samples : Bool,
	update : Bool,
	target : Str,
}

defaults : Options
defaults = { large: Bool.False, repeats: 3, sizes: [], only: "", sweep: Bool.True, tea: Bool.True, samples: Bool.True, update: Bool.False, target: "x64mingw" }

OptionError : [InvalidRepeat, InvalidSizes, Usage]

IoOptionError : [InvalidSizes, InvalidHold, Usage]

PlanError : [NotASpecPlan, TruncatedStep(Str), TruncatedPlan]

RunFailure : [StepDidNotReport, SpecFailed(Str), RunIncomplete(Str)]

BenchError : [
	Options(OptionError),
	IoOptions(IoOptionError),
	WindowsOnly,
	UpdateBaselineRequiresFullQuickSweep,
	CrawlRunFailed({ size : U64, detail : Str }),
	CrawlNoResult({ size : U64, stderr_line : Str }),
	StageRunFailed({ dir : Str, detail : Str }),
	StageFailed({ dir : Str, output : Str }),
	TeaBenchFailed({ output : Str }),
	ResolvePathFailed({ context : Str, detail : Str }),
	ListPlansFailed({ dir : Str, detail : Str }),
	ReadFileFailed({ path : Str, detail : Str }),
	DecodePlanFailed({ file : Str, error : PlanError }),
	SqliteOpenFailed({ path : Str, detail : Str }),
	SqliteQueryFailed({ path : Str, detail : Str }),
	NoMatchingScenario(Str),
	FsFailed({ action : Str, detail : Str }),
]

format_plan_error : PlanError -> Str
format_plan_error = |err| match err {
	NotASpecPlan => "not a roc-windows-spec 1 plan"
	TruncatedStep(line) => "truncated plan step at line ${line}"
	TruncatedPlan => "truncated plan"
}

format_run_failure : RunFailure -> Str
format_run_failure = |err| match err {
	StepDidNotReport => "the step did not report"
	SpecFailed(line) => line
	RunIncomplete(detail) => "the run did not complete: ${detail}"
}

format_bench_error : BenchError -> Str
format_bench_error = |err| match err {
	Options(InvalidRepeat) => "--repeat needs a positive count"
	Options(InvalidSizes) => "--sizes needs two or more positive sizes, such as 100,200,400"
	Options(Usage) => usage
	IoOptions(InvalidSizes) => "--sizes needs positive sizes"
	IoOptions(InvalidHold) => "--hold needs milliseconds"
	IoOptions(Usage) => "Usage: scripts/bench.roc -- --io [--sizes N,N,...] [--wait sleep|block|socket] [--hold MS]"
	WindowsOnly => "Run the bench task on Windows: it drives the native spec runner."
	UpdateBaselineRequiresFullQuickSweep => "--update-baseline needs a full quick sweep with the default sizes"
	CrawlRunFailed({ size, detail }) => "crawl ${size.to_str()}: ${detail}"
	CrawlNoResult({ size, stderr_line }) => "crawl ${size.to_str()} produced no result: ${stderr_line}"
	StageRunFailed({ dir, detail }) => "${dir}: could not stage scenarios: ${detail}"
	StageFailed({ dir, output }) => "${dir}: staging failed: ${output}"
	TeaBenchFailed({ output }) => "bench/tea failed:\n${output}"
	ResolvePathFailed({ context, detail }) => if (context.is_empty()) detail else "${context}: ${detail}"
	ListPlansFailed({ dir, detail }) => "Could not list ${dir}: ${detail}"
	ReadFileFailed({ path, detail }) => "Could not read ${path}: ${detail}"
	DecodePlanFailed({ file, error }) => "${file}: ${format_plan_error(error)}"
	SqliteOpenFailed({ path, detail }) => "Could not open ${path}: ${detail}"
	SqliteQueryFailed({ path, detail }) => "Could not read spec_steps from ${path}: ${detail}"
	NoMatchingScenario(only) => "No bench scenario matches ${only}"
	FsFailed({ action, detail }) => "${action}: ${detail}"
}

parse_options : List(Str), Options -> Try(Options, OptionError)
parse_options = |args, options| match args {
	[] => Ok(options)
	["--large", .. as rest] => parse_options(rest, { ..options, large: Bool.True, repeats: 1 })
	["--repeat", text, .. as rest] => match U64.from_str(text) {
		Ok(count) if count > 0 => parse_options(rest, { ..options, repeats: count })
		_ => Err(InvalidRepeat)
	}
	["--update-baseline", .. as rest] => parse_options(rest, { ..options, update: Bool.True })
	["--no-examples", .. as rest] => parse_options(rest, { ..options, samples: Bool.False })
	["--examples-only", .. as rest] => parse_options(rest, { ..options, sweep: Bool.False, tea: Bool.False })
	["--tea-only", .. as rest] => parse_options(rest, { ..options, sweep: Bool.False, samples: Bool.False, tea: Bool.True })
	["--no-tea", .. as rest] => parse_options(rest, { ..options, tea: Bool.False })
	["--only", name, .. as rest] => parse_options(rest, { ..options, only: name, samples: Bool.False })
	["--target", target, .. as rest] if ["x64mingw", "arm64mingw"].contains(target) => parse_options(rest, { ..options, target })
	["--sizes", text, .. as rest] => {
		sizes = text.split_on(",").map(|part| U64.from_str(part.trim()) ?? 0)
		if sizes.len() < 2 or sizes.contains(0) {
			Err(InvalidSizes)
		} else {
			parse_options(rest, { ..options, sizes })
		}
	}
	_ => Err(Usage)
}

## Sizes for each scenario: quick runs stay small enough for every pull
## request, large runs reach the sizes real apps hit. One process holds at
## most 10,000 USER handles, so scenarios with several windows per row stop
## below that. A data grid mounts at most 1,024 rows, a tree holds at most
## 16,384 nodes, and every image is its own window.
sizes_for : Options, Str -> List(U64)
sizes_for = |options, scenario| {
	if (!options.sizes.is_empty()) return options.sizes
	(quick, large) = match scenario {
		"breadth" => ([64, 128, 256], [1000, 2000, 4000])
		"depth" => ([8, 16, 32], [12, 24, 48, 96])
		"list" => ([100, 200, 400], [12500, 25000, 50000, 100000])
		"grid" => ([50, 100, 200], [128, 256, 512, 1024])
		"tree" => ([100, 200, 400], [2048, 4096, 8192, 16384])
		"tree-table" => ([100, 200, 400], [2048, 4096, 8192, 16384])
		"combo" => ([100, 200, 400], [2500, 5000, 10000])
		"combo-table" => ([100, 200, 400], [2500, 5000, 10000])
		"churn" => ([32, 64, 128], [300, 600, 1200, 2400])
		"rate" => ([64, 128, 256], [1000, 2000, 4000])
		"appearance" => ([32, 64, 128], [500, 1000, 2000])
		"long-text" => ([500, 1000, 2000], [10000, 20000, 40000])
		"packaged-font" => ([16, 32, 64], [250, 500, 1000])
		"mixed-script" => ([32, 64, 128], [500, 1000, 2000])
		"images" => ([16, 32, 64], [250, 500, 1000])
		"shader" => ([32, 64, 128], [500, 1000, 2000])
		"effects" => ([16, 32, 64], [250, 500, 1000])
		"windows" => ([4, 8, 16], [16, 32, 64])
		"canvas-first-frame" => ([2500, 5000, 10000], [10000, 100000, 300000])
		"canvas-pan-120-frames" => ([2500, 5000, 10000], [25000, 50000, 100000])
		"canvas-recolour" => ([500, 1000, 2000], [3000, 6000, 12000])
		"canvas-hover-sweep" => ([500, 1000, 2000], [3000, 6000, 12000])
		_ => ([16, 32, 64], [256, 512, 1024])
	}
	if (options.large) large else quick
}

## Steps whose change does not grow with the app. Any growth in their
## counters is flagged even when it is linear.
constant_steps = ["click Change one", "click Advance shader", "tick-interval 100"]

main! = |args| {
	values = args.map(OsStr.display).drop_if(|arg| arg == "--")
	match run!(values) {
		Ok(code) => if (code == 0) Ok({}) else Err(Exit(code))
		Err(problem) => {
			warn!(format_bench_error(problem))
			Err(Exit(2))
		}
	}
}

run! : List(Str) => Try(I32, BenchError)
run! = |args| {
	match args {
		["--charts", base, .. as extra] => {
			opts = chart_options(extra, { repeats: 21, only: "" }) ? |err| Options(err)
			return chart_pair!(base, opts)
		}
		_ => {}
	}
	if (args.contains("--io")) return io_bench!(args.drop_if(|arg| arg == "--io"))
	parsed = parse_options(args, defaults) ? |err| Options(err)
	# A baseline keeps the greatest count it saw, so it takes more repeats.
	options = if (parsed.update) { ..parsed, repeats: parsed.repeats.max(6) } else parsed
	match System.target!().os() {
		Windows(_) => {}
		_ => return Err(WindowsOnly)
	}
	roc = Env.var_str!("ROC_WINDOWS_ROC") ?? "roc"
	mkdir!(out_dir)?
	revision = git_revision!()
	started = Monotonic.now!()
	tea_filter = tea_specs_for(options)
	run_app_sweep = options.sweep and options.only != "tea" and !(options.only.starts_with("tea-") and !tea_filter.is_empty())
	app_only_tea = options.tea and tea_filter.is_empty() and !options.only.is_empty() and options.only != "tea"
	sweeps = if run_app_sweep {
		match sweep!(roc, options) {
			Ok(found) => found
			Err(NoMatchingScenario(name)) if options.tea and !tea_filter.is_empty() => {
				_ = name
				[]
			}
			Err(problem) => return Err(problem)
		}
	} else []
	if options.tea and !app_only_tea {
		tea_bench!(roc, options, tea_filter)?
	}
	sampled = if (options.samples) sample_examples!(roc, options)? else []
	elapsed = Monotonic.now!().since(started).to_millis()
	fits = sweeps.join_map(fit_scenario)
	baseline = read_baseline!()?
	counts = if (options.large) { regressions: [], notes: ["Large runs are not gated on counts: the baseline holds quick sizes."] } else compare(fits, baseline)
	# Handle leaks need no baseline, so they gate at every size.
	leaks = handle_leaks(sweeps)
	comparison = { ..counts, regressions: counts.regressions.concat(leaks) }
	mode = if (options.large) "large" else "quick"
	write!("${out_dir}/results.json", results_json({ revision, mode, elapsed, sweeps, fits, comparison, sampled }))?
	if options.sweep {
		write!("${out_dir}/summary.md", summary_md({ revision, mode, elapsed, sweeps, fits, comparison }))?
		say!("Wrote ${out_dir}/results.json and ${out_dir}/summary.md.")
	}
	if options.samples {
		write!("${out_dir}/examples.md", examples_md(revision, sampled))?
		say!("Wrote ${out_dir}/examples.md.")
	}
	say!("Finished in ${(elapsed // 1000).to_str()} s.")
	if options.update {
		if (options.large or !options.sweep or !options.only.is_empty() or !options.sizes.is_empty()) return Err(UpdateBaselineRequiresFullQuickSweep)
		mkdir!("bench")?
		write!(baseline_path, baseline_json(mode, fits))?
		say!("Updated ${baseline_path} from this ${mode} run. Commit it with the change that moved it.")
		# A baseline cannot accept a leak.
		for line in leaks {
			warn!("REGRESSION ${line}")
		}
		return Ok(if (leaks.is_empty()) 0 else 1)
	}
	for line in comparison.notes {
		say!(line)
	}
	if comparison.regressions.is_empty() {
		Ok(0)
	} else {
		for line in comparison.regressions {
			warn!("REGRESSION ${line}")
		}
		warn!("${comparison.regressions.len().to_str()} regressions (${leaks.len().to_str()} handle leaks). Fix them, or for counts run with --update-baseline in the commit that accepts them.")
		Ok(1)
	}
}

# ── Plans ──────────────────────────────────────────────────────────────

Step : { line : Str, column : Str, command : Str, args : List(Str) }

## `source` is the spec file the plan came from, or "" when unknown.
Plan : { mode : Str, name : Str, source : Str, setup : List(Step), steps : List(Step) }

## The CLI's plan framing (cli/main.roc `spec_encode`): NUL-terminated
## fields, then per step its line, column, field count and fields.
decode_plan : List(U8) -> Try(Plan, PlanError)
decode_plan = |bytes| {
	fields = bytes.split_on(0).map(Str.from_utf8_lossy).drop_last(1)
	match fields {
		["roc-windows-spec 1", mode, name, .. as rest] => {
			steps = decode_steps(rest, [])?
			Ok({ mode, name, source: "", setup: steps.keep_if(is_setup), steps: steps.drop_if(is_setup) })
		}
		_ => Err(NotASpecPlan)
	}
}

decode_steps : List(Str), List(Step) -> Try(List(Step), PlanError)
decode_steps = |fields, steps| match fields {
	[] => Ok(steps)
	[line, column, count, command, .. as rest] => {
		width = (U64.from_str(count) ?? 0).minus_saturated(1)
		if (rest.len() < width) return Err(TruncatedStep(line))
		decode_steps(rest.drop_first(width), steps.append({ line, column, command, args: rest.take_first(width) }))
	}
	_ => Err(TruncatedPlan)
}

encode_plan : Plan, List(Step) -> List(U8)
encode_plan = |plan, steps| {
	header = ["roc-windows-spec 1", plan.mode, plan.name]
	fields = plan.setup.concat(steps).fold(
		header,
		|out, step| out.concat([step.line, step.column, (step.args.len() + 1).to_str(), step.command]).concat(step.args),
	)
	fields.fold([], |bytes, field| bytes.concat(field.to_utf8()).append(0))
}

is_setup = |step| step.command.starts_with("setup-")

with_size : Plan, U64 -> Plan
with_size = |plan, size| {
	..plan,
	setup: plan.setup.map(
		|step| match step.args {
			["bench-size", _] if step.command == "setup-local-storage" => { ..step, args: ["bench-size", size.to_str()] }
			_ => step
		},
	),
}

scenario_name : Plan -> Str
scenario_name = |plan|
	plan.setup.find_first(|step| step.command == "setup-local-storage" and step.args.first() == Ok("bench-scenario")).map_ok(|step| step.args.last() ?? plan.name) ?? plan.name

## A short name for a step: its command and the last label of its locator.
step_label : Step -> Str
step_label = |step| {
	locator = match step.args {
		[count, .. as rest] => {
			pairs = U64.from_str(count) ?? 0
			if (pairs > 0 and rest.len() >= 2 * pairs) Ok((rest.get(2 * pairs - 1) ?? "", rest.drop_first(2 * pairs))) else Err(NoLocator)
		}
		[] => Err(NoLocator)
	}
	detail = match locator {
		Ok((label, rest)) => Str.join_with([label].concat(rest), " ")
		Err(NoLocator) => Str.join_with(step.args, " ")
	}
	short = if (detail.count_utf8_bytes() > 48) "${Str.from_utf8_lossy(detail.to_utf8().take_first(45))}..." else detail
	if (short.is_empty()) step.command else "${step.command} ${short}"
}

## Repeated labels get a counter, so each step keeps its own series.
unique_labels : List(Str) -> List(Str)
unique_labels = |labels|
	labels.map_with_index(
		|label, index| {
			seen = labels.take_first(index).keep_if(|earlier| earlier == label).len()
			if (seen == 0) label else "${label} #${(seen + 1).to_str()}"
		},
	)

# ── Running the native host ────────────────────────────────────────────

Work : List((Str, U64))

## GDI and USER handles as a step began and after it.
Handles : { gdi_before : U64, gdi_after : U64, user_before : U64, user_after : U64 }

no_handles : Handles
no_handles = { gdi_before: 0, gdi_after: 0, user_before: 0, user_after: 0 }

## One spec_steps row. `line` and `column` name the measured step in the
## plan, 0 for the mount.
Report : { elapsed_ns : U64, alloc_bytes : U64, alloc_calls : U64, line : U64, column : U64, step : Str, work : Work, spans : Work, handles : Handles, peak : U64 }

## `spans` holds each span's elapsed microseconds; see
## docs/spec-runner.adoc#work-report.
Measure : { label : Str, run_ms : U64, work : Try(Work, RunFailure), spans : Work, handles : Handles, peak : U64 }

## The `crawl` scenario (`--io`): thousands of worker jobs that wait, live,
## not in spec mode (see docs/contributing.adoc#crawl-benchmark). It runs the
## host's ignored `crawl_benchmark` test once per size and prints its
## `crawl-result` line. Local only: it measures this machine.
IoOptions : { sizes : List(U64), wait : Str, hold_ms : U64 }

parse_io : List(Str), IoOptions -> Try(IoOptions, IoOptionError)
parse_io = |args, options| match args {
	[] => Ok(options)
	["--sizes", text, .. as rest] => {
		sizes = text.split_on(",").map(|part| U64.from_str(part.trim()) ?? 0)
		if (sizes.is_empty() or sizes.contains(0)) Err(InvalidSizes) else parse_io(rest, { ..options, sizes })
	}
	["--wait", wait, .. as rest] if ["sleep", "block", "socket"].contains(wait) => parse_io(rest, { ..options, wait })
	["--hold", text, .. as rest] => match U64.from_str(text) {
		Ok(ms) if ms > 0 => parse_io(rest, { ..options, hold_ms: ms })
		_ => Err(InvalidHold)
	}
	_ => Err(Usage)
}

io_bench! = |args| {
	options = parse_io(args, { sizes: [100, 300, 1000, 3000, 10000], wait: "sleep", hold_ms: 10000 }) ? |err| IoOptions(err)
	for size in options.sizes {
		output = command("cargo", ["test", "--manifest-path", "host/Cargo.toml", "--release", "--lib", "crawl_benchmark", "--", "--ignored", "--nocapture"])
			.env(OsStr.from_str("CRAWL_N"), OsStr.from_str(size.to_str()))
			.env(OsStr.from_str("CRAWL_WAIT"), OsStr.from_str(options.wait))
			.env(OsStr.from_str("CRAWL_HOLD_MS"), OsStr.from_str(options.hold_ms.to_str()))
			.stdout(Capture)
			.stderr(Capture)
			.timeout(Duration.seconds(900))
			.output_limit(MaxBytes(4_000_000))
			.run!() ? |error| CrawlRunFailed({ size, detail: Str.inspect(error) })
		text = Str.from_utf8_lossy(output.stdout_bytes)
		match text.split_on("\n").find_first(|line| line.starts_with("crawl-result ")) {
			Ok(line) => say!(line)
			Err(_) => return Err(CrawlNoResult({ size, stderr_line: first_line(Str.from_utf8_lossy(output.stderr_bytes)) }))
		}
	}
	Ok(0)
}

## Build the scenario executable and write its plans with the CLI itself.
stage! = |roc, dir, target| {
	# Benchmarks measure the optimized build that apps ship with.
	cmd = command(roc, ["../../cli/main.roc", "--", "test", "--stage-native", "--skip-expects", "--profile", "speed", "--target", target])
		.cwd(Path.utf8(dir))
		.env(OsStr.from_str("ROC_WINDOWS_ROC"), OsStr.from_str(roc))
		.stdout(Capture)
		.stderr(Capture)
		.output_limit(MaxBytes(4_000_000))
	outcome = cmd.run!() ? |error| StageRunFailed({ dir, detail: Str.inspect(error) })
	if (outcome.status != Exited(0)) return Err(StageFailed({ dir, output: "${Str.from_utf8_lossy(outcome.stderr_bytes)}${Str.from_utf8_lossy(outcome.stdout_bytes)}" }))
	name = Path.utf8(dir).filename().map_ok(Path.display) ?? dir
	exe = Path.absolute!(Path.utf8("${dir}/build/spec-executables/${target}/${name}.exe")) ? |error| ResolvePathFailed({ context: dir, detail: Str.inspect(error) })
	Ok(exe)
}

read_plans! = |dir| {
	if (!(Path.is_dir!(Path.utf8(dir)) ?? Bool.False)) return Ok([])
	files = Path.list!(Path.utf8(dir)) ? |error| ListPlansFailed({ dir, detail: Str.inspect(error) })
	var $plans = []
	for file in files.map(Path.display).keep_if(|name| name.ends_with(".plan")).sort_with(compare_text) {
		bytes = Path.read_bytes!(Path.utf8(file)) ? |error| ReadFileFailed({ path: file, detail: Str.inspect(error) })
		plan = decode_plan(bytes) ? |error| DecodePlanFailed({ file, error })
		source = (Path.utf8(file).filename().map_ok(Path.display) ?? file).drop_suffix(".plan")
		$plans = $plans.append({ ..plan, source })
	}
	Ok($plans)
}

## Run the plan's setup and `steps` once in a fresh workspace. With
## ROC_HOST_OBSERVE set, the host records the work of the step before every
## `expect-work` step as a spec_steps row in observatory.db there. Only the
## summary detail level is needed, which keeps recording out of the spans.
run_plan! = |exe, app_dir, plan, steps| {
	work_dir = "${out_dir}/run"
	Path.delete_all!(Path.utf8(work_dir)) ?? {}
	mkdir!(work_dir)?
	workspace = Path.absolute!(Path.utf8(work_dir)) ? |error| ResolvePathFailed({ context: "", detail: Str.inspect(error) })
	plan_file = workspace.join("plan.bin")
	capture = workspace.join("observatory.db")
	write_bytes!(plan_file, encode_plan(plan, steps))?
	started = Monotonic.now!()
	result = Cmd.new(exe.to_os_str())
		.cwd(Path.utf8(app_dir))
		.env(OsStr.from_str("ROC_WINDOWS_SPEC"), plan_file.to_os_str())
		.env(OsStr.from_str("ROC_WINDOWS_SPEC_OUT"), workspace.to_os_str())
		.env(OsStr.from_str("ROC_WINDOWS_SPEC_FILE"), OsStr.from_str(if (plan.source.is_empty()) plan.name else plan.source))
		.env(OsStr.from_str("ROC_WINDOWS_SPEC_RECORD"), OsStr.from_str(""))
		.env(OsStr.from_str("ROC_WINDOWS_SPEC_VERIFY"), OsStr.from_str(""))
		.env(OsStr.from_str("ROC_HOST_OBSERVE"), capture.to_os_str())
		.env(OsStr.from_str("ROC_HOST_OBSERVE_DETAIL"), OsStr.from_str("summary"))
		.stdin(Null)
		.stdout(Capture)
		.stderr(Capture)
		.timeout(Duration.seconds(1800))
		.output_limit(MaxBytes(1_000_000))
		.run!()
	ms = Monotonic.now!().since(started).to_millis()
	outcome : Try({}, RunFailure)
	outcome = match result {
		Ok(output) if Str.from_utf8_lossy(output.stdout_bytes).contains("roc-windows-spec 1 done") => Ok({})
		Ok(output) => Err(SpecFailed(first_line(Str.from_utf8_lossy(output.stderr_bytes))))
		Err(error) => Err(RunIncomplete(Str.inspect(error)))
	}
	reports = if (Path.is_file!(capture) ?? Bool.False) read_steps!(capture)? else []
	Ok({ ms, outcome, reports })
}

## One spec_steps row as text: work and spans are `name=count` lists, with
## span times in whole microseconds; see docs/spec-runner.adoc#work-report.
StepRow : { elapsed_ns : Str, alloc_bytes : Str, alloc_calls : Str, line : Str, col : Str, step : Str, gdi_before : Str, gdi_after : Str, user_before : Str, user_after : Str, peak : Str, work : Str, spans_us : Str }

## Read a capture's spec_steps, one row per measured step.
read_steps! = |capture| {
	db = Sqlite.open!(capture, { mode: ReadOnly }) ? |error| SqliteOpenFailed({ path: capture.display(), detail: Str.inspect(error) })
	text = |name| Sqlite.Decoder.str(name)
	decoder = {
		elapsed_ns: text("elapsed_ns"),
		alloc_bytes: text("alloc_bytes"),
		alloc_calls: text("alloc_calls"),
		line: text("line"),
		col: text("col"),
		step: text("step"),
		gdi_before: text("gdi_before"),
		gdi_after: text("gdi_after"),
		user_before: text("user_before"),
		user_after: text("user_after"),
		peak: text("peak"),
		work: text("work"),
		spans_us: text("spans_us"),
	}.Sqlite.Decoder
	rows = db.query_all!(steps_query, decoder) ? |error| SqliteQueryFailed({ path: capture.display(), detail: Str.inspect(error) })
	Ok(rows.map(read_step))
}

## Span times come back in whole microseconds.
steps_query : Sqlite.Query
steps_query =
	\\SELECT CAST(s.end_ns - s.start_ns AS TEXT) AS elapsed_ns, CAST(s.line AS TEXT) AS line, CAST(s."column" AS TEXT) AS col, s.step AS step,
	\\    CAST(COALESCE((SELECT SUM(t.alloc_bytes) FROM turns t WHERE t.start_ns >= s.start_ns AND t.end_ns <= s.end_ns),0) AS TEXT) AS alloc_bytes,
	\\    CAST(COALESCE((SELECT SUM(t.alloc_calls) FROM turns t WHERE t.start_ns >= s.start_ns AND t.end_ns <= s.end_ns),0) AS TEXT) AS alloc_calls,
	\\    CAST(s.gdi_before AS TEXT) AS gdi_before, CAST(s.gdi_after AS TEXT) AS gdi_after,
	\\    CAST(s.user_before AS TEXT) AS user_before, CAST(s.user_after AS TEXT) AS user_after,
	\\    CAST(s.peak_working_set AS TEXT) AS peak,
	\\    COALESCE((SELECT group_concat(w.op || '=' || w.count, ' ') FROM spec_step_work AS w WHERE w.step_id = s.id AND w.count > 0), '') AS work,
	\\    COALESCE((SELECT group_concat(p.span || '=' || (p.total_ns / 1000), ' ') FROM spec_step_spans AS p WHERE p.step_id = s.id), '') AS spans_us
	\\FROM spec_steps AS s ORDER BY s.id

read_step : StepRow -> Report
read_step = |row| {
	num = |text| U64.from_str(text) ?? 0
	{
		elapsed_ns: num(row.elapsed_ns),
		alloc_bytes: num(row.alloc_bytes),
		alloc_calls: num(row.alloc_calls),
		line: num(row.line),
		column: num(row.col),
		step: row.step,
		work: read_work(row.work).drop_if(|(_, count)| count == 0),
		spans: read_work(row.spans_us),
		handles: { gdi_before: num(row.gdi_before), gdi_after: num(row.gdi_after), user_before: num(row.user_before), user_after: num(row.user_after) },
		peak: num(row.peak),
	}
}

## `set-window-pos=3 sync-visit=40`, or empty.
read_work : Str -> Work
read_work = |line|
	line.split_on(" ").keep_oks(
		|pair| match pair.split_on("=") {
			[name, value] => U64.from_str(value).map_ok(|count| (name, count))
			_ => Err(NotACounter)
		},
	)

first_line = |text| {
	line = (text.trim().split_on("\n").first() ?? "").trim()
	if (line.is_empty()) "the run ended without completing" else line.drop_prefix("roc-native-windows: ")
}

## A passing work check: it records the work of the step before it.
probe : Step
probe = { line: "1", column: "1", command: "expect-work", args: ["sync-visit", ">=", "0"] }

## Measure the mount and each step `measured` accepts in one run, with a
## probe at the start and after each of those steps. A step just before
## `await-work` shares its probe with the wait, so work that finishes on a
## worker counts once whichever side of the wait it lands. A step just
## before `expect-exit` keeps no probe, because the exit must follow it.
## Each report names the step it measured, so a report lands on its step
## even when an earlier one is missing.
measure_plan! = |exe, app_dir, plan, steps, measured| {
	labels = unique_labels(steps.map(step_label))
	indexed = steps.map_with_index(|step, index| (step, index))
	next = |index| (steps.get(index + 1) ?? probe).command
	probed = |index, step| measured(step) and next(index) != "expect-exit" and next(index) != "await-work"
	with_probes = indexed.fold([probe], |out, (step, index)| if (probed(index, step)) out.append(step).append(probe) else out.append(step))
	# A wait that closes a measured step reports under that step's name.
	label_at = |index, step|
		if step.command == "await-work" and index > 0 and measured(steps.get(index - 1) ?? probe) {
			labels.get(index - 1) ?? step.command
		} else {
			labels.get(index) ?? step.command
		}
	names = ["mount"].concat(indexed.keep_oks(|(step, index)| if (probed(index, step)) Ok(label_at(index, step)) else Err(Skipped)))
	run = run_plan!(exe, app_dir, plan, with_probes)?
	failure = match run.outcome {
		Ok({}) => StepDidNotReport
		Err(problem) => problem
	}
	label_of = |report|
		if report.line == 0 {
			"mount"
		} else {
			match indexed.find_first(|(step, _)| step.line == report.line.to_str() and step.column == report.column.to_str() and step.command == report.step) {
				Ok((step, index)) => label_at(index, step)
				Err(_) => ""
			}
		}
	labelled = run.reports.map(|report| (label_of(report), report))
	Ok(
		names.map(
			|label| match labelled.find_first(|(name, _)| name == label) {
				Ok((_, report)) => { label, run_ms: run.ms, work: Ok(report.work), spans: report.spans, handles: report.handles, peak: report.peak }
				Err(_) => { label, run_ms: run.ms, work: Err(failure), spans: [], handles: no_handles, peak: 0 }
			},
		),
	)
}

# ── Paired chart timings ────────────────────────────────────────────────

## Compare already staged speed builds. Both binaries receive the same
## current plan. New controlled overlays can run on the current build alone.
chart_cases : List((Str, U64))
chart_cases = [
	("chart-100k-line-zoom-x", 100_000),
	("chart-100k-scatter", 100_000),
	("chart-crosshair-sweep", 60),
	("chart-crosshair-step", 60),
	("chart-brush-drag", 100_000),
	("chart-theme-flip", 6),
	("chart-export-png-2x", 10_000),
	("chart-selection", 500),
]

## Keep semantic assertions, such as a successful PNG. Replace the original
## size-specific work limits with a ledger probe after each action.
chart_steps : Plan -> List(Step)
chart_steps = |plan| {
	commands = plan.steps.drop_if(|step| step.command == "expect-work")
	var $steps = [probe]
	var $i = 0.U64
	for step in commands {
		$i = $i + 1
		$steps = $steps.append(step)
		if !step.command.starts_with("expect-") and (commands.get($i) ?? probe).command != "await-work" {
			$steps = $steps.append(probe)
		}
	}
	$steps
}

ChartData : { median : U64, p95 : U64, peak : U64 }

## Calculate nearest ranks on ledger nanoseconds per action. Spans can
## contain other spans, so adding their durations would count work twice.
chart_data : List(Report) -> ChartData
chart_data = |observed| {
	ordered = observed.map(|r| r.elapsed_ns).sort_with(compare_u64)
	n = ordered.len()
	{ median: ordered.get(n.minus_saturated(1) // 2) ?? 0, p95: ordered.get(n.minus_saturated(n // 20 + 1)) ?? 0, peak: observed.fold(0, |m, r| m.max(r.peak)) }
}

chart_delta : U64, U64 -> Str
chart_delta = |before, after| if before == 0 {
	"n/a"
} else {
	"${hundredths(100.0 * (after.to_f64() / before.to_f64() - 1.0))}%"
}

chart_report : Str, Str, List(Report), List(Report) -> Str
chart_report = |scenario, action, baseline, current| {
	old = chart_data(baseline)
	new = chart_data(current)
	value = |v| if (v == 0) "n/a" else (v // 1000).to_str()
	"| ${scenario} | ${md(action)} | ${value(old.median)} | ${value(new.median)} | ${chart_delta(old.median, new.median)} | ${value(old.p95)} | ${value(new.p95)} | ${chart_delta(old.p95, new.p95)} | ${(new.peak // 1024).to_str()} |"
}

ChartOptions : { repeats : U64, only : Str }

chart_options : List(Str), ChartOptions -> Try(ChartOptions, OptionError)
chart_options = |args, opts| match args {
	[] => Ok(opts)
	["--repeat", raw, .. as tail] => match U64.from_str(raw) {
		Ok(repeats) if repeats > 0 => chart_options(tail, { ..opts, repeats })
		_ => Err(InvalidRepeat)
	}
	["--only", name, .. as tail] => chart_options(tail, { ..opts, only: name })
	_ => Err(Usage)
}

chart_pair! = |baseline_dir, { repeats, only }| {
	match System.target!().os() {
		Windows(_) => {}
		_ => return Err(WindowsOnly)
	}
	selected = chart_cases.keep_if(|(name, _)| only.is_empty() or name == only)
	if selected.is_empty() {
		return Err(NoMatchingScenario(only))
	}
	mkdir!(out_dir)?
	stage = "build/spec-executables/x64mingw"
	app_dir = "bench/app"
	old_dir = "${baseline_dir}/bench/app"
	plans = read_plans!("${app_dir}/${stage}/plans")?
	baseline_plans = read_plans!("${old_dir}/${stage}/plans")?
	exe = |root| Path.utf8("${root}/${stage}/app.exe")
	before = Path.absolute!(exe(old_dir)) ? |error| ResolvePathFailed({ context: old_dir, detail: Str.inspect(error) })
	after = Path.absolute!(exe(app_dir)) ? |error| ResolvePathFailed({ context: app_dir, detail: Str.inspect(error) })
	var $csv = ["scenario,size,side,run,line,action,elapsed_ns,turn_us,paint_us,sync_us,buffer_prepares,geometry_prepares,peak_bytes,turn_alloc_bytes,turn_alloc_calls"]
	var $summary = ["# Chart timings", "", "${repeats.to_str()} runs per build after two warmups. All times in microseconds. Peak is process working set in KiB.", "", "| Scenario | Step | Base median | Median | Change | Base p95 | p95 | Change | Peak |", "| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"]
	for (name, size) in selected {
		plan = plans.find_first(|p| scenario_name(p) == name) ? |_| NoMatchingScenario(name)
		paired = baseline_plans.any(|p| scenario_name(p) == name)
		if !paired and name != "chart-selection" and name != "chart-crosshair-step" {
			return Err(NoMatchingScenario(name))
		}
		say!("+ ${name} n=${size.to_str()}")
		steps = chart_steps(plan)
		measured = steps.count_if(|step| step.command == "expect-work")
		var $old = []
		var $new = []
		for trial in (0.U64).until(repeats.plus_saturated(2)) {
			# Alternate order to avoid consistently giving one side a warm cache.
			order = if !paired {
				[Current]
			} else if trial % 2 == 0 {
				[Base, Current]
			} else {
				[Current, Base]
			}
			for side in order {
				(binary, dir, tag) = if (side == Base) (before, old_dir, "base") else (after, app_dir, "current")
				run = run_plan!(binary, dir, with_size(plan, size), steps)?
				match run.outcome {
					Err(err) => return Err(StageFailed({ dir, output: "${name} ${format_run_failure(err)}" }))
					Ok(_) => {}
				}
				if run.reports.len() != measured {
					return Err(StageFailed({ dir, output: "Missing ledger entry for ${name}" }))
				}
				if trial >= 2 {
					for r in run.reports {
						identity = "${name},${size.to_str()},${tag},${(trial - 1).to_str()},${r.line.to_str()},${r.step}"
						counters = [r.elapsed_ns, count_in(r.spans, "turn"), count_in(r.spans, "paint"), count_in(r.spans, "sync"), count_in(r.work, "buffer-prepare"), count_in(r.work, "geometry-prepare"), r.peak, r.alloc_bytes, r.alloc_calls]
						$csv = $csv.append("${identity},${Str.join_with(counters.map(U64.to_str), ",")}")
					}
					if side == Base {
						$old = $old.concat(run.reports)
					} else {
						$new = $new.concat(run.reports)
					}
				}
			}
		}
		for step in $new.take_first(measured) {
			if step.step != "await-work" {
				same = |r| r.line == step.line and r.column == step.column and r.step == step.step
				previous = $old.keep_if(same)
				current = $new.keep_if(same)
				if (paired and previous.len() != repeats) or current.len() != repeats {
					return Err(StageFailed({ dir: app_dir, output: "Unmatched step for ${name}" }))
				}
				label = if (step.line == 0) "mount" else "${step.step} (L${step.line.to_str()})"
				$summary = $summary.append(chart_report(name, label, previous, current))
			}
		}
		write!("${out_dir}/charts.csv", Str.join_with($csv, "\n"))?
		write!("${out_dir}/charts.md", Str.join_with($summary, "\n"))?
	}
	say!("Wrote ${out_dir}/charts.csv and ${out_dir}/charts.md.")
	Ok(0)
}

# ── Sweeps ─────────────────────────────────────────────────────────────

## `steps` holds the least count of each counter over the repeats and
## `highs` the greatest.
Point : { size : U64, steps : List(Measure), highs : List(Measure) }

Sweep : { scenario : Str, points : List(Point) }

sweep! = |roc, options| {
	say!("+ stage bench/app")
	exe = stage!(roc, "bench/app", options.target)?
	plans = read_plans!("bench/app/build/spec-executables/${options.target}/plans")?
	selected = plans.keep_if(|plan| options.only.is_empty() or scenario_name(plan) == options.only)
	if (selected.is_empty()) return Err(NoMatchingScenario(options.only))
	var $sweeps = []
	for plan in selected {
		name = scenario_name(plan)
		# Assertions are written for the template's size, so sweeps drop them.
		steps = plan.steps.drop_if(|step| step.command.starts_with("expect-"))
		var $points = []
		var $stopped = Bool.False
		for size in sizes_for(options, name) {
			if !$stopped {
				var $runs = []
				for _ in (0.U64).until(options.repeats) {
					$runs = $runs.append(measure_plan!(exe, "bench/app", with_size(plan, size), steps, |_| Bool.True)?)
				}
				measures = combine($runs, U64.min)
				failure = measures.find_first(|m| m.work.is_err())
				line = match failure {
					Ok(m) => "FAILED at ${m.label}: ${problem_of(m.work)}"
					Err(_) => "ok"
				}
				run_ms = measures.first().map_ok(|m| m.run_ms) ?? 0
				say!("  ${name} n=${size.to_str()}: run ${run_ms.to_str()} ms, ${line}")
				$points = $points.append({ size, steps: measures, highs: combine($runs, U64.max) })
				$stopped = failure.is_ok()
			}
		}
		$sweeps = $sweeps.append({ scenario: name, points: $points })
	}
	Ok($sweeps)
}

tea_specs : List(Str)
tea_specs = ["keyed", "lazy", "depth", "island"]

tea_specs_for : Options -> List(Str)
tea_specs_for = |options|
	if options.only.is_empty() or options.only == "tea" {
		[]
	} else if tea_specs.contains(options.only) {
		[options.only]
	} else if options.only.starts_with("tea-") and tea_specs.contains(options.only.drop_prefix("tea-")) {
		[options.only.drop_prefix("tea-")]
	} else {
		[]
	}

## Build and run `bench/tea` specs in `speed` profile with Observatory capture
## and `growth.sql` growth verification via `cli/main.roc`.
tea_bench! : Str, Options, List(Str) => Try({}, BenchError)
tea_bench! = |roc, options, specs| {
	say!("+ run bench/tea (Observatory + growth.sql)")
	args = ["../../cli/main.roc", "--", "test", "--skip-expects", "--observe", "--profile", "speed", "--target", options.target].concat(specs)
	outcome = command(roc, args)
		.cwd(Path.utf8("bench/tea"))
		.env(OsStr.from_str("ROC_WINDOWS_ROC"), OsStr.from_str(roc))
		.stdout(Capture)
		.stderr(Capture)
		.timeout(Duration.seconds(1800))
		.output_limit(MaxBytes(4_000_000))
		.run!() ? |error| StageRunFailed({ dir: "bench/tea", detail: Str.inspect(error) })
	stdout = Str.from_utf8_lossy(outcome.stdout_bytes)
	stderr = Str.from_utf8_lossy(outcome.stderr_bytes)
	if !stdout.trim().is_empty() {
		say!(stdout.trim_end())
	}
	if outcome.status != Exited(0) {
		return Err(TeaBenchFailed({ output: "${stderr}${stdout}" }))
	}
	Ok({})
}

## Per step and counter, the least or greatest count over repeated runs.
## Work that depends on when a worker finishes varies between runs, so the
## gate compares this run's least count with the baseline's greatest.
## Span times keep the fastest run, which has the least noise, and handle
## counts the first run's.
combine : List(List(Measure)), (U64, U64 -> U64) -> List(Measure)
combine = |runs, pick| {
	first = runs.first() ?? []
	first.map_with_index(
		|m, index| {
			others = runs.drop_first(1).keep_oks(|run| run.get(index))
			names = others.fold((m.work ?? []).map(|(name, _)| name), |all, other| (other.work ?? []).fold(all, |seen, (name, _)| if (seen.contains(name)) seen else seen.append(name)))
			work = m.work.map_ok(|_| names.map(|name| (name, others.fold(counter_of(m, name), |kept, other| if (other.work.is_ok()) pick(kept, counter_of(other, name)) else kept))))
			spans = m.spans.map(|(name, us)| (name, others.fold(us, |low, other| if (other.work.is_ok()) low.min(count_in(other.spans, name)) else low)))
			{ ..m, work, spans, run_ms: others.fold(m.run_ms, |low, other| low.min(other.run_ms)) }
		},
	)
}

# ── Growth fits ────────────────────────────────────────────────────────

Fit : {
	scenario : Str,
	step : Str,
	counter : Str,
	sizes : List(U64),
	counts : List(U64),
	highs : List(U64),
	slope : F64,
	flag : Str,
}

counter_of : Measure, Str -> U64
counter_of = |m, name| match m.work {
	Ok(work) => work.find_first(|(counter, _)| counter == name).map_ok(|(_, count)| count) ?? 0
	Err(_) => 0
}

fit_scenario : Sweep -> List(Fit)
fit_scenario = |sweep| {
	labels = (sweep.points.first() ?? { size: 0, steps: [], highs: [] }).steps.map(|m| m.label)
	labels.join_map(
		|label| {
			# Only sizes where this step produced a report count.
			series = sweep.points.keep_oks(
				|point| match point.steps.find_first(|m| m.label == label) {
					Ok(m) if m.work.is_ok() => Ok((point.size, m, point.highs.find_first(|high| high.label == label) ?? m))
					_ => Err(Missing)
				},
			)
			names = series.fold([], |all, (_, _, m)| (m.work ?? []).fold(all, |seen, (name, _)| if (seen.contains(name)) seen else seen.append(name)))
			if (series.len() < 2) return []
			names.map(
				|name| {
					sizes = series.map(|(size, _, _)| size)
					counts = series.map(|(_, m, _)| counter_of(m, name))
					highs = series.map(|(_, _, m)| counter_of(m, name))
					s = slope(sizes, counts)
					{ scenario: sweep.scenario, step: label, counter: name, sizes, counts, highs, slope: s, flag: flag_for(label, name, s) }
				},
			)
		},
	)
}

## Pump ticks count timed polls, so their growth says more about the
## machine's scheduling than the host and is never flagged.
flag_for : Str, Str, F64 -> Str
flag_for = |label, counter, s|
	if counter == "pump-tick" {
		""
	} else if s > 1.15 {
		"superlinear"
	} else if s > 0.15 and constant_steps.any(|step| label.starts_with(step)) {
		"nonconstant"
	} else {
		""
	}

## The least-squares slope of log(count + 1) against log(size). Counts that
## do not move give exactly zero.
slope : List(U64), List(U64) -> F64
slope = |sizes, counts| {
	if (counts.all(|count| count == (counts.first() ?? 0))) return 0
	xs = sizes.map(|size| ln(U64.to_f64(size)))
	ys = counts.map(|count| ln(U64.to_f64(count) + 1))
	n = U64.to_f64(xs.len())
	mx = xs.fold(0, |sum, x| sum + x) / n
	my = ys.fold(0, |sum, y| sum + y) / n
	pairs = xs.map_with_index(|x, index| (x - mx, (ys.get(index) ?? my) - my))
	num = pairs.fold(0, |sum, (dx, dy)| sum + dx * dy)
	den = pairs.fold(0, |sum, (dx, _)| sum + dx * dx)
	if (den == 0) 0 else num / den
}

## Natural log for positive values: halve into [1, 2), then sum the atanh series.
ln : F64 -> F64
ln = |x| {
	if (x <= 0) return 0
	var $m = x
	var $k = 0.F64
	while $m >= 2 {
		$m = $m / 2
		$k = $k + 1
	}
	while $m < 1 {
		$m = $m * 2
		$k = $k - 1
	}
	t = ($m - 1) / ($m + 1)
	var $term = t
	var $sum = 0.F64
	var $odd = 1.F64
	while $odd < 60 {
		$sum = $sum + $term / $odd
		$term = $term * t * t
		$odd = $odd + 2
	}
	2 * $sum + $k * 0.6931471805599453
}

## The nearest whole growth order, for gating: 0 constant, 1 linear, 2 quadratic.
order : F64 -> U64
order = |s| (s + 0.5).floor_to_u64_try() ?? 0

hundredths : F64 -> Str
hundredths = |value| {
	scaled = ((if (value < 0) -value else value) * 100 + 0.5).floor_to_u64_try() ?? 0
	part = scaled % 100
	sign = if (value < 0 and scaled > 0) "-" else ""
	"${sign}${(scaled // 100).to_str()}.${if (part < 10) "0" else ""}${part.to_str()}"
}

order_name : F64 -> Str
order_name = |s| "~n^${order(s).to_str()}"

# ── Baseline ───────────────────────────────────────────────────────────

Baseline : List({ scenario : Str, step : Str, counter : Str, sizes : List(U64), counts : List(U64), highs : List(U64), slope : F64 })

## One fit per line, so a diff of the baseline reads as a list of changes.
baseline_json : Str, List(Fit) -> Str
baseline_json = |mode, fits| {
	lines = fits.map(
		|fit| "    {${json_field("scenario", json_str(fit.scenario))}, ${json_field("step", json_str(fit.step))}, ${json_field("counter", json_str(fit.counter))}, ${json_field("sizes", json_nums(fit.sizes))}, ${json_field("counts", json_nums(fit.counts))}, ${json_field("highs", json_nums(fit.highs))}, ${json_field("slope", hundredths(fit.slope))}, ${json_field("flag", json_str(fit.flag))}}",
	)
	"{\n  \"mode\": ${json_str(mode)},\n  \"fits\": [\n${Str.join_with(lines, ",\n")}\n  ]\n}\n"
}

read_baseline! = || {
	if (!(Path.is_file!(Path.utf8(baseline_path)) ?? Bool.False)) return Ok([])
	text = Path.read_utf8!(Path.utf8(baseline_path)) ? |error| ReadFileFailed({ path: baseline_path, detail: Str.inspect(error) })
	Ok(parse_baseline(text))
}

parse_baseline : Str -> Baseline
parse_baseline = |text|
	text.split_on("\n").keep_oks(
		|line| {
			scenario = json_text(line, "scenario")?
			Ok({
				scenario,
				step: json_text(line, "step")?,
				counter: json_text(line, "counter")?,
				sizes: json_list(line, "sizes"),
				counts: json_list(line, "counts"),
				highs: json_list(line, "highs"),
				slope: F64.from_str(json_raw(line, "slope") ?? "0") ?? 0,
			})
		},
	)

## Read a field written by baseline_json. Names and labels hold no quotes.
json_raw : Str, Str -> Try(Str, [Missing])
json_raw = |line, name| match line.split_on("\"${name}\": ") {
	[_, rest, ..] => Ok((rest.split_on(",").first() ?? "").split_on("}").first() ?? "")
	_ => Err(Missing)
}

json_text : Str, Str -> Try(Str, [Missing])
json_text = |line, name| match line.split_on("\"${name}\": \"") {
	[_, rest, ..] => Ok(rest.split_on("\"").first() ?? "")
	_ => Err(Missing)
}

json_list : Str, Str -> List(U64)
json_list = |line, name| match line.split_on("\"${name}\": [") {
	[_, rest, ..] => (rest.split_on("]").first() ?? "").split_on(",").keep_oks(|part| U64.from_str(part.trim()))
	_ => []
}

Comparison : { regressions : List(Str), notes : List(Str) }

## Counts and growth orders gate; timings and pump ticks, which count
## timed polls, never do. A count may rise by 10%
## plus two before it counts as a regression, which absorbs pump ticks that
## depend on scheduling.
compare : List(Fit), Baseline -> Comparison
compare = |fits, baseline| {
	if (baseline.is_empty()) return { regressions: [], notes: ["No ${baseline_path} yet: run with --update-baseline to record one."] }
	known = |scenario, step| baseline.any(|entry| entry.scenario == scenario and entry.step == step)
	# A counter the baseline has never seen is new to the host. It gates
	# from the --update-baseline that records it, so an older baseline
	# still passes.
	recorded = baseline.fold([], |seen, entry| if (seen.contains(entry.counter)) seen else seen.append(entry.counter))
	fresh = fits.fold([], |seen, fit| if (recorded.contains(fit.counter) or seen.contains(fit.counter)) seen else seen.append(fit.counter))
	start = { regressions: [], notes: fresh.map(|counter| "NEW COUNTER ${counter}: not in ${baseline_path} yet, so not gated") }
	fits.fold(
		start,
		|acc, fit| {
			if (fit.counter == "pump-tick") return acc
			name = "${fit.scenario} / ${fit.step} / ${fit.counter}"
			match baseline.find_first(|entry| entry.scenario == fit.scenario and entry.step == fit.step and entry.counter == fit.counter) {
				Ok(entry) => {
					rising = fit.sizes.map_with_index(|size, index| (size, fit.counts.get(index) ?? 0)).keep_oks(
						|(size, count)| {
							before = if (entry.sizes.contains(size)) entry.highs.get(index_of(entry.sizes, size)) ?? (entry.counts.get(index_of(entry.sizes, size)) ?? count) else count
							if (count > before + before // 10 + 2) Ok("${count.to_str()} at n=${size.to_str()} (was ${before.to_str()})") else Err(Fine)
						},
					)
					steeper = entry.sizes == fit.sizes and order(fit.slope) > order(entry.slope)
					problems = rising.concat(if (steeper) ["growth ${order_name(fit.slope)} (slope ${hundredths(fit.slope)}, was ${hundredths(entry.slope)})"] else [])
					better = entry.sizes == fit.sizes and order(fit.slope) < order(entry.slope)
					{
						regressions: if (problems.is_empty()) acc.regressions else acc.regressions.append("${name}: ${Str.join_with(problems, ", ")}"),
						notes: if (better) acc.notes.append("IMPROVED ${name}: growth ${order_name(fit.slope)} (was ${order_name(entry.slope)})") else acc.notes,
					}
				}
				Err(_) if known(fit.scenario, fit.step) and recorded.contains(fit.counter) and fit.counts.any(|count| count > 2) =>
					{ ..acc, regressions: acc.regressions.append("${name}: new work ${json_nums(fit.counts)} at ${json_nums(fit.sizes)}") }
				Err(_) => acc
			}
		},
	)
}

## Steps that return the UI to the state before an earlier step, as
## (scenario, first step, last step). The handles after the last must
## match the handles before the first.
round_trips = [("churn", "click Toggle", "click Toggle #2"), ("appearance", "click Switch appearance", "click Switch appearance #2"), ("canvas-first-frame", "click Toggle", "click Toggle #2")]

## Steps that change only text and values, so they create no windows and
## keep no new GDI objects.
steady_steps = ["click Change one", "click Change all", "tick-interval"]

## Handle counts may drift this far, for a caret or a tooltip.
handle_slack : U64 -> U64
handle_slack = |before| 2 + before // 100

## A handle count that does not come back: a USER window or a GDI object
## that a round trip or a steady step leaves behind. Gated at every size.
handle_leaks : List(Sweep) -> List(Str)
handle_leaks = |sweeps|
	sweeps.join_map(
		|sweep| sweep.points.join_map(
			|point| {
				find = |label| point.steps.find_first(|m| m.label == label and m.work.is_ok())
				trips = round_trips.keep_if(|(scenario, _, _)| scenario == sweep.scenario).keep_oks(
					|(_, from, to)| match (find(from), find(to)) {
						(Ok(first), Ok(last)) => Ok(("${from} .. ${to}", { gdi_before: first.handles.gdi_before, gdi_after: last.handles.gdi_after, user_before: first.handles.user_before, user_after: last.handles.user_after }))
						_ => Err(Missing)
					},
				)
				steady = point.steps.keep_if(|m| m.work.is_ok() and steady_steps.any(|step| m.label.starts_with(step))).map(|m| (m.label, m.handles))
				trips.concat(steady).keep_oks(
					|(label, h)| {
						problems = [("GDI", h.gdi_before, h.gdi_after), ("USER", h.user_before, h.user_after)].keep_if(|(_, before, after)| distance(before, after) > handle_slack(before)).map(|(kind, before, after)| "${kind} ${before.to_str()} -> ${after.to_str()}")
						if (problems.is_empty()) Err(Fine) else Ok("${sweep.scenario} / ${label} n=${point.size.to_str()}: handles leak: ${Str.join_with(problems, ", ")}")
					},
				)
			},
		),
	)

distance : U64, U64 -> U64
distance = |a, b| if (a > b) a - b else b - a

signed : U64, U64 -> Str
signed = |before, after| if (after >= before) "+${(after - before).to_str()}" else "-${(before - after).to_str()}"

index_of : List(U64), U64 -> U64
index_of = |list, value| list.map_with_index(|item, index| (item, index)).find_first(|(item, _)| item == value).map_ok(|(_, index)| index) ?? 0

# ── Example samples ────────────────────────────────────────────────────

Sample : { example : Str, spec : Str, mode : Str, steps : List(Measure) }

## Run every example's tests and demos once and record each step's work.
## Demos run without their `wait` pauses, which only pace a recording, and
## the specs' own `expect-work` budgets give way to the probes.
sample_examples! = |roc, options| {
	var $samples = []
	for (example, dir) in examples {
		say!("+ stage ${dir}")
		exe = stage!(roc, dir, options.target)?
		staged = "${dir}/build/spec-executables/${options.target}"
		plans = read_plans!("${staged}/plans")?.concat(read_plans!("${staged}/demo-plans")?)
		for plan in plans {
			steps = plan.steps.drop_if(|step| step.command == "expect-work" or (plan.mode == "demo" and step.command == "wait"))
			measures = measure_plan!(exe, dir, plan, steps, |step| !step.command.starts_with("expect-"))?
			failed = measures.keep_if(|m| m.work.is_err()).len()
			say!("  ${example}: ${plan.name}: ${measures.len().to_str()} steps${if (failed > 0) ", stopped at a failure" else ""}")
			$samples = $samples.append({ example, spec: plan.name, mode: plan.mode, steps: measures })
		}
	}
	Ok($samples)
}

## Counters that each stand for real native or tree work, used to rank steps.
weight : Work -> U64
weight = |work| work.fold(0, |sum, (name, count)| if (["pump-tick", "class-name", "system-query"].contains(name)) sum else sum + count)

examples_md : Str, List(Sample) -> Str
examples_md = |revision, samples| {
	rows = samples.join_map(|sample| sample.steps.keep_oks(|m| m.work.map_ok(|work| { sample, m, work })))
	ranked = rows.sort_with(|a, b| compare_u64(weight(b.work), weight(a.work)))
	top = |work| {
		sorted = work.sort_with(|(_, a), (_, b)| compare_u64(b, a)).take_first(4)
		Str.join_with(sorted.map(|(name, count)| "${name} ${count.to_str()}"), ", ")
	}
	table = ranked.take_first(60).map(
		|row| "| ${row.sample.example} | ${md(row.sample.spec)} | ${md(row.m.label)} | ${weight(row.work).to_str()} | ${top(row.work)} |",
	)
	counters = rows.fold([], |all, row| row.work.fold(all, |seen, (name, _)| if (seen.contains(name)) seen else seen.append(name))).sort_with(compare_text)
	leaders = counters.map(
		|name| {
			best = rows.sort_with(|a, b| compare_u64(count_in(b.work, name), count_in(a.work, name))).take_first(3)
			cells = best.map(|row| "${row.sample.example}: ${md(row.m.label)} (${count_in(row.work, name).to_str()})")
			"| `${name}` | ${Str.join_with(cells, "; ")} |"
		},
	)
	failures = samples.join_map(|sample| sample.steps.keep_if(|m| m.work.is_err()).map(|m| "* ${sample.example} / ${md(sample.spec)} / ${md(m.label)}: ${md(problem_of(m.work))}"))
	Str.join_with(
		[
			"# Example step costs",
			"",
			"Host ${revision}. Each row is one spec step's work: its input, the sync it caused and the pump after it. `mount` is the startup to the first step. Weight is the sum of every counter except pump ticks, class names and system queries. Every step of a spec is measured in one run, so the report has no per-step time.",
			"",
			"## Most expensive steps",
			"",
			"| Example | Spec | Step | Weight | Top counters |",
			"|---|---|---|---:|---|",
		]
			.concat(table)
			.concat(["", "## Top steps per counter", "", "| Counter | Steps |", "|---|---|"])
			.concat(leaders)
			.concat(if (failures.is_empty()) [] else ["", "## Steps that did not report", ""].concat(failures))
			.concat([""]),
		"\n",
	)
}

count_in : Work, Str -> U64
count_in = |work, name| work.find_first(|(counter, _)| counter == name).map_ok(|(_, count)| count) ?? 0

# ── Reports ────────────────────────────────────────────────────────────

summary_md = |report| {
	flagged = report.fits.keep_if(|fit| !fit.flag.is_empty() and fit.counts.any(|count| count > 2)).sort_with(|a, b| compare_f64(b.slope, a.slope))
	fit_row = |fit| "| ${fit.scenario} | ${md(fit.step)} | `${fit.counter}` | ${hundredths(fit.slope)} | ${order_name(fit.slope)} | ${Str.join_with(fit.counts.map(U64.to_str), ", ")} | ${fit.flag} |"
	timing = report.sweeps.join_map(
		|sweep| sweep.points.map(
			|point| {
				run = point.steps.first().map_ok(|m| m.run_ms.to_str()) ?? "-"
				"| ${sweep.scenario} | ${point.size.to_str()} | ${run} |"
			},
		),
	)
	Str.join_with(
		[
			"# Host benchmark",
			"",
			"Host ${report.revision}, ${report.mode} sizes, ${(report.elapsed // 1000).to_str()} s. Slopes fit log(count + 1) against log(size). Flags: `superlinear` above 1.15; `nonconstant` above 0.15 for a step whose change has a fixed size.",
			"",
			"## Regressions against bench/baseline.json and handle leaks",
			"",
		]
			.concat(if (report.comparison.regressions.is_empty()) ["None."] else report.comparison.regressions.map(|line| "* ${md(line)}"))
			.concat(report.comparison.notes.map(|line| "* ${md(line)}"))
			.concat(["", "## Flagged growth", "", "| Scenario | Step | Counter | Slope | Order | Counts | Flag |", "|---|---|---|---:|---|---|---|"])
			.concat(flagged.map(fit_row))
			.concat(["", "## Wall time (advisory)", "", "| Scenario | Size | Run ms |", "|---|---:|---:|"])
			.concat(timing)
			.concat(["", "## Time per span (advisory)", "", "Milliseconds at each scenario's largest size, fastest of the repeats. Spans nest: `pump` holds a tick's turns, applies and syncs, and `sync` holds layout and arrange.", "", "| Scenario | Size | Step | ${Str.join_with(span_names, " | ")} |", "|---|---:|---|${Str.join_with(span_names.map(|_| "---:"), "|")}|"])
			.concat(span_rows(report.sweeps))
			.concat(["", "## Handle deltas (advisory)", "", "GDI and USER handles a step left behind at each scenario's largest size, and the peak working set after it. Steps that change no handles are left out. Round trips and steady steps gate as handle leaks above.", "", "| Scenario | Size | Step | GDI | USER | Peak MB |", "|---|---:|---|---:|---:|---:|"])
			.concat(handle_rows(report.sweeps))
			.concat(["", "## Every fit", "", "| Scenario | Step | Counter | Slope | Order | Counts | Flag |", "|---|---|---|---:|---|---|---|"])
			.concat(report.fits.map(fit_row))
			.concat([""]),
		"\n",
	)
}

## The host's spans, in report order.
span_names = ["turn", "apply", "sync", "layout", "arrange", "paint", "pump"]

## Each scenario's last (largest) point.
largest : List(Sweep) -> List((Str, Point))
largest = |sweeps| sweeps.keep_oks(|sweep| sweep.points.last().map_ok(|point| (sweep.scenario, point)))

span_rows : List(Sweep) -> List(Str)
span_rows = |sweeps|
	largest(sweeps).join_map(
		|(scenario, point)| point.steps.keep_if(|m| m.work.is_ok() and !m.spans.is_empty()).map(
			|m| "| ${scenario} | ${point.size.to_str()} | ${md(m.label)} | ${Str.join_with(span_names.map(|name| tenths_ms(count_in(m.spans, name))), " | ")} |",
		),
	)

handle_rows : List(Sweep) -> List(Str)
handle_rows = |sweeps|
	largest(sweeps).join_map(
		|(scenario, point)| point.steps.keep_if(|m| m.work.is_ok() and (m.handles.gdi_before != m.handles.gdi_after or m.handles.user_before != m.handles.user_after)).map(
			|m| "| ${scenario} | ${point.size.to_str()} | ${md(m.label)} | ${signed(m.handles.gdi_before, m.handles.gdi_after)} | ${signed(m.handles.user_before, m.handles.user_after)} | ${(m.peak // 1_048_576).to_str()} |",
		),
	)

## Microseconds as milliseconds with one decimal.
tenths_ms : U64 -> Str
tenths_ms = |us| "${(us // 1000).to_str()}.${(us % 1000 // 100).to_str()}"

results_json = |report| {
	measure_json = |m| {
		work = match m.work {
			Ok(counters) => json_field("work", "{${Str.join_with(counters.map(|(name, count)| json_field(name, count.to_str())), ", ")}}")
			Err(problem) => json_field("error", json_str(format_run_failure(problem)))
		}
		spans = json_field("spans_us", "{${Str.join_with(m.spans.map(|(name, us)| json_field(name, us.to_str())), ", ")}}")
		h = m.handles
		handles = "${json_field("gdi", json_nums([h.gdi_before, h.gdi_after]))}, ${json_field("user", json_nums([h.user_before, h.user_after]))}, ${json_field("peak_working_set", m.peak.to_str())}"
		"{${json_field("step", json_str(m.label))}, ${work}, ${spans}, ${handles}}"
	}
	sweeps = report.sweeps.map(
		|sweep| {
			points = sweep.points.map(|point| "{${json_field("size", point.size.to_str())}, ${json_field("run_ms", (point.steps.first().map_ok(|m| m.run_ms) ?? 0).to_str())}, ${json_field("steps", "[${Str.join_with(point.steps.map(measure_json), ", ")}]")}}")
			"    {${json_field("scenario", json_str(sweep.scenario))}, ${json_field("points", "[\n      ${Str.join_with(points, ",\n      ")}]")}}"
		},
	)
	fits = report.fits.map(
		|fit| "    {${json_field("scenario", json_str(fit.scenario))}, ${json_field("step", json_str(fit.step))}, ${json_field("counter", json_str(fit.counter))}, ${json_field("sizes", json_nums(fit.sizes))}, ${json_field("counts", json_nums(fit.counts))}, ${json_field("slope", hundredths(fit.slope))}, ${json_field("order", order(fit.slope).to_str())}, ${json_field("flag", json_str(fit.flag))}}",
	)
	samples = report.sampled.map(
		|sample| "    {${json_field("example", json_str(sample.example))}, ${json_field("spec", json_str(sample.spec))}, ${json_field("mode", json_str(sample.mode))}, ${json_field("steps", "[${Str.join_with(sample.steps.map(measure_json), ", ")}]")}}",
	)
	list = |items| if (items.is_empty()) "[]" else "[\n${Str.join_with(items, ",\n")}\n  ]"
	strings = |items| "[${Str.join_with(items.map(json_str), ", ")}]"
	Str.join_with(
		[
			"{",
			"  ${json_field("host", json_str(report.revision))},",
			"  ${json_field("mode", json_str(report.mode))},",
			"  ${json_field("elapsed_ms", report.elapsed.to_str())},",
			"  ${json_field("regressions", strings(report.comparison.regressions))},",
			"  ${json_field("sweeps", list(sweeps))},",
			"  ${json_field("fits", list(fits))},",
			"  ${json_field("examples", list(samples))}",
			"}",
			"",
		],
		"\n",
	)
}

json_field = |name, value| "${json_str(name)}: ${value}"

json_nums = |values| "[${Str.join_with(values.map(U64.to_str), ", ")}]"

json_str : Str -> Str
json_str = |text| "\"${text.replace_each("\\", "\\\\").replace_each("\"", "\\\"").replace_each("\n", "\\n").replace_each("\r", "\\r").replace_each("\t", "\\t")}\""

md = |text| text.replace_each("|", "\\|").replace_each("\n", " ")

# ── Helpers ────────────────────────────────────────────────────────────

compare_u64 = |a, b| if (a < b) Before else if (a > b) After else Same

compare_f64 : F64, F64 -> [Before, After, Same]
compare_f64 = |a, b| if (a < b) Before else if (a > b) After else Same

compare_text = |a, b| compare_bytes(a.to_utf8(), b.to_utf8())

compare_bytes : List(U8), List(U8) -> [Before, After, Same]
compare_bytes = |a, b| match (a, b) {
	([], []) => Same
	([], _) => Before
	(_, []) => After
	([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else compare_bytes(xs, ys)
}

git_revision! = || {
	outcome = command("git", ["rev-parse", "--short", "HEAD"]).stdout(Capture).stderr(Capture).run!()
	match outcome {
		Ok(output) if output.status == Exited(0) => Str.from_utf8_lossy(output.stdout_bytes).trim()
		_ => "unknown"
	}
}

problem_of : Try(a, RunFailure) -> Str
problem_of = |result| match result {
	Ok(_) => ""
	Err(problem) => format_run_failure(problem)
}

say! = |text| Stdout.line!(text) ?? {}

warn! = |text| Stderr.line!(text) ?? {}

command = |program, args| Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str))

mkdir! = |dir| Path.create_all!(Path.utf8(dir)).map_err(|error| FsFailed({ action: "Could not create ${dir}", detail: Str.inspect(error) }))

write! = |path, text| write_bytes!(Path.utf8(path), text.to_utf8())

write_bytes! = |path, bytes| Path.write_bytes!(path, bytes).map_err(|error| FsFailed({ action: "Could not write ${path.display()}", detail: Str.inspect(error) }))

expect decode_plan(encode_plan({ mode: "test", name: "a", source: "", setup: [{ line: "2", column: "3", command: "setup-local-storage", args: ["bench-size", "8"] }], steps: [] }, [probe])) == Ok({ mode: "test", name: "a", source: "", setup: [{ line: "2", column: "3", command: "setup-local-storage", args: ["bench-size", "8"] }], steps: [probe] })
expect with_size({ mode: "test", name: "a", source: "", setup: [{ line: "2", column: "3", command: "setup-local-storage", args: ["bench-size", "8"] }], steps: [] }, 64).setup.first().map_ok(|step| step.args) == Ok(["bench-size", "64"])
expect step_label({ line: "1", column: "1", command: "click", args: ["1", "button", "Change one"] }) == "click Change one"
expect step_label({ line: "1", column: "1", command: "tick-interval", args: ["100"] }) == "tick-interval 100"
expect step_label({ line: "1", column: "1", command: "select", args: ["2", "window", "Main", "tabs", "Pages", "about"] }) == "select Pages about"
expect unique_labels(["a", "b", "a"]) == ["a", "b", "a #2"]
expect read_work("invalidate=2 sync-visit=7") == [("invalidate", 2), ("sync-visit", 7)]
expect read_work("") == []
expect first_line("roc-native-windows: 3:5: click: no button matches\n") == "3:5: click: no button matches"
expect hundredths(slope([100, 200, 400], [100, 200, 400])) == "0.99"
expect hundredths(slope([100, 200, 400], [7, 7, 7])) == "0.00"
expect order(slope([10, 20, 40], [100, 400, 1600])) == 2
expect hundredths(ln(8)) == "2.08"
expect hundredths(-0.004) == "0.00"
expect hundredths(-1.25) == "-1.25"
expect parse_baseline(baseline_json("quick", [{ scenario: "list", step: "click Change one", counter: "set-text", sizes: [1, 2], counts: [3, 4], highs: [3, 5], slope: 0.25, flag: "" }])) == [{ scenario: "list", step: "click Change one", counter: "set-text", sizes: [1, 2], counts: [3, 4], highs: [3, 5], slope: 0.25 }]
expect compare([{ scenario: "list", step: "mount", counter: "set-text", sizes: [1, 2], counts: [3, 40], highs: [3, 40], slope: 3, flag: "" }], [{ scenario: "list", step: "mount", counter: "set-text", sizes: [1, 2], counts: [3, 4], highs: [3, 4], slope: 0.25 }]).regressions.len() == 1
expect parse_options(["--large", "--sizes", "1,2"], defaults).map_ok(|options| (options.large, options.sizes)) == Ok((Bool.True, [1, 2]))
expect {
	row = { elapsed_ns: "22", alloc_bytes: "512", alloc_calls: "9", line: "11", col: "5", step: "tick-interval", gdi_before: "10", gdi_after: "12", user_before: "21", user_after: "21", peak: "17211392", work: "set-text=6 roc-turn=6", spans_us: "turn=234 sync=181" }
	read_step(row) == { elapsed_ns: 22, alloc_bytes: 512, alloc_calls: 9, line: 11, column: 5, step: "tick-interval", work: [("set-text", 6), ("roc-turn", 6)], spans: [("turn", 234), ("sync", 181)], handles: { gdi_before: 10, gdi_after: 12, user_before: 21, user_after: 21 }, peak: 17211392 }
}
expect {
	m = |label, handles| { label, run_ms: 0, work: Ok([]), spans: [], handles, peak: 0 }
	back = { gdi_before: 40, gdi_after: 40, user_before: 100, user_after: 100 }
	sweep = |handles| { scenario: "churn", points: [{ size: 8, steps: [m("click Toggle", { ..back, user_after: 60 }), m("click Toggle #2", handles), m("click Change one", back)], highs: [] }] }
	ok = handle_leaks([sweep({ ..back, user_before: 60 })])
	leaked = handle_leaks([sweep({ ..back, user_before: 60, user_after: 110 })])
	ok.is_empty() and leaked == ["churn / click Toggle .. click Toggle #2 n=8: handles leak: USER 100 -> 110"]
}
expect compare([{ scenario: "list", step: "mount", counter: "roc-turn", sizes: [1, 2], counts: [3, 4], highs: [3, 4], slope: 0.4, flag: "" }], [{ scenario: "list", step: "mount", counter: "set-text", sizes: [1, 2], counts: [3, 4], highs: [3, 4], slope: 0.25 }]).regressions.is_empty()

## The wait belongs to its trigger. Keep semantic assertions and discard
## the template's size-specific work limits.
expect {
	step = |label| { ..probe, command: label }
	sample = chart_steps({ mode: "test", name: "chart", source: "", setup: [], steps: [step("await-work"), step("click"), step("await-work"), step("expect-work"), step("expect-text")] })
	sample.map(|item| item.command) == ["expect-work", "await-work", "expect-work", "click", "await-work", "expect-work", "expect-text"]
}

## Each observed value contributes once to the nearest rank. In particular,
## a single slowest trial lies beyond p95 with 20 or 21 samples.
expect {
	make = |i| { elapsed_ns: i, alloc_bytes: 0.U64, alloc_calls: 0.U64, line: 1.U64, column: 1.U64, step: "click", work: [], spans: [], handles: no_handles, peak: i * 2 }
	data = List.repeat(0.U64, 21).map_with_index(|_, i| make(i + 1))
	chart_data(data) == { median: 11, p95: 20, peak: 42 } and chart_data(data.take_first(20)) == { median: 10, p95: 19, peak: 40 } and chart_data([]) == { median: 0, p95: 0, peak: 0 }
}

expect chart_delta(100, 105) == "5.00%" and chart_delta(100, 90) == "-10.00%" and chart_delta(0, 1) == "n/a"

expect {
	defaults_chart : ChartOptions
	defaults_chart = { repeats: 21, only: "" }
	chart_options(["--only", "chart-selection", "--repeat", "2"], defaults_chart) == Ok({ repeats: 2, only: "chart-selection" })
		and chart_options(["--repeat", "0"], defaults_chart) == Err(InvalidRepeat)
}

expect {
	tea_only = parse_options(["--tea-only", "--only", "tea-island"], defaults)
	no_tea = parse_options(["--no-tea"], defaults)
	only_keyed = parse_options(["--only", "keyed"], defaults)
	tea_only.map_ok(|o| (o.tea, o.sweep, tea_specs_for(o))) == Ok((Bool.True, Bool.False, ["island"]))
		and no_tea.map_ok(|o| o.tea) == Ok(Bool.False)
		and only_keyed.map_ok(tea_specs_for) == Ok(["keyed"])
}
