#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import cli.System

main! : List(OsStr) => Try({}, _)
main! = |raw| {
	args = raw.map(OsStr.display).drop_if(|arg| arg == "--")
	match run!(args) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("star: ${problem}")?
			Err(Exit(1))
		}
	}
}

Mode : [Prepare, Gate, Smoke, Bench, Profile]

run! : List(Str) => Try({}, Str)
run! = |args| {
	mode = match args {
		["prepare"] => Prepare
		["bench"] => Profile
		["test", "--smoke"] => Smoke
		["test", "--bench"] => Bench
		[] | ["test"] => Gate
		_ => return Err("Choose prepare, test [--smoke | --bench] or bench.")
	}
	roc = Env.var_str!("ROC_WINDOWS_ROC") ?? "roc"
	prepare!()?
	if mode == Prepare {
		return Ok({})
	}
	host = System.target!()
	native = match (host.os(), host.arch()) {
		(MacOS(_), X64) => {
			Stdout.line!("Intel Macs check and test the suites because roc-star has no Intel Mac runner.") ? |_| "Could not print the Intel notice."
			CheckOnly
		}
		(MacOS(_), Arm64) | (Linux(_), X64) => RunNative("")
		(Windows(_), X64) => RunNative(".exe")
		_ => return Err("Run on a Mac, Linux x64 or Windows x64.")
	}
	suites = discover_suites(tracked!()?)?
	if mode != Bench {
		for path in ["build/star/platform/test.roc"] {
			run_step!(".", roc, ["check", path])?
		}
		for suite in suites {
			for file in suite.files {
				for action in ["check", "test"] {
					run_step!(suite.cwd, roc, [action, "${suite.dir}/${file}"])?
				}
			}
		}
	}
	match native {
		CheckOnly => Ok({})
		RunNative(suffix) => {
			if mode == Gate or mode == Smoke {
				fixed_cases!(roc, suites, suffix)?
			}
			found = if (mode == Gate or mode == Bench) campaigns!(roc, suites, suffix) else Ok({})
			grown = if (mode == Smoke) Ok({}) else growth!(roc, suites, mode == Profile, suffix)
			match (found, grown) {
				(Err(finding), Err(growth_err)) => Err("${finding}\n${growth_err}")
				(Err(finding), Ok({})) => Err(finding)
				(Ok({}), _) => grown
			}
		}
	}
}

Suite : { name : Str, cwd : Str, dir : Str, files : List(Str) }

is_suite_root : Str -> Bool
is_suite_root = |path|
	match path.split_on("/") {
		["tests", "star", _, "fixed.roc"] => Bool.True
		["tests", "star", _, name] | ["examples", _, "tests", "star", name] => name == "correctness.roc" or name == "perf.roc"
		_ => Bool.False
	}

discover_suites : List(Str) -> Try(List(Suite), Str)
discover_suites = |paths| {
	var $found = []
	for path in paths {
		place = match path.split_on("/") {
			["tests", "star", "host", ..] => Err({})
			["tests", "star", family, file, ..] => Ok({ name: family, cwd: ".", dir: "tests/star/${family}", file })
			["examples", example, "tests", "star", file] => Ok({ name: example, cwd: "examples/${example}", dir: "tests/star", file })
			_ => Err({})
		}
		match place {
			Ok({ name, cwd, dir, file }) => {
				files = if (is_suite_root(path)) [file] else []
				known = $found.find_first(|one| one.cwd == cwd and one.dir == dir)
				merged = match known {
					Ok(earlier) => { ..earlier, files: if (earlier.files.contains(file) or files.is_empty()) earlier.files else earlier.files.concat(files) }
					Err(_) => { name, cwd, dir, files }
				}
				$found = $found.drop_if(|one| one.cwd == cwd and one.dir == dir).append(merged)
			}
			Err(_) => {}
		}
	}
	for folder in $found {
		if !folder.files.contains("correctness.roc") {
			return Err("${if (folder.cwd == ".") "" else "${folder.cwd}/"}${folder.dir}/ has no correctness.roc, so none of it would run.")
		}
		if $found.count_if(|other| other.name == folder.name) > 1 {
			return Err("A family and an example are both named ${folder.name}, and they would share build/star/${folder.name}/.")
		}
	}
	if ($found.is_empty()) Err("No roc-star suite is in tests/star/ or examples/.") else Ok($found)
}

tracked! : () => Try(List(Str), Str)
tracked! = || {
	listed = Cmd.new("git").args(["ls-files", "--cached", "--others", "--exclude-standard", "--", "tests/star", "examples"].map(OsStr.from_str)).capture!() ? |_| "Could not list the suites with git."
	Ok(listed.split_on("\n").map(|line| line.drop_suffix("\r")).drop_if(Str.is_empty))
}

entry : Suite, Str -> Str
entry = |suite, file| if (suite.cwd == ".") "${suite.dir}/${file}" else "${suite.cwd}/${suite.dir}/${file}"

run_step! : Str, Str, List(Str) => Try({}, Str)
run_step! = |cwd, program, args| {
	_ = Stdout.line!("+ (${cwd}) ${program} ${Str.join_with(args, " ")}")
	out = Cmd.new(OsStr.from_str(program))
		.args(args.map(OsStr.from_str))
		.cwd(Path.utf8(cwd))
		.stdout(Capture)
		.stderr(Capture)
		.run!() ? |err| "Could not run ${program}: ${Str.inspect(err)}"
	match out.status {
		Exited(0) => Ok({})
		other => {
			stdout = Str.from_utf8_lossy(out.stdout_bytes)
			stderr = Str.from_utf8_lossy(out.stderr_bytes)
			Err("${program} ${Str.join_with(args, " ")} failed (${Str.inspect(other)}):\n${stderr}${stdout}")
		}
	}
}

build_program! : Str, Str, Str, List(Str) => Try({}, Str)
build_program! = |roc, source, output, flags| {
	parent = Str.join_with(output.split_on("/").drop_last(1), "/")
	Path.create_all!(Path.utf8(parent)) ? |_| "Could not create ${parent}."
	run_step!(".", roc, ["build", source, "--output=${output}"].concat(flags))
}

targets! : Suite, Str => Try({ program : Str, lines : List(Str) }, Str)
targets! = |suite, name| {
	dir = "build/star/${suite.name}"
	out = (Path.absolute!(Path.utf8(dir)) ? |_| "Could not resolve ${dir}.").display()
	program = "${out}/${name}"
	listed = Cmd.new(OsStr.from_str(program)).args(["--list-targets"].map(OsStr.from_str)).cwd(Path.utf8(dir)).capture!() ? |_| "Could not list the targets of ${program}."
	lines = listed.split_on("\n").map(|line| line.drop_suffix("\r")).drop_if(Str.is_empty)
	if (lines.is_empty()) Err("${suite.name} declared no correctness targets.") else Ok({ program, lines })
}

reset_dir! : Str => Try({}, Str)
reset_dir! = |dir| {
	path = Path.utf8(dir)
	if Path.exists!(path) ?? Bool.False {
		Path.delete_all!(path) ? |_| "Could not remove ${dir}."
	}
	Path.create_all!(path) ? |_| "Could not create ${dir}."
	Ok({})
}

fixed_cases! : Str, List(Suite), Str => Try({}, Str)
fixed_cases! = |roc, suites, suffix| {
	roots = [{ file: "correctness.roc", name: "replay${suffix}" }, { file: "fixed.roc", name: "fixed${suffix}" }]
	for suite in suites {
		for root in roots.keep_if(|r| suite.files.contains(r.file)) {
			build_program!(roc, entry(suite, root.file), "build/star/${suite.name}/${root.name}", ["--opt=dev"])?
		}
	}
	for suite in suites {
		dir = "build/star/${suite.name}"
		reports = "${dir}/cases"
		reset_dir!(reports)?
		for root in roots.keep_if(|one| suite.files.contains(one.file)) {
			{ program, lines } = targets!(suite, root.name)?
			for line in lines {
				args = case_args(line) ? |_| "Unknown roc-star target ${Str.inspect(line)} in ${suite.name}."
				run_step!(dir, program, args)?
				if !line.contains("\t") {
					report_path = "${reports}/${line}/report.json"
					text = Path.read_utf8!(Path.utf8(report_path)) ? |_| "Could not read ${report_path}."
					if !text.contains("\"examples\":[{") {
						return Err("The property ${line} of ${suite.name} has no fixed case.")
					}
				}
			}
		}
		reset_dir!(reports)?
	}
	Ok({})
}

campaigns! : Str, List(Suite), Str => Try({}, Str)
campaigns! = |roc, suites, suffix| {
	name = "campaign${suffix}"
	runs = 10000
	for suite in suites {
		build_program!(roc, entry(suite, "correctness.roc"), "build/star/${suite.name}/${name}", ["--fuzz", "--specialize=no"])?
	}
	var $problems = []
	for suite in suites {
		dir = "build/star/${suite.name}"
		{ program, lines } = targets!(suite, name)?
		reports = "${dir}/${report_root}"
		reset_dir!(reports)?
		for line in lines {
			args = target_args(line, runs) ? |_| "Unknown roc-star target ${Str.inspect(line)} in ${suite.name}."
			match run_step!(dir, program, args) {
				Ok({}) => {
					if !line.contains("\t") {
						trim_report_dir!("${reports}/${line}")?
					}
				}
				Err(problem) => {
					$problems = $problems.append(problem)
				}
			}
		}
	}
	if ($problems.is_empty()) Ok({}) else Err("${Str.join_with($problems, "\n")}\nEverything that replays a failure is in build/star/SUITE.")
}

report_root : Str
report_root = ".roc-star/reports"

keep_report_names : List(Str)
keep_report_names = ["report.json", "summary.md", "run.log"]

trim_report_dir! : Str => Try({}, Str)
trim_report_dir! = |dir| {
	path = Path.utf8(dir)
	if !(Path.is_dir!(path) ?? Bool.False) {
		return Ok({})
	}
	entries = Path.list!(path) ? |_| "Could not list ${dir}."
	for item in entries {
		name = Path.filename(item).map_ok(Path.display) ?? ""
		if Path.is_dir!(item) ?? Bool.False {
			trim_report_dir!(item.display())?
		} else if !(keep_report_names.contains(name) or name.ends_with(".sqlite")) {
			Path.delete!(item) ? |_| "Could not delete ${item.display()}."
		}
	}
	Ok({})
}

growth! : Str, List(Suite), Bool, Str => Try({}, Str)
growth! = |roc, suites, long, suffix| {
	cachegrind = (Env.var_str!("ROC_WINDOWS_CACHEGRIND") ?? "") == "1"
	viz_families = ["charts", "plots", "diagrams"]
	measured = suites.keep_if(|suite| suite.files.contains("perf.roc") and (cachegrind or !viz_families.contains(suite.name)))
	name = "measure${suffix}"
	for suite in measured {
		build_program!(roc, entry(suite, "perf.roc"), "build/star/${suite.name}/${name}", ["--opt=speed", "--specialize=no"])?
	}
	var $problems = []
	for suite in measured {
		dir = "build/star/${suite.name}"
		out = (Path.absolute!(Path.utf8(dir)) ? |_| "Could not resolve ${dir}.").display()
		match run_step!(dir, "${out}/${name}", bench_args(long, suffix == ".exe")) {
			Ok({}) => {}
			Err(problem) => {
				$problems = $problems.append(problem)
			}
		}
	}
	if ($problems.is_empty()) Ok({}) else Err(Str.join_with($problems, "\n"))
}

## Stage `build/star/platform/` with pure host-effect stubs and a `test.roc`
## package exposing both Viz and TEA/Signals/UI/Services modules.
prepare! : () => Try({}, Str)
prepare! = || {
	dir = "build/star/platform"
	reset_dir!(dir)?
	Path.copy!(Path.utf8("tests/star/host/DateProbe.roc"), Path.utf8("${dir}/DateProbe.roc")) ? |_| "Could not stage DateProbe.roc."
	host_stubs = [
		"AudioHost.roc",
		"CmdHost.roc",
		"DeviceHost.roc",
		"GrantHost.roc",
		"Hosted.roc",
		"JobInputHost.roc",
		"PtyHost.roc",
		"SqliteHost.roc",
		"StreamHost.roc",
		"TcpHost.roc",
		"WaitHost.roc",
	]
	entries = Path.list!(Path.utf8("platform")) ? |_| "Could not list platform/."
	for name in entries.keep_oks(|path| Path.filename(path).map_ok(Path.display)) {
		if name.ends_with(".roc") and name != "main.roc" and name != "test.roc" {
			source = if (host_stubs.contains(name)) "tests/star/host/${name}" else "platform/${name}"
			Path.copy!(Path.utf8(source), Path.utf8("${dir}/${name}")) ? |_| "Could not stage ${source}."
		}
	}
	Path.write_utf8!(Path.utf8("${dir}/test.roc"), staged_test_package) ? |_| "Could not write ${dir}/test.roc."
	Ok({})
}

staged_test_package : Str
staged_test_package =
	\\## Staged pure test package for roc-star in build/star/platform, where Hosted effects are stubs.
	\\package
	\\	[App, Audio, Boot, Canvas, ChartCore, ChartPicks, Charts, Clipboard, Clock, Cmd, ComparisonPlots, Comparisons, Dashboard, DateProbe, DiagramGraph, DiagramLayout, DiagramSchedule, DiagramState, DiagramStrategy, Diagrams, Effect, Effects, Environment, Evidence, FileInternal, FileWire, Files, FilesInternal, FixedPoint, FluentCollections, FluentControls, FluentDataGrid, FluentLayout, FluentOverlays, FluentPickers, FluentTokens, Format, Forms, FormsChoice, FormsDateRange, FormsHistory, FormsMask, FormsNumber, FormsValidation, GeoMap, Geometry, GrantHost, Grants, HandleWire, Hid, Http, IconInternal, Layout, ListWords, Look, MarkIds, Notifications, PlotDistribution, PlotFlow, PlotFrame, PlotLifecycle, PlotMap, PlotMarket, PlotProjection, PlotRisk, PlotTrend, Plots, Primitive, Print, Program, ProgramCore, Pty, Radix, RasterInternal, Reports, RowNumbers, RowSet, Scorecards, Serial, ServiceWire, Signals, SignalsUi, SingleInstance, Sqlite, Storage, System, SystemFacts, Tcp, Tea, TeaRuntime, TeaUi, Telemetry, Tray, UiAttrs, UiWords, Versioned, Video, Viz, Wire, Worker, WorkerRuntime]
	\\	{
	\\		engine: "https://github.com/lukewilliamboswell/roc-signals/releases/download/0.12.0-rc1/engine-owLCHocYdfCxmR9gPQ1CovP1yASHdcndf9YXpCXxHzC.tar.zst",
	\\		time: "https://github.com/lukewilliamboswell/roc-time/releases/download/0.6.1/roc-time-BXJSgpnY5WHHL3ww6LnqE4M8K3uYU8p9G5bvvn2pdQAb.tar.zst",
	\\		layout: "https://github.com/lukewilliamboswell/roc-graph-layout/releases/download/0.4.0/layout-21Hp5xxSFLU3WN25NxREEzxZ8JHqEBTt9j3VNRJkLCL4.tar.zst",
	\\	}
	\\

target_args : Str, U64 -> Try(List(Str), [UnknownKind])
target_args = |line, runs|
	match line.split_on("\t") {
		[name] => Ok(["--target=${name}", "run", ".roc-star/corpus/${name}", "--seed=1", "--runs=${runs.to_str()}", "--report-dir=${report_root}/${name}", "--agent"])
		[name, kind] if model_kinds.contains(kind) => Ok(["suite", "--target=${name}", "--db=${report_root}/${name}.sqlite"])
		_ => Err(UnknownKind)
	}

case_args : Str -> Try(List(Str), [UnknownKind])
case_args = |line|
	match line.split_on("\t") {
		[name] => Ok(["--target=${name}", "check", "--profile=fixed-examples-plain", "--timeout=60", "--report-dir=cases/${name}"])
		[name, kind] if model_kinds.contains(kind) => Ok(["suite", "--target=${name}", "--db=cases/${name}.sqlite"])
		_ => Err(UnknownKind)
	}

model_kinds : List(Str)
model_kinds = ["model explore", "model mutants", "fuzz mutants", "solve"]

bench_args : Bool, Bool -> List(Str)
bench_args = |long, windows| {
	base =
		if long {
			["bench", "--time=5", "--min-time=1", "--fail-on=max-growth"]
		} else {
			["bench", "--time=0.75", "--min-time=0.2", "--fail-on=max-growth", "--agent"]
		}
	if windows {
		base.append("--no-cpu")
	} else {
		base
	}
}

expect target_args("parse", 10000) == Ok(["--target=parse", "run", ".roc-star/corpus/parse", "--seed=1", "--runs=10000", "--report-dir=.roc-star/reports/parse", "--agent"])
expect target_args("stale\tmodel explore", 500) == Ok(["suite", "--target=stale", "--db=.roc-star/reports/stale.sqlite"])
expect case_args("parse") == Ok(["--target=parse", "check", "--profile=fixed-examples-plain", "--timeout=60", "--report-dir=cases/parse"])
expect [Bool.False, Bool.True].all(|long| bench_args(long, Bool.False).contains("--fail-on=max-growth"))
expect bench_args(Bool.False, Bool.True).contains("--no-cpu")
expect !bench_args(Bool.False, Bool.False).contains("--no-cpu")
expect entry({ name: "media-player", cwd: "examples/media-player", dir: "tests/star", files: [] }, "perf.roc") == "examples/media-player/tests/star/perf.roc"
expect entry({ name: "spec", cwd: ".", dir: "tests/star/spec", files: [] }, "perf.roc") == "tests/star/spec/perf.roc"
