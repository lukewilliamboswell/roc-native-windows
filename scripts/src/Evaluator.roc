import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.System

## Run Quint's native evaluator on the parsed models under `models/parsed/`,
## which `models/parse.mjs` writes and describes. Checks use this and need
## neither Node.js nor Quint's parser. The evaluator reads and writes JSON.
## Its input is assembled from the parsed text, and the few parts of its
## output that matter are cut out of it, so nothing here parses JSON.
Evaluator := [].{

	Property : { name : Str, line : U64, node : Str }

	Lines : { name : Str, source : U64, base : U64, places : Str }

	## `table` gives the definition that each node refers to.
	Parsed : {
		name : Str,
		sources : List({ digest : Str, file : Str }),
		main : Str,
		init : Str,
		step : Str,
		invariants : List(Property),
		witnesses : List(Property),
		table : Str,
		lines : List(Lines),
	}

	path : Str -> Str
	path = |name| "models/parsed/${name}.txt"

	## Read parsed models, refusing any whose source has changed since.
	load! : List(Str) => Try(List(Parsed), Str)
	load! = |names| {
		var $all = []
		for (name, text) in Evaluator.current!(names)? {
			$all = $all.append(Evaluator.read(name, text)?)
		}
		Ok($all)
	}

	## The text of each parsed form, once its sources are what it was made from.
	current! : List(Str) => Try(List((Str, Str)), Str)
	current! = |names| {
		var $texts = []
		var $sources = []
		for name in names {
			text = (Path.read_utf8!(Path.utf8(Evaluator.path(name))) ? |_| Evaluator.stale(name)).replace_each("\r\n", "\n")
			$texts = $texts.append((name, text))
			for line in text.split_on("\n").take_first(20) {
				match line.split_on(" ") {
					["source", digest, file] => {
						$sources = $sources.append({ name, digest, file })
					}
					_ => {}
				}
			}
		}
		if names.any(|name| !$sources.any(|source| source.name == name)) {
			return Err("A parsed model names no source. Run `blueprint run test-models -- parse`.")
		}
		digests = file_digests!(Set.from_list($sources.map(|{ file, .. }| file)).to_list())?
		match $sources.find_first(|{ digest, file, .. }| digests.get(file) != Ok(digest)) {
			Ok({ name, .. }) => Err(Evaluator.stale(name))
			Err(_) => Ok($texts)
		}
	}

	stale : Str -> Str
	stale = |name|
		"${Evaluator.path(name)} was not made from the current model. Run `blueprint run test-models -- parse ${name.drop_prefix("captures/")}`, which needs Node.js."

	read : Str, Str -> Try(Parsed, Str)
	read = |name, text| {
		bad = "${Evaluator.path(name)} is malformed. Run `blueprint run test-models -- parse`."
		var $parsed = { name, sources: [], main: "", init: "", step: "", invariants: [], witnesses: [], table: "", lines: [] }
		var $definitions = Dict.empty()
		var $table = []
		for raw_line in text.replace_each("\r\n", "\n").split_on("\n") {
			line = raw_line.drop_suffix("\r")
			{ before: item, after: rest } = line.split_first(" ") ?? { before: "", after: "" }
			match item {
				"source" => {
					{ before, after } = rest.split_first(" ") ? |_| bad
					$parsed = { ..$parsed, sources: $parsed.sources.append({ digest: before, file: after }) }
				}
				"main" => {
					$parsed = { ..$parsed, main: rest }
				}
				"init" => {
					$parsed = { ..$parsed, init: rest }
				}
				"step" => {
					$parsed = { ..$parsed, step: rest }
				}
				"invariant" => {
					$parsed = { ..$parsed, invariants: $parsed.invariants.append(property(rest) ? |_| bad) }
				}
				"witness" => {
					$parsed = { ..$parsed, witnesses: $parsed.witnesses.append(property(rest) ? |_| bad) }
				}
				"def" => {
					{ before, after } = rest.split_first(" ") ? |_| bad
					$definitions = $definitions.insert(before, after)
				}
				"use" => {
					match rest.split_on(" ") {
						[id, .. as nodes] => {
							definition = $definitions.get(id) ? |_| bad
							for node in nodes {
								$table = $table.append("\"${node}\":${definition}")
							}
						}
						[] => return Err(bad)
					}
				}
				"lines" => match rest.split_on(" ") {
					[owner, source, base, .. as places] => {
						entry = { name: owner, source: U64.from_str(source) ? |_| bad, base: U64.from_str(base) ? |_| bad, places: Str.join_with(places, " ") }
						$parsed = { ..$parsed, lines: $parsed.lines.append(entry) }
					}
					_ => return Err(bad)
				}
				_ => {}
			}
		}
		var $witnesses = []
		for witness in $parsed.witnesses {
			$witnesses = $witnesses.append({ ..witness, node: $definitions.get(witness.node) ? |_| bad })
		}
		if $parsed.sources.is_empty() or $table.is_empty() or $witnesses.is_empty() {
			return Err(bad)
		}
		Ok({ ..$parsed, witnesses: $witnesses, table: "{${Str.join_with($table, ",")}}" })
	}

	Search : { samples : U32, steps : U32, traces : U32, seed : U64 }

	## The two halves of a command's input, which go around the table.
	Input : { head : Str, tail : Str }

	search_input : Parsed, Search -> Input
	search_input = |parsed, search| {
		nodes = Str.join_with(parsed.invariants.map(|{ node, .. }| node), ",")
		{
			head: "{\"parsed\":{\"modules\":[],\"main\":\"${parsed.main}\",\"init\":${parsed.init},\"step\":${parsed.step},\"invariants\":[${nodes}],\"observations\":[],\"table\":",
			tail: "},\"source\":\"models/${parsed.name}.qnt\",\"nruns\":${search.samples.to_str()},\"nsteps\":${search.steps.to_str()},\"ntraces\":${search.traces.to_str()},\"nthreads\":1,\"stopping_observations\":[],\"seed\":${search.seed.to_str()},\"mbt\":true,\"verbosity\":0}",
		}
	}

	witness_input : Property -> Input
	witness_input = |{ name, node, .. }| {
		head: "{\"name\":\"${name}\",\"test_def\":${node},\"table\":",
		tail: ",\"seed\":1,\"max_samples\":10000,\"verbosity\":0}",
	}

	## Put text in the places that a capture driver leaves for a recording.
	fill : Str, List((Str, Str)) -> Try(Str, Str)
	fill = |table, values| {
		var $out = []
		var $place = Bool.False
		for part in table.split_on("@@") {
			if $place {
				(_, value) = values.find_first(|(name, _)| name == part) ? |_| "The capture driver has a place for ${part}, which no recording has."
				$out = $out.append(value)
			} else {
				$out = $out.append(part)
			}
			$place = !$place
		}
		Ok(Str.join_with($out, ""))
	}

	## Recorded rows as the elements of a list literal. Node numbers in a
	## parsed form are below 1,000,000,000.
	rows : List({ name : Str, args : List(I64) }) -> Str
	rows = |checks| {
		var $id = 1_000_000_000.U64
		var $rows = []
		for { name, args } in checks {
			var $args = []
			for arg in args {
				$args = $args.append("{\"id\":${($id + 7).to_str()},\"kind\":\"int\",\"value\":${arg.to_str()}}")
				$id = $id + 1
			}
			text = |offset, value| "{\"id\":${($id + offset).to_str()},\"kind\":\"str\",\"value\":\"${value}\"}"
			list = "{\"id\":${($id + 10).to_str()},\"kind\":\"app\",\"opcode\":\"List\",\"args\":[${Str.join_with($args, ",")}]}"
			$rows = $rows.append("{\"id\":${($id + 11).to_str()},\"kind\":\"app\",\"opcode\":\"Rec\",\"args\":[${text(7, "name")},${text(8, name)},${text(9, "args")},${list}]}")
			$id = $id + 12
		}
		Str.join_with($rows, ",")
	}

	Failure : { code : Str, message : Str, step : U64, node : Str }

	## The evaluator's verdict. The step is that of the last state. For a
	## witness this is the step that failed. A search leaves out the state of
	## a step that stopped with an error.
	verdict : Str -> [Passed, Failed(Failure), Violated(List(U64), U64), Unreadable]
	verdict = |output| {
		status = between(output, "\"status\":\"", "\"") ?? ""
		errors = (output.split_first("\"errors\":[") ?? { before: "", after: "" }).after
		first = (output.split_first("},\"result\":") ?? { before: output, after: "" }).before
		states = first.split_on("\"#meta\":{\"index\":").len() - 1
		step = if (states == 0) 0 else states - 1
		match status {
			"ok" | "passed" if errors.starts_with("]") => Passed
			"violation" => {
				indexes = between(output, "\"violatedInvariants\":[", "]") ?? ""
				Violated(indexes.split_on(",").keep_oks(U64.from_str), step)
			}
			"failed" | "error" => Failed({
				code: between(errors, "\"code\":\"", "\"") ?? "",
				message: between(errors, "\"message\":\"", "\",\"") ?? "The evaluator gave no reason.",
				step,
				node: (between(errors, "\"#trace\":[", "]") ?? "").split_on(",").first() ?? "",
			})
			_ => Unreadable
		}
	}

	## The action of the last state in the first trace of a search.
	last_action : Str -> Str
	last_action = |output| {
		first = (output.split_first("},\"result\":") ?? { before: output, after: "" }).before
		after = (first.split_last("\"mbt::actionTaken\":\"") ?? { before: "", after: "" }).after
		unqualified((after.split_first("\"") ?? { before: "", after: "" }).before)
	}

	## What a node applies or names, such as the action of a failed step.
	node_name : Parsed, Str -> Str
	node_name = |{ table, .. }, node|
		unqualified(
			between(table, "\"id\":${node},\"kind\":\"app\",\"opcode\":\"", "\"") ?? (between(table, "\"id\":${node},\"kind\":\"name\",\"name\":\"", "\"") ?? "an expression"),
		)

	## The source line of a node, as `file:line`.
	node_place : Parsed, Str -> Str
	node_place = |parsed, node| {
		id = U64.from_str(node) ?? 0
		match parsed.lines.find_first(|{ base, .. }| id > base and id - base < 10000) {
			Ok({ source, base, places, .. }) => {
				var $line = ""
				for entry in places.split_on(" ") {
					{ before, after } = entry.split_first(":") ?? { before: "", after: "" }
					if (U64.from_str(before) ?? 10000) <= id - base {
						$line = after
					}
				}
				"${source_file(parsed, source)}:${$line}"
			}
			Err(_) => "models/${parsed.name}.qnt"
		}
	}

	## The source line of a named declaration.
	place : Parsed, Str -> Str
	place = |parsed, name| match parsed.lines.find_first(|entry| entry.name == name) {
		Ok({ source, places, .. }) => {
			first = (places.split_first(" ") ?? { before: places, after: "" }).before
			"${source_file(parsed, source)}:${(first.split_first(":") ?? { before: "", after: "" }).after}"
		}
		Err(_) => "models/${parsed.name}.qnt"
	}

	judge_witness : Parsed, Property, Str -> Try({}, Str)
	judge_witness = |parsed, { name, line, .. }, output| match Evaluator.verdict(output) {
		Passed => Ok({})
		Failed({ code, message, step, node }) =>
			Err("${parsed.name}: witness ${name} (models/${parsed.name}.qnt:${line.to_str()}) failed at step ${step.to_str()}, in ${Evaluator.node_name(parsed, node)} (${Evaluator.node_place(parsed, node)}). ${code}: ${message}")
		_ => Err("${parsed.name}: The evaluator gave no verdict on witness ${name}.")
	}

	judge_search : Parsed, Str -> Try({}, Str)
	judge_search = |parsed, output| {
		action = Evaluator.last_action(output)
		at = |step| "step ${step.to_str()}, action ${action} (${Evaluator.place(parsed, action)})"
		match Evaluator.verdict(output) {
			Passed => Ok({})
			Violated(indexes, step) => {
				names = indexes.map(
					|index| match parsed.invariants.get(index) {
						Ok({ name, line, .. }) => "${name} (models/${parsed.name}.qnt:${line.to_str()})"
						Err(_) => "an unknown invariant"
					},
				)
				Err("${parsed.name}: ${Str.join_with(names, " and ")} does not hold after ${at(step)}.")
			}
			Failed({ code, message, step, node }) =>
				Err("${parsed.name}: The search stopped after ${at(step)}, at ${Evaluator.node_name(parsed, node)} (${Evaluator.node_place(parsed, node)}). ${code}: ${message}")
			Unreadable => Err("${parsed.name}: The evaluator gave no verdict on the search.")
		}
	}

	## Each trace of a search in the Informal Trace Format.
	traces : Str -> List(Str)
	traces = |output|
		output.split_on("{\"seed\":").drop_first(1).keep_oks(
			|piece| {
				states = piece.split_first(",\"states\":")?.after
				Ok(states.split_last(",\"result\":")?.before)
			},
		)

	## Locate Quint's native evaluator executable for this platform.
	## On Windows, checks `ROC_QUINT_EVALUATOR`, `%USERPROFILE%\.quint\rust-evaluator-v0.8.0\quint_evaluator.exe`,
	## and next to `ROC_WINDOWS_QUINT` / `quint` on PATH.
	install! : () => Try(Str, Str)
	install! = || {
		explicit = (Env.var_str!("ROC_QUINT_EVALUATOR") ?? (Env.var_str!("ROC_WINDOWS_QUINT_EVALUATOR") ?? "")).trim()
		if !explicit.is_empty() and (Path.is_file!(Path.utf8(explicit)) ?? Bool.False) {
			return Ok(explicit)
		}
		is_windows = match System.target!().os() {
			Windows(_) => Bool.True
			_ => Bool.False
		}
		path_tool = if (is_windows) "quint_evaluator.exe" else "quint_evaluator"
		if Cmd.new(OsStr.from_str(path_tool)).args(["--version"]).stdout(Null).stderr(Null).run!().map_ok(|r| r.status == Exited(0)) ?? Bool.False {
			return Ok(path_tool)
		}
		if is_windows {
			userprofile = Env.var_str!("USERPROFILE") ?? ""
			candidates = [
				if (userprofile.is_empty()) "" else "${userprofile}\\.quint\\rust-evaluator-v0.8.0\\quint_evaluator.exe",
				match Env.var_str!("ROC_WINDOWS_QUINT") {
					Ok(q) => {
						dir = Path.display(Path.parent(Path.utf8(q)) ?? Path.utf8("."))
						"${dir}\\.quint\\rust-evaluator-v0.8.0\\quint_evaluator.exe"
					}
					Err(_) => ""
				},
			].drop_if(Str.is_empty)
			for candidate in candidates {
				if Path.is_file!(Path.utf8(candidate)) ?? Bool.False {
					return Ok(candidate)
				}
			}
			Err("Could not find quint_evaluator.exe v0.8.0 (checked ROC_QUINT_EVALUATOR and %USERPROFILE%\\.quint\\rust-evaluator-v0.8.0\\quint_evaluator.exe).")
		} else {
			home = Env.var_str!("HOME") ?? ""
			if !home.is_empty() {
				cached = "${home}/.quint/rust-evaluator-v0.8.0/quint_evaluator"
				if Path.is_file!(Path.utf8(cached)) ?? Bool.False {
					return Ok(cached)
				}
			}
			if Path.is_file!(Path.utf8("models/install-evaluator.sh")) ?? Bool.False {
				git = Cmd.new("git").args(["rev-parse", "--path-format=absolute", "--git-common-dir"]).capture!() ? |_| "Could not find the Git directory."
				result = Cmd.new("sh").args(["models/install-evaluator.sh", OsStr.from_str("${git.trim()}/quint-evaluator")]).run!() ? |_| "Could not start models/install-evaluator.sh."
				if result.status == Exited(0) {
					return Ok(Str.from_utf8_lossy(result.stdout_bytes).trim())
				} else {
					return Err(Str.from_utf8_lossy(result.stderr_bytes).trim())
				}
			}
			Err("Could not find quint_evaluator v0.8.0.")
		}
	}
}

file_digests! : List(Str) => Try(Dict(Str, Str), Str)
file_digests! = |paths| {
	if paths.is_empty() {
		return Ok(Dict.empty())
	}
	script = "import hashlib, sys; [print(hashlib.sha256(open(p, 'rb').read().replace(b'\\r\\n', b'\\n')).hexdigest() + '  ' + p) for p in sys.argv[1:]]"
	python = find_python!()
	output = Cmd.new(OsStr.from_str(python)).args(["-c", script].concat(paths).map(OsStr.from_str)).capture!() ? |_| "Could not compute SHA-256 digests with ${python}."
	var $digests = Dict.empty()
	for line in output.split_on("\n") {
		match line.trim_end().split_first("  ") {
			Ok({ before, after }) => {
				$digests = $digests.insert(after, before)
			}
			Err(_) => {}
		}
	}
	Ok($digests)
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

## `NAME LINE NODE`.
property : Str -> Try(Evaluator.Property, [Malformed])
property = |text| match text.split_first(" ") {
	Ok({ before: name, after }) => match after.split_first(" ") {
		Ok({ before, after: node }) => Ok({ name, line: U64.from_str(before) ? |_| Malformed, node })
		Err(_) => Err(Malformed)
	}
	Err(_) => Err(Malformed)
}

between : Str, Str, Str -> Try(Str, [Missing])
between = |text, opening, closing| match text.split_first(opening) {
	Ok({ after, .. }) => match after.split_first(closing) {
		Ok({ before, .. }) => Ok(before)
		Err(_) => Err(Missing)
	}
	Err(_) => Err(Missing)
}

unqualified : Str -> Str
unqualified = |name| name.split_on("::").last() ?? name

source_file : Evaluator.Parsed, U64 -> Str
source_file = |parsed, index| match parsed.sources.get(index) {
	Ok({ file, .. }) => file
	Err(_) => "models/${parsed.name}.qnt"
}

test_model : Try(Evaluator.Parsed, Str)
test_model = Evaluator.read(
	"m",
	Str.join_with(
		[
			"# Generated.",
			"source d1 models/m.qnt",
			"main m",
			"init {\"id\":1}",
			"step {\"id\":2}",
			"invariant small 7 {\"id\":3}",
			"invariant even 8 {\"id\":4}",
			"witness goesTest 12 50001",
			"def 50001 {\"id\":50001,\"kind\":\"app\",\"opcode\":\"rules::go\"}",
			"use 50001 50001 50009",
			"def 60001 {\"value\":@@rows@@}",
			"use 60001 60001",
			"lines goesTest 0 50000 1:12 5:13 9:15",
			"lines go 0 70000 1:3",
		],
		"\n",
	),
)

## A definition is written once and used by every node that refers to it.
expect match test_model {
	Ok({ table, witnesses, .. }) =>
		table == "{\"50001\":{\"id\":50001,\"kind\":\"app\",\"opcode\":\"rules::go\"},\"50009\":{\"id\":50001,\"kind\":\"app\",\"opcode\":\"rules::go\"},\"60001\":{\"value\":@@rows@@}}" and
			witnesses.map(|{ node, .. }| node) == ["{\"id\":50001,\"kind\":\"app\",\"opcode\":\"rules::go\"}"]
	Err(_) => Bool.False
}

expect Evaluator.read("m", "").is_err() and Evaluator.read("m", "source d f\nwitness goesTest 12 50001\nuse 1 2").is_err()

expect Evaluator.fill("[@@rows@@],@@N@@", [("N", "3"), ("rows", "1,2")]) == Ok("[1,2],3") and Evaluator.fill("@@N@@", []).is_err()

## A failed search names the invariant, the step, the action and the lines.
expect {
	state = |index, action| "{\"#meta\":{\"index\":${index}},\"mbt::actionTaken\":\"${action}\"}"
	trace = "{\"seed\":1,\"states\":{\"#meta\":{\"format\":\"ITF\"},\"states\":[${state("0", "init")},${state("1", "rules::go")}]},\"result\":false}"
	output = |status, errors, violated| "{\"status\":\"${status}\",\"errors\":[${errors}],\"bestTraces\":[${trace}],\"violatedInvariants\":[${violated}]}"
	error = "{\"code\":\"QNT510\",\"message\":\"Out of bounds, nth(7)\",\"#trace\":[50009]}"
	match test_model {
		Ok(parsed) =>
			Evaluator.judge_search(parsed, output("ok", "", "")) == Ok({}) and
				Evaluator.judge_search(parsed, output("violation", "", "1")) == Err("m: even (models/m.qnt:8) does not hold after step 1, action go (models/m.qnt:3).") and
					Evaluator.judge_search(parsed, output("error", error, "")) == Err("m: The search stopped after step 1, action go (models/m.qnt:3), at an expression (models/m.qnt:15). QNT510: Out of bounds, nth(7)") and
						Evaluator.judge_search(parsed, "").is_err() and Evaluator.traces(output("ok", "", "")).len() == 1
		Err(_) => Bool.False
	}
}

## A failed witness names its action and line too.
expect match test_model {
	Ok(parsed) => {
		output = "{\"name\":\"goesTest\",\"status\":\"failed\",\"errors\":[{\"code\":\"QNT513\",\"message\":\"Cannot continue\",\"#trace\":[50001]}],\"seed\":3,\"traces\":[{\"seed\":3,\"states\":{\"states\":[{\"#meta\":{\"index\":0}}]},\"result\":false}]}"
		parsed.witnesses.map(|witness| Evaluator.judge_witness(parsed, witness, output)) == [Err("m: witness goesTest (models/m.qnt:12) failed at step 0, in go (models/m.qnt:12). QNT513: Cannot continue")]
	}
	Err(_) => Bool.False
}

## Every node of the recorded rows has its own number.
expect {
	text = Evaluator.rows([{ name: "a", args: [1, -2] }, { name: "b", args: [] }, { name: "c", args: [3] }])
	ids = text.split_on("\"id\":").drop_first(1).keep_oks(|part| Ok(part.split_first(",")?.before))
	ids.len() == 18 and Set.from_list(ids).len() == 18 and text.contains("\"value\":-2}")
}
