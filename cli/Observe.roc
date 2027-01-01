import SpecFile

## Read a finished observatory capture using the embedded query pack.
Observe := [].{
	Query : [Health, Summary, Launch, Findings, SlowTicks, Turns, Syncs, Mounts, IdleWork, Effects, Workers, Frames, InputLatency, Resources, Allocations, SpecSteps, Logs, Transitions, Native]
	Reading : [Overview, One(Query), Compare({ other : Str }), Growth({ medium : Str, large : Str }), Around({ seq : U64 }), ListQueries]
	Request : { capture : Str, reading : Reading }

	## `--judge` takes a recording and its spec, as many pairs as wanted.
	Invocation : [ListOnly, Inspect(Request), Judge(List({ capture : Str, spec : Str }))]

	Error : [MissingCapture, CaptureNotFound(Str), CaptureIsDirectory(Str), CompareTargetNotFound(Str), GrowthSizesMissing, UnknownQuery(Str), InvalidSeq(Str), FramesUnavailable, SpecStepsUnavailable, UnexpectedArguments(List(Str)), MissingSpec(Str), BadSpec(Str), JudgedToFail(U64), OtherSchema({ found : Str, wanted : Str }), SqliteMissing, QueryFailed({ query : Str, exit_code : I32, stderr : Str }), QueryFilesFailed(Str)]

	queries : List(Query)
	queries = [Health, Summary, Launch, Findings, SlowTicks, Turns, Syncs, Mounts, IdleWork, Effects, Workers, Frames, InputLatency, Resources, Allocations, SpecSteps, Logs, Transitions, Native]

	query_name : Query -> Str
	query_name = |query|
		match query {
			Health => "health"
			Summary => "summary"
			Launch => "launch"
			Findings => "findings"
			SlowTicks => "slow_ticks"
			Turns => "turns"
			Syncs => "syncs"
			Mounts => "mounts"
			IdleWork => "idle_work"
			Effects => "effects"
			Workers => "workers"
			Frames => "frames"
			InputLatency => "input_latency"
			Resources => "resources"
			Allocations => "allocations"
			SpecSteps => "spec_steps"
			Logs => "logs"
			Transitions => "transitions"
			Native => "native"
		}

	query_names : List(Str)
	query_names = Observe.queries.map(Observe.query_name).concat(["compare", "growth"])

	parse : List(Str) -> Try(Invocation, Error)
	parse = |args|
		match args {
			[] | ["", ..] => Err(MissingCapture)
			["--list"] => Ok(ListOnly)
			["--list", .. as extra] => Err(UnexpectedArguments(extra))
			["--judge"] => Err(MissingCapture)
			["--judge", .. as rest] => Observe.pairs(rest, []).map_ok(|found| Judge(found))
			[capture, .. as rest] => Observe.parse_reading(rest).map_ok(|reading| Inspect({ capture, reading }))
		}

	pairs : List(Str), List({ capture : Str, spec : Str }) -> Try(List({ capture : Str, spec : Str }), Error)
	pairs = |args, found|
		match args {
			[] => Ok(found)
			[capture] => Err(MissingSpec(capture))
			[capture, spec, .. as rest] => Observe.pairs(rest, found.append({ capture, spec }))
		}

	parse_reading : List(Str) -> Try(Reading, Error)
	parse_reading = |args|
		match args {
			[] => Ok(Overview)
			["compare"] | ["compare", ""] => Err(CompareTargetNotFound(""))
			["compare", path] => Ok(Compare({ other: path }))
			["growth", medium, large] if !medium.is_empty() and !large.is_empty() => Ok(Growth({ medium, large }))
			["growth", ..] => Err(GrowthSizesMissing)
			["--seq"] => Err(InvalidSeq(""))
			["--seq", raw] => {
				if raw.is_empty() or !raw.to_utf8().all(|byte| byte >= '0' and byte <= '9') {
					return Err(InvalidSeq(raw))
				}
				number = U64.from_str(raw) ? |_| InvalidSeq(raw)
				if (number == 0) Err(InvalidSeq(raw)) else Ok(Around({ seq: number }))
			}
			[name] => Observe.queries.find_first(|query| Observe.query_name(query) == name).map_ok(|query| One(query)).map_err(|_| UnknownQuery(name))
			extra => Err(UnexpectedArguments(extra))
		}

	sizes : List({ capture : Str, spec : Str }) -> List({ file : Str, small : Str, medium : Str, large : Str })
	sizes = |ran| {
		sized = ran.keep_if(|{ spec, .. }| SpecFile.source_file(spec) != spec)
		sources = sized.map(|{ spec, .. }| SpecFile.source_file(spec)).fold([], |seen, source| if (seen.contains(source)) seen else seen.append(source))
		sources.keep_oks(
			|source| {
				runs = sized.keep_if(|{ spec, .. }| SpecFile.source_file(spec) == source)
				match runs.sort_with(|a, b| if (SpecFile.run_size(a.spec) < SpecFile.run_size(b.spec)) Before else After) {
					[small, medium, large] => Ok({ file: source.split_on("/").last() ?? source, small: small.capture, medium: medium.capture, large: large.capture })
					_ => Err(NotAll)
				}
			},
		)
	}

	unsized : List({ capture : Str, spec : Str }) -> List({ capture : Str, count : U64 })
	unsized = |ran| {
		same = |a, b| SpecFile.source_file(a.spec) == SpecFile.source_file(b.spec)
		sized = ran.keep_if(|{ spec, .. }| SpecFile.source_file(spec) != spec)
		firsts = sized.fold([], |seen, run| if (seen.any(|other| same(other, run))) seen else seen.append(run))
		firsts.map(|run| { capture: run.capture, count: sized.count_if(|other| same(other, run)) }).drop_if(|{ count, .. }| count == 3)
	}

	queries_dir : Str
	queries_dir = "build/observatory/queries"

	file_arg : Str -> Str
	file_arg = |path| if (path.starts_with("-") or path.starts_with("file:") or path == ":memory:") "./${path}" else path

	targets_args : List(Str)
	targets_args = ["-cmd", ".read ${Observe.queries_dir}/targets.sql"]

	setup_args : Reading -> List(Str)
	setup_args = |reading|
		match reading {
			Compare({ other: other }) => attached(other, "other").concat(Observe.targets_args)
			Growth({ medium, large }) => attached(medium, "medium").concat(attached(large, "large"))
			Overview | One(Findings) => Observe.targets_args
			Around({ seq: seq }) => ["-cmd", ".parameter set @seq ${seq.to_str()}"]
			_ => []
		}

	reading_files : Observe.Reading -> List(Str)
	reading_files = |reading|
		match reading {
			Overview => ["health", "summary", "findings"]
			One(query) => [Observe.query_name(query)]
			Compare(_) => ["compare", "rises"]
			Growth(_) => ["growth"]
			Around(_) => ["transition_at"]
			ListQueries => []
		}
}

attached : Str, Str -> List(Str)
attached = |path, name| ["-cmd", "ATTACH '${Observe.file_arg(path).replace_each("'", "''")}' AS ${name}"]

expect Observe.parse(["s.db", "growth", "m.db", "l.db"]) == Ok(Inspect({ capture: "s.db", reading: Growth({ medium: "m.db", large: "l.db" }) }))
expect [["growth"], ["growth", "m.db"], ["growth", "m.db", ""], ["growth", "a", "b", "c"]].all(|rest| Observe.parse(["s.db"].concat(rest)) == Err(GrowthSizesMissing))
expect Observe.setup_args(Growth({ medium: "m's.db", large: "l.db" })) == ["-cmd", "ATTACH 'm''s.db' AS medium", "-cmd", "ATTACH 'l.db' AS large"]
expect Observe.parse([]) == Err(MissingCapture)
expect Observe.parse(["--list"]) == Ok(ListOnly)
expect Observe.parse(["--list", "extra"]) == Err(UnexpectedArguments(["extra"]))
expect Observe.parse(["run.db", "frames"]) == Ok(Inspect({ capture: "run.db", reading: One(Frames) }))
expect Observe.parse(["run.db", "native"]) == Ok(Inspect({ capture: "run.db", reading: One(Native) }))
expect Observe.parse(["run.db", "resources"]) == Ok(Inspect({ capture: "run.db", reading: One(Resources) }))
expect Observe.parse(["run.db"]) == Ok(Inspect({ capture: "run.db", reading: Overview }))
expect Observe.queries.all(|query| Observe.parse(["run.db", Observe.query_name(query)]) == Ok(Inspect({ capture: "run.db", reading: One(query) })))
expect Observe.parse(["run.db", "compare", "other.db"]) == Ok(Inspect({ capture: "run.db", reading: Compare({ other: "other.db" }) }))
expect Observe.parse(["run.db", "compare"]) == Err(CompareTargetNotFound(""))
expect Observe.parse(["run.db", "--seq"]) == Err(InvalidSeq(""))
expect Observe.parse(["run.db", "--seq", "18446744073709551615"]) == Ok(Inspect({ capture: "run.db", reading: Around({ seq: 18_446_744_073_709_551_615 }) }))
expect Observe.parse(["run.db", "--seq", "4412"]) == Ok(Inspect({ capture: "run.db", reading: Around({ seq: 4412 }) }))
expect ["", "0", "-1", "+1", " 1", "1.5", "a", "18446744073709551616"].all(|raw| Observe.parse(["run.db", "--seq", raw]) == Err(InvalidSeq(raw)))
expect Observe.parse(["--judge", "a.db", "a.scm", "b.db", "b.scm"]) == Ok(Judge([{ capture: "a.db", spec: "a.scm" }, { capture: "b.db", spec: "b.scm" }]))
expect Observe.parse(["--judge", "a.db"]) == Err(MissingSpec("a.db")) and Observe.parse(["--judge"]) == Err(MissingCapture)
expect {
	pair = |spec| { capture: "${spec}.db", spec }
	all = ["b/t.scm", "a/t@64.scm", "a/t@8.scm", "a/t@256.scm", "b/t@8.scm", "b/t@16.scm"].map(pair)
	Observe.sizes(all) == [{ file: "t.scm", small: "a/t@8.scm.db", medium: "a/t@64.scm.db", large: "a/t@256.scm.db" }]
		and Observe.unsized(all) == [{ capture: "b/t@8.scm.db", count: 2 }]
}
expect Observe.parse(["run.db", "bad"]) == Err(UnknownQuery("bad"))
expect Observe.parse(["run.db", "turns", "extra"]) == Err(UnexpectedArguments(["turns", "extra"]))
