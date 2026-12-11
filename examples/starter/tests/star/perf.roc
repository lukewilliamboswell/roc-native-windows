app [suite] {
	logic: "../../logic/main.roc",
	star: platform "./harness/main.roc",
}

import logic.ReadingList
import star.Star

## Performance benchmark suite exported for `tests/star/`.
suite : Star.Suite
suite = {
	name: "reading-list-perf",
	kind: Perf,
	cases: [
		{ name: "bulk-add-120", iterations: 10 },
		{ name: "duplicate-reject-120", iterations: 10 },
		{ name: "toggle-sweep-120", iterations: 10 },
		{ name: "remove-drain-120", iterations: 10 },
	],
}

## Build a deterministic ReadingList containing `count` distinct unread titles.
build_list : U64 -> ReadingList.Model
build_list = |count| {
	var $model = ReadingList.empty
	var $i = 0.U64
	while $i < count {
		$model = ReadingList.update($model, Add("Title ${$i.to_str()}"))
		$i = $i + 1
	}
	$model
}

## Benchmark workload: insert `count` distinct titles and return remaining count.
bench_bulk_add : U64, U64 -> Star.BenchmarkRun
bench_bulk_add = |count, iterations|
	Star.run_benchmark({
		name: "bulk-add-${count.to_str()}",
		iterations,
		run: |_| ReadingList.remaining(build_list(count)),
	})

## Benchmark workload: attempt to insert `count` duplicate titles into a populated list.
bench_duplicate_reject : U64, U64 -> Star.BenchmarkRun
bench_duplicate_reject = |count, iterations| {
	seeded = build_list(count)
	Star.run_benchmark({
		name: "duplicate-reject-${count.to_str()}",
		iterations,
		run: |_| {
			var $model = seeded
			var $i = 0.U64
			while $i < count {
				$model = ReadingList.update($model, Add("  Title ${$i.to_str()}  "))
				$i = $i + 1
			}
			$model.len()
		},
	})
}

## Benchmark workload: mark every entry read, then count remaining entries.
bench_toggle_sweep : U64, U64 -> Star.BenchmarkRun
bench_toggle_sweep = |count, iterations| {
	seeded = build_list(count)
	Star.run_benchmark({
		name: "toggle-sweep-${count.to_str()}",
		iterations,
		run: |_| {
			var $model = seeded
			var $i = 0.U64
			while $i < count {
				$model = ReadingList.update($model, Toggle("Title ${$i.to_str()}"))
				$i = $i + 1
			}
			$model.len() - ReadingList.remaining($model)
		},
	})
}

## Benchmark workload: remove every entry from a populated list down to empty.
bench_remove_drain : U64, U64 -> Star.BenchmarkRun
bench_remove_drain = |count, iterations| {
	seeded = build_list(count)
	Star.run_benchmark({
		name: "remove-drain-${count.to_str()}",
		iterations,
		run: |_| {
			var $model = seeded
			var $i = 0.U64
			while $i < count {
				$model = ReadingList.update($model, Remove("Title ${$i.to_str()}"))
				$i = $i + 1
			}
			$model.len()
		},
	})
}

## Bulk-add benchmark inserts every distinct title across all iterations.
expect bench_bulk_add(120, 4).checksum == 480

## Duplicate-rejection benchmark preserves exact list length without growing.
expect bench_duplicate_reject(120, 4).checksum == 480

## Toggle-sweep benchmark marks every entry read on each iteration.
expect bench_toggle_sweep(120, 4).checksum == 480

## Remove-drain benchmark empties the list completely on every iteration.
expect bench_remove_drain(120, 4).checksum == 0
