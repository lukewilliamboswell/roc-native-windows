app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	viz: "../../../build/star/platform/test.roc",
}

import viz.ChartCore
import viz.ChartPicks
import viz.Charts
import viz.Viz
import star.Bench
import star.Star

## Five doublings with fixed-width identities. Setup builds the source data
## outside the measured region and each workload consumes all observations.
cases : List(U64)
cases = [64, 128, 256, 512, 1024, 2048]

## Cross buffer and cache boundaries for dense numeric data. Small scenes
## mostly measure the fixed cost of drawing axes or setting up radix passes.
dense_cases : List(U64)
dense_cases = cases.concat([4096, 8192, 16384, 32768, 65536])

ids : U64 -> List(Str)
ids = |n| List.repeat("", n).map_with_index(|_, i| "site-${(10000 + i).to_str()}")

values : U64 -> List(F64)
values = |n| List.repeat(0.F64, n).map_with_index(|_, i| (100 + (i * 997) % 900).to_f64())

bars : U64 -> Charts.BarSceneProps
bars = |n| Charts.BarSceneProps.{
	title: "Share of output",
	layout: NormalizedBars,
	categories: ids(n),
	series: [{ key: "east", label: "East", values: values(n) }, { key: "west", label: "West", values: List.repeat(500, n) }],
}

pairs : U64 -> Charts.PairProps
pairs = |n| Charts.PairProps.{ title: "Output", rows: ids(n).map_with_index(|key, i| Charts.Pair.{ key, label: key, left: Value(500), right: Value((100 + (i * 997) % 900).to_f64()) }) }

bridge : U64 -> Charts.BridgeProps
bridge = |n| Charts.BridgeProps.{
	title: "Working capital",
	decimals: 2,
	steps: [Charts.BridgeStep.{ key: "open", label: "Opening", kind: Opening(10000) }]
		.concat(ids(n).map(|key| Charts.BridgeStep.{ key, label: key, kind: Change(1) }))
		.append(Charts.BridgeStep.{ key: "end", label: "Closing", kind: Closing(10000 + n.to_i64_wrap()) }),
}

## A long horizontal legend catches pairwise collision scans in a single band.
labels : U64 -> Viz.Plan
labels = |n| {
	keys = ids(n)
	Viz.Plan.{
		title: "Sites",
		width: 96 * n.to_f32(),
		height: 100,
		rows: keys.map(|key| Viz.Row.{ key, label: key, cells: [] }),
		marks: keys.map_with_index(|key, i| Viz.Mark.{ key, shape: Text({ x: 48 + i.to_f32() * 96, y: 40, text: key }) }),
	}
}

picks : U64 -> List(ChartPicks.Layer)
picks = |n| [{ layer: "observations", picks: ids(n).map(|key| Part({ key, series: "sales", part: "bar" })) }]

points : U64 -> List(ChartCore.Point2)
points = |n| values(n).map_with_index(|y, i| ChartCore.Point2.{ x: i.to_f64(), y })

bins : List(F64) -> List(ChartCore.Bin)
bins = |xs| ChartCore.histogram_bins(xs, { rule: FixedCount(xs.len() // 4), max_bins: xs.len() })

export_plan : U64 -> Viz.Plan
export_plan = |n| Charts.bar_plan(bars(n)) ?? crash "export_plan: generated bars are valid"

target = Star.suite([
	Bench.workload({ name: "normalized bars", cases, setup: bars, run: |input| Charts.bar_plan(input) ?? crash "Valid bar_plan benchmark input rejected", max_growth: Linear }),
	Bench.workload({ name: "paired endpoints", cases, setup: pairs, run: |input| Charts.dumbbell(input) ?? crash "Valid dumbbell benchmark input rejected", max_growth: Linear }),
	Bench.workload({ name: "slope", cases, setup: pairs, run: |input| Charts.slope(input) ?? crash "Valid slope benchmark input rejected", max_growth: Linear }),
	Bench.workload({ name: "lollipop", cases, setup: pairs, run: |input| Charts.lollipop(input) ?? crash "Valid lollipop benchmark input rejected", max_growth: Linear }),
	Bench.workload({ name: "variance", cases, setup: pairs, run: |input| Charts.variance(input) ?? crash "Valid variance benchmark input rejected", max_growth: Linear }),
	Bench.workload({ name: "line scene", cases: dense_cases, setup: points, run: |ps| Charts.line_scene({ title: "Daily", series: [{ key: "sales", label: "Sales", points: ps }] }), max_growth: Linear }),
	Bench.workload({ name: "ranked comparisons", cases, setup: pairs, run: |input| Charts.ranking(input) ?? crash "Valid ranking benchmark input rejected", max_growth: Linear }),
	Bench.workload({ name: "ledger bridge", cases, setup: bridge, run: |input| Charts.bridge(input) ?? crash "Valid bridge benchmark input rejected", max_growth: Linear }),
	Bench.workload({ name: "histogram", cases: dense_cases, setup: values, run: bins, max_growth: Linear }),
	Bench.workload({ name: "box summary", cases: dense_cases, setup: values, run: |input| Charts.compute_box_summary(input) ?? crash "Valid compute_box_summary benchmark input rejected", max_growth: Linear }),
	Bench.workload({ name: "pick index", cases, setup: picks, run: |layers| ChartPicks.build(layers, 3), max_growth: Linear }),
	Bench.workload({ name: "time series decimation", cases: [1024, 2048, 4096, 8192, 16384, 32768], setup: points, run: |ps| ChartCore.decimate_lttb(ps, 256), max_growth: Linear }),
	Bench.workload({ name: "label diagnostics", cases, setup: labels, run: Viz.layout, max_growth: Linear }),
	Bench.workload({ name: "label reflow", cases, setup: labels, run: |plan| Viz.reflow(plan, {}), max_growth: Linear }),
	Bench.workload({ name: "accessible SVG", cases, setup: export_plan, run: Viz.svg, max_growth: Linear }),
])

## Bound table entries, display list size and SVG bytes per fixed-width row.
expect {
	var $bounded = Bool.True
	for n in [64.U64, 128, 256] {
		p = Charts.bar_plan(bars(n))?
		dots = Charts.dumbbell(pairs(n))?
		totals = Charts.bridge(bridge(n))?
		if p.rows.len() != n or p.marks.len() > n * 3 + 32 or dots.marks.len() > 3 * n + 8 or totals.marks.len() > 2 * n + 6 or Viz.svg(p).count_utf8_bytes() > 4096 + 1024 * n {
			$bounded = Bool.False
		}
	}
	$bounded
}

## No label duplication, silent loss or accidental quadratic output.
expect {
	plan = labels(512)
	fit = Viz.reflow(plan, {})
	fit.marks == plan.marks and fit.issues.is_empty() and Viz.requests(plan).len() == 512 and Viz.layout(plan).issues.is_empty()
}

## Keep a bounded display sample and count every source observation.
expect {
	input = points(4096)
	histogram = bins(input.map(|p| p.y))
	histogram.len() == 1024 and histogram.fold(0.U64, |n, b| n + b.count) == 4096 and ChartCore.decimate_lttb(input, 256).len() == 256 and ChartCore.decimate_min_max(input, 256).len() <= 256
}

## Each comparison measured at the largest size must retain every row.
expect {
	n = cases.last()?
	input = pairs(n)
	plans = [Charts.dumbbell(input)?, Charts.slope(input)?, Charts.lollipop(input)?, Charts.variance(input)?, Charts.ranking(input)?]
	plans.all(|p| p.rows.len() == n and !p.marks.is_empty())
}
