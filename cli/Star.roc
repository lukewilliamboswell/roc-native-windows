import cli.Cmd
import cli.OsStr
import cli.Path
import cli.Stdout
import cli.System
import App
import Command

## Build and run the app's roc-star suites from the app directory.
Star := [].{
	correctness : Str
	correctness = "tests/star/correctness.roc"

	performance : Str
	performance = "tests/star/perf.roc"

	work : Str
	work = "${App.work}/star"

	artifacts : Str
	artifacts = ".roc-star"

	growth_args : List(Str)
	growth_args = ["bench", "--fail-on=max-growth"]

	intel_notice : Str
	intel_notice = "On Intel Macs, star runs roc check and roc test on both suites because campaigns and benches require Apple silicon, Linux x64, or Windows x64."

	InventoryItem : { name : Str, kind : [Property, Verification, Workload, Other] }

	run! : Command.StarOptions => Try({}, _)
	run! = |chosen| {
		host = System.target!()
		mode = match (host.os(), host.arch()) {
			(MacOS(_), X64) => CheckOnly
			(MacOS(_), Arm64) | (Linux(_), X64) => RunNative("")
			(Windows(_), X64) => RunNative(".exe")
			_ => return Err(StarNotHere)
		}
		compiler = App.roc_compiler!()?
		match mode {
			CheckOnly => check_only!(compiler)
			RunNative(suffix) => {
				{ source, file, build_flag } = Star.build_plan(chosen.mode)
				require_source!(source)?
				Path.create_all!(Path.utf8(Star.work))?
				program = Path.absolute!(Path.utf8("${Star.work}/${file}${suffix}"))?.display()
				star_roc!(compiler, ["build", build_flag, source, "--output=${program}"])?
				if chosen.mode == Growth {
					command(program, Star.growth_args).call!().map_err(|_| StarStepFailed("roc-star bench --fail-on=max-growth"))
				} else {
					run_targets!(program, chosen)
				}
			}
		}
	}

	build_plan : Command.StarMode -> { source : Str, file : Str, build_flag : Str }
	build_plan = |mode|
		if mode == Growth {
			{ source: Star.performance, file: "measure", build_flag: "--debug" }
		} else {
			{ source: Star.correctness, file: "campaign", build_flag: "--fuzz" }
		}

	report_of : Str, Str -> [Passed, Failed, Elsewhere]
	report_of = |text, name| {
		parsed : Try({ target : Str, outcome : Str }, _)
		parsed = Json.parse(text)
		match parsed {
			Ok({ target, outcome }) if target == name => if (outcome == "passed") Passed else Failed
			_ => Elsewhere
		}
	}

	stays : Str -> Bool
	stays = |name| ["report.json", "summary.md", "run.log"].contains(name)

	listed : Str -> List(InventoryItem)
	listed = |printed|
		printed.split_on("\n").map(|line| line.drop_suffix("\r")).drop_if(Str.is_empty).map(
			|line|
				match line.split_on("\t") {
					[name] => { name, kind: Property }
					[name, kind] => {
						discipline = match kind {
							"model explore" | "model mutants" | "fuzz mutants" | "solve" => Verification
							"bench workload" | "bench scenario" => Workload
							_ => Other
						}
						{ name, kind: discipline }
					}
					_ => { name: line, kind: Other }
				},
		)

	can_run : Command.StarMode, InventoryItem -> Bool
	can_run = |mode, item|
		match (mode, item.kind) {
			(Campaign(_), Property) | (Campaign(_), Verification) | (Explore(_), Property) | (Examples, Property) => Bool.True
			_ => Bool.False
		}

	pick : List(InventoryItem), Command.StarOptions -> Try(List(InventoryItem), _)
	pick = |inventory, chosen| {
		runnable = inventory.keep_if(|item| Star.can_run(chosen.mode, item))
		allowed = runnable.map(|item| item.name)
		if chosen.names.is_empty() {
			return if (runnable.is_empty()) Err(NoStarTargets) else Ok(runnable)
		}
		known = inventory.map(|item| item.name)
		unknown = chosen.names.drop_if(|name| known.contains(name))
		if !unknown.is_empty() {
			return Err(UnknownStarTargets({ unknown, known: allowed }))
		}
		disallowed = chosen.names.drop_if(|name| allowed.contains(name))
		if !disallowed.is_empty() {
			return Err(StarWrongMode({ selected: disallowed, allowed }))
		}
		Ok(chosen.names.keep_oks(|name| runnable.find_first(|item| item.name == name)))
	}

	corpus : Str -> Str
	corpus = |name| "${Star.artifacts}/corpus/${Crypto.SHA256.hash(name.to_utf8()).to_hex()}"

	runner_args : Command.StarMode, InventoryItem -> List(Str)
	runner_args = |mode, item| {
		selector = "--target=${item.name}"
		match mode {
			Campaign(_) if item.kind == Verification => ["suite", selector]
			Campaign({ seed, runs }) => [selector, "run", Star.corpus(item.name), "--seed=${seed.to_str()}", "--runs=${runs.to_str()}", "--agent"]
			Explore({ seconds }) => [selector, "run", Star.corpus(item.name), "--time=${seconds.to_str()}", "--agent"]
			Examples => [selector, "check", "--agent"]
			Growth => Star.growth_args
		}
	}
}

require_source! : Str => Try({}, _)
require_source! = |source| {
	if Path.exists!(Path.utf8(source))? {
		Ok({})
	} else {
		Err(NoStarSuite(source))
	}
}

check_only! : Str => Try({}, _)
check_only! = |compiler| {
	Stdout.line!(Star.intel_notice)?
	for source in [Star.correctness, Star.performance] {
		require_source!(source)?
		star_roc!(compiler, ["check", source])?
		star_roc!(compiler, ["test", source])?
	}
	Ok({})
}

star_roc! : Str, List(Str) => Try({}, _)
star_roc! = |compiler, args| command(compiler, args).call!().map_err(|_| StarStepFailed("roc ${Str.join_with(args, " ")}"))

command = |program, args| Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str))

run_targets! : Str, Command.StarOptions => Try({}, _)
run_targets! = |program, chosen| {
	printed = command(program, ["--list-targets"]).capture!() ? |_| StarStepFailed("roc-star --list-targets")
	selected = Star.pick(Star.listed(printed), chosen)?
	reports = "${Star.artifacts}/reports"
	var $failed = []
	var $kept = []
	for item in selected {
		child = command(program, Star.runner_args(chosen.mode, item))
		runner = if item.kind == Verification {
			dir = Path.utf8(Star.artifacts)
			Path.create_all!(dir)?
			Stdout.line!("Saving the suite report for ${item.name} under ${Star.artifacts}/.")?
			child.cwd(dir)
		} else {
			child
		}
		before = entries!(reports)?
		result = runner.inherit_stdio().run!()?
		for report in entries!(reports)?.drop_if(|name| before.contains(name)).map(|name| "${reports}/${name}") {
			match Star.report_of(Path.read_utf8!(Path.utf8("${report}/report.json")) ?? "", item.name) {
				Passed if result.status == Exited(0) => trim!(report)?
				Elsewhere => {}
				_ => {
					$kept = $kept.append(report)
				}
			}
		}
		if result.status != Exited(0) {
			$failed = $failed.append(item.name)
		}
	}
	if $failed.is_empty() {
		Ok({})
	} else {
		Err(StarFailed({ failed: $failed, reports: $kept }))
	}
}

entries! : Str => Try(List(Str), _)
entries! = |dir| {
	if !Path.is_dir!(Path.utf8(dir))? {
		return Ok([])
	}
	Ok(Path.list!(Path.utf8(dir))?.keep_oks(|path| Path.filename(path).map_ok(Path.display)))
}

trim! : Str => Try({}, _)
trim! = |report| {
	for name in entries!(report)? {
		if !Star.stays(name) {
			path = Path.utf8("${report}/${name}")
			if (Path.is_dir!(path)?) Path.delete_all!(path)? else Path.delete!(path)?
		}
	}
	Ok({})
}

expect {
	report = |target, outcome| "{\"format\":\"roc-star-quality/2\",\"target\":\"${target}\",\"outcome\":\"${outcome}\",\"examples\":[{\"outcome\":\"passed\"}]}"
	[report("queue", "passed"), report("queue", "failed"), report("lrc", "passed"), "", "{\"target\":\"que"].map(|text| Star.report_of(text, "queue")) == [Passed, Failed, Elsewhere, Elsewhere, Elsewhere]
}

expect ["report.json", "example-0.bin", "original-run.shared", "summary.md", "failures", "run.log"].keep_if(Star.stays) == ["report.json", "summary.md", "run.log"]

expect {
	actual = [[], ["--check", "lrc-parse"], ["lrc-parse", "--time", "60", "queue"], ["--growth"]].map(Command.parse_star)
	actual == [
		Ok({ mode: Campaign({ seed: 1, runs: 10_000 }), names: [] }),
		Ok({ mode: Examples, names: ["lrc-parse"] }),
		Ok({ mode: Explore({ seconds: 60 }), names: ["lrc-parse", "queue"] }),
		Ok({ mode: Growth, names: [] }),
	]
}

expect {
	corpus = ".roc-star/corpus/892f0bc5af086ef14ebba805adf12803f542db9139fdd207316ad73e04fe290f"
	match Star.listed("lrc-parse\r\nqueue model\tmodel explore\r\nlrc parse\tbench workload\r\n") {
		[fuzz, model, bench] =>
			fuzz == { name: "lrc-parse", kind: Property }
				and model == { name: "queue model", kind: Verification }
				and bench == { name: "lrc parse", kind: Workload }
				and Star.runner_args(Campaign({ seed: 1, runs: 10_000 }), fuzz) == ["--target=lrc-parse", "run", corpus, "--seed=1", "--runs=10000", "--agent"]
				and Star.runner_args(Campaign({ seed: 1, runs: 10_000 }), model) == ["suite", "--target=queue model"]
				and Star.runner_args(Examples, fuzz) == ["--target=lrc-parse", "check", "--agent"]
				and Star.runner_args(Explore({ seconds: 1 }), fuzz) == ["--target=lrc-parse", "run", corpus, "--time=1", "--agent"]
				and Star.runner_args(Growth, bench) == ["bench", "--fail-on=max-growth"]
		_ => Bool.False
	}
}

expect {
	inventory = Star.listed("lrc-parse\nqueue model\tmodel explore\nqueue\nbench\tbench workload\n")
	Star.pick(inventory, { mode: Examples, names: ["queue", "lrc-parse"] }).map_ok(|items| items.map(|item| item.name)) == Ok(["queue", "lrc-parse"])
		and Star.pick(inventory, { mode: Campaign({ seed: 1, runs: 10_000 }), names: [] }).map_ok(|items| items.map(|item| item.name)) == Ok(["lrc-parse", "queue model", "queue"])
		and Star.pick(inventory, { mode: Examples, names: ["bad"] }) == Err(UnknownStarTargets({ unknown: ["bad"], known: ["lrc-parse", "queue"] }))
		and Star.pick(inventory, { mode: Examples, names: ["queue model"] }) == Err(StarWrongMode({ selected: ["queue model"], allowed: ["lrc-parse", "queue"] }))
}

expect Star.build_plan(Campaign({ seed: 1, runs: 10_000 })) == { source: "tests/star/correctness.roc", file: "campaign", build_flag: "--fuzz" }
	and Star.build_plan(Examples).build_flag == "--fuzz"
	and Star.build_plan(Growth) == { source: "tests/star/perf.roc", file: "measure", build_flag: "--debug" }
