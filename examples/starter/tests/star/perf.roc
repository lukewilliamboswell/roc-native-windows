app [target] {
	logic: "../../logic/main.roc",
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
}

import logic.ReadingList
import star.Bench
import star.Star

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

sweep : ReadingList.Model, (Str -> ReadingList.Action) -> ReadingList.Model
sweep = |items, action| {
	var $current = items
	for item in ReadingList.entries(items) {
		$current = ReadingList.update($current, action(item.title))
	}
	$current
}

cases = [30, 60, 120, 240, 480]

target = Star.suite([
	Bench.workload({ name: "add titles", cases, max_growth: Linear, setup: |count| count, run: build_list }),
	Bench.workload({ name: "reject duplicates", cases, max_growth: Linear, setup: build_list, run: |items| sweep(items, |title| Add("  ${title}  ")) }),
	Bench.workload({ name: "toggle every title", cases, max_growth: Linear, setup: build_list, run: |items| sweep(items, |title| Toggle(title)) }),
	Bench.workload({ name: "remove every title", cases, max_growth: Linear, setup: build_list, run: |items| sweep(items, |title| Remove(title)) }),
])

## Every title starts unread.
expect ReadingList.remaining(build_list(120)) == 120

## Duplicates leave every row in place.
expect {
	items = build_list(120)
	sweep(items, |title| Add("  ${title}  ")) == items
}

## Toggling each title marks the entire list read.
expect ReadingList.remaining(sweep(build_list(120), |title| Toggle(title))) == 0

## Removing each title empties the list.
expect {
	result = sweep(build_list(120), |title| Remove(title))
	ReadingList.entries(result).is_empty()
}
