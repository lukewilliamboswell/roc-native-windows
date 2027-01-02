import cli.Cmd
import cli.Duration
import cli.Env
import cli.OsStr
import cli.Path
import App
import Build
import BuildProfile
import Icon
import Observing
import PlatformOverride
import Spec
import SpecFile
import VariantFiles

## Load, expand (including 3-size `@SMALL`/`@MEDIUM`/`@LARGE`), stage, and execute Windows specs.
SpecRun := [].{

	ScenarioRunError : [
		PrepareSpecsDirFailed(Str),
		CreateArtifactDirFailed(Str),
		ResolveArtifactDirFailed(Str),
		WritePlanFailed(Str),
		RunFailed({ detail : Str, artifact_note : Str }),
		InspectRecordingFailed(Str),
		MissingRecordingArtifact,
		ScenarioFailed({ status : Str, explanation : Str, artifact_note : Str }),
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
		ScenarioFailed({ status, explanation, artifact_note }) => "Native scenario failed (${status}): ${explanation}${artifact_note}"
	}

	runs! : Str => List(Str)
	runs! = |path|
		match SpecRun.load!(path) {
			Ok({ parsed: Ok({ sizes: Each({ small, medium, large, .. }), .. }), .. }) =>
				[small, medium, large].map(|size| "${path.drop_suffix(".scm")}@${size.to_str()}.scm")
			_ => [path]
		}

	load! : Str => Try({ source : Str, parsed : Try(Spec.Scenario, Spec.SpecIssue) }, _)
	load! = |run| {
		source = Path.read_utf8!(Path.utf8(SpecFile.source_file(run)))?
		Ok({ source, parsed: SpecFile.parse(run, source) })
	}

	read_scenario! : Str => Try(Spec.Scenario, _)
	read_scenario! = |path| {
		{ parsed, .. } = SpecRun.load!(path)?
		parsed.map_err(|issue| SpecProblem("${path}:${issue.pos.line.to_str()}:${issue.pos.column.to_str()}", issue.message))
	}

	spec_executable! : Str, BuildProfile.Profile, PlatformOverride.Choice, VariantFiles.Selection => Try(Path.Path, _)
	spec_executable! = |target, profile, override, selection| {
		settings = App.metadata!()?
		built = App.build_with_metadata!(target, settings, ScenarioRunner(profile), override, selection)?
		Path.absolute!(Path.utf8("${built.dir}/${built.name}.exe"))
	}

	stage_plans! : Str, List(Spec.Scenario) => Try({}, _)
	stage_plans! = |dir, scenarios| {
		if (scenarios.is_empty()) return Ok({})
		plans = Path.utf8(dir)
		Path.create_all!(plans)?
		for scenario in scenarios {
			name = scenario_filename(scenario.path)
			if (!Icon.valid_asset_name(name)) return Err(SpecProblem(scenario.path, "Expected a Windows-safe scenario file name"))
			Path.write_bytes!(plans.join("${name}.plan"), Spec.spec_encode(scenario))?
		}
		Ok({})
	}

	run_scenario! : Path.Path, Spec.Scenario, Str, Bool, Observing.Observing, [Replaying, Recording(Str)] => Try({ artifacts : Str, observatory : Str }, ScenarioRunError)
	run_scenario! = |program, scenario, record_format, failure_screenshot, observing, record_fixtures| {
		(recording, allow_hosts) = match record_fixtures {
			Replaying => ("", "")
			Recording(hosts) => ("1", hosts)
		}
		App.ensure_dir!("build/specs") ? |issue| PrepareSpecsDirFailed(Str.inspect(issue))
		name = scenario_filename(scenario.path)
		stem = name.drop_suffix(".scm")
		prefix = if (Icon.valid_asset_name(stem)) stem else "scenario"
		directory = Env.create_temp_dir_in!(Path.utf8("build/specs"), "${prefix}-") ? |issue| CreateArtifactDirFailed(Str.inspect(issue))
		absolute = Path.absolute!(directory) ? |issue| ResolveArtifactDirFailed(Str.inspect(issue))
		plan = absolute.join("plan.bin")
		observatory_path = absolute.join("observatory.db").display()
		observe_setting = match observing {
			Unrecorded => ""
			Recorded(_) =>
				match Observing.host_variable(Observing.for_judging(Observing.with_destination(observing, observatory_path))) {
					Set(v) => v
					Cleared => ""
				}
		}
		plan_bytes = if observe_setting.is_empty() {
			Spec.spec_encode(scenario)
		} else {
			Spec.spec_encode_observed(scenario, { file: scenario.path, digest: SpecFile.digest(scenario) })
		}
		Path.write_bytes!(plan, plan_bytes) ? |issue| WritePlanFailed(Str.inspect(issue))
		base = Cmd.new(program.to_os_str())
			.env("ROC_WINDOWS_SPEC", plan.to_os_str())
			.env("ROC_WINDOWS_SPEC_OUT", absolute.to_os_str())
			.env("ROC_WINDOWS_SPEC_FILE", OsStr.from_str(scenario.path))
			.env("ROC_WINDOWS_SPEC_RECORD", OsStr.from_str(record_format))
			.env("ROC_WINDOWS_SPEC_FAILURE_SCREENSHOT", OsStr.from_str(if (failure_screenshot) "1" else ""))
			.env("ROC_WINDOWS_SPEC_RECORD_FIXTURES", OsStr.from_str(recording))
			.env("ROC_WINDOWS_SPEC_RECORD_ALLOW", OsStr.from_str(allow_hosts))
		recorded =
			if !observe_setting.is_empty() {
				base.env("ROC_HOST_OBSERVE", OsStr.from_str(observe_setting))
			} else {
				base.env("ROC_HOST_OBSERVE", OsStr.from_str("")).env("ROC_HOST_OBSERVE_DETAIL", OsStr.from_str(""))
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
		has_db = Path.is_file!(Path.utf8(observatory_path)) ?? Bool.False
		match (outcome.status, stdout.trim().split_on("\n").last().map_ok(Str.trim)) {
			(Exited(0), Ok("roc-windows-spec 1 done")) => {
				ready = recording_ready!(record_format, absolute) ? |issue| InspectRecordingFailed(Str.inspect(issue))
				if !ready {
					Err(MissingRecordingArtifact)
				} else {
					Ok({
						artifacts: if (entries.is_empty()) "" else absolute.display(),
						observatory: if (has_db) observatory_path else "",
					})
				}
			}
			_ => {
				details = [stderr, stdout.trim()].drop_if(Str.is_empty)
				explanation = if details.is_empty() {
					"the app exited without the completion marker for protocol 1"
				} else {
					Str.join_with(details, "\n  ")
				}
				Err(ScenarioFailed({ status: Str.inspect(outcome.status), explanation, artifact_note }))
			}
		}
	}

	is_demo! : Str => Bool
	is_demo! = |path|
		match Path.read_utf8!(Path.utf8(path)) {
			Ok(source) => Spec.spec_parse(path, source).map_ok(|parsed| parsed.mode == DemoMode) ?? Bool.False
			Err(_) => Bool.False
		}

	tests! : Str, List(Str) => List(Str)
	tests! = |dir, specs| {
		var $kept = []
		for spec in specs {
			if !SpecRun.is_demo!("${dir}/${spec}") {
				$kept = $kept.concat(SpecRun.runs!("${dir}/${spec}").map(|run| run.drop_prefix("${dir}/")))
			}
		}
		$kept
	}

	recorded_fixture_source : Str, Str -> Try(Path.Path, [NoArtifacts])
	recorded_fixture_source = |output, fixture|
		if (output.is_empty()) Err(NoArtifacts) else Ok(Path.utf8(output).join("fixtures").join(fixture))
}

scenario_filename : Str -> Str
scenario_filename = |path| path.replace_each("\\", "/").split_on("/").last() ?? ""

recording_ready! : Str, Path.Path => Try(Bool, _)
recording_ready! = |format, directory| match format {
	"gif" => Path.is_file!(directory.join("demo.gif"))
	"png" => Path.is_file!(directory.join("frame-0000.png"))
	_ => Ok(Bool.True)
}

expect SpecRun.recorded_fixture_source("", "tests/fixtures/git.run").is_err()
expect SpecRun.recorded_fixture_source("build/specs/tool-1", "tests/fixtures/git.run").map_ok(|path| path.display().replace_each("\\", "/")) == Ok("build/specs/tool-1/fixtures/tests/fixtures/git.run")
