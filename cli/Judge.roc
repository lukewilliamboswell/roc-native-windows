import SpecFile

## What checks.sql and findings.sql say about a recording, and what fails for
## it. A spec that `test` ran and one that the check gate ran are both judged
## here, by the same rules.
Judge := [].{

	## A row of findings.sql. `text` says all of it in one line.
	Finding : { verdict : Str, kind : Str, place : Str, turn_id : Str, measured : Str, times : Str, text : Str }

	## `problems` are the sentences that fail the spec. `unsure` is whether
	## another run could settle all of them. A sure failure stays one.
	Judgement : { findings : List(Finding), problems : List(Str), unsure : Bool }

	## What the caller knows besides the rows. `shared` is a runner that other
	## jobs share, such as in CI, where a freeze just over its limit only warns.
	## `judge_freezes` is False in unoptimized `--profile dev` builds so wall-clock
	## freeze targets do not fail dev test runs, while completeness, work,
	## stopped, and spec checks still fail.
	## `checks` are the rows of checks.sql, a rule and a sentence each.
	Context : { spec : Str, recorded : Str, checks : List(Str), shared : Bool, finished : Bool, judge_freezes : Bool }

	## Commands for one sqlite3 process, with a line of its own after each
	## answer, and the lines of each answer that the process printed.
	asked_apart : List(Str) -> List(Str)
	asked_apart = |commands| commands.map(|command| [command, ".print ${answer_end}"]).join()

	answers : Str -> List(List(Str))
	answers = |printed|
		printed.split_on("${answer_end}\n").drop_last(1).map(
			|answer| {
				text = answer.drop_suffix("\n")
				if (text.is_empty()) [] else text.split_on("\n")
			},
		)

	judge : List(Str), Context -> Judgement
	judge = |rows, { spec, recorded, checks, shared, finished, judge_freezes }| {
		var $found = []
		var $evidence = if (rows.is_empty()) ["The findings query returned nothing about its recording."] else []
		for row in rows {
			match Judge.read_row(row) {
				Ok({ status, reason, finding }) => {
					if status != "complete" and $evidence.is_empty() {
						$evidence = ["Its recording cannot be judged, because its evidence is ${status} (${reason})."]
					}
					$found = $found.concat(finding)
				}
				Err(BadRow) => {
					$evidence = ["The findings query returned the row ${Str.inspect(row)}."]
				}
			}
		}
		if !finished {
			stopped = $found.keep_if(|item| item.kind == "stopped")
			return { findings: stopped, problems: stopped.map(|item| item.text), unsure: Bool.False }
		}
		changed = if (recorded == spec) [] else if (recorded.is_empty()) ["Its recording does not name the spec it ran."] else ["The spec changed after it was recorded, so run it again."]
		failed = checks.map(|row| row.split_first("\t").map_ok(|{ after, .. }| after) ?? "The checks query returned the row ${Str.inspect(row)}.")
		broken = changed.concat(if (failed.is_empty()) $evidence else failed)
		if !changed.is_empty() or !$evidence.is_empty() {
			return { findings: [], problems: broken, unsure: Bool.False }
		}
		failing = $found.keep_if(|item| Judge.fails(item, { shared, judge_freezes }))
		{ findings: $found, problems: broken.concat(failing.map(|item| item.text)), unsure: broken.is_empty() and !failing.is_empty() and failing.all(|item| item.verdict == "unsure") }
	}

	with_growth : Judgement, { problems : List(Str), loose : List(SpecFile.LooseLimit) } -> Judgement
	with_growth = |alone, { problems, loose }| {
		grown = problems.map(|text| { verdict: "fails", kind: "growth", place: "", turn_id: "", measured: "", times: "", text })
		findings = alone.findings.concat(grown).concat(loose.map(|{ place, measure, to, text }| { verdict: "loose", kind: "growth", place, turn_id: "", measured: measure, times: to, text }))
		{ findings, problems: alone.problems.concat(problems), unsure: alone.unsure and problems.is_empty() }
	}

	fails : Finding, { shared : Bool, judge_freezes : Bool } -> Bool
	fails = |{ verdict, kind, .. }, { shared, judge_freezes }|
		if (kind == "freeze" and !judge_freezes) Bool.False else verdict == "fails" or ((verdict == "over" or verdict == "unsure") and !shared)

	read_row : Str -> Try({ status : Str, reason : Str, finding : List(Finding) }, [BadRow])
	read_row = |text|
		match text.split_on("\t") {
			[status, reason, verdict, kind, place, turn_id, _, measured, value, target, times, mostly, _, detail] => {
				short = detail.split_on(", first ").first() ?? detail
				said = match kind {
					"limit" => "limit at ${place}, ${measured}: ${detail}"
					"stopped" => "The app stopped during ${place}, after ${value}."
					_ => {
						size = "${kind} at ${place}: ${measured} ${value} of ${target}, mostly ${mostly} (${short})"
						if (verdict == "unsure") "Not sure about the ${size}" else size
					}
				}
				finding = if (verdict.is_empty()) [] else [{ verdict, kind, place, turn_id, measured, times, text: said }]
				Ok({ status, reason, finding })
			}
			_ => Err(BadRow)
		}

	lines : Str, Judgement -> List(Str)
	lines = |capture, { findings, problems, unsure }|
		findings.map(|item| Str.join_with([capture, "finding", item.verdict, item.kind, item.place, item.turn_id, item.measured, item.times, item.text], "\t"))
			.concat(problems.map(|problem| "${capture}\tproblem\t${problem}"))
			.append("${capture}\tjudged\t${if (unsure) "unsure" else if (problems.is_empty()) "passed" else "failed"}")
}

answer_end = "\u(1e)"

expect Judge.asked_apart(["a", "b"]) == ["a", ".print \u(1e)", "b", ".print \u(1e)"]
expect Judge.answers("13\n\u(1e)\n\u(1e)\nx\ty\nz\n\u(1e)\n") == [["13"], [], ["x\ty", "z"]]
expect Judge.answers("13\n\u(1e)\nx") == [["13"]]
expect Judge.answers("") == []

expect {
	freeze = |verdict| "complete\tok\t${verdict}\tfreeze\tevent 7\t9\t\twhole turn\t200.0 ms\t16 ms\t12.5\tlayout\t9.0\t4 allocations, first a, b"
	work = "complete\tok\tfails\twork\tsync 2\t3\t4\twindow work\t300\t256\t1.2\tper-node\t\tchanged 1 node, attr-apply 300"
	limit = "complete\tok\tfails\tlimit\tevent 9\t\t\twhole turn\t\t\t\t\t\tits limit names a turn that never ran"
	quiet = "complete\tok${Str.repeat("\t", 12)}"
	context = { spec: "a", recorded: "a", checks: [], shared: Bool.False, finished: Bool.True, judge_freezes: Bool.True }
	dev_context = { ..context, judge_freezes: Bool.False }
	jobs = { ..context, checks: ["worker\tOne job failed."] }
	text = "freeze at event 7: whole turn 200.0 ms of 16 ms, mostly layout (4 allocations)"
	work_text = "work at sync 2: window work 300 of 256, mostly per-node (changed 1 node, attr-apply 300)"
	limit_text = "limit at event 9, whole turn: its limit names a turn that never ran"
	problems = |rows, given| Judge.judge(rows, given).problems
	problems([quiet], context) == []
		and problems([freeze("fails")], context) == [text]
		and problems([freeze("fails")], { ..context, shared: Bool.True }) == [text]
		and problems([freeze("over")], context) == [text]
		and problems([freeze("over")], { ..context, shared: Bool.True }) == []
		and problems([freeze("unsure")], { ..context, shared: Bool.True }) == []
		and Judge.judge([freeze("unsure")], context).unsure
		and Judge.judge([freeze("unsure"), freeze("look"), freeze("accepted")], context).unsure
		and !Judge.judge([freeze("unsure"), freeze("fails")], context).unsure
		and !Judge.judge([freeze("unsure"), freeze("over")], context).unsure
		and !Judge.judge([freeze("unsure"), freeze("over")], { ..context, shared: Bool.True }).unsure
		and !Judge.judge([freeze("look")], context).unsure
		and problems([freeze("accepted"), freeze("look"), freeze("unneeded")], context) == []
		# In dev builds (`judge_freezes: Bool.False`), wall-clock freezes do not fail
		# while structural checks, work findings, missing limits, and partial evidence still fail.
		and problems([freeze("fails"), freeze("over"), freeze("unsure")], dev_context) == []
		and !Judge.judge([freeze("unsure")], dev_context).unsure
		and Judge.judge([freeze("fails")], dev_context).findings.len() == 1
		and problems([freeze("fails"), work], dev_context) == [work_text]
		and problems([freeze("fails"), limit], dev_context) == [limit_text]
		and problems([quiet], { ..dev_context, checks: ["gaps\tIts recording lost events."] }) == ["Its recording lost events."]
		and problems(["partial: 3 omitted\twhy${Str.repeat("\t", 12)}"], dev_context) == ["Its recording cannot be judged, because its evidence is partial: 3 omitted (why)."]
		and problems([quiet], { ..context, recorded: "b" }).len() == 1
		and problems([quiet], { ..context, recorded: "" }).len() == 1
		and problems([], context).len() == 1
		and problems([quiet], jobs) == ["One job failed."]
		and Judge.judge([freeze("unsure")], jobs) == { ..Judge.judge([freeze("unsure")], context), problems: ["One job failed.", "Not sure about the ${text}"], unsure: Bool.False }
		and problems([], jobs) == ["One job failed."]
		and problems([quiet], { ..jobs, checks: ["one cell"] }).len() == 1
		and problems([freeze("look"), "other"], context).len() == 1
		and problems(["partial: 3 omitted\twhy${Str.repeat("\t", 12)}"], context) == ["Its recording cannot be judged, because its evidence is partial: 3 omitted (why)."]
}
