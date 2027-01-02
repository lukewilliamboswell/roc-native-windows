import cli.OsStr
import cli.Stderr
import cli.Stdout
import App
import Build
import Bundle
import Cases
import Ci
import Command
import Init
import Meta
import ObserveRun
import Package
import RecordRun
import SpecRun
import Star
import Variant
import VariantFiles

## Create, build, run, test and package a roc-native-windows app.
Windows := [].{

	run! : List(OsStr.OsStr) => Try({}, [Exit(I32)])
	run! = |raw| {
		parsed = match Windows.decode(raw) {
			Ok(given) => {
				args = if (given.first() == Ok("--")) given.drop_first(1) else given
				Command.parse(args)
			}
			Err(problem) => Err(problem)
		}
		outcome = match parsed {
			Ok(request) => Windows.execute!(request)
			Err(problem) => Err(BadArguments(problem))
		}
		match outcome {
			Ok({}) => Ok({})
			Err(problem) => {
				{ text, code } = Windows.explain(problem)
				Stderr.line!("windows: ${text}") ?? {}
				Err(Exit(code))
			}
		}
	}

	decode : List(OsStr.OsStr) -> Try(List(Str), [InvalidArgumentEncoding])
	decode = |raw| {
		var $args = []
		for item in raw {
			text = OsStr.to_str_try(item) ? |_| InvalidArgumentEncoding
			if text.to_utf8().contains(0) {
				return Err(InvalidArgumentEncoding)
			}
			$args = $args.append(text)
		}
		Ok($args)
	}

	execute! : Command.Request => Try({}, _)
	execute! = |request| {
		match Command.platform_override(request) {
			ReplacePlatform(value) => Stderr.line!("Using replacement platform ${Command.quote(value)}.")?
			DefaultPlatform => {}
		}
		match request {
			Help => Stdout.line!(Windows.usage)
			CommandHelp(command) => Stdout.line!(Windows.command_usage(command))
			Init(chosen) => Init.run!(chosen)
			Build(chosen) => match VariantFiles.select!(BuildCmd, chosen.config) {
				Ok(selection) => App.build!(chosen, selection).map_ok(|_| {})
				Err(problem) => Err(problem)
			}
			Run({ build, observing }) => match VariantFiles.select!(RunCmd, build.config) {
				Ok(selection) => App.run!(build, selection, observing)
				Err(problem) => Err(problem)
			}
			Dev(chosen) => match VariantFiles.select!(DevCmd, chosen.config) {
				Ok(selection) => App.dev!(chosen, selection)
				Err(problem) => Err(problem)
			}
			Test(chosen) => Cases.run!(chosen)
			Record(chosen) => RecordRun.run!(chosen)
			RecordFixtures(chosen) => RecordRun.run_fixtures!(chosen)
			Observe(chosen) => ObserveRun.run!(chosen).map_err(|problem| ObserveFailed(problem))
			Star(chosen) => Star.run!(chosen)
			Package(chosen) => match VariantFiles.select!(PackageCmd, chosen.config) {
				Ok(selection) => Package.run!(chosen, selection).map_ok(|_| {})
				Err(problem) => Err(problem)
			}
			CiPackage(chosen) => match VariantFiles.select!(CiPackageCmd, chosen.config) {
				Ok(selection) => Ci.package!(chosen, selection)
				Err(problem) => Err(problem)
			}
			CiRelease => Ci.release!()
			RgeoInfo(path) => App.rgeo_info!(path)
		}
	}

	usage : Str
	usage =
		\\${Command.tool_name} creates, builds, runs, tests and packages a roc-native-windows app.
		\\Run it from the app's directory:
		\\
		\\  ${Command.tool_name} init [DIR]           Create Aurora (media player) in DIR, or in this directory.
		\\  ${Command.tool_name} init --simple [DIR]  Create Counter with its artwork and specs.
		\\  ${Command.tool_name} build                Build the Windows EXE and copy assets/.
		\\  ${Command.tool_name} run                  Build it and start it on Windows.
		\\  ${Command.tool_name} dev                  Launch with Ctrl+R rebuild and relaunch on Windows.
		\\  ${Command.tool_name} test [NAME...]       Run Roc expects and Win32 behaviour specs.
		\\  ${Command.tool_name} record SPEC          Record a demo spec as GIF or PNG frames on Windows.
		\\  ${Command.tool_name} record-fixtures SPEC Record live process/TCP/job fixtures for a spec.
		\\  ${Command.tool_name} observe CAPTURE      Read a SQLite capture and report its health and timings.
		\\  ${Command.tool_name} star [--check]       Run roc-star suites under tests/star/.
		\\  ${Command.tool_name} package              Build and package an MSI installer or portable ZIP in dist/.
		\\  ${Command.tool_name} ci package           Package it in CI.
		\\  ${Command.tool_name} ci release           Attach dist/*.msi and dist/*.zip to the tag's GitHub release.
		\\  ${Command.tool_name} rgeo-info PATH       Inspect an RGEO v1 vector geometry file.
		\\
		\\init, build, run, dev, test and package take --platform PLATFORM.
		\\build, run, test, package and ci package take --target x64mingw|arm64mingw, --profile dev|size|speed and --config NAME.
		\\`${Command.tool_name} COMMAND --help` describes a command.
		\\
		\\This is roc-native-windows ${Bundle.version}, tested with Roc ${Bundle.roc_version}.

	command_usage : Str -> Str
	command_usage = |command| {
		description = match command {
			"init" =>
				\\Create Aurora (media player) or, with --simple, Counter, each with its tests.
				\\
				\\Usage: ${Command.init_usage}
			"build" =>
				\\Build a Windows EXE and copy assets/.
				\\
				\\Usage: ${Command.tool_name} build [--platform PLATFORM] [--target x64mingw|arm64mingw] [--profile dev|size|speed] [--config NAME] [--id ID] [--version VER] [--publisher PUB]
			"run" =>
				\\Build a Windows EXE and start it on Windows, with its output in this terminal.
				\\
				\\Usage: ${Command.tool_name} run [--observe[=SETTINGS]] [--platform PLATFORM] [--target x64mingw|arm64mingw] [--profile dev|size|speed] [--config NAME] [--id ID] [--version VER] [--publisher PUB]
			"dev" =>
				\\Launch a Roc dev build on Windows. Press Ctrl+R in the app to rebuild and relaunch.
				\\
				\\Usage: ${Command.tool_name} dev [--observe[=SETTINGS]] [--platform PLATFORM] [--target x64mingw|arm64mingw] [--config NAME]
			"test" =>
				\\Run Roc expects and the app's Win32 behaviour specs.
				\\With `--observe`, completeness, native work, and growth checks always run; timing freeze budgets are judged with `--profile speed` or `--profile size`.
				\\
				\\Usage: ${Command.tool_name} test [--observe[=SETTINGS]] [--platform PLATFORM] [--check | --update | --metrics] [--profile dev|size|speed] [--target x64mingw|arm64mingw] [--config NAME] [--specs DIR] [--skip-expects] [--screenshot-on-failure] [--stage-native] [NAME...]
			"record" =>
				\\Record a demo spec on Windows.
				\\
				\\Usage: ${Command.tool_name} record SPEC [--format gif|png] [--config NAME] [--target x64mingw|arm64mingw]
			"record-fixtures" =>
				\\Run a spec's named programs and endpoints for real on Windows and write its fixtures.
				\\
				\\Usage: ${Command.tool_name} record-fixtures SPEC [--config NAME] [--target x64mingw|arm64mingw] [--allow-host HOSTS]
			"observe" =>
				\\Read a finished observatory capture using the embedded query pack.
				\\
				\\Usage: ${Command.tool_name} observe CAPTURE [QUERY | compare OTHER | growth MEDIUM LARGE | --seq SEQ]
				\\       ${Command.tool_name} observe --judge CAPTURE SPEC [CAPTURE SPEC...]
				\\       ${Command.tool_name} observe --list
			"star" =>
				\\Check pure Roc with the app's roc-star suites.
				\\
				\\Usage: ${Command.tool_name} star [--check | --time SECONDS] [TARGET...]
				\\       ${Command.tool_name} star --growth
				\\
				\\${Command.star_platforms}
			"package" =>
				\\Build a Windows app and create an MSI installer or portable ZIP in dist/.
				\\
				\\Usage: ${Command.tool_name} package [--format msi|zip] [--platform PLATFORM] [--target x64mingw|arm64mingw] [--profile dev|size|speed] [--config NAME] [--id ID] [--version VER] [--publisher PUB]
			"ci" =>
				\\Package the app in a CI run and attach artifacts to a GitHub release.
				\\
				\\Usage: ${Command.tool_name} ci package [--format msi|zip] [--target x64mingw|arm64mingw] [--profile dev|size|speed] [--config NAME] [--id ID] [--version VER] [--publisher PUB]
				\\       ${Command.tool_name} ci release
			"rgeo-info" =>
				\\Inspect an RGEO v1 file: feature/vertex counts, LOD table, index, and bounds.
				\\
				\\Usage: ${Command.tool_name} rgeo-info PATH
			_ => return Windows.usage
		}
		"${description}\n\nThis is roc-native-windows ${Bundle.version}, tested with Roc ${Bundle.roc_version}."
	}

	explain : _ -> { text : Str, code : I32 }
	explain = |problem|
		match problem {
			BadArguments(arguments) => Command.explain(arguments)
			BadExecutable(reason) => { code: 1, text: "Roc did not produce a usable Windows executable (${reason})." }
			MissingExecutable(path) => { code: 1, text: "Roc did not produce the executable at ${path}." }
			MissingEntry => { code: 1, text: "Expected src/main.roc or main.roc in the current directory." }
			SpecProblem(location, detail) => { code: 1, text: "${location}: ${detail}" }
			SpecSuiteFailed(count) => { code: 1, text: "${count.to_str()} native scenarios failed." }
			UnknownSpecs({ unknown, known }) => { code: 2, text: "test could not find ${Command.names(unknown)} (available spec names without .scm are ${if (known.is_empty()) "none" else Command.names(known)})." }
			RecordRequiresWindows => { code: 1, text: "Recording requires a Windows x64 or ARM64 machine." }
			RunRequiresWindows => { code: 1, text: "Running the app requires a Windows x64 or ARM64 machine. You can use `build` here." }
			DevRequiresWindows => { code: 1, text: "Dev requires a Windows x64 or ARM64 machine. You can use `build` here." }
			CompilerMissing(compiler) => { code: 1, text: "Could not find ${compiler}. Put Roc on PATH or set ROC_WINDOWS_ROC." }
			PackagerMissing(helper) => { code: 1, text: "Could not find ${helper}. Put roc-windows-msi on PATH or set ROC_WINDOWS_MSI to its path." }
			DownloadFailed(url, reason) => { code: 1, text: "Could not download ${url} (${reason})." }
			DownloadDigest(url) => { code: 1, text: "The download from ${url} did not match the release checksum." }
			ChildFailed(step, status) => { code: 1, text: "The ${step} command failed (${status})." }
			ExpectedDirectory(path) => { code: 1, text: "Expected a directory at ${path}." }
			InvalidAsset(path) => { code: 1, text: "Expected a regular file or directory with a Windows-safe name at ${path}." }
			InvalidAssetCatalog(detail) => { code: 1, text: "${Build.asset_manifest}: ${detail}." }
			InvalidAssetData(path, detail) => { code: 1, text: "Asset ${path}: ${detail}." }
			InvalidOutput(path) => { code: 1, text: "Expected a regular file at ${path}." }
			InvalidManifest(detail) => { code: 1, text: "${Meta.file}: ${detail}." }
			InvalidIcon(path, detail) => { code: 1, text: "Application icon ${path}: ${detail}." }
			BuildRecovery(path) => { code: 1, text: "Could not restore the previous build. It is saved at ${path}." }
			ArchiveFailed(why) => { code: 1, text: "Could not create a ZIP archive (${why})." }
			InitConflict(path) => { code: 1, text: "Refusing to overwrite ${path}." }
			MissingPlatform(path) => { code: 1, text: "Could not find the platform at ${path}. Pass --platform or set ROC_WINDOWS_PLATFORM." }
			InvalidPlatform(path) => { code: 1, text: "Cannot put ${path} in a Roc app header." }
			DifferentDrive => { code: 1, text: "Place the app on the same drive as the local platform or use a platform URL." }
			NoPlatformInHeader => { code: 1, text: "Declare a platform in the app header of src/main.roc to use `--platform`." }
			NoReleaseVersion(ref) => { code: 1, text: "ci package needs a version, and this run has none: it is for ${Command.quote(ref)}, not a tag such as v1.0.0." }
			NotATag(ref) => { code: 1, text: "ci release attaches packages to a pushed tag's release, and this run is for ${ref}." }
			NoRepository => { code: 1, text: "ci release needs GITHUB_REPOSITORY." }
			GhMissing => { code: 1, text: "ci release uploads with GitHub's gh, which is not on PATH." }
			NoPackages => { code: 1, text: "There is no .msi or .zip in ${Package.dist}/ to attach: run `ci package` first." }
			ObserveFailed(error) => { code: 1, text: Command.explain_observe(error) }
			NoStarSuite(path) => { code: 1, text: "There is no ${path} here, so star has no suite to run." }
			StarNotHere => { code: 1, text: Command.star_platforms }
			StarStepFailed(command) => { code: 1, text: "`${command}` failed, with its report above." }
			UnknownStarTargets({ unknown, known }) => { code: 2, text: "star could not find ${Command.names(unknown)} in tests/star/correctness.roc (available targets are ${if (known.is_empty()) "none" else Command.names(known)})." }
			NoStarTargets => { code: 1, text: "tests/star/correctness.roc has no targets for this mode." }
			StarWrongMode({ selected, allowed }) => { code: 2, text: "star cannot run ${Command.names(selected)} in this mode (available targets are ${if (allowed.is_empty()) "none" else Command.names(allowed)})." }
			StarFailed({ failed, reports }) => {
				kept = if (reports.is_empty()) "with its report above" else "and kept what replays them in ${Str.join_with(reports, " and ")}"
				{ code: 1, text: "roc-star reported failures for ${Command.names(failed)}, ${kept}." }
			}
			InvalidVariant({ name, available }) => { code: 2, text: "Invalid config variant ${Command.quote(name)} (${Command.variants(available)})." }
			UnknownVariant({ name, available }) => { code: 1, text: "Config variant ${Command.quote(name)} is unavailable (${Command.variants(available)})." }
			PackageDevelopmentVariant(name) | DevelopmentVariant(name) => { code: 1, text: "Packaging refuses the development config variant ${Command.quote(name)}, so choose a shipping variant." }
			UnsafeVariantFile(path) => { code: 1, text: "Config path ${Command.quote(path)} is unsafe or does not resolve to a file inside its variant." }
			MissingVariantFiles(paths) => { code: 1, text: "Copy the matching example files to ${Command.names(paths)} before using this config variant." }
			VariantIo(detail) => { code: 1, text: "Config selection failed (${Command.quote(detail)})." }
			VariantBusy => { code: 1, text: "Another config selection holds config/.selected.lock, so retry after it finishes." }
			UnmanagedSelection => { code: 1, text: "Move config/selected aside before building because it has no valid tool stamp." }
			VariantRestoreFailed => { code: 1, text: "Could not restore config/selected from config/.selected.lock/previous." }
			VariantReplaced(name) => { code: 1, text: "Another selection replaced config ${Command.quote(name)} during compilation, so rerun the command." }
			other => { code: 1, text: Str.inspect(other) }
		}
}

expect Command.commands.all(|command| Windows.command_usage(command).contains("Usage: ${Command.tool_name} ${command}") and Windows.command_usage(command).contains("roc-native-windows ${Bundle.version}"))
expect Windows.usage.contains("${Command.tool_name} init") and Windows.usage.contains("${Command.tool_name} observe") and Windows.usage.contains("${Command.tool_name} star")
