import cli.Path
import cli.Stderr
import cli.Stdout
import App
import Build
import Command
import Judge
import Observe
import ObserveRun
import Observing
import Spec
import SpecFile
import SpecRun
import VariantFiles

## Select, validate, and run the app's expects and Win32 specs for `roc run windows test`.
Cases := [].{

	run! : Command.Tested => Try({}, _)
	run! = |chosen| {
		selection = VariantFiles.select!(TestCmd, chosen.config)?
		App.validate_app_inputs!()?
		entry = App.entry!()?
		replacements = App.replacement_args!(entry, chosen.override)?
		if chosen.mode == Parse {
			check_source!(entry, replacements, selection, chosen.expects, Bool.True)?
		} else if chosen.expects == RunExpects {
			check_source!(entry, replacements, selection, RunExpects, Bool.False)?
		} else {
			check_source!(entry, replacements, selection, SkipExpects, Bool.False)?
		}
		spec_dir = Path.utf8(chosen.specs)
		if !Path.is_dir!(spec_dir)? {
			return if (chosen.specs == "tests/specs") Ok({}) else Err(ExpectedDirectory(chosen.specs))
		}
		paths = discover_specs!(spec_dir, chosen.names)?
		if (paths.is_empty()) return Ok({})

		var $scenarios = []
		for path in paths {
			$scenarios = $scenarios.append(SpecRun.read_scenario!(path.display())?)
		}
		Stdout.line!("Validated ${paths.len().to_str()} spec files.")?
		if chosen.mode == Parse {
			return Ok({})
		}

		tests = $scenarios.keep_if(|scenario| scenario.mode == TestMode)
		demos = $scenarios.keep_if(|scenario| scenario.mode == DemoMode)
		own = App.windows_target!()
		if chosen.stage_native {
			if (tests.is_empty() and demos.is_empty()) return Ok({})
			settings = App.metadata!()?
			built = App.build_with_metadata!(chosen.target, settings, ScenarioRunner(chosen.profile), chosen.override, selection)?
			expanded_tests = tests.map(expand_sizes).join()
			SpecRun.stage_plans!("${built.dir}/plans", expanded_tests)?
			SpecRun.stage_plans!("${built.dir}/demo-plans", demos)?
			return Stdout.line!("Staged ${expanded_tests.len().to_str()} Win32 scenarios and ${demos.len().to_str()} demos in ${built.dir}.")
		}
		if (tests.is_empty()) return Ok({})
		if own.is_empty() {
			return Stdout.line!("${tests.len().to_str()} Win32 scenarios require a native test run on Windows.")
		}
		target = if (chosen.target.is_empty()) own else chosen.target
		program = SpecRun.spec_executable!(target, chosen.profile, chosen.override, selection)?
		expanded = tests.map(expand_sizes).join()
		var $failed = 0.U64
		var $observed_pairs = []
		for scenario in expanded {
			match SpecRun.run_scenario!(program, scenario, "", chosen.failure_shot == SaveFailureShot, chosen.observing, Replaying) {
				Ok({ artifacts, observatory }) => {
					Stdout.line!("PASS ${scenario.path}")?
					if !artifacts.is_empty() {
						Stdout.line!("  Artifacts in ${artifacts}")?
					}
					if !observatory.is_empty() {
						$observed_pairs = $observed_pairs.append({ capture: observatory, spec: scenario.path })
					}
				}
				Err(problem) => {
					$failed = $failed + 1
					Stderr.line!("FAIL ${scenario.path}\n  ${SpecRun.format_scenario_run_error(problem)}")?
				}
			}
		}
		if chosen.observing != Unrecorded and !$observed_pairs.is_empty() {
			judge_freezes = chosen.profile != Dev
			for { capture, spec } in $observed_pairs {
				judged = ObserveRun.judge_with!({ capture, spec, finished: Bool.True, judge_freezes }) ? |problem| ObserveFailed(problem)
				if !judge_freezes {
					for item in judged.findings {
						if item.kind == "freeze" and item.verdict != "look" and item.verdict != "accepted" {
							Stdout.line!("  info (dev build): ${item.text}")?
						}
					}
				}
				if !judged.problems.is_empty() {
					$failed = $failed + 1
					for line in Judge.lines(capture, judged) {
						Stderr.line!("  ${line}")?
					}
				}
			}
			for { file, small, medium, large } in Observe.sizes($observed_pairs) {
				{ problems, .. } = ObserveRun.growth!(file, { small, medium, large }) ? |problem| ObserveFailed(problem)
				if !problems.is_empty() {
					$failed = $failed + 1
					for problem in problems {
						Stderr.line!("  ${problem}")?
					}
				}
			}
			if !judge_freezes {
				Stdout.line!("Timing freeze budgets were not judged in a dev build. To judge timing budgets, rerun with `--profile speed`.")?
			}
		}
		Stdout.line!("Executed ${expanded.len().to_str()} Win32 scenarios. ${$failed.to_str()} failed.")?
		if ($failed == 0) Ok({}) else Err(SpecSuiteFailed($failed))
	}
}

check_source! : Str, List(Str), VariantFiles.Selection, [RunExpects, SkipExpects], Bool => Try({}, _)
check_source! = |entry, replacements, selection, expects, _check_only| {
	App.roc!(["check", entry], "check", replacements, selection)?
	if expects == RunExpects {
		App.roc!(["test", entry], "test", replacements, selection)?
	}
	Ok({})
}

discover_specs! : Path.Path, List(Str) => Try(List(Path.Path), _)
discover_specs! = |spec_dir, names| {
	all_paths = Path.list!(spec_dir)?.map(Path.display).keep_if(|path| path.ends_with(".scm")).sort_with(Build.compare_name_text)
	if names.is_empty() {
		return Ok(all_paths.map(Path.utf8))
	}
	known = all_paths.map(|path| (path.replace_each("\\", "/").split_on("/").last() ?? "").drop_suffix(".scm"))
	unknown = names.drop_if(|name| known.contains(name))
	if !unknown.is_empty() {
		return Err(UnknownSpecs({ unknown, known }))
	}
	Ok(names.map(|name| spec_dir.join("${name}.scm")))
}

expand_sizes : Spec.Scenario -> List(Spec.Scenario)
expand_sizes = |scenario|
	match scenario.sizes {
		Once => [scenario]
		Each({ small, medium, large, .. }) =>
			[small, medium, large].map(
				|size| {
					sized = Spec.at_size(scenario, size)
					{ ..sized, path: "${scenario.path.drop_suffix(".scm")}@${size.to_str()}.scm" }
				},
			)
	}
