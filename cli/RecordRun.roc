import cli.Path
import cli.Stdout
import App
import Record
import SpecRun
import Variant
import VariantFiles

## Record demo specs and live fixture recordings on Windows.
RecordRun := [].{

	run! : Record.Options => Try({}, _)
	run! = |{ path, format, config, target: requested }| {
		scenario = SpecRun.read_scenario!(path)?
		if (scenario.mode != DemoMode) return Err(SpecProblem(path, "Record requires a (demo ...) scenario"))
		own = App.windows_target!()
		if (own.is_empty()) return Err(RecordRequiresWindows)
		target = if (requested.is_empty()) own else requested
		option = if (config.is_empty()) DefaultVariant else ConfigName(config)
		selection = VariantFiles.select!(TestCmd, option)?
		program = SpecRun.spec_executable!(target, Dev, DefaultPlatform, selection)?
		{ artifacts, .. } = SpecRun.run_scenario!(program, scenario, Record.format_name(format), Bool.False, Unrecorded, Replaying) ? |detail| SpecProblem(path, SpecRun.format_scenario_run_error(detail))
		Stdout.line!("Recorded ${scenario.name} in ${artifacts}.")
	}

	run_fixtures! : Record.FixturesOptions => Try({}, _)
	run_fixtures! = |{ path, config, target: requested, allow_host }| {
		scenario = SpecRun.read_scenario!(path)?
		fixtures = Record.recorded_fixture_paths(scenario)
		if (fixtures.is_empty()) return Err(SpecProblem(path, "record-fixtures needs a (process-fixture ...), (tcp-fixture ...) or (job-inputs ...) in the spec's setup"))
		own = App.windows_target!()
		if (own.is_empty()) return Err(RecordRequiresWindows)
		target = if (requested.is_empty()) own else requested
		option = if (config.is_empty()) DefaultVariant else ConfigName(config)
		selection = VariantFiles.select!(TestCmd, option)?
		program = SpecRun.spec_executable!(target, Dev, DefaultPlatform, selection)?
		{ artifacts, .. } = SpecRun.run_scenario!(program, scenario, "", Bool.False, Unrecorded, Recording(allow_host)) ? |detail| SpecProblem(path, SpecRun.format_scenario_run_error(detail))
		for fixture in fixtures {
			copied = match SpecRun.recorded_fixture_source(artifacts, fixture) {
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
}
