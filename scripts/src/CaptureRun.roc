import cli.Path
import cli.Stdout
import CaptureCheck
import SpecCase
import TestCost

## Only the gate owns this directory. Standalone model validation has its
## own temporary directory and cannot supply recordings to a later check.
CaptureRun := [].{

	Stage : { problems : List(Str), ran : List(SpecCase.Recording), kept : List(SpecCase.Kept) }

	none : List(Str) -> Stage
	none = |problems| { problems, ran: [], kept: [] }

	## Every run starts with an empty directory.
	prepare! : () => Try({}, _)
	prepare! = || {
		for dir in [SpecCase.directory, CaptureRun.first_directory] {
			if Path.exists!(Path.utf8(dir))? {
				Path.delete_all!(Path.utf8(dir))?
			}
		}
		if Path.exists!(Path.utf8("build/observatory.run"))? {
			Path.delete!(Path.utf8("build/observatory.run"))?
		}
		Path.create_all!(Path.utf8(SpecCase.directory))
	}

	## Where the recording of a spec that failed on time stays when the spec
	## runs again.
	first_directory : Str
	first_directory = "build/observatory-first"

	## Keep a recording there, and give its path.
	keep_first! : SpecCase.Recording => Try(Str, _)
	keep_first! = |run| {
		Path.create_all!(Path.utf8(CaptureRun.first_directory))?
		path = "${CaptureRun.first_directory}/${SpecCase.capture(run.example, run.spec)}"
		CaptureRun.copy_closed!(Path.utf8(run.capture_path), path)?
		Ok(path)
	}

	## Remove a spec's recording before it runs again, so that an old one
	## cannot stand in for a missing one.
	clear! : Str, Str => Try({}, _)
	clear! = |dir, spec| {
		for suffix in ["", "-shm", "-wal"] {
			path = Path.utf8("${SpecCase.directory}/${SpecCase.capture(dir, spec)}${suffix}")
			if Path.exists!(path)? {
				Path.delete!(path)?
			}
		}
		Ok({})
	}

	## The app tool owns the destination of variant recordings. Once it
	## exits, keep its database and WAL together. A fresh read-only SQLite
	## connection can rebuild the shared-memory index from the log.
	copy_closed! : Path.Path, Str => Try({}, _)
	copy_closed! = |source, destination| {
		Path.copy!(source, Path.utf8(destination))?
		wal = Path.utf8("${source.display()}-wal")
		target = Path.utf8("${destination}-wal")
		if Path.exists!(wal)? {
			Path.copy!(wal, target)
		} else {
			Path.write_utf8!(target, "")
		}
	}

	## Every spec this run judged has one recording, and nothing else
	## appeared.
	inventory! : List(SpecCase.Recording) => Try(List(Str), _)
	inventory! = |runs| {
		dir = Path.absolute!(Path.utf8(SpecCase.directory))?
		ran = runs.map(|item| item.capture_path.replace_each("\\", "/"))
		selected = Set.from_list(ran)
		names = Path.list!(dir)?.keep_oks(|path| Path.filename(path).map_ok(Path.display))
		# A read-only SQLite connection can leave shared-memory and WAL
		# companions. Ignore a companion only for a database in this run.
		found = names.drop_if(
			|name| name != database(name) and selected.contains(dir.join(database(name)).display().replace_each("\\", "/")),
		).map(|name| dir.join(name).display().replace_each("\\", "/"))
		Ok(CaptureCheck.verify_capture_set({ ran, found }))
	}

	## What these specs used of this repository's limits on a test, and how long
	## the recorder worked on them. The tool's judge reads the rest, and tells
	## why a recording cannot be read.
	costs! : List(SpecCase.Recording), [Unlimited, Limited(TestCost.Limits)] => { problems : List(Str), writer_ns : U64 }
	costs! = |runs, limits| {
		sql =
			\\WITH busy(start_ns, end_ns) AS (
			\\    SELECT start_ns, end_ns FROM ticks UNION ALL SELECT start_ns, end_ns FROM spans WHERE span IN ('roc-work', 'gpu-setup', 'shader-compile')
			\\), gaps AS (
			\\    SELECT start_ns - MAX(end_ns) OVER (ORDER BY start_ns ROWS BETWEEN UNBOUNDED PRECEDING AND 1 PRECEDING) AS ns FROM busy
			\\)
			\\SELECT writer_active_ns, (SELECT CAST(value AS INTEGER) FROM metadata WHERE key='process_cpu_ns')/1000000,
			\\    COALESCE((SELECT SUM(ns) FROM gaps WHERE ns > 0), 0)/1000000
			\\FROM recorder_health;
		var $problems = []
		var $writer = 0.U64
		for run in runs {
			for row in SpecCase.query!(run.capture_path, sql) ?? [] {
				match CaptureRun.cost(row, limits) {
					Ok(writer_ns) => {
						$writer = $writer + writer_ns
					}
					Err(problem) => {
						$problems = $problems.append("${run.example}/${run.spec} ${problem}")
					}
				}
			}
		}
		{ problems: $problems, writer_ns: $writer }
	}

	cost : Str, [Unlimited, Limited(TestCost.Limits)] -> Try(U64, Str)
	cost = |row, limits|
		match row.split_on("\t").map(U64.from_str) {
			[Ok(writer_ns), Ok(cpu_ms), Ok(waited_ms)] => match limits {
				Unlimited => Ok(
					{
						writer_ns
					},
				)
				Limited(most) => TestCost.problem(most, { cpu_ms, waited_ms }).map_ok(|_| writer_ns)
			}
			_ => Err("does not say in its recording how long it took.")
		}

	## Media player reads the same LRC bytes as its lyrics star benchmark
	## when both artifacts exist.
	allocations! : List(SpecCase.Recording) => Try(List(Str), _)
	allocations! = |runs| {
		match runs.find_first(|item| item.example == "examples/media-player" and item.spec == "tests/specs/lyrics.scm") {
			Err(_) => Ok([])
			Ok(run) => {
				bench = Path.utf8("build/star/media-player/.roc-star/bench/bench.json")
				if !(Path.exists!(bench) ?? Bool.False) {
					return Ok([])
				}
				sql =
					\\WITH suite AS (
					\\    SELECT json_extract(value, '$.cases[0].metrics.allocs.median') AS allocations
					\\    FROM json_each(CAST(readfile('build/star/media-player/.roc-star/bench/bench.json') AS TEXT), '$.workloads')
					\\    WHERE json_extract(value, '$.name')='lrc parse'
					\\)
					\\SELECT s.allocations, t.alloc_calls FROM suite s, turns t
					\\JOIN effects e ON e.turn_id=t.id WHERE e.kind=11 AND e.event='delivered';
				match SpecCase.query!(run.capture_path, sql) {
					Ok([row]) => match row.split_on("\t") {
						[pure, total] if U64.from_str(pure).is_ok() and U64.from_str(total).is_ok() => {
							Stdout.line!("Media player lyrics allocations: ${pure} for lrc parse, ${total} for the recorded file-response turn.")?
							Ok([])
						}
						_ => Ok(["Invalid allocation counts for media-player in ${run.capture_path}."])
					}
					Err(_) => Ok([])
					_ => Ok([])
				}
			}
		}
	}
}

## The database a file belongs to: itself, or the one it accompanies.
database : Str -> Str
database = |name| name.drop_suffix("-shm").drop_suffix("-wal")

expect CaptureRun.cost("5\t40\t60", Limited(TestCost.spec)) == Ok(5) and CaptureRun.cost("5\t9000\t9000", Unlimited) == Ok(5)
expect ["5\t5100\t60", "5\t40\t5100", "5\t\t60", ""].all(|row| CaptureRun.cost(row, Limited(TestCost.spec)).is_err())
