app [main!] {
	cli: platform "https://github.com/roc-lang/basic-cli/releases/download/0.28.1/7brgwR8YUqfeGrkdfF1V4GPPN7DnP7ftqub9KcrTEZtr.tar.zst",
	http: "https://github.com/roc-lang/http/releases/download/1.0.0/6ZUwqYhCS8PU9Mo6MF7oV82ET2o7KYb57CLKDq4cq4sS.tar.zst",
	weaver: "https://github.com/lukewilliamboswell/weaver/releases/download/0.10.0/7CdYzjBAJmprmnK45oTpmH6BXt76ZASN2Ck5uZQEoWsK.tar.zst",
	zip: "https://github.com/lukewilliamboswell/roc-zip/releases/download/0.3.0-rc4/7KtXa6LGYfVGZK5kDMtkHeumUJywvSR15YdQoRvfzxg1.tar.zst",
}

import cli.Cmd
import cli.Duration
import cli.Env
import cli.File
import cli.Http
import cli.OsStr
import cli.Path
import cli.Stderr
import cli.Stdout
import cli.System
import http.Request
import weaver.Cli
import weaver.Opt
import weaver.Param
import weaver.SubCmd
import zip.Zip

PackageFormat : [Msi, Zip]

Optimization : [Dev, Size, Speed]

BuildProfile : [Shipping(Optimization), Development, ScenarioRunner(Optimization)]

reload_exit = 82

BuildOptions : { config : Str, target : Str, optimization : Optimization }

PackageOptions : { config : Str, target : Str, optimization : Optimization, format : PackageFormat, id : Str, version : Str, publisher : Str }

MsiMetadata : { id : Str, version : Str, publisher : Str }

AppMetadata : { installer : MsiMetadata, icon : Try(Str, [Missing]), display_name : Try(Str, [Missing]), aumid : Try(Str, [Missing]) }

app_manifest = "windows.json"

asset_manifest = "assets.json"

AssetCatalog : Dict(Str, Str)

TestOptions : { check : Bool, config : Str, expect_failure : Bool, failure_screenshot : Bool, observe : Bool, optimization : Optimization, skip_expects : Bool, specs : Str, stage_native : Bool, target : Str, validate : Bool }

## `observe` is "" to leave recording alone, "1" for the default capture
## path, or a capture path.
DevOptions : { config : Str, observe : Str, target : Str }

RecordFormat : [Gif, Png]

RecordOptions : { path : Str, format : RecordFormat, config : Str, target : Str }

RecordFixturesOptions : { path : Str, config : Str, target : Str, allow_host : Str }

Command : [Help, Init(Str, Str, Bool), Build(BuildOptions), Dev(DevOptions), Test(TestOptions), Record(RecordOptions), RecordFixtures(RecordFixturesOptions), Fuzz(Bool), Package(PackageOptions), RgeoInfo(Str)]

ScaffoldFile : { path : Str, bytes : List(U8) }

# scripts/release.roc replaces these defaults with the release's exact assets.
release_version = "development"

release_platform = ""

release_launcher = ""

release_launcher_sha256 = ""

release_packagers : List({ system : Str, url : Str, sha256 : Str })
release_packagers = []

release_scaffold : List(ScaffoldFile)
release_scaffold = []

main! : List(OsStr.OsStr) => Try({}, [Exit(I32)])
main! = |raw_args| {
	# Also accept invocation through Roc's argument separator.
	given = if (raw_args.first() == Ok(OsStr.from_str("--"))) raw_args.drop_first(1) else raw_args
	args = if (given.first() == Ok(OsStr.from_str("dev"))) given.map(|arg| if (arg == OsStr.from_str("--observe")) OsStr.from_str(observe_default) else arg) else given
	command = match Cli.parse_or_display_message(parser, args, OsStr.to_raw) {
		Ok(found) => found
		Err(Help(message)) | Err(Version(message)) => {
			Stdout.line!(message) ?? {}
			return Ok({})
		}
		Err(InvalidUsage(message)) => {
			Stderr.line!(message) ?? {}
			return Err(Exit(2))
		}
	}
	match execute!(command) {
		Ok({}) => Ok({})
		Err(problem) => {
			Stderr.line!("windows.roc: ${explain(problem)}") ?? {}
			Err(Exit(1))
		}
	}
}

parser : Cli.CliParser(Command)
parser =
	Cli.assert_valid(
		Cli.finish(
			Cli.map(
				SubCmd.optional([
					init_command,
					build_command("build", "Build a Windows EXE and copy assets/.", |options| Build(options)),
					dev_command,
					test_command,
					record_command,
					record_fixtures_command,
					fuzz_command,
					package_command,
					rgeo_info_command,
					SubCmd.empty({ name: "help", description: "Show this help.", value: Help }),
				]),
				|command| command ?? Help,
			),
			{
				name: "windows",
				description: description,
				version: release_version,
				authors: [],
				text_style: Plain,
			},
		),
	)

description =
	\\Create, build, develop, test and package Roc Win32 apps with roc windows.roc.
	\\
	\\Run build, dev, test and package from the app directory. The entry point
	\\is src/main.roc, or main.roc for an existing single-file application.
	\\Build, test and package work on Windows, macOS and Linux. You can
	\\cross-compile for Windows x64 or ARM64 from any of those systems.
	\\The EXE and installer run on Windows. Dev requires Windows.
	\\
	\\For MSI packaging, the release tool automatically downloads a packager
	\\for the OS and CPU running Roc. For example, roc-windows-msi-0.1.0-macos-arm64
	\\runs on Apple Silicon Macs and can create either Windows installer.
	\\Choose the Windows architecture with --target.
	\\
	\\  roc windows.roc -- package --target arm64mingw
	\\
	\\Build output goes in build/<target>/. Packages go in dist/.
	\\Set ROC_WINDOWS_ROC to use a particular Roc compiler instead of roc on PATH.
	\\Set ROC_WINDOWS_PLATFORM_BUNDLE to a platform bundle URL and
	\\ROC_WINDOWS_PLATFORM_SOURCE to the platform/main.roc it replaces to build
	\\against a prebuilt bundle. Set ROC_WINDOWS_STRICT=1 to fail on warnings.
	\\
	\\Add --observe to dev or test to record the app's performance to a
	\\SQLite capture. docs/observatory.adoc has the queries that read it.
	\\Use test --validate to record each spec run and check the recording
	\\against the host's trace suites and the app's own in tests/star/.
	\\
	\\An app with build variants keeps one folder per variant in config/.
	\\Build, dev, test, record, record-fixtures and package copy one to
	\\config/selected/ before Roc runs: release, or dev for a dev session,
	\\unless --config names another. Package refuses dev and dev-* variants.

init_command : SubCmd.SubcommandParserConfig(Command)
init_command =
	SubCmd.finish(
		{
			simple: Opt.flag({ short: "", long: "simple", help: "Create a minimal counter with no separate logic or test directories." }),
			source: Opt.str({
				short: "",
				long: "platform",
				help: "Path to platform/main.roc from the working directory, or an HTTPS bundle URL. Defaults to ROC_WINDOWS_PLATFORM or platform/main.roc.",
				default: Value(""),
			}),
			dir: Param.str({
				name: "dir",
				help: "App directory, defaulting to the current directory.",
				default: Value("."),
			}),
		}.Cli,
		{ name: "init", description: "Create the reading-list starter with a logic package, behaviour specs and fuzz tests.", mapper: |{ dir, source, simple }| Init(dir, source, simple) },
	)

build_command : Str, Str, (BuildOptions -> Command) -> SubCmd.SubcommandParserConfig(Command)
build_command = |name, summary, mapper|
	SubCmd.finish({ config: config_option(shipping_config_help), target: target_option, optimization: shipping_profile_option }.Cli, { name, description: summary, mapper })

## Weaver options either take a value or never do, so dev reads a bare
## `--observe` as `--observe=1`, which ROC_HOST_OBSERVE reads as the
## default path.
observe_default = "--observe=1"

dev_command : SubCmd.SubcommandParserConfig(Command)
dev_command =
	SubCmd.finish(
		{
			config: config_option("Build variant: a folder under config/ to copy to config/selected/ before every build, including each Ctrl+R rebuild. Defaults to dev when config/dev/ exists, otherwise release. Ignored by apps without config/."),
			observe: Opt.maybe({
				short: "",
				long: "observe",
				type: "path",
				help: "Record the app's performance to an observatory capture: --observe for the default path under %LOCALAPPDATA%, or --observe=PATH. See docs/observatory.adoc.",
				parser: |arg| arg.to_str().map_err(|_| InvalidUtf8),
			}),
			target: target_option,
		}.Cli,
		{ name: "dev", description: "Launch a Roc dev build on Windows. Press Ctrl+R in the app to rebuild and relaunch.", mapper: |{ config, observe, target }| Dev({ config, observe: observe ?? "", target }) },
	)

test_command : SubCmd.SubcommandParserConfig(Command)
test_command =
	SubCmd.finish(
		{
			check: Opt.flag({ short: "", long: "check", help: "Check source, expects and spec syntax without launching the app." }),
			config: config_option("Build variant: a folder under config/ to copy to config/selected/ before checking and building. Defaults to release. Ignored by apps without config/."),
			expect_failure: Opt.flag({ short: "", long: "expect-failure", help: "The specs end their run abnormally by design, such as a crash: a spec that fails passes, and one that passes fails. Use it with --validate to check the recording of such a run. The run must still write its end record: a recording that is incomplete is not accepted." }),
			failure_screenshot: Opt.flag({ short: "", long: "screenshot-on-failure", help: "Capture the failed step's window under build/specs/ on Windows." }),
			observe: Opt.flag({ short: "", long: "observe", help: "Record each spec run to observatory.db in its artifact directory under build/specs/. See docs/observatory.adoc." }),
			optimization: profile_option(Dev, "Roc build optimization for the scenario executable. Use dev (default) for the fastest build, or size or speed."),
			skip_expects: Opt.flag({ short: "", long: "skip-expects", help: "Skip Roc expects while still checking source and Win32 specs." }),
			specs: Opt.str({ short: "", long: "specs", help: "Run the .scm specs in this folder instead of tests/specs/, such as tests/live/ for specs that need a live server.", default: Value("") }),
			stage_native: Opt.flag({ short: "", long: "stage-native", help: "Build the scenario executable and write its plans for a separate Windows test runner. Requires --target." }),
			target: target_option,
			validate: Opt.flag({ short: "", long: "validate", help: "Record each spec run and check the recording against the host's trace suites and the app's own in tests/star/. Fails when a recording is not accepted. See docs/observatory.adoc." }),
		}.Cli,
		{ name: "test", description: "Run Roc expects and the app's Win32 behaviour specs.", mapper: |options| Test(options) },
	)

record_command : SubCmd.SubcommandParserConfig(Command)
record_command =
	SubCmd.finish(
		{
			format: Opt.single({
				short: "",
				long: "format",
				type: "format",
				help: "gif (default) or png for a sequence of PNG frames.",
				parser: |arg| match arg.to_str() {
					Ok("gif") => Ok(Gif)
					Ok("png") => Ok(Png)
					Ok(_) => Err(InvalidValue("expected gif or png"))
					Err(_) => Err(InvalidUtf8)
				},
				default: Value(Gif),
			}),
			config: config_option(spec_config_help),
			target: target_option,
			path: Param.str({ name: "file", help: "A .scm file containing one demo.", default: NoDefault }),
		}.Cli,
		{ name: "record", description: "Record a demo spec on Windows.", mapper: |options| Record(options) },
	)

record_fixtures_command : SubCmd.SubcommandParserConfig(Command)
record_fixtures_command =
	SubCmd.finish(
		{
			config: config_option(spec_config_help),
			target: target_option,
			allow_host: Opt.str({ short: "", long: "allow-host", help: "Record these hosts too, comma-separated. The recorder records only loopback endpoints otherwise, since a recording holds what crossed the wire, credentials included.", default: Value("") }),
			path: Param.str({ name: "file", help: "A .scm test or demo whose process-fixture, tcp-fixture and job-inputs forms name what to record.", default: NoDefault }),
		}.Cli,
		{ name: "record-fixtures", description: "Run a spec's named programs and endpoints for real on Windows and write what they did as its fixtures.", mapper: |options| RecordFixtures(options) },
	)

fuzz_command : SubCmd.SubcommandParserConfig(Command)
fuzz_command =
	SubCmd.finish(
		Opt.flag({ short: "", long: "check", help: "Run the declared examples without a generated-input campaign." }),
		{ name: "fuzz", description: "Build the roc-fuzz suite and fuzz each target for ten seconds.", mapper: |check| Fuzz(check) },
	)

target_option =
	Opt.single({
		short: "",
		long: "target",
		type: "target",
		help: "Windows architecture. Use x64mingw for x64 or arm64mingw for ARM64. Defaults to Roc's architecture on Windows and x64mingw on macOS and Linux.",
		parser: |arg|
			match arg.to_str() {
				Ok("x64mingw") => Ok("x64mingw")
				Ok("arm64mingw") => Ok("arm64mingw")
				Ok(_) => Err(InvalidValue("expected x64mingw or arm64mingw"))
				Err(_) => Err(InvalidUtf8)
			},
		default: Value(""),
	})

## A build variant is a folder under config/, named with lowercase ASCII
## letters, digits and hyphens. `selected` is where the launcher copies it.
config_option = |help|
	Opt.single({
		short: "",
		long: "config",
		type: "name",
		help,
		parser: |arg| match arg.to_str() {
			Ok(name) if valid_variant_name(name) => Ok(name)
			Ok(_) => Err(InvalidValue("expected a folder name under config/: lowercase letters, digits and hyphens, and not selected"))
			Err(_) => Err(InvalidUtf8)
		},
		default: Value(""),
	})

shipping_config_help = "Build variant: a folder under config/ to copy to config/selected/ before Roc runs. Defaults to release. Ignored by apps without config/."

spec_config_help = "Build variant: a folder under config/ to copy to config/selected/ before building the spec's app. Defaults to release. Ignored by apps without config/."

shipping_profile_option = profile_option(Speed, "Roc build optimization. Use speed (default) for execution speed, size for smaller executables, or dev for the fastest build.")

profile_option = |default, help|
	Opt.single({
		short: "",
		long: "profile",
		type: "profile",
		help,
		parser: |arg| match arg.to_str() {
			Ok("dev") => Ok(Dev)
			Ok("size") => Ok(Size)
			Ok("speed") => Ok(Speed)
			Ok(_) => Err(InvalidValue("expected dev, size or speed"))
			Err(_) => Err(InvalidUtf8)
		},
		default: Value(default),
	})

package_command : SubCmd.SubcommandParserConfig(Command)
package_command =
	SubCmd.finish(
		{
			config: config_option(shipping_config_help),
			target: target_option,
			optimization: shipping_profile_option,
			format: Opt.single({
				short: "",
				long: "format",
				type: "format",
				help: "msi (default) uses a packager that runs on your build machine. zip creates a portable Windows app archive.",
				parser: |arg| match arg.to_str() {
					Ok("msi") => Ok(Msi)
					Ok("zip") => Ok(Zip)
					Ok(_) => Err(InvalidValue("expected msi or zip"))
					Err(_) => Err(InvalidUtf8)
				},
				default: Value(Msi),
			}),
			id: Opt.str({ short: "", long: "id", help: "Override the MSI upgrade identity in windows.json.", default: Value("") }),
			version: Opt.str({ short: "", long: "app-version", help: "Override the MSI product version in windows.json (MAJOR.MINOR.PATCH).", default: Value("") }),
			publisher: Opt.str({ short: "", long: "publisher", help: "Override the MSI publisher in windows.json.", default: Value("") }),
		}.Cli,
		{ name: "package", description: "Build a Windows app and create an MSI installer or portable ZIP in dist/.", mapper: |options| Package(options) },
	)

rgeo_info_command : SubCmd.SubcommandParserConfig(Command)
rgeo_info_command =
	SubCmd.finish(
		Param.str({ name: "path", help: "Path to a .rgeo v1 vector geometry file.", default: NoDefault }),
		{ name: "rgeo-info", description: "Inspect an RGEO v1 file: feature/vertex counts, LOD table, index, and bounds.", mapper: |path| RgeoInfo(path) },
	)

parse_text = |args| {
	given = if (args.first() == Ok("dev")) args.map(|arg| if (arg == "--observe") observe_default else arg) else args
	Cli.parse_or_display_message(parser, given, |arg| Utf8(arg))
}

help_text =
	match parse_text(["--help"]) {
		Err(Help(message)) => message
		_ => crash "Weaver did not produce help for windows.roc."
	}

execute! : Command => Try({}, _)
execute! = |command|
	match command {
		Help => Stdout.line!(help_text)
		Init(dir, source, simple) => init!(dir, source, simple)
		Build(options) => build!(options).map_ok(|_| {})
		Dev(options) => dev!(options)
		Test(options) => test!(options)
		Record(options) => record!(options)
		RecordFixtures(options) => record_fixtures!(options)
		Fuzz(check) => fuzz!(check)
		Package(options) => package!(options)
		RgeoInfo(path) => rgeo_info!(path)
	}

windows_target! : () => Str
windows_target! = || {
	target = System.target!()
	match (target.os(), target.arch()) {
		(Windows(_), X64) => "x64mingw"
		(Windows(_), Arm64) => "arm64mingw"
		_ => ""
	}
}

## Dev launches the app with the host's budget sentry on, which logs
## any sync whose native work is out of proportion to its change. Set
## ROC_HOST_BUDGET_SENTRY=0 to silence it. See docs/contributing.adoc.
## `observe` sets ROC_HOST_OBSERVE for the launch: "1" keeps a value the
## environment already has, and "" leaves the environment alone. See
## docs/observatory.adoc.
launch! = |{ dir, name, .. }, observe| {
	program = Path.absolute!(Path.utf8("${dir}/${name}.exe"))?
	chosen = env!("ROC_HOST_BUDGET_SENTRY")
	sentry = if (chosen.is_empty()) "1" else chosen
	base = Cmd.new(program.to_os_str()).cwd(Path.utf8(dir)).env("ROC_HOST_BUDGET_SENTRY", OsStr.from_str(sentry))
	recording = if (observe == "1" and !env!("ROC_HOST_OBSERVE").is_empty()) "" else observe
	cmd = if (recording.is_empty()) base else base.env("ROC_HOST_OBSERVE", OsStr.from_str(recording))
	ran = cmd.inherit_stdio().run!()?
	Ok(ran.status)
}

## The capture path for a dev session's `launch`th launch. The host never
## overwrites a capture, so each Ctrl+R relaunch records to its own file:
## cap.db, then cap-2.db, cap-3.db and so on. The default path ("1") is
## already unique per launch.
observe_path : Str, U64 -> Str
observe_path = |observe, launch|
	if observe == "" or observe == "1" or launch < 2 {
		observe
	} else if observe.ends_with(".db") {
		"${observe.drop_suffix(".db")}-${launch.to_str()}.db"
	} else {
		"${observe}-${launch.to_str()}"
	}

dev! : DevOptions => Try({}, _)
dev! = |{ config, observe: requested_observe, target: requested }| {
	own = windows_target!()
	if (own.is_empty()) return Err(DevRequiresWindows)
	target = if (requested.is_empty()) own else requested
	variant = choose_variant!(config, Bool.True)?
	# The app runs in its build directory, so a relative capture path is
	# resolved against the directory dev was started in.
	observe = if (requested_observe == "" or requested_observe == "1") requested_observe else Path.absolute!(Path.utf8(requested_observe))?.display()
	ensure_dir!("build/dev")?
	session = Env.create_temp_dir_in!(Path.utf8("build/dev"), ".windows-")?
	outcome = dev_session!(target, variant, session.display(), observe)
	match outcome {
		Err(BuildRecovery(_)) => {}
		_ => Path.delete_all!(session) ?? {}
	}
	outcome
}

## Each rebuild copies the session's variant again, so Ctrl+R reloads the
## variant's current files even if another build selected a different one.
dev_session! = |target, variant, parent, observe| {
	var $built = dev_build!(target, variant, parent)?
	Stdout.line!("Press Ctrl+R in the app to rebuild and relaunch. Close the app to finish.")?
	var $launches = 0.U64
	while Bool.True {
		$launches = $launches + 1
		status = launch!($built, observe_path(observe, $launches))?
		if (status != Exited(reload_exit)) return check_exit(status, "dev")
		match dev_build!(target, variant, parent) {
			Ok(next) => {
				$built = next
			}
			Err(BuildRecovery(path)) => {
				return Err(BuildRecovery(path))
			}
			Err(problem) => {
				Stderr.line!("windows.roc: ${Str.inspect(problem)}. Reopening the last successful build.")?
				{}
			}
		}
	}
}

dev_build! = |target, variant, parent| {
	settings = app_metadata!()?
	build_in!(target, settings, Development, variant, parent)
}

entry! : () => Try(Str, _)
entry! = || {
	if Path.is_file!(Path.utf8("src/main.roc"))? {
		Ok("src/main.roc")
	} else if Path.is_file!(Path.utf8("main.roc"))? {
		Ok("main.roc")
	} else {
		Err(MissingEntry)
	}
}

roc! : List(Str), Str => Try({}, _)
roc! = |args, step| {
	override = env!("ROC_WINDOWS_ROC")
	compiler = if (override.is_empty()) "roc" else override
	if !Cmd.check_available!(compiler) {
		return Err(CompilerMissing(compiler))
	}
	outcome = Cmd.new(OsStr.from_str(compiler)).args(args.concat(platform_replacement!()).map(OsStr.from_str)).inherit_stdio().run!()?
	# The pinned Roc compiler exits 2 when its command succeeded with
	# warnings. ROC_WINDOWS_STRICT=1 treats that as a failure, as the
	# repository's own checks do.
	if (outcome.status == Exited(2) and env!("ROC_WINDOWS_STRICT") != "1") Ok({}) else check_exit(outcome.status, step)
}

## ROC_WINDOWS_PLATFORM_BUNDLE names a platform bundle URL to load in place
## of the platform source file ROC_WINDOWS_PLATFORM_SOURCE, so every build,
## check and test uses one prebuilt host. Both are needed; the source path is
## absolute or relative to the app directory.
platform_replacement! : () => List(Str)
platform_replacement! = || {
	bundle = env!("ROC_WINDOWS_PLATFORM_BUNDLE")
	source = env!("ROC_WINDOWS_PLATFORM_SOURCE")
	if (bundle.is_empty() or source.is_empty()) [] else ["--replace-dep", source, bundle]
}

check_exit = |status, step|
	if (status == Exited(0)) Ok({}) else Err(ChildFailed(step, Str.inspect(status)))

## Build variants. An app with a config/ folder keeps one folder per variant
## in it, such as config/release/ and config/dev/. Roc has no conditional
## import, so before Roc reads the app the launcher copies the chosen
## variant to config/selected/, which the app imports from and git ignores.
## An app without config/ is built exactly as before. See "Choose a build
## variant" in docs/apps.adoc.
Variant : [NoVariants, Chosen(Str)]

Selection : [NothingSelected, Selected({ name : Str, stamp : Str })]

config_root = "config"

selected_config = "config/selected"

## The launcher's record of the copy in config/selected/: the variant's name
## and the build that copied it.
variant_stamp = ".variant"

default_variant = "release"

valid_variant_name : Str -> Bool
valid_variant_name = |name| {
	bytes = name.to_utf8()
	!bytes.is_empty()
		and bytes.len() <= 32
		and bytes.first() != Ok('-')
		and name != "selected"
		and bytes.all(|byte| (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or byte == '-')
}

## `dev` and `dev-*` variants are for development: package refuses them.
development_variant : Str -> Bool
development_variant = |name| name == "dev" or name.starts_with("dev-")

variant_note : Variant -> Str
variant_note = |variant| match variant {
	NoVariants => ""
	Chosen(name) => " with config ${name} (${config_root}/${name}/)"
}

## The variant a command uses: the one requested, or `dev` for a dev
## session when config/dev/ exists, or `release`.
choose_variant! : Str, Bool => Try(Variant, _)
choose_variant! = |requested, developing| {
	root = Path.utf8(config_root)
	if !Path.exists!(root)? {
		return if (requested.is_empty()) Ok(NoVariants) else Err(NoConfigFolder(requested))
	}
	if (!Path.is_dir!(root)?) return Err(ExpectedDirectory(config_root))
	var $available = []
	for entry in Path.list!(root)? {
		part = Path.filename(entry)?.to_str() ? |_| InvalidVariant(entry.display())
		if Path.is_dir!(entry)? and part != "selected" and !part.starts_with(".") {
			if (!valid_variant_name(part)) return Err(InvalidVariant(entry.display()))
			$available = $available.append(part)
		}
	}
	available = $available.sort_with(compare_name_text)
	name = if !requested.is_empty() {
		requested
	} else if developing and available.contains("dev") {
		"dev"
	} else {
		default_variant
	}
	if (!available.contains(name)) return Err(UnknownVariant(name, available))
	Ok(Chosen(name))
}

## For `local.example.txt`, the file `local.txt` that a developer fills in
## from it, when that file is kept out of git.
example_target : Str -> Try(Str, [NotAnExample])
example_target = |path| {
	parts = path.split_on("/")
	file = parts.last() ?? ""
	folder = parts.drop_last(1)
	filled = match file.split_on(".example") {
		[stem, rest] if !stem.is_empty() and (rest.is_empty() or rest.starts_with(".")) => "${stem}${rest}"
		_ => return Err(NotAnExample)
	}
	Ok(Str.join_with(folder.append(filled), "/"))
}

## Copy the variant to config/selected/: into the build's own stage first, so
## config/selected/ is replaced whole, and with a stamp naming this build.
select_variant! : Variant, Str => Try(Selection, _)
select_variant! = |variant, stage| match variant {
	NoVariants => Ok(NothingSelected)
	Chosen(name) => {
		source = "${config_root}/${name}"
		entries = assets!(Path.utf8(source), "")?
		files = entries.keep_if(|entry| !entry.directory).map(|entry| entry.path)
		for file in files {
			match example_target(file) {
				Ok(filled) if !files.contains(filled) => return Err(MissingVariantFile("${source}${filled}", "${source}${file}"))
				_ => {}
			}
		}
		staged = "${stage}/config"
		for entry in entries {
			next = "${staged}${entry.path}"
			if entry.directory {
				ensure_dir!(next)?
			} else {
				Path.copy!(entry.source, Path.utf8(next))?
			}
		}
		stamp = "${name}\n${stage}\n"
		Path.write_utf8!(Path.utf8("${staged}/${variant_stamp}"), stamp)?
		selected = Path.utf8(selected_config)
		replaced = match Path.exists!(selected) {
			Ok(exists) if exists => {
				match Path.delete_all!(selected) {
					Ok({}) => Path.rename!(Path.utf8(staged), selected)
					Err(problem) => Err(problem)
				}
			}
			Ok(_) => Path.rename!(Path.utf8(staged), selected)
			Err(problem) => Err(problem)
		}
		# Another build may be replacing it too, or a program may hold one of
		# its files open.
		match replaced {
			Ok({}) => {}
			Err(PathErr(error, _)) => return Err(SelectionBlocked(name, Str.inspect(error)))
		}
		Stdout.line!("Using config ${name}: copied ${source}/ to ${selected_config}/")?
		Ok(Selected({ name, stamp }))
	}
}

## Fail the build if another build replaced config/selected/ meanwhile.
verify_variant! : Selection => Try({}, _)
verify_variant! = |selection| match selection {
	NothingSelected => Ok({})
	Selected({ name, stamp }) => {
		current = Path.read_utf8!(Path.utf8("${selected_config}/${variant_stamp}")) ?? ""
		if (current == stamp) Ok({}) else Err(VariantReplaced(name))
	}
}

test! : TestOptions => Try({}, _)
test! = |options| {
	if options.stage_native and (options.check or options.target.is_empty()) {
		return Err(ScenarioStageUsage)
	}
	catalog = asset_catalog!()?
	entries = collect_assets!("assets", catalog)?
	for entry in entries {
		if !entry.directory {
			validate_asset_file!(entry.source, entry.path)?
		}
	}
	settings = app_metadata!()?
	match settings.icon {
		Ok(icon) => {
			_ = read_icon!(".", catalog.get(icon) ?? icon)?
		}
		Err(Missing) => {}
	}
	entry = entry!()?
	variant = choose_variant!(options.config, Bool.False)?
	match variant {
		NoVariants => check_source!(entry, NothingSelected, options.skip_expects)?
		Chosen(_) => {
			ensure_dir!("build")?
			stage = Env.create_temp_dir_in!(Path.utf8("build"), ".windows-")?
			checked = match select_variant!(variant, stage.display()) {
				Ok(selection) => check_source!(entry, selection, options.skip_expects)
				Err(problem) => Err(problem)
			}
			Path.delete_all!(stage) ?? {}
			checked?
		}
	}
	spec_dir = Path.utf8(if (options.specs.is_empty()) default_spec_dir else options.specs)
	if !Path.is_dir!(spec_dir)? {
		# The default folder is optional; one the person named is not.
		return if (options.specs.is_empty()) Ok({}) else Err(ExpectedDirectory(options.specs))
	}
	paths = Path.list!(spec_dir)?.map(Path.display).keep_if(|path| path.ends_with(".scm")).sort_with(compare_name_text)
	if (paths.is_empty()) return Ok({})

	var $scenarios = []
	for path in paths {
		$scenarios = $scenarios.append(read_scenario!(path)?)
	}
	Stdout.line!("Validated ${paths.len().to_str()} spec files.")?

	tests = $scenarios.keep_if(|scenario| scenario.mode == TestMode)
	demos = $scenarios.keep_if(|scenario| scenario.mode == DemoMode)
	own = windows_target!()
	if options.stage_native {
		if (tests.is_empty() and demos.is_empty()) return Ok({})
		built = build_with_metadata!(options.target, settings, ScenarioRunner(options.optimization), variant)?
		# Demos go to their own directory, so a runner of `plans` stays on tests.
		stage_plans!("${built.dir}/plans", tests)?
		stage_plans!("${built.dir}/demo-plans", demos)?
		return Stdout.line!("Staged ${tests.len().to_str()} Win32 scenarios and ${demos.len().to_str()} demos in ${built.dir}.")
	}
	if (tests.is_empty()) return Ok({})
	if options.check or own.is_empty() {
		return Stdout.line!("${tests.len().to_str()} Win32 scenarios require a native test run on Windows.")
	}

	target = if (options.target.is_empty()) own else options.target
	program = spec_executable!(target, options.optimization, variant)?
	suites = if (options.validate) trace_suites!(entry)? else []
	capture = if (options.validate) Checked else if (options.observe) Recorded else NotRecorded
	var $failed = 0.U64
	var $recordings = 0.U64
	var $tally = no_checks
	var $goals = suites.map(|suite| { suite: suite.name, declared: [], reached: [] })
	for scenario in tests {
		outcome = run_scenario!(program, scenario, "", options.failure_screenshot, capture, Replaying)
		artifacts = match outcome {
			Ok(output) => {
				if options.expect_failure {
					$failed = $failed + 1
					Stderr.line!("FAIL ${scenario.path}\n  The spec passed, and --expect-failure says its run ends abnormally.")?
				} else {
					Stdout.line!("PASS ${scenario.path}")?
				}
				if !output.is_empty() {
					Stdout.line!("  Artifacts in ${output}")?
				}
				output
			}
			Err(ScenarioFailed({ directory, status, explanation: _, artifact_note: _ })) if options.expect_failure => {
				Stdout.line!("PASS ${scenario.path} (failed as expected: ${status})\n  Artifacts in ${directory}")?
				directory
			}
			Err(problem) => {
				$failed = $failed + 1
				Stderr.line!("FAIL ${scenario.path}\n  ${format_scenario_run_error(problem)}")?
				match problem {
					ScenarioFailed({ directory, .. }) => directory
					_ => ""
				}
			}
		}
		if options.validate {
			$recordings = $recordings + 1
			for checked in check_recording!(suites, artifacts)? {
				$tally = tallied($tally, checked.verdict)
				$goals = $goals.map(|seen| if (seen.suite == checked.suite and checked.verdict == Accepted) with_goals(seen, checked.goals) else seen)
			}
		}
	}
	Stdout.line!("Executed ${tests.len().to_str()} Win32 scenarios. ${$failed.to_str()} failed.")?
	if options.validate {
		names = Str.join_with(suites.map(|suite| suite.name), ", ")
		Stdout.line!("Checked ${$recordings.to_str()} recordings against ${suites.len().to_str()} trace suites (${names}): ${tally_text($tally)}.")?
		for seen in $goals.drop_if(|seen| seen.declared.is_empty()) {
			Stdout.line!("  ${goals_line(seen)}")?
		}
	}
	if refused($tally) != 0 {
		Err(TraceCheckFailed({ specs: $failed, tally: $tally }))
	} else if $failed != 0 {
		Err(SpecSuiteFailed($failed))
	} else {
		Ok({})
	}
}

## What a trace suite said of one recording: the four verdicts of
## roc-star's `validate`, and `NotChecked` for a recording the suite gave
## no verdict on. Only `Accepted` passes. An `Incomplete` recording lost
## records or has no end record, so no rule was checked over it, and
## `--expect-failure` does not excuse it: a run that crashes by design
## still writes its end record.
TraceVerdict : [Accepted, Rejected, Incomplete, Unreadable, NotChecked]

## How many checks ended in each verdict.
TraceTally : { accepted : U64, rejected : U64, incomplete : U64, unreadable : U64, unchecked : U64 }

no_checks : TraceTally
no_checks = { accepted: 0, rejected: 0, incomplete: 0, unreadable: 0, unchecked: 0 }

tallied : TraceTally, TraceVerdict -> TraceTally
tallied = |tally, verdict| match verdict {
	Accepted => { ..tally, accepted: tally.accepted + 1 }
	Rejected => { ..tally, rejected: tally.rejected + 1 }
	Incomplete => { ..tally, incomplete: tally.incomplete + 1 }
	Unreadable => { ..tally, unreadable: tally.unreadable + 1 }
	NotChecked => { ..tally, unchecked: tally.unchecked + 1 }
}

## The checks that did not accept their recording.
refused : TraceTally -> U64
refused = |tally| tally.rejected + tally.incomplete + tally.unreadable + tally.unchecked

tally_text : TraceTally -> Str
tally_text = |tally| "${tally.accepted.to_str()} accepted, ${tally.rejected.to_str()} rejected, ${tally.incomplete.to_str()} incomplete, ${tally.unreadable.to_str()} unreadable, ${tally.unchecked.to_str()} not checked"

## A suite's goals over the recordings it has accepted so far: the goals
## it declares, in its own order, and those some recording reached. Only
## an accepted recording reaches a goal.
SuiteGoals : { suite : Str, declared : List(Str), reached : List(Str) }

with_goals : SuiteGoals, List({ name : Str, reached : Bool }) -> SuiteGoals
with_goals = |seen, goals| {
	suite: seen.suite,
	declared: if (seen.declared.is_empty()) goals.map(|goal| goal.name) else seen.declared,
	reached: seen.reached.concat(goals.keep_if(|goal| goal.reached and !seen.reached.contains(goal.name)).map(|goal| goal.name)),
}

## One suite's line under the summary. A goal no recording reached names a
## behavior these runs did not show, and so did not check.
goals_line : SuiteGoals -> Str
goals_line = |seen| {
	missed = seen.declared.drop_if(|name| seen.reached.contains(name))
	count = "${seen.suite} reached ${(seen.declared.len() - missed.len()).to_str()} of ${seen.declared.len().to_str()} goals"
	if (missed.is_empty()) count else "${count}; never reached: ${Str.join_with(missed, "; ")}"
}

## A trace suite: a roc-star app whose `validate` command reads a capture
## with the SQL in `query` and checks the run against a machine.
TraceSuite : { name : Str, source : Str, query : Str, program : Path.Path }

## Where `test --validate` finds an app's own trace suites.
app_suite_dir = "tests/star"

## The folder of the host's trace suites, which check any app's run: the
## one ROC_WINDOWS_TRACE_SUITES names, or `tests/star/observatory` in the
## checkout whose platform the app's entry file builds against. Empty
## when the app builds against a bundle.
host_suite_dir : Str, Str -> Str
host_suite_dir = |entry, source| {
	named = (source.split_on("platform \"").get(1) ?? "").split_on("\"").first() ?? ""
	if named.starts_with("http") or !named.ends_with("platform/main.roc") {
		""
	} else {
		"${entry.drop_suffix("main.roc")}${named.drop_suffix("platform/main.roc")}tests/star/observatory"
	}
}

## The suites in `dir`: each `NAME.roc` with a `queries/NAME.sql` beside
## it. Other roc-star apps in the folder are not trace suites.
find_suites! : Str, Str => Try(List({ name : Str, source : Str, query : Str }), _)
find_suites! = |dir, prefix| {
	if (dir.is_empty() or !(Path.is_dir!(Path.utf8(dir)) ?? Bool.False)) return Ok([])
	files = Path.list!(Path.utf8(dir))?.map(Path.display).keep_if(|path| path.ends_with(".roc")).sort_with(compare_name_text)
	var $found = []
	for file in files {
		stem = scenario_filename(file).drop_suffix(".roc")
		query = "${dir}/queries/${stem}.sql"
		if Path.is_file!(Path.utf8(query)) ?? Bool.False {
			$found = $found.append({ name: "${prefix}${stem}", source: "${dir}/${stem}.roc", query })
		}
	}
	Ok($found)
}

## Build the host's trace suites and the app's own into build/traces/.
## Each suite's header names the roc-star platform it builds against.
trace_suites! : Str => Try(List(TraceSuite), _)
trace_suites! = |entry| {
	configured = env!("ROC_WINDOWS_TRACE_SUITES")
	host_dir = if (configured.is_empty()) host_suite_dir(entry, Path.read_utf8!(Path.utf8(entry))?) else configured
	host = find_suites!(host_dir, "host-")?
	if host.is_empty() {
		Stdout.line!("The host's trace suites are not beside this app's platform. Set ROC_WINDOWS_TRACE_SUITES to their folder to check the host as well.")?
	}
	found = host.concat(find_suites!(app_suite_dir, "")?)
	if (found.is_empty()) return Err(NoTraceSuites)
	ensure_dir!("build/traces")?
	override = env!("ROC_WINDOWS_ROC")
	compiler = if (override.is_empty()) "roc" else override
	var $suites = []
	for suite in found {
		program = Path.absolute!(Path.utf8("build/traces/${suite.name}.exe"))?
		Stdout.line!("Building trace suite ${suite.name} from ${suite.source}")?
		built = Cmd.new(OsStr.from_str(compiler)).args(["build", "--fuzz", suite.source, "--output=${program.display()}"].map(OsStr.from_str)).inherit_stdio().run!()?
		check_exit(built.status, "trace suite build")?
		$suites = $suites.append({ name: suite.name, source: suite.source, query: suite.query, program })
	}
	Ok($suites)
}

## What a suite found in one recording: its verdict, the rows it read,
## what it said of a recording it did not accept, where `validate` saved
## the recording, and the suite's goals with whether this run reached each.
Checked : { suite : Str, verdict : TraceVerdict, rows : U64, said : List(Str), saved : Str, goals : List({ name : Str, reached : Bool }) }

## Check the recording in a spec run's artifact directory against every
## suite. Each reads a copy under `trace/`, with the write-ahead log of a
## run the host could not finish: reading a capture writes beside it. The
## verdict is read from the `report.json` that `validate` writes, and the
## recording it saved stays beside it as `recordings/0001-capture.recording`.
check_recording! : List(TraceSuite), Str => Try(List(Checked), _)
check_recording! = |suites, directory| {
	recording = Path.utf8(if (directory.is_empty()) "." else directory).join("observatory.db")
	if directory.is_empty() or !(Path.is_file!(recording) ?? Bool.False) {
		Stderr.line!("  trace: NOT CHECKED: the run left no recording")?
		return Ok(suites.map(|suite| not_checked(suite.name)))
	}
	work = Path.utf8(directory).join("trace")
	Path.create_all!(work)?
	copy = work.join("capture.db")
	_ = Path.copy!(recording, copy)?
	log = Path.utf8("${recording.display()}-wal")
	if Path.is_file!(log) ?? Bool.False {
		_ = Path.copy!(log, Path.utf8("${copy.display()}-wal"))?
	}
	var $checked = []
	for suite in suites {
		report = work.join(suite.name)
		args = ["validate", copy.display(), "--query-file=${suite.query}", "--report-dir=${report.display()}"]
		ran = Cmd.new(suite.program.to_os_str())
			.args(args.map(OsStr.from_str))
			.stdin(Null)
			.stdout(Capture)
			.stderr(Capture)
			.timeout(Duration.seconds(120))
			.output_limit(MaxBytes(1_000_000))
			.run!()
		found = match ran {
			Ok(outcome) => {
				written = Path.read_utf8!(report.join("report.json")) ?? ""
				match validate_report(suite.name, written) {
					Ok(read) if agrees(read.verdict, outcome.status) => read
					_ => {
						said = [Str.from_utf8_lossy(outcome.stdout_bytes).trim(), Str.from_utf8_lossy(outcome.stderr_bytes).trim()].drop_if(Str.is_empty)
						{ ..not_checked(suite.name), said: ["validate gave no verdict (${Str.inspect(outcome.status)})"].concat(said) }
					}
				}
			}
			Err(issue) => { ..not_checked(suite.name), said: ["validate did not run (${Str.inspect(issue)})"] }
		}
		match found.verdict {
			Accepted => Stdout.line!("  ${checked_line(found)}")?
			_ => Stderr.line!("  ${checked_line(found)}")?
		}
		$checked = $checked.append(found)
	}
	Ok($checked)
}

not_checked : Str -> Checked
not_checked = |suite| { suite, verdict: NotChecked, rows: 0, said: [], saved: "", goals: [] }

## Whether a verdict read from the report is the one the exit status of
## `validate` gave: 0 when every recording is accepted, 1 when one is not.
## A status of 2 says `validate` could not do all of its work, so no
## verdict stands.
agrees : TraceVerdict, _ -> Bool
agrees = |verdict, status| match verdict {
	Accepted => status == Exited(0)
	NotChecked => Bool.False
	_ => status == Exited(1)
}

## What `validate` wrote of one capture in its `report.json`
## (`roc-star-validate/1`): one recording, and the suite's goals.
ValidateReport : {
	recordings : List({ verdict : Str, rows : U64, path : Str, messages : List(Str) }),
	goals : { inventory : List({ name : Str, reached : Bool }) },
}

validate_report : Str, Str -> Try(Checked, Str)
validate_report = |suite, source| {
	report : ValidateReport
	report = Json.parse(source) ? |_| "not a validate report"
	match report.recordings {
		[one] => {
			verdict = match one.verdict {
				"accepted" => Accepted
				"rejected" => Rejected
				"incomplete" => Incomplete
				"unreadable" => Unreadable
				other => {
					return Err("the report gives a verdict this build does not know: ${other}")
				}
			}
			Ok({ suite, verdict, rows: one.rows, said: one.messages, saved: one.path, goals: report.goals.inventory })
		}
		found => Err("the report holds ${found.len().to_str()} recordings, and a capture is one")
	}
}

## One suite's line under a spec: the verdict, and for a recording it did
## not accept what the suite said and the file that repeats it.
checked_line : Checked -> Str
checked_line = |checked| {
	rows = "${checked.rows.to_str()} rows"
	reasons = Str.join_with(checked.said, "\n").replace_each("\n", "\n    ")
	detail = if (checked.saved.is_empty()) reasons else "${reasons}\n    saved as ${checked.saved}"
	match checked.verdict {
		Accepted => "trace ${checked.suite}: accepted, ${rows}, reached ${checked.goals.count_if(|goal| goal.reached).to_str()} of ${checked.goals.len().to_str()} goals"
		Rejected => "trace ${checked.suite}: REJECTED, ${rows}\n    ${detail}"
		Incomplete => "trace ${checked.suite}: INCOMPLETE, ${rows}\n    ${detail}"
		Unreadable => "trace ${checked.suite}: UNREADABLE, ${rows}\n    ${detail}"
		NotChecked => "trace ${checked.suite}: NOT CHECKED\n    ${reasons}"
	}
}

## Where `test` finds an app's specs unless `--specs` names another folder.
default_spec_dir = "tests/specs"

check_source! = |entry, selection, skip_expects| {
	checked = match roc!(["check", entry], "check") {
		Ok({}) if !skip_expects => roc!(["test", entry], "test")
		other => other
	}
	verify_variant!(selection)?
	checked
}

stage_plans! = |dir, scenarios| {
	if (scenarios.is_empty()) return Ok({})
	plans = Path.utf8(dir)
	Path.create_all!(plans)?
	for scenario in scenarios {
		name = scenario_filename(scenario.path)
		if (!valid_asset_name(name)) return Err(SpecProblem(scenario.path, "Expected a Windows-safe scenario file name"))
		Path.write_bytes!(plans.join("${name}.plan"), spec_encode(scenario))?
	}
	Ok({})
}

record! : RecordOptions => Try({}, _)
record! = |{ path, format, config, target: requested }| {
	scenario = read_scenario!(path)?
	if (scenario.mode != DemoMode) return Err(SpecProblem(path, "Record requires a (demo ...) scenario"))
	own = windows_target!()
	if (own.is_empty()) return Err(RecordRequiresWindows)
	target = if (requested.is_empty()) own else requested
	program = spec_executable!(target, Dev, choose_variant!(config, Bool.False)?)?
	output = run_scenario!(program, scenario, if (format == Gif) "gif" else "png", Bool.False, NotRecorded, Replaying) ? |detail| SpecProblem(path, format_scenario_run_error(detail))
	Stdout.line!("Recorded ${scenario.name} in ${output}.")
}

## Runs a test or demo spec with each program its `process-fixture` forms
## name started for real and each endpoint its `tcp-fixture` forms name
## connected to for real, and writes what each did to its fixture path,
## with the jobs' random bytes and clock readings to its `job-inputs` path.
## Programs and endpoints it does not name stay simulated. Only loopback
## endpoints are recorded unless `--allow-host` names the host. Fixtures are
## written only when the whole spec passes; one the run never used keeps
## its old file.
record_fixtures! : RecordFixturesOptions => Try({}, _)
record_fixtures! = |{ path, config, target: requested, allow_host }| {
	scenario = read_scenario!(path)?
	fixtures = recorded_fixture_paths(scenario)
	if (fixtures.is_empty()) return Err(SpecProblem(path, "record-fixtures needs a (process-fixture ...), (tcp-fixture ...) or (job-inputs ...) in the spec's setup"))
	own = windows_target!()
	if (own.is_empty()) return Err(RecordRequiresWindows)
	target = if (requested.is_empty()) own else requested
	program = spec_executable!(target, Dev, choose_variant!(config, Bool.False)?)?
	output = run_scenario!(program, scenario, "", Bool.False, NotRecorded, Recording(allow_host)) ? |detail| SpecProblem(path, format_scenario_run_error(detail))
	for fixture in fixtures {
		copied = match recorded_fixture_source(output, fixture) {
			Ok(recorded) if Path.is_file!(recorded) ?? Bool.False => {
				destination = Path.utf8(fixture)
				parent = Path.parent(destination) ?? Path.utf8(".")
				Path.create_all!(parent)?
				_ = Path.copy!(recorded, destination)?
				Bool.True
			}
			_ => Bool.False
		}
		if copied {
			Stdout.line!("Recorded ${fixture}")?
		} else {
			Stdout.line!("Not run, kept ${fixture}")?
		}
	}
	Ok({})
}

## The path of a recorded fixture inside a scenario's artifact directory, or
## `NoArtifacts` when the run wrote no artifacts (and removed its directory)
## so we never resolve `fixtures/...` against the working directory.
recorded_fixture_source : Str, Str -> Try(Path.Path, [NoArtifacts])
recorded_fixture_source = |output, fixture|
	if (output.is_empty()) Err(NoArtifacts) else Ok(Path.utf8(output).join("fixtures").join(fixture))

## The fixture paths a spec's `process-fixture`, `tcp-fixture` and
## `job-inputs` forms name.
recorded_fixture_paths : Scenario -> List(Str)
recorded_fixture_paths = |scenario|
	scenario.steps
		.keep_if(|step| ["setup-process-fixture", "setup-tcp-fixture", "setup-job-inputs"].contains(step.op))
		.keep_oks(|step| step.fields.last())

spec_executable! : Str, Optimization, Variant => Try(Path.Path, _)
spec_executable! = |target, optimization, variant| {
	settings = app_metadata!()?
	built = build_with_metadata!(target, settings, ScenarioRunner(optimization), variant)?
	Path.absolute!(Path.utf8("${built.dir}/${built.name}.exe"))
}

read_scenario! : Str => Try(Scenario, _)
read_scenario! = |path| {
	source = Path.read_utf8!(Path.utf8(path))?
	spec_parse(path, source).map_err(|issue| SpecProblem("${path}:${issue.pos.line.to_str()}:${issue.pos.column.to_str()}", issue.message))
}

scenario_filename = |path| path.replace_each("\\", "/").split_on("/").last() ?? ""

ScenarioRunError : [
	PrepareSpecsDirFailed(Str),
	CreateArtifactDirFailed(Str),
	ResolveArtifactDirFailed(Str),
	WritePlanFailed(Str),
	RunFailed({ detail : Str, artifact_note : Str }),
	InspectRecordingFailed(Str),
	MissingRecordingArtifact,
	ScenarioFailed({ status : Str, explanation : Str, artifact_note : Str, directory : Str }),
]

format_scenario_run_error : ScenarioRunError -> Str
format_scenario_run_error = |err| match err {
	PrepareSpecsDirFailed(detail) => "Could not prepare build/specs: ${detail}"
	CreateArtifactDirFailed(detail) => "Could not create an artifact directory: ${detail}"
	ResolveArtifactDirFailed(detail) => "Could not resolve the artifact directory: ${detail}"
	WritePlanFailed(detail) => "Could not write the scenario plan: ${detail}"
	RunFailed({ detail, artifact_note }) => "Could not complete the native run: ${detail}${artifact_note}"
	InspectRecordingFailed(detail) => "Could not inspect the recording: ${detail}"
	MissingRecordingArtifact => "Recording finished without producing the expected artifact"
	ScenarioFailed({ status, explanation, artifact_note, directory: _ }) => "Native scenario failed (${status}): ${explanation}${artifact_note}"
}

## With `capture` `Recorded`, the run records to observatory.db in its
## artifact directory; see docs/observatory.adoc. `Checked` also records
## the host's own steps (trace detail `debug`), which the host's trace
## suites read.
## `record_fixtures` is `Replaying`, or `Recording(hosts)` for
## `record-fixtures`, with the non-loopback hosts it may record.
run_scenario! : Path.Path, Scenario, Str, Bool, [NotRecorded, Recorded, Checked], [Replaying, Recording(Str)] => Try(Str, ScenarioRunError)
run_scenario! = |program, scenario, record_format, failure_screenshot, capture, record_fixtures| {
	(recording, allow_hosts) = match record_fixtures {
		Replaying => ("", "")
		Recording(hosts) => ("1", hosts)
	}
	ensure_dir!("build/specs") ? |issue| PrepareSpecsDirFailed(Str.inspect(issue))
	name = scenario_filename(scenario.path)
	stem = name.drop_suffix(".scm")
	prefix = if (valid_asset_name(stem)) stem else "scenario"
	directory = Env.create_temp_dir_in!(Path.utf8("build/specs"), "${prefix}-") ? |issue| CreateArtifactDirFailed(Str.inspect(issue))
	absolute = Path.absolute!(directory) ? |issue| ResolveArtifactDirFailed(Str.inspect(issue))
	plan = absolute.join("plan.bin")
	Path.write_bytes!(plan, spec_encode(scenario)) ? |issue| WritePlanFailed(Str.inspect(issue))
	base = Cmd.new(program.to_os_str())
		.env("ROC_WINDOWS_SPEC", plan.to_os_str())
		.env("ROC_WINDOWS_SPEC_OUT", absolute.to_os_str())
		.env("ROC_WINDOWS_SPEC_FILE", OsStr.from_str(scenario.path))
		.env("ROC_WINDOWS_SPEC_RECORD", OsStr.from_str(record_format))
		.env("ROC_WINDOWS_SPEC_FAILURE_SCREENSHOT", OsStr.from_str(if (failure_screenshot) "1" else ""))
		.env("ROC_WINDOWS_SPEC_RECORD_FIXTURES", OsStr.from_str(recording))
		.env("ROC_WINDOWS_SPEC_RECORD_ALLOW", OsStr.from_str(allow_hosts))
	# Without `observe`, clear any inherited ROC_HOST_OBSERVE so a test run
	# never records into the default observatory under %LOCALAPPDATA%.
	recorded = match capture {
		Recorded => base.env("ROC_HOST_OBSERVE", absolute.join("observatory.db").to_os_str())
		Checked => base.env("ROC_HOST_OBSERVE", absolute.join("observatory.db").to_os_str()).env("ROC_HOST_OBSERVE_TRACE", OsStr.from_str("debug"))
		NotRecorded => base.env("ROC_HOST_OBSERVE", OsStr.from_str("")).env("ROC_HOST_OBSERVE_DETAIL", OsStr.from_str(""))
	}
	result = recorded
		.stdin(Null)
		.stdout(Capture)
		.stderr(Capture)
		.timeout(Duration.seconds(120))
		.output_limit(MaxBytes(1_000_000))
		.run!()
	Path.delete!(plan) ?? {}
	Path.delete_all!(absolute.join("storage")) ?? {}
	entries = (Path.list!(absolute) ?? []).keep_if(|asset| asset != plan)
	if entries.is_empty() {
		Path.delete_all!(absolute) ?? {}
	}
	artifact_note = if (entries.is_empty()) "" else "\n  Artifacts: ${absolute.display()}"
	outcome = result ? |issue| RunFailed({ detail: Str.inspect(issue), artifact_note })
	stdout = Str.from_utf8_lossy(outcome.stdout_bytes)
	stderr = Str.from_utf8_lossy(outcome.stderr_bytes).trim()
	match (outcome.status, stdout.trim().split_on("\n").last().map_ok(Str.trim)) {
		(Exited(0), Ok("roc-windows-spec 1 done")) => {
			ready = recording_ready!(record_format, absolute) ? |issue| InspectRecordingFailed(Str.inspect(issue))
			if !ready {
				Err(MissingRecordingArtifact)
			} else {
				Ok(if (entries.is_empty()) "" else absolute.display())
			}
		}
		_ => {
			details = [stderr, stdout.trim()].drop_if(Str.is_empty)
			explanation = if details.is_empty() {
				"the app exited without the completion marker for protocol 1"
			} else {
				Str.join_with(details, "\n  ")
			}
			Err(ScenarioFailed({ status: Str.inspect(outcome.status), explanation, artifact_note, directory: if (entries.is_empty()) "" else absolute.display() }))
		}
	}
}

recording_ready! : Str, Path.Path => Try(Bool, _)
recording_ready! = |format, directory| match format {
	"gif" => Path.is_file!(directory.join("demo.gif"))
	"png" => Path.is_file!(directory.join("frame-0000.png"))
	_ => Ok(Bool.True)
}

# S-expression reading follows roc-native-macos's UPL-licensed positional
# reader. The Win32 capabilities and wire plan are defined here.
SpecPos : { line : U64, column : U64 }

SpecIssue : { pos : SpecPos, message : Str }

SpecExpr := [Word(Str, SpecPos), Quoted(Str, SpecPos), Form(List(SpecExpr), SpecPos)]

SpecReader : { bytes : List(U8), at : U64, line : U64, column : U64 }

SpecMode : [TestMode, DemoMode]

SpecStep : { pos : SpecPos, op : Str, fields : List(Str) }

Scenario : { path : Str, mode : SpecMode, name : Str, steps : List(SpecStep) }

spec_parse : Str, Str -> Try(Scenario, SpecIssue)
spec_parse = |path, source| {
	reader = { bytes: source.to_utf8(), at: 0, line: 1, column: 1 }
	if (reader.bytes.len() > 1_000_000) return Err(spec_error(spec_here(reader), "The spec is larger than 1 MB"))
	(expr, rest) = spec_expr(reader, 0)?
	after = spec_trivia(rest)
	if (after.at != after.bytes.len()) return Err(spec_error(spec_here(after), "A spec file holds exactly one form"))
	match expr {
		Form([Word(kind, at), Quoted(name, name_pos), .. as body], _) => {
			mode = match kind {
				"test" => Ok(TestMode)
				"demo" => Ok(DemoMode)
				_ => Err(spec_error(at, "Expected a test or demo form"))
			}?
			if (name.is_empty()) return Err(spec_error(name_pos, "Expected a nonempty scenario name"))
			(setup, steps) = match body {
				[Form([Word("steps", _), .. as forms], _)] => Ok(([], forms))
				[Form([Word("setup", _), .. as settings], _), Form([Word("steps", _), .. as forms], _)] => Ok((settings, forms))
				_ => Err(spec_error(at, "Expected optional (setup ...) followed by (steps ...)"))
			}?
			if (steps.is_empty()) return Err(spec_error(at, "A scenario needs at least one step"))
			var $compiled = []
			for line in setup {
				$compiled = $compiled.append(spec_setup(line)?)
			}
			spec_check_setup($compiled)?
			for line in steps {
				$compiled = $compiled.append(spec_step(line)?)
			}
			match $compiled.find_first(|entry| entry.op == "expect-exit") {
				Ok(exit_step) if ($compiled.last().map_ok(|entry| entry.pos) != Ok(exit_step.pos)) =>
					return Err(spec_error(exit_step.pos, "expect-exit must be the final scenario step"))
				_ => {}
			}
			Ok({ path, mode, name, steps: $compiled })
		}
		_ => Err(spec_error(spec_position(expr), "Expected (test \"name\" (steps ...)) or (demo \"name\" (steps ...))"))
	}
}

spec_error : SpecPos, Str -> SpecIssue
spec_error = |pos, message| { pos, message }

spec_here : SpecReader -> SpecPos
spec_here = |reader| { line: reader.line, column: reader.column }

spec_position : SpecExpr -> SpecPos
spec_position = |expr| match expr {
	Word(_, pos) | Quoted(_, pos) | Form(_, pos) => pos
}

spec_peek : SpecReader -> Try(U8, [OutOfBounds])
spec_peek = |reader| reader.bytes.get(reader.at)

spec_advance : SpecReader -> SpecReader
spec_advance = |reader| match spec_peek(reader) {
	Ok('\n') => { ..reader, at: reader.at + 1, line: reader.line + 1, column: 1 }
	Ok(byte) if byte >= 0x80 and byte < 0xC0 => { ..reader, at: reader.at + 1 }
	_ => { ..reader, at: reader.at + 1, column: reader.column + 1 }
}

spec_space : U8 -> Bool
spec_space = |byte| [' ', '\t', '\r', '\n'].contains(byte)

spec_trivia : SpecReader -> SpecReader
spec_trivia = |start| {
	var $reader = start
	var $comment = Bool.False
	while $reader.at < $reader.bytes.len() {
		byte = spec_peek($reader) ?? 0
		if $comment {
			$comment = byte != '\n'
		} else if byte == ';' {
			$comment = Bool.True
		} else if !spec_space(byte) {
			return $reader
		}
		$reader = spec_advance($reader)
	}
	$reader
}

spec_expr : SpecReader, U64 -> Try((SpecExpr, SpecReader), SpecIssue)
spec_expr = |start, depth| {
	reader = spec_trivia(start)
	at = spec_here(reader)
	if (depth > 64) return Err(spec_error(at, "The spec contains too many nested forms"))
	match spec_peek(reader) {
		Err(_) => Err(spec_error(at, "Unexpected end of file"))
		Ok(')') => Err(spec_error(at, "Unexpected closing parenthesis"))
		Ok(0) => Err(spec_error(at, "NUL is not allowed in a spec"))
		Ok('"') => spec_quoted(reader)
		Ok('(') => {
			var $rest = spec_trivia(spec_advance(reader))
			var $items = []
			while spec_peek($rest) != Ok(')') {
				if ($rest.at >= $rest.bytes.len()) return Err(spec_error(at, "This form is never closed"))
				(item, next) = spec_expr($rest, depth + 1)?
				$items = $items.append(item)
				$rest = spec_trivia(next)
			}
			Ok((Form($items, at), spec_advance($rest)))
		}
		Ok(_) => {
			var $rest = reader
			while $rest.at < $rest.bytes.len() {
				byte = spec_peek($rest) ?? 0
				if spec_space(byte) or ['(', ')', '"', ';', 0].contains(byte) {
					break
				}
				$rest = spec_advance($rest)
			}
			word = Str.from_utf8_lossy(reader.bytes.sublist({ start: reader.at, len: $rest.at - reader.at }))
			Ok((Word(word, at), $rest))
		}
	}
}

spec_quoted : SpecReader -> Try((SpecExpr, SpecReader), SpecIssue)
spec_quoted = |start| {
	at = spec_here(start)
	var $reader = spec_advance(start)
	var $bytes = []
	while $reader.at < $reader.bytes.len() {
		match spec_peek($reader) ?? 0 {
			'"' => return Ok((Quoted(Str.from_utf8_lossy($bytes), at), spec_advance($reader)))
			'\r' | '\n' => return Err(spec_error(spec_here($reader), "Use an escape for a line break inside a string"))
			0 => return Err(spec_error(spec_here($reader), "NUL is not allowed in a spec"))
			'\\' => {
				escape_pos = spec_here($reader)
				$reader = spec_advance($reader)
				decoded = match spec_peek($reader) {
					Ok('n') => '\n'
					Ok('r') => '\r'
					Ok('t') => '\t'
					Ok('"') => '"'
					Ok('\\') => '\\'
					_ => return Err(spec_error(escape_pos, "Unknown string escape"))
				}
				$bytes = $bytes.append(decoded)
			}
			byte => {
				$bytes = $bytes.append(byte)
			}
		}
		$reader = spec_advance($reader)
	}
	Err(spec_error(at, "This string is never closed"))
}

spec_setup : SpecExpr -> Try(SpecStep, SpecIssue)
spec_setup = |expr| {
	at = spec_position(expr)
	(op, fields) = match expr {
		Form([Word("live-effects", _)], _) => Ok(("setup-live-effects", []))
		Form([Word("live-effects", _), Word(scope, _)], _) if ["http", "time", "entropy", "tcp", "cmd"].contains(scope) => Ok(("setup-live-effects", [scope]))
		Form([Word("tcp-fixture", _), Quoted(host, host_pos), port, Quoted(path, path_pos)], _) => {
			if (host.is_empty() or host.contains(" ")) return Err(spec_error(host_pos, "Expected a host name without spaces in quotes"))
			number = spec_number(port, "TCP port", 1, 65535)?
			fixture = spec_fixture_path(path, path_pos)?
			Ok(("setup-tcp-fixture", [host, number, fixture]))
		}
		Form([Word("process-fixture", _), program, Quoted(path, path_pos)], _) => {
			(kind, name) = match program {
				Quoted(text, _) if !text.is_empty() => Ok(("named", text))
				Form([Word("asset", _), Quoted(alias, _)], _) if !alias.is_empty() => Ok(("asset", alias))
				_ => Err(spec_error(spec_position(program), "Expected a program name in quotes or (asset \"alias\")"))
			}?
			fixture = spec_fixture_path(path, path_pos)?
			Ok(("setup-process-fixture", [kind, name, fixture]))
		}
		Form([Word("device-fixture", _), Quoted(path, path_pos)], _) => {
			fixture = spec_fixture_path(path, path_pos)?
			Ok(("setup-device-fixture", [fixture]))
		}
		Form([Word("job-inputs", _), Quoted(path, path_pos)], _) => {
			fixture = spec_fixture_path(path, path_pos)?
			Ok(("setup-job-inputs", [fixture]))
		}
		Form([Word("window-size", _), width, height], _) => {
			w = spec_number(width, "window width", 1, 3840)?
			h = spec_number(height, "window height", 1, 2160)?
			Ok(("setup-window-size", [w, h]))
		}
		Form([Word("initial-time", _), value], _) => {
			time = spec_number(value, "clock time", -9223372036854775808, 9223372036854775807)?
			Ok(("setup-initial-time", [time]))
		}
		Form([Word("regional-fixture", _), Quoted(path, _)], _) => Ok(("setup-regional-fixture", [path]))
		Form([Word("machine-id", _), Quoted(value, _)], _) if !value.is_empty() => Ok(("setup-machine-id", [value]))
		Form([Word("worker-pool", _), value], _) => {
			count = spec_number(value, "worker limit", 1, 32)?
			Ok(("setup-worker-pool", [count]))
		}
		Form([Word(verb, _), Quoted(key, _), Quoted(value, _)], _) if ["local-storage", "session-storage"].contains(verb) =>
			Ok(("setup-${verb}", [key, value]))
		Form([Word("env", _), Quoted(key, key_pos), Quoted(value, _)], _) => {
			if key.is_empty() or key.contains("=") or key.to_utf8().contains(0) {
				return Err(spec_error(key_pos, "Expected a nonempty environment variable name without '=' or NUL"))
			}
			Ok(("setup-env", [key, value]))
		}
		Form([Word("launch-url", _), Quoted(url, url_pos)], _) => {
			if url.is_empty() or url.to_utf8().contains(0) {
				return Err(spec_error(url_pos, "Expected a nonempty launch URL without NUL"))
			}
			Ok(("setup-launch-url", [url]))
		}
		Form([Word("launch-file", _), Quoted(path, path_pos)], _) => {
			if path.is_empty() or path.to_utf8().contains(0) or path.contains("..") {
				return Err(spec_error(path_pos, "Expected a relative fixture path for launch-file"))
			}
			Ok(("setup-launch-file", [path]))
		}
		_ => Err(spec_error(at, "Unknown setup form or invalid arguments"))
	}?
	Ok({ pos: at, op, fields })
}

spec_step : SpecExpr -> Try(SpecStep, SpecIssue)
spec_step = |expr| {
	at = spec_position(expr)
	(op, args) = match expr {
		Form([Word(name, _), .. as arguments], _) => Ok((name, arguments))
		_ => Err(spec_error(at, "Expected a scenario step"))
	}?
	match (op, args) {
		("files", [Form(items, form_pos), .. as rest]) => {
			parts = spec_locator(Form(items, form_pos))?
			fixtures = spec_texts(rest, "Expected a fixture path in quotes")?
			return Ok({ pos: at, op: "files-at", fields: parts.concat(fixtures) })
		}
		("folder", [Form(items, form_pos)]) => {
			parts = spec_locator(Form(items, form_pos))?
			return Ok({ pos: at, op: "folder-at", fields: parts })
		}
		("folder", [Form(items, form_pos), Quoted(dir, dir_pos)]) => {
			parts = spec_locator(Form(items, form_pos))?
			fixture = spec_texts([Quoted(dir, dir_pos)], "Expected a fixture directory in quotes")?
			return Ok({ pos: at, op: "folder-at", fields: parts.concat(fixture) })
		}
		_ => {}
	}
	fields = match (op, args) {
		("click", [locator])
		| ("toggle", [locator])
		| ("press-enter", [locator])
		| ("press-escape", [locator])
		| ("expect-visible", [locator])
		| ("expect-absent", [locator])
		|
			("commit-cell", [locator])
		| ("cancel-cell", [locator]) =>
			spec_locator(locator)
		("fill", [locator, Quoted(value, _)])
		| ("fill-cell", [locator, Quoted(value, _)])
		| ("paste-grid", [locator, Quoted(value, _)])
		| ("expect-text", [locator, Quoted(value, _)])
		| ("select", [locator, Quoted(value, _)])
		| ("expand", [locator, Quoted(value, _)])
		| ("collapse", [locator, Quoted(value, _)])
		| ("expect-selection", [locator, Quoted(value, _)])
		|
			("select-row", [locator, Quoted(value, _)])
		| ("activate-row", [locator, Quoted(value, _)])
		|
			("press-column", [locator, Quoted(value, _)])
		| ("expect-row-selected", [locator, Quoted(value, _)]) =>
			spec_locator(locator).map_ok(|parts| parts.append(value))
		("select-cell-range", [locator, start, Quoted(first, _), finish, Quoted(last, _)]) => {
			parts = spec_locator(locator)?
			low = spec_number(start, "first mounted row number", 1, 1024)?
			high = spec_number(finish, "last mounted row number", 1, 1024)?
			Ok(parts.concat([low, first, high, last]))
		}
		("focus-cell", [locator, row, Quoted(column, _)])
		|
			("begin-cell", [locator, row, Quoted(column, _)])
		|
			("expect-cell-focused", [locator, row, Quoted(column, _)]) => {
			parts = spec_locator(locator)?
			index = spec_number(row, "mounted row number", 1, 1024)?
			Ok(parts.concat([index, column]))
		}
		("expect-cell-text", [locator, row, Quoted(column, _), Quoted(value, _)])
		|
			("expect-cell-feedback", [locator, row, Quoted(column, _), Quoted(value, _)]) => {
			parts = spec_locator(locator)?
			index = spec_number(row, "mounted row number", 1, 1024)?
			Ok(parts.concat([index, column, value]))
		}
		("expect-shader", [locator, Quoted(status, _)]) if ["rendered", "fallback", "error", "pending"].contains(status) =>
			spec_locator(locator).map_ok(|parts| parts.append(status))
		("expect-shader-pixel", [locator, x, y, Quoted(hex, _), tolerance]) => {
			parts = spec_locator(locator)?
			left = spec_number(x, "pixel column", 0, 4095)?
			top = spec_number(y, "pixel row", 0, 4095)?
			delta = spec_number(tolerance, "channel tolerance", 0, 255)?
			Ok(parts.concat([left, top, hex, delta]))
		}
		("expect-canvas-pixel", [locator, x, y, Quoted(hex, _), tolerance]) => {
			parts = spec_locator(locator)?
			left = spec_number(x, "pixel column", 0, 4095)?
			top = spec_number(y, "pixel row", 0, 4095)?
			delta = spec_number(tolerance, "channel tolerance", 0, 255)?
			Ok(parts.concat([left, top, hex, delta]))
		}
		("wheel", [locator, x, y, dx, dy]) => {
			parts = spec_locator(locator)?
			position = spec_permille_pair(x, y)?
			across = spec_number(dx, "horizontal scroll in DIPs", -10000, 10000)?
			down = spec_number(dy, "vertical scroll in DIPs", -10000, 10000)?
			Ok(parts.concat(position).concat([across, down]))
		}
		("ctrl-wheel", [locator, x, y, notches]) => {
			parts = spec_locator(locator)?
			position = spec_permille_pair(x, y)?
			count = spec_number(notches, "wheel notches", -100, 100)?
			Ok(parts.concat(position).append(count))
		}
		("pinch", [locator, x, y, factor]) => {
			parts = spec_locator(locator)?
			position = spec_permille_pair(x, y)?
			scale = spec_scale(factor)?
			Ok(parts.concat(position).append(scale))
		}
		("drag", [locator, x0, y0, x1, y1, steps]) => {
			parts = spec_locator(locator)?
			start = spec_permille_pair(x0, y0)?
			finish = spec_permille_pair(x1, y1)?
			count = spec_number(steps, "drag steps", 1, 1000)?
			Ok(parts.concat(start).concat(finish).append(count))
		}
		("scroll-to-index", [locator, index]) => {
			parts = spec_locator(locator)?
			idx = spec_number(index, "virtual row index", 0, 9007199254740991)?
			Ok(parts.append(idx))
		}
		("expect-window", [locator, start, count, total]) => {
			parts = spec_locator(locator)?
			s = spec_number(start, "window start", 0, 9007199254740991)?
			c = spec_number(count, "window count", 0, 9007199254740991)?
			t = spec_number(total, "window total", 0, 9007199254740991)?
			Ok(parts.concat([s, c, t]))
		}
		("drag-drop", [src_locator, dst_locator, placement]) => {
			src = spec_locator(src_locator)?
			dst = spec_locator(dst_locator)?
			place = match placement {
				Word("before", _) => Ok("before")
				Word("after", _) => Ok("after")
				Word("inside", _) => Ok("inside")
				_ => Err(spec_error(spec_position(placement), "Expected before, after, or inside"))
			}?
			Ok(src.concat(dst).append(place))
		}
		("shift-drag", [locator, x0, y0, x1, y1, steps]) => {
			parts = spec_locator(locator)?
			start = spec_permille_pair(x0, y0)?
			finish = spec_permille_pair(x1, y1)?
			count = spec_number(steps, "shift-drag steps", 1, 1000)?
			Ok(parts.concat(start).concat(finish).append(count))
		}
		("alt-lasso", [locator, .. as coords]) => {
			parts = spec_locator(locator)?
			if coords.len() < 6 or coords.len() % 2 != 0 {
				return Err(spec_error(spec_position(locator), "alt-lasso requires at least 3 permille (x, y) vertex pairs"))
			}
			var $out = parts
			var $i = 0.U64
			while $i < coords.len() {
				x = coords.get($i) ?? locator
				y = coords.get($i + 1) ?? locator
				pair = spec_permille_pair(x, y)?
				$out = $out.concat(pair)
				$i = $i + 2
			}
			Ok($out)
		}
		("click-mark", [locator, Quoted(layer_key, _), mark_id]) => {
			parts = spec_locator(locator)?
			id = spec_number(mark_id, "mark id", 0, 4294967295)?
			Ok(parts.concat([layer_key, id]))
		}
		("expect-mark-count", [locator, Quoted(layer_key, _), count]) => {
			parts = spec_locator(locator)?
			n = spec_number(count, "mark count", 0, 1000000)?
			Ok(parts.concat([layer_key, n]))
		}
		("expect-a11y-label", [locator, Quoted(layer_key, _), mark_id, Quoted(expected, _)]) => {
			parts = spec_locator(locator)?
			id = spec_number(mark_id, "mark id", 0, 4294967295)?
			Ok(parts.concat([layer_key, id, expected]))
		}
		("expect-list-rows", [locator, .. as keys]) => {
			parts = spec_locator(locator)?
			rows = spec_texts(keys, "Expected nonempty row keys in quotes")?
			Ok(parts.concat(rows))
		}
		("set-date", [locator, value]) | ("expect-date", [locator, value]) | ("set-time", [locator, value]) | ("expect-time", [locator, value]) => {
			parts = spec_locator(locator)?
			encoded = spec_civil_value(op.ends_with("date"), value)?
			Ok(parts.append(encoded))
		}
		("expect-status", panes) => {
			var $texts = []
			for pane in panes {
				match pane {
					Quoted(value, _) => {
						$texts = $texts.append(value)
					}
					_ => return Err(spec_error(spec_position(pane), "Expected a status pane's text in quotes"))
				}
			}
			Ok($texts)
		}
		("expect-taskbar-progress", [value]) => spec_progress(value).map_ok(|mode| [mode])
		("expect-progress", [locator, value]) => {
			parts = spec_locator(locator)?
			encoded = spec_progress(value)?
			Ok(parts.append(encoded))
		}
		("expect-sort", [locator, Quoted("", _)]) => spec_locator(locator).map_ok(|parts| parts.append(""))
		("expect-sort", [locator, Quoted(column, _), value]) => {
			parts = spec_locator(locator)?
			sign = match value {
				Word("ascending", _) => Ok("+")
				Word("descending", _) => Ok("-")
				_ => Err(spec_error(spec_position(value), "Expected ascending or descending"))
			}?
			Ok(parts.append("${sign}${column}"))
		}
		("expect-expanded", [locator, Quoted(key, _), value]) => {
			parts = spec_locator(locator)?
			word = match value {
				Word("true", _) | Word("#t", _) => Ok("true")
				Word("false", _) | Word("#f", _) => Ok("false")
				_ => Err(spec_error(spec_position(value), "Expected true or false"))
			}?
			Ok(parts.concat([key, word]))
		}
		("expect-checked", [locator, value]) | ("expect-disabled", [locator, value]) | ("expect-invalid", [locator, value]) => {
			parts = spec_locator(locator)?
			word = match value {
				Word("true", _) | Word("#t", _) => Ok("true")
				Word("false", _) | Word("#f", _) => Ok("false")
				Word("mixed", _) if op == "expect-checked" => Ok("mixed")
				_ => Err(spec_error(spec_position(value), if (op == "expect-checked") "Expected true, false or mixed" else "Expected true or false"))
			}?
			Ok(parts.append(word))
		}
		("drop-files", [locator, .. as files]) => {
			parts = spec_locator(locator)?
			fixtures = spec_texts(files, "Expected a fixture path in quotes")?
			Ok(parts.concat(fixtures))
		}
		("files", _) | ("drop-files-outside", _) => spec_texts(args, "Expected a fixture path in quotes")
		("folder", []) | ("folder", [Quoted(_, _)]) => spec_texts(args, "Expected a fixture directory in quotes")
		("save-file-at", [Quoted(path, path_pos)]) => {
			if path.is_empty() or path.to_utf8().contains(0) {
				return Err(spec_error(path_pos, "Expected a nonempty save destination path without NUL"))
			}
			Ok([path])
		}
		("cancel-save-file", []) => Ok([])
		("await-work", []) | ("clipboard-busy", []) | ("expect-exit", []) => Ok([])
		("pointer-down", [locator, x, y]) => {
			parts = spec_locator(locator)?
			position = spec_pointer_pair(x, y)?
			Ok(parts.concat(position))
		}
		("pointer-move", [locator, ..]) | ("pointer-up", [locator, ..]) => {
			parts = spec_locator(locator)?
			moves = args.drop_first(1)
			if (moves.is_empty()) return Err(spec_error(at, "Expected one or more pointer positions"))
			samples = spec_pointer_points(moves, [])?
			is_one = match samples {
				["outside"] => Bool.True
				[x, y] => x != "outside" and y != "outside"
				_ => Bool.False
			}
			if op == "pointer-up" and !is_one {
				return Err(spec_error(at, "pointer-up takes one position or outside"))
			}
			Ok(parts.concat(samples))
		}
		("pointer-cancel", [locator]) => spec_locator(locator)
		("key-press", [locator, Quoted(key, key_at)]) => {
			if (!spec_key_name(key)) return Err(spec_error(key_at, "Expected a named key such as \"ArrowLeft\", \"Enter\" or \"Ctrl+ArrowUp\""))
			spec_locator(locator).map_ok(|parts| parts.append(key))
		}
		("set-slider", [locator, value]) | ("expect-slider", [locator, value]) => {
			parts = spec_locator(locator)?
			position = spec_number(value, "slider position", -2147483648, 2147483647)?
			Ok(parts.append(position))
		}
		("set-range", [locator, low, high]) | ("expect-range", [locator, low, high]) => {
			parts = spec_locator(locator)?
			low_val = spec_number(low, "range low", -2147483648, 2147483647)?
			high_val = spec_number(high, "range high", -2147483648, 2147483647)?
			Ok(parts.append(low_val).append(high_val))
		}
		("close-window", [locator]) => spec_native_surface(locator, "window")
		("resize-window", [width, height]) => {
			w = spec_number(width, "window width in DIPs", 1, 16384)?
			h = spec_number(height, "window height in DIPs", 1, 16384)?
			Ok([w, h])
		}
		("move-window", [x, y]) => {
			px = spec_number(x, "window x in pixels", -32768, 32767)?
			py = spec_number(y, "window y in pixels", -32768, 32767)?
			Ok([px, py])
		}
		("set-window-mode", [Word(mode, _)]) if ["normal", "maximized", "minimized", "fullscreen"].contains(mode) =>
			Ok([mode])
		("tray-click", []) | ("tray-double-click", []) | ("tray-middle-click", []) | ("tray-context-menu", []) | ("tray-restart-explorer", []) | ("expect-window-hidden", []) | ("expect-window-visible", []) =>
			Ok([])
		("expect-tray-tooltip", [Quoted(text, _)]) => Ok([text])
		("expect-toast", [Quoted(title_sub, _)]) => Ok(["", title_sub])
		("expect-toast", [Quoted(tag, _), Quoted(title_sub, _)]) => Ok([tag, title_sub])
		("expect-toast-count", [count]) =>
			spec_number(count, "expected toast count", 0, 4294967295).map_ok(|n| [n])
		("activate-toast", [Quoted(tag, _)]) if !tag.is_empty() => Ok([tag, ""])
		("activate-toast", [Quoted(tag, _), Quoted(action_id, _)]) if !tag.is_empty() => Ok([tag, action_id])
		("dismiss-toast", [Quoted(tag, _)]) if !tag.is_empty() => Ok([tag, "user-canceled"])
		("dismiss-toast", [Quoted(tag, _), Word(reason, _)]) if !tag.is_empty() and ["user-canceled", "application-hidden", "timed-out"].contains(reason) =>
			Ok([tag, reason])
		("set-notification-status", [Word(status, _)]) if ["enabled", "disabled-for-app", "disabled-for-user", "disabled-by-policy", "unavailable"].contains(status) =>
			Ok([status])
		("stub-print", [Word("ok", _)]) => Ok(["ok", "1", ""])
		("stub-print", [Word("ok", _), copies]) => {
			c = spec_number(copies, "print copies", 1, 999)?
			Ok(["ok", c, ""])
		}
		("stub-print", [Word("ok", _), copies, Quoted(range, _)]) => {
			c = spec_number(copies, "print copies", 1, 999)?
			Ok(["ok", c, range])
		}
		("stub-print", [Word(kind, _)]) if ["cancelled", "unavailable"].contains(kind) => Ok([kind])
		("stub-print", [Word("spool-failed", _), code]) => {
			n = spec_number(code, "spool error code", 0, 4294967295)?
			Ok(["spool-failed", n])
		}
		("expect-printed", [Quoted(doc_name, _), pages]) => {
			p = spec_number(pages, "expected printed pages", 0, 4294967295)?
			Ok([doc_name, p, ""])
		}
		("expect-printed", [Quoted(doc_name, _), pages, copies]) => {
			p = spec_number(pages, "expected printed pages", 0, 4294967295)?
			c = spec_number(copies, "expected printed copies", 1, 4294967295)?
			Ok([doc_name, p, c])
		}
		("expect-print-pixel", [page, x, y, Quoted(hex, hex_pos)]) => {
			p = spec_number(page, "1-based page number", 1, 256)?
			px = spec_number(x, "pixel x", 0, 65535)?
			py = spec_number(y, "pixel y", 0, 65535)?
			if !hex.starts_with("#") or (hex.to_utf8().len() != 7 and hex.to_utf8().len() != 9) {
				return Err(spec_error(hex_pos, "Expected #RRGGBB or #RRGGBBAA color hex"))
			}
			Ok([p, px, py, hex])
		}
		("second-instance", []) => Ok([])
		("second-instance", [.. as si_args]) => {
			var $out = []
			for item in si_args {
				match item {
					Quoted(text, item_pos) => {
						if text.is_empty() or text.to_utf8().contains(0) {
							return Err(spec_error(item_pos, "Expected a nonempty launch argument without NUL"))
						}
						$out = $out.append(text)
					}
					_ => return Err(spec_error(at, "Expected quoted launch arguments for second-instance"))
				}
			}
			Ok($out)
		}
		("dismiss", [locator]) => spec_native_surface(locator, "dialog")
		("device-change", [Word(kind, _), Quoted(path, _), Word(action, _)]) if ["hid", "serial"].contains(kind) and ["arrived", "removed"].contains(action) => Ok([kind, path, action])
		("set-clipboard-text", [Quoted(value, _)]) => Ok([value])
		("set-clipboard-image", [Quoted(path, pos)]) =>
			spec_texts([Quoted(path, pos)], "Expected an image fixture path in quotes")
		("expect-clipboard", [count, Quoted(value, _)]) =>
			spec_number(count, "clipboard writes", 0, 4294967295).map_ok(|number| [number, value])
		("screenshot", [Quoted(name, pos)]) => spec_screenshot_name(name, pos).map_ok(|stem| [stem])
		("screenshot", [locator, Quoted(name, pos)]) => {
			surface = spec_native_surface(locator, "")?
			stem = spec_screenshot_name(name, pos)?
			Ok(surface.append(stem))
		}
		("wait", [value]) => spec_number(value, "wait in milliseconds", 0, 30000).map_ok(|number| [number])
		("run-effect", [value]) | ("expect-cancelled", [value]) =>
			spec_number(value, "effect number", 1, 4294967295).map_ok(|number| [number])
		("tick-interval", [value]) | ("fire-timer", [value]) =>
			spec_number(value, "period in milliseconds", 1, 4294967295).map_ok(|number| [number])
		("tick-interval", [value, Word("coalesced", _)]) =>
			spec_number(value, "period in milliseconds", 1, 4294967295).map_ok(|number| [number, "coalesced"])
		("set-wall-time", [value]) =>
			spec_number(value, "wall clock time", -9223372036854775808, 9223372036854775807).map_ok(|number| [number])
		("random-bytes", [value, Quoted(path, _)]) =>
			spec_number(value, "random request number", 1, 4294967295).map_ok(|number| [number, path])
		("fail-random", [value, Word(reason, _)]) if ["unavailable", "refused", "failed"].contains(reason) =>
			spec_number(value, "random request number", 1, 4294967295).map_ok(|number| [number, reason])
		("expect-random-cancelled", [value]) =>
			spec_number(value, "random request number", 1, 4294967295).map_ok(|number| [number])
		("step-shader-clock", [value]) =>
			spec_number(value, "shader step in milliseconds", 0, 4294967295).map_ok(|number| [number])
		("advance-time", [value]) =>
			spec_number(value, "milliseconds to advance", 0, 9223372036854775807).map_ok(|number| [number])
		("expect-pending-effects", [value]) =>
			spec_number(value, "expected count", 0, 4294967295).map_ok(|number| [number])
		("expect-interval", [period, count]) => {
			ms = spec_number(period, "interval in milliseconds", 1, 4294967295)?
			n = spec_number(count, "expected count", 0, 4294967295)?
			Ok([ms, n])
		}
		("stub-http", [Quoted(_, _), .. as options]) =>
			spec_stub(options, { url: "", status: "200", body: "", headers: [] })
		("fail-http", [Quoted(_, _), .. as options]) => spec_failure(options, { kind: "network", detail: "" })
		("expect-request", [number, _, ..]) => {
			index = spec_number(number, "effect number", 1, 4294967295)?
			pairs = spec_request_fields(args.drop_first(1), [])?
			Ok([index, (pairs.len() // 2).to_str()].concat(pairs))
		}
		("expect-work", [_, ..]) => spec_work(args, [])
		_ => Err(spec_error(at, "Unknown or malformed step ${op}"))
	}?
	Ok({ pos: at, op, fields })
}

spec_number : SpecExpr, Str, I64, I64 -> Try(Str, SpecIssue)
spec_number = |expr, what, lo, hi| spec_integer(expr, what, lo, hi).map_ok(I64.to_str)

spec_integer : SpecExpr, Str, I64, I64 -> Try(I64, SpecIssue)
spec_integer = |expr, what, lo, hi| {
	bad = spec_error(spec_position(expr), "Expected ${what} from ${lo.to_str()} through ${hi.to_str()}")
	match expr {
		Word(word, _) => {
			number = I64.from_str(word) ? |_| bad
			if (number >= lo and number <= hi) Ok(number) else Err(bad)
		}
		_ => Err(bad)
	}
}

spec_civil_value : Bool, SpecExpr -> Try(Str, SpecIssue)
spec_civil_value = |date, expr| {
	at = spec_position(expr)
	match (date, expr) {
		(Bool.True, Word("no-date", _)) | (Bool.False, Word("no-time", _)) => Ok("")
		(Bool.True, Form([Word("date", _), y, m, d], _)) => {
			year = spec_integer(y, "date year", 1753, 9999)?
			month = spec_integer(m, "date month", 1, 12)?
			day = spec_integer(d, "date day", 1, 31)?
			leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
			limit = match month {
				2 => if (leap) 29 else 28
				4 | 6 | 9 | 11 => 30
				_ => 31
			}
			if day > limit {
				Err(spec_error(spec_position(d), "Invalid Gregorian calendar date"))
			} else {
				Ok("${year.to_str()}-${spec_two_digits(month)}-${spec_two_digits(day)}")
			}
		}
		(Bool.False, Form([Word("time", _), h, m], _)) => {
			hour = spec_integer(h, "clock hour", 0, 23)?
			minute = spec_integer(m, "clock minute", 0, 59)?
			Ok("${spec_two_digits(hour)}:${spec_two_digits(minute)}")
		}
		(Bool.True, _) => Err(spec_error(at, "Expected (date YEAR MONTH DAY) or no-date"))
		(Bool.False, _) => Err(spec_error(at, "Expected (time HOUR MINUTE) or no-time"))
	}
}

spec_two_digits : I64 -> Str
spec_two_digits = |value| if (value < 10) "0${value.to_str()}" else value.to_str()

spec_pointer_pair : SpecExpr, SpecExpr -> Try(List(Str), SpecIssue)
spec_pointer_pair = |x, y| {
	sample_x = spec_number(x, "pointer x", 0, 10000)?
	sample_y = spec_number(y, "pointer y", 0, 10000)?
	Ok([sample_x, sample_y])
}

## A position along a primitive's box in permille, for the canvas gestures.
spec_permille_pair : SpecExpr, SpecExpr -> Try(List(Str), SpecIssue)
spec_permille_pair = |x, y| {
	across = spec_number(x, "x in permille", 0, 1000)?
	down = spec_number(y, "y in permille", 0, 1000)?
	Ok([across, down])
}

## A pinch's scale factor, kept as written for the host to parse.
spec_scale : SpecExpr -> Try(Str, SpecIssue)
spec_scale = |expr| {
	bad = spec_error(spec_position(expr), "Expected a pinch scale factor from 0.05 through 20")
	match expr {
		Word(word, _) => {
			scale = F64.from_str(word) ? |_| bad
			if (scale >= 0.05 and scale <= 20.0) Ok(word) else Err(bad)
		}
		_ => Err(bad)
	}
}

spec_pointer_points : List(SpecExpr), List(Str) -> Try(List(Str), SpecIssue)
spec_pointer_points = |parts, collected| match parts {
	[] => Ok(collected)
	[Word("outside", _), .. as rest] => spec_pointer_points(rest, collected.append("outside"))
	[x, y, .. as rest] => {
		position = spec_pointer_pair(x, y)?
		spec_pointer_points(rest, collected.concat(position))
	}
	[part] => Err(spec_error(spec_position(part), "Expected x and y coordinates, or outside"))
}

spec_progress : SpecExpr -> Try(Str, SpecIssue)
spec_progress = |expr|
	match expr {
		Word(mode, _) if mode == "idle" or mode == "indeterminate" => Ok(mode)
		Form([Word("determinate", _), Word(done_count, _), Word(total_count, _)], at) => {
			bad = spec_error(at, "Expected unsigned 64-bit progress counts")
			completed = U64.from_str(done_count) ? |_| bad
			total = U64.from_str(total_count) ? |_| bad
			Ok("${completed.to_str()}/${total.to_str()}")
		}
		_ => Err(spec_error(spec_position(expr), "Expected idle, indeterminate, or (determinate COMPLETED TOTAL)"))
	}

spec_texts : List(SpecExpr), Str -> Try(List(Str), SpecIssue)
spec_texts = |nodes, problem| {
	var $fields = []
	for node in nodes {
		match node {
			Quoted(value, _) if !value.is_empty() => {
				$fields = $fields.append(value)
			}
			_ => return Err(spec_error(spec_position(node), problem))
		}
	}
	Ok($fields)
}

## A `key-press` key: a navigation or activation key, or `+`, `-` or `0`,
## after any `Ctrl+`, `Shift+` and `Alt+` prefixes.
spec_key_name : Str -> Bool
spec_key_name = |key| {
	keys = ["ArrowLeft", "ArrowRight", "ArrowUp", "ArrowDown", "Home", "End", "PageUp", "PageDown", "Enter", "Space", "Escape", "F6", "+", "-", "0"]
	if keys.contains(key) {
		Bool.True
	} else {
		match ["Ctrl+", "Shift+", "Alt+"].find_first(|prefix| key.starts_with(prefix) and key != prefix) {
			Ok(prefix) => spec_key_name(key.drop_prefix(prefix))
			Err(_) => Bool.False
		}
	}
}

spec_locator : SpecExpr -> Try(List(Str), SpecIssue)
spec_locator = |expr| {
	parts = spec_locator_parts(expr)?
	remaining = spec_control_parts(parts)
	# Only selector-kind positions can name a surface. Labels can be any text.
	var $at = 0
	for piece in remaining {
		if $at % 2 == 0 and spec_is_surface(piece) {
			return Err(spec_error(spec_position(expr), "A window or dialog scope must precede control locators"))
		}
		$at = $at + 1
	}
	Ok([(parts.len() // 2).to_str()].concat(parts))
}

spec_control_parts : List(Str) -> List(Str)
spec_control_parts = |parts| {
	after_window = match parts {
		["window", _, .. as rest] => rest
		_ => parts
	}
	match after_window {
		["dialog", _, .. as rest] => rest
		_ => after_window
	}
}

spec_is_surface : Str -> Bool
spec_is_surface = |kind| kind == "window" or kind == "dialog"

spec_native_surface : SpecExpr, Str -> Try(List(Str), SpecIssue)
spec_native_surface = |expr, expected| {
	parts = spec_locator(expr)?
	kinds = parts.drop_first(1)
	last_kind = kinds.get(kinds.len() - 2) ?? ""
	if spec_is_surface(last_kind) and (expected.is_empty() or last_kind == expected) and spec_control_parts(kinds).is_empty() {
		Ok(parts)
	} else {
		Err(spec_error(spec_position(expr), if (expected.is_empty()) "Expected a window or dialog locator" else "Expected a ${expected} locator"))
	}
}

# A fixture path is relative to the app and stays inside it, as the host
# requires when it reads the file.
spec_fixture_path : Str, SpecPos -> Try(Str, SpecIssue)
spec_fixture_path = |path, pos| {
	parts = path.replace_each("\\", "/").split_on("/")
	absolute = path.starts_with("/") or path.starts_with("\\") or path.contains(":")
	if path.is_empty() or absolute or parts.any(|part| part == "..") {
		Err(spec_error(pos, "Expected a fixture path relative to the app, in quotes"))
	} else {
		Ok(path)
	}
}

# Normalized relative fixture path for collision checks: Windows treats
# separators and ASCII case as equivalent, and `./` is a no-op prefix.
normalized_fixture_path : Str -> Str
normalized_fixture_path = |path| Str.join_with(components(path).map(ascii_lower), "/")

# Setup forms that only make sense once per target, or not beside each
# other: a target is scripted once, each fixture file belongs to one
# target, and a live effect has no fixtures.
spec_check_setup : List(SpecStep) -> Try({}, SpecIssue)
spec_check_setup = |setup| {
	live = setup.keep_if(|step| step.op == "setup-live-effects").fold([], |scopes, step| scopes.concat(step.fields))
	var $seen = []
	var $paths = []
	var $env_names = []
	for step in setup {
		if step.op == "setup-env" {
			name = ascii_lower(step.fields.first() ?? "")
			if $env_names.contains(name) {
				return Err(spec_error(step.pos, "This environment variable is already set in this setup"))
			}
			$env_names = $env_names.append(name)
		}
		(effect, target, path) = match step.op {
			"setup-tcp-fixture" => ("tcp", step.fields.take_first(2), step.fields.last() ?? "")
			"setup-process-fixture" => ("cmd", step.fields.take_first(2), step.fields.last() ?? "")
			"setup-job-inputs" => ("job-inputs", [], step.fields.last() ?? "")
			_ => ("", [], "")
		}
		key = [effect].concat(target)
		if !effect.is_empty() {
			if ($seen.contains(key)) return Err(spec_error(step.pos, "This target already has a fixture in this setup"))
			normalized = normalized_fixture_path(path)
			if ($paths.contains(normalized)) return Err(spec_error(step.pos, "Another fixture in this setup already uses this path"))
			if (live.contains(effect)) return Err(spec_error(step.pos, "A spec with (live-effects ${effect}) uses the real effect, so it cannot also script a fixture for it"))
			$seen = $seen.append(key)
			$paths = $paths.append(normalized)
		}
	}
	Ok({})
}

spec_screenshot_name : Str, SpecPos -> Try(Str, SpecIssue)
spec_screenshot_name = |name, pos|
	if (valid_asset_name(name)) Ok(name) else Err(spec_error(pos, "Expected a Windows-safe screenshot name"))

spec_locator_parts : SpecExpr -> Try(List(Str), SpecIssue)
spec_locator_parts = |expr| {
	kinds = ["button", "checkbox", "toggle-switch", "text-field", "text-area", "search-box", "text", "file-button", "folder-button", "file-drop-target", "image", "test-id", "combo-box", "list-box", "radio-group", "list-view", "date-picker", "time-picker", "date-field", "time-field", "data-grid", "tabs", "progress-bar", "progress-ring", "toolbar", "toolbar-button", "tree-view", "slider", "range-slider", "shader-view"]
	match expr {
		Form([Word("within", _), outer, inner], _) => {
			left = spec_locator_parts(outer)?
			right = spec_locator_parts(inner)?
			Ok(left.concat(right))
		}
		Form([Word(kind, _), Quoted(title, _)], _) if spec_is_surface(kind) and !title.is_empty() => Ok([kind, title])
		Form([Word(kind, _), Quoted(label, _)], _) if kinds.contains(kind) and (kind != "test-id" or !label.is_empty()) => Ok([kind, label])
		Form([Word(kind, _)], _) if kinds.contains(kind) and kind != "test-id" => Ok([kind, ""])
		_ => Err(spec_error(spec_position(expr), "Expected a control locator, optionally scoped with within"))
	}
}

spec_stub : List(SpecExpr), { url : Str, status : Str, body : Str, headers : List(Str) } -> Try(List(Str), SpecIssue)
spec_stub = |options, state| match options {
	[] => Ok([state.url, state.status, state.body, (state.headers.len() // 2).to_str()].concat(state.headers))
	[Word(":url", _), Quoted(url, _), .. as rest] => spec_stub(rest, { ..state, url })
	[Word(":status", _), status, .. as rest] => {
		code = spec_number(status, "HTTP status", 100, 999)?
		spec_stub(rest, { ..state, status: code })
	}
	[Word(":body", _), Quoted(body, _), .. as rest] => spec_stub(rest, { ..state, body })
	[Word(":headers", _), Form(values, _), .. as rest] => {
		var $headers = []
		for value in values {
			match value {
				Form([Quoted(name, _), Quoted(text, _)], _) if !name.is_empty() => {
					$headers = $headers.concat([name, text])
				}
				_ => return Err(spec_error(spec_position(value), "Expected a (name value) header pair in quotes"))
			}
		}
		spec_stub(rest, { ..state, headers: $headers })
	}
	[first, ..] => Err(spec_error(spec_position(first), "Use :url, :status, :body or :headers with a value"))
}

spec_failure : List(SpecExpr), { kind : Str, detail : Str } -> Try(List(Str), SpecIssue)
spec_failure = |options, state| match options {
	[] => Ok([state.kind, state.detail])
	[Word(":kind", _), Word(kind, _), .. as rest] if ["network", "timeout"].contains(kind) =>
		spec_failure(rest, { ..state, kind })
	[Word(":detail", _), Quoted(detail, _), .. as rest] => spec_failure(rest, { ..state, detail })
	[first, ..] => Err(spec_error(spec_position(first), "Use :kind network or :kind timeout and optionally :detail"))
}

spec_request_fields : List(SpecExpr), List(Str) -> Try(List(Str), SpecIssue)
spec_request_fields = |options, fields| match options {
	[] => Ok(fields)
	[Word(":timeout", _), value, .. as rest] => {
		timeout = spec_number(value, "request timeout", 0, 4294967295)?
		spec_request_fields(rest, fields.concat(["timeout", timeout]))
	}
	[Word(key, _), Quoted(value, _), .. as rest] if [":method", ":url", ":body"].contains(key) =>
		spec_request_fields(rest, fields.concat([key.drop_prefix(":"), value]))
	[first, ..] => Err(spec_error(spec_position(first), "Use :method, :url, :body or :timeout with a value"))
}

# Each (counter bound limit) becomes three fields. The host owns the counter
# names, so a new counter needs no CLI change.
spec_work : List(SpecExpr), List(Str) -> Try(List(Str), SpecIssue)
spec_work = |budgets, fields| match budgets {
	[] => Ok(fields)
	[Form([Word(counter, _), Word(bound, _), limit], _), .. as rest] if ["<=", "=", ">="].contains(bound) => {
		count = spec_number(limit, "work count", 0, 4294967295)?
		spec_work(rest, fields.concat([counter, bound, count]))
	}
	[first, ..] => Err(spec_error(spec_position(first), "Expected (counter <= N), (counter = N) or (counter >= N)"))
}

# The CLI and native host exchange a versioned UTF-8 plan, in a file so
# neither the size nor the quoting of Windows environment variables limits
# scenarios. A step carries its source line, column, operation and arguments.
spec_encode : Scenario -> List(U8)
spec_encode = |scenario| {
	mode = if (scenario.mode == TestMode) "test" else "demo"
	fields = scenario.steps.fold(
		["roc-windows-spec 1", mode, scenario.name],
		|out, step| {
			out.concat([step.pos.line.to_str(), step.pos.column.to_str(), (step.fields.len() + 1).to_str(), step.op]).concat(step.fields)
		},
	)
	fields.fold([], |bytes, field| bytes.concat(field.to_utf8()).append(0))
}

compare_name_text = |left, right| compare_name(left.to_utf8(), right.to_utf8())

fuzz! : Bool => Try({}, _)
fuzz! = |check| {
	target = "tests/fuzz/main.roc"
	if !Path.is_file!(Path.utf8(target))? {
		return Err(MissingFuzz)
	}
	system = System.target!()
	match (system.os(), system.arch()) {
		(MacOS(_), Arm64) | (Linux(_), X64) => {}
		_ => return Err(FuzzHost)
	}
	ensure_dir!("build")?
	variant = choose_variant!("", Bool.False)?
	stage = Env.create_temp_dir_in!(Path.utf8("build"), ".windows-")?.display()
	built = match select_variant!(variant, stage) {
		Ok(selection) => {
			compiled = roc!(["build", "--fuzz", target, "--output=build/fuzz"], "build the roc-fuzz suite")
			match verify_variant!(selection) {
				Ok({}) => compiled
				Err(problem) => Err(problem)
			}
		}
		Err(problem) => Err(problem)
	}
	Path.delete_all!(Path.utf8(stage)) ?? {}
	built?
	program = Path.absolute!(Path.utf8("build/fuzz"))?.to_os_str()
	listed = Cmd.new(program).args([OsStr.from_str("--list-targets")]).capture!()?
	for name in listed.split_on("\n").map(Str.trim).drop_if(Str.is_empty) {
		operation = if (check) ["check"] else ["run", "--time=10"]
		args = ["--target=${name}"].concat(operation).map(OsStr.from_str)
		outcome = Cmd.new(program).args(args).inherit_stdio().run!()?
		check_exit(outcome.status, "fuzz target ${name}")?
	}
	Ok({})
}

build! : BuildOptions => Try({ dir : Str, name : Str, target : Str, variant : Variant }, _)
build! = |{ config, target, optimization }| {
	settings = app_metadata!()?
	variant = choose_variant!(config, Bool.False)?
	build_with_metadata!(target, settings, Shipping(optimization), variant)
}

build_with_metadata! = |requested, settings, profile, variant| {
	own = windows_target!()
	target = if (!requested.is_empty()) requested else if (own.is_empty()) "x64mingw" else own
	parent = match profile {
		ScenarioRunner(_) => "build/spec-executables"
		Shipping(_) | Development => "build"
	}
	build_in!(target, settings, profile, variant, parent)
}

build_in! = |target, settings, profile, variant, parent| {
	entry = entry!()?
	dir = "${parent}/${target}"
	name = app_name(Env.cwd!()?.display())
	ensure_dir!(parent)?
	stage = Env.create_temp_dir_in!(Path.utf8(parent), ".windows-")?.display()
	outcome = stage_build!(entry, name, target, stage, dir, settings, profile, variant)
	match outcome {
		Err(BuildRecovery(_)) => {}
		_ => Path.delete_all!(Path.utf8(stage)) ?? {}
	}
	outcome?
	Stdout.line!("Built ${dir}/${name}.exe${variant_note(variant)}")?
	Ok({ dir, name, target, variant })
}

# Roc 0.1.0 crashes in lambda_solve with the default speed flags even
# when building Counter. Keep LLVM speed optimizations and use the same
# lowering as the size profile until the compiler can specialize this app.
compiler_flags : BuildProfile -> List(Str)
compiler_flags = |profile| match profile {
	Shipping(Speed) | ScenarioRunner(Speed) => ["--opt=speed", "--specialize=no"]
	Shipping(Size) | ScenarioRunner(Size) => ["--opt=size"]
	Shipping(Dev) | ScenarioRunner(Dev) | Development => ["--opt=dev"]
}

## A speed scenario uses the same lowering as a shipping executable.
expect {
	flags = compiler_flags(Shipping(Speed))
	flags == ["--opt=speed", "--specialize=no"] and flags == compiler_flags(ScenarioRunner(Speed))
}

## Size and development builds keep their compiler defaults.
expect compiler_flags(Shipping(Size)) == ["--opt=size"] and compiler_flags(Development) == ["--opt=dev"]

stage_build! : Str, Str, Str, Str, Str, AppMetadata, BuildProfile, Variant => Try({}, _)
stage_build! = |entry, name, target, stage, dir, settings, profile, variant| {
	fresh = "${stage}/candidate"
	backup = "${stage}/previous"
	ensure_dir!(fresh)?
	catalog = asset_catalog!()?
	assets = collect_assets!("assets", catalog)?
	copy_assets!(assets, fresh)?
	icon_resources = match settings.icon {
		Err(Missing) => []
		Ok(asset) => icon_resource_types(read_icon!(fresh, catalog.get(asset) ?? asset)?)
	}
	program = "${fresh}/${name}.exe"
	# The variant is copied after the assets, just before Roc reads it, and
	# checked again afterwards: another build in this folder may have
	# replaced config/selected/ while Roc was reading it.
	selection = select_variant!(variant, stage)?
	compiled = roc!(["build", entry, "--target=${target}"].concat(compiler_flags(profile)).append("--output=${program}"), "build")
	verify_variant!(selection)?
	compiled?
	image = Path.utf8(program)
	if !Path.is_file!(image)? {
		return Err(MissingExecutable(program))
	}
	linked = gui_executable(Path.read_bytes!(image)?, target)?
	binary = match profile {
		Shipping(_) => strip_link_metadata(linked) ? |detail| BadExecutable(format_pe_strip_error(detail))
		_ => linked
	}
	app_resources = match settings.display_name {
		Err(Missing) => icon_resources
		Ok(title) => icon_resources.append(display_name_resource(title))
	}
	asset_resources = if (catalog.keys().is_empty()) app_resources else app_resources.append(asset_catalog_resource(catalog))
	resources = match profile {
		ScenarioRunner(_) => asset_resources.append(execution_resource("roc-windows-scenario-1"))
		Development => asset_resources.append(execution_resource("roc-windows-development-1"))
		Shipping(_) => asset_resources
	}
	updated = if resources.is_empty() {
		binary
	} else {
		pe_with_resources(binary, resources) ? |detail| BadExecutable(format_pe_resource_error(detail))
	}
	Path.write_bytes!(image, updated)?
	for notice in ["LICENSE", "THIRD_PARTY_LICENSES.md"] {
		path = Path.utf8(notice)
		if Path.exists!(path)? {
			if (!Path.is_file!(path)?) return Err(InvalidAsset(notice))
			Path.copy!(path, Path.utf8("${fresh}/${notice}"))?
		}
	}
	if Path.exists!(Path.utf8(dir))? {
		if !Path.is_dir!(Path.utf8(dir))? {
			return Err(ExpectedDirectory(dir))
		}
		Path.rename!(Path.utf8(dir), Path.utf8(backup))?
		match Path.rename!(Path.utf8(fresh), Path.utf8(dir)) {
			Ok({}) => Ok({})
			Err(problem) => {
				match Path.rename!(Path.utf8(backup), Path.utf8(dir)) {
					Ok({}) => Err(problem)
					Err(_) => Err(BuildRecovery(backup))
				}
			}
		}
	} else {
		Path.rename!(Path.utf8(fresh), Path.utf8(dir))
	}
}

## Roc currently links Windows executables with the console subsystem.
## Mark the completed PE32+ application as GUI before handing it to users.
## The loader starts the same entry point and no console is opened.
## https://learn.microsoft.com/en-us/windows/win32/debug/pe-format
gui_executable : List(U8), Str -> Try(List(U8), [BadExecutable(Str)])
gui_executable = |bytes, target| {
	bad = |reason| Err(BadExecutable(reason))
	pe = little_endian(bytes, 0x3c, 4)
	if bytes.take_first(2) != "MZ".to_utf8() or pe < 64 or bytes.len() < pe + 24 or bytes.sublist({ start: pe, len: 4 }) != [80, 69, 0, 0] {
		return bad("missing PE header")
	}
	machine = if (target == "arm64mingw") 0xaa64 else 0x8664
	if little_endian(bytes, pe + 4, 2) != machine {
		return bad("unexpected architecture")
	}
	characteristics = little_endian(bytes, pe + 22, 2)
	if characteristics.bitwise_and(0x2002) != 2 {
		return bad("expected an executable image")
	}
	header = pe + 24
	size = little_endian(bytes, pe + 20, 2)
	if size < 112 or bytes.len() < header + size or little_endian(bytes, header, 2) != 0x20b {
		return bad("invalid PE32+ optional header")
	}
	subsystem = little_endian(bytes, header + 68, 2)
	if subsystem == 2 {
		return Ok(bytes)
	}
	if subsystem != 3 {
		return bad("unsupported Windows subsystem")
	}
	if little_endian(bytes, header + 108, 4) >= 5 {
		if size < 152 {
			return bad("truncated data directories")
		}
		if little_endian(bytes, header + 144, 8) != 0 {
			return bad("refusing to modify a signed image")
		}
	}
	# The checksum is optional for ordinary applications. Clear it when
	# changing the subsystem so it doesn't retain a stale value.
	Ok(bytes.take_first(header + 64).concat([0, 0, 0, 0, 2, 0]).concat(bytes.drop_first(header + 70)))
}

little_endian : List(U8), U64, U64 -> U64
little_endian = |bytes, start, len|
	bytes.sublist({ start, len }).fold({ number: 0, shift: 0 }, |acc, byte| { number: acc.number + byte.to_u64().shl_wrap(acc.shift), shift: acc.shift + 8 }).number

PeStripError : [
	InvalidSectionsOrDirectories,
	SignedImage,
	InvalidSymbolOrStringTable,
	UnsupportedAlignment,
	TrailingDataAfterSymbols,
	SectionOutsideImage,
	InvalidLongSectionName,
	ExpectedDiscardableDwarf,
	LiveSectionAfterDebug,
	InvalidImageSize,
	DirectoryReferencesDiscarded,
]

format_pe_strip_error : PeStripError -> Str
format_pe_strip_error = |err| match err {
	InvalidSectionsOrDirectories => "invalid PE sections or data directories"
	SignedImage => "refusing to strip a signed image"
	InvalidSymbolOrStringTable => "invalid PE symbol or string table"
	UnsupportedAlignment => "the executable's alignment is unsupported"
	TrailingDataAfterSymbols => "unexpected data after the PE symbol table"
	SectionOutsideImage => "a PE section extends outside the linked image"
	InvalidLongSectionName => "invalid PE long section name"
	ExpectedDiscardableDwarf => "expected a discardable DWARF section"
	LiveSectionAfterDebug => "live section follows PE debug data"
	InvalidImageSize => "invalid PE image size"
	DirectoryReferencesDiscarded => "a PE data directory references discarded data"
}

# LLD appends DWARF sections and the COFF symbol table to Roc's linked image.
# Remove that suffix before adding app resources so live sections keep their
# file offsets and RVAs. The Build ID remains available for crash reports.
strip_link_metadata : List(U8) -> Try(List(U8), PeStripError)
strip_link_metadata = |bytes| {
	pe = little_endian(bytes, 60, 4)
	header = pe + 24
	header_size = little_endian(bytes, pe + 20, 2)
	count = little_endian(bytes, pe + 6, 2)
	table = header + header_size
	headers_end = little_endian(bytes, header + 60, 4)
	directories = little_endian(bytes, header + 108, 4)
	if count == 0 or count > 96 or directories < 5 or 112 + 8 * directories > header_size or table + 40 * count > headers_end or headers_end > bytes.len() {
		return Err(InvalidSectionsOrDirectories)
	}
	if (little_endian(bytes, header + 144, 8) != 0) return Err(SignedImage)
	symbols_at = little_endian(bytes, pe + 12, 4)
	symbols_count = little_endian(bytes, pe + 16, 4)
	if (symbols_at == 0 and symbols_count == 0) return Ok(bytes)
	strings_at = symbols_at + 18 * symbols_count
	strings_size = little_endian(bytes, strings_at, 4)
	if symbols_at < headers_end or strings_size < 4 or strings_at + strings_size > bytes.len() {
		return Err(InvalidSymbolOrStringTable)
	}
	file_align = little_endian(bytes, header + 36, 4)
	mem_align = little_endian(bytes, header + 32, 4)
	if file_align < 512 or file_align > 65536 or mem_align < file_align or mem_align > 65536 {
		return Err(UnsupportedAlignment)
	}
	symbols_end = strings_at + strings_size
	if bytes.len() > align_to(symbols_end, file_align) or bytes.drop_first(symbols_end).any(|byte| byte != 0) {
		return Err(TrailingDataAfterSymbols)
	}
	strings = bytes.sublist({ start: strings_at, len: strings_size })
	var $live_count = 0
	var $live_file_end = headers_end
	var $live_memory_end = headers_end
	var $debug_size = 0
	for index in (0.U64).until(count) {
		section = table + 40 * index
		name = bytes.sublist({ start: section, len: 8 })
		memory_size = little_endian(bytes, section + 8, 4)
		rva = little_endian(bytes, section + 12, 4)
		raw_size = little_endian(bytes, section + 16, 4)
		raw_at = little_endian(bytes, section + 20, 4)
		flags = little_endian(bytes, section + 36, 4)
		if raw_size != 0 and (raw_at < headers_end or raw_at + raw_size > symbols_at) {
			return Err(SectionOutsideImage)
		}
		if name.first() == Ok('/') {
			offset = U64.from_str(Str.from_utf8_lossy(name.drop_first(1).split_on(0).first() ?? [])) ? |_| InvalidLongSectionName
			is_debug = offset >= 4 and offset < strings_size and strings.sublist({ start: offset, len: 7 }) == ".debug_".to_utf8()
			if !is_debug or flags != 0x42000040 or raw_at < $live_file_end or rva < $live_memory_end {
				return Err(ExpectedDiscardableDwarf)
			}
			$debug_size = $debug_size + raw_size
		} else {
			if ($live_count != index) return Err(LiveSectionAfterDebug)
			$live_count = $live_count + 1
			$live_file_end = $live_file_end.max(raw_at + raw_size)
			$live_memory_end = $live_memory_end.max(rva + memory_size.max(raw_size))
		}
	}
	init_size = little_endian(bytes, header + 8, 4)
	if $live_count == 0 or $debug_size > init_size or align_to($live_memory_end, mem_align) > 0xffffffff {
		return Err(InvalidImageSize)
	}
	for index in (0.U64).until(directories) {
		dir = header + 112 + 8 * index
		if little_endian(bytes, dir, 4) + little_endian(bytes, dir + 4, 4) > $live_memory_end {
			return Err(DirectoryReferencesDiscarded)
		}
	}
	Ok(
		bytes.take_first($live_file_end)
			|> patch_bytes(pe + 6, u16_bytes($live_count))
			|> patch_bytes(pe + 12, List.repeat(0, 8))
			|> patch_bytes(header + 8, u32_bytes(init_size - $debug_size))
			|> patch_bytes(header + 56, u32_bytes(align_to($live_memory_end, mem_align)))
			|> patch_bytes(header + 64, List.repeat(0, 4))
			|> patch_bytes(table + 40 * $live_count, List.repeat(0, 40 * (count - $live_count))),
	)
}

ensure_dir! : Str => Try({}, _)
ensure_dir! = |dir| {
	path = Path.utf8(dir)
	if Path.exists!(path)? {
		if (Path.is_dir!(path)?) Ok({}) else Err(ExpectedDirectory(dir))
	} else {
		Path.create_all!(path)
	}
}

## Enumerate regular files and directories once for both staging and packaging.
Asset : { path : Str, source : Path.Path, directory : Bool }

assets! : Path.Path, Str => Try(List(Asset), _)
assets! = |source, relative| {
	if Path.type!(source)? != IsDir {
		return Err(ExpectedDirectory(source.display()))
	}
	var $entries = [{ path: relative, source, directory: Bool.True }]
	var $names = Set.empty()
	for entry in Path.list!(source)? {
		part = Path.filename(entry)?.to_str().map_err(|_| InvalidAsset(entry.display()))?
		if !valid_asset_name(part) {
			return Err(InvalidAsset(entry.display()))
		}
		path = "${relative}/${part}"
		folded = ascii_lower(part)
		if $names.contains(folded) {
			return Err(InvalidAssetData(path, "name collides with another Windows asset"))
		}
		$names = $names.insert(folded)
		match Path.type!(entry)? {
			IsDir => {
				$entries = $entries.concat(assets!(entry, path)?)
			}
			IsFile => {
				$entries = $entries.append({ path, source: entry, directory: Bool.False })
			}
			_ => return Err(InvalidAsset(entry.display()))
		}
	}
	Ok($entries)
}

copy_assets! : List(Asset), Str => Try({}, _)
copy_assets! = |entries, destination| {
	for asset in entries {
		next = "${destination}/${asset.path}"
		if asset.directory {
			ensure_dir!(next)?
		} else {
			Path.copy!(asset.source, Path.utf8(next))?
			validate_asset_file!(Path.utf8(next), asset.path)?
		}
	}
	Ok({})
}

AssetCatalogError : [InvalidJsonObject, TooManyAssets, InvalidAlias(Str), UnsafePath(Str)]

format_asset_catalog_error : AssetCatalogError -> Str
format_asset_catalog_error = |err| match err {
	InvalidJsonObject => "expected a JSON object mapping asset names to paths relative to assets/"
	TooManyAssets => "declare at most 64 named assets"
	InvalidAlias(name) => "invalid name ${Str.inspect(name)}"
	UnsafePath(name) => "${name} must use a Windows-safe path relative to assets/"
}

asset_catalog! : () => Try(AssetCatalog, _)
asset_catalog! = || {
	path = Path.utf8(asset_manifest)
	if (!Path.exists!(path)?) return Ok(Dict.empty())
	source = Path.read_utf8!(path)?
	parse_asset_catalog(source).map_err(|detail| InvalidAssetCatalog(format_asset_catalog_error(detail)))
}

parse_asset_catalog : Str -> Try(AssetCatalog, AssetCatalogError)
parse_asset_catalog = |source| {
	catalog : AssetCatalog
	catalog = Json.parse(source) ? |_| InvalidJsonObject
	if (catalog.keys().len() > 64) return Err(TooManyAssets)
	for name in catalog.keys() {
		path = catalog.get(name) ?? ""
		if (!valid_asset_alias(name)) return Err(InvalidAlias(name))
		if path.count_utf8_bytes() > 240 or !path.split_on("/").all(valid_asset_name) {
			return Err(UnsafePath(name))
		}
	}
	Ok(catalog)
}

valid_asset_alias : Str -> Bool
valid_asset_alias = |name| {
	bytes = name.to_utf8()
	!bytes.is_empty() and bytes.len() <= 64 and bytes.all(|byte| (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') or ['-', '_'].contains(byte))
}

collect_assets! : Str, AssetCatalog => Try(List(Asset), _)
collect_assets! = |root, catalog| {
	folder = Path.utf8(root)
	entries = if (Path.exists!(folder)?) assets!(folder, "assets")? else []
	for name in catalog.keys() {
		relative = catalog.get(name) ?? ""
		if !entries.any(|entry| !entry.directory and entry.path == "assets/${relative}") {
			return Err(InvalidAssetCatalog("${name} requires assets/${relative}"))
		}
	}
	Ok(entries)
}

validate_asset_file! : Path.Path, Str => Try({}, _)
validate_asset_file! = |path, name| {
	extension = name.split_on(".").last().map_ok(ascii_lower) ?? ""
	limit = match extension {
		"cso" => 1_048_576
		"ico" => 2_097_152
		"ttf" => 16_777_216
		"png" | "bmp" | "jpg" | "jpeg" => 33_554_432
		"rgeo" => 33_554_432
		_ => return Ok({})
	}
	reader = File.open_reader!(path)?
	size = reader.seek!(End(0)) ? |error| InvalidAssetData(name, Str.inspect(error))
	if (size > limit) return Err(InvalidAssetData(name, "exceeds the ${limit.to_str()} byte limit for .${extension}"))
	_ = reader.seek!(Start(0)) ? |error| InvalidAssetData(name, Str.inspect(error))
	header = reader.read_exactly!(size.min(60)) ? |error| InvalidAssetData(name, Str.inspect(error))
	if (!asset_header(extension, size, header)) return Err(InvalidAssetData(name, "does not have a supported .${extension} header"))
	Ok({})
}

asset_header : Str, U64, List(U8) -> Bool
asset_header = |extension, size, header| match extension {
	"png" => size >= 33 and header.take_first(8) == [137, 80, 78, 71, 13, 10, 26, 10] and header.sublist({ start: 12, len: 4 }) == "IHDR".to_utf8()
	"bmp" => size >= 26 and header.take_first(2) == "BM".to_utf8() and little_endian(header, 10, 4) < size
	"jpg" | "jpeg" => size >= 4 and header.take_first(3) == [255, 216, 255]
	"ico" => size >= 22 and header.take_first(4) == [0, 0, 1, 0] and little_endian(header, 4, 2) > 0 and 6 + 16 * little_endian(header, 4, 2) < size
	"ttf" => size >= 28 and header.take_first(4) == [0, 1, 0, 0]
	"cso" => size >= 32 and header.take_first(4) == "DXBC".to_utf8() and little_endian(header, 24, 4) == size
	"rgeo" => rgeo_header_valid(size, header)
	_ => Bool.False
}

rgeo_header_valid : U64, List(U8) -> Bool
rgeo_header_valid = |size, header| {
	if size < 72 or header.len() < 60 {
		return Bool.False
	}
	magic_ok = header.take_first(4) == "RGEO".to_utf8()
	version = header.get(4) ?? 0
	coord_kind = header.get(5) ?? 255
	lod_count = header.get(6) ?? 0
	flags = header.get(7) ?? 255
	index_len = little_endian(header, 52, 4)
	reserved = little_endian(header, 56, 4)
	has_index_flag = flags.bitwise_and(1) == 1
	magic_ok
		and version == 1
		and coord_kind <= 1
		and lod_count >= 1
		and lod_count <= 8
		and flags.bitwise_and(0xFE) == 0
		and reserved == 0
		and has_index_flag == (index_len > 0)
}

rgeo_info! : Str => Try({}, _)
rgeo_info! = |raw_path| {
	path = Path.utf8(raw_path)
	reader = File.open_reader!(path)?
	size = reader.seek!(End(0)) ? |error| InvalidAssetData(raw_path, Str.inspect(error))
	if size > 33_554_432 {
		return Err(InvalidAssetData(raw_path, "exceeds the 33554432 byte limit for .rgeo"))
	}
	_ = reader.seek!(Start(0)) ? |error| InvalidAssetData(raw_path, Str.inspect(error))
	bytes = reader.read_exactly!(size.min(60)) ? |error| InvalidAssetData(raw_path, Str.inspect(error))
	if !rgeo_header_valid(size, bytes) {
		return Err(InvalidAssetData(raw_path, "does not have a valid RGEO v1 header"))
	}
	coord_kind = bytes.get(5) ?? 0
	coord_label = if (coord_kind == 0) "raw-f32" else "zigzag-varint"
	lod_count = (bytes.get(6) ?? 0).to_u64()
	feature_count = little_endian(bytes, 40, 4)
	verb_count = little_endian(bytes, 44, 4)
	vertex_count = little_endian(bytes, 48, 4)
	index_len = little_endian(bytes, 52, 4)
	Stdout.line!("RGEO v1: ${raw_path}")?
	Stdout.line!("  size: ${size.to_str()} bytes")?
	Stdout.line!("  coord_kind: ${coord_label} (${coord_kind.to_str()})")?
	Stdout.line!("  features: ${feature_count.to_str()}")?
	Stdout.line!("  verbs: ${verb_count.to_str()}")?
	Stdout.line!("  vertices: ${vertex_count.to_str()}")?
	Stdout.line!("  index: ${if (index_len > 0) "embedded (${index_len.to_str()} bytes)" else "none"}")?
	Stdout.line!("  lods: ${lod_count.to_str()}")?
	var $level = 0.U64
	while $level < lod_count {
		at = 60 + $level * 12
		if at + 12 <= size {
			thresh_bits = little_endian(bytes, at, 4).to_u32_wrap()
			thresh = F32.from_bits(thresh_bits)
			start = little_endian(bytes, at + 4, 4)
			len = little_endian(bytes, at + 8, 4)
			Stdout.line!("    lod ${$level.to_str()}: max_world_per_px=${thresh.to_str()} start=${start.to_str()} count=${len.to_str()}")?
		}
		$level = $level + 1
	}
	table_start = 60 + lod_count * 12
	if feature_count > 0 and table_start + feature_count * 32 <= size {
		var $min_x = F32.highest
		var $min_y = F32.highest
		var $max_x = F32.lowest
		var $max_y = F32.lowest
		var $idx = 0.U64
		while $idx < feature_count {
			fat = table_start + $idx * 32
			fx0 = F32.from_bits(little_endian(bytes, fat + 16, 4).to_u32_wrap())
			fy0 = F32.from_bits(little_endian(bytes, fat + 20, 4).to_u32_wrap())
			fx1 = F32.from_bits(little_endian(bytes, fat + 24, 4).to_u32_wrap())
			fy1 = F32.from_bits(little_endian(bytes, fat + 28, 4).to_u32_wrap())
			$min_x = $min_x.min(fx0)
			$min_y = $min_y.min(fy0)
			$max_x = $max_x.max(fx1)
			$max_y = $max_y.max(fy1)
			$idx = $idx + 1
		}
		Stdout.line!("  bounds: x=${$min_x.to_str()} y=${$min_y.to_str()} w=${($max_x - $min_x).to_str()} h=${($max_y - $min_y).to_str()}")?
	} else {
		Stdout.line!("  bounds: empty")?
	}
	Ok({})
}

ascii_lower : Str -> Str
ascii_lower = |value|
	Str.from_utf8_lossy(value.to_utf8().map(|byte| if (byte >= 'A' and byte <= 'Z') byte + 32 else byte))

valid_asset_name : Str -> Bool
valid_asset_name = |part|
	!part.is_empty()
		and !part.ends_with(".")
		and !part.ends_with(" ")
		and !reserved_name(part)
		and !part.to_utf8().any(|byte| byte < 32 or ['<', '>', ':', '"', '/', '\\', '|', '?', '*'].contains(byte))

reserved_name : Str -> Bool
reserved_name = |name| {
	base = name.split_on(".").first() ?? ""
	lower = ascii_lower(base)
	["aux", "con", "nul", "prn", "com1", "com2", "com3", "com4", "com5", "com6", "com7", "com8", "com9", "com¹", "com²", "com³", "lpt1", "lpt2", "lpt3", "lpt4", "lpt5", "lpt6", "lpt7", "lpt8", "lpt9", "lpt¹", "lpt²", "lpt³"].contains(lower)
}

package! : PackageOptions => Try({}, _)
package! = |options| {
	settings = app_metadata!()?
	metadata = merge_metadata({ id: options.id, version: options.version, publisher: options.publisher }, settings.installer)
	variant = choose_variant!(options.config, Bool.False)?
	match variant {
		Chosen(chosen) if development_variant(chosen) => return Err(PackageDevelopmentVariant(chosen))
		_ => {}
	}
	built = build_with_metadata!(options.target, settings, Shipping(options.optimization), variant)?
	extension = if (options.format == Msi) "msi" else "zip"
	ensure_dir!("dist")?
	output = "dist/${built.name}-${built.target}.${extension}"
	path = Path.utf8(output)
	if Path.exists!(path)? and !Path.is_file!(path)? {
		return Err(InvalidOutput(output))
	}
	stage = Env.create_temp_dir_in!(Path.utf8("dist"), ".windows-")?
	file = stage.join("candidate.${extension}")
	saved = match write_package!(built, options.format, metadata, settings.display_name, settings.aumid, stage, file) {
		Ok({}) => Path.rename!(file, path)
		Err(problem) => Err(problem)
	}
	Path.delete_all!(stage) ?? {}
	saved?
	Stdout.line!("Packaged ${output}${variant_note(variant)}")
}

empty_metadata : MsiMetadata
empty_metadata = { id: "", version: "", publisher: "" }

empty_app_metadata : AppMetadata
empty_app_metadata = { installer: empty_metadata, icon: Err(Missing), display_name: Err(Missing), aumid: Err(Missing) }

ManifestJsonError : [
	TooLarge,
	ExpectedObject,
	ExpectedString,
	UnterminatedString,
	InvalidFieldName,
	DuplicateField(Str),
	ExpectedColon(Str),
	NestedTooDeeply,
	UnbalancedValue,
	UnterminatedValue,
	ExpectedObjectEnd,
]

MetadataError : [
	Json(ManifestJsonError),
	MovedCapabilities,
	UnknownField(Str),
	FieldNotString(Str),
	InvalidDisplayName,
	InvalidAumid,
]

format_manifest_json_error : ManifestJsonError -> Str
format_manifest_json_error = |err| match err {
	TooLarge => "manifest must be at most 64 KiB"
	ExpectedObject => "expected a JSON object"
	ExpectedString => "expected a JSON string"
	UnterminatedString => "unterminated JSON string"
	InvalidFieldName => "invalid JSON field name"
	DuplicateField(key) => "duplicate field ${key}"
	ExpectedColon(key) => "expected a colon after ${key}"
	NestedTooDeeply => "JSON value is nested too deeply"
	UnbalancedValue => "unbalanced JSON value"
	UnterminatedValue => "unterminated JSON value"
	ExpectedObjectEnd => "expected the end of a JSON object"
}

format_metadata_error : MetadataError -> Str
format_metadata_error = |err| match err {
	Json(json_err) => format_manifest_json_error(json_err)
	MovedCapabilities => moved_capabilities
	UnknownField(name) => "unknown field ${name}"
	FieldNotString(key) => "${key} must be a string"
	InvalidDisplayName => "display_name must be a Windows-safe ASCII name of at most 64 bytes"
	InvalidAumid => "aumid must be 2 to 4 dot-separated ASCII segments (3..=128 bytes), such as Acme.TodoApp"
}

valid_aumid : Str -> Bool
valid_aumid = |aumid| {
	bytes = aumid.to_utf8()
	if bytes.len() < 3 or bytes.len() > 128 {
		return Bool.False
	}
	segments = aumid.split_on(".")
	if segments.len() < 2 or segments.len() > 4 {
		return Bool.False
	}
	segments.all(
		|seg| {
			sb = seg.to_utf8()
			match sb.first() {
				Ok(first) if (first >= 'A' and first <= 'Z') or (first >= 'a' and first <= 'z') =>
					sb.drop_first(1).all(
						|b| (b >= 'A' and b <= 'Z') or (b >= 'a' and b <= 'z') or (b >= '0' and b <= '9') or b == '_' or b == '-',
					)
				_ => Bool.False
			}
		},
	)
}

parse_metadata : Str -> Try(AppMetadata, MetadataError)
parse_metadata = |source| {
	fields = manifest_fields(source) ? |err| Json(err)
	if fields.contains("capabilities") {
		return Err(MovedCapabilities)
	}
	known_fields(fields, ["id", "version", "publisher", "icon", "display_name", "aumid"]) ? |UnknownField(name)| UnknownField(name)
	display_name = optional_manifest_text(fields, "display_name") ? |FieldNotString(key)| FieldNotString(key)
	match display_name {
		Ok(title) if !valid_display_name(title) => return Err(InvalidDisplayName)
		_ => {}
	}
	aumid = optional_manifest_text(fields, "aumid") ? |FieldNotString(key)| FieldNotString(key)
	match aumid {
		Ok(aid) if !valid_aumid(aid) => return Err(InvalidAumid)
		_ => {}
	}
	id = optional_manifest_text(fields, "id") ? |FieldNotString(key)| FieldNotString(key)
	version = optional_manifest_text(fields, "version") ? |FieldNotString(key)| FieldNotString(key)
	publisher = optional_manifest_text(fields, "publisher") ? |FieldNotString(key)| FieldNotString(key)
	icon = optional_manifest_text(fields, "icon") ? |FieldNotString(key)| FieldNotString(key)
	Ok({ installer: { id: id ?? "", version: version ?? "", publisher: publisher ?? "" }, icon, display_name, aumid })
}

optional_manifest_text : Dict(Str, Str), Str -> Try(Try(Str, [Missing]), [FieldNotString(Str)])
optional_manifest_text = |fields, key| match fields.get(key) {
	Ok(raw) => {
		value : Str
		value = Json.parse(raw) ? |_| FieldNotString(key)
		Ok(Ok(value))
	}
	Err(_) => Ok(Err(Missing))
}

known_fields : Dict(Str, Str), List(Str) -> Try({}, [UnknownField(Str)])
known_fields = |fields, allowed| match fields.keys().find_first(|name| !allowed.contains(name)) {
	Ok(name) => Err(UnknownField(name))
	Err(_) => Ok({})
}

# Keep JSON value slices so each schema can reject duplicate field names
# before decoding its values. All recognized values below are parsed by Json.
manifest_fields : Str -> Try(Dict(Str, Str), ManifestJsonError)
manifest_fields = |source| {
	bytes = source.to_utf8()
	if (bytes.len() > 65_536) return Err(TooLarge)
	first = manifest_gap(bytes, 0)
	if (bytes.get(first) != Ok('{')) return Err(ExpectedObject)
	var $at = manifest_gap(bytes, first + 1)
	var $fields = Dict.empty()
	if bytes.get($at) != Ok('}') {
		while $at < bytes.len() {
			end = manifest_quote_end(bytes, $at) ? lift_quote_err
			key_source = Str.from_utf8_lossy(bytes.sublist({ start: $at, len: end - $at }))
			key : Str
			key = Json.parse(key_source) ? |_| InvalidFieldName
			if ($fields.get(key).is_ok()) return Err(DuplicateField(key))
			colon = manifest_gap(bytes, end)
			if (bytes.get(colon) != Ok(':')) return Err(ExpectedColon(key))
			start = manifest_gap(bytes, colon + 1)
			stop = manifest_value_end(bytes, start) ? lift_value_err
			$fields = $fields.insert(key, Str.from_utf8_lossy(bytes.sublist({ start, len: stop - start })).trim())
			$at = stop
			if (bytes.get($at) != Ok(',')) break
			$at = manifest_gap(bytes, $at + 1)
		}
	}
	if bytes.get($at) != Ok('}') or manifest_gap(bytes, $at + 1) != bytes.len() {
		return Err(ExpectedObjectEnd)
	}
	Ok($fields)
}

lift_quote_err : [ExpectedString, UnterminatedString] -> ManifestJsonError
lift_quote_err = |err| match err {
	ExpectedString => ExpectedString
	UnterminatedString => UnterminatedString
}

lift_value_err : [ExpectedString, UnterminatedString, NestedTooDeeply, UnbalancedValue, UnterminatedValue] -> ManifestJsonError
lift_value_err = |err| match err {
	ExpectedString => ExpectedString
	UnterminatedString => UnterminatedString
	NestedTooDeeply => NestedTooDeeply
	UnbalancedValue => UnbalancedValue
	UnterminatedValue => UnterminatedValue
}

manifest_gap : List(U8), U64 -> U64
manifest_gap = |bytes, start| {
	var $at = start
	while spec_space(bytes.get($at) ?? 0) {
		$at = $at + 1
	}
	$at
}

manifest_quote_end : List(U8), U64 -> Try(U64, [ExpectedString, UnterminatedString])
manifest_quote_end = |bytes, start| {
	if (bytes.get(start) != Ok('"')) return Err(ExpectedString)
	var $at = start + 1
	while $at < bytes.len() {
		byte = bytes.get($at) ?? 0
		if (byte == '"') return Ok($at + 1)
		$at = $at + (if (byte == '\\') 2 else 1)
	}
	Err(UnterminatedString)
}

manifest_value_end : List(U8), U64 -> Try(U64, [ExpectedString, UnterminatedString, NestedTooDeeply, UnbalancedValue, UnterminatedValue])
manifest_value_end = |bytes, start| {
	var $at = start
	var $closing = []
	while $at < bytes.len() {
		byte = bytes.get($at) ?? 0
		if byte == '"' {
			$at = manifest_quote_end(bytes, $at) ? |err| match err {
				ExpectedString => ExpectedString
				UnterminatedString => UnterminatedString
			}
		} else {
			if byte == '{' or byte == '[' {
				if ($closing.len() >= 16) return Err(NestedTooDeeply)
				$closing = $closing.append(if (byte == '{') '}' else ']')
			} else if byte == '}' or byte == ']' {
				if ($closing.is_empty()) return Ok($at)
				if ($closing.last() != Ok(byte)) return Err(UnbalancedValue)
				$closing = $closing.drop_last(1)
			} else if byte == ',' and $closing.is_empty() {
				return Ok($at)
			}
			$at = $at + 1
		}
	}
	Err(UnterminatedValue)
}

# windows.json says what the package is. What the app uses and may reach is
# stated in Roc, in the app's `grants` export, and checked by the host.
moved_capabilities : Str
moved_capabilities = "capabilities no longer belong here; grant HTTP origins in the app's grants export instead, as in grants = Grants.use([Grants.http({ origins: [\"https://api.example.com\"] })]) (see \"Select capability grants\" in docs/apps.adoc)"

valid_display_name : Str -> Bool
valid_display_name = |name|
	name.count_utf8_bytes() <= 64
		and valid_asset_name(name)
		and name.to_utf8().all(|byte| byte >= 32 and byte <= 126 and byte != '[' and byte != ']')

metadata_override = |flag, setting, fallback|
	[flag, setting].find_first(|value| !value.is_empty()) ?? fallback

merge_metadata : MsiMetadata, MsiMetadata -> MsiMetadata
merge_metadata = |flags, settings| {
	id: metadata_override(flags.id, settings.id, ""),
	version: metadata_override(flags.version, settings.version, "0.1.0"),
	publisher: metadata_override(flags.publisher, settings.publisher, "Local development"),
}

app_metadata! : () => Try(AppMetadata, _)
app_metadata! = || {
	path = Path.utf8(app_manifest)
	if Path.exists!(path)? {
		source = Path.read_utf8!(path)?
		parse_metadata(source).map_err(|problem| InvalidManifest(format_metadata_error(problem)))
	} else Ok(empty_app_metadata)
}

msi_helper! = |stage| {
	override = env!("ROC_WINDOWS_MSI")
	if !override.is_empty() {
		return if (Cmd.check_available!(override)) Ok(override) else Err(PackagerMissing(override))
	}
	system = System.target!()
	id = match (system.os(), system.arch()) {
		(MacOS(_), Arm64) => "macos-arm64"
		(MacOS(_), X64) => "macos-x64"
		(Windows(_), Arm64) => "windows-arm64"
		(Windows(_), X64) => "windows-x64"
		(Linux(_), Arm64) => "linux-arm64"
		(Linux(_), X64) => "linux-x64"
	}
	match release_packagers.find_first(|asset| asset.system == id) {
		Ok(asset) => {
			bytes = download!(asset.url, 32 * 1024 * 1024)?
			if Crypto.SHA256.hash(bytes).to_hex() != asset.sha256 {
				return Err(DownloadDigest(asset.url))
			}
			windows = id.starts_with("windows-")
			destination = stage.join(if (windows) "roc-windows-msi.exe" else "roc-windows-msi")
			Path.write_bytes!(destination, bytes)?
			program = Path.absolute!(destination)?.display()
			if !windows {
				made = Cmd.new("/bin/chmod").args(["700", OsStr.from_str(program)]).inherit_stdio().run!()?
				check_exit(made.status, "prepare the MSI packager")?
			}
			Ok(program)
		}
		Err(_) => if (Cmd.check_available!("roc-windows-msi")) Ok("roc-windows-msi") else Err(PackagerMissing("roc-windows-msi"))
	}
}

download! = |url, limit| {
	request = Request.from_method(GET).with_uri(url).with_timeout(TimeoutMilliseconds(60_000))
	response = Http.send_streaming!(request, { max_redirects: 5 }) ? |problem| DownloadFailed(url, Str.inspect(problem))
	if response.status() != 200 {
		return Err(DownloadFailed(url, "HTTP ${response.status().to_str()}"))
	}
	response.read_to_end!(MaxBytes(limit)).map_err(|problem| DownloadFailed(url, Str.inspect(problem)))
}

write_package! = |built, format, metadata, display_name, aumid, stage, file| {
	if format == Msi {
		helper = msi_helper!(stage)?
		id = if (metadata.id.is_empty()) "org.roc-lang.local.${built.name}" else metadata.id
		common = [built.target, built.name, id, metadata.version, metadata.publisher, built.dir, file.display()]
		with_name = match display_name {
			Ok(title) => common.append(title)
			Err(Missing) => common
		}
		args = match aumid {
			Ok(aid) => with_name.append("--aumid").append(aid)
			Err(Missing) => with_name
		}
		outcome = Cmd.new(OsStr.from_str(helper)).args(args.map(OsStr.from_str)).inherit_stdio().run!()?
		check_exit(outcome.status, "MSI packaging")
	} else {
		Path.write_bytes!(file, zip_bytes!(built)?)
	}
}

zip_bytes! = |built| {
	name = "${built.name}.exe"
	binary = { path: name, source: Path.utf8("${built.dir}/${name}"), directory: Bool.False }
	asset_dir = Path.utf8("${built.dir}/assets")
	files = if (Path.is_dir!(asset_dir)?) assets!(asset_dir, "assets")? else []
	stamp = Zip.dos_time(315532800)
	var $payload = files.append(binary)
	for notice in ["LICENSE", "THIRD_PARTY_LICENSES.md"] {
		source = Path.utf8("${built.dir}/${notice}")
		if Path.is_file!(source)? {
			$payload = $payload.append({ path: notice, source, directory: Bool.False })
		}
	}
	sorted = $payload.sort_with(|a, b| compare_name(a.path.to_utf8(), b.path.to_utf8()))
	var $items = []
	for item in sorted {
		entry = if item.directory {
			Directory({ path: "${item.path}/", modified: stamp, mode: Unix(0o755) })
		} else {
			File({ path: item.path, content: Path.read_bytes!(item.source)?, modified: stamp, mode: Unix(0o644) })
		}
		$items = $items.append(entry)
	}
	Zip.create_items($items, Balanced).map_err(|err| ArchiveFailed(Str.inspect(err)))
}

compare_name : List(U8), List(U8) -> [Before, Same, After]
compare_name = |a, b|
	match (a, b) {
		([], []) => Same
		([], _) => Before
		(_, []) => After
		([x, .. as xs], [y, .. as ys]) => if (x < y) Before else if (x > y) After else compare_name(xs, ys)
	}

init! : Str, Str, Bool => Try({}, _)
init! = |dir, requested, simple| {
	configured = env!("ROC_WINDOWS_PLATFORM")
	source = [requested, configured, release_platform].find_first(|candidate| !candidate.is_empty()) ?? "platform/main.roc"
	main_path = "${dir}/src/main.roc"
	tool_path = "${dir}/windows.roc"
	var $local_name = ""
	for candidate in ["windows-${release_version}.roc", "windows.roc", "cli/windows.roc"] {
		if Path.is_file!(Path.utf8(candidate))? {
			$local_name = candidate
			break
		}
	}
	local_path = Path.utf8($local_name)
	launcher_source = match (release_launcher_sha256, $local_name, dir) {
		("", "", _) | ("", "windows.roc", ".") => Skip
		("", _, _) => Local
		(_, _, _) => Release
	}
	source_ref = platform_source!(source, "${dir}/src")?
	files = if simple {
		[{ path: "src/main.roc", bytes: simple_counter(source_ref).to_utf8() }]
	} else {
		template = scaffold!(release_scaffold)?
		project = app_name(Path.absolute!(Path.utf8(dir))?.display())
		template.map(
			|file|
				if file.path == "src/main.roc" {
					{ ..file, bytes: starter_entry(file.bytes, source_ref) }
				} else if file.path == app_manifest {
					text = Str.from_utf8_lossy(file.bytes).replace_each("\"com.example.reading-list\"", "\"com.example.${project}\"")
					{ ..file, bytes: text.to_utf8() }
				} else file,
		)
	}
	all = files.append({ path: ".gitignore", bytes: "/build/\n/dist/\n/.roc-fuzz/\n".to_utf8() })
	for destination in all.map(|file| "${dir}/${file.path}").concat(if (launcher_source == Skip) [] else [tool_path]) {
		if Path.exists!(Path.utf8(destination))? {
			return Err(InitConflict(destination))
		}
	}
	launcher = match launcher_source {
		Release => {
			bytes = download!(release_launcher, 1024 * 1024)?
			if Crypto.SHA256.hash(bytes).to_hex() != release_launcher_sha256 {
				return Err(DownloadDigest(release_launcher))
			}
			bytes
		}
		Local | Skip => []
	}
	for file in all {
		destination = Path.utf8("${dir}/${file.path}")
		parent = Path.parent(destination) ? |_| InitConflict(destination.display())
		Path.create_all!(parent)?
		Path.write_bytes!(destination, file.bytes)?
	}
	match launcher_source {
		Release => Path.write_bytes!(Path.utf8(tool_path), launcher)?
		Local => {
			_ = Path.copy!(local_path, Path.utf8(tool_path))?
		}
		Skip => {}
	}
	Stdout.line!("Created ${main_path}. Run roc windows.roc build from ${dir}.")
}

scaffold! : List(ScaffoldFile) => Try(List(ScaffoldFile), _)
scaffold! = |embedded| match embedded {
	[] => {
		root = "examples/starter"
		manifest = Path.read_utf8!(Path.utf8("${root}/scaffold.txt")) ? |_| MissingScaffold
		var $files = []
		for path in manifest.split_on("\n").map(Str.trim).drop_if(Str.is_empty) {
			bytes = Path.read_bytes!(Path.utf8("${root}/${path}"))?
			$files = $files.append({ path, bytes })
		}
		Ok($files)
	}
	files => Ok(files)
}

starter_entry : List(U8), Str -> List(U8)
starter_entry = |entry, source|
	Str.from_utf8_lossy(entry).replace_each("../../../platform/main.roc", source).to_utf8()

platform_source! : Str, Str => Try(Str, _)
platform_source! = |source, from| {
	qualified = if source.starts_with("https://") or source.starts_with("http://127.0.0.1:") or source.starts_with("http://localhost:") {
		source
	} else {
		path = Path.utf8(source)
		if !Path.is_file!(path)? {
			return Err(MissingPlatform(source))
		}
		base = Path.absolute!(Path.utf8(from))?.to_str()?
		file = Path.absolute!(path)?.to_str()?
		relative_to(base, file)?
	}
	if qualified.to_utf8().any(|byte| byte < 32 or ['"', '\\'].contains(byte)) {
		Err(InvalidPlatform(qualified))
	} else {
		Ok(qualified)
	}
}

relative_to : Str, Str -> Try(Str, [DifferentDrive])
relative_to = |base, file| {
	first = components(base)
	second = components(file)
	if first.first() != second.first() and (base.starts_with("\\") or file.starts_with("\\") or base.to_utf8().get(1) == Ok(':') or file.to_utf8().get(1) == Ok(':')) {
		return Err(DifferentDrive)
	}
	Ok(relative_parts(first, second))
}

components : Str -> List(Str)
components = |path| {
	var $parts = []
	for part in path.replace_each("\\", "/").split_on("/") {
		if part == ".." {
			$parts = $parts.drop_last(1)
		} else if part != "." and part != "" {
			$parts = $parts.append(part)
		}
	}
	$parts
}

relative_parts : List(Str), List(Str) -> Str
relative_parts = |base, file|
	match (base, file) {
		([a, .. as rest], [b, .. as other]) if a == b => relative_parts(rest, other)
		_ => Str.join_with(base.map(|_| "..").concat(file), "/")
	}

env! : Str => Str
env! = |name| Env.var!(OsStr.from_str(name)).map_ok(OsStr.display) ?? ""

app_name : Str -> Str
app_name = |root| {
	part = root.replace_each("\\", "/").split_on("/").last() ?? ""
	bytes = part.to_utf8().map(
		|byte|
			if byte >= 'A' and byte <= 'Z' {
				byte + 32
			} else if (byte >= 'a' and byte <= 'z') or (byte >= '0' and byte <= '9') {
				byte
			} else {
				'-'
			},
	)
	name = Str.from_utf8_lossy(bytes)
	if bytes.all(|byte| byte == '-') {
		"app"
	} else if reserved_name(name) {
		"${name}-app"
	} else {
		name
	}
}

simple_counter : Str -> Str
simple_counter = |source_ref|
	\\app [main, grants] { pf: platform "${source_ref}" }
	\\
	\\import pf.Engine exposing [Elem, In, Root, State]
	\\import pf.Grants
	\\import pf.Ui
	\\
	\\main : Engine.Program(_)
	\\main = Engine.program(|| Engine.state(0.I64, view))
	\\
	\\grants = Grants.none
	\\
	\\view : State(In(Root, I64), I64) -> Elem(In(Root, I64))
	\\view = |count|
	\\	Ui.vstack(
	\\		{ padding: 16 },
	\\		[
	\\			Ui.text(count.signal().map(|n| n.to_str())),
	\\			Ui.button("+", { on_press: count.update(increment) }),
	\\		],
	\\	)
	\\
	\\increment : I64 -> I64
	\\increment = |count| count + 1
	\\
	\\expect increment(41) == 42
	\\

explain = |problem|
	match problem {
		BadExecutable(reason) => "Roc did not produce a usable Windows executable (${reason})."
		MissingExecutable(path) => "Roc did not produce the executable at ${path}."
		MissingEntry => "Expected src/main.roc or main.roc in the current directory."
		SpecProblem(location, detail) => "${location}: ${detail}"
		SpecSuiteFailed(count) => "${count.to_str()} native scenarios failed."
		TraceCheckFailed({ specs, tally }) => {
			checks = "${refused(tally).to_str()} trace checks did not accept their recording: ${tally.rejected.to_str()} rejected, ${tally.incomplete.to_str()} incomplete, ${tally.unreadable.to_str()} unreadable, ${tally.unchecked.to_str()} not checked."
			if (specs == 0) checks else "${specs.to_str()} native scenarios failed. ${checks}"
		}
		NoTraceSuites => "Found no trace suites to validate with: expected ${app_suite_dir}/NAME.roc with ${app_suite_dir}/queries/NAME.sql, or the host's beside the platform."
		ScenarioStageUsage => "Use --stage-native with --target and without --check."
		RecordRequiresWindows => "Recording requires a Windows x64 or ARM64 machine."
		MissingFuzz => "Expected a roc-fuzz app at tests/fuzz/main.roc."
		FuzzHost => "The bundled roc-fuzz suite runs on Apple Silicon macOS or x64 Linux."
		MissingScaffold => "Use the released tool or run init from the platform checkout. Pass --simple for a minimal counter."
		DevRequiresWindows => "Dev requires a Windows x64 or ARM64 machine. You can use build here."
		CompilerMissing(compiler) => "Could not find ${compiler}. Put Roc on PATH or set ROC_WINDOWS_ROC."
		PackagerMissing(helper) => "Could not find ${helper}. Put roc-windows-msi on PATH or set ROC_WINDOWS_MSI to its path. From a platform checkout, build it with blueprint run packager."
		DownloadFailed(url, reason) => "Could not download ${url} (${reason})."
		DownloadDigest(url) => "The download from ${url} did not match the release checksum."
		ChildFailed(step, status) => "The ${step} command failed (${status})."
		ExpectedDirectory(path) => "Expected a directory at ${path}."
		InvalidAsset(path) => "Expected a regular file or directory with a Windows-safe name at ${path}."
		InvalidAssetCatalog(detail) => "${asset_manifest}: ${detail}."
		InvalidAssetData(path, detail) => "Asset ${path}: ${detail}."
		InvalidOutput(path) => "Expected a regular file at ${path}."
		InvalidManifest(detail) => "${app_manifest}: ${detail}."
		InvalidIcon(path, detail) => "Application icon ${path}: ${detail}."
		BuildRecovery(path) => "Could not restore the previous build. It is saved at ${path}."
		ArchiveFailed(why) => "Could not create a ZIP archive (${why})."
		InitConflict(path) => "Refusing to overwrite ${path}."
		MissingPlatform(path) => "Could not find the platform at ${path}. Pass --platform or set ROC_WINDOWS_PLATFORM."
		InvalidPlatform(path) => "Cannot put ${path} in a Roc app header."
		DifferentDrive => "Place the app on the same drive as the local platform or use a platform URL."
		PathErr(error, path) => "Could not access ${path.display()} (${Str.inspect(error)})."
		NoConfigFolder(name) => "--config ${name} needs build variants in ${config_root}/, and this app has no ${config_root}/ folder."
		InvalidVariant(path) => "Expected a build variant folder named with lowercase letters, digits and hyphens at ${path}."
		UnknownVariant(name, available) => if (available.is_empty()) "Expected build variant folders in ${config_root}/, such as ${config_root}/${name}/." else "There is no build variant ${config_root}/${name}/. This app has ${Str.join_with(available, ", ")}. Choose one with --config."
		MissingVariantFile(path, example) => "${path} is missing. It is kept out of git: copy ${example} to it and fill it in."
		VariantReplaced(name) => "Another build replaced ${selected_config}/ while this one was using config ${name}. Run one build at a time in an app folder, then build again."
		SelectionBlocked(name, detail) => "Could not copy config ${name} to ${selected_config}/ (${detail}). Another build in this app folder may be using it, or a program may have one of its files open. Run one build at a time in an app folder, then build again."
		PackageDevelopmentVariant(name) => "Refusing to package config ${name}: dev and dev-* variants are for development. Choose another with --config."
		other => Str.inspect(other)
	}

expect {
	source = "; utf-8 labels and Windows line endings\r\n(test \"Café\"\r\n  (steps (fill (text-field \"Title\") \"quoted \\\"text\\\"\\n\\tab\")))"
	scenario = spec_parse("tests/specs/reading.scm", source)
	fields = ["roc-windows-spec 1", "test", "Café", "3", "10", "5", "fill", "1", "text-field", "Title", "quoted \"text\"\n\tab"]
	expected = fields.fold([], |bytes, field| bytes.concat(field.to_utf8()).append(0))
	scenario.map_ok(spec_encode) == Ok(expected)
}

## Search fields retain their own locator through the native plan.
expect {
	plan = spec_parse("search.scm", "(test \"filter\" (steps (fill (search-box \"Find\") \"roc\")))")?
	plan.steps.map(|step| step.fields) == [["1", "search-box", "Find", "roc"]]
}

expect spec_parse("ticks.scm", "(test \"a\" (steps (tick-interval 1000 coalesced) (tick-interval 5)))").map_ok(|scenario| scenario.steps.map(|step| (step.op, step.fields))) ==
	Ok([("tick-interval", ["1000", "coalesced"]), ("tick-interval", ["5"])])

expect spec_parse("ticks.scm", "(test \"a\" (steps (tick-interval 1000 batched)))").is_err()

expect spec_parse("broken.scm", "(test \"a\"\n  (steps\n    (clik (button \"Add\"))))") ==
	Err({ pos: { line: 3, column: 5 }, message: "Unknown or malformed step clik" })

expect {
	source =
		\\(demo "run"
		\\  (setup (window-size 640 480) (live-effects http) (machine-id "machine-a"))
		\\  (steps
		\\    (expect-checked (within (test-id "row") (checkbox "Read")) #t)
		\\    (stub-http "OK" :url "http://localhost/" :status 201 :headers (("content-type" "text/plain")))
		\\    (expect-request 1 :method "GET" :timeout 25)
		\\    (expect-work (set-window-pos = 0) (invalidate <= 4))
		\\    (fail-http "refused" :kind network :detail "Connection refused")))
		\\
	spec_parse("demo.scm", source).map_ok(
		|scenario| {
			mode: scenario.mode,
			steps: scenario.steps.map(|step| (step.op, step.fields)),
		},
	) == Ok({
		mode: DemoMode,
		steps: [
			("setup-window-size", ["640", "480"]),
			("setup-live-effects", ["http"]),
			("setup-machine-id", ["machine-a"]),
			("expect-checked", ["2", "test-id", "row", "checkbox", "Read", "true"]),
			("stub-http", ["http://localhost/", "201", "", "1", "content-type", "text/plain"]),
			("expect-request", ["1", "2", "method", "GET", "timeout", "25"]),
			("expect-work", ["set-window-pos", "=", "0", "invalidate", "<=", "4"]),
			("fail-http", ["network", "Connection refused"]),
		],
	})
}

expect {
	source =
		\\(test "bind"
		\\  (setup
		\\    (tcp-fixture "ldap.test" 389 "tests/fixtures/bind.tcp")
		\\    (process-fixture "git" "tests/fixtures/git-status.run")
		\\    (process-fixture (asset "tool") "tests/fixtures/tool.run")
		\\    (job-inputs "tests/fixtures/ntlm.inputs")
		\\    (live-effects http))
		\\  (steps (await-work)))
		\\
	spec_parse("io.scm", source).map_ok(|scenario| scenario.steps.map(|step| (step.op, step.fields))) == Ok([
		("setup-tcp-fixture", ["ldap.test", "389", "tests/fixtures/bind.tcp"]),
		("setup-process-fixture", ["named", "git", "tests/fixtures/git-status.run"]),
		("setup-process-fixture", ["asset", "tool", "tests/fixtures/tool.run"]),
		("setup-job-inputs", ["tests/fixtures/ntlm.inputs"]),
		("setup-live-effects", ["http"]),
		("await-work", []),
	])
}

expect spec_parse("live.scm", "(test \"a\" (setup (live-effects tcp) (live-effects cmd)) (steps (await-work)))").map_ok(|scenario| scenario.steps.map(|step| (step.op, step.fields))) ==
	Ok([("setup-live-effects", ["tcp"]), ("setup-live-effects", ["cmd"]), ("await-work", [])])

# The same endpoint on another port, or the same name as a path and as an
# asset, are different targets, each with its own fixture file.
expect spec_parse("targets.scm", "(test \"a\" (setup (tcp-fixture \"h\" 1 \"a1.tcp\") (tcp-fixture \"h\" 2 \"a2.tcp\") (process-fixture \"t\" \"t-named.run\") (process-fixture (asset \"t\") \"t-asset.run\")) (steps (await-work)))").is_ok()

expect spec_parse("same-path.scm", "(test \"a\"\n  (setup\n    (tcp-fixture \"h\" 1 \"tests/fixtures/a.tcp\")\n    (tcp-fixture \"h\" 2 \"./tests\\\\Fixtures/A.tcp\"))\n  (steps (await-work)))") ==
	Err({ pos: { line: 4, column: 5 }, message: "Another fixture in this setup already uses this path" })

expect spec_parse("cross-kind-path.scm", "(test \"a\" (setup (tcp-fixture \"h\" 1 \"shared.fix\") (process-fixture \"t\" \"shared.fix\")) (steps (await-work)))") ==
	Err({ pos: { line: 1, column: 51 }, message: "Another fixture in this setup already uses this path" })

expect spec_parse("twice.scm", "(test \"a\"\n  (setup\n    (tcp-fixture \"h\" 1 \"a.tcp\")\n    (tcp-fixture \"h\" 1 \"b.tcp\"))\n  (steps (await-work)))") ==
	Err({ pos: { line: 4, column: 5 }, message: "This target already has a fixture in this setup" })

expect spec_parse("live.scm", "(test \"a\" (setup (live-effects cmd) (process-fixture \"git\" \"git.run\")) (steps (await-work)))") ==
	Err({ pos: { line: 1, column: 37 }, message: "A spec with (live-effects cmd) uses the real effect, so it cannot also script a fixture for it" })

expect spec_parse("live.scm", "(test \"a\" (setup (tcp-fixture \"h\" 1 \"a.tcp\") (live-effects tcp)) (steps (await-work)))").is_err()

expect spec_parse("path.scm", "(test \"a\" (setup (job-inputs \"../secrets.inputs\")) (steps (await-work)))") ==
	Err({ pos: { line: 1, column: 30 }, message: "Expected a fixture path relative to the app, in quotes" })

expect {
	invalid = [
		"(test \"a\" (setup (live-effects udp)) (steps (await-work)))",
		"(test \"a\" (setup (tcp-fixture \"\" 389 \"a.tcp\")) (steps (await-work)))",
		"(test \"a\" (setup (tcp-fixture \"a host\" 389 \"a.tcp\")) (steps (await-work)))",
		"(test \"a\" (setup (tcp-fixture \"h\" 0 \"a.tcp\")) (steps (await-work)))",
		"(test \"a\" (setup (tcp-fixture \"h\" 65536 \"a.tcp\")) (steps (await-work)))",
		"(test \"a\" (setup (tcp-fixture \"h\" 389)) (steps (await-work)))",
		"(test \"a\" (setup (tcp-fixture \"h\" 389 \"C:/fixtures/a.tcp\")) (steps (await-work)))",
		"(test \"a\" (setup (tcp-fixture \"h\" 389 \"/fixtures/a.tcp\")) (steps (await-work)))",
		"(test \"a\" (setup (process-fixture \"\" \"t.run\")) (steps (await-work)))",
		"(test \"a\" (setup (process-fixture (asset \"\") \"t.run\")) (steps (await-work)))",
		"(test \"a\" (setup (process-fixture (path \"t\") \"t.run\")) (steps (await-work)))",
		"(test \"a\" (setup (process-fixture \"t\" \"\")) (steps (await-work)))",
		"(test \"a\" (setup (job-inputs \"a.inputs\") (job-inputs \"b.inputs\")) (steps (await-work)))",
		"(test \"a\" (setup (job-inputs \"fixtures\\\\..\\\\a.inputs\")) (steps (await-work)))",
	]
	invalid.all(|source| spec_parse("invalid.scm", source).is_err())
}

expect {
	invalid = [
		"(test \"a\" (steps))",
		"(test \"a\" (steps (await-work))) trailing",
		"(test \"a\" (steps (screenshot \"../outside\")))",
		"(test \"a\" (steps (expect-checked (checkbox \"X\") yes)))",
		"(test \"a\" (steps (advance-time -1)))",
		"(test \"a\" (steps (expect-visible (test-id \"\"))))",
		"(test \"a\" (setup (machine-id \"\")) (steps (await-work)))",
		"(test \"a\" (steps (files \"\")))",
		"(test \"a\" (steps (files \"bad\\z\")))",
		"(test \"a\" (steps (await-work))",
		"(test \"a\" (steps (expect-work)))",
		"(test \"a\" (steps (expect-work (invalidate < 1))))",
		"(test \"a\" (steps (expect-work (invalidate <= -1))))",
		"(test \"a\" (steps (expect-work invalidate <= 1)))",
	]
	invalid.all(|source| spec_parse("invalid.scm", source).is_err())
}

expect parse_text(["build", "--target", "arm64mingw"]) == Ok(Build({ config: "", target: "arm64mingw", optimization: Speed }))
expect parse_text(["build", "--profile=size"]) == Ok(Build({ config: "", target: "", optimization: Size }))
expect parse_text(["build", "--profile=dev"]) == Ok(Build({ config: "", target: "", optimization: Dev }))
expect parse_text(["run", "--target=x64mingw"]).is_err()
expect parse_text(["dev"]) == Ok(Dev({ config: "", observe: "", target: "" }))
expect parse_text(["dev", "--target=arm64mingw"]) == Ok(Dev({ config: "", observe: "", target: "arm64mingw" }))
expect parse_text(["dev", "--observe"]) == Ok(Dev({ config: "", observe: "1", target: "" }))
expect parse_text(["dev", "--observe", "--target", "x64mingw"]) == Ok(Dev({ config: "", observe: "1", target: "x64mingw" }))
expect parse_text(["dev", "--observe=build/cap.db"]) == Ok(Dev({ config: "", observe: "build/cap.db", target: "" }))
expect {
	match parse_text(["test", "--observe"]) {
		Ok(Test(options)) => options.observe
		_ => Bool.False
	}
}
expect parse_text(["test", "--observe=build/cap.db"]).is_err()
expect {
	match parse_text(["test", "--validate", "--specs", "tests/abnormal", "--expect-failure"]) {
		Ok(Test(options)) => options.validate and options.expect_failure and !options.observe
		_ => Bool.False
	}
}
expect host_suite_dir("src/main.roc", "app [main!] { pf: platform \"../../../platform/main.roc\" }") == "src/../../../tests/star/observatory"
expect host_suite_dir("main.roc", "app [main!] {\n\tpf: platform \"platform/main.roc\",\n}") == "tests/star/observatory"
expect host_suite_dir("src/main.roc", "app [main!] { pf: platform \"https://example.test/windows.tar.zst\" }") == ""
expect {
	report = "{\"format\":\"roc-star-validate/1\",\"accepted\":1,\"goals\":{\"declared\":2,\"inventory\":[{\"name\":\"a job fails\",\"reached\":true,\"recordings\":1},{\"name\":\"two jobs run\",\"reached\":false,\"recordings\":0}]},\"recordings\":[{\"name\":\"capture\",\"verdict\":\"accepted\",\"rows\":56,\"path\":\"r/0001-capture.recording\",\"messages\":[],\"signal\":null}]}"
	found = validate_report("host-pump", report)
	found == Ok({ suite: "host-pump", verdict: Accepted, rows: 56, said: [], saved: "r/0001-capture.recording", goals: [{ name: "a job fails", reached: Bool.True }, { name: "two jobs run", reached: Bool.False }] }) and found.map_ok(checked_line) == Ok("trace host-pump: accepted, 56 rows, reached 1 of 2 goals")
}
expect {
	report = "{\"goals\":{\"inventory\":[]},\"recordings\":[{\"verdict\":\"incomplete\",\"rows\":9,\"path\":\"r/0001-capture.recording\",\"messages\":[\"recording incomplete: the run did not end\"]}]}"
	validate_report("host-pump", report).map_ok(checked_line) == Ok("trace host-pump: INCOMPLETE, 9 rows\n    recording incomplete: the run did not end\n    saved as r/0001-capture.recording")
}
expect validate_report("host-pump", "").is_err()
expect validate_report("host-pump", "{\"goals\":{\"inventory\":[]},\"recordings\":[]}") == Err("the report holds 0 recordings, and a capture is one")
expect agrees(Accepted, Exited(0)) and agrees(Incomplete, Exited(1)) and !agrees(Accepted, Exited(1)) and !agrees(Rejected, Exited(2))
expect {
	tally = [Accepted, Rejected, Incomplete, Incomplete, Unreadable, NotChecked].fold(no_checks, tallied)
	refused(tally) == 5 and tally_text(tally) == "1 accepted, 1 rejected, 2 incomplete, 1 unreadable, 1 not checked"
}
expect {
	first = with_goals({ suite: "trace", declared: [], reached: [] }, [{ name: "a", reached: Bool.False }, { name: "b", reached: Bool.True }])
	second = with_goals(first, [{ name: "a", reached: Bool.False }, { name: "b", reached: Bool.True }])
	goals_line(second) == "trace reached 1 of 2 goals; never reached: a" and goals_line(with_goals(second, [{ name: "a", reached: Bool.True }])) == "trace reached 2 of 2 goals"
}
expect observe_path("C:/caps/cap.db", 1) == "C:/caps/cap.db"
expect observe_path("C:/caps/cap.db", 3) == "C:/caps/cap-3.db"
expect observe_path("1", 3) == "1"
expect parse_text(["test"]) == Ok(Test({ check: Bool.False, config: "", expect_failure: Bool.False, failure_screenshot: Bool.False, observe: Bool.False, optimization: Dev, skip_expects: Bool.False, specs: "", stage_native: Bool.False, target: "", validate: Bool.False }))
expect parse_text(["test", "--check"]) == Ok(Test({ check: Bool.True, config: "", expect_failure: Bool.False, failure_screenshot: Bool.False, observe: Bool.False, optimization: Dev, skip_expects: Bool.False, specs: "", stage_native: Bool.False, target: "", validate: Bool.False }))
expect parse_text(["test", "--target", "arm64mingw", "--skip-expects"]) == Ok(Test({ check: Bool.False, config: "", expect_failure: Bool.False, failure_screenshot: Bool.False, observe: Bool.False, optimization: Dev, skip_expects: Bool.True, specs: "", stage_native: Bool.False, target: "arm64mingw", validate: Bool.False }))
expect parse_text(["test", "--target", "arm64mingw", "--stage-native"]) == Ok(Test({ check: Bool.False, config: "", expect_failure: Bool.False, failure_screenshot: Bool.False, observe: Bool.False, optimization: Dev, skip_expects: Bool.False, specs: "", stage_native: Bool.True, target: "arm64mingw", validate: Bool.False }))
expect parse_text(["test", "--stage-native", "--profile", "speed", "--target", "x64mingw"]) == Ok(Test({ check: Bool.False, config: "", expect_failure: Bool.False, failure_screenshot: Bool.False, observe: Bool.False, optimization: Speed, skip_expects: Bool.False, specs: "", stage_native: Bool.True, target: "x64mingw", validate: Bool.False }))
expect parse_text(["record", "tests/specs/demo.scm", "--format", "png"]) == Ok(Record({ path: "tests/specs/demo.scm", format: Png, config: "", target: "" }))
expect parse_text(["test", "--target", "arm64mingw", "--screenshot-on-failure"]) == Ok(Test({ check: Bool.False, config: "", expect_failure: Bool.False, failure_screenshot: Bool.True, observe: Bool.False, optimization: Dev, skip_expects: Bool.False, specs: "", stage_native: Bool.False, target: "arm64mingw", validate: Bool.False }))
expect parse_text(["record", "--target", "arm64mingw", "tests/specs/demo.scm"]) == Ok(Record({ path: "tests/specs/demo.scm", format: Gif, config: "", target: "arm64mingw" }))
expect parse_text(["record-fixtures", "tests/specs/tool.scm"]) == Ok(RecordFixtures({ path: "tests/specs/tool.scm", config: "", target: "", allow_host: "" }))
expect parse_text(["record-fixtures", "--target", "arm64mingw", "tests/specs/tool.scm"]) == Ok(RecordFixtures({ path: "tests/specs/tool.scm", config: "", target: "arm64mingw", allow_host: "" }))
expect parse_text(["test", "--specs", "tests/live"]) == Ok(Test({ check: Bool.False, config: "", expect_failure: Bool.False, failure_screenshot: Bool.False, observe: Bool.False, optimization: Dev, skip_expects: Bool.False, specs: "tests/live", stage_native: Bool.False, target: "", validate: Bool.False }))
expect parse_text(["record", "--config", "dev", "tests/specs/demo.scm"]) == Ok(Record({ path: "tests/specs/demo.scm", format: Gif, config: "dev", target: "" }))
expect parse_text(["record-fixtures", "--config", "dev", "tests/live/echo.scm"]) == Ok(RecordFixtures({ path: "tests/live/echo.scm", config: "dev", target: "", allow_host: "" }))
expect parse_text(["record-fixtures", "--allow-host", "dc.example.test", "tests/specs/bind.scm"]) == Ok(RecordFixtures({ path: "tests/specs/bind.scm", config: "", target: "", allow_host: "dc.example.test" }))
expect
	spec_parse("tool.scm", "(test \"a\" (setup (process-fixture \"git\" \"tests/fixtures/git.run\") (process-fixture (asset \"tool\") \"tests/fixtures/tool.run\") (tcp-fixture \"localhost\" 389 \"tests/fixtures/bind.tcp\") (job-inputs \"tests/fixtures/bind.inputs\")) (steps (await-work)))")
		.map_ok(recorded_fixture_paths)
		== Ok(["tests/fixtures/git.run", "tests/fixtures/tool.run", "tests/fixtures/bind.tcp", "tests/fixtures/bind.inputs"])
expect recorded_fixture_source("", "tests/fixtures/git.run").is_err()
expect recorded_fixture_source("build/specs/tool-1", "tests/fixtures/git.run").map_ok(|path| path.display().replace_each("\\", "/")) == Ok("build/specs/tool-1/fixtures/tests/fixtures/git.run")
expect parse_text(["help"]) == Ok(Help)
expect parse_text([]) == Ok(Help)
expect {
	match parse_text(["package", "--target", "x64mac"]) {
		Err(InvalidUsage(message)) => message.contains("--target") and message.contains("x64mingw") and message.contains("arm64mingw")
		_ => Bool.False
	}
}
expect {
	match parse_text(["package", "--help"]) {
		Err(Help(message)) => message.contains("MSI installer") and message.contains("--target") and message.contains("--format")
		_ => Bool.False
	}
}
expect parse_text(["package"]) == Ok(Package({ config: "", target: "", optimization: Speed, format: Msi, id: "", version: "", publisher: "" }))
expect parse_text(["package", "--format", "zip", "--profile=size", "--target=arm64mingw"]) == Ok(Package({ config: "", target: "arm64mingw", optimization: Size, format: Zip, id: "", version: "", publisher: "" }))
expect parse_metadata("{\"id\":\"com.example.app\",\"version\":\"1.2.3\"}") == Ok({ installer: { id: "com.example.app", version: "1.2.3", publisher: "" }, icon: Err(Missing), display_name: Err(Missing), aumid: Err(Missing) })
expect parse_metadata("{\"capabilities\":{\"version\":1,\"http\":{\"origins\":[\"https://example.com\"]}}}") == Err(MovedCapabilities)
expect parse_metadata("{\"id\":\"com.example.app\",\"capabilities\":{}}") == Err(MovedCapabilities)
expect format_metadata_error(MovedCapabilities) == moved_capabilities
expect [
	"{\"id\":\"a\",\"id\":\"b\"}",
	"{\"id\":\"a\",}",
].all(|source| parse_metadata(source).is_err())
expect parse_metadata("{\"icon\":\"app.ico\"}").map_ok(|settings| settings.icon) == Ok(Ok("app.ico"))
expect parse_metadata("{\"id\": 1}").is_err()
expect parse_metadata("{\"product\":\"App\"}").is_err()
expect merge_metadata({ ..empty_metadata, version: "2.0.0" }, { id: "com.example.app", version: "1.2.3", publisher: "" }) == { id: "com.example.app", version: "2.0.0", publisher: "Local development" }
expect {
	match parse_text(["package", "--format", "exe"]) {
		Err(InvalidUsage(message)) => message.contains("--format") and message.contains("msi or zip")
		_ => Bool.False
	}
}
expect parse_text(["init", "--platform", "platform/main.roc", "starter"]) == Ok(Init("starter", "platform/main.roc", Bool.False))
expect parse_text(["init", "starter", "--simple", "--platform", "platform/main.roc"]) == Ok(Init("starter", "platform/main.roc", Bool.True))
expect parse_text(["build", "--config", "staging"]) == Ok(Build({ config: "staging", target: "", optimization: Speed }))
expect parse_text(["dev", "--config=dev-local", "--observe"]) == Ok(Dev({ config: "dev-local", observe: "1", target: "" }))
expect parse_text(["package", "--config", "release", "--format", "zip"]) == Ok(Package({ config: "release", target: "", optimization: Speed, format: Zip, id: "", version: "", publisher: "" }))
expect {
	match parse_text(["test", "--check", "--config", "dev"]) {
		Ok(Test(options)) => options.config == "dev" and options.check
		_ => Bool.False
	}
}
expect ["selected", "Dev", "../dev", "dev/x", "-dev", "", "a b", "abcdefghijklmnopqrstuvwxyz0123456"].all(|name| parse_text(["build", "--config", name]).is_err())
expect ["release", "dev", "dev-2", "staging-eu", "abcdefghijklmnopqrstuvwxyz012345"].all(valid_variant_name)
expect development_variant("dev") and development_variant("dev-local") and !development_variant("devops") and !development_variant("release")
expect variant_note(NoVariants) == "" and variant_note(Chosen("release")) == " with config release (config/release/)"
expect example_target("/local.example.txt") == Ok("/local.txt")
expect example_target("/keys/server.example") == Ok("/keys/server")
expect example_target("/build.txt") == Err(NotAnExample)
expect example_target("/my.examples.txt") == Err(NotAnExample)
expect example_target("/.example.txt") == Err(NotAnExample)
expect relative_to("/dev/demo/src", "/dev/platform/main.roc") == Ok("../../platform/main.roc")
expect relative_to("C:\\dev\\demo\\src", "D:\\platform\\main.roc") == Err(DifferentDrive)
expect relative_to("C:\\dev\\demo\\src", "C:\\dev\\platform\\main.roc") == Ok("../../platform/main.roc")
expect app_name("/Users/luke/My App") == "my-app"
expect app_name("C:\\apps\\CON") == "con-app"

expect valid_asset_name("photo.jpg")
expect !valid_asset_name("AUX.jpg") and !valid_asset_name("some:file") and !valid_asset_name("dot.")
expect parse_asset_catalog("{\"logo\":\"icons/logo.png\"}").map_ok(|catalog| catalog.keys()) == Ok(["logo"])
expect [
	"{\"Logo\":\"logo.png\"}",
	"{\"logo\":\"../logo.png\"}",
	"{\"logo\":\"icons/CON.png\"}",
	"{\"logo\":\"C:logo.png\"}",
	"{\"logo\":null}",
].all(|source| parse_asset_catalog(source).is_err())
expect !asset_header("png", 60, "not a PNG".to_utf8())
expect !asset_header("cso", 32, "DXBC".to_utf8().concat(List.repeat(0, 28)))

# A minimal PE32+ header with a console subsystem and an optional certificate table.
pe_fixture : List(U8), Bool -> List(U8)
pe_fixture = |machine, signed| {
	dos = "MZ".to_utf8().concat(List.repeat(0, 58)).concat([64, 0, 0, 0])
	coff = [80, 69, 0, 0].concat(machine).concat(List.repeat(0, 14)).concat([152, 0, 2, 0])
	optional = [11, 2].concat(List.repeat(0, 62)).concat([1, 0, 0, 0, 3, 0]).concat(List.repeat(0, 38)).concat([5, 0, 0, 0])
	directories = List.repeat(0.U8, 32).concat(if (signed) [0, 0, 0, 0, 1, 0, 0, 0] else List.repeat(0, 8))
	dos.concat(coff).concat(optional).concat(directories)
}

expect {
	x64 = pe_fixture([0x64, 0x86], Bool.False)
	arm64 = pe_fixture([0x64, 0xaa], Bool.False)
	gui_x64 = gui_executable(x64, "x64mingw") ?? []
	gui_arm64 = gui_executable(arm64, "arm64mingw") ?? []
	little_endian(gui_x64, 156, 2) == 2 and little_endian(gui_arm64, 156, 2) == 2
		and little_endian(gui_x64, 152, 4) == 0
		and gui_executable(gui_x64, "x64mingw") == Ok(gui_x64)
		and x64.drop_first(158) == gui_x64.drop_first(158)
}

expect gui_executable(pe_fixture([0x64, 0xaa], Bool.False), "x64mingw") == Err(BadExecutable("unexpected architecture"))
expect gui_executable(pe_fixture([0x64, 0x86], Bool.True), "x64mingw") == Err(BadExecutable("refusing to modify a signed image"))
expect gui_executable([], "x64mingw") == Err(BadExecutable("missing PE header"))

expect {
	# One live section, a discardable DWARF section, and its COFF long name.
	table = 240
	text = ".text\u(0000)\u(0000)\u(0000)".to_utf8()
	debug = "/4\u(0000)\u(0000)\u(0000)\u(0000)\u(0000)\u(0000)".to_utf8()
	section = |name, rva, raw, flags| name.concat(u32_bytes(4)).concat(u32_bytes(rva)).concat(u32_bytes(512)).concat(u32_bytes(raw)).concat(List.repeat(0, 12)).concat(u32_bytes(flags))
	strings = ".debug_info\u(0000)".to_utf8()
	image = pe_fixture([0x64, 0x86], Bool.False)
		.concat(section(text, 4096, 512, 0x60000020))
		.concat(section(debug, 8192, 1024, 0x42000040))
		.concat(List.repeat(0, 192))
		.concat(List.repeat(0xcc, 512))
		.concat(List.repeat(0xdd, 512))
		.concat(List.repeat(0, 18))
		.concat(u32_bytes(4 + strings.len()))
		.concat(strings)
		|> patch_bytes(70, u16_bytes(2))
		|> patch_bytes(76, u32_bytes(1536).concat(u32_bytes(1)))
		|> patch_bytes(96, u32_bytes(512))
		|> patch_bytes(120, u32_bytes(4096).concat(u32_bytes(512)))
		|> patch_bytes(144, u32_bytes(12288).concat(u32_bytes(512)))
	stripped = strip_link_metadata(image) ?? []
	stripped.len() == 1024
		and stripped.drop_first(512) == List.repeat(0xcc, 512)
		and little_endian(stripped, 70, 2) == 1
		and little_endian(stripped, 76, 8) == 0
		and little_endian(stripped, 144, 4) == 8192
		and stripped.sublist({ start: table + 40, len: 40 }) == List.repeat(0, 40)
		and strip_link_metadata(stripped) == Ok(stripped)
		and strip_link_metadata(patch_bytes(image, 200, u32_bytes(8192).concat(u32_bytes(1)))) == Err(DirectoryReferencesDiscarded)
		and strip_link_metadata(image.append(1)) == Err(TrailingDataAfterSymbols)
}

expect {
	pos = { line: 1, column: 1 }
	date_value = |year, month, day| Form([Word("date", pos), Word(year, pos), Word(month, pos), Word(day, pos)], pos)
	spec_civil_value(Bool.True, date_value("2000", "2", "29")) == Ok("2000-02-29")
		and spec_civil_value(Bool.True, date_value("1900", "2", "29")).is_err()
		and spec_civil_value(Bool.True, date_value("1752", "12", "31")).is_err()
}

expect {
	pos = { line: 1, column: 1 }
	time_value = |hour, minute| Form([Word("time", pos), Word(hour, pos), Word(minute, pos)], pos)
	spec_civil_value(Bool.False, time_value("9", "5")) == Ok("09:05")
		and spec_civil_value(Bool.False, time_value("24", "0")).is_err()
		and spec_civil_value(Bool.False, Word("no-time", pos)) == Ok("")
}

IconFrameError : [InvalidHeaderOrCount, InvalidOrOverlappingImage, InvalidImageFormatOrDimensions]

format_icon_frame_error : IconFrameError -> Str
format_icon_frame_error = |err| match err {
	InvalidHeaderOrCount => "expected an ICO with 1 through 16 images and at most 2 MiB"
	InvalidOrOverlappingImage => "invalid or overlapping ICO image"
	InvalidImageFormatOrDimensions => "ICO image format or dimensions are invalid"
}

IconFrame : { directory : List(U8), bytes : List(U8) }

icon_frames : List(U8) -> Try(List(IconFrame), IconFrameError)
icon_frames = |source| {
	count = little_endian(source, 4, 2)
	end = 6 + 16 * count
	if source.take_first(4) != [0, 0, 1, 0] or count < 1 or count > 16 or source.len() < end or source.len() > 2_097_152 {
		return Err(InvalidHeaderOrCount)
	}
	var $frames = []
	var $ranges = []
	for i in (0.U64).until(count) {
		at = 6 + 16 * i
		size = little_endian(source, at + 8, 4)
		start = little_endian(source, at + 12, 4)
		if size < 16 or start < end or start + size > source.len() or (source.get(at + 3) ?? 1) != 0 or $ranges.any(|(first, last)| start < last and start + size > first) {
			return Err(InvalidOrOverlappingImage)
		}
		frame = source.sublist({ start, len: size })
		width = icon_dimension(source.get(at) ?? 0)
		height = icon_dimension(source.get(at + 1) ?? 0)
		png = frame.take_first(8) == [137, 80, 78, 71, 13, 10, 26, 10]
		valid = if png {
			frame.len() >= 33 and frame.sublist({ start: 12, len: 4 }) == [73, 72, 68, 82] and big_endian(frame, 16) == width and big_endian(frame, 20) == height and valid_icon_png(frame)
		} else {
			header = little_endian(frame, 0, 4)
			header >= 40 and header <= frame.len() and little_endian(frame, 4, 4) == width and little_endian(frame, 8, 4) == height * 2 and little_endian(frame, 12, 2) == 1 and valid_icon_dib(frame, header, width, height)
		}
		if (!valid) return Err(InvalidImageFormatOrDimensions)
		$frames = $frames.append({ directory: source.sublist({ start: at, len: 12 }), bytes: frame })
		$ranges = $ranges.append((start, start + size))
	}
	Ok($frames)
}

icon_dimension = |byte| if (byte == 0) 256.U64 else byte.to_u64()

big_endian = |bytes, start| bytes.sublist({ start, len: 4 }).fold(0.U64, |value, byte| value * 256 + byte.to_u64())

valid_icon_png = |frame| {
	var $at = 8
	var $image = Bool.False
	while $at + 12 <= frame.len() {
		count = big_endian(frame, $at)
		end = $at + 12 + count
		if (end > frame.len()) return Bool.False
		kind = frame.sublist({ start: $at + 4, len: 4 })
		if kind == [73, 68, 65, 84] and count > 0 {
			$image = Bool.True
		}
		if (kind == [73, 69, 78, 68]) return count == 0 and $image and end == frame.len()
		$at = end
	}
	Bool.False
}

valid_icon_dib = |frame, header, width, height| {
	bits = little_endian(frame, 14, 2)
	if ![1, 4, 8, 16, 24, 32].contains(bits) or little_endian(frame, 16, 4) != 0 {
		return Bool.False
	}
	colors = little_endian(frame, 32, 4)
	palette = if (bits > 8) 0 else if (colors == 0) (1.U64).shl_wrap(bits.to_u8_wrap()) else colors
	image = (align_to(width * bits, 32) // 8) * height
	mask = (align_to(width, 32) // 8) * height
	minimum = header + 4 * palette + image
	frame.len() >= minimum + mask or (bits == 32 and frame.len() == minimum)
}

u16_bytes : U64 -> List(U8)
u16_bytes = |value| [value.to_u8_wrap(), value.shr_wrap(8).to_u8_wrap()]

u32_bytes : U64 -> List(U8)
u32_bytes = |value| u16_bytes(value).concat(u16_bytes(value.shr_wrap(16)))

patch_bytes : List(U8), U64, List(U8) -> List(U8)
patch_bytes = |bytes, offset, value| bytes.take_first(offset).concat(value).concat(bytes.drop_first(offset + value.len()))

align_to : U64, U64 -> U64
align_to = |value, unit| ((value + unit - 1) // unit) * unit

ResourceLanguage : { id : U64, code_page : U64, bytes : List(U8) }

ResourceName : { id : U64, languages : List(ResourceLanguage) }

ResourceType : { id : U64, names : List(ResourceName) }

PeResourceError : [
	UnsupportedResourceDirectory,
	InvalidResourceIdentifier,
	ResourceBytesOutsideDirectory,
	ExistingResourcesTooLarge,
	ResourceCollision,
	NoSpaceForResourceSection,
	UnsupportedDirectoriesOrCertificate,
	SectionHeaderAreaOccupied,
	UnsupportedAlignment,
	MissingPlatformResourceSection,
	ResourceDirectoryOutsideExecutable,
	SectionOutsideExecutable,
	MissingPlatformManifest,
	ResourcesExceedPe32Plus,
]

format_pe_resource_error : PeResourceError -> Str
format_pe_resource_error = |err| match err {
	UnsupportedResourceDirectory => "unsupported executable resource directory"
	InvalidResourceIdentifier => "invalid executable resource identifier"
	ResourceBytesOutsideDirectory => "resource bytes are outside the input resource directory"
	ExistingResourcesTooLarge => "existing resources exceed the supported size"
	ResourceCollision => "application resource collides with an existing resource"
	NoSpaceForResourceSection => "the linked PE has no space for an application resource section"
	UnsupportedDirectoriesOrCertificate => "the linked PE has unsupported data directories or a certificate"
	SectionHeaderAreaOccupied => "the linked PE section header area is occupied"
	UnsupportedAlignment => "the executable's alignment is unsupported"
	MissingPlatformResourceSection => "expected the platform's existing resource section"
	ResourceDirectoryOutsideExecutable => "resource directory is outside the executable"
	SectionOutsideExecutable => "a PE section extends outside the linked executable"
	MissingPlatformManifest => "expected the platform's Windows manifest"
	ResourcesExceedPe32Plus => "application resources exceed the size of a PE32+ image"
}

# Integer resource identifiers are sufficient for the platform's manifest.
# Retain other integer resources from the input executable.
resource_entries : List(U8), U64, Bool -> Try(List((U64, U64)), [UnsupportedResourceDirectory, InvalidResourceIdentifier])
resource_entries = |bytes, dir, subdirectory| {
	count = little_endian(bytes, dir + 14, 2)
	if dir + 16 + 8 * count > bytes.len() or count == 0 or count > 256 or little_endian(bytes, dir + 12, 2) != 0 {
		return Err(UnsupportedResourceDirectory)
	}
	var $entries = []
	var $previous = 0
	for index in (0.U64).until(count) {
		at = dir + 16 + 8 * index
		id = little_endian(bytes, at, 4)
		offset = little_endian(bytes, at + 4, 4)
		is_directory = offset >= 0x80000000
		if id > 65535 or (index > 0 and id <= $previous) or is_directory != subdirectory {
			return Err(InvalidResourceIdentifier)
		}
		$entries = $entries.append((id, offset.bitwise_and(0x7fffffff)))
		$previous = id
	}
	Ok($entries)
}

lift_resource_entry_err : [UnsupportedResourceDirectory, InvalidResourceIdentifier] -> PeResourceError
lift_resource_entry_err = |err| match err {
	UnsupportedResourceDirectory => UnsupportedResourceDirectory
	InvalidResourceIdentifier => InvalidResourceIdentifier
}

pe_input_resources : List(U8), U64 -> Try(List(ResourceType), PeResourceError)
pe_input_resources = |bytes, base| {
	types = resource_entries(bytes, 0, Bool.True) ? lift_resource_entry_err
	var $resources = []
	var $budget = 0
	for (kind, name_dir) in types {
		names = resource_entries(bytes, name_dir, Bool.True) ? lift_resource_entry_err
		var $names = []
		for (name, lang_dir) in names {
			langs = resource_entries(bytes, lang_dir, Bool.False) ? lift_resource_entry_err
			var $langs = []
			for (lang, info) in langs {
				rva = little_endian(bytes, info, 4)
				size = little_endian(bytes, info + 4, 4)
				if info + 16 > bytes.len() or rva < base or rva - base + size > bytes.len() {
					return Err(ResourceBytesOutsideDirectory)
				}
				$budget = $budget + 64 + size
				if $budget > 4_194_304 {
					return Err(ExistingResourcesTooLarge)
				}
				$langs = $langs.append({ id: lang, code_page: little_endian(bytes, info + 8, 4), bytes: bytes.sublist({ start: rva - base, len: size }) })
			}
			$names = $names.append({ id: name, languages: $langs })
		}
		$resources = $resources.append({ id: kind, names: $names })
	}
	Ok($resources)
}

icon_resource_types : List(IconFrame) -> List(ResourceType)
icon_resource_types = |frames| {
	group = frames.map_with_index(|frame, i| frame.directory.concat(u16_bytes(i + 1))).fold([0, 0, 1, 0].concat(u16_bytes(frames.len())), |bytes, part| bytes.concat(part))
	[
		{ id: 3, names: frames.map_with_index(|frame, i| { id: i + 1, languages: [{ id: 0, code_page: 0, bytes: frame.bytes }] }) },
		{ id: 14, names: [{ id: 1, languages: [{ id: 0, code_page: 0, bytes: group }] }] },
	]
}

# The host reads this neutral RT_RCDATA resource as bounded UTF-8.
display_name_resource : Str -> ResourceType
display_name_resource = |title|
	{ id: 10, names: [{ id: 501, languages: [{ id: 0, code_page: 65001, bytes: title.to_utf8() }] }] }

# The asset aliases and paths exclude control characters. The Windows host
# reads the resource without enumerating the installed asset directory.
asset_catalog_resource : AssetCatalog -> ResourceType
asset_catalog_resource = |catalog| {
	lines = catalog.keys().sort_with(compare_name_text).map(|name| "${name}\t${catalog.get(name) ?? ""}")
	bytes = Str.join_with(["roc-windows-assets 1"].concat(lines), "\n").to_utf8()
	{ id: 10, names: [{ id: 502, languages: [{ id: 0, code_page: 65001, bytes }] }] }
}

# Keep this neutral RT_RCDATA marker in sync with host startup and the MSI packager.
execution_resource : Str -> ResourceType
execution_resource = |marker|
	{ id: 10, names: [{ id: 504, languages: [{ id: 0, code_page: 0, bytes: marker.to_utf8() }] }] }

merge_resources : List(ResourceType), List(ResourceType) -> Try(List(ResourceType), [ResourceCollision])
merge_resources = |original, added| {
	var $resources = original
	for resource in added {
		match $resources.find_first(|kind| kind.id == resource.id) {
			Ok(existing) => {
				if resource.names.any(|entry| existing.names.any(|old| old.id == entry.id)) {
					return Err(ResourceCollision)
				}
				names = existing.names.concat(resource.names).sort_with(|a, b| if (a.id < b.id) Before else if (a.id > b.id) After else Same)
				$resources = $resources.map(|kind| if (kind.id == resource.id) { ..kind, names } else kind)
			}
			Err(_) => {
				$resources = $resources.append(resource)
			}
		}
	}
	Ok($resources.sort_with(|a, b| if (a.id < b.id) Before else if (a.id > b.id) After else Same))
}

resource_dir = |count| List.repeat(0.U8, 14).concat(u16_bytes(count))

pack_resource_tree : List(ResourceType), U64 -> List(U8)
pack_resource_tree = |types, rva| {
	var $root = resource_dir(types.len())
	var $body = []
	dir_size = 16 + 8 * types.len()
	for kind in types {
		start = dir_size + $body.len()
		$root = $root.concat(u32_bytes(kind.id)).concat(u32_bytes(0x80000000 + start))
		$body = $body.concat(pack_names(kind.names, start, rva))
	}
	$root.concat($body)
}

pack_names = |names, offset, rva| {
	var $head = resource_dir(names.len())
	var $body = []
	dir_size = 16 + 8 * names.len()
	for name in names {
		start = offset + dir_size + $body.len()
		$head = $head.concat(u32_bytes(name.id)).concat(u32_bytes(0x80000000 + start))
		$body = $body.concat(pack_languages(name.languages, start, rva))
	}
	$head.concat($body)
}

pack_languages = |langs, offset, rva| {
	var $head = resource_dir(langs.len())
	var $records = []
	var $body = []
	dir_size = 16 + 8 * langs.len()
	data_start = offset + dir_size + 16 * langs.len()
	for lang in langs {
		$head = $head.concat(u32_bytes(lang.id)).concat(u32_bytes(offset + dir_size + $records.len()))
		record = u32_bytes(rva + data_start + $body.len()).concat(u32_bytes(lang.bytes.len())).concat(u32_bytes(lang.code_page)).concat([0, 0, 0, 0])
		$records = $records.concat(record)
		padding = align_to(lang.bytes.len(), 4) - lang.bytes.len()
		$body = $body.concat(lang.bytes).concat(List.repeat(0, padding))
	}
	$head.concat($records).concat($body)
}

pe_with_resources : List(U8), List(ResourceType) -> Try(List(U8), PeResourceError)
pe_with_resources = |bytes, added| {
	pe = little_endian(bytes, 60, 4)
	header = pe + 24
	header_size = little_endian(bytes, pe + 20, 2)
	count = little_endian(bytes, pe + 6, 2)
	table = header + header_size
	new_header = table + 40 * count
	headers_end = little_endian(bytes, header + 60, 4)
	if bytes.take_first(2) != [77, 90] or bytes.sublist({ start: pe, len: 4 }) != [80, 69, 0, 0] or little_endian(bytes, header, 2) != 0x20b or count == 0 or count >= 96 or header_size < 152 or new_header + 40 > headers_end or headers_end > bytes.len() {
		return Err(NoSpaceForResourceSection)
	}
	if little_endian(bytes, header + 108, 4) < 5 or little_endian(bytes, header + 144, 8) != 0 {
		return Err(UnsupportedDirectoriesOrCertificate)
	}
	if bytes.sublist({ start: new_header, len: 40 }).any(|byte| byte != 0) {
		return Err(SectionHeaderAreaOccupied)
	}
	file_align = little_endian(bytes, header + 36, 4)
	mem_align = little_endian(bytes, header + 32, 4)
	if file_align < 512 or file_align > 65536 or mem_align < file_align or mem_align > 65536 {
		return Err(UnsupportedAlignment)
	}
	resource_rva = little_endian(bytes, header + 128, 4)
	resource_len = little_endian(bytes, header + 132, 4)
	if resource_rva == 0 or resource_len == 0 or resource_len > 4_194_304 {
		return Err(MissingPlatformResourceSection)
	}
	var $original = Err(ResourceDirectoryOutsideExecutable)
	var $memory_end = 0
	for index in (0.U64).until(count) {
		s = table + 40 * index
		rva = little_endian(bytes, s + 12, 4)
		memory_size = little_endian(bytes, s + 8, 4)
		raw_size = little_endian(bytes, s + 16, 4)
		raw_at = little_endian(bytes, s + 20, 4)
		if raw_size != 0 and (raw_at < headers_end or raw_at + raw_size > bytes.len()) {
			return Err(SectionOutsideExecutable)
		}
		$memory_end = $memory_end.max(rva + memory_size.max(raw_size))
		if resource_rva >= rva and resource_rva - rva + resource_len <= raw_size {
			$original = Ok(bytes.sublist({ start: raw_at + resource_rva - rva, len: resource_len }))
		}
	}
	original = pe_input_resources($original?, resource_rva)?
	if !original.any(|item| item.id == 24) {
		return Err(MissingPlatformManifest)
	}
	resources = merge_resources(original, added) ? |ResourceCollision| ResourceCollision
	rva = align_to($memory_end, mem_align)
	data = pack_resource_tree(resources, rva)
	raw_size = align_to(data.len(), file_align)
	raw_at = align_to(bytes.len(), file_align)
	image_size = align_to(rva + data.len(), mem_align)
	init_size = little_endian(bytes, header + 8, 4) + raw_size
	if image_size > 0xffffffff or raw_at + raw_size > 0xffffffff or init_size > 0xffffffff {
		return Err(ResourcesExceedPe32Plus)
	}
	entry = ".winres\u(0000)".to_utf8().concat(u32_bytes(data.len())).concat(u32_bytes(rva)).concat(u32_bytes(raw_size)).concat(u32_bytes(raw_at)).concat(List.repeat(0, 12)).concat(u32_bytes(0x40000040))
	updated = patch_bytes(bytes, pe + 6, u16_bytes(count + 1))
		|> patch_bytes(header + 8, u32_bytes(init_size))
		|> patch_bytes(header + 56, u32_bytes(image_size))
		|> patch_bytes(header + 64, [0, 0, 0, 0])
		|> patch_bytes(header + 128, u32_bytes(rva).concat(u32_bytes(data.len())))
		|> patch_bytes(new_header, entry)
	Ok(updated.concat(List.repeat(0, raw_at - bytes.len())).concat(data).concat(List.repeat(0, raw_size - data.len())))
}

IconPathError : [InvalidIconPath]

format_icon_path_error : IconPathError -> Str
format_icon_path_error = |InvalidIconPath| "expected a Windows-safe path to an .ico file under assets"

icon_path : Str -> Try(Str, IconPathError)
icon_path = |name|
	if name.ends_with(".ico") and name.split_on("/").all(valid_asset_name) {
		Ok("assets/${name}")
	} else {
		Err(InvalidIconPath)
	}

read_icon! : Str, Str => Try(List(IconFrame), _)
read_icon! = |root, asset| {
	name = icon_path(asset) ? |detail| InvalidIcon(asset, format_icon_path_error(detail))
	path = Path.utf8(root).join(name)
	if (!Path.is_file!(path)?) return Err(InvalidIcon(name, "file is missing"))
	icon_frames(Path.read_bytes!(path)?).map_err(|detail| InvalidIcon(name, format_icon_frame_error(detail)))
}

expect icon_path("icons/checklist.ico") == Ok("assets/icons/checklist.ico")
expect ["", "../check.ico", "/check.ico", "C:\\check.ico", "check.png"].all(|path| icon_path(path).is_err())
expect icon_frames([]).is_err()
expect icon_frames([0, 0, 1, 0, 1, 0]).is_err()

expect {
	base = 0x3000
	manifest = { id: 24, names: [{ id: 1, languages: [{ id: 1033, code_page: 65001, bytes: "<manifest/>".to_utf8() }] }] }
	ico = { directory: [16, 16, 0, 0, 1, 0, 32, 0, 2, 0, 0, 0], bytes: [1, 2] }
	tables = icon_resource_types([ico]).append(manifest)
	pe_input_resources(pack_resource_tree(tables, base), base) == Ok(tables)
}

expect parse_metadata("{\"display_name\":\"Reading List\"}").map_ok(|settings| settings.display_name) == Ok(Ok("Reading List"))
expect parse_metadata("{\"display_name\":\"bad/name\"}").is_err()
expect parse_metadata("{\"aumid\":\"Acme.TodoApp\"}").map_ok(|settings| settings.aumid) == Ok(Ok("Acme.TodoApp"))
expect parse_metadata("{\"aumid\":\"Single\"}").is_err()
expect parse_metadata("{\"aumid\":\"1Bad.App\"}").is_err()
expect ["", "Árbol", "A|B", "Reserved [X]", "CON", "Ends in space "].all(|name| !valid_display_name(name))

expect {
	old = { id: 10, names: [{ id: 1, languages: [{ id: 0, code_page: 0, bytes: [1, 2, 3] }] }] }
	title = display_name_resource("Reading List")
	match merge_resources([old], [title]) {
		Ok(resources) => pe_input_resources(pack_resource_tree(resources, 4096), 4096) == Ok([{ id: 10, names: old.names.concat(title.names) }])
		Err(_) => Bool.False
	}
}

expect merge_resources([display_name_resource("One")], [display_name_resource("Two")]).is_err()

expect spec_parse("test.scm", "(test \"a\" (steps (fill (within (window \"Main\") (within (dialog \"Notes\") (text-area \"Notes\"))) \"draft\") (dismiss (dialog \"Notes\")) (screenshot (window \"Main\") \"frame\") (close-window (window \"Main\")) (expect-exit)))").is_ok()

## `resize-window` accepts positive DIP client dimensions in 1..=16384 and rejects invalid sizes.
expect {
	valid = spec_parse("responsive.scm", "(test \"a\" (steps (resize-window 800 700) (resize-window 520 700)))")
	invalid = [
		"(test \"a\" (steps (resize-window 0 700)))",
		"(test \"a\" (steps (resize-window 800 0)))",
		"(test \"a\" (steps (resize-window 16385 700)))",
		"(test \"a\" (steps (resize-window 800)))",
		"(test \"a\" (steps (resize-window \"800\" \"700\")))",
	]
	match valid {
		Ok(scenario) => scenario.steps.map(|step| (step.op, step.fields)) == [("resize-window", ["800", "700"]), ("resize-window", ["520", "700"])]
		Err(_) => Bool.False
	}
		and invalid.all(|source| spec_parse("responsive.scm", source).is_err())
}

expect {
	invalid = [
		"(test \"a\" (steps (expect-exit) (wait 1)))",
		"(test \"a\" (steps (expect-exit) (expect-exit)))",
		"(test \"a\" (steps (close-window (dialog \"Notes\"))))",
		"(test \"a\" (steps (screenshot (button \"Open\") \"image\")))",
		"(test \"a\" (steps (expect-visible (window \"\"))))",
		"(test \"a\" (steps (click (within (button \"Open\") (window \"Main\")))))",
	]
	invalid.all(|source| spec_parse("test.scm", source).is_err())
}

expect spec_parse("input.scm", "(test \"a\" (steps (pointer-down (image \"Preview\") 2500 5000) (pointer-move (image \"Preview\") outside 7500 5000) (pointer-up (image \"Preview\") outside) (key-press (slider \"Value\") \"ArrowRight\") (expect-slider (slider \"Value\") -9) (expect-visible (range-slider \"Price\")) (set-range (range-slider \"Price\") 10 80) (expect-range (range-slider \"Price\") 10 80)))").is_ok()

expect {
	invalid = [
		"(test \"a\" (steps (pointer-down (image \"Preview\") -1 0)))",
		"(test \"a\" (steps (pointer-move (image \"Preview\"))))",
		"(test \"a\" (steps (pointer-up (image \"Preview\") outside outside)))",
		"(test \"a\" (steps (key-press (image \"Preview\") \"Tab\")))",
		"(test \"a\" (steps (key-press (test-id \"graph\") \"Ctrl+\")))",
		"(test \"a\" (steps (key-press (test-id \"graph\") \"Meta+ArrowUp\")))",
		"(test \"a\" (steps (key-press (test-id \"graph\") \"ctrl+ArrowUp\")))",
		"(test \"a\" (steps (set-slider (slider \"Value\") 2147483648)))",
	]
	invalid.all(|source| spec_parse("input.scm", source).is_err())
}

## Key presses also name activation keys, the canvas zoom keys and
## modifier combinations, and lower to the locator and the key.
expect {
	source =
		\\(test "keys"
		\\  (steps
		\\    (key-press (test-id "graph") "Enter")
		\\    (key-press (test-id "graph") "+")
		\\    (key-press (test-id "graph") "Ctrl++")
		\\    (key-press (test-id "graph") "Ctrl+Shift+ArrowUp")))
	actual = match spec_parse("keys.scm", source) {
		Ok(scenario) => scenario.steps.map(|step| (step.op, step.fields))
		Err(issue) => [("error", [issue.message])]
	}
	expected = [
		("key-press", ["1", "test-id", "graph", "Enter"]),
		("key-press", ["1", "test-id", "graph", "+"]),
		("key-press", ["1", "test-id", "graph", "Ctrl++"]),
		("key-press", ["1", "test-id", "graph", "Ctrl+Shift+ArrowUp"]),
	]
	actual == expected
}

## Canvas gestures lower to a locator, permille positions and their amounts.
expect {
	source =
		\\(test "chart"
		\\  (steps
		\\    (wheel (test-id "chart") 500 500 0 48)
		\\    (ctrl-wheel (test-id "chart") 250 750 -2)
		\\    (pinch (test-id "chart") 500 500 1.5)
		\\    (drag (test-id "chart") 100 500 900 500 10)
		\\    (expect-canvas-pixel (test-id "chart") 4 8 "#1080F0" 2)))
	actual = match spec_parse("chart.scm", source) {
		Ok(scenario) => scenario.steps.map(|step| (step.op, step.fields))
		Err(issue) => [("error", [issue.message])]
	}
	expected = [
		("wheel", ["1", "test-id", "chart", "500", "500", "0", "48"]),
		("ctrl-wheel", ["1", "test-id", "chart", "250", "750", "-2"]),
		("pinch", ["1", "test-id", "chart", "500", "500", "1.5"]),
		("drag", ["1", "test-id", "chart", "100", "500", "900", "500", "10"]),
		("expect-canvas-pixel", ["1", "test-id", "chart", "4", "8", "#1080F0", "2"]),
	]
	actual == expected
}

## Canvas gestures reject positions outside the box, bad scales and step counts.
expect {
	invalid = [
		"(test \"a\" (steps (wheel (test-id \"c\") 1001 0 0 48)))",
		"(test \"a\" (steps (wheel (test-id \"c\") 0 0 48)))",
		"(test \"a\" (steps (ctrl-wheel (test-id \"c\") 0 0 1.5)))",
		"(test \"a\" (steps (pinch (test-id \"c\") 500 500 0)))",
		"(test \"a\" (steps (pinch (test-id \"c\") 500 500 big)))",
		"(test \"a\" (steps (drag (test-id \"c\") 0 0 1000 1000 0)))",
		"(test \"a\" (steps (expect-canvas-pixel (test-id \"c\") 0 0 \"#000000\" 256)))",
	]
	invalid.keep_if(|source| spec_parse("bad-chart.scm", source).is_ok()) == []
}

## Virtual scroll and in-scene drag-drop spec steps lower to the expected operations and reject invalid placements or negative indices.
expect {
	source =
		\\(test "virtual-dnd"
		\\  (steps
		\\    (scroll-to-index (test-id "grid") 50000)
		\\    (expect-window (test-id "grid") 49994 22 100000)
		\\    (drag-drop (test-id "row-1") (test-id "row-2") before)
		\\    (drag-drop (test-id "col-a") (test-id "col-b") after)
		\\    (drag-drop (test-id "node-1") (test-id "folder-2") inside)))
	actual = match spec_parse("virtual-dnd.scm", source) {
		Ok(scenario) => scenario.steps.map(|step| (step.op, step.fields))
		Err(issue) => [("error", [issue.message])]
	}
	expected = [
		("scroll-to-index", ["1", "test-id", "grid", "50000"]),
		("expect-window", ["1", "test-id", "grid", "49994", "22", "100000"]),
		("drag-drop", ["1", "test-id", "row-1", "1", "test-id", "row-2", "before"]),
		("drag-drop", ["1", "test-id", "col-a", "1", "test-id", "col-b", "after"]),
		("drag-drop", ["1", "test-id", "node-1", "1", "test-id", "folder-2", "inside"]),
	]
	invalid = [
		"(test \"a\" (steps (scroll-to-index (test-id \"g\") -1)))",
		"(test \"a\" (steps (expect-window (test-id \"g\") 0 10)))",
		"(test \"a\" (steps (drag-drop (test-id \"a\") (test-id \"b\") onto)))",
	]
	actual == expected and invalid.keep_if(|bad| spec_parse("bad-vdnd.scm", bad).is_ok()) == []
}

## Bare and located files/folder steps lower to the expected operations and locator fields.
expect {
	source =
		\\(test "pickers"
		\\  (steps
		\\    (files "tests/fixtures/a.txt" "tests/fixtures/b.txt")
		\\    (files (file-button "Add Import Files") "tests/fixtures/a.csv")
		\\    (files (within (dialog "Import") (file-button "Choose")) "tests/fixtures/x.csv" "tests/fixtures/y.csv")
		\\    (folder)
		\\    (folder "tests/fixtures/photos")
		\\    (folder (folder-button "Pick Master Folder"))
		\\    (folder (within (dialog "Link Master Data") (folder-button "Pick Master Folder")) "tests/fixtures/master")))
	actual = match spec_parse("pickers.scm", source) {
		Ok(scenario) => scenario.steps.map(|step| (step.op, step.fields))
		Err(issue) => [("error", [issue.message])]
	}
	expected = [
		("files", ["tests/fixtures/a.txt", "tests/fixtures/b.txt"]),
		("files-at", ["1", "file-button", "Add Import Files", "tests/fixtures/a.csv"]),
		("files-at", ["2", "dialog", "Import", "file-button", "Choose", "tests/fixtures/x.csv", "tests/fixtures/y.csv"]),
		("folder", []),
		("folder", ["tests/fixtures/photos"]),
		("folder-at", ["1", "folder-button", "Pick Master Folder"]),
		("folder-at", ["2", "dialog", "Link Master Data", "folder-button", "Pick Master Folder", "tests/fixtures/master"]),
	]
	actual == expected
}

## Malformed located files/folder steps are rejected during spec parsing.
expect {
	invalid = [
		"(test \"a\" (steps (files (file-button \"Add\") \"\")))",
		"(test \"a\" (steps (files (file-button \"Add\") (file-button \"Other\"))))",
		"(test \"a\" (steps (files (unknown-kind \"Add\") \"tests/fixtures/a.txt\")))",
		"(test \"a\" (steps (folder (folder-button \"Pick\") \"\")))",
		"(test \"a\" (steps (folder (folder-button \"Pick\") \"a\" \"b\")))",
		"(test \"a\" (steps (folder (folder-button \"Pick\") 123)))",
		"(test \"a\" (steps (folder (within (folder-button \"Pick\") (dialog \"D\")) \"dir\")))",
	]
	invalid.keep_if(|source| spec_parse("bad-pickers.scm", source).is_ok()) == []
}

## Setup (env "KEY" "VALUE") lowers to setup-env and allows empty values.
expect {
	source =
		\\(test "env"
		\\  (setup
		\\    (env "APP_EXPERIMENTAL_FEATURES" "1")
		\\    (env "APP_EMPTY" ""))
		\\  (steps
		\\    (expect-visible (window "Main"))))
	actual = match spec_parse("env.scm", source) {
		Ok(scenario) => scenario.steps.map(|step| (step.op, step.fields))
		Err(issue) => [("error", [issue.message])]
	}
	actual == [
		("setup-env", ["APP_EXPERIMENTAL_FEATURES", "1"]),
		("setup-env", ["APP_EMPTY", ""]),
		("expect-visible", ["1", "window", "Main"]),
	]
}

## Setup (env ...) rejects empty names, '=' in names, wrong shapes and ASCII case-insensitive duplicates.
expect {
	invalid = [
		"(test \"a\" (setup (env \"\" \"1\")) (steps (expect-visible (window \"Main\"))))",
		"(test \"a\" (setup (env \"A=B\" \"1\")) (steps (expect-visible (window \"Main\"))))",
		"(test \"a\" (setup (env \"APP_FLAG\")) (steps (expect-visible (window \"Main\"))))",
		"(test \"a\" (setup (env APP_FLAG \"1\")) (steps (expect-visible (window \"Main\"))))",
		"(test \"a\" (setup (env \"APP_FLAG\" 1)) (steps (expect-visible (window \"Main\"))))",
		"(test \"a\" (setup (env \"APP_FLAG\" \"1\") (env \"APP_FLAG\" \"2\")) (steps (expect-visible (window \"Main\"))))",
		"(test \"a\" (setup (env \"APP_FLAG\" \"1\") (env \"app_flag\" \"2\")) (steps (expect-visible (window \"Main\"))))",
	]
	invalid.keep_if(|source| spec_parse("bad-env.scm", source).is_ok()) == []
}

## RGEO v1 header validation checks magic, version, coord_kind, lod_count, flags/index consistency, reserved word, and minimum size.
expect {
	# Build a valid 60-byte RGEO v1 header: magic "RGEO", version=1, coord_kind=0, lod_count=1, flags=0, index_len=0, reserved=0.
	mk_header = |ver, coord, lods, flags, idx_len, res|
		"RGEO".to_utf8()
			.concat([ver, coord, lods, flags])
			.concat(List.repeat(0.U8, 44))
			.concat([idx_len, 0, 0, 0, res, 0, 0, 0])
	valid_no_idx = mk_header(1, 0, 1, 0, 0, 0)
	valid_with_idx = mk_header(1, 1, 4, 1, 16, 0)
	bad_ver = mk_header(2, 0, 1, 0, 0, 0)
	bad_coord = mk_header(1, 2, 1, 0, 0, 0)
	bad_lods_0 = mk_header(1, 0, 0, 0, 0, 0)
	bad_lods_9 = mk_header(1, 0, 9, 0, 0, 0)
	bad_flags = mk_header(1, 0, 1, 2, 0, 0)
	bad_idx_mismatch = mk_header(1, 0, 1, 1, 0, 0)
	bad_reserved = mk_header(1, 0, 1, 0, 0, 1)
	rgeo_header_valid(72, valid_no_idx)
		and rgeo_header_valid(128, valid_with_idx)
		and !rgeo_header_valid(71, valid_no_idx)
		and !rgeo_header_valid(72, bad_ver)
		and !rgeo_header_valid(72, bad_coord)
		and !rgeo_header_valid(72, bad_lods_0)
		and !rgeo_header_valid(72, bad_lods_9)
		and !rgeo_header_valid(72, bad_flags)
		and !rgeo_header_valid(72, bad_idx_mismatch)
		and !rgeo_header_valid(72, bad_reserved)
		and asset_header("rgeo", 72, valid_no_idx)
}

## Spatial spec verbs (`shift-drag`, `alt-lasso`, `click-mark`, `expect-mark-count`, `expect-a11y-label`) parse cleanly.
expect {
	source =
		\\(test "spatial"
		\\  (steps
		\\    (shift-drag (test-id "map") 100 200 800 900 4)
		\\    (alt-lasso (test-id "map") 100 100 600 100 600 600)
		\\    (click-mark (test-id "map") "regions" 42)
		\\    (expect-mark-count (test-id "map") "regions" 12)
		\\    (expect-a11y-label (test-id "map") "regions" 42 "Tasmania")))
	actual = match spec_parse("spatial.scm", source) {
		Ok(scenario) => scenario.steps.map(|step| (step.op, step.fields))
		Err(issue) => [("error", [issue.message])]
	}
	actual == [
		("shift-drag", ["1", "test-id", "map", "100", "200", "800", "900", "4"]),
		("alt-lasso", ["1", "test-id", "map", "100", "100", "600", "100", "600", "600"]),
		("click-mark", ["1", "test-id", "map", "regions", "42"]),
		("expect-mark-count", ["1", "test-id", "map", "regions", "12"]),
		("expect-a11y-label", ["1", "test-id", "map", "regions", "42", "Tasmania"]),
	]
}

## Desktop integration spec verbs parse and validate arguments cleanly.
expect {
	valid = spec_parse(
		"desktop.scm",
		"(test \"desktop\" (setup (launch-url \"myapp://doc/1\") (launch-file \"sample.txt\")) (steps (move-window -120 40) (set-window-mode maximized) (expect-toast \"t1\" \"Due\") (expect-toast-count 1) (activate-toast \"t1\" \"open\") (dismiss-toast \"t2\" timed-out) (set-notification-status disabled-for-app) (stub-print ok 2 \"1-2\") (expect-printed \"Report\" 2 2) (expect-print-pixel 1 10 10 \"#FF0000\") (save-file-at \"out/chart.png\") (cancel-save-file) (second-instance \"myapp://doc/2\") (tray-click) (tray-restart-explorer) (expect-tray-tooltip \"Ready\") (set-clipboard-text \"hello\") (set-clipboard-image \"sample.png\")))",
	)
	invalid = [
		"(test \"a\" (setup (launch-url \"\")) (steps (await-work)))",
		"(test \"a\" (steps (set-window-mode invalid)))",
		"(test \"a\" (steps (set-notification-status bogus)))",
		"(test \"a\" (steps (stub-print ok 0)))",
		"(test \"a\" (steps (expect-print-pixel 0 1 1 \"#FFFFFF\")))",
		"(test \"a\" (steps (expect-print-pixel 1 1 1 \"red\")))",
		"(test \"a\" (steps (save-file-at \"\")))",
		"(test \"a\" (steps (cancel-save-file \"extra\")))",
		"(test \"a\" (steps (set-clipboard-image \"\")))",
	]
	valid.is_ok() and invalid.all(|source| spec_parse("desktop.scm", source).is_err())
}
