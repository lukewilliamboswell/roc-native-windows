import Build
import Spec

## A spec's file and what is said about it, without effects: the names of its
## runs, the digest that a recording keeps, and the words for its problems.
SpecFile := [].{

	digest : Spec.Scenario -> Str
	digest = |scenario| Spec.digest(scenario)

	source_file : Str -> Str
	source_file = |run|
		match sized(run) {
			Ok({ path, .. }) => path
			Err(Whole) => run
		}

	run_size : Str -> I64
	run_size = |run| sized(run).map_ok(|named| named.size) ?? 0

	parse : Str, Str -> Try(Spec.Scenario, Spec.SpecIssue)
	parse = |run, source|
		match sized(run) {
			Ok({ path, size }) => Spec.spec_parse(path, source).map_ok(|scenario| Spec.at_size(scenario, size))
			Err(Whole) => Spec.spec_parse(run, source)
		}

	LooseLimit : { place : Str, measure : Str, to : Str, text : Str }

	loose_limit : Str -> Try(LooseLimit, [Fine])
	loose_limit = |row|
		match row.split_on("\t") {
			[_, _, "loose", step, _, _, _, count, _, _, _, growth, ceiling, to] => Ok({ place: "growth ${step}", measure: count, to, text: "the limit of ${count} at growth step ${step} is ${ceiling}, and it grew by ${growth}, so write ${to}" })
			_ => Err(Fine)
		}

	loose_bound : Str, Spec.Held -> Str
	loose_bound = |spec, { pos, name, most, count }| SpecFile.located(spec, { pos, message: "the bound of ${name} is ${most.to_str()}, and the most counted was ${count.to_str()}, so write ${count.to_str()}" })

	growth_problem : Str, Str -> Try(Str, [Fine])
	growth_problem = |spec, row|
		match row.split_on("\t") {
			[_, _, "ok", ..] | [_, _, "accepted", ..] | [_, _, "loose", ..] => Err(Fine)
			[_, _, "no work", step, line, action, ..] => Ok("${spec}:${line}: ${action} did nothing at one of its sizes, so its cost says nothing (growth step ${step})")
			[_, _, "unneeded", step, line, _, _, count, ..] => Ok("${spec}:${line}: ${count} needs no limit at growth step ${step}, so remove it")
			[_, evidence, "not comparable", step, _, action, ..] => Ok("${spec}: its three recordings are not complete runs of the same steps at three sizes, at growth step ${step} (${action}; ${evidence})")
			[_, _, "over", step, line, action, _, count, small, medium, large, _, most, ..] => Ok("${spec}:${line}: ${action} should take at most ${most} ${count} for each of the size, but ${count} went ${small}, ${medium}, ${large} (growth step ${step})")
			[_, _, _, step, line, action, declared, count, small, medium, large, growth, ..] => Ok("${spec}:${line}: ${action} should be ${declared}, but ${count} went ${small}, ${medium}, ${large} (growth ${growth}, growth step ${step})")
			_ => Ok("${spec}: unexpected growth row ${Str.inspect(row)}")
		}

	located : Str, Spec.SpecIssue -> Str
	located = |spec, { pos, message }| "${spec}:${pos.line.to_str()}:${pos.column.to_str()}: ${message}"

	tail : Str -> List(Str)
	tail = |stderr| {
		lines = stderr.trim().split_on("\n").keep_if(|line| !line.is_empty())
		if lines.is_empty() {
			[]
		} else {
			["  the app's standard error ended:"].concat(lines.take_last(12).map(|line| "    ${line}"))
		}
	}

	names : List(Str) -> List(Str)
	names = |files| files.keep_if(|name| name.ends_with(".scm")).sort_with(Build.compare_name_text)
}

sized : Str -> Try({ path : Str, size : I64 }, [Whole])
sized = |run| {
	parts = run.drop_suffix(".scm").split_on("@")
	match parts {
		[.. as before, last] if !before.is_empty() and !last.is_empty() and last.to_utf8().all(|byte| byte >= '0' and byte <= '9') => {
			size = I64.from_str(last) ? |_| Whole
			Ok({ path: "${Str.join_with(before, "@")}.scm", size })
		}
		_ => Err(Whole)
	}
}

expect sized("tests/specs/list@1000.scm") == Ok({ path: "tests/specs/list.scm", size: 1000 })
expect ["tests/specs/list.scm", "a@b/list.scm", "list@.scm"].all(|run| SpecFile.source_file(run) == run)

expect SpecFile.growth_problem("list.scm", "complete\tevery family is complete\tok\t1\t9\t(click)\tconstant\tattr-apply\t1\t1\t2\t0.0") == Err(Fine)
expect SpecFile.growth_problem("list.scm", "complete\tevery family is complete\tgrows\t2\t9\t(click)\tconstant\tattr-apply\t10\t40\t160\t1.0\t\t") == Ok("list.scm:9: (click) should be constant, but attr-apply went 10, 40, 160 (growth 1.0, growth step 2)")
expect SpecFile.growth_problem("list.scm", "complete\tevery family is complete\tover\t2\t9\t(click)\tlinear\tmain-wake\t10\t90\t160\t1.0\t2\t") == Ok("list.scm:9: (click) should take at most 2 main-wake for each of the size, but main-wake went 10, 90, 160 (growth step 2)")
expect {
	row = |verdict| "complete\tevery family is complete\t${verdict}\t2\t9\t(click)\tconstant\tattr-apply\t10\t40\t160\t1.0\t1.7\t1.1"
	SpecFile.growth_problem("list.scm", row("loose")) == Err(Fine)
		and SpecFile.loose_limit(row("accepted")) == Err(Fine)
		and SpecFile.loose_limit(row("loose")) == Ok({ place: "growth 2", measure: "attr-apply", to: "1.1", text: "the limit of attr-apply at growth step 2 is 1.7, and it grew by 1.0, so write 1.1" })
}
expect SpecFile.names(["b.scm", "a.scm", "notes.txt"]) == ["a.scm", "b.scm"]
expect SpecFile.located("tests/specs/a.scm", { pos: { line: 3, column: 5 }, message: "expected one (button \"+\"), saw none" }) == "tests/specs/a.scm:3:5: expected one (button \"+\"), saw none"
