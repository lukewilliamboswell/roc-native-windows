#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "nightly-2026-12-09-43f9ac8",
}

import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import cli.System

usage : Str
usage = "Usage: scripts/models.roc -- [--max-steps N] [--max-samples N] [MODEL ...]"

Options : {
	max_steps : U64,
	max_samples : U64,
	only : List(Str),
}

defaults : Options
defaults = { max_steps: 40, max_samples: 2000, only: [] }

OptionError : [InvalidMaxSteps, InvalidMaxSamples, Usage]

SelectError : [NoModelsFound, UnknownModels(List(Str))]

StepError : [
	RunFailed({ program : Str, detail : Str }),
	StepExited({ program : Str, args : List(Str), status : Str }),
]

RunError : [
	Options(OptionError),
	ListModelsFailed(Str),
	Select(SelectError),
	StdoutFailed(Str),
	Step(StepError),
]

format_run_error : RunError -> Str
format_run_error = |err| match err {
	Options(InvalidMaxSteps) => "--max-steps needs a positive integer"
	Options(InvalidMaxSamples) => "--max-samples needs a positive integer"
	Options(Usage) => usage
	ListModelsFailed(detail) => "Could not list models/: ${detail}"
	Select(NoModelsFound) => "No .qnt models found under models/"
	Select(UnknownModels(missing)) => "Unknown Quint model(s): ${Str.join_with(missing, ", ")}"
	StdoutFailed(detail) => "Could not write stdout: ${detail}"
	Step(RunFailed({ program, detail })) => "Could not run ${program} (set ROC_WINDOWS_QUINT or install Quint 0.35.0 on PATH): ${detail}"
	Step(StepExited({ program, args, status })) => "${program} ${Str.join_with(args, " ")} failed: ${status}"
}

main! = |args| {
	values = args.map(OsStr.display).drop_if(|arg| arg == "--")
	match run_models!(values) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!(format_run_error(problem))?
			Err(Exit(1))
		}
	}
}

run_models! : List(Str) => Try({}, RunError)
run_models! = |args| {
	options = parse_options(args, defaults) ? |err| Options(err)
	quint = find_quint!()
	entries = Path.list!(Path.utf8("models")) ? |error| ListModelsFailed(Str.inspect(error))
	discovered = entries
		.keep_oks(|path| Path.filename(path).map_ok(Path.display))
		.keep_if(|name| name.ends_with(".qnt"))
		.sort_with(compare_str)
	selected = select_models(discovered, options.only) ? |err| Select(err)
	for name in selected {
		file = "models/${name}"
		Stdout.line!("==> ${file}") ? |error| StdoutFailed(Str.inspect(error))
		step!(quint, ["parse", file]) ? |err| Step(err)
		step!(quint, ["typecheck", file]) ? |err| Step(err)
		step!(quint, ["test", file]) ? |err| Step(err)
		step!(
			quint,
			[
				"run",
				file,
				"--invariant=allInvariants",
				"--max-steps=${options.max_steps.to_str()}",
				"--max-samples=${options.max_samples.to_str()}",
			],
		) ? |err| Step(err)
	}
	Stdout.line!("Verified ${selected.len().to_str()} Quint model(s).") ? |error| StdoutFailed(Str.inspect(error))
	Ok({})
}

parse_options : List(Str), Options -> Try(Options, OptionError)
parse_options = |args, options| match args {
	[] => Ok(options)
	["--max-steps", text, .. as rest] => match U64.from_str(text) {
		Ok(steps) if steps > 0 => parse_options(rest, { ..options, max_steps: steps })
		_ => Err(InvalidMaxSteps)
	}
	["--max-samples", text, .. as rest] => match U64.from_str(text) {
		Ok(samples) if samples > 0 => parse_options(rest, { ..options, max_samples: samples })
		_ => Err(InvalidMaxSamples)
	}
	[flag, ..] if flag.starts_with("-") => Err(Usage)
	[name, .. as rest] => parse_options(rest, { ..options, only: options.only.append(normalize_model_name(name)) })
}

normalize_model_name : Str -> Str
normalize_model_name = |raw| {
	trimmed = raw.trim().replace_each("\\", "/")
	bare = if (trimmed.starts_with("models/")) trimmed.drop_prefix("models/") else trimmed
	if (bare.ends_with(".qnt")) bare else "${bare}.qnt"
}

select_models : List(Str), List(Str) -> Try(List(Str), SelectError)
select_models = |discovered, only| {
	if (discovered.is_empty()) return Err(NoModelsFound)
	if (only.is_empty()) return Ok(discovered)
	missing = only.drop_if(|wanted| discovered.contains(wanted))
	if (!missing.is_empty()) return Err(UnknownModels(missing))
	Ok(discovered.keep_if(|name| only.contains(name)))
}

compare_str : Str, Str -> [Before, Same, After]
compare_str = |left, right| compare_bytes(left.to_utf8(), right.to_utf8(), 0)

compare_bytes : List(U8), List(U8), U64 -> [Before, Same, After]
compare_bytes = |left, right, index| match (left.get(index), right.get(index)) {
	(Ok(a), Ok(b)) if a < b => Before
	(Ok(a), Ok(b)) if a > b => After
	(Ok(_), Ok(_)) => compare_bytes(left, right, index + 1)
	(Err(_), Ok(_)) => Before
	(Ok(_), Err(_)) => After
	(Err(_), Err(_)) => Same
}

quint_candidates : Str, Str, [WindowsOs, OtherOs] -> List(Str)
quint_candidates = |explicit, quint_home, os| {
	sep = match os {
		WindowsOs => "\\"
		OtherOs => "/"
	}
	exe = match os {
		WindowsOs => "quint.exe"
		OtherOs => "quint"
	}
	explicit_trimmed = explicit.trim()
	first = if (explicit_trimmed.is_empty()) [] else [explicit_trimmed]
	home = quint_home.trim()
	if (home.is_empty()) return first
	cleaned = home.drop_suffix("/").drop_suffix("\\")
	first.concat([home, "${cleaned}${sep}${exe}"])
}

find_quint! : () => { program : Str, clear_home : Bool }
find_quint! = || {
	os = match System.target!().os() {
		Windows(_) => WindowsOs
		_ => OtherOs
	}
	explicit = Env.var_str!("ROC_WINDOWS_QUINT") ?? ""
	home = Env.var_str!("QUINT_HOME") ?? ""
	clear_home = !home.is_empty() and (Path.is_file!(Path.utf8(home)) ?? Bool.False)
	for candidate in quint_candidates(explicit, home, os) {
		if Path.is_file!(Path.utf8(candidate)) ?? Bool.False {
			return { program: candidate, clear_home }
		}
	}
	{ program: "quint", clear_home }
}

step! : { program : Str, clear_home : Bool }, List(Str) => Try({}, StepError)
step! = |quint, args| {
	base = Cmd.new(OsStr.from_str(quint.program))
		.args(args.map(OsStr.from_str))
		.stdout(Inherit)
		.stderr(Inherit)
	cmd = if quint.clear_home {
		base.env("QUINT_HOME", OsStr.from_str(""))
	} else {
		base
	}
	outcome = cmd.run!() ? |error| RunFailed({ program: quint.program, detail: Str.inspect(error) })
	match outcome.status {
		Exited(0) => Ok({})
		status => Err(StepExited({ program: quint.program, args, status: Str.inspect(status) }))
	}
}

## CLI option parsing updates max_steps, max_samples, and normalizes model names.
expect {
	parsed = parse_options(["--max-steps", "25", "--max-samples", "500", "host_pump", "models/http_policy.qnt"], defaults)
	parsed == Ok({ max_steps: 25, max_samples: 500, only: ["host_pump.qnt", "http_policy.qnt"] })
}

## Model selection filters discovered models and reports unknown names.
expect {
	discovered = ["data_grid.qnt", "host_pump.qnt", "http_policy.qnt"]
	select_models(discovered, []) == Ok(discovered)
		and select_models(discovered, ["host_pump.qnt"]) == Ok(["host_pump.qnt"])
		and select_models(discovered, ["missing.qnt"]).is_err()
}

## ROC_WINDOWS_QUINT and QUINT_HOME resolve explicit executable paths and directories.
expect {
	quint_candidates("C:\\bin\\quint.exe", "", WindowsOs) == ["C:\\bin\\quint.exe"]
		and quint_candidates("", "C:\\quint\\quint.exe", WindowsOs) == ["C:\\quint\\quint.exe", "C:\\quint\\quint.exe\\quint.exe"]
		and quint_candidates("", "/opt/quint/", OtherOs) == ["/opt/quint/", "/opt/quint/quint"]
		and quint_candidates("", "", WindowsOs) == []
}
