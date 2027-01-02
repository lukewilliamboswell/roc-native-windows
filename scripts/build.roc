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
import src/Facade
import src/HostRecord

# Windows startup objects and import libraries come from Zig's bundled GNU
# runtime. The probe is disposable. The archives on its link line are the
# runtime inputs for the independently built Roc executable.
zig_version = "0.17.1"

zig_probe_cache = "build/link-inputs/zig-cache"

examples = ["counter", "files", "http", "tcp", "graphics", "fluent", "clipboard-history", "database-browser", "shaders", "system-monitor", "terminal-workspace", "media-player", "device-configurator", "business-dashboard"]

star_families = ["charts", "plots", "diagrams"]

star_examples = ["database-browser", "shaders", "system-monitor", "terminal-workspace", "media-player", "device-configurator", "business-dashboard"]

# The host benchmark app (scripts/bench.roc). It is checked and built for x64
# alongside the examples, never shipped, and its scenarios run only through the
# local `bench` task.
bench_app = "bench/app"

# Specs that need a build variant other than release: the app, the spec
# folder and the variant. The TCP example's recorded specs talk to its dev
# build's loopback test server, which only that variant grants.
variant_specs = [("examples/tcp", "tests/dev", "dev")]

# Apps that exist only for their specs: checked, built and run with the
# examples, never shipped. The ungranted apps exercise authority checks.
test_apps = [
	"tests/native-input",
	"tests/cmd-ungranted",
	"tests/video-ungranted",
	"tests/desktop-features",
	"tests/variants-fixture",
	"tests/cmd-app",
	"tests/workers-fixture",
	"tests/todos-fixture",
]

windows_targets = [
	{ roc: "x64mingw", rust: "x86_64-pc-windows-gnullvm", zig: "x86_64-windows-gnu" },
	{ roc: "arm64mingw", rust: "aarch64-pc-windows-gnullvm", zig: "aarch64-windows-gnu" },
]

target_inputs = ["crt2.obj", "libhost.a", "windows.res", "runtime.lib"]

runtime_inputs = ["crt2.obj", "runtime.lib"]

PeImportError : [
	InvalidTable,
	ImportsOutsideSections,
	TruncatedTable,
	NameOutsideSections,
	UnterminatedName,
	MissingTerminator,
]

format_pe_import_error : PeImportError -> Str
format_pe_import_error = |err| match err {
	InvalidTable => "invalid PE import or section table"
	ImportsOutsideSections => "PE imports are outside the image sections"
	TruncatedTable => "truncated PE import table"
	NameOutsideSections => "PE import name is outside the image sections"
	UnterminatedName => "unterminated PE import name"
	MissingTerminator => "missing PE import terminator"
}

## How `run` launches the selected example: build once and execute directly,
## or run an interactive `windows.roc dev` session with Ctrl+R reload.
RunMode : [Launch, DevWatch]

## Whether `run` rebuilds the selected target's host library and manifest
## (and stages missing runtime inputs) first.
HostBuild : [RebuildHost, SkipHost]

## Parsed options for `scripts/build.roc -- run`.
RunOptions := {
	name : Str,
	mode : RunMode ?? Launch,
	host_build : HostBuild ?? RebuildHost,
	target : Str ?? "x64mingw",
	config : Str ?? "",
}.{
	is_eq : _
}

BuildError : [
	Usage([General, TestNative, TestNativeVerify, TestAccessibility, RunExample]),
	WindowsOnly([TestNative, TestAccessibility, RunExample]),
	UnknownExample(Str),
	UnknownTarget(Str),
	MissingTargetInputs({ target : Str, missing : List(Str) }),
	ExampleExited({ label : Str, code : I32 }),
	CommandRunFailed({ label : Str, detail : Str }),
	CommandExited({ label : Str, status : Str }),
	FsFailed({ action : Str, detail : Str }),
	PureCrateDepsFailed(Str),
	PureCrateViolations(List(Str)),
	ListTrackedFilesFailed(Str),
	RepoHygieneFailed(List(Str)),
	DocsHygieneFailed(List(Str)),
	ReadPeFailed({ path : Str, detail : Str }),
	InvalidShippingPe(Str),
	PeImportsFailed({ path : Str, error : PeImportError }),
	UnexpectedWinHttpImports(Str),
	UnexpectedD3dImports(Str),
	UnexpectedTcpImports({ dll : Str, path : Str }),
	UnexpectedDeviceImports({ name : Str, path : Str }),
	UnexpectedProcessImports({ name : Str, path : Str }),
	UnexpectedDesktopImports({ name : Str, path : Str }),
	ZigVersionReadFailed(Str),
	WrongZigVersion,
	ZigProbeRunFailed(Str),
	ZigProbeInvalidUtf8,
	ZigProbeFailed(Str),
	MissingLldLink,
	MissingStartupObject,
	MissingRequiredArchive(Str),
	CreateRuntimeLibFailed(Str),
	RuntimeLibExited(Str),
	ForgedCheckRunFailed({ file : Str, detail : Str }),
	ForgedRegistrationAccepted(Str),
	ForgedUnexpectedDiagnostic({ file : Str, expected : Str, report : Str }),
	GlueAbiMismatch(List(Str)),
	EngineCheckFailed(List(Str)),
	HostReproduceFailed(Str),
]

format_build_error : BuildError -> Str
format_build_error = |err| match err {
	Usage(TestNative) => "Usage: scripts/build.roc -- test-native [--target TARGET] [--skip-expects] [--observe]\n       scripts/build.roc -- test-native --target TARGET --stage DIR"
	Usage(TestAccessibility) => "Usage: scripts/build.roc -- test-accessibility [run.ps1 options]\n       scripts/build.roc -- test-accessibility --target TARGET --stage DIR"
	Usage(TestNativeVerify) => "Usage: scripts/build.roc -- test-native-verify [--target TARGET] [--skip-expects]"
	Usage(RunExample) => "Usage: scripts/build.roc -- run <name> [--dev] [--skip-host] [--target x64mingw|arm64mingw] [--config CONFIG]\nExamples: ${Str.join_with(examples, ", ")}"
	Usage(General) => "Usage: scripts/build.roc -- check | check-docs | test-star | prepare-star | bench-viz [charts|plots|diagrams] | build | bundle | run <name> [--dev] [--skip-host] [--target TARGET] [--config CONFIG] | test-native [--target TARGET] [--skip-expects] [--observe] | test-native-verify [--target TARGET] [--skip-expects] | test-accessibility"
	WindowsOnly(TestNative) => "Run the test-native task on Windows"
	WindowsOnly(TestAccessibility) => "Run test-accessibility in an interactive Windows desktop session"
	WindowsOnly(RunExample) => "Run an example on Windows"
	UnknownExample(name) => "Unknown example \"${name}\". Valid examples: ${Str.join_with(examples, ", ")}"
	UnknownTarget(target) => "Unknown target \"${target}\". Valid targets: ${Str.join_with(windows_targets.map(|entry| entry.roc), ", ")}"
	MissingTargetInputs({ target, missing }) => "Missing staged target inputs for ${target}: ${Str.join_with(missing, ", ")}. Re-run without --skip-host to build and stage them."
	ExampleExited({ label, code }) => "${label}: Exited(${code.to_str()})"
	CommandRunFailed({ label, detail }) => "${label}: ${detail}"
	CommandExited({ label, status }) => "${label}: ${status}"
	FsFailed({ action, detail }) => "${action}: ${detail}"
	PureCrateDepsFailed(detail) => "Could not inspect pure crate dependencies: ${detail}"
	PureCrateViolations(bad) => "Pure workspace crates must not depend on Windows bindings: ${Str.join_with(bad, ", ")}"
	ListTrackedFilesFailed(detail) => "Could not list tracked files: ${detail}"
	RepoHygieneFailed(problems) => "Repository hygiene check failed:\n${Str.join_with(problems, "\n")}"
	DocsHygieneFailed(problems) => "Platform docs hygiene check failed:\n${Str.join_with(problems, "\n")}"
	ReadPeFailed({ path, detail }) => "Could not read ${path}: ${detail}"
	InvalidShippingPe(path) => "Expected a shipping PE without a COFF symbol table: ${path}"
	PeImportsFailed({ path, error }) => "${path}: ${format_pe_import_error(error)}"
	UnexpectedWinHttpImports(path) => "Unexpected WinHTTP import configuration: ${path}"
	UnexpectedD3dImports(path) => "Unexpected Direct3D import configuration: ${path}"
	UnexpectedTcpImports({ dll, path }) => "Unexpected TCP import configuration (${dll}): ${path}"
	UnexpectedDeviceImports({ name, path }) => "Unexpected device import ${name} in ${path}"
	UnexpectedProcessImports({ name, path }) => "Unexpected process launcher configuration (${name}): ${path}"
	UnexpectedDesktopImports({ name, path }) => "Unexpected desktop integration import configuration (${name}): ${path}"
	ZigVersionReadFailed(detail) => "Could not determine the Zig version: ${detail}"
	WrongZigVersion => "Use Zig ${zig_version} for the Windows runtime"
	ZigProbeRunFailed(detail) => "Could not run the Zig link probe: ${detail}"
	ZigProbeInvalidUtf8 => "The Zig link probe emitted invalid UTF-8"
	ZigProbeFailed(trace) => "Zig link probe failed: ${trace}"
	MissingLldLink => "No lld-link invocation in Zig output"
	MissingStartupObject => "Zig's startup object is missing from the link probe"
	MissingRequiredArchive(required) => "Zig's ${required} is missing from the link probe"
	CreateRuntimeLibFailed(detail) => "Could not create runtime.lib: ${detail}"
	RuntimeLibExited(status) => "Creating runtime.lib failed: ${status}"
	ForgedCheckRunFailed({ file, detail }) => "${file}: ${detail}"
	ForgedRegistrationAccepted(file) => "${file}: app code built or ran a feature registration"
	ForgedUnexpectedDiagnostic({ file, expected, report }) => "${file}: expected \"${expected}\", got:\n${report}"
	GlueAbiMismatch(problems) => "Platform glue ABI parity check failed:\n${Str.join_with(problems, "\n")}"
	EngineCheckFailed(problems) => "Platform engine check failed:\n${Str.join_with(problems, "\n")}"
	HostReproduceFailed(detail) => "Reproducible host check failed: ${detail}"
}

main! = |args| {
	values = args.map(OsStr.display).drop_if(|arg| arg == "--")
	roc = Env.var_str!("ROC_WINDOWS_ROC") ?? "roc"
	match dispatch!(values, roc) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!(format_build_error(problem))?
			match problem {
				ExampleExited({ code, .. }) => Err(Exit(code))
				_ => Err(Exit(1))
			}
		}
	}
}

dispatch! : List(Str), Str => Try({}, BuildError)
dispatch! = |args, roc| match args {
	[] | ["build"] => build!(roc)
	["check"] => check!(roc)
	["check-docs"] => check_docs_hygiene!(roc)
	["test-star"] => test_star!(roc)
	["prepare-star"] => stage_star!()
	["bench-viz"] => bench_viz!(roc, star_families)
	["bench-viz", family] if star_families.contains(family) => bench_viz!(roc, [family])
	["--platform"] => hosts!()
	["--platform", "--native"] => native_host!()
	["glue"] => glue!(roc, Bool.False, Bool.False)
	["glue", "--check"] => glue!(roc, Bool.True, Bool.False)
	["glue", "--run-roc-glue"] => glue!(roc, Bool.False, Bool.True)
	["glue", "--check", "--run-roc-glue"] => glue!(roc, Bool.True, Bool.True)
	["engine"] => engine!(Bool.False)
	["engine", "--check"] => engine!(Bool.True)
	["host", "--fingerprint"] => print_host_fingerprint!()
	["host", "--reproduce"] => reproduce_host!()
	["run", .. as options] => {
		parsed = parse_run_options(options)?
		run_example!(roc, parsed)
	}
	["test-native", .. as options] => match options.drop_if(|arg| arg == "--skip-expects" or arg == "--observe") {
		[] | ["--target", "x64mingw"] | ["--target", "arm64mingw"] => test_native!(roc, options, Bool.False)
		["--target", target, "--stage", dir] if !options.contains("--observe") => {
			found = windows_targets.find_first(|t| t.roc == target) ? |_| Usage(TestNative)
			stage_native!(roc, found, dir)
		}
		_ => Err(Usage(TestNative))
	}
	["test-native-verify", .. as options] => match options.drop_if(|arg| arg == "--skip-expects") {
		[] | ["--target", "x64mingw"] | ["--target", "arm64mingw"] => test_native!(roc, options, Bool.True)
		_ => Err(Usage(TestNativeVerify))
	}
	["test-accessibility", "--target", target, "--stage", dir] => {
		found = windows_targets.find_first(|t| t.roc == target) ? |_| Usage(TestAccessibility)
		stage_accessibility!(roc, found, dir)
	}
	["test-accessibility", .. as options] => test_accessibility!(roc, options)
	["bundle"] => {
		hosts!()?
		bundle!(roc)
	}
	_ => Err(Usage(General))
}

## Parse arguments for `scripts/build.roc -- run <name> [--dev] [--skip-host] [--target TARGET] [--config CONFIG]`.
parse_run_options : List(Str) -> Try(RunOptions, BuildError)
parse_run_options = |args| match args {
	[] => Err(Usage(RunExample))
	[name, .. as rest] => {
		if name.is_empty() or name.starts_with("-") {
			return Err(Usage(RunExample))
		}
		if !examples.contains(name) {
			return Err(UnknownExample(name))
		}
		initial : RunOptions
		initial = { name: name }
		parse_run_flags(rest, initial)
	}
}

parse_run_flags : List(Str), RunOptions -> Try(RunOptions, BuildError)
parse_run_flags = |args, options| match args {
	[] => Ok(options)
	["--dev", .. as rest] => parse_run_flags(rest, { ..options, mode: DevWatch })
	["--skip-host", .. as rest] => parse_run_flags(rest, { ..options, host_build: SkipHost })
	["--target", target, .. as rest] => {
		if windows_targets.any(|entry| entry.roc == target) {
			parse_run_flags(rest, { ..options, target })
		} else {
			Err(UnknownTarget(target))
		}
	}
	["--config", config, .. as rest] if !config.is_empty() and !config.starts_with("-") =>
		parse_run_flags(rest, { ..options, config })
	_ => Err(Usage(RunExample))
}

## Build the `cli/main.roc` arguments for a parsed `run` command.
run_cli_args : RunOptions -> List(Str)
run_cli_args = |options| {
	base = match options.mode {
		DevWatch => ["dev", "--target", options.target]
		Launch => ["build", "--target", options.target, "--profile", "dev"]
	}
	if (options.config.is_empty()) base else base.concat(["--config", options.config])
}

## Relative path of a staged link input under `platform/targets/<target>`.
target_input_path : Str, Str -> Str
target_input_path = |target_roc, name| "platform/targets/${target_roc}/${name}"

## Fail with a structured error if any required target inputs are missing.
require_target_inputs : Str, List(Str) -> Try({}, BuildError)
require_target_inputs = |target_roc, missing|
	if (missing.is_empty()) Ok({}) else Err(MissingTargetInputs({ target: target_roc, missing }))

## Default `run fluent` selects x64mingw, rebuilds the host, and launches directly.
expect parse_run_options(["fluent"]) == Ok({ name: "fluent", mode: Launch, host_build: RebuildHost, target: "x64mingw", config: "" })

## `--dev` switches the run mode to interactive watch (`main.roc dev`).
expect parse_run_options(["fluent", "--dev"]) == Ok({ name: "fluent", mode: DevWatch, host_build: RebuildHost, target: "x64mingw", config: "" })

## `--skip-host` reuses the already-built host library and manifest.
expect parse_run_options(["fluent", "--skip-host"]) == Ok({ name: "fluent", mode: Launch, host_build: SkipHost, target: "x64mingw", config: "" })

## `--config dev` passes the selected build variant through to `main.roc`.
expect parse_run_options(["tcp", "--config", "dev"]) == Ok({ name: "tcp", mode: Launch, host_build: RebuildHost, target: "x64mingw", config: "dev" })

## `--target arm64mingw` selects the ARM64 Windows target.
expect parse_run_options(["media-player", "--target", "arm64mingw"]) == Ok({ name: "media-player", mode: Launch, host_build: RebuildHost, target: "arm64mingw", config: "" })

## Missing example name returns the `run` usage error.
expect parse_run_options([]) == Err(Usage(RunExample))

## `--help` returns the `run` usage error rather than an unknown example error.
expect parse_run_options(["--help"]) == Err(Usage(RunExample))

## An unknown example name returns `UnknownExample` whose message lists valid examples.
expect {
	result = parse_run_options(["missing"])
	result == Err(UnknownExample("missing")) and format_build_error(UnknownExample("missing")).contains("fluent")
}

## Unknown flags return the `run` usage error.
expect parse_run_options(["fluent", "--unknown"]) == Err(Usage(RunExample))

## An unknown target returns `UnknownTarget`.
expect parse_run_options(["fluent", "--target", "wasm32"]) == Err(UnknownTarget("wasm32"))

## Launch mode builds with `--profile dev`, while DevWatch invokes `dev`.
expect {
	launch : RunOptions
	launch = { name: "tcp", config: "dev" }
	dev : RunOptions
	dev = { name: "fluent", mode: DevWatch, target: "arm64mingw" }
	run_cli_args(launch) == ["build", "--target", "x64mingw", "--profile", "dev", "--config", "dev"]
		and run_cli_args(dev) == ["dev", "--target", "arm64mingw"]
}

## Target link input paths resolve under `platform/targets/<target>`.
expect target_input_path("x64mingw", "crt2.obj") == "platform/targets/x64mingw/crt2.obj"

## `require_target_inputs` succeeds when no required inputs are missing.
expect require_target_inputs("x64mingw", []) == Ok({})

## `require_target_inputs` reports missing files and instructs re-running without `--skip-host`.
expect {
	missing = ["crt2.obj", "runtime.lib"]
	err = MissingTargetInputs({ target: "x64mingw", missing })
	message = format_build_error(err)
	require_target_inputs("x64mingw", missing) == Err(err)
		and message.contains("x64mingw")
		and message.contains("crt2.obj, runtime.lib")
		and message.contains("--skip-host")
}

## Build and launch a single example on Windows, rebuilding the selected
## target's host library and Windows manifest (and staging missing runtime
## inputs) unless `--skip-host` is passed.
run_example! : Str, RunOptions => Try({}, BuildError)
run_example! = |roc, options| {
	system = System.target!()
	match system.os() {
		Windows(_) => {}
		_ => return Err(WindowsOnly(RunExample))
	}
	target = windows_targets.find_first(|entry| entry.roc == options.target) ? |_| UnknownTarget(options.target)
	if bundle_url!().is_empty() {
		match options.host_build {
			RebuildHost => {
				ensure_runtime_target!(target)?
				build_host_target!(target)?
			}
			SkipHost => require_target_inputs(target.roc, missing_target_inputs!(target.roc, target_inputs))?
		}
	}
	dir = "examples/${options.name}"
	cli_args = run_cli_args(options)
	match options.mode {
		DevWatch => app_tool!(roc, dir, cli_args)
		Launch => {
			app_tool!(roc, dir, cli_args)?
			out_dir = "${dir}/build/${options.target}"
			exe_rel = "${out_dir}/${options.name}.exe"
			exe = Path.absolute!(Path.utf8(exe_rel)) ? |error| FsFailed({ action: "Could not resolve ${exe_rel}", detail: Str.inspect(error) })
			_ = Stdout.line!("+ ${exe_rel}")
			result = Cmd.new(exe.to_os_str())
				.cwd(Path.utf8(out_dir))
				.inherit_stdio()
				.run!() ? |error| CommandRunFailed({ label: exe_rel, detail: Str.inspect(error) })
			match result.status {
				Exited(0) => Ok({})
				Exited(code) => Err(ExampleExited({ label: exe_rel, code }))
				other => Err(CommandExited({ label: exe_rel, status: Str.inspect(other) }))
			}
		}
	}
}

bundle! = |roc| {
	stage = "build/platform-bundle"
	if Path.exists!(Path.utf8(stage)) ?? Bool.False {
		Path.delete_all!(Path.utf8(stage)) ? |error| FsFailed({ action: "Could not refresh ${stage}", detail: Str.inspect(error) })
	}
	mkdir!(stage)?
	mkdir!("dist/platform")?
	out = Path.absolute!(Path.utf8("dist/platform")) ? |error| FsFailed({ action: "Invalid platform output directory", detail: Str.inspect(error) })
	entries = Path.list!(Path.utf8("platform")) ? |error| FsFailed({ action: "Could not list platform source", detail: Str.inspect(error) })
	modules = entries.keep_oks(|path| Path.filename(path).map_ok(Path.display)).keep_if(|name| name.ends_with(".roc") and name != "test.roc")
	for target in windows_targets {
		mkdir!("${stage}/targets/${target.roc}")?
	}
	link_files = windows_targets.fold([], |files, target| files.concat(target_inputs.map(|name| "targets/${target.roc}/${name}")))
	for file in modules.concat(link_files) {
		copy!("platform/${file}", "${stage}/${file}")?
	}
	notices = ["LICENSE", "THIRD_PARTY_LICENSES.md"]
	for notice in notices {
		copy!(notice, "${stage}/${notice}")?
	}
	arguments = ["bundle", "--output-dir", out.display()].concat(modules).concat(link_files).concat(notices)
	run!(command(roc, arguments).cwd(Path.utf8(stage)), "bundle the Windows platform and both hosts")
}

supports_roc_fuzz! = || {
	system = System.target!()
	match (system.os(), system.arch()) {
		(MacOS(_), Arm64) | (Linux(_), X64) => Bool.True
		_ => Bool.False
	}
}

# The planner modules also import Windows UI code. roc-star supplies its
# own platform, so bind only the four effect modules to fail-on-use
# implementations. Every planner is copied verbatim from the checkout.
stage_star! = || {
	dir = "build/star/platform"
	if Path.exists!(Path.utf8(dir)) ?? Bool.False {
		Path.delete_all!(Path.utf8(dir)) ? |error| FsFailed({ action: "Could not refresh ${dir}", detail: Str.inspect(error) })
	}
	mkdir!(dir)?
	effects = ["Hosted.roc", "JobInputHost.roc", "StreamHost.roc", "WaitHost.roc"]
	entries = Path.list!(Path.utf8("platform")) ? |error| FsFailed({ action: "Could not list platform source", detail: Str.inspect(error) })
	for name in entries.keep_oks(|file| Path.filename(file).map_ok(Path.display)) {
		if name.ends_with(".roc") and name != "main.roc" {
			source = if (effects.contains(name)) "tests/star/host" else "platform"
			copy!("${source}/${name}", "${dir}/${name}")?
		}
	}
	Ok({})
}

# Windows resolves the executable before applying the child working directory.
star_executable! = |dir, name| {
	file = match System.target!().os() {
		Windows(_) => "${name}.exe"
		_ => name
	}
	Path.absolute!(Path.utf8("${dir}/${file}")).map_err(|error| FsFailed({ action: "Could not resolve ${file}", detail: Str.inspect(error) }))
}

# Keep instrumented correctness builds separate from the cost measurements.
star_campaign! = |roc, can_fuzz, name, source| {
	step!(roc, ["check", source])?
	step!(roc, ["test", source])?
	if can_fuzz {
		dir = "build/star/${name}"
		mkdir!(dir)?
		exe = star_executable!(dir, "campaign")?
		# TODO(slow-lambda-sets)
		step!(roc, ["build", "--fuzz", "--specialize=no", source, "--output=${exe.display()}"])?
		run!(
			command(exe.display(), ["run", "--seed=1", "--runs=10000", "--agent"]).cwd(Path.utf8(dir)),
			"${name} roc-star campaign",
		)?
	}
	Ok({})
}

test_star! = |roc| {
	system = System.target!()
	can_fuzz = match (system.os(), system.arch()) {
		(Windows(_), X64) | (MacOS(_), Arm64) | (Linux(_), X64) => Bool.True
		_ => Bool.False
	}
	if !can_fuzz {
		_ = Stdout.line!("roc-star campaigns require Windows x64, Linux x64 or Apple Silicon macOS. Running checks and expect tests only.")
	}
	for example in star_examples {
		star_campaign!(roc, can_fuzz, example, "examples/${example}/tests/star/correctness.roc")?
	}
	stage_star!()?
	for family in star_families {
		star_campaign!(roc, can_fuzz, "viz-${family}", "tests/star/${family}/correctness.roc")?
	}
	workloads = star_families.map(|family| "tests/star/${family}/perf.roc")
	for source in workloads {
		step!(roc, ["check", source])?
		step!(roc, ["test", source])?
	}
	Ok({})
}

bench_viz! = |roc, families| {
	stage_star!()?
	for family in families {
		dir = "build/star/viz-${family}"
		mkdir!(dir)?
		exe = star_executable!(dir, "measure")?
		step!(roc, ["build", "--debug", "tests/star/${family}/perf.roc", "--output=${exe.display()}"])?
		args = ["--time=0.75", "--min-time=0.2", "--no-cpu", "--no-allocs", "--fail-on=super-linear,max-growth", "--output=results", "--agent"]
		# Only the hosted growth check needs software instrumentation.
		# Keep ordinary local timings native and isolate cases by default.
		measure = if (Env.var_str!("ROC_WINDOWS_CACHEGRIND") ?? "") == "1" {
			command("valgrind", ["--tool=cachegrind", "--cache-sim=no", "--cachegrind-out-file=cachegrind.out", exe.display(), "bench", "--in-process"].concat(args))
		} else {
			command(exe.display(), ["bench"].concat(args))
		}
		run!(measure.cwd(Path.utf8(dir)), "${family} roc-star performance")?
	}
	Ok({})
}

check! = |roc| {
	step!("roc", ["fmt", "--check", "scripts"])?
	# Exclude the platform header while roc fmt moves grants ahead of
	# [Store : st] for main, which must come first in requires.
	platform_entries = Path.list!(Path.utf8("platform")) ? |error| FsFailed({ action: "Could not list platform source", detail: Str.inspect(error) })
	platform_fmt_files = platform_entries
		.keep_oks(|path| Path.filename(path).map_ok(Path.display))
		.keep_if(|name| name.ends_with(".roc") and name != "main.roc")
		.map(|name| "platform/${name}")
	step!(roc, ["fmt", "--check"].concat(platform_fmt_files).concat(["examples", "tests/star", "cli", "${bench_app}/src", "tests/forged-registration/allowed.roc"]))?
	for test_app in test_apps {
		step!(roc, ["fmt", "--check", "${test_app}/src"])?
	}
	for file in ["scripts/build.roc", "scripts/check_glue.roc", "scripts/models.roc", "scripts/release.roc", "scripts/release_evidence.roc", "scripts/release_notes.roc", "scripts/serve.roc", "scripts/bench.roc"] {
		step!("roc", ["test", file])?
	}
	# The newest reviewed notes in docs/releases, as the release workflow
	# selects and checks them when no version is requested.
	step!("roc", ["scripts/release_notes.roc"])?
	# Every source component a release records: the Cargo graphs (vendored
	# crates included), the Roc packages and their notices. This reads
	# crates.io and GitHub, and fails where staging a release would.
	step!("roc", ["scripts/release_evidence.roc", "--", "--sources-only"])?
	check_glue!(roc)?
	check_pure_crates!()?
	check_repo_hygiene!()?
	check_docs_hygiene!(roc)?
	# The host is a workspace: the host crate and its pure cores in host/crates.
	step!("cargo", ["fmt", "--manifest-path", "host/Cargo.toml", "--all", "--check"])?
	step!("cargo", ["clippy", "--manifest-path", "host/Cargo.toml", "--locked", "--workspace", "--all-targets", "--", "-D", "warnings"])?
	step!("cargo", ["test", "--manifest-path", "host/Cargo.toml", "--locked", "--workspace"])?
	# `loom` checks the handle heap's lock-free protocols in well under a
	# minute, so it joins the gate (docs/contributing.adoc, "Host crates").
	loom_args = ["test", "--manifest-path", "host/Cargo.toml", "--locked", "--release", "--target-dir", "host/target/loom", "-p", "host-handles", "--test", "loom"]
	run!(command("cargo", loom_args).env("RUSTFLAGS", OsStr.from_str("--cfg loom")), "loom: host-handles")?
	# `loom` also checks the reactor's latch and cancel against completion
	# (about 15 s from a cold target directory). Run all targets (including
	# `--test latch_model`) whenever `host-reactor` declares `loom` under
	# `[target.'cfg(loom)'.dependencies]`, falling back to `--lib` until then.
	reactor_manifest = Path.read_utf8!(Path.utf8("host/crates/host-reactor/Cargo.toml")) ?? ""
	reactor_scope = if (reactor_manifest.contains("[target.'cfg(loom)'.dependencies]")) [] else ["--lib"]
	reactor_loom = ["test", "--manifest-path", "host/Cargo.toml", "--locked", "--release", "--target-dir", "host/target/loom", "-p", "host-reactor"].concat(reactor_scope)
	run!(command("cargo", reactor_loom).env("RUSTFLAGS", OsStr.from_str("--cfg loom")), "loom: host-reactor")?
	step!("cargo", ["fmt", "--manifest-path", "packaging/Cargo.toml", "--check"])?
	step!("cargo", ["clippy", "--manifest-path", "packaging/Cargo.toml", "--locked", "--all-targets", "--", "-D", "warnings"])?
	step!("cargo", ["test", "--manifest-path", "packaging/Cargo.toml", "--locked"])?
	# The programs the Cmd tests start (tests/cmd-fixtures), their own
	# workspace; the host's tests build them on first use.
	step!("cargo", ["fmt", "--manifest-path", "tests/cmd-fixtures/Cargo.toml", "--check"])?
	step!("cargo", ["clippy", "--manifest-path", "tests/cmd-fixtures/Cargo.toml", "--locked", "--all-targets", "--target-dir", "host/target/cmd-fixtures", "--", "-D", "warnings"])?
	for target in windows_targets {
		step!("cargo", ["clippy", "--manifest-path", "host/Cargo.toml", "--locked", "--workspace", "--target", target.rust, "--", "-D", "warnings"])?
	}
	for file in ["platform/main.roc", "cli/main.roc"] {
		step!(roc, ["check", file])?
		step!(roc, ["test", file])?
	}
	step!(roc, ["check", "tests/forged-registration/allowed.roc"])?
	for (file, diagnostic) in forged_registrations {
		refused!(roc, "tests/forged-registration/${file}", diagnostic)?
	}
	can_run_roc_fuzz = supports_roc_fuzz!()
	cmd_tool!("x86_64-windows-gnu")?
	for example in examples {
		app_tool!(roc, "examples/${example}", ["test", "--check"])?
		if can_run_roc_fuzz and example == "files" {
			app_tool!(roc, "examples/${example}", ["fuzz", "--check"])?
		}
	}
	test_star!(roc)?
	app_tool!(roc, bench_app, ["test", "--check"])?
	app_tool!(roc, "bench/tea", ["test", "--check"])?
	for test_app in test_apps {
		app_tool!(roc, test_app, ["test", "--check"])?
	}
	for (dir, specs, variant) in variant_specs {
		app_tool!(roc, dir, ["test", "--check", "--config", variant, "--specs", specs])?
	}
	# Check live spec syntax without opening sockets (`--check` only parses).
	app_tool!(roc, "examples/tcp", ["test", "--check", "--specs", "tests/live"])?
	Ok({})
}

# Every app command fails on Roc warnings (ROC_WINDOWS_STRICT). When
# ROC_WINDOWS_PLATFORM_BUNDLE names a bundle URL, it replaces this
# checkout's platform source, so apps build against one prebuilt host.
app_tool! = |roc, dir, args| run!(app_command!(roc, dir, args), "${dir}: ${Str.join_with(args, " ")}")

app_command! = |roc, dir, args| {
	# The launcher, relative to the app directory `dir` (which is relative
	# to the repository root).
	up = Str.repeat("../", dir.split_on("/").len())
	cmd = command(roc, ["${up}cli/main.roc", "--"].concat(args))
		.cwd(Path.utf8(dir))
		.env("ROC_WINDOWS_ROC", OsStr.from_str(roc))
		.env("ROC_WINDOWS_STRICT", OsStr.from_str("1"))
	if bundle_url!().is_empty() {
		cmd
	} else {
		source = Path.absolute!(Path.utf8("platform/main.roc")).map_ok(Path.display) ?? "platform/main.roc"
		cmd.env("ROC_WINDOWS_PLATFORM_SOURCE", OsStr.from_str(source))
	}
}

bundle_url! = || Env.var_str!("ROC_WINDOWS_PLATFORM_BUNDLE") ?? ""

# With `verify`, every spec step is also compared with a fresh mount of the
# same tree (ROC_WINDOWS_SPEC_VERIFY=fresh). See docs/contributing.adoc.
test_native! = |roc, options, verify| {
	system = System.target!()
	match system.os() {
		Windows(_) => {}
		_ => return Err(WindowsOnly(TestNative))
	}
	native_target = if (options.contains("arm64mingw")) "aarch64-windows-gnu" else "x86_64-windows-gnu"
	cmd_tool!(native_target)?
	mode = if (verify) "fresh" else ""
	for example in examples {
		spec_tool!(roc, "examples/${example}", ["test"].concat(options), mode)?
	}
	# Exercise the decorative shader's system preference independently of
	# the developer's desktop settings during the existing fresh-mount run.
	if verify {
		args = ["test", "--specs", "tests/reduced-motion", "--skip-expects"].concat(options.drop_if(|arg| arg == "--skip-expects"))
		cmd = app_command!(roc, "examples/shaders", args).env("ROC_HOST_ANIMATIONS", "0").env("ROC_WINDOWS_SPEC_VERIFY", "fresh")
		run!(cmd, "examples/shaders: verify reduced motion")?
	}
	for (dir, specs, variant) in variant_specs {
		spec_tool!(roc, dir, ["test", "--config", variant, "--specs", specs].concat(options), mode)?
	}
	for test_app in test_apps {
		spec_tool!(roc, test_app, ["test"].concat(options), mode)?
	}
	Ok({})
}

# Build every app's scenario executable and plans for `target` without
# running them, into `out/scenarios/<app>`, for
# tests/run-staged-scenarios.ps1 on a Windows machine of that architecture.
# Works on any host OS. The apps are the ones test-native runs.
stage_native! = |roc, target, out| {
	cmd_tool!(target.zig)?
	stage! = |dir, args, name| {
		built = "${dir}/build/spec-executables/${target.roc}"
		if Path.exists!(Path.utf8(built)) ?? Bool.False {
			Path.delete_all!(Path.utf8(built)) ? |error| FsFailed({ action: "Could not clean ${built}", detail: Str.inspect(error) })
		}
		app_tool!(roc, dir, ["test"].concat(args).concat(["--stage-native", "--target", target.roc]))?
		copy_tree!(built, "${out}/scenarios/${name}")
	}
	for example in examples.drop_if(|name| name == "bench") {
		stage!("examples/${example}", [], "examples/${example}")?
	}
	for test_app in test_apps {
		stage!(test_app, [], test_app)?
	}
	# A variant's specs get their own folder so they don't collide with the
	# release variant's executable and plans; app-dir.txt names the app's
	# working directory.
	for (dir, specs, variant) in variant_specs {
		name = "${dir}-${variant}"
		stage!(dir, ["--config", variant, "--specs", specs], name)?
		write_text!("${out}/scenarios/${name}/app-dir.txt", "${dir}\n")?
	}
	Ok({})
}

# The apps tests/accessibility/run.ps1 probes by default, in its order;
# keep the two lists in step.
accessibility_apps = [
	("counter", "examples/counter"),
	("media-player", "examples/media-player"),
	("todos", "tests/todos-fixture"),
	("files", "examples/files"),
	("http", "examples/http"),
	("workers", "tests/workers-fixture"),
	("progress", "tests/accessibility/progress"),
	("fluent", "examples/fluent"),
	("graphics", "examples/graphics"),
	("business-dashboard", "examples/business-dashboard"),
	("virtual-grid", "tests/accessibility/virtual-grid"),
]

# Build the accessibility probe apps, and a freshly generated Aurora,
# for `target` into `out/accessibility/<name>` for `run.ps1 -BuiltApps` on a
# Windows machine of that architecture. Works on any host OS.
stage_accessibility! = |roc, target, out| {
	for (name, dir) in accessibility_apps {
		app_tool!(roc, dir, ["build", "--target", target.roc, "--profile", "dev"])?
		copy_tree!("${dir}/build/${target.roc}", "${out}/accessibility/${name}")?
	}
	generated = "build/accessibility-stage/media-player"
	if Path.exists!(Path.utf8(generated)) ?? Bool.False {
		Path.delete_all!(Path.utf8(generated)) ? |error| FsFailed({ action: "Could not clean ${generated}", detail: Str.inspect(error) })
	}
	step!(roc, ["cli/main.roc", "--", "init", "--platform", "platform/main.roc", generated])?
	app_tool!(roc, generated, ["build", "--target", target.roc, "--profile", "dev"])?
	copy_tree!("${generated}/build/${target.roc}", "${out}/accessibility/fresh-player")
}

# Copy the directory `source` into `destination`, recursively.
copy_tree! = |source, destination| {
	mkdir!(destination)?
	entries = Path.list!(Path.utf8(source)) ? |error| FsFailed({ action: "Could not list ${source}", detail: Str.inspect(error) })
	for entry in entries {
		name = Path.filename(entry).map_ok(Path.display) ? |_| FsFailed({ action: "Could not name an entry of ${source}", detail: Path.display(entry) })
		if Path.is_dir!(entry) ?? Bool.False {
			copy_tree!("${source}/${name}", "${destination}/${name}")?
		} else {
			copy!("${source}/${name}", "${destination}/${name}")?
		}
	}
	Ok({})
}

spec_tool! = |roc, dir, args, mode| {
	cmd = app_command!(roc, dir, args).env("ROC_WINDOWS_SPEC_VERIFY", OsStr.from_str(mode))
	run!(cmd, "${dir}: ${Str.join_with(args, " ")}")
}

test_accessibility! = |roc, options| {
	system = System.target!()
	match system.os() {
		Windows(_) => step!("powershell.exe", ["-NoProfile", "-File", "tests/accessibility/run.ps1", "-Roc", roc].concat(options))
		_ => Err(WindowsOnly(TestAccessibility))
	}
}

check_glue! = |roc| {
	main_roc = Path.read_utf8!(Path.utf8("platform/main.roc")) ? |err| FsFailed({ action: "Could not read platform/main.roc", detail: Str.inspect(err) })
	abi_rs = Path.read_utf8!(Path.utf8("host/src/roc_platform_abi.rs")) ? |err| FsFailed({ action: "Could not read host/src/roc_platform_abi.rs", detail: Str.inspect(err) })
	problems = glue_symbol_problems(main_roc, abi_rs)
	if !problems.is_empty() {
		return Err(GlueAbiMismatch(problems))
	}
	_ = Stdout.line!("+ glue ABI parity OK (${glue_main_symbols(main_roc).len().to_str()} provides/hosted symbols match host/src/roc_platform_abi.rs)")
	# TODO(glue-memory-divergence)
	if (Env.var_str!("ROC_WINDOWS_RUN_GLUE") ?? "") == "1" {
		spec = Env.var_str!("ROC_WINDOWS_GLUE_SPEC") ?? "host/glue/RustGlue.roc"
		step!("roc-stable", ["scripts/check_glue.roc", "--", "--roc", roc, "--spec", spec])
	} else {
		Ok({})
	}
}

glue_main_symbols : Str -> List(Str)
glue_main_symbols = |main_roc| {
	lines = main_roc.replace_each("\r\n", "\n").split_on("\n")
	var $section = None
	var $symbols = []
	for raw in lines {
		trimmed = raw.trim()
		if trimmed == "provides {" {
			$section = Provides
		} else if trimmed == "hosted {" {
			$section = Hosted
		} else if trimmed == "}" {
			$section = None
		} else if $section != None and trimmed.starts_with("\"roc_") {
			match trimmed.drop_prefix("\"").split_first("\"") {
				Ok({ before, .. }) if !$symbols.contains(before) => {
					$symbols = $symbols.append(before)
				}
				_ => {}
			}
		}
	}
	$symbols
}

glue_abi_entrypoints : Str -> List(Str)
glue_abi_entrypoints = |abi_rs| {
	runtime_helpers = [
		"roc_alloc",
		"roc_realloc",
		"roc_dealloc",
		"roc_dbg",
		"roc_crashed",
		"roc_expect_failed",
		"roc_erased_callable_allocate",
		"roc_erased_callable_capture_ptr",
		"roc_erased_callable_payload_ptr",
		"roc_erased_callable_payload_size",
	]
	var $symbols = []
	for raw in abi_rs.replace_each("\r\n", "\n").split_on("\n") {
		trimmed = raw.trim()
		if trimmed.starts_with("pub ") and trimmed.contains("fn roc_") {
			match trimmed.split_first("fn ") {
				Ok({ after, .. }) => match after.split_first("(") {
					Ok({ before: name, .. }) if name.starts_with("roc_") and !name.ends_with("_owned") and !runtime_helpers.contains(name) and !$symbols.contains(name) => {
						$symbols = $symbols.append(name)
					}
					_ => {}
				}
				Err(_) => {}
			}
		}
	}
	$symbols
}

glue_symbol_problems : Str, Str -> List(Str)
glue_symbol_problems = |main_roc, abi_rs| {
	main_syms = glue_main_symbols(main_roc)
	abi_syms = glue_abi_entrypoints(abi_rs)
	var $problems = []
	if main_syms.is_empty() {
		$problems = $problems.append("  platform/main.roc declares no provides or hosted symbols")
	}
	for sym in main_syms {
		if !abi_syms.contains(sym) {
			$problems = $problems.append("  platform/main.roc symbol ${sym} is missing from host/src/roc_platform_abi.rs")
		}
	}
	for sym in abi_syms {
		if !main_syms.contains(sym) {
			$problems = $problems.append("  host/src/roc_platform_abi.rs declares ${sym}, which is not in platform/main.roc provides/hosted")
		}
	}
	$problems
}

expect {
	sample_main =
		\\platform ""
		\\	provides {
		\\		"roc_engine_init": init_for_host!,
		\\	}
		\\	hosted {
		\\		"roc_audio_open": AudioHost.open!,
		\\	}
	sample_abi =
		\\pub fn roc_alloc(size: usize, alignment: u32) -> *mut c_void;
		\\pub fn roc_engine_init() -> u32;
		\\pub fn roc_audio_open() -> u32;
		\\pub unsafe fn roc_engine_init_owned() -> u32;
	glue_symbol_problems(sample_main, sample_abi) == []
		and glue_symbol_problems("${sample_main}\n\thosted {\n\t\t\"roc_missing\": x,\n\t}", sample_abi).len() == 1
		and glue_symbol_problems(sample_main, "${sample_abi}\npub fn roc_stale_extra();").len() == 1
}

pure_crates = ["host-a11y", "host-cmd", "host-desktop", "host-handles", "host-net", "host-policy", "host-reactor", "host-scene", "host-scheduler", "host-spec-io"]

# Pure workspace cores must never depend on `windows` or `windows-sys`
# (directly or transitively) so they stay testable on every host OS.
check_pure_crates! = || {
	_ = Stdout.line!("+ pure workspace crates do not depend on windows or windows-sys")
	pkg_args = pure_crates.fold([], |acc, crate| acc.concat(["-p", crate]))
	args = ["tree", "--manifest-path", "host/Cargo.toml", "--locked"].concat(pkg_args).concat(["--edges", "normal", "--prefix", "none"])
	output = command("cargo", args).capture!() ? |error| PureCrateDepsFailed(Str.inspect(error))
	bad = pure_crate_violations(output)
	if (bad.is_empty()) Ok({}) else Err(PureCrateViolations(bad))
}

pure_crate_violations : Str -> List(Str)
pure_crate_violations = |tree|
	tree
		.split_on("\n")
		.map(|line| line.trim().split_on(" ").first() ?? "")
		.keep_if(|name| name == "windows" or name == "windows-sys" or name.starts_with("windows-"))

expect pure_crate_violations("host-cmd v0.1.0\nhost-net v0.1.0\n") == []
expect pure_crate_violations("host-cmd v0.1.0\nwindows-sys v0.61.2\nwindows v0.62.2\n") == ["windows-sys", "windows"]

hygiene_extensions = [".roc", ".rs", ".toml", ".adoc", ".md", ".yml", ".yaml", ".scm", ".qnt", ".ps1", ".c", ".rc", ".json", ".txt"]

internal_dir_prefix = Str.concat("docs/", "internal/")

design_proposals_prefix = Str.concat("docs/design/", "proposals")

design_fluent_prefix = Str.concat("docs/design/", "fluent")

wip_dir_prefix = Str.concat("wip", "/")

windows_users_bs = Str.concat("c:\\", "users\\")

windows_users_fs = Str.concat("c:/", "users/")

synthetic_users = ["alice", "bob", "me", "user", "example", "yourname"]

# Tracked source and doc files must not leak personal Windows user paths or
# reference removed design directories. Once the internal scratch directory is
# removed, tracked files must not reference it or the untracked scratch
# directory either (`platform/` and `cli/` are enforced unconditionally).
check_repo_hygiene! = || {
	_ = Stdout.line!("+ repo hygiene (no leaked personal paths or stale internal refs)")
	listed = command("git", ["ls-files"]).capture!() ? |error| ListTrackedFilesFailed(Str.inspect(error))
	internal_removed = !(Path.exists!(Path.utf8(Str.concat("docs/", "internal"))) ?? Bool.False)
	files = listed
		.replace_each("\r\n", "\n")
		.split_on("\n")
		.map(Str.trim)
		.keep_if(|file| !file.is_empty() and !file.starts_with(internal_dir_prefix) and hygiene_extensions.any(|ext| file.ends_with(ext)))
	var $problems = []
	for file in files {
		if Path.is_file!(Path.utf8(file)) ?? Bool.False {
			contents = Path.read_utf8!(Path.utf8(file)) ?? ""
			check_internal = internal_removed or file.starts_with("platform/") or file.starts_with("cli/")
			$problems = $problems.concat(hygiene_issues(file, contents, check_internal))
		}
	}
	if ($problems.is_empty()) Ok({}) else Err(RepoHygieneFailed($problems))
}

hygiene_issues : Str, Str, Bool -> List(Str)
hygiene_issues = |file, contents, check_internal| {
	var $issues = []
	if has_personal_user_path(contents) {
		$issues = $issues.append("  ${file}: contains a personal Windows user path")
	}
	if contents.contains(design_proposals_prefix) {
		$issues = $issues.append("  ${file}: references ${design_proposals_prefix}")
	}
	if contents.contains(design_fluent_prefix) {
		$issues = $issues.append("  ${file}: references ${design_fluent_prefix}")
	}
	if check_internal and contents.contains(internal_dir_prefix) {
		$issues = $issues.append("  ${file}: references ${internal_dir_prefix}")
	}
	if check_internal and has_wip_ref(contents) {
		$issues = $issues.append("  ${file}: references ${wip_dir_prefix}")
	}
	$issues
}

ascii_lower : Str -> Str
ascii_lower = |value|
	Str.from_utf8_lossy(value.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))

has_personal_user_path : Str -> Bool
has_personal_user_path = |contents| {
	lower = ascii_lower(contents)
	has_non_synthetic_user(lower, windows_users_bs) or has_non_synthetic_user(lower, windows_users_fs)
}

has_non_synthetic_user : Str, Str -> Bool
has_non_synthetic_user = |lower, marker|
	lower.split_on(marker).drop_first(1).any(
		|rest| {
			user = user_segment(rest)
			!user.is_empty() and !synthetic_users.contains(user)
		},
	)

user_segment : Str -> Str
user_segment = |rest| {
	var $bytes = []
	for byte in rest.to_utf8() {
		if ['\\', '/', '"', '\'', '`', ' ', '\t', '\r', '\n', ')', ']', ',', ';'].contains(byte) {
			break
		}
		$bytes = $bytes.append(byte)
	}
	Str.from_utf8_lossy($bytes)
}

has_wip_ref : Str -> Bool
has_wip_ref = |contents| {
	parts = contents.split_on(wip_dir_prefix)
	if (parts.len() <= 1) return Bool.False
	parts.drop_last(1).any(
		|before| match before.to_utf8().last() {
			Err(_) => Bool.True
			Ok(byte) => [' ', '\t', '\r', '\n', '`', '"', '\'', '(', '[', '<'].contains(byte)
		},
	)
}

expect !has_personal_user_path("${windows_users_bs}alice\\Docs and ${windows_users_bs}me\\AppData")
expect has_personal_user_path("${windows_users_bs}jdoe\\Documents\\repo")
expect has_personal_user_path("${windows_users_fs}jdoe/file.txt")
expect has_wip_ref("See `${wip_dir_prefix}worker-design.md`")
expect has_wip_ref("${wip_dir_prefix}notes.md")
expect !has_wip_ref("equip/tools")
expect hygiene_issues("platform/Cmd.roc", "clean", Bool.True) == []
expect hygiene_issues("docs/a.adoc", "See ${internal_dir_prefix}x.md", Bool.True).len() == 1
expect hygiene_issues("docs/a.adoc", "See ${design_proposals_prefix}/x.md", Bool.False).len() == 1
expect hygiene_issues("host/src/scene/mod.rs", "See ${design_fluent_prefix}/x.md", Bool.False).len() == 1

ui_internal_leaks = ["encode_a11y_announce", "announce_attr", "with_raster_binding", "surface_input"]

# Check the same generated pages that carry the curated search index.
check_docs_hygiene! = |roc| {
	out_dir = "build/docs-hygiene"
	out_path = Path.utf8(out_dir)
	if Path.exists!(out_path) ?? Bool.False {
		Path.delete_all!(out_path) ? |error| FsFailed({ action: "Could not refresh ${out_dir}", detail: Str.inspect(error) })
	}
	step!(roc, ["docs", "--output=${out_dir}", "--search-config=docs/search-config.tsv", "platform/main.roc"])?
	entries = Path.list!(out_path) ? |error| FsFailed({ action: "Could not list ${out_dir}", detail: Str.inspect(error) })
	var $modules = []
	for entry in entries {
		if Path.is_dir!(entry) ?? Bool.False {
			match Path.filename(entry).map_ok(Path.display) {
				Ok(name) if !name.is_empty() => {
					$modules = $modules.append(name)
				}
				_ => {}
			}
		}
	}
	modules = $modules
	var $problems = []
	if modules.is_empty() {
		$problems = $problems.append("  no exposed module documentation directories were generated")
	}
	var $targets = Set.empty()
	var $links = Set.empty()
	for mod_name in modules {
		page_path = "${out_dir}/${mod_name}/index.html"
		html = Path.read_utf8!(Path.utf8(page_path)) ? |error| FsFailed({ action: "Could not read ${page_path}", detail: Str.inspect(error) })
		$problems = $problems.concat(docs_module_issues(mod_name, html, modules))
		$problems = $problems.concat(docs_entry_issues(mod_name, html))
		for id in docs_attributes(html, "id") {
			$targets = $targets.insert("${mod_name}/#${id}")
		}
		for link in docs_fragment_links(mod_name, html) {
			$links = $links.insert(link)
		}
	}
	for link in $links.to_list() {
		if !$targets.contains(link) {
			$problems = $problems.append("  no generated documentation target for ${link}")
		}
	}
	if (!$problems.is_empty()) return Err(DocsHygieneFailed($problems))
	check_docs_examples!(roc, out_dir)?
	Path.delete_all!(out_path) ? |error| FsFailed({ action: "Could not clean ${out_dir}", detail: Str.inspect(error) })
	Ok({})
}

# Read examples directly from the manual and doc comments. The template
# supplies imports, state and callbacks for blocks that are fragments.
check_docs_examples! = |roc, out_dir| {
	template = read_docs_source!("scripts/docs-examples.roc.in")?
	var $lines = []
	for line in template.split_on("\n") {
		match line.split_on("# snippet ") {
			[indent, selector] => {
				parts = selector.split_on(" ")
				path = parts.first() ?? ""
				needle = Str.join_with(parts.drop_first(1), " ")
				source = read_docs_source!(path)?
				block = docs_example(source, path.ends_with(".roc"), needle) ? |_| DocsHygieneFailed(["  expected one Roc example in ${path} containing '${needle}'"])
				$lines = $lines.append("${indent}${block.replace_each("\n", "\n${indent}")}")
			}
			_ => {
				$lines = $lines.append(line)
			}
		}
	}
	app_path = "${out_dir}/examples.roc"
	write_text!(app_path, Str.join_with($lines, "\n"))?
	step!(roc, ["check", app_path])
}

read_docs_source! = |path| {
	raw = Path.read_utf8!(Path.utf8(path)) ? |error| FsFailed({ action: "Could not read ${path}", detail: Str.inspect(error) })
	Ok(raw.replace_each("\r\n", "\n"))
}

docs_example : Str, Bool, Str -> Try(Str, [MissingOrAmbiguous])
docs_example = |source, is_comment, needle| {
	(text, opening, closing) = if is_comment {
		(source.replace_each("\t## ", ""), "```roc\n", "\n```")
	} else {
		(source, "[source,roc]\n----\n", "\n----")
	}
	var $found = []
	for rest in text.split_on(opening).drop_first(1) {
		match rest.split_on(closing) {
			[block, _, ..] if block.contains(needle) => {
				$found = $found.append(block)
			}
			_ => {}
		}
	}
	match $found {
		[one] => Ok(one)
		_ => Err(MissingOrAmbiguous)
	}
}

## Reject ambiguous selectors and exclude prose outside the fences.
expect {
	block = "[source,roc]\n----\nvalue = 42\n----\nprose"
	comment = "\t## ```roc\n\t## value = 42\n\t## ```"
	docs_example(comment, Bool.True, "value") == Ok("value = 42")
		and docs_example(block, Bool.False, "prose") == Err(MissingOrAmbiguous)
		and docs_example("${block}\n${block}", Bool.False, "value") == Err(MissingOrAmbiguous)
}

docs_attributes : Str, Str -> List(Str)
docs_attributes = |html, name|
	html.split_on(" ${name}=\"").drop_first(1).map(|rest| rest.split_on("\"").first() ?? "")

docs_fragment_links : Str, Str -> List(Str)
docs_fragment_links = |mod_name, html| {
	var $links = []
	for href in docs_attributes(html, "href") {
		if href.starts_with("#") {
			$links = $links.append("${mod_name}/${href}")
		} else if href.starts_with("../") and href.contains("/#") {
			$links = $links.append(href.drop_prefix("../"))
		}
	}
	$links
}

# Splitting at each opening article keeps a nested method's description
# from counting as documentation for its parent type.
docs_entry_issues : Str, Str -> List(Str)
docs_entry_issues = |mod_name, html| {
	entries = html.split_on("<article class=\"entry ").drop_first(1)
	if (entries.is_empty()) return ["  ${mod_name}: could not find roc docs entries"]
	var $issues = []
	for entry in entries {
		id = docs_attributes(entry, "id").first() ?? ""
		derived = [".is_eq", ".to_hash", ".encoder_for", ".parser_for"].any(|suffix| id.ends_with(suffix))
		if id.is_empty() {
			$issues = $issues.append("  ${mod_name}: generated entry has no id")
		} else if !derived and !entry.contains("<div class=\"entry-doc\">") {
			$issues = $issues.append("  ${id}: add a ## description")
		}
	}
	$issues
}

## Local and sibling links use the same path as their generated targets.
expect {
	html = "<a href=\"#A.x\"></a><a href=\"../B/#B.y\"></a><a href=\"https://example.org/#z\"></a>"
	docs_fragment_links("A", html) == ["A/#A.x", "B/#B.y"]
}

## A documented method cannot mask its undocumented type. Skip compiler-generated methods.
expect {
	parent = "<article class=\"entry entry-type\" id=\"A.T\">"
	child = "<article class=\"entry entry-value\" id=\"A.T.make\"><div class=\"entry-doc\">Create.</div></article>"
	derived = "<article class=\"entry entry-value\" id=\"A.T.is_eq\"></article>"
	docs_entry_issues("A", "${parent}${child}${derived}</article>") == ["  A.T: add a ## description"]
}

docs_module_issues : Str, Str, List(Str) -> List(Str)
docs_module_issues = |mod_name, html, all_modules| {
	var $issues = []
	has_sidebar_value = html.contains("class=\"sidebar-value\" href=\"../${mod_name}/#${mod_name}.")
	has_sidebar_type = html.contains("class=\"sidebar-type-name\" href=\"../${mod_name}/#${mod_name}.")
	if !has_sidebar_value and !has_sidebar_type {
		$issues = $issues.append("  ${mod_name}: module has 0 sidebar entries in roc docs")
	}
	doc_section = match html.split_on("<div class=\"module-doc\">") {
		[_, rest, ..] => rest.split_on("</div>").first() ?? ""
		_ => ""
	}
	if !doc_section.contains("When to use:") or !doc_section.contains("Where to start:") {
		$issues = $issues.append("  ${mod_name}: module doc header must include both 'When to use:' and 'Where to start:'")
	}
	for other in all_modules {
		if other != mod_name {
			dead_plain = "<strong>${other}</strong> : <span class=\"type\">${other}</span>"
			dead_linked = "href=\"#${mod_name}.${other}\" class=\"entry-name-link\"><strong>${other}</strong></a> : <span class=\"type\">${other}</span>"
			if html.contains(dead_plain) or html.contains(dead_linked) {
				$issues = $issues.append("  ${mod_name}: contains unexpanded exposed-module alias '${other} : ${other}'")
			}
		}
	}
	if mod_name == "Ui" {
		for leak in ui_internal_leaks {
			if html.contains("id=\"Ui.${leak}\"") {
				$issues = $issues.append("  Ui: exposes internal helper '${leak}'")
			}
		}
	}
	$issues
}

expect {
	good = "<a class=\"sidebar-value\" href=\"../Ui/#Ui.window\">window</a><div class=\"module-doc\"><strong>When to use:</strong> x <strong>Where to start:</strong> y</div>"
	nested_same_name = "<a class=\"sidebar-type-name\" href=\"../Advanced/#Advanced.Wire\">Wire</a><div class=\"module-doc\"><strong>When to use:</strong> x <strong>Where to start:</strong> y</div><a href=\"#Advanced.Wire.Format\" class=\"entry-name-link\"><strong>Format</strong></a> : <span class=\"type\">Format</span>"
	empty = "<div class=\"module-doc\"><strong>When to use:</strong> x <strong>Where to start:</strong> y</div>"
	dead = "<a class=\"sidebar-value\" href=\"../Win/#Win.asset\">asset</a><div class=\"module-doc\"><strong>When to use:</strong> x <strong>Where to start:</strong> y</div><strong>Ui</strong> : <span class=\"type\">Ui</span>"
	dead_top_linked = "<a class=\"sidebar-value\" href=\"../Charts/#Charts.line_chart\">line_chart</a><div class=\"module-doc\"><strong>When to use:</strong> x <strong>Where to start:</strong> y</div><a href=\"#Charts.Format\" class=\"entry-name-link\"><strong>Format</strong></a> : <span class=\"type\">Format</span>"
	leaked = "${good}<article id=\"Ui.surface_input\"></article>"
	docs_module_issues("Ui", good, ["Ui", "Win"]) == []
		and docs_module_issues("Advanced", nested_same_name, ["Advanced", "Format"]) == []
		and docs_module_issues("Layout", empty, ["Layout"]).len() == 1
		and docs_module_issues("Win", dead, ["Ui", "Win"]).len() == 1
		and docs_module_issues("Charts", dead_top_linked, ["Charts", "Format"]).len() == 1
		and docs_module_issues("Ui", leaked, ["Ui"]).len() == 1
}

# Cross-build every app with the Roc dev backend. With a bundle URL in
# ROC_WINDOWS_PLATFORM_BUNDLE the apps use its hosts, so none are built here.
build! = |roc| {
	if bundle_url!().is_empty() {
		hosts!()?
	}
	cmd_tool!("x86_64-windows-gnu")?
	for target in windows_targets {
		for example in examples {
			app_tool!(roc, "examples/${example}", ["build", "--target", target.roc, "--profile", "dev"])?
		}
		# The benchmark runs only locally on x64, so it is not built for ARM64.
		if target.roc == "x64mingw" {
			app_tool!(roc, bench_app, ["build", "--target", target.roc, "--profile", "dev"])?
			app_tool!(roc, "bench/tea", ["build", "--target", target.roc, "--profile", "dev"])?
		}
		for test_app in test_apps {
			app_tool!(roc, test_app, ["build", "--target", target.roc, "--profile", "dev"])?
		}
	}
	# The dev backend links every host feature. Audit optional imports in
	# optimized apps, including a fixture that calls both launch APIs without grants.
	for example in ["counter", "http", "files", "tcp", "system-monitor", "terminal-workspace", "media-player", "shaders", "database-browser", "device-configurator", "business-dashboard"] {
		app_tool!(roc, "examples/${example}", ["build", "--target", "x64mingw", "--profile", "size"])?
		check_linked_features!("examples/${example}/build/x64mingw/${example}.exe", example)?
	}
	for fixture in ["cmd-ungranted", "video-ungranted", "cmd-app", "native-input", "desktop-features"] {
		app_tool!(roc, "tests/${fixture}", ["build", "--target", "x64mingw", "--profile", "size"])?
		check_linked_features!("tests/${fixture}/build/x64mingw/${fixture}.exe", fixture)?
	}
	Ok({})
}

contains_utf16le : List(U8), Str -> Bool
contains_utf16le = |haystack, ascii_needle| {
	needle = ascii_needle.to_utf8().fold([], |acc, b| acc.append(b).append(0))
	nlen = needle.len()
	if nlen == 0 or nlen > haystack.len() {
		return Bool.False
	}
	limit = haystack.len() - nlen + 1
	var $i = 0.U64
	while $i < limit {
		if haystack.get($i) == needle.get(0) and haystack.sublist({ start: $i, len: nlen }) == needle {
			return Bool.True
		}
		$i = $i + 1
	}
	Bool.False
}

check_linked_features! = |path, example| {
	bytes = Path.read_bytes!(Path.utf8(path)) ? |error| ReadPeFailed({ path, detail: Str.inspect(error) })
	pe = pe_number(bytes, 60, 4)
	header = pe + 24
	if bytes.sublist({ start: pe, len: 4 }) != [80, 69, 0, 0] or pe_number(bytes, pe + 12, 8) != 0 {
		return Err(InvalidShippingPe(path))
	}
	dlls = pe_imports(bytes, pe, pe_number(bytes, header + 120, 4)) ? |error| PeImportsFailed({ path, error })
	if dlls.contains("winhttp.dll") != (example == "http") {
		return Err(UnexpectedWinHttpImports(path))
	}
	if dlls.contains("d3d11.dll") != ["files", "workers-fixture", "app", "shaders", "media-player"].contains(example) {
		return Err(UnexpectedD3dImports(path))
	}
	# Sockets and TLS are reached only from `Tcp` / `Grants.tcp` (D11): only the apps
	# that use it (the TCP example and `tests/native-input`) import Winsock,
	# SChannel and CryptoAPI.
	tcp = ["native-input", "tcp"].contains(example)
	for dll in ["ws2_32.dll", "secur32.dll", "crypt32.dll"] {
		if dlls.contains(dll) != tcp {
			return Err(UnexpectedTcpImports({ dll, path }))
		}
	}
	for dll in ["iphlpapi.dll", "dxgi.dll", "pdh.dll"] {
		if dlls.contains(dll) != (example == "system-monitor") {
			return Err(UnexpectedDesktopImports({ name: dll, path }))
		}
	}
	# Every app imports kernel32. Check individual functions to distinguish
	# shared process support from the ConPTY entry points.
	text = Str.from_utf8_lossy(bytes)
	# SetupAPI and HID resolve at run time. Check their export names as
	# well as the serial and notification imports retained by the linker.
	for name in ["SetupDiGetClassDevsW", "HidD_GetAttributes", "HidD_GetFeature", "SetCommState", "RegisterDeviceNotificationW", "UnregisterDeviceNotification"] {
		if text.contains(name) != (example == "device-configurator") {
			return Err(UnexpectedDeviceImports({ name, path }))
		}
	}
	# Both media backends load System32 exports dynamically. An optimized
	# binary includes only the entry points for the grants it requested.
	for (name, granted) in [
		("MFStartup", example == "media-player"),
		("MFCreateSourceReaderFromByteStream", example == "media-player"),
		("AvSetMmThreadCharacteristicsW", example == "media-player"),
		("MFCreateDXGIDeviceManager", example == "media-player"),
	] {
		if text.contains(name) != granted {
			return Err(UnexpectedDesktopImports({ name, path }))
		}
	}
	cmd = ["native-input", "cmd-app", "terminal-workspace"].contains(example)
	for name in ["CreateProcessW", "CreateJobObjectW", "CreateNamedPipeW"] {
		if text.contains(name) != cmd {
			return Err(UnexpectedProcessImports({ name, path }))
		}
	}
	for name in ["CreatePseudoConsole", "ResizePseudoConsole", "ClosePseudoConsole"] {
		if text.contains(name) != (example == "terminal-workspace") {
			return Err(UnexpectedProcessImports({ name, path }))
		}
	}
	# Windows desktop integration features (Tray, Notifications, Print,
	# SingleInstance) are independently vtable-gated behind their respective
	# `Grants.*` entries (D11): each binary may link only the desktop features
	# it explicitly grants, while `counter`, `http`, `tcp`, and `native-input`
	# must dead-strip all four.
	has_tray = example == "desktop-features"
	has_notifications = example == "desktop-features"
	has_print = ["desktop-features", "files"].contains(example)
	has_single_instance = ["desktop-features", "files", "cmd-app"].contains(example)
	if dlls.contains("comdlg32.dll") != has_print {
		return Err(UnexpectedDesktopImports({ name: "comdlg32.dll", path }))
	}
	if text.contains("Shell_NotifyIconW") != has_tray {
		return Err(UnexpectedDesktopImports({ name: "Shell_NotifyIconW", path }))
	}
	if text.contains("SetCurrentProcessExplicitAppUserModelID") != has_notifications {
		return Err(UnexpectedDesktopImports({ name: "SetCurrentProcessExplicitAppUserModelID", path }))
	}
	for name in ["PrintDlgExW", "StartDocW"] {
		if text.contains(name) != has_print {
			return Err(UnexpectedDesktopImports({ name, path }))
		}
	}
	for name in ["CreateMutexExW", "AllowSetForegroundWindow"] {
		if text.contains(name) != has_single_instance {
			return Err(UnexpectedDesktopImports({ name, path }))
		}
	}
	toast_present = text.contains("ToastNotificationManager") or contains_utf16le(bytes, "ToastNotificationManager")
	if toast_present != has_notifications {
		return Err(UnexpectedDesktopImports({ name: "ToastNotificationManager", path }))
	}
	Ok({})
}

# The Cmd fixture runs a console tool built from tests/cmd-app/tool with
# the pinned Zig. It is built here for `zig_target`, never checked in: the
# output path is git-ignored, and every task that checks, builds or runs the
# apps builds it first.
cmd_tool! = |zig_target| {
	step!("zig", ["cc", "-target", zig_target, "-Os", "-s", "tests/cmd-app/tool/progress.c", "-o", "tests/cmd-app/assets/progress.exe"])
}

pe_imports : List(U8), U64, U64 -> Try(List(Str), PeImportError)
pe_imports = |bytes, pe, imports_rva| {
	count = pe_number(bytes, pe + 6, 2)
	table = pe + 24 + pe_number(bytes, pe + 20, 2)
	if count == 0 or count > 96 or table + 40 * count > bytes.len() or imports_rva == 0 {
		return Err(InvalidTable)
	}
	var $sections = []
	for index in (0.U64).until(count) {
		at = table + 40 * index
		$sections = $sections.append({ rva: pe_number(bytes, at + 12, 4), size: pe_number(bytes, at + 16, 4), offset: pe_number(bytes, at + 20, 4) })
	}
	sections = $sections
	locate = |rva| sections.find_first(|section| rva >= section.rva and rva - section.rva < section.size).map_ok(|section| section.offset + rva - section.rva)
	start = locate(imports_rva) ? |_| ImportsOutsideSections
	var $dlls = []
	for index in (0.U64).until(128) {
		descriptor = start + 20 * index
		if (descriptor + 20 > bytes.len()) return Err(TruncatedTable)
		name = pe_number(bytes, descriptor + 12, 4)
		if (name == 0) return Ok($dlls)
		offset = locate(name) ? |_| NameOutsideSections
		field = bytes.sublist({ start: offset, len: 128 })
		if (!field.contains(0)) return Err(UnterminatedName)
		$dlls = $dlls.append(Str.from_utf8_lossy(field.split_on(0).first() ?? []))
	}
	Err(MissingTerminator)
}

pe_number : List(U8), U64, U64 -> U64
pe_number = |bytes, at, width|
	bytes.sublist({ start: at, len: width }).fold({ value: 0.U64, shift: 0.U8 }, |acc, byte| { value: acc.value + byte.to_u64().shl_wrap(acc.shift), shift: acc.shift + 8 }).value

check_zig_version! = || {
	version = command("zig", ["version"]).capture!() ? |error| ZigVersionReadFailed(Str.inspect(error))
	if (Str.trim(version) == zig_version) Ok({}) else Err(WrongZigVersion)
}

## Return the subset of `names` not yet staged under `platform/targets/<target_roc>`.
missing_target_inputs! : Str, List(Str) => List(Str)
missing_target_inputs! = |target_roc, names| {
	var $missing = []
	for name in names {
		exists = Path.exists!(Path.utf8(target_input_path(target_roc, name))) ?? Bool.False
		if !exists {
			$missing = $missing.append(name)
		}
	}
	$missing
}

hosts! = || {
	check_zig_version!()?
	for target in windows_targets {
		stage!(target)?
	}
	Ok({})
}

## Build `libhost.a` and the compiled Windows manifest for one target.
build_host_target! = |target| {
	dir = "platform/targets/${target.roc}"
	mkdir!(dir)?
	step!("cargo", ["rustc", "--manifest-path", "host/Cargo.toml", "--lib", "--crate-type=staticlib", "--release", "--locked", "--target", target.rust, "--", "-D", "warnings"])?
	copy!("host/target/${target.rust}/release/libroc_native_windows.a", target_input_path(target.roc, "libhost.a"))?
	resource = command("zig", ["rc", "windows.rc", "../../${target_input_path(target.roc, "windows.res")}"]).cwd(Path.utf8("host/windows"))
	# The resource compiler resolves the manifest relative to the source's directory.
	run!(resource, "compile the Windows manifest for ${target.roc}")
}

## Stage `crt2.obj` and `runtime.lib` from Zig's bundled GNU runtime for one target.
stage_runtime_target! = |target| {
	dir = "platform/targets/${target.roc}"
	scratch = "build/link-inputs/${target.roc}"
	mkdir!(dir)?
	mkdir!(scratch)?
	_ = Stdout.line!("+ stage Windows runtime inputs for ${target.roc}")
	probe_args = ["cc", "-target", target.zig, "-O2", "-fno-sanitize=all", "-s", "-v", "-mwindows", "host/windows/link_probe.c", "-o", "${scratch}/probe.exe"]
	libraries = ["unwind", "comctl32", "comdlg32", "ole32", "oleaut32", "shell32", "user32", "gdi32", "winhttp", "bcrypt", "windowscodecs", "d3d11", "uiautomationcore", "oleacc", "dwmapi", "usp10", "shlwapi", "ws2_32", "advapi32", "secur32", "crypt32", "ntdll", "userenv", "psapi", "iphlpapi", "dxgi", "pdh", "api-ms-win-core-winrt-l1-1-0", "api-ms-win-core-winrt-string-l1-1-0"]
	probe = command("zig", probe_args.concat(libraries.map(|name| "-l${name}")))
		.env("ZIG_GLOBAL_CACHE_DIR", OsStr.from_str(zig_probe_cache))
		.stdout(Null)
		.stderr(Capture)
		.output_limit(MaxBytes(16_000_000))
		.run!() ? |error| ZigProbeRunFailed(Str.inspect(error))
	trace = Str.from_utf8(probe.stderr_bytes) ? |_| ZigProbeInvalidUtf8
	if (probe.status != Exited(0)) return Err(ZigProbeFailed(trace))
	link = trace.split_on("\n").find_first(|line| line.starts_with("lld-link ")) ? |_| MissingLldLink
	files = link_files(link)
	crt = files.find_first(|file| file.name == "crt2.obj") ? |_| MissingStartupObject
	copy!(crt.path, target_input_path(target.roc, "crt2.obj"))?
	archives = files.keep_if(|file| file.name.ends_with(".lib"))
	for required in ["libmingw32.lib", "unwind.lib"] {
		if (!archives.any(|file| file.name == required)) return Err(MissingRequiredArchive(required))
	}
	for library in archives {
		copy!(library.path, "${scratch}/${library.name}")?
	}
	# Add archives in reverse here because MRI's ADDLIB prepends members.
	commands = archives.fold([], |all, file| ["ADDLIB ${file.name}"].concat(all))
	mri = Str.join_with(["CREATE runtime.lib"].concat(commands).concat(["SAVE", "END", ""]), "\n")
	archive = command("zig", ["ar", "-M"]).cwd(Path.utf8(scratch)).stdin(Bytes(Str.to_utf8(mri)))
	outcome = archive.stdout(Inherit).stderr(Inherit).run!() ? |error| CreateRuntimeLibFailed(Str.inspect(error))
	if (outcome.status != Exited(0)) return Err(RuntimeLibExited(Str.inspect(outcome.status)))
	copy!("${scratch}/runtime.lib", target_input_path(target.roc, "runtime.lib"))
}

## Stage `crt2.obj` and `runtime.lib` for one target if either is missing.
ensure_runtime_target! = |target| {
	if missing_target_inputs!(target.roc, runtime_inputs).is_empty() {
		Ok({})
	} else {
		check_zig_version!()?
		stage_runtime_target!(target)
	}
}

stage! = |target| {
	build_host_target!(target)?
	stage_runtime_target!(target)
}

# Zig 0.17.1 prints unquoted arguments. Its MinGW linker inputs are generated
# under our relative cache path, so we can recover them even when the absolute
# checkout path contains spaces.
link_files = |line| {
	prefix = "${zig_probe_cache}/"
	line.replace_each("\\", "/").split_on(prefix).drop_first(1).keep_if(|part| part.starts_with("o/")).map(
		|part| {
			relative = part.trim().split_on(" ").first() ?? ""
			{ path: "${prefix}${relative}", name: relative.split_on("/").last() ?? "" }
		},
	)
}

expect link_files("lld-link -IMPLIB:C:\\Dev Folder\\probe.lib C:\\Dev Folder\\build\\link-inputs\\zig-cache\\o\\one\\crt2.obj C:\\Dev Folder\\build\\link-inputs\\zig-cache\\o\\two\\unwind.lib\r") == [
	{ path: "build/link-inputs/zig-cache/o/one/crt2.obj", name: "crt2.obj" },
	{ path: "build/link-inputs/zig-cache/o/two/unwind.lib", name: "unwind.lib" },
]

command = |program, args| Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str))

step! = |program, args| run!(command(program, args), "${program} ${Str.join_with(args, " ")}")

# App code can neither build nor run a feature registration: each of these
# apps must fail `roc check` with the diagnostic beside it, while
# `tests/forged-registration/allowed.roc` checks.
forged_registrations = [
	("record.roc", "type mismatch"),
	("closure.roc", "type mismatch"),
	("config.roc", "type mismatch"),
	("field.roc", "does not have any fields"),
	("register.roc", "missing method"),
	("run.roc", "missing method"),
]

refused! = |roc, file, diagnostic| {
	_ = Stdout.line!("+ ${roc} check ${file} (must fail: ${diagnostic})")
	outcome = command(roc, ["check", file]).stdout(Capture).stderr(Capture).run!() ? |error| ForgedCheckRunFailed({ file, detail: Str.inspect(error) })
	report = Str.concat(Str.from_utf8_lossy(outcome.stdout_bytes), Str.from_utf8_lossy(outcome.stderr_bytes))
	if outcome.status == Exited(0) {
		Err(ForgedRegistrationAccepted(file))
	} else if report.contains(diagnostic) {
		Ok({})
	} else {
		Err(ForgedUnexpectedDiagnostic({ file, expected: diagnostic, report }))
	}
}

run! = |cmd, label| {
	_ = Stdout.line!("+ ${label}")
	result = cmd.inherit_stdio().run!() ? |error| CommandRunFailed({ label, detail: Str.inspect(error) })
	if (result.status == Exited(0)) Ok({}) else Err(CommandExited({ label, status: Str.inspect(result.status) }))
}

mkdir! = |dir| Path.create_all!(Path.utf8(dir)).map_err(|error| FsFailed({ action: "Could not create ${dir}", detail: Str.inspect(error) }))

write_text! = |path, text| Path.write_utf8!(Path.utf8(path), text).map_err(|error| FsFailed({ action: "Could not write ${path}", detail: Str.inspect(error) }))

native_host! = || {
	check_zig_version!()?
	target = match System.target!().arch() {
		Arm64 => windows_targets.find_first(|t| t.roc == "arm64mingw") ? |_| UnknownTarget("arm64mingw")
		_ => windows_targets.find_first(|t| t.roc == "x64mingw") ? |_| UnknownTarget("x64mingw")
	}
	cmd_tool!(target.zig)?
	fingerprint = host_fingerprint_for!(target)?
	library = target_input_path(target.roc, "libhost.a")
	record = "platform/targets/${target.roc}/libhost.fingerprint"
	if HostRecord.read!({ library, record }) == fingerprint and missing_target_inputs!(target.roc, target_inputs).is_empty() {
		Stdout.line!("+ ${library} is current (${fingerprint})") ?? {}
		Ok({})
	} else {
		HostRecord.replace!(record, fingerprint, || stage!(target).map_err(format_build_error)).map_err(|msg| HostReproduceFailed(msg))
	}
}

glue! = |roc, check_only, run_roc_glue| {
	if check_only and !run_roc_glue {
		return check_glue!(roc)
	}
	spec = Env.var_str!("ROC_WINDOWS_GLUE_SPEC") ?? "host/glue/RustGlue.roc"
	args = if check_only {
		["scripts/check_glue.roc", "--", "--roc", roc, "--spec", spec]
	} else {
		["scripts/check_glue.roc", "--", "--update", "--roc", roc, "--spec", spec]
	}
	step!("roc-stable", args)
}

engine! = |_check_only| {
	main_roc = Path.read_utf8!(Path.utf8("platform/main.roc")) ? |err| FsFailed({ action: "Could not read platform/main.roc", detail: Str.inspect(err) })
	signals_roc = Path.read_utf8!(Path.utf8("platform/Signals.roc")) ? |err| FsFailed({ action: "Could not read platform/Signals.roc", detail: Str.inspect(err) })
	layout_roc = Path.read_utf8!(Path.utf8("platform/Layout.roc")) ? |err| FsFailed({ action: "Could not read platform/Layout.roc", detail: Str.inspect(err) })
	problems = Facade.check_windows_facades({ main_roc, signals_roc, layout_roc })
	if !problems.is_empty() {
		return Err(EngineCheckFailed(problems))
	}
	step!("roc-stable", ["scripts/ui_gen.roc", "--", "--check"])
}

host_fingerprint_inputs! = || {
	listed = command("git", ["ls-files", "--cached", "--others", "--exclude-standard", "--", "host/src", "host/crates", "host/Cargo.toml", "host/Cargo.lock", "host/windows", "scripts/build.roc"]).capture!() ? |err| ListTrackedFilesFailed(Str.inspect(err))
	files = listed.replace_each("\r\n", "\n").split_on("\n").keep_if(|f| !f.is_empty())
	rustc = command("rustc", ["--version"]).capture!() ? |err| CommandRunFailed({ label: "rustc --version", detail: Str.inspect(err) })
	zig = command("zig", ["version"]).capture!() ? |err| ZigVersionReadFailed(Str.inspect(err))
	var $digests = []
	for path in files {
		if Path.is_file!(Path.utf8(path)) ?? Bool.False {
			bytes = Path.read_bytes!(Path.utf8(path)) ? |err| FsFailed({ action: "Could not read ${path}", detail: Str.inspect(err) })
			$digests = $digests.append("${path}:${Crypto.SHA256.hash(bytes).to_hex()}")
		}
	}
	Ok(Str.join_with([rustc.trim(), zig.trim()].concat($digests), "\n"))
}

host_fingerprint_for! = |target| {
	inputs = host_fingerprint_inputs!()?
	Ok(Crypto.SHA256.hash("${target.roc}\n${target.rust}\n${inputs}".to_utf8()).to_hex())
}

print_host_fingerprint! = || {
	inputs = host_fingerprint_inputs!()?
	fp = Crypto.SHA256.hash(inputs.to_utf8()).to_hex()
	Stdout.line!(fp) ? |err| CommandRunFailed({ label: "stdout", detail: Str.inspect(err) })
	Ok({})
}

reproduce_host! = || {
	check_zig_version!()?
	target = windows_targets.find_first(|t| t.roc == "x64mingw") ? |_| UnknownTarget("x64mingw")
	scratch = "build/host-reproduce"
	mkdir!(scratch)?
	first = "${scratch}/first-libhost.a"
	second = "${scratch}/second-libhost.a"
	step!("cargo", ["clean", "--manifest-path", "host/Cargo.toml", "--target", target.rust])?
	step!("cargo", ["rustc", "--manifest-path", "host/Cargo.toml", "--lib", "--crate-type=staticlib", "--release", "--locked", "--target", target.rust, "--", "-D", "warnings"])?
	copy!("host/target/${target.rust}/release/libroc_native_windows.a", first)?
	step!("cargo", ["clean", "--manifest-path", "host/Cargo.toml", "--target", target.rust])?
	step!("cargo", ["rustc", "--manifest-path", "host/Cargo.toml", "--lib", "--crate-type=staticlib", "--release", "--locked", "--target", target.rust, "--", "-D", "warnings"])?
	copy!("host/target/${target.rust}/release/libroc_native_windows.a", second)?
	a = Path.read_bytes!(Path.utf8(first)) ? |err| FsFailed({ action: "Could not read ${first}", detail: Str.inspect(err) })
	b = Path.read_bytes!(Path.utf8(second)) ? |err| FsFailed({ action: "Could not read ${second}", detail: Str.inspect(err) })
	if a != b {
		return Err(HostReproduceFailed("two clean builds of ${target.roc} libhost.a produced different bytes"))
	}
	Stdout.line!("Reproducible host build verified (${Crypto.SHA256.hash(a).to_hex()}).") ?? {}
	Ok({})
}

copy! = |source, destination| Path.copy!(Path.utf8(source), Path.utf8(destination)).map_ok(|_| {}).map_err(|error| FsFailed({ action: "Could not copy ${source} to ${destination}", detail: Str.inspect(error) }))
