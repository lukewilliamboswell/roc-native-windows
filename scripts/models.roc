#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
}

import cli.Cmd
import cli.Duration
import cli.Env
import cli.OsStr
import cli.Path
import cli.Random
import cli.Stderr
import cli.Stdout
import cli.System
import src/CaptureChecks
import src/CaptureModels
import src/Evaluator
import src/Trace
import src/Validate

## Simulate the models in models/, run their witnesses, and replay recorded
## observatory.db transitions through models/captures/*.qnt.
main! : List(OsStr) => Try({}, _)
main! = |raw| {
	args = raw.map(OsStr.display).drop_if(|arg| arg == "--")
	match run!(args) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!(problem)?
			Err(Exit(1))
		}
	}
}

Options : {
	evaluator : [Pinned, At(Str)],
	max_steps : U32,
	max_samples : U32,
	n_traces : U32,
	trace_dir : Str,
	seed : [Random, Fixed(U64)],
	only : List(Str),
}

defaults : Options
defaults = {
	evaluator: Pinned,
	max_steps: 40,
	max_samples: 2000,
	n_traces: 100,
	trace_dir: "",
	seed: Random,
	only: [],
}

trace_root : Str
trace_root = "build/quint-traces"

work_root : Str
work_root = "build/model-searches"

parse : List(Str), Options -> Try(Options, Str)
parse = |args, options| match args {
	[] if options.n_traces > options.max_samples => Err("Give --n-traces a value no greater than --max-samples.")
	[] => Ok(options)
	["--smoke", .. as rest] => parse(rest, { ..options, max_samples: 200 })
	["--trace-dir", path, .. as rest] if !path.trim().is_empty() and !path.starts_with("-") => parse(rest, { ..options, trace_dir: path })
	["--trace-dir", ..] => Err("Give --trace-dir a directory path.")
	["--evaluator", path, .. as rest] if !path.trim().is_empty() and !path.starts_with("-") => parse(rest, { ..options, evaluator: At(path) })
	["--evaluator", ..] => Err("Give --evaluator a path to the executable.")
	["--seed", text, .. as rest] => match U64.from_str(text) {
		Ok(seed) => parse(rest, { ..options, seed: Fixed(seed) })
		Err(_) => Err("Give --seed an unsigned integer.")
	}
	["--seed"] => Err("Give --seed an unsigned integer.")
	[flag, value, .. as rest] if flag == "--max-steps" or flag == "--max-samples" or flag == "--n-traces" => {
		n = match U32.from_str(value) {
			Ok(count) if count > 0 => count
			_ => return Err("Give ${flag} a positive integer.")
		}
		match flag {
			"--max-steps" => parse(rest, { ..options, max_steps: n })
			"--max-samples" => parse(rest, { ..options, max_samples: n })
			_ => parse(rest, { ..options, n_traces: n })
		}
	}
	[flag] if flag == "--max-steps" or flag == "--max-samples" or flag == "--n-traces" => Err("Give ${flag} a positive integer.")
	[flag, .. as rest] if flag.starts_with("--") and flag.contains("=") => {
		parts = flag.split_first("=") ? |_| "Invalid option ${Str.inspect(flag)}."
		parse([parts.before, parts.after].concat(rest), options)
	}
	[flag, ..] if flag.starts_with("-") => Err("Unknown model option ${Str.inspect(flag)}.")
	[name, .. as rest] => parse(rest, { ..options, only: options.only.append(normalize_model_name(name)) })
}

normalize_model_name : Str -> Str
normalize_model_name = |raw|
	raw.trim().replace_each("\\", "/").drop_prefix("models/").drop_suffix(".qnt")

select : List(Str), List(Str) -> Try(List(Str), Str)
select = |available, requested| {
	names = available.keep_if(|name| name.ends_with(".qnt")).map(|name| name.drop_suffix(".qnt")).sort_with(Trace.compare)
	if names.is_empty() {
		return Err("There are no Quint models under models/.")
	}
	for name in requested {
		if !names.contains(name) {
			return Err("Unknown model ${Str.inspect(name)} under models/.")
		}
	}
	Ok(names.keep_if(|name| requested.is_empty() or requested.contains(name)))
}

run! : List(Str) => Try({}, Str)
run! = |args| {
	match args {
		["parse", .. as rest] => return parse_models!(rest)
		["validate", .. as rest] => return Validate.run!(Validate.parse(rest, Validate.defaults)?, Uncapped)
		["check-captures"] => return CaptureChecks.run!(Gate, [])
		["check-captures", "--uncapped"] => return CaptureChecks.run!(Full, [])
		["check-captures", "--recorded", .. as paths] => return CaptureChecks.run!(Gate, paths)
		_ => {}
	}
	options = parse(args, defaults)?
	available = names!("models")?
	selected = select(available, options.only)?
	pair(available, names!("models/parsed")?)?
	pair(names!("models/captures")?, names!("models/parsed/captures")?)?
	drivers = check_drivers!(names!("models/captures")?)?.keep_if(|name| selected.contains(name))
	_ = Evaluator.current!(selected.concat(drivers.map(|name| "captures/${name}")))?

	if !options.trace_dir.is_empty() {
		return run_with_quint!(options, selected)
	}

	if Path.exists!(Path.utf8(trace_root)) ?? Bool.False {
		Path.delete_all!(Path.utf8(trace_root)) ? |_| "Could not clear ${trace_root}."
	}
	Path.create_all!(Path.utf8(trace_root)) ? |_| "Could not create ${trace_root}."

	seed = match options.seed {
		Fixed(n) => n
		Random => (Random.seed_u32!() ? |_| "Could not choose a seed.").to_u64()
	}
	search = { samples: options.max_samples, steps: options.max_steps, traces: options.n_traces, seed }
	if options.seed == Random {
		Stdout.line!("Seed ${seed.to_str()}") ? |_| "Could not print the seed."
	}
	if options.only.is_empty() {
		Validate.check!()?
	}
	check_all(search!(options.evaluator, search, selected)?)
}

run_with_quint! : Options, List(Str) => Try({}, Str)
run_with_quint! = |options, selected| {
	quint = find_quint!()
	Path.create_all!(Path.utf8(options.trace_dir)) ? |err| "Could not prepare ${options.trace_dir} (${Str.inspect(err)})."
	seed_args = match options.seed {
		Random => []
		Fixed(n) => ["--seed=${n.to_str()}"]
	}
	for name in selected {
		file = "models/${name}.qnt"
		Stdout.line!("==> ${file}") ? |_| "Could not print to stdout."
		quint_step!(quint, ["parse", file])?
		quint_step!(quint, ["typecheck", file])?
		witnesses = ["--out-itf=${options.trace_dir}/${name}-{test}.itf.json"]
		quint_step!(quint, ["test", file].concat(witnesses))?
		if name == "scene_canvas" {
			dir = Path.absolute!(Path.utf8(options.trace_dir)) ? |err| "Could not resolve ${options.trace_dir} (${Str.inspect(err)})."
			cargo_args = ["test", "--locked", "--manifest-path", "host/Cargo.toml", "-p", "host-scene", "--test", "scene_canvas_model", "witness"]
			cmd = Cmd.new(OsStr.from_str("cargo")).env("ROC_WINDOWS_QUINT_TRACES", dir.to_os_str())
			run_cmd!(cmd, "cargo", cargo_args)?
		}
		quint_step!(
			quint,
			[
				"run",
				file,
				"--invariant=allInvariants",
				"--max-steps=${options.max_steps.to_str()}",
				"--max-samples=${options.max_samples.to_str()}",
			].concat(seed_args),
		)?
	}
	Stdout.line!("Witnesses and simulations passed for ${selected.len().to_str()} Quint model(s).") ? |_| "Could not print to stdout."
	Ok({})
}

## A capture driver, its model and `CaptureModels` must name the same
## actions. Return the models that have a driver.
check_drivers! : List(Str) => Try(List(Str), Str)
check_drivers! = |files| {
	drivers = files.keep_if(|file| file.ends_with(".qnt")).map(|file| file.drop_suffix(".qnt"))
	models = CaptureModels.schemas.map(|schema| schema.model)
	if Set.from_list(drivers) != Set.from_list(models) {
		return Err("models/captures/ and scripts/src/CaptureModels.roc name different models.")
	}
	words = read!("scripts/src/CaptureModels.roc")?.split_on("\"")
	for { model, check_action, .. } in CaptureModels.schemas {
		accepted = words.keep_if(|word| check_action(word, []) != Unknown)
		same_actions(model, accepted, read!("models/${model}.qnt")?, read!("models/captures/${model}.qnt")?)?
	}
	Ok(drivers)
}

same_actions : Str, List(Str), Str, Str -> Try({}, Str)
same_actions = |model, accepted, rules, driver| {
	names = |text, opening, closing| text.split_on(opening).drop_first(1).keep_oks(|part| Ok(part.split_first(closing)?.before))
	defined = Set.from_list(names(rules, "action capture_", "("))
	driven = Set.from_list(names(driver, "row.name == \"", "\"").keep_if(|name| driver.contains("\"${name}\") rules::capture_${name}(row.args)")))
	all = defined.union(driven).union(Set.from_list(accepted))
	odd = all.to_list().drop_if(|name| defined.contains(name) and driven.contains(name) and accepted.contains(name))
	if odd.is_empty() {
		Ok({})
	} else {
		Err("models/${model}.qnt, models/captures/${model}.qnt and scripts/src/CaptureModels.roc do not all have ${Str.join_with(odd.sort_with(Trace.compare), ", ")}.")
	}
}

expect {
	rules = "  action capture_go(args) = go\n  action capture_stop(args) = stop\n"
	line = |name, action| "    else if (row.name == \"${name}\") rules::capture_${action}(row.args)\n"
	same_actions("m", ["go", "stop"], rules, line("go", "go").concat(line("stop", "stop"))) == Ok({}) and
		same_actions("m", ["go", "stop"], rules, line("go", "go")).is_err() and
			same_actions("m", ["go", "stop"], rules, line("go", "go").concat(line("stop", "go"))).is_err() and
				same_actions("m", ["go"], rules, line("go", "go").concat(line("stop", "stop"))).is_err()
}

## Every model has a parsed form and every parsed form has a model.
pair : List(Str), List(Str) -> Try({}, Str)
pair = |models, parsed| {
	stems = |files, suffix| Set.from_list(files.keep_if(|file| file.ends_with(suffix)).map(|file| file.drop_suffix(suffix)))
	(sources, forms) = (stems(models, ".qnt"), stems(parsed, ".txt"))
	odd = sources.difference(forms).union(forms.difference(sources)).to_list().sort_with(Trace.compare)
	if odd.is_empty() {
		Ok({})
	} else {
		Err("models/parsed/ does not match the models: ${Str.join_with(odd, ", ")}. Run `blueprint run test-models -- parse`, which needs Node.js.")
	}
}

expect pair(["a.qnt", "README.md"], ["a.txt", "captures"]) == Ok({}) and pair(["a.qnt"], []).is_err() and pair([], ["a.txt"]).is_err()

Outcome : { name : Str, problem : Str }

check_all : List(Outcome) -> Try({}, Str)
check_all = |outcomes| {
	problems = outcomes.map(|{ problem, .. }| problem).drop_if(Str.is_empty)
	if (problems.is_empty()) Ok({}) else Err(Str.join_with(problems, "\nmodels: "))
}

search! : [Pinned, At(Str)], Evaluator.Search, List(Str) => Try(List(Outcome), Str)
search! = |chosen, search, names| {
	if names.is_empty() {
		return Ok([])
	}
	evaluator = match chosen {
		Pinned => Evaluator.install!()?
		At(path) => path
	}
	if Path.exists!(Path.utf8(work_root)) ?? Bool.False {
		Path.delete_all!(Path.utf8(work_root)) ? |_| "Could not clear ${work_root}."
	}
	models = Evaluator.load!(names)?
	var $outcomes = []
	for parsed in models {
		dir = "${work_root}/${parsed.name}"
		Path.create_all!(Path.utf8(dir)) ? |_| "Could not create ${dir}."
		for witness in parsed.witnesses {
			{ head, tail } = Evaluator.witness_input(witness)
			out_file = "${dir}/witness-${witness.name}.out"
			err_file = "${dir}/witness-${witness.name}.err"
			eval_to_file!(evaluator, "test-from-stdin", Str.join_with([head, parsed.table, tail], ""), out_file, err_file)?
		}
		{ head, tail } = Evaluator.search_input(parsed, search)
		eval_to_file!(evaluator, "simulate-from-stdin", Str.join_with([head, parsed.table, tail], ""), "${dir}/search.out", "${dir}/search.err")?
		problem = match judge!(parsed, search, evaluator)? {
			Ok({}) => ""
			Err(message) => message
		}
		$outcomes = $outcomes.append({ name: parsed.name, problem })
	}
	Ok($outcomes)
}

eval_to_file! : Str, Str, Str, Str, Str => Try({}, Str)
eval_to_file! = |evaluator, command, input, out_path, err_path| {
	result = Cmd.new(OsStr.from_str(evaluator))
		.args([OsStr.from_str(command)])
		.stdin(Bytes(input.to_utf8()))
		.stdout(File(Path.utf8(out_path), Truncate, {}))
		.stderr(File(Path.utf8(err_path), Truncate, {}))
		.timeout(Duration.seconds(180))
		.run!() ? |error| "Could not start ${evaluator} ${command}: ${Str.inspect(error)}."
	if result.status != Exited(0) {
		err = (Path.read_utf8!(Path.utf8(err_path)) ?? "").trim()
		return Err("${evaluator} ${command} failed (${Str.inspect(result.status)})${if (err.is_empty()) "" else ": ${err}"}")
	}
	Ok({})
}

judge! : Evaluator.Parsed, Evaluator.Search, Str => Try(Try({}, Str), Str)
judge! = |parsed, search, evaluator| {
	{ samples, traces: wanted, .. } = search
	dir = "${work_root}/${parsed.name}"
	for witness in parsed.witnesses {
		output = read!("${dir}/witness-${witness.name}.out")?
		match Evaluator.judge_witness(parsed, witness, output) {
			Ok({}) => {}
			Err(problem) => return Ok(Err(problem))
		}
	}
	searched = read!("${dir}/search.out")?
	output = match Evaluator.verdict(searched) {
		Violated([], _) => {
			{ head, tail } = Evaluator.search_input(parsed, { ..search, traces: 1 })
			eval_to_file!(evaluator, "simulate-from-stdin", Str.join_with([head, parsed.table, tail], ""), "${dir}/named.out", "${dir}/named.err")?
			read!("${dir}/named.out")?
		}
		_ => searched
	}
	traces = Evaluator.traces(output)
	match Evaluator.judge_search(parsed, output) {
		Ok({}) => {}
		Err(problem) => {
			trace = "${dir}/failed.itf.json"
			write!(trace, traces.first() ?? "")?
			return Ok(Err("${problem} The trace is in ${trace}."))
		}
	}
	if traces.len() != wanted.to_u64() {
		return Ok(Err("${parsed.name}: The search kept ${traces.len().to_str()} traces but ${wanted.to_str()} were requested."))
	}
	Path.create_all!(Path.utf8("${trace_root}/${parsed.name}")) ? |_| "Could not create ${trace_root}/${parsed.name}."
	var $index = 0.U64
	for trace in traces {
		write!("${trace_root}/${parsed.name}/gen-${$index.to_str()}.itf.json", trace)?
		$index = $index + 1
	}
	Stdout.line!("PASS ${parsed.name} ${parsed.witnesses.len().to_str()} witnesses and ${samples.to_str()} simulations") ? |_| "Could not print the result."
	Ok(Ok({}))
}

read! : Str => Try(Str, Str)
read! = |path| Path.read_utf8!(Path.utf8(path)).map_err(|_| "Could not read ${path}.")

write! : Str, Str => Try({}, Str)
write! = |path, text| Path.write_utf8!(Path.utf8(path), text).map_err(|_| "Could not write ${path}.")

parse_models! : List(Str) => Try({}, Str)
parse_models! = |args| {
	npm = find_tool!("npm", "npm.cmd")
	node = find_tool!("node", "node.exe")
	if !(Path.is_file!(Path.utf8("models/node_modules/.package-lock.json")) ?? Bool.False) {
		step!(npm, ["ci", "--prefix", "models"])?
	}
	step!(node, ["models/parse.mjs"].concat(args))
}

find_tool! : Str, Str => Str
find_tool! = |posix, windows| match System.target!().os() {
	Windows(_) => windows
	_ => posix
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

quint_step! : { program : Str, clear_home : Bool }, List(Str) => Try({}, Str)
quint_step! = |quint, args| {
	base = Cmd.new(OsStr.from_str(quint.program))
	cmd = if quint.clear_home {
		base.env("QUINT_HOME", OsStr.from_str(""))
	} else {
		base
	}
	run_cmd!(cmd, quint.program, args)
}

run_cmd! = |cmd, program, args| {
	outcome = cmd.args(args.map(OsStr.from_str)).stdout(Inherit).stderr(Inherit).run!() ? |error| "Could not run ${program}: ${Str.inspect(error)}."
	match outcome.status {
		Exited(0) => Ok({})
		status => Err("${program} ${Str.join_with(args, " ")} failed: ${Str.inspect(status)}")
	}
}

names! : Str => Try(List(Str), Str)
names! = |dir| {
	paths = Path.list!(Path.utf8(dir)) ? |_| "Could not list ${dir}."
	Ok(paths.keep_oks(|path| Path.filename(path).map_ok(Path.display)))
}

step! : Str, List(Str) => Try({}, Str)
step! = |program, args| {
	command = Str.join_with([program].concat(args), " ")
	Stdout.line!("RUN ${command}") ? |_| "Could not print the command."
	result = Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)).inherit_stdio().run!() ? |_| "Could not start ${command}."
	match result.status {
		Exited(0) => Ok({})
		_ => Err("${command} failed with ${Str.inspect(result.status)}.")
	}
}

expect parse([], defaults) == Ok(defaults) and defaults.max_steps == 40 and defaults.max_samples == 2000 and defaults.n_traces == 100

expect parse(["--smoke"], defaults) == Ok({ ..defaults, max_samples: 200 })

expect parse(["--evaluator", "./evaluator", "--n-traces", "3", "--max-samples=4", "--max-steps", "5", "--seed=1", "models/handle_table.qnt"], defaults) == Ok({ ..defaults, evaluator: At("./evaluator"), n_traces: 3, max_samples: 4, max_steps: 5, seed: Fixed(1), only: ["handle_table"] })

expect ["--max-samples", "--max-steps", "--n-traces"].all(|flag|
	parse([flag], defaults).is_err() and ["0", "-1", "x", "4294967296"].all(|value| parse([flag, value], defaults).is_err()))

expect parse(["--max-samples", "3", "--n-traces", "4"], defaults).is_err() and parse(["--n-traces=4", "--max-samples=3"], defaults).is_err() and parse(["--max-samples", "100"], defaults).is_ok()

expect [["--seeds"], ["--evaluator"], ["--evaluator", ""], ["--evaluator", "--seed"], ["--seed"], ["--seed=-1"], ["--seed", "abc"]].all(|args| parse(args, defaults).is_err())

expect select(["b.qnt", "a.qnt", "README.md"], []) == Ok(["a", "b"]) and select(["a.qnt"], ["a", "a"]) == Ok(["a"]) and select(["a.qnt"], ["b"]).is_err() and select([], []).is_err()

expect {
	quint_candidates("C:\\bin\\quint.exe", "", WindowsOs) == ["C:\\bin\\quint.exe"]
		and quint_candidates("", "C:\\quint\\quint.exe", WindowsOs) == ["C:\\quint\\quint.exe", "C:\\quint\\quint.exe\\quint.exe"]
		and quint_candidates("", "/opt/quint/", OtherOs) == ["/opt/quint/", "/opt/quint/quint"]
		and quint_candidates("", "", WindowsOs) == []
}
