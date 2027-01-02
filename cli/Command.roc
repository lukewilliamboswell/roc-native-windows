import BuildProfile
import Meta
import Observe
import Observing
import PlatformOverride
import Record
import Spec
import Variant

## The command line accepted by the installed Windows tool and its diagnostics.
Command := [].{

	tool_name : Str
	tool_name = "roc run windows"

	init_usage : Str
	init_usage = "${Command.tool_name} init [--simple] [DIR] [--platform PLATFORM]"

	PackageFormat : [Msi, Zip]

	Request : [
		Help,
		CommandHelp(Str),
		Init(Initialized),
		Build(Built),
		Run({ build : Built, observing : Observing.Observing }),
		Dev(Developed),
		Test(Tested),
		Record(Record.Options),
		RecordFixtures(Record.FixturesOptions),
		Observe(Observe.Invocation),
		Star(StarOptions),
		Package(PackageOptions),
		CiPackage(PackageOptions),
		CiRelease,
		RgeoInfo(Str),
	]

	Template : [Starter, Simple]

	Initialized : { dir : Str, override : PlatformOverride.Choice, template : Template }

	Built : { fields : Meta.Fields, target : Str, profile : BuildProfile.Profile, config : Variant.Option, override : PlatformOverride.Choice }

	Developed : { target : Str, config : Variant.Option, override : PlatformOverride.Choice, observing : Observing.Observing }

	Tested : {
		mode : TestMode,
		failure_shot : Spec.FailureShot,
		specs : Str,
		names : List(Str),
		expects : [RunExpects, SkipExpects],
		profile : BuildProfile.Profile,
		config : Variant.Option,
		override : PlatformOverride.Choice,
		observing : Observing.Observing,
		stage_native : Bool,
		target : Str,
	}

	TestMode : [Judge, Update, Measure, Parse]

	TestError : [ConflictingTestModes({ first : Str, second : Str }), DuplicateFlag(Str), MissingSpecsDir, UnknownFlag(Str), ScenarioStageUsage]

	commands : List(Str)
	commands = ["init", "build", "run", "dev", "test", "record", "record-fixtures", "observe", "star", "package", "ci", "rgeo-info"]

	windows_targets : List(Str)
	windows_targets = ["x64mingw", "arm64mingw"]

	PackageOptions : {
		fields : Meta.Fields,
		format : PackageFormat,
		target : Str,
		profile : BuildProfile.Profile,
		config : Variant.Option,
		override : PlatformOverride.Choice,
	}

	StarMode : [Campaign({ seed : U64, runs : U64 }), Explore({ seconds : U64 }), Examples, Growth]

	StarOptions : { mode : StarMode, names : List(Str) }

	StarError : [UnknownFlag(Str), MissingTimeValue, InvalidTimeValue(Str), ConflictingModes({ first : Str, second : Str }), TargetsNotAllowedForGrowth]

	RecordArgument : [MissingDemoPath, MissingFormat, BadFormat(Str), DuplicateRecordFlag(Str), ExtraRecordArgument(Str), MissingAllowHost]

	ParseError : [
		UnknownCommand(Str),
		UnexpectedArguments({ command : Str, extra : List(Str) }),
		UnknownTarget(Str),
		MissingTargetValue,
		DuplicateTarget,
		UnknownFormat(Str),
		MissingFormatValue,
		DuplicateFormat,
		StarProblem(StarError),
		TestProblem(TestError),
		RecordProblem(RecordArgument),
		MissingRgeoPath,
		UnknownProfile(Str),
		MissingProfileValue,
		DuplicateProfile,
		MissingConfigValue,
		DuplicateConfig,
		InvalidPlatform,
		DuplicatePlatform,
		BadObserve(Observing.ParseError),
		ObserveProblem(Observe.Error),
		DuplicateObserve,
		ObserveTestPath,
		ObserveTestMode(Str),
		InvalidArgumentEncoding,
	]

	parse : List(Str) -> Try(Request, ParseError)
	parse = |args|
		match args {
			[] => Ok(Help)
			["help", ..] | ["--help", ..] | ["-h", ..] => Ok(Help)
			[command, "--help"] | [command, "-h"] if Command.commands.contains(command) => Ok(CommandHelp(command))
			["init", .. as rest] => init_options(rest, { dir: "", override: DefaultPlatform, template: Starter }, rest)
			["build", .. as rest] => build_options("build", rest, Speed).map_ok(|{ fields, target, profile, config, override, .. }| Build({ fields, target, profile, config, override }))
			["run", .. as rest] => build_options("run", rest, Dev).map_ok(|{ fields, target, profile, config, override, observing, .. }| Run({ build: { fields, target, profile, config, override }, observing }))
			["package", .. as rest] => build_options("package", rest, Speed).map_ok(|{ fields, format, target, profile, config, override, .. }| Package({ fields, format, target, profile, config, override }))
			["ci", "package", .. as extra] if extra.contains("--platform") => Err(UnexpectedArguments({ command: "ci package", extra }))
			["ci", "package", .. as rest] => build_options("ci package", rest, Speed).map_ok(|{ fields, format, target, profile, config, override, .. }| CiPackage({ fields, format, target, profile, config, override }))
			["ci", "release"] => Ok(CiRelease)
			["ci", "release", .. as extra] => Err(UnexpectedArguments({ command: "ci release", extra }))
			["dev", .. as rest] => dev_options(rest, { target: "", config: DefaultVariant, override: DefaultPlatform, observing: Unrecorded })
			["observe", .. as rest] => Observe.parse(rest).map_ok(|chosen| Observe(chosen)).map_err(|problem| ObserveProblem(problem))
			["test", .. as rest] => parse_test_args(rest).map_ok(|chosen| Test(chosen))
			["record", .. as rest] => record_options(rest, { path: "", format: Gif, config: "", target: "" }, Bool.False).map_ok(|chosen| Record(chosen)).map_err(|problem| RecordProblem(problem))
			["record-fixtures", .. as rest] => record_fixtures_options(rest, { path: "", config: "", target: "", allow_host: "" }).map_ok(|chosen| RecordFixtures(chosen)).map_err(|problem| RecordProblem(problem))
			["star", .. as extra] if extra.contains("--profile") => Err(UnexpectedArguments({ command: "star", extra }))
			["star", .. as rest] => Command.parse_star(rest).map_ok(|chosen| Star(chosen)).map_err(|problem| StarProblem(problem))
			["rgeo-info", path] if !path.is_empty() and !path.starts_with("-") => Ok(RgeoInfo(path))
			["rgeo-info"] => Err(MissingRgeoPath)
			[command, .. as extra] if Command.commands.contains(command) => Err(UnexpectedArguments({ command, extra }))
			[command, ..] => Err(UnknownCommand(command))
		}

	platform_override : Request -> PlatformOverride.Choice
	platform_override = |request|
		match request {
			Init({ override, .. }) => override
			Build({ override, .. }) | Package({ override, .. }) | Test({ override, .. }) => override
			Dev({ override, .. }) | Run({ build: { override, .. }, .. }) => override
			_ => DefaultPlatform
		}

	parse_star : List(Str) -> Try(StarOptions, StarError)
	parse_star = |args| star_options(args, { mode: Campaign({ seed: 1, runs: 10_000 }), names: [] }, "")

	star_platforms : Str
	star_platforms = "roc-star campaigns and benches require Apple silicon, Linux x64, or Windows x64."

	quote : Str -> Str
	quote = |arg| {
		shown = arg
			.replace_each("\\", "\\\\")
			.replace_each("\"", "\\\"")
			.replace_each("\r", "\\r")
			.replace_each("\n", "\\n")
		"\"${shown}\""
	}

	names : List(Str) -> Str
	names = |items| Str.join_with(items.map(Command.quote), ", ")

	variants : List(Str) -> Str
	variants = |available| if (available.is_empty()) "there are no variants under config/" else "available variants are ${Command.names(available)}"

	explain : ParseError -> { text : Str, code : I32 }
	explain = |problem|
		match problem {
			UnknownCommand(command) => { code: 2, text: "There is no command ${Command.quote(command)}. The commands are init, build, run, dev, test, record, record-fixtures, observe, star, package, ci and rgeo-info; `${Command.tool_name} help` describes them." }
			UnexpectedArguments({ command, extra }) if ["ci package", "ci release"].contains(command) and extra.contains("--platform") =>
				{ code: 2, text: "`${Command.tool_name} ${command}` refuses `--platform` so released apps use the platform declared in src/main.roc." }
			InvalidPlatform => { code: 2, text: "`--platform` needs a bundle URL or a path to platform/main.roc." }
			DuplicatePlatform => { code: 2, text: "Use `--platform` only once per command." }
			ObserveProblem(error) => { code: 2, text: Command.explain_observe(error) }
			BadObserve(NothingToRecord) => { code: 2, text: "Use `sentry` or `signposts` with `to=none`, or omit `to=none` to record a capture." }
			BadObserve(NothingToKeep) => { code: 2, text: "Omit `lossless` and `max=N` when `to=none` disables the capture file." }
			BadObserve(_) => { code: 2, text: "Use `--observe` or `--observe=1` for defaults, or give a comma-separated list of summary, standard or full, signposts, sentry, lossless, max=1 through 1048576, sample=1 through 1000000, buffer=1 through 4096 and a final to=PATH, with each setting at most once." }
			DuplicateObserve => { code: 2, text: "Use `--observe` only once per command." }
			ObserveTestPath => { code: 2, text: "`test --observe` chooses a separate destination for each spec, so omit `to=PATH`." }
			ObserveTestMode(flag) => { code: 2, text: "`test ${flag}` cannot record a spec, so use `--observe` by itself." }
			InvalidArgumentEncoding => { code: 2, text: "Use valid UTF-8 without zero bytes in command-line arguments." }
			UnexpectedArguments({ command, extra }) if ["init", "dev", "star", "ci release"].contains(command) and extra.contains("--profile") =>
				{ code: 2, text: "`${Command.tool_name} ${command}` does not accept `--profile`." }
			UnexpectedArguments({ command: "init", extra }) =>
				{ code: 2, text: "Use `${Command.init_usage}` with each option and the directory at most once (received ${Str.join_with(extra.map(Command.quote), " ")})." }
			UnexpectedArguments({ command, extra }) => { code: 2, text: "${command} does not take ${Str.join_with(extra.map(Command.quote), " ")}." }
			StarProblem(error) => { code: 2, text: Command.explain_star(error) }
			RecordProblem(error) => { code: 2, text: explain_record(error) }
			TestProblem(error) => { code: 2, text: explain_test(error) }
			MissingRgeoPath => { code: 2, text: "Give `rgeo-info` the path to a .rgeo v1 file." }
			UnknownProfile(given) => { code: 2, text: "`--profile` accepts `dev`, `size`, or `speed`, and ${Command.quote(given)} is unknown." }
			MissingProfileValue => { code: 2, text: "`--profile` needs `dev`, `size`, or `speed`." }
			DuplicateProfile => { code: 2, text: "Use `--profile` only once per command." }
			MissingConfigValue => { code: 2, text: "`--config` needs the name of a build variant." }
			DuplicateConfig => { code: 2, text: "Use `--config` only once per command." }
			UnknownTarget(given) => { code: 2, text: "--target expects x64mingw or arm64mingw, not ${Command.quote(given)}." }
			MissingTargetValue => { code: 2, text: "`--target` needs x64mingw or arm64mingw." }
			DuplicateTarget => { code: 2, text: "Use `--target` only once per command." }
			UnknownFormat(given) => { code: 2, text: "--format expects msi or zip, not ${Command.quote(given)}." }
			MissingFormatValue => { code: 2, text: "`--format` needs msi or zip." }
			DuplicateFormat => { code: 2, text: "Use `--format` only once per command." }
		}

	explain_observe : Observe.Error -> Str
	explain_observe = |problem|
		match problem {
			MissingCapture => "Give `observe` a capture path or use `observe --list` to list the queries."
			CaptureNotFound(path) => "The capture ${Command.quote(path)} does not exist."
			CaptureIsDirectory(path) => "The capture path ${Command.quote(path)} is a directory, so give a SQLite file."
			CompareTargetNotFound(path) if path.is_empty() => "Give `observe CAPTURE compare` the path to a second capture."
			GrowthSizesMissing => "Give `observe SMALL growth MEDIUM LARGE` the captures of one spec at its three sizes."
			CompareTargetNotFound(path) => "The comparison capture ${Command.quote(path)} does not exist."
			UnknownQuery(name) => "The observatory query ${Command.quote(name)} is unknown, so choose ${Str.join_with(Observe.query_names, ", ")} or use `--seq SEQ`."
			InvalidSeq(raw) => "Give `--seq` a positive whole number up to 18446744073709551615, since ${Command.quote(raw)} is invalid."
			UnexpectedArguments(args) => "Unexpected arguments ${Command.names(args)}; `${Command.tool_name} observe --help` describes it."
			MissingSpec(capture) => "Give the spec file after ${Command.quote(capture)}."
			BadSpec(detail) => detail
			JudgedToFail(count) => "${count.to_str()} capture${if (count == 1) "" else "s"} failed."
			OtherSchema({ found, wanted }) => "The capture uses schema version ${found}, and this tool reads version ${wanted}."
			SqliteMissing => "Install Python 3 (with sqlite3) or put sqlite3 on PATH to read observatory captures."
			QueryFailed({ query, exit_code, stderr }) => "The observatory query ${Command.quote(query)} failed (exit ${exit_code.to_str()})${if (stderr.is_empty()) "." else ": ${stderr}"}"
			QueryFilesFailed(detail) => "Could not write the observatory queries (${detail})."
			FramesUnavailable => "This capture has no surface_frames table."
			SpecStepsUnavailable => "This capture has no spec_steps data."
		}

	explain_star : StarError -> Str
	explain_star = |error|
		match error {
			UnknownFlag(flag) => "star does not take ${Command.quote(flag)}. Use `--check` or `--time SECONDS`."
			MissingTimeValue => "Give `--time` a positive number of seconds."
			InvalidTimeValue(value) => "`--time` takes a positive whole number of seconds, not ${Command.quote(value)}."
			ConflictingModes({ first, second }) => "Use either `${first}` or `${second}`, not both."
			TargetsNotAllowedForGrowth => "star --growth runs every workload in tests/star/perf.roc and takes no target names."
		}
}

init_options : List(Str), Command.Initialized, List(Str) -> Try(Command.Request, Command.ParseError)
init_options = |args, found, original|
	match args {
		[] => Ok(Init({ ..found, dir: if (found.dir.is_empty()) "." else found.dir }))
		["--simple", .. as rest] if found.template == Starter =>
			init_options(rest, { ..found, template: Simple }, original)
		["--platform", .. as rest] => {
			{ override, remaining } = platform_option(rest, found.override)?
			init_options(remaining, { ..found, override }, original)
		}
		[flag, .. as rest] if flag.starts_with("--platform=") => {
			value = flag.drop_prefix("--platform=")
			{ override, remaining } = platform_option([value].concat(rest), found.override)?
			init_options(remaining, { ..found, override }, original)
		}
		[value, .. as rest] if found.dir.is_empty() and !value.is_empty() and !value.starts_with("-") =>
			init_options(rest, { ..found, dir: value }, original)
		_ => Err(UnexpectedArguments({ command: "init", extra: original }))
	}

dev_options : List(Str), Command.Developed -> Try(Command.Request, Command.ParseError)
dev_options = |args, found|
	match args {
		[] => Ok(Dev(found))
		["--platform", .. as rest] => {
			{ override, remaining } = platform_option(rest, found.override)?
			dev_options(remaining, { ..found, override })
		}
		[flag, .. as rest] if flag.starts_with("--platform=") => {
			{ override, remaining } = platform_option([flag.drop_prefix("--platform=")].concat(rest), found.override)?
			dev_options(remaining, { ..found, override })
		}
		["--config", .. as rest] => {
			{ config, remaining } = config_option(rest, found.config)?
			dev_options(remaining, { ..found, config })
		}
		[flag, .. as rest] if flag.starts_with("--config=") => {
			{ config, remaining } = config_option([flag.drop_prefix("--config=")].concat(rest), found.config)?
			dev_options(remaining, { ..found, config })
		}
		["--target", .. as rest] => {
			{ target, remaining } = target_option(rest, found.target)?
			dev_options(remaining, { ..found, target })
		}
		[flag, .. as rest] if flag.starts_with("--target=") => {
			{ target, remaining } = target_option([flag.drop_prefix("--target=")].concat(rest), found.target)?
			dev_options(remaining, { ..found, target })
		}
		[flag, .. as rest] if is_observe(flag) =>
			dev_options(rest, { ..found, observing: observe_option(flag, found.observing)? })
		extra => Err(UnexpectedArguments({ command: "dev", extra }))
	}

LaunchOptions : {
	fields : Meta.Fields,
	format : Command.PackageFormat,
	target : Str,
	profile : BuildProfile.Profile,
	config : Variant.Option,
	override : PlatformOverride.Choice,
	observing : Observing.Observing,
}

build_options : Str, List(Str), BuildProfile.Profile -> Try(LaunchOptions, Command.ParseError)
build_options = |command, args, default|
	options(
		command,
		args,
		{ fields: Meta.none, format: Msi, target: "", profile: default, config: DefaultVariant, override: DefaultPlatform, observing: Unrecorded },
		Err(Default),
		Bool.False,
	)

options : Str, List(Str), LaunchOptions, Try(BuildProfile.Profile, [Default]), Bool -> Try(LaunchOptions, Command.ParseError)
options = |command, args, found, chosen, format_set| {
	packaging = command == "package" or command == "ci package"
	match args {
		[] => Ok(found)
		["--profile", .. as tail] => {
			{ profile, remaining } = profile_option(tail, chosen)?
			options(command, remaining, { ..found, profile }, Ok(profile), format_set)
		}
		[flag, .. as tail] if flag.starts_with("--profile=") => {
			{ profile, remaining } = profile_option([flag.drop_prefix("--profile=")].concat(tail), chosen)?
			options(command, remaining, { ..found, profile }, Ok(profile), format_set)
		}
		["--platform", .. as rest] => {
			{ override, remaining } = platform_option(rest, found.override)?
			options(command, remaining, { ..found, override }, chosen, format_set)
		}
		[flag, .. as rest] if flag.starts_with("--platform=") => {
			{ override, remaining } = platform_option([flag.drop_prefix("--platform=")].concat(rest), found.override)?
			options(command, remaining, { ..found, override }, chosen, format_set)
		}
		["--config", .. as rest] => {
			{ config, remaining } = config_option(rest, found.config)?
			options(command, remaining, { ..found, config }, chosen, format_set)
		}
		[flag, .. as rest] if flag.starts_with("--config=") => {
			{ config, remaining } = config_option([flag.drop_prefix("--config=")].concat(rest), found.config)?
			options(command, remaining, { ..found, config }, chosen, format_set)
		}
		["--target", .. as rest] => {
			{ target, remaining } = target_option(rest, found.target)?
			options(command, remaining, { ..found, target }, chosen, format_set)
		}
		[flag, .. as rest] if flag.starts_with("--target=") => {
			{ target, remaining } = target_option([flag.drop_prefix("--target=")].concat(rest), found.target)?
			options(command, remaining, { ..found, target }, chosen, format_set)
		}
		["--format", .. as rest] if packaging => {
			{ format, remaining } = format_option(rest, format_set)?
			options(command, remaining, { ..found, format }, chosen, Bool.True)
		}
		[flag, .. as rest] if packaging and flag.starts_with("--format=") => {
			{ format, remaining } = format_option([flag.drop_prefix("--format=")].concat(rest), format_set)?
			options(command, remaining, { ..found, format }, chosen, Bool.True)
		}
		[flag, .. as rest] if command == "run" and is_observe(flag) =>
			options(command, rest, { ..found, observing: observe_option(flag, found.observing)? }, chosen, format_set)
		["--id", value, .. as rest] if !value.starts_with("--") =>
			options(command, rest, { ..found, fields: { ..found.fields, id: value } }, chosen, format_set)
		[flag, .. as rest] if flag.starts_with("--id=") =>
			options(command, rest, { ..found, fields: { ..found.fields, id: flag.drop_prefix("--id=") } }, chosen, format_set)
		[flag, value, .. as rest] if (flag == "--version" or flag == "--app-version") and !value.starts_with("--") =>
			options(command, rest, { ..found, fields: { ..found.fields, version: value } }, chosen, format_set)
		[flag, .. as rest] if flag.starts_with("--version=") =>
			options(command, rest, { ..found, fields: { ..found.fields, version: flag.drop_prefix("--version=") } }, chosen, format_set)
		[flag, .. as rest] if flag.starts_with("--app-version=") =>
			options(command, rest, { ..found, fields: { ..found.fields, version: flag.drop_prefix("--app-version=") } }, chosen, format_set)
		["--publisher", value, .. as rest] if !value.starts_with("--") =>
			options(command, rest, { ..found, fields: { ..found.fields, publisher: value } }, chosen, format_set)
		[flag, .. as rest] if flag.starts_with("--publisher=") =>
			options(command, rest, { ..found, fields: { ..found.fields, publisher: flag.drop_prefix("--publisher=") } }, chosen, format_set)
		extra => Err(UnexpectedArguments({ command, extra }))
	}
}

parse_test_args : List(Str) -> Try(Command.Tested, Command.ParseError)
parse_test_args = |args| {
	parsed = test_options(args, default_test, Err(Default), Bool.False)?
	if parsed.stage_native and (parsed.mode == Parse or parsed.target.is_empty()) {
		return Err(TestProblem(ScenarioStageUsage))
	}
	test_observe(parsed)
}

default_test : Command.Tested
default_test = {
	mode: Judge,
	failure_shot: NoFailureShot,
	specs: "tests/specs",
	names: [],
	expects: RunExpects,
	profile: Dev,
	config: DefaultVariant,
	override: DefaultPlatform,
	observing: Unrecorded,
	stage_native: Bool.False,
	target: "",
}

test_options : List(Str), Command.Tested, Try(BuildProfile.Profile, [Default]), Bool -> Try(Command.Tested, Command.ParseError)
test_options = |args, found, chosen, has_specs|
	match args {
		[] => Ok(found)
		["--profile", .. as rest] => {
			{ profile, remaining } = profile_option(rest, chosen)?
			test_options(remaining, { ..found, profile }, Ok(profile), has_specs)
		}
		[flag, .. as rest] if flag.starts_with("--profile=") => {
			{ profile, remaining } = profile_option([flag.drop_prefix("--profile=")].concat(rest), chosen)?
			test_options(remaining, { ..found, profile }, Ok(profile), has_specs)
		}
		["--platform", .. as rest] => {
			{ override, remaining } = platform_option(rest, found.override)?
			test_options(remaining, { ..found, override }, chosen, has_specs)
		}
		[flag, .. as rest] if flag.starts_with("--platform=") => {
			{ override, remaining } = platform_option([flag.drop_prefix("--platform=")].concat(rest), found.override)?
			test_options(remaining, { ..found, override }, chosen, has_specs)
		}
		["--config", .. as rest] => {
			{ config, remaining } = config_option(rest, found.config)?
			test_options(remaining, { ..found, config }, chosen, has_specs)
		}
		[flag, .. as rest] if flag.starts_with("--config=") => {
			{ config, remaining } = config_option([flag.drop_prefix("--config=")].concat(rest), found.config)?
			test_options(remaining, { ..found, config }, chosen, has_specs)
		}
		["--target", .. as rest] => {
			{ target, remaining } = target_option(rest, found.target)?
			test_options(remaining, { ..found, target }, chosen, has_specs)
		}
		[flag, .. as rest] if flag.starts_with("--target=") => {
			{ target, remaining } = target_option([flag.drop_prefix("--target=")].concat(rest), found.target)?
			test_options(remaining, { ..found, target }, chosen, has_specs)
		}
		["--specs", ..] if has_specs => Err(TestProblem(DuplicateFlag("--specs")))
		["--specs", specs, .. as rest] if !specs.is_empty() and !specs.starts_with("-") =>
			test_options(rest, { ..found, specs }, chosen, Bool.True)
		["--specs", ..] => Err(TestProblem(MissingSpecsDir))
		["--skip-expects", ..] if found.expects == SkipExpects => Err(TestProblem(DuplicateFlag("--skip-expects")))
		["--skip-expects", .. as rest] => test_options(rest, { ..found, expects: SkipExpects }, chosen, has_specs)
		["--screenshot-on-failure", ..] if found.failure_shot == SaveFailureShot => Err(TestProblem(DuplicateFlag("--screenshot-on-failure")))
		["--screenshot-on-failure", .. as rest] => test_options(rest, { ..found, failure_shot: SaveFailureShot }, chosen, has_specs)
		["--stage-native", ..] if found.stage_native => Err(TestProblem(DuplicateFlag("--stage-native")))
		["--stage-native", .. as rest] => test_options(rest, { ..found, stage_native: Bool.True }, chosen, has_specs)
		[flag, .. as rest] if ["--update", "--check", "--metrics"].contains(flag) => {
			mode = match flag {
				"--update" => Update
				"--check" => Parse
				_ => Measure
			}
			if found.mode == Judge {
				test_options(rest, { ..found, mode }, chosen, has_specs)
			} else if found.mode == mode {
				Err(TestProblem(DuplicateFlag(flag)))
			} else {
				first = match found.mode {
					Update => "--update"
					Parse => "--check"
					Measure => "--metrics"
					Judge => ""
				}
				Err(TestProblem(ConflictingTestModes({ first, second: flag })))
			}
		}
		[flag, .. as rest] if is_observe(flag) =>
			test_options(rest, { ..found, observing: observe_option(flag, found.observing)? }, chosen, has_specs)
		[flag, ..] if flag.starts_with("-") => Err(TestProblem(UnknownFlag(flag)))
		[name, .. as rest] => {
			selected = if (found.names.contains(name)) found.names else found.names.append(name)
			test_options(rest, { ..found, names: selected }, chosen, has_specs)
		}
	}

test_observe : Command.Tested -> Try(Command.Tested, Command.ParseError)
test_observe = |found|
	match found.observing {
		Recorded({ to: At(_), .. }) => Err(ObserveTestPath)
		Recorded(_) if found.mode == Parse => Err(ObserveTestMode("--check"))
		Recorded(_) if found.mode == Update => Err(ObserveTestMode("--update"))
		_ => Ok(found)
	}

record_options : List(Str), Record.Options, Bool -> Try(Record.Options, Command.RecordArgument)
record_options = |args, chosen, format_set|
	match args {
		[] if chosen.path.is_empty() => Err(MissingDemoPath)
		[] => Ok(chosen)
		["--format", ..] if format_set => Err(DuplicateRecordFlag("--format"))
		["--format", "gif", .. as rest] => record_options(rest, { ..chosen, format: Gif }, Bool.True)
		["--format", "png", .. as rest] => record_options(rest, { ..chosen, format: Png }, Bool.True)
		["--format", value, ..] if !value.starts_with("--") => Err(BadFormat(value))
		["--format", ..] => Err(MissingFormat)
		["--config", value, .. as rest] if !value.starts_with("--") => record_options(rest, { ..chosen, config: value }, format_set)
		["--target", value, .. as rest] if Command.windows_targets.contains(value) => record_options(rest, { ..chosen, target: value }, format_set)
		[path, .. as rest] if chosen.path.is_empty() and !path.is_empty() and !path.starts_with("-") => record_options(rest, { ..chosen, path }, format_set)
		[extra, ..] => Err(ExtraRecordArgument(extra))
	}

record_fixtures_options : List(Str), Record.FixturesOptions -> Try(Record.FixturesOptions, Command.RecordArgument)
record_fixtures_options = |args, chosen|
	match args {
		[] if chosen.path.is_empty() => Err(MissingDemoPath)
		[] => Ok(chosen)
		["--config", value, .. as rest] if !value.starts_with("--") => record_fixtures_options(rest, { ..chosen, config: value })
		["--target", value, .. as rest] if Command.windows_targets.contains(value) => record_fixtures_options(rest, { ..chosen, target: value })
		["--allow-host", value, .. as rest] if !value.starts_with("--") => record_fixtures_options(rest, { ..chosen, allow_host: value })
		["--allow-host", ..] => Err(MissingAllowHost)
		[path, .. as rest] if chosen.path.is_empty() and !path.is_empty() and !path.starts_with("-") => record_fixtures_options(rest, { ..chosen, path })
		[extra, ..] => Err(ExtraRecordArgument(extra))
	}

is_observe : Str -> Bool
is_observe = |flag| flag == "--observe" or flag.starts_with("--observe=")

observe_option : Str, Observing.Observing -> Try(Observing.Observing, Command.ParseError)
observe_option = |flag, previous|
	match previous {
		Recorded(_) => Err(DuplicateObserve)
		Unrecorded if flag == "--observe" => Ok(Recorded(Observing.default))
		Unrecorded => Observing.parse(flag.drop_prefix("--observe=")).map_ok(|settings| Recorded(settings)).map_err(|problem| BadObserve(problem))
	}

platform_option : List(Str), PlatformOverride.Choice -> Try({ override : PlatformOverride.Choice, remaining : List(Str) }, Command.ParseError)
platform_option = |args, previous|
	if previous != DefaultPlatform {
		Err(DuplicatePlatform)
	} else {
		match args {
			[value, .. as remaining] if !value.trim().is_empty() and !value.starts_with("--") => Ok({ override: ReplacePlatform(value), remaining })
			_ => Err(InvalidPlatform)
		}
	}

profile_option : List(Str), Try(BuildProfile.Profile, [Default]) -> Try({ profile : BuildProfile.Profile, remaining : List(Str) }, Command.ParseError)
profile_option = |args, previous|
	if previous.is_ok() {
		Err(DuplicateProfile)
	} else {
		match args {
			[value, .. as remaining] if !value.starts_with("--") =>
				match value {
					"dev" => Ok({ profile: Dev, remaining })
					"size" => Ok({ profile: Size, remaining })
					"speed" => Ok({ profile: Speed, remaining })
					_ => Err(UnknownProfile(value))
				}
			_ => Err(MissingProfileValue)
		}
	}

config_option : List(Str), Variant.Option -> Try({ config : Variant.Option, remaining : List(Str) }, Command.ParseError)
config_option = |args, previous|
	if previous != DefaultVariant {
		Err(DuplicateConfig)
	} else {
		match args {
			[value, .. as remaining] if Variant.valid_variant_name(value) => Ok({ config: ConfigName(value), remaining })
			_ => Err(MissingConfigValue)
		}
	}

target_option : List(Str), Str -> Try({ target : Str, remaining : List(Str) }, Command.ParseError)
target_option = |args, previous|
	if !previous.is_empty() {
		Err(DuplicateTarget)
	} else {
		match args {
			[value, .. as remaining] if Command.windows_targets.contains(value) => Ok({ target: value, remaining })
			[value, ..] if !value.starts_with("--") => Err(UnknownTarget(value))
			_ => Err(MissingTargetValue)
		}
	}

format_option : List(Str), Bool -> Try({ format : Command.PackageFormat, remaining : List(Str) }, Command.ParseError)
format_option = |args, format_set|
	if format_set {
		Err(DuplicateFormat)
	} else {
		match args {
			["msi", .. as remaining] => Ok({ format: Msi, remaining })
			["zip", .. as remaining] => Ok({ format: Zip, remaining })
			[value, ..] if !value.starts_with("--") => Err(UnknownFormat(value))
			_ => Err(MissingFormatValue)
		}
	}

star_options : List(Str), Command.StarOptions, Str -> Try(Command.StarOptions, Command.StarError)
star_options = |args, found, previous|
	match args {
		[] if found.mode == Growth and !found.names.is_empty() => Err(TargetsNotAllowedForGrowth)
		[] => Ok(found)
		["--check", .. as rest] => star_mode(rest, found, previous, "--check", Examples)
		["--growth", .. as rest] => star_mode(rest, found, previous, "--growth", Growth)
		["--time"] => Err(MissingTimeValue)
		["--time", value, .. as rest] =>
			if value.starts_with("--") {
				Err(MissingTimeValue)
			} else {
				match U64.from_str(value) {
					Ok(seconds) if seconds > 0 and value.to_utf8().all(|b| b >= '0' and b <= '9') =>
						star_mode(rest, found, previous, "--time", Explore({ seconds: seconds }))
					_ => Err(InvalidTimeValue(value))
				}
			}
		[flag, ..] if flag.starts_with("-") => Err(UnknownFlag(flag))
		[target, .. as rest] => star_options(rest, { ..found, names: found.names.append(target) }, previous)
	}

star_mode : List(Str), Command.StarOptions, Str, Str, Command.StarMode -> Try(Command.StarOptions, Command.StarError)
star_mode = |rest, found, previous, flag, mode|
	if previous.is_empty() or previous == flag {
		star_options(rest, { ..found, mode }, flag)
	} else {
		Err(ConflictingModes({ first: previous, second: flag }))
	}

explain_record : Command.RecordArgument -> Str
explain_record = |error|
	match error {
		MissingDemoPath => "Give `record` the path to a .scm demo spec."
		MissingFormat => "Give `--format` `gif` or `png`."
		BadFormat(value) => "`--format` expects `gif` or `png`, not ${Command.quote(value)}."
		DuplicateRecordFlag(flag) => "Use `${flag}` only once per command."
		ExtraRecordArgument(arg) => "Unexpected argument ${Command.quote(arg)}."
		MissingAllowHost => "Give `--allow-host` a comma-separated list of hosts."
	}

explain_test : Command.TestError -> Str
explain_test = |error|
	match error {
		ConflictingTestModes({ first, second }) => "Use either `${first}` or `${second}`, not both."
		DuplicateFlag(flag) => "Use `${flag}` only once per command."
		MissingSpecsDir => "Give `--specs` the path to a directory of .scm specs."
		UnknownFlag(flag) => "test does not take ${Command.quote(flag)}."
		ScenarioStageUsage => "Use `--stage-native` with `--target` and without `--check`."
	}

expect Command.parse(["build", "--target", "arm64mingw"]) == Ok(Build({ fields: Meta.none, target: "arm64mingw", profile: Speed, config: DefaultVariant, override: DefaultPlatform }))
expect Command.parse(["build", "--profile=size"]) == Ok(Build({ fields: Meta.none, target: "", profile: Size, config: DefaultVariant, override: DefaultPlatform }))
expect Command.parse(["build", "--profile=dev"]) == Ok(Build({ fields: Meta.none, target: "", profile: Dev, config: DefaultVariant, override: DefaultPlatform }))
expect Command.parse(["run", "--target=x64mingw"]) == Ok(Run({ build: { fields: Meta.none, target: "x64mingw", profile: Dev, config: DefaultVariant, override: DefaultPlatform }, observing: Unrecorded }))
expect Command.parse(["run", "--observe", "--platform", "../platform/main.roc"]) == Ok(Run({ build: { fields: Meta.none, target: "", profile: Dev, config: DefaultVariant, override: ReplacePlatform("../platform/main.roc") }, observing: Recorded(Observing.default) }))
expect Command.parse(["dev"]) == Ok(Dev({ target: "", config: DefaultVariant, override: DefaultPlatform, observing: Unrecorded }))
expect Command.parse(["dev", "--target=arm64mingw"]) == Ok(Dev({ target: "arm64mingw", config: DefaultVariant, override: DefaultPlatform, observing: Unrecorded }))
expect Command.parse(["dev", "--observe"]) == Ok(Dev({ target: "", config: DefaultVariant, override: DefaultPlatform, observing: Recorded(Observing.default) }))
expect Command.parse(["dev", "--observe=full,to=build/cap.db"]) == Ok(Dev({ target: "", config: DefaultVariant, override: DefaultPlatform, observing: Recorded({ detail: Full, to: At("build/cap.db") }) }))
expect Command.parse(["test", "--observe"]) == Ok(Test({ mode: Judge, failure_shot: NoFailureShot, specs: "tests/specs", names: [], expects: RunExpects, profile: Dev, config: DefaultVariant, override: DefaultPlatform, observing: Recorded(Observing.default), stage_native: Bool.False, target: "" }))
expect Command.parse(["test", "--observe=to=build/cap.db"]) == Err(ObserveTestPath)
expect Command.parse(["test", "--check", "--observe"]) == Err(ObserveTestMode("--check"))
expect Command.parse(["test", "--target", "arm64mingw", "--stage-native"]) == Ok(Test({ mode: Judge, failure_shot: NoFailureShot, specs: "tests/specs", names: [], expects: RunExpects, profile: Dev, config: DefaultVariant, override: DefaultPlatform, observing: Unrecorded, stage_native: Bool.True, target: "arm64mingw" }))
expect Command.parse(["test", "--stage-native"]).is_err()
expect Command.parse(["package", "--format", "zip", "--profile=size", "--target=arm64mingw"]) == Ok(Package({ fields: Meta.none, format: Zip, target: "arm64mingw", profile: Size, config: DefaultVariant, override: DefaultPlatform }))
expect Command.parse(["package", "--target", "x64mac"]) == Err(UnknownTarget("x64mac"))
expect Command.parse(["ci", "package", "--format", "msi", "--version", "1.2.3"]) == Ok(CiPackage({ fields: { id: "", version: "1.2.3", publisher: "" }, format: Msi, target: "", profile: Speed, config: DefaultVariant, override: DefaultPlatform }))
expect Command.parse(["ci", "package", "--platform", "platform/main.roc"]).is_err()
expect Command.parse(["ci", "release"]) == Ok(CiRelease)
expect Command.parse(["star", "--check"]) == Ok(Star({ mode: Examples, names: [] }))
expect Command.parse(["star", "--growth"]) == Ok(Star({ mode: Growth, names: [] }))
expect Command.parse(["observe", "--list"]) == Ok(Observe(ListOnly))
expect Command.parse(["observe", "cap.db", "native"]) == Ok(Observe(Inspect({ capture: "cap.db", reading: One(Native) })))
expect Command.parse(["init", "--platform", "platform/main.roc", "player"]) == Ok(Init({ dir: "player", override: ReplacePlatform("platform/main.roc"), template: Starter }))
expect Command.parse(["init", "counter", "--simple", "--platform", "platform/main.roc"]) == Ok(Init({ dir: "counter", override: ReplacePlatform("platform/main.roc"), template: Simple }))
expect Command.parse(["rgeo-info", "world.rgeo"]) == Ok(RgeoInfo("world.rgeo"))
