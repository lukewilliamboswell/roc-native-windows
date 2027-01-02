import Spec

## Demo and fixture recording types and helpers.
Record := [].{
	RecordFormat : [Gif, Png]

	Options : { path : Str, format : RecordFormat, config : Str, target : Str }

	FixturesOptions : { path : Str, config : Str, target : Str, allow_host : Str }

	parse_demo : Str, Str -> Try(Spec.Scenario, [NotADemo(Str), InvalidDemo({ spec : Str, problem : Spec.SpecIssue })])
	parse_demo = |path, source| {
		parsed = Spec.spec_parse(path, source) ? |problem| InvalidDemo({ spec: path, problem })
		if parsed.mode == DemoMode {
			Ok(parsed)
		} else {
			Err(NotADemo(path))
		}
	}

	recorded_fixture_paths : Spec.Scenario -> List(Str)
	recorded_fixture_paths = |scenario|
		scenario.steps
			.keep_if(|step| ["setup-process-fixture", "setup-tcp-fixture", "setup-job-inputs"].contains(step.op))
			.keep_oks(|step| step.fields.last())

	format_name : RecordFormat -> Str
	format_name = |format| if (format == Gif) "gif" else "png"
}

expect Record.parse_demo("other.scm", "(test \"x\" (steps (wait 1)))") == Err(NotADemo("other.scm"))
expect
	Spec.spec_parse("tool.scm", "(test \"a\" (setup (process-fixture \"git\" \"tests/fixtures/git.run\") (process-fixture (asset \"tool\") \"tests/fixtures/tool.run\") (tcp-fixture \"localhost\" 389 \"tests/fixtures/bind.tcp\") (job-inputs \"tests/fixtures/bind.inputs\")) (steps (await-work)))")
		.map_ok(Record.recorded_fixture_paths)
		== Ok(["tests/fixtures/git.run", "tests/fixtures/tool.run", "tests/fixtures/bind.tcp", "tests/fixtures/bind.inputs"])
