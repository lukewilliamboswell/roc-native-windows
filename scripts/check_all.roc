#!/usr/bin/env roc-stable
app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	roc: "0.1.0",
	tool: "../cli/development.roc",
}

import cli.Cmd
import cli.Duration
import cli.Env
import cli.Monotonic
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import tool.SpecRun
import tool.VariantFiles
import src/BuildProfile
import src/CaptureRun
import src/CaptureTimes
import src/HostRecord
import src/Jobs
import src/Manual
import src/Programs
import src/Release
import src/Repo
import src/SmokeBuild
import src/Spec
import src/SpecCase
import src/SpecFile
import src/StarPins
import src/Upstream

## The `check` task, the repository's tiered gate:
##     blueprint run check              # run every stage in full
##     blueprint run check -- --smoke   # run the fast pull-request smoke gate
##     blueprint run check -- --bench   # run the heavy benchmark stages
##     blueprint run check -- STAGE...  # run named stages in gate order
main! : List(OsStr) => Try({}, _)
main! = |raw_args| {
	args = raw_args.map(OsStr.display).drop_if(|arg| arg == "--")
	chosen = match Repo.selection(args) {
		Ok(found) => found
		Err(Unknown(stage)) => {
			warn!("check: unknown stage ${stage}. Valid stages: ${Str.join_with(Repo.stages, ", ")}")
			return Err(Exit(2))
		}
		Err(NotInTier({ stage, tier })) => {
			tier_name = match tier {
				Smoke => "--smoke"
				Bench => "--bench"
				Full => "full"
			}
			warn!("check: stage ${stage} does not belong to ${tier_name}")
			return Err(Exit(2))
		}
		Err(TwoTiers) => {
			warn!("check: pass at most one of --smoke or --bench")
			return Err(Exit(2))
		}
		Err(TierUpdate) => {
			warn!("check: --update cannot be combined with --smoke or --bench")
			return Err(Exit(2))
		}
	}
	colour = colour!()
	var $failed = []
	var $times = []
	for stage in chosen.stages {
		began = Monotonic.now!()
		note!("=== Stage: ${stage} ===")
		problems = run_stage!(stage, chosen.tier, chosen.update, colour)?
		ms = Monotonic.elapsed!(began).to_millis()
		$times = $times.append({ stage, ms })
		if problems.is_empty() {
			note!("${Repo.paint("PASS", colour)} ${stage} (${Repo.minutes(ms)})")
		} else {
			for problem in problems {
				warn!("  ${problem}")
			}
			$failed = $failed.append(stage)
		}
	}
	note!("")
	note!("Stage timings:")
	for line in Repo.times($times) {
		note!(line)
	}
	omitted = Repo.not_run(chosen.tier, chosen.stages)
	if !omitted.is_empty() {
		note!("")
		note!("Not run in this invocation:")
		for line in omitted {
			note!("  ${line}")
		}
	}
	if $failed.is_empty() {
		Ok({})
	} else {
		warn!("FAILED stages: ${Str.join_with($failed, ", ")}")
		Err(Exit(1))
	}
}

run_stage! : Str, Repo.Tier, Bool, Bool => Try(List(Str), _)
run_stage! = |stage, tier, update, colour|
	match stage {
		"pins" => pins!()
		"engine" => engine!()
		"fmt" => fmt!(colour)
		"scripts" => scripts!()
		"specs" => specs!()
		"manual" => manual!()
		# TODO(glue-memory-divergence)
		"glue" => {
			extra = if ((Env.var_str!("ROC_WINDOWS_RUN_GLUE") ?? "") == "1") ["--run-roc-glue"] else []
			run!("roc-stable", ["scripts/build.roc", "--", "glue", "--check"].concat(extra))
		}
		"build" => build!(tier)
		"tool" => if (update) update_tool!() else tool!()
		"host-tests" => {
			bench_arg = if (tier == Smoke) [] else ["--bench"]
			run!("roc-stable", ["scripts/host_tests.roc", "--"].concat(bench_arg))
		}
		"test" => test!(tier)
		"star" => run!(
			"roc-stable",
			["scripts/star.roc", "--", "test"].concat(
				match tier {
					Smoke => ["--smoke"]
					Bench => ["--bench"]
					Full => []
				},
			),
		)
		"examples" => examples!(tier)
		"fixtures" => fixtures!(tier)
		"bench" => bench!(tier)
		"models" => run!(
			"roc-stable",
			["scripts/models.roc", "--"].concat(
				match tier {
					Smoke => ["--smoke"]
					Full | Bench => []
				},
			),
		)
		"matrix" => matrix!(update)
		"bundle" => run!("roc-stable", ["scripts/bundle.roc", "--", "--prebuilt", "--test"])
		_ => Ok(["no such stage: ${stage}"])
	}

## Files git tracks or would track (excluding files deleted in the working tree).
tracked! : List(Str) => Try(List(Str), _)
tracked! = |paths| {
	listed = Cmd.new("git").args(["ls-files", "--cached", "--others", "--exclude-standard", "--"].concat(paths).map(OsStr.from_str)).capture!()?
	var $found = []
	for path in listed.replace_each("\r\n", "\n").split_on("\n").keep_if(|line| !line.is_empty()) {
		if Path.is_file!(Path.utf8(path)) ?? Bool.False {
			$found = $found.append(path)
		}
	}
	Ok($found)
}

## Verify roc-policy rules, stray pin bans, package URLs, `TODO(name)` budget,
## and roc-star platform pins.
pins! : () => Try(List(Str), _)
pins! = || {
	policies = [
		Jobs.step("roc-policy", ["check", "--root", "."]),
		Jobs.step("roc-policy", ["check-pins", "--root", ".", "--exclude", "build/**", "--exclude", ".claude/**", "--exclude", "models/node_modules/**", "--exclude", "host/target/**", "--exclude", "packaging/target/**"]),
	]
	var $problems = Jobs.problems!(policies.len(), policies.map(|step| { name: step.shown, steps: [step] })).map_err(|problem| JobsFailed(problem))?
	for path in Repo.stray_pins {
		if Path.exists!(Path.utf8(path))? {
			$problems = $problems.append("${path} pins a compiler; only the scripts under scripts/ may")
		}
	}
	var $roots = []
	for path in tracked!(["examples", "tests", "bench"])?.keep_if(|path| path.ends_with(".roc")) {
		$roots = $roots.append({ path, source: Path.read_utf8!(Path.utf8(path))? })
	}
	$problems = $problems.concat(
		Repo.package_pin_problems({
			main_root: Path.read_utf8!(Path.utf8("platform/main.roc"))?,
			deps: Cmd.new("roc-stable").args(["deps", "platform/main.roc"].map(OsStr.from_str)).capture!()?,
			test_root: Path.read_utf8!(Path.utf8("platform/test.roc"))?,
			apps: $roots,
		}),
	)
	match Upstream.pinned(Path.read_utf8!(Path.utf8("Blueprint.roc"))?) {
		Err(_) => {
			$problems = $problems.append("Blueprint.roc has no `tooling = { compiler: \"...\" }` line to read the Roc version from.")
		}
		Ok(roc) => {
			listing = Cmd.new("git").args(["grep", "--untracked", "-niI", "todo"].map(OsStr.from_str)).capture!()?
			source = Path.read_utf8!(Path.utf8("UPSTREAM_COMPILER_BUGS.md"))?
			$problems = $problems.concat(Upstream.problems({ source, listing, roc }))
			known = Upstream.sections(source).map(|section| section.name)
			for { name, broken, .. } in Repo.matrix_apps {
				for { bug, .. } in broken.drop_if(|build| known.contains(build.bug)) {
					$problems = $problems.append("scripts/src/Repo.roc: the matrix leaves out builds of ${name} for `${bug}`, and UPSTREAM_COMPILER_BUGS.md has no section of that name.")
				}
			}
		}
	}
	match StarPins.pinned(Path.read_utf8!(Path.utf8("Blueprint.roc"))?) {
		Err(_) => {
			$problems = $problems.append("Pin exactly one roc-star platform in Blueprint.roc's RocPackages.")
		}
		Ok(url) => {
			for path in tracked!(["tests/star", "examples"])?.keep_if(StarPins.suite) {
				if !StarPins.matches(Path.read_utf8!(Path.utf8(path))?, url) {
					$problems = $problems.append("${path} must name the roc-star platform in Blueprint.roc (${url}).")
				}
			}
		}
	}
	Ok($problems)
}

engine! : () => Try(List(Str), _)
engine! = || {
	facade = run!("roc-stable", ["scripts/build.roc", "--", "engine", "--check"])?
	parity = run!("roc-stable", ["scripts/ui_gen.roc", "--", "--check"])?
	Ok(facade.concat(parity))
}

fmt! : Bool => Try(List(Str), _)
fmt! = |colour| {
	sources = tracked!(["platform", "examples", "bench", "cli", "tests"])?.keep_if(|path| path.ends_with(".roc"))
	var $checked = []
	for path in sources {
		match Repo.fmt_skip(path) {
			Ok(reason) => note!(" ${Repo.paint("SKIP", colour)} ${path}: ${reason}")
			Err(Checked) => {
				$checked = $checked.append(path)
			}
		}
	}
	sources_fmt = if $checked.is_empty() {
		[]
	} else {
		run!("roc", ["fmt", "--check"].concat($checked))?
	}
	script_files = tracked!(["scripts"])?.keep_if(|path| path.ends_with(".roc"))
	scripts = if script_files.is_empty() {
		[]
	} else {
		run!("roc-stable", ["fmt", "--check"].concat(script_files))?
	}
	note!("${$checked.len().to_str()} of ${sources.len().to_str()} platform, example, bench, fixture and tool sources checked")
	Ok(sources_fmt.concat(scripts))
}

scripts! : () => Try(List(Str), _)
scripts! = || {
	var $problems = run!("roc-stable", ["test", "scripts/src/test.roc"])?
	for script in tracked!(["scripts"])?.keep_if(|path| path.ends_with(".roc") and !path.starts_with("scripts/src/") and path != "scripts/docs-examples.roc.in") {
		$problems = $problems.concat(run!("roc-stable", ["test", script])?)
	}
	$problems = $problems.concat(HostRecord.check!("build/host-record-check") ? |problem| BuildFailed(problem))
	if Path.exists!(Path.utf8("scripts/test_check_observatory.py"))? {
		$problems = $problems.concat(run!("python", ["scripts/test_check_observatory.py"])?)
	}
	Ok($problems)
}

specs! : () => Try(List(Str), _)
specs! = || {
	found = tracked!(["examples", "bench", "tests"])?.keep_if(|path| path.ends_with(".scm"))
	var $problems = []
	for path in found {
		source = Path.read_utf8!(Path.utf8(path))?
		match Spec.spec_parse(path, source) {
			Ok(scenario) => {
				match scenario.sizes {
					Each({ small, medium, large, .. }) => {
						for size in [small, medium, large] {
							run_path = "${path.drop_suffix(".scm")}@${size.to_str()}.scm"
							match SpecFile.parse(run_path, source) {
								Ok(_) => {}
								Err(issue) => {
									$problems = $problems.append(SpecFile.located(run_path, issue))
								}
							}
						}
					}
					Once => {}
				}
			}
			Err(issue) => {
				$problems = $problems.append(SpecFile.located(path, issue))
			}
		}
	}
	note!("${found.len().to_str()} specs parsed cleanly")
	Ok($problems)
}

manual! : () => Try(List(Str), _)
manual! = || run!("roc-stable", ["scripts/build.roc", "--", "check-docs"])

build! : Repo.Tier => Try(List(Str), _)
build! = |tier|
	match tier {
		Full => run!("roc-stable", ["scripts/build.roc", "--", "build"])
		Smoke | Bench => {
			wanted = apps!()?.map(|(dir, entry)| { dir, entry })
			SmokeBuild.apps!(wanted)
		}
	}

update_tool! : () => Try(List(Str), _)
update_tool! = || {
	bundle = bundle_module!()?
	regenerate!("cli/Bundle.roc", bundle)?
	queries = Release.query_module(capture_schema!()?, schema_sql!()?, query_sources!()?)
	regenerate!("cli/Queries.roc", queries)?
	Ok([])
}

tool! : () => Try(List(Str), _)
tool! = || {
	var $problems = []
	expected_bundle = bundle_module!()?
	actual_bundle = Path.read_utf8!(Path.utf8("cli/Bundle.roc"))?
	if actual_bundle.replace_each("\r\n", "\n") != expected_bundle.replace_each("\r\n", "\n") {
		$problems = $problems.append("cli/Bundle.roc is not what scripts/src/Release.roc generates from scaffold manifests: run `blueprint run check -- tool --update` and review the diff")
	}
	files = tracked!(Release.template_dirs)?
	for example in Release.template_dirs {
		for path in files.keep_if(|file| file.starts_with("${example}/") and file.ends_with(".scm")) {
			match Release.names_own_app(example, Path.read_utf8!(Path.utf8(path))?) {
				Ok(line) => {
					$problems = $problems.append("${path}:${line.to_str()}: the spec expects the example's own name, but `init` gives this spec to an app with another name. Write `_` there.")
				}
				Err(NoLine) => {}
			}
		}
	}
	expected_queries = Release.query_module(capture_schema!()?, schema_sql!()?, query_sources!()?)
	actual_queries = Path.read_utf8!(Path.utf8("cli/Queries.roc"))?
	if actual_queries.replace_each("\r\n", "\n").trim_end() != expected_queries.replace_each("\r\n", "\n").trim_end() {
		$problems = $problems.append("cli/Queries.roc differs from observatory/queries/ or host/src/observe/schema.sql: run `blueprint run check -- tool --update` and review the diff")
	}
	for name in Repo.shared_modules {
		if Path.read_utf8!(Path.utf8("cli/${name}"))? != Path.read_utf8!(Path.utf8("scripts/src/${name}"))? {
			$problems = $problems.append("scripts/src/${name} differs from cli/${name}, which it must copy byte for byte: change cli/${name}, then copy it over")
		}
	}
	$problems = $problems.concat(run!("roc", ["test", "cli/main.roc"])?)
	Ok($problems)
}

test! : Repo.Tier => Try(List(Str), _)
test! = |tier| {
	if tier == Smoke {
		unbuilt = SmokeBuild.apps!([])?
		if !unbuilt.is_empty() {
			return Ok(unbuilt)
		}
	}
	var $problems = Jobs.problems!(1, [{ name: "platform/main.roc", steps: [Jobs.roc_test("platform/main.roc")] }]).map_err(|problem| JobsFailed(problem))?
	$problems = $problems.concat(forged_registration_problems!()?)
	var $tests = []
	var $selections = []
	for (dir, entry) in apps!()?.concat([("bench/app", "src/main.roc"), ("bench/tea", "src/main.roc")]) {
		path = "${dir}/${entry}"
		$selections = $selections.append(VariantFiles.select_in!(dir, TestCmd, DefaultVariant)?)
		$tests = $tests.append({ name: path, steps: [Jobs.roc_test(path)] })
	}
	failed = Jobs.problems!(Jobs.machine!().light, $tests).map_err(|problem| JobsFailed(problem))?
	for selection in $selections {
		VariantFiles.verify!(selection)?
	}
	Ok($problems.concat(failed))
}

forged_registration_problems! : () => Try(List(Str), _)
forged_registration_problems! = || {
	var $problems = run!("roc", ["check", "tests/forged-registration/allowed.roc"])?
	cases = [
		("record.roc", "type mismatch"),
		("closure.roc", "type mismatch"),
		("config.roc", "type mismatch"),
		("field.roc", "does not have any fields"),
		("register.roc", "missing method"),
		("run.roc", "missing method"),
	]
	for (file, expected) in cases {
		path = "tests/forged-registration/${file}"
		output = Cmd.new("roc").args(["check", path].map(OsStr.from_str)).run!()?
		report = "${Str.from_utf8_lossy(output.stdout_bytes)}${Str.from_utf8_lossy(output.stderr_bytes)}"
		if output.status == Exited(0) {
			$problems = $problems.append("${path}: app code built or ran a feature registration")
		} else if !report.contains(expected) {
			$problems = $problems.append("${path}: expected \"${expected}\", got:\n${report}")
		}
	}
	Ok($problems)
}

examples! : Repo.Tier => Try(List(Str), _)
examples! = |tier|
	match tier {
		Smoke => {
			var $problems = []
			for entry in examples_found!()? {
				$problems = $problems.concat(run_in!("examples/${entry.name}", "roc", ["../../cli/main.roc", "--", "test", "--check"])?)
			}
			$problems = $problems.concat(run_in!("examples/tcp", "roc", ["../../cli/main.roc", "--", "test", "--check", "--config", "dev", "--specs", "tests/dev"])?)
			$problems = $problems.concat(run_in!("examples/tcp", "roc", ["../../cli/main.roc", "--", "test", "--check", "--specs", "tests/live"])?)
			Ok($problems)
		}
		Full | Bench => run!("roc-stable", ["scripts/build.roc", "--", "test-native", "--observe"])
	}

fixtures! : Repo.Tier => Try(List(Str), _)
fixtures! = |tier| {
	var $problems = []
	for dir in Repo.fixture_apps {
		if Path.exists!(Path.utf8("${dir}/tests/specs")) ?? Bool.False {
			rel = Str.repeat("../", dir.split_on("/").len())
			extra = match tier {
				Smoke => ["test", "--check"]
				Full | Bench => ["test", "--skip-expects", "--observe"]
			}
			$problems = $problems.concat(run_in!(dir, "roc", ["${rel}cli/main.roc", "--"].concat(extra))?)
		}
	}
	Ok($problems)
}

bench! : Repo.Tier => Try(List(Str), _)
bench! = |tier|
	match tier {
		Smoke => Ok([])
		Full | Bench => {
			app_problems = run!("roc-stable", ["scripts/bench.roc"])?
			tea_problems = run_in!("bench/tea", "roc", ["../../cli/main.roc", "--", "test", "--skip-expects", "--observe"])?
			Ok(app_problems.concat(tea_problems))
		}
	}

matrix! : Bool => Try(List(Str), _)
matrix! = |update| {
	if update {
		return Ok([])
	}
	Path.create_all!(Path.utf8("build/matrix"))?
	var $problems = []
	for { dir, specs: app_specs, every_target, broken, .. } in Repo.matrix_apps {
		for build in Repo.matrix({ native: "x64mingw", runs: ["x64mingw"] }) {
			if !every_target and build.target != "x64mingw" {
				{}
			} else if broken.any(|skip| skip.opt == build.opt and skip.specialize == build.specialize) {
				{}
			} else {
				output = "build/matrix/${Repo.matrix_name(dir.replace_each("/", "-"), build)}"
				$problems = $problems.concat(run!("roc", ["build", "${dir}/src/main.roc", "--output=${output}"].concat(Repo.matrix_flags(build)))?)
			}
		}
		_ = app_specs
	}
	Ok($problems)
}

apps! : () => Try(List((Str, Str)), _)
apps! = || {
	examples = examples_found!()?.map(|entry| ("examples/${entry.name}", entry.entry))
	fixtures = Repo.fixture_apps.map(|dir| (dir, "src/main.roc"))
	Ok(examples.concat(fixtures))
}

examples_found! : () => Try(List({ name : Str, entry : Str }), _)
examples_found! = || Ok(Release.examples(tracked!(["examples"])?))

bundle_module! : () => Try(Str, _)
bundle_module! = || {
	var $paths = []
	for { example, .. } in Release.templates {
		manifest = Path.read_utf8!(Path.utf8("${example}/scaffold.txt"))?
		for raw in manifest.replace_each("\r\n", "\n").split_on("\n") {
			line = raw.trim()
			if !line.is_empty() and !line.starts_with("#") {
				$paths = $paths.append("${example}/${line}")
			}
		}
	}
	Ok(Release.development_bundle($paths))
}

capture_schema! : () => Try(Str, _)
capture_schema! = || {
	path = "host/src/observe/writer.rs"
	marker = "const SCHEMA_VERSION: u32 = "
	line = Path.read_utf8!(Path.utf8(path))?.replace_each("\r\n", "\n").split_on("\n").find_first(|text| text.starts_with(marker))
	match line {
		Ok(text) => Ok(text.drop_prefix(marker).drop_suffix(";"))
		Err(_) => Err(Failed("${path} names no schema version"))
	}
}

schema_sql! : () => Try(Str, _)
schema_sql! = || Path.read_utf8!(Path.utf8("host/src/observe/schema.sql"))

query_sources! : () => Try(List({ filename : Str, sql : Str }), _)
query_sources! = || {
	var $files = []
	for path in tracked!(["observatory/queries"])?.keep_if(|path| path.ends_with(".sql")) {
		sql = Path.read_utf8!(Path.utf8(path))?
		$files = $files.append({ filename: path.drop_prefix("observatory/queries/"), sql })
	}
	Ok($files)
}

regenerate! : Str, Str => Try({}, _)
regenerate! = |path, text| {
	if Path.read_utf8!(Path.utf8(path)) == Ok(text) {
		note!("${path} is already current")
	} else {
		Path.write_utf8!(Path.utf8(path), text)?
		note!("wrote ${path}")
	}
	Ok({})
}

run! : Str, List(Str) => Try(List(Str), _)
run! = |program, args| run_with!(Cmd.new(OsStr.from_str(program)).args(args.map(OsStr.from_str)), Str.join_with([program].concat(args), " "))

run_in! : Str, Str, List(Str) => Try(List(Str), _)
run_in! = |dir, program, args| run_with!(Cmd.new(OsStr.from_str(program)).cwd(Path.utf8(dir)).args(args.map(OsStr.from_str)), "${dir}: ${Str.join_with([program].concat(args), " ")}")

run_with! : Cmd.Command, Str => Try(List(Str), _)
run_with! = |cmd, label| {
	Stdout.line!("RUN ${label}")?
	result = cmd.inherit_stdio().run!()?
	Ok(if (result.status == Exited(0)) [] else ["${label} failed: ${Str.inspect(result.status)}"])
}

colour! : () => Bool
colour! = || (Env.var_str!("NO_COLOR") ?? "").is_empty() and !(Env.var_str!("TERM") ?? "").ends_with("dumb") and (Env.var_str!("CI") ?? "").is_empty()

note! : Str => {}
note! = |line| Stdout.line!(line) ?? {}

warn! : Str => {}
warn! = |line| Stderr.line!(line) ?? {}

expect Repo.stages.len() == 18
