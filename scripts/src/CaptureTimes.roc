import cli.Cmd
import cli.Env
import cli.OsStr
import cli.Path
import cli.Stdout
import Spec
import SpecCase
import SpecFile

## What the tool's judge says about each recording, and rises.sql against a
## recording of an earlier commit. This adds up their verdicts and prints them.
CaptureTimes := [].{

	## A finding of `cli/main.roc -- observe --judge`.
	Finding : { verdict : Str, kind : Str, place : Str, turn_id : Str, measured : Str, times : Str, text : Str }

	## What the tool said of one recording.
	Judgement : { findings : List(Finding), problems : List(Str), unsure : Bool }

	## A row of rises.sql.
	Rise : { verdict : Str, change : Str, turn_id : Str, what : Str, text : Str }

	## The recordings of one commit and build profile. `accepted` is whether
	## this commit has kept its own set, which accepts the work that rose.
	Kept : { path : Str, commit : Str, found : Bool, accepted : Bool }
	Earlier : [NothingKept, New, NotComparable(Str), OtherSchema({ was : Str, is : Str }), Compared(List(Rise))]

	## `broken` says why a recording could not be judged. `first` holds what
	## a first recording was not sure of, when the spec ran once more.
	Judged : { run : SpecCase.Recording, findings : List(Finding), problems : List(Str), unsure : Bool, earlier : Earlier, broken : List(Str), first : List(Str) }

	rises : Judged -> List(Rise)
	rises = |{ earlier, .. }| match earlier {
		Compared(rows) => rows
		_ => []
	}

	## What the tool's judge fails, and every time that rose.
	times : Judged -> List(Str)
	times = |judged|
		judged.problems.concat(CaptureTimes.rises(judged).keep_if(|rise| rise.verdict == "fails" and rise.change != "more work").map(|rise| rise.text))

	## What fails a run for these recordings. An update accepts the counts it
	## changes, as a kept set does, and nothing else.
	failures : List(Judged), { accepted : Bool, update : Bool } -> { sure : List(Str), rises : List(Str) }
	failures = |judged, { accepted, update }| {
		each = |texts| judged.map(|item| texts(item).map(|text| "${CaptureTimes.shown(item.run)}: ${text}")).join()
		{ sure: each(|item| item.broken).concat(each(CaptureTimes.times)), rises: if (accepted or update) [] else each(CaptureTimes.work) }
	}

	## Why the recording can't be read or trusted. A finding is no such reason.
	unjudged : Judged -> List(Str)
	unjudged = |{ findings, problems, broken, .. }| broken.concat(problems.drop_if(|text| findings.any(|item| item.text == text)))

	## Whether the recording is whole, so that other queries can read it.
	is_whole : Judged -> Bool
	is_whole = |judged| CaptureTimes.unjudged(judged).is_empty()

	## The counts of work that rose.
	work : Judged -> List(Str)
	work = |judged| CaptureTimes.rises(judged).keep_if(|rise| rise.verdict == "fails" and rise.change == "more work").map(|rise| rise.text)

	## Bounds and growth limits far above what was counted.
	loose : List(SpecCase.Kept), List(Judged) -> List({ file : Str, text : Str })
	loose = |kept, judged|
		by_file(kept).map(|{ file, runs }| loose_bounds(runs).map(|bound| { file, text: SpecFile.loose_bound(file, bound) })).join()
			.concat(judged.map(|item| CaptureTimes.loose_limits(item).map(|finding| { file: CaptureTimes.source_path(item.run), text: "${CaptureTimes.source_path(item.run)}: ${finding.text}" })).join())

	loose_limits : Judged -> List(Finding)
	loose_limits = |{ findings, .. }| findings.keep_if(|finding| finding.verdict == "loose")

	## The list of loose bounds, which ends with the command that lowers them.
	loose_text : List({ file : Str, text : Str }) -> Str
	loose_text = |bounds| {
		stages = [("examples", "examples/"), ("fixtures", "tests/"), ("bench", "bench/")].keep_if(|(_, parent)| bounds.any(|{ file, .. }| file.starts_with(parent))).map(|(stage, _)| stage)
		"Loose bounds, far above what was counted: ${bounds.len().to_str()}\n${Str.join_with(bounds.map(|{ text, .. }| "  ${text}"), "\n")}\n  To lower them, run `blueprint run check -- ${Str.join_with(stages, " ")} --update`."
	}

	furthest : Judged -> F64
	furthest = |item| item.findings.map(|finding| F64.from_str(finding.times) ?? 0).max() ?? 0

	shown : SpecCase.Recording -> Str
	shown = |run| "${run.example}/${run.spec}"

	## Whether two texts of a spec make the host do the same.
	same_steps : Str, Str -> Bool
	same_steps = |a, b|
		match (Spec.spec_parse("a.scm", a), Spec.spec_parse("b.scm", b)) {
			(Ok(before), Ok(after)) => before.sizes == after.sizes and before.steps == after.steps
			_ => Bool.False
		}

	## The spec's file, whichever of its sizes this run had.
	source_path : SpecCase.Recording -> Str
	source_path = |run| "${run.example}/${SpecFile.source_file(run.spec)}"

	git! : List(Str) => Try(Str, Str)
	git! = |args| Cmd.new("git").args(args.map(OsStr.from_str)).capture!().map_ok(Str.trim).map_err(|_| "git ${Str.join_with(args, " ")} failed.")

	## The tree of every file git tracks or would track, as it is now. It
	## leaves the checkout's own index alone.
	tree! : () => Try(Str, Str)
	tree! = || {
		index = CaptureTimes.git!(["rev-parse", "--path-format=absolute", "--git-path", "index"])?
		copy = "${CaptureTimes.git!(["rev-parse", "--show-toplevel"])?}/build/observatory.index"
		Path.create_all!(Path.utf8("build")) ? |_| "Could not create build/."
		Path.copy!(Path.utf8(index), Path.utf8(copy)) ? |_| "Could not copy the git index."
		var $tree = ""
		for args in [["add", "--all"], ["write-tree"]] {
			$tree = Cmd.new("git").args(args.map(OsStr.from_str)).env("GIT_INDEX_FILE", OsStr.from_str(copy)).capture!() ? |_| "git ${Str.join_with(args, " ")} failed."
		}
		_ = Path.delete!(Path.utf8(copy))
		Ok($tree.trim())
	}

	## Every worktree shares the sets in the Git directory.
	set! : Str, Str => Try(Kept, Str)
	set! = |revision, profile| {
		sets = CaptureTimes.git!(["rev-parse", "--path-format=absolute", "--git-common-dir"])?
		commit = CaptureTimes.git!(["rev-parse", "--short=8", revision])?
		path = "${sets}/observatory-sets/${commit}-${profile}"
		Ok({ path, commit, found: Path.is_dir!(Path.utf8(path)) ?? Bool.False, accepted: Bool.False })
	}

	## The set of the nearest earlier commit that has one. A checkout with
	## changes comes after its commit, and one without them is its commit.
	nearest! : Str => Try(Kept, Str)
	nearest! = |profile| {
		here = CaptureTimes.set!("HEAD", profile)?
		clean = CaptureTimes.git!(["status", "--porcelain"])?.is_empty()
		skip = if (clean) "1" else "0"
		for commit in CaptureTimes.git!(["log", "-n", "500", "--skip=${skip}", "--abbrev=8", "--format=%h"])?.split_on("\n") {
			path = here.path.replace_each("/${here.commit}-", "/${commit}-")
			if !commit.is_empty() and (Path.is_dir!(Path.utf8(path)) ?? Bool.False) {
				return Ok({ path, commit, found: Bool.True, accepted: clean and here.found })
			}
		}
		Ok({ ..here, found: Bool.False })
	}

	in_set : Kept, SpecCase.Recording -> Str
	in_set = |set, run| "${set.path}/${run.capture_path.replace_each("\\", "/").split_on("/").last() ?? ""}"

	## Compare a recording with the set's. An error means that nothing is
	## known, which is not the same as nothing having risen.
	compare! : Kept, SpecCase.Recording, Str => Try(Try(Earlier, Str), _)
	compare! = |set, run, source| {
		if !set.found {
			return Ok(Ok(NothingKept))
		}
		if !(Path.exists!(Path.utf8(CaptureTimes.in_set(set, run)))?) {
			return Ok(Ok(New))
		}
		# Opening a recording as immutable leaves no files beside it.
		before = "file:${CaptureTimes.in_set(set, run).replace_each("\\", "/").replace_each("%", "%25").replace_each("?", "%3f").replace_each("#", "%23")}?immutable=1"
		match CaptureTimes.git!(["show", "${set.commit}:${CaptureTimes.source_path(run)}"]) {
			Ok(earlier) if CaptureTimes.same_steps(earlier, source) => {}
			Ok(_) => return Ok(Ok(NotComparable("the spec's steps changed")))
			Err(_) => return Ok(Ok(NotComparable("${set.commit} has no such spec")))
		}
		schema = "SELECT value FROM metadata WHERE key = 'schema_version';"
		match (SpecCase.query!(before, schema), SpecCase.query!(run.capture_path, schema)) {
			(Ok(a), Ok(b)) if a != b => return Ok(Ok(OtherSchema({ was: a.first() ?? "missing", is: b.first() ?? "missing" })))
			_ => {}
		}
		sql = Str.join_with([Path.read_utf8!(Path.utf8("observatory/queries/targets.sql"))?, Path.read_utf8!(Path.utf8("observatory/queries/rises.sql"))?], "\n")
		Ok(
			match SpecCase.query!(before, "ATTACH '${run.capture_path.replace_each("'", "''")}' AS other;\n${sql}") {
				Ok(rows) => CaptureTimes.compared(rows)
				Err(message) => Err("rises.sql failed (${message})")
			},
		)
	}

	## The rows of rises.sql, read tab-separated.
	compared : List(Str) -> Try(Earlier, Str)
	compared = |rows| {
		if rows.is_empty() {
			return Err("rises.sql returned nothing")
		}
		var $rises = []
		for row in rows {
			match row.split_on("\t") {
				[status, reason, ..] if status != "complete" => return Err("the evidence to compare is ${status} (${reason})")
				[_, _, "", ..] => {}
				[_, _, "not comparable", _, _, _, reason, _, _] => return Ok(NotComparable(reason))
				[_, _, verdict, change, place, turn_id, what, was, now] => {
					$rises = $rises.append({ verdict, change, turn_id, what, text: "${change} at ${place}: ${what}${if (was.is_empty()) "" else " ${was} -> ${now}"}" })
				}
				_ => return Err("rises.sql returned the row ${Str.inspect(row)}")
			}
		}
		Ok(Compared($rises))
	}

	## Ask the app tool, which judges `test --observe` in the same way.
	judgements! : List(SpecCase.Recording) => Try(List(Judgement), _)
	judgements! = |runs| {
		if runs.is_empty() {
			return Ok([])
		}
		root = Env.cwd!()?.display().replace_each("\\", "/")
		folder = Path.utf8("${root}/build/query-pack")
		Path.create_all!(folder)?
		pairs = runs.map(|run| [run.capture_path, "${root}/${run.example}/${run.spec}"]).join()
		output = Cmd.new("roc").cwd(folder).args(["${root}/cli/main.roc", "--", "observe", "--judge"].concat(pairs).map(OsStr.from_str)).run!()?
		rows = Str.from_utf8_lossy(output.stdout_bytes).replace_each("\r\n", "\n").split_on("\n")
		missing = "The app tool did not judge it (${Str.from_utf8_lossy(output.stderr_bytes).trim()})."
		Ok(runs.map(|run| CaptureTimes.judgement(rows, run.capture_path, missing)))
	}

	## The rows of one recording, which end with its verdict. Without that
	## row nothing is known, so it fails.
	judgement : List(Str), Str, Str -> Judgement
	judgement = |rows, capture, missing| {
		var $found = []
		var $problems = []
		var $verdict = ""
		for text in rows {
			match text.split_on("\t") {
				[path, "finding", verdict, kind, place, turn_id, measured, multiple, said] if path == capture => {
					$found = $found.append({ verdict, kind, place, turn_id, measured, times: multiple, text: said })
				}
				[path, "problem", said] if path == capture => {
					$problems = $problems.append(said)
				}
				[path, "judged", verdict] if path == capture => {
					$verdict = verdict
				}
				_ => {}
			}
		}
		agrees = ($verdict == "passed" and $problems.is_empty()) or (["failed", "unsure"].contains($verdict) and !$problems.is_empty())
		{ findings: $found, problems: if (agrees) $problems else $problems.append(missing), unsure: $verdict == "unsure" }
	}

	judge! : Kept, SpecCase.Recording, Judgement => Try(Judged, _)
	judge! = |set, run, { findings, problems, unsure }| {
		source = Path.read_utf8!(Path.utf8(CaptureTimes.source_path(run)))?
		earlier = CaptureTimes.compare!(set, run, source)?
		broken = match earlier {
			Err(message) => ["${message}, so ${run.capture_path} was not judged"]
			Ok(_) => []
		}
		Ok({ run, findings, problems, unsure, earlier: earlier ?? NotComparable("it could not be read"), broken, first: [] })
	}

	## Each text once, with the number of specs that said it.
	counted : List(Str) -> List(Str)
	counted = |texts| texts.fold([], |seen, text| if (seen.contains(text)) seen else seen.append(text))
		.map(|text| "  ${texts.count_if(|other| other == text).to_str()} specs: ${text}")

	print! : Kept, List(Judged), List({ file : Str, text : Str }) => Try({}, _)
	print! = |set, judged, slack| {
		more = |rows| if (rows.is_empty()) "" else " and ${rows.len().to_str()} more"
		named = |choose| judged.map(|item| choose(item).map(|text| "  ${CaptureTimes.shown(item.run)}${text}")).join()
		fresh = named(|item| if (item.earlier == New) [""] else [])
		unlike = named(
			|item| match item.earlier {
				NotComparable(reason) => [": ${reason}"]
				_ => []
			},
		)
		schemas = judged.map(
			|item| match item.earlier {
				OtherSchema({ was, is }) => ["schema ${was} before and ${is} now, so no rise was judged. This run is the new baseline when it is kept"]
				_ => []
			},
		).join()
		first_of = |texts| match texts {
			[first, .. as rest] => [": ${first}${more(rest)}"]
			[] => []
		}
		rises_of = |verdict| named(|item| first_of(CaptureTimes.rises(item).keep_if(|rise| rise.verdict == verdict).map(|rise| rise.text)))
		looks = judged.map(|item| CaptureTimes.rises(item).keep_if(|rise| rise.verdict == "look").map(|rise| (CaptureTimes.shown(item.run), rise))).join()
		unshared = looks.keep_if(|(_, rise)| rise.change == "other counters").map(|(_, rise)| rise.what)
		counters = CaptureTimes.counted(unshared)
		findings_of = |verdict| named(|item| item.findings.keep_if(|finding| finding.verdict == verdict).map(|finding| ": ${finding.text}"))
		worst_first = judged.sort_with(|a, b| if (CaptureTimes.furthest(a) > CaptureTimes.furthest(b)) Before else if (CaptureTimes.furthest(a) < CaptureTimes.furthest(b)) After else Same)
		missed = worst_first.map(|item| first_of(item.findings.drop_if(|finding| ["limit", "growth"].contains(finding.kind)).map(|finding| finding.text)).map(|text| "  ${CaptureTimes.shown(item.run)}${text}")).join()
		gone = CaptureTimes.gone!(set)?
		compared_count = judged.count_if(
			|item| match item.earlier {
				Compared(_) => Bool.True
				_ => Bool.False
			},
		)
		if set.found {
			Stdout.line!("Compared ${compared_count.to_str()} of ${judged.len().to_str()} specs with ${set.path}: ${fresh.len().to_str()} new, ${(unlike.len() + schemas.len()).to_str()} not comparable, ${gone.len().to_str()} gone.")?
		} else {
			Stdout.line!("No earlier recordings to compare with, at ${set.path} or for an earlier commit.")?
		}
		for (title, lines) in [
			("Not comparable, because the capture schema changed", CaptureTimes.counted(schemas)),
			("Not comparable", unlike),
			("New, with no earlier recording", if (compared_count == 0) [] else fresh),
			("Gone", gone),
			("Over a time target (roc run windows observe CAPTURE findings)", missed),
			("Accepted by a limit in the spec, until its fix lands", findings_of("accepted")),
			("Risen since ${set.commit}${if (set.accepted) ", with more work accepted by this commit's own set" else ""} (roc run windows observe EARLIER compare CAPTURE)", rises_of("fails")),
			("As slow in ${set.commit}, and still to fix", rises_of("known")),
			("Requests answered in another order, or another number of jobs ran", looks.keep_if(|(_, rise)| rise.change != "other counters").map(|(name, rise)| "  ${name}: ${rise.text}")),
			("Counters that are not in both recordings, so not compared", counters),
			("Not sure at first, so the spec ran once more", named(|item| item.first.map(|text| ": ${text}"))),
			("Over a limit, which only warns on CI", findings_of("over")),
			("Fails", named(|item| CaptureTimes.times(item).map(|text| ": ${text}"))),
			("No longer near a freeze, so remove the limit", findings_of("unneeded")),
		] {
			if !lines.is_empty() {
				Stdout.line!("${title}: ${lines.len().to_str()}\n${Str.join_with(lines, "\n")}")?
			}
		}
		if !slack.is_empty() {
			Stdout.line!(CaptureTimes.loose_text(slack))?
		}
		Ok({})
	}

	## Each spec of the earlier commit that was recorded and no longer exists.
	gone! : Kept => Try(List(Str), _)
	gone! = |set| {
		var $gone = []
		if !set.found {
			return Ok([])
		}
		kept = (Path.list!(Path.utf8(set.path)) ?? []).map(|path| path.display().replace_each("\\", "/").split_on("/").last() ?? "")
		stem = |name| SpecFile.source_file("${name.drop_suffix(".db")}.scm")
		for path in (CaptureTimes.git!(["ls-tree", "-r", "--name-only", set.commit, "--", "examples", "bench", "tests"]) ?? "").split_on("\n").keep_if(|line| line.ends_with(".scm")) {
			if !(Path.exists!(Path.utf8(path))?) {
				match path.split_first("/tests/specs/") {
					Ok({ before, after }) if kept.any(|name| stem(name) == stem(SpecCase.capture(before, "tests/specs/${after}"))) => {
						$gone = $gone.append("  ${path}")
					}
					_ => {}
				}
			}
		}
		Ok($gone)
	}

	Run : { profile : Str, tree : Str, ended : [Passed, Rose, Failed], rises : List(Str), runs : List(SpecCase.Recording) }

	run_text : Run -> Str
	run_text = |{ profile, tree, ended, rises: rose, runs }| {
		verdict = match ended {
			Passed => "passed"
			Rose => "rose"
			Failed => "failed"
		}
		Str.join_with(
			["${profile}\t${tree}\t${verdict}"]
				.concat(rose.map(|text| "rose\t${text.replace_each("\t", " ").replace_each("\n", " ")}"))
				.concat(runs.map(|item| "${item.example}\t${item.spec}\t${item.capture_path}")),
			"\n",
		)
	}

	read_run : Str -> Try(Run, [NoRun])
	read_run = |text| {
		(head, rows) = match text.replace_each("\r\n", "\n").split_on("\n") {
			[first, .. as rest] => (first, rest)
			_ => return Err(NoRun)
		}
		(profile, tree, ended) = match head.split_on("\t") {
			[named, id, "passed"] => (named, id, Passed)
			[named, id, "rose"] => (named, id, Rose)
			[named, id, "failed"] => (named, id, Failed)
			_ => return Err(NoRun)
		}
		var $rises = []
		var $runs = []
		for row in rows {
			match row.split_on("\t") {
				["rose", rise] => {
					$rises = $rises.append(rise)
				}
				[example, spec, capture_path] => {
					$runs = $runs.append({ example, spec, capture_path })
				}
				_ => return Err(NoRun)
			}
		}
		Ok({ profile, tree, ended, rises: $rises, runs: $runs })
	}

	keepable : Run, List(Str) -> Try({}, Str)
	keepable = |{ ended, tree, .. }, changes| {
		others = changes.drop_if(|line| line.is_empty() or line == "A\tlink-inputs.lock.json")
		if ended == Failed {
			Err("The last run failed, so its recordings are not kept.")
		} else if tree.is_empty() {
			Err("Files changed during the last run, so its recordings are of no one tree.")
		} else if !others.is_empty() {
			Err("The last run was not of this commit's files: ${Str.join_with(others.take_first(5).map(|line| line.split_on("\t").last() ?? line), ", ")} differ.")
		} else {
			Ok({})
		}
	}

	keep! : Kept, List(SpecCase.Recording) => Try({}, _)
	keep! = |set, runs| {
		next = { ..set, path: "${set.path}.next" }
		if Path.exists!(Path.utf8(next.path))? {
			Path.delete_all!(Path.utf8(next.path))?
		}
		Path.create_all!(Path.utf8(next.path))?
		for run in runs {
			_ = SpecCase.query!(run.capture_path, "VACUUM INTO '${CaptureTimes.in_set(next, run).replace_each("'", "''")}';") ? |message| KeepFailed(message)
		}
		Path.rename!(Path.utf8(next.path), Path.utf8(set.path))
	}
}

by_file : List(SpecCase.Kept) -> List({ file : Str, runs : List(List(Spec.Held)) })
by_file = |kept| {
	files = kept.fold([], |seen, { file, .. }| if (seen.contains(file)) seen else seen.append(file))
	files.map(|file| { file, runs: kept.keep_if(|item| item.file == file).map(|item| item.held) })
}

loose_bounds : List(List(Spec.Held)) -> List(Spec.Held)
loose_bounds = |runs| {
	var $tightest = []
	for run in runs {
		for bound in run {
			$tightest = match $tightest.find_first_index(|item| item.pos == bound.pos and item.name == bound.name) {
				Ok(at) =>
					$tightest.map_with_index(
						|existing, index|
							if (index == at and bound.count > existing.count) bound else existing,
					)
				Err(_) => $tightest.append(bound)
			}
		}
	}
	$tightest.keep_if(|bound| bound.most >= 4 and bound.count * 2 <= bound.most)
}

expect {
	rise = |verdict, change, what| { verdict, change, turn_id: "9", what, text: "${change} ${what}" }
	work_row = { verdict: "fails", kind: "work", place: "event 7", turn_id: "9", measured: "attr-apply", times: "2", text: "work" }
	judged = |problems, rows| { run: { example: "a", spec: "b", capture_path: "" }, findings: [work_row], problems, unsure: Bool.False, earlier: Compared(rows), broken: [], first: [] }
	both = |problems, rows| (CaptureTimes.times(judged(problems, rows)), CaptureTimes.work(judged(problems, rows)))
	both(["freeze", "work"], []) == (["freeze", "work"], [])
		and CaptureTimes.is_whole(judged(["work"], [])) and !CaptureTimes.is_whole(judged(["work", "gaps"], []))
		and CaptureTimes.unjudged({ ..judged(["work", "gaps"], []), broken: ["no rises"] }) == ["no rises", "gaps"]
		and both(["freeze"], [rise("known", "still slow", "whole turn")]) == (["freeze"], [])
		and both([], [rise("fails", "more work", "allocations"), rise("fails", "new miss", "whole turn"), rise("fails", "slower", "main thread"), rise("look", "other order", "")]) == (["new miss whole turn", "slower main thread"], ["more work allocations"])
}

expect {
	rise = { verdict: "fails", change: "more work", turn_id: "9", what: "allocations", text: "more" }
	item = { run: { example: "a", spec: "b", capture_path: "" }, findings: [], problems: ["Its app crashed.", "freeze"], unsure: Bool.False, earlier: Compared([rise]), broken: ["not read"], first: [] }
	sure = ["a/b: not read", "a/b: Its app crashed.", "a/b: freeze"]
	CaptureTimes.failures([item], { accepted: Bool.False, update: Bool.True }) == { sure, rises: [] }
		and CaptureTimes.failures([item], { accepted: Bool.True, update: Bool.False }) == { sure, rises: [] }
		and CaptureTimes.failures([item], { accepted: Bool.False, update: Bool.False }) == { sure, rises: ["a/b: more"] }
}

expect {
	found = "a.db\tfinding\tfails\tfreeze\tevent 7\t9\twhole turn\t12\tfreeze at event 7"
	said = |rows| CaptureTimes.judgement(rows, "a.db", "missing").problems
	said([found, "a.db\tproblem\tfreeze at event 7", "a.db\tjudged\tfailed", "b.db\tproblem\tother"]) == ["freeze at event 7"]
		and said(["a.db\tjudged\tpassed"]) == []
		and said(["b.db\tjudged\tpassed"]) == ["missing"]
		and said(["a.db\tjudged\tfailed"]) == ["missing"]
		and said(["a.db\tproblem\tx", "a.db\tjudged\tpassed"]) == ["x", "missing"]
		and CaptureTimes.judgement(["a.db\tproblem\tx", "a.db\tjudged\tunsure"], "a.db", "missing") == { findings: [], problems: ["x"], unsure: Bool.True }
}

expect {
	row = |cells| Str.join_with(["complete", "ok"].concat(cells), "\t")
	CaptureTimes.compared([row(["", "", "", "", "", "", ""])]) == Ok(Compared([]))
		and CaptureTimes.compared([row(["fails", "more work", "event 1", "4", "allocations", "10", "40"])]) == Ok(Compared([{ verdict: "fails", change: "more work", turn_id: "4", what: "allocations", text: "more work at event 1: allocations 10 -> 40" }]))
		and CaptureTimes.compared([row(["not comparable", "", "", "", "event turns: 1 before, 2 after", "", ""])]) == Ok(NotComparable("event turns: 1 before, 2 after"))
		and [[], ["partial: 1 omitted\tbefore syncs=partial\t\t\t\t\t\t\t"], ["complete"]].all(|rows| CaptureTimes.compared(rows).is_err())
}

expect {
	run = { profile: "dev", tree: "abc", ended: Rose, rises: ["a/b: more work"], runs: [{ example: "a", spec: "b", capture_path: "c" }] }
	lock = "A\tlink-inputs.lock.json"
	CaptureTimes.read_run(CaptureTimes.run_text(run)) == Ok(run)
		and CaptureTimes.read_run("") == Err(NoRun)
		and CaptureTimes.keepable(run, [""]) == Ok({})
		and CaptureTimes.keepable({ ..run, ended: Passed }, [lock]) == Ok({})
		and CaptureTimes.keepable({ ..run, ended: Failed }, []).is_err()
		and CaptureTimes.keepable({ ..run, tree: "" }, []).is_err()
		and CaptureTimes.keepable(run, [lock, "M\thost/a.rs"]).is_err()
}

expect {
	spec = |limits, ms| "; why\n(test \"a\" ${limits}\n  ; note\n  (steps (wait ${ms})))\n"
	limits = "(limits (event 1 :whole-turn 20 :fix \"a.md\"))"
	CaptureTimes.same_steps(spec("", "1"), spec(limits, "1")) and !CaptureTimes.same_steps(spec("", "1"), spec("", "2"))
}
