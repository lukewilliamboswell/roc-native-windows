app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	viz: "../../../build/star/platform/test.roc",
}

import viz.Plots
import viz.Viz

import star.Bench
import star.Star

## The timed section receives a complete input. A rejected fixture must
## fail the benchmark instead of measuring only validation.
valid : Try(Viz.Plan, Plots.Error) -> Viz.Plan
valid = |result| result ?? crash "invalid benchmark fixture"

## One forecast tower is much higher than the neighboring points.
fan : U64 -> Plots.TrendProps
fan = |n| {
	var $periods = []
	for i in 0.U64..<n {
		value = if (i == n // 2) 1000.0.F64 else (i % 23).to_f64()
		point = Forecast({ estimate: value, intervals: [{ low: value - 2, high: value + 2 }] })
		$periods = $periods.append({ key: i.to_str(), label: "Day", x: i.to_f64(), value: point })
	}
	{ frame: { title: "Demand", width: 240 }, unit: "Units", levels: [0.95], panels: [{ key: "daily", label: "Daily", periods: $periods }] }
}

## The panel spans 158 DIPs. A rounded column retains at most two extremes,
## and the envelope uses a vertex above and below each retained point.
expect {
	p = valid(Plots.trend(fan(1024)))
	lines = p.marks.keep_if(|m| m.key == "daily")
	bands = p.marks.keep_if(
		|m| match m.shape {
			Polygon(_) => Bool.True
			_ => Bool.False
		},
	)
	match (lines, bands) {
		([line], [area]) => match (line.shape, area.shape) {
			(Line(points), Polygon(outline)) => p.rows.len() == 1024 and points.len() <= 318 and points.any(|pt| pt.y < 64) and outline.len() == points.len() * 2
			_ => Bool.False
		}
		_ => Bool.False
	}
}

## Give every tied observation enough vertical space. A search through
## previously occupied lanes would rescan the entire prefix for each tie.
crowd : U64 -> Plots.SampleProps
crowd = |n| {
	var $observations = []
	for i in 0.U64..<n {
		$observations = $observations.append({ key: i.to_str(), value: 1.0.F64 })
	}
	{ frame: { title: "Orders", height: 40 + n.to_f32() * 7 }, samples: [{ key: "stock", label: "In stock", observations: $observations }] }
}

## A fixed viewport caps visible points, preserving measurements in the table.
expect {
	input = crowd(256)
	all_rows = valid(Plots.beeswarm(input))
	fixed = valid(Plots.beeswarm({ ..input, frame: { title: "Orders", height: 340 } }))
	visible : Viz.Plan -> U64
	visible = |p| p.marks.keep_if(|m| m.series == "stock").len()
	visible(all_rows) == 256 and visible(fixed) == 43 and fixed.rows == all_rows.rows and fixed.issues.any(|issue| issue.code == "swarm-density")
}

## Repeated signed values exercise stable order and the density kernel.
sample : U64 -> Plots.SampleProps
sample = |n| {
	var $observations = []
	for i in 0.U64..<n {
		$observations = $observations.append({ key: i.to_str(), value: ((i * 61) % 127).to_f64() - 63 })
	}
	{ frame: { title: "Lead time" }, samples: [{ key: "lead", label: "Days", observations: $observations }] }
}

## The density silhouette has a fixed sampling budget at all sample sizes.
expect {
	[64.U64, 512].all(
		|n| {
			p = valid(Plots.violin(sample(n)))
			p.rows.len() == n and p.marks.any(
				|m| match m.shape {
					Polygon(points) => points.len() == 130
					_ => Bool.False
				},
			)
		},
	)
}

## One source feeds a growing number of destinations.
deliveries : U64 -> Plots.FlowProps
deliveries = |n| {
	var $nodes = [{ key: "depot", label: "Depot", role: Source, stage: 0.U32 }]
	var $edges = []
	for i in 0.U64..<n {
		key = i.to_str()
		$nodes = $nodes.append({ key, label: key, role: Sink, stage: 1 })
		$edges = $edges.append({ key: "shipment ${key}", from: "depot", to: key, volume: 1.U64 })
	}
	{ frame: { title: "Outbound", height: 48 + 28 * n.to_f32() }, unit: "Orders", nodes: $nodes, edges: $edges }
}

## Each shipment contributes one fixed-size ribbon, each endpoint one bar.
expect {
	p = valid(Plots.sankey(deliveries(128)))
	ribbons = p.marks.keep_if(
		|m| match m.shape {
			Polygon(points) => points.len() == 34
			_ => Bool.False
		},
	)
	bars = p.marks.keep_if(
		|m| match m.shape {
			Box(_) => Bool.True
			_ => Bool.False
		},
	)
	p.rows.len() == 128 and ribbons.len() == 128 and bars.len() == 129
}

## Alternate descending values and highlight every second region.
territories : U64 -> Plots.ChoroplethProps
territories = |n| {
	var $regions = []
	var $emphasis = []
	for i in 0.U64..<n {
		x = (i % 32).to_f64()
		y = (i // 32).to_f64()
		key = i.to_str()
		polygon = [{ x, y }, { x: x + 1, y }, { x: x + 1, y: y + 1 }, { x, y: y + 1 }]
		$regions = $regions.append({ key, label: key, polygon, value: Value(((i * 71) % n).to_f64()) })
		if i % 2 == 0 {
			$emphasis = $emphasis.append(key)
		}
	}
	{ frame: { title: "Regions" }, regions: $regions, labels: NoLabels, emphasis: $emphasis, breaks: [10, 100] }
}

## The ranked table and highlight count scale with the region list.
expect {
	p = valid(Plots.choropleth(territories(256)))
	p.rows.len() == 256 and p.rows.last().map_ok(|r| r.key) == Ok("0") and p.marks.keep_if(|m| m.token == "@map.selection").len() == 128
}

## A single segment is split into many equally sized leaves.
market : U64 -> Plots.MixProps
market = |n| {
	var $parts = []
	for i in 0.U64..<n {
		$parts = $parts.append({ key: i.to_str(), label: "Channel", volume: 1.0.F64 })
	}
	{ frame: { title: "Distribution" }, segments: [{ key: "retail", label: "Retail", volume: n.to_f64(), parts: $parts }] }
}

## Pairwise partitioning has to preserve all leaves even for odd counts.
expect {
	p = valid(Plots.treemap(market(257)))
	p.rows.len() == 257 and p.marks.keep_if(|m| !m.key.is_empty()).len() == 257
}

## Vary the row count and then the measure count independently.
peers : U64 -> Plots.ScorecardProps
peers = |n| {
	var $participants = []
	for i in 0.U64..<n {
		$participants = $participants.append({ key: i.to_str(), label: "Depot", role: Peer, readings: [{ metric: "lag", value: Value(((i * 73) % n).to_f64()) }] })
	}
	{ frame: { title: "Delays", height: 46 + 24 * n.to_f32() }, measures: [{ key: "lag", label: "Delay", unit: "days", direction: LowerBetter, encoding: RankHeatmap }], order: BestFirst("lag"), participants: $participants }
}

metrics : U64 -> Plots.ScorecardProps
metrics = |n| {
	var $measures = []
	var $readings = []
	for i in 0.U64..<n {
		$measures = $measures.append({ key: i.to_str(), label: "Net", unit: "EUR", direction: HigherBetter, encoding: Number })
		$readings = $readings.append({ metric: (n - 1 - i).to_str(), value: Value(i.to_f64()) })
	}
	{ frame: { title: "Net", width: 200 + 64 * n.to_f32() }, measures: $measures, participants: [{ key: "cost", label: "Cost", role: Peer, readings: $readings }] }
}

## Unsorted input ranks each peer once. Reversed readings align by measure.
expect {
	ranked = valid(Plots.scorecard(peers(128)))
	wide = valid(Plots.scorecard(metrics(128)))
	ranked.rows.len() == 128 and ranked.rows.first().map_ok(|r| r.cells) == Ok(["0 · #1"]) and wide.rows.first().map_ok(|r| r.cells.first()) == Ok(Ok("127"))
}

## Shared fixtures keep comparisons between related charts meaningful.
empirical : U64 -> Plots.EmpiricalProps
empirical = |n| {
	input = sample(n)
	{ frame: input.frame, sample: input.samples.first() ?? crash "one sample" }
}

routes : U64 -> Plots.FlowMapProps
routes = |n| {
	var $positions = Dict.empty().insert("depot", { x: 0.0.F64, y: 0.0.F64 })
	for i in 0.U64..<n {
		$positions = $positions.insert(i.to_str(), { x: 1 + (i % 32).to_f64(), y: 1 + (i // 32).to_f64() })
	}
	{ flow: deliveries(n), positions: $positions }
}

days : U64 -> Plots.CalendarProps
days = |n| {
	var $days = []
	for i in 0.U64..<n {
		reading = if (i % 7 == 0) Missing("closed") else Value((i % 19).to_f64())
		$days = $days.append({ key: i.to_str(), unix_day: 18000 + i.to_i64_wrap(), value: reading })
	}
	{ frame: { title: "Daily volume", width: 120 + 5 * n.to_f32() }, days: $days }
}

## Two vertices per empirical step, one rectangle per day.
expect {
	cdf = valid(Plots.cumulative(empirical(128)))
	quantiles = valid(Plots.quantile(empirical(128)))
	calendar = valid(Plots.calendar(days(128)))
	cdf.rows == quantiles.rows and calendar.rows.len() == 128 and [cdf, quantiles].all(
		|p| p.marks.any(
			|m| match m.shape {
				Line(points) => points.len() == 256
				_ => Bool.False
			},
		),
	)
}

## The map adds arrowheads but retains the transfer ledger.
expect {
	routed = valid(Plots.flow_map(routes(64)))
	strata = valid(Plots.alluvial(deliveries(64)))
	routed.rows == strata.rows and routed.rows.len() == 64 and routed.marks.len() == 258
}

## Vary the number of risk drivers, studies, trading sessions and projects.
scenarios : U64 -> Plots.SensitivityProps
scenarios = |n| {
	var $scenarios = []
	for i in 0.U64..<n {
		change = ((i * 47) % n).to_f64() + 1
		$scenarios = $scenarios.append({ key: i.to_str(), label: "Tariff", low_case: 0 - change, high_case: change })
	}
	{ frame: { title: "Drivers", height: 50 + 25 * n.to_f32() }, baseline: 0, scenarios: $scenarios }
}

studies : U64 -> Plots.ForestProps
studies = |n| {
	var $studies = []
	for i in 0.U64..<n {
		estimate = (i % 61).to_f64()
		$studies = $studies.append({ key: i.to_str(), label: "Route", n: i + 1, low: estimate - 2, estimate, high: estimate + 3 })
	}
	{ frame: { title: "Transit", height: 50 + 25 * n.to_f32() }, reference: 30, estimator: "Mean", studies: $studies }
}

sessions : U64 -> Plots.CandleProps
sessions = |n| {
	var $sessions = []
	for i in 0.U64..<n {
		open = 15 + (i % 40).to_f64()
		close = if (i % 2 == 0) open - 1 else open + 1
		$sessions = $sessions.append({ key: i.to_str(), label: "Session", time: i.to_i64_wrap(), open, close, low: open - 2, high: open + 2 })
	}
	{ frame: { title: "Spot price", width: 66 + 10 * n.to_f32() }, periods: $sessions }
}

projects : U64 -> Plots.CostCurveProps
projects = |n| {
	var $projects = []
	for i in 0.U64..<n {
		amount = ((i * 29) % n).to_f64()
		$projects = $projects.append({ key: i.to_str(), label: "Contract", unit_cost: amount - 4, volume: 20 })
	}
	{ frame: { title: "Capacity" }, items: $projects, unit: "MWh", price: Price(20) }
}

## Sorting changes order without changing the observations.
expect {
	ranked = valid(Plots.tornado(scenarios(64)))
	supplied = valid(Plots.scenario_ranges(scenarios(64)))
	costs = valid(Plots.cost_curve(projects(64)))
	ranked.rows.len() == 64 and ranked.rows.last() == supplied.rows.first() and costs.rows.first().map_ok(|r| r.key) == Ok("0")
}

## Each session has a single selectable body. Study rows keep their own estimates.
expect {
	risk = valid(Plots.forest(studies(128)))
	prices = valid(Plots.candles(sessions(128)))
	risk.rows.len() == 128 and prices.marks.keep_if(|m| !m.key.is_empty()).len() == 128
}

## Compare nested stages with unordered cause counts and per-row survey bases.
stages : U64 -> Plots.FunnelProps
stages = |n| {
	var $stages = []
	for i in 0.U64..<n {
		$stages = $stages.append({ key: i.to_str(), label: "Step", count: n - i })
	}
	{ frame: { title: "Conversions", height: 32 + 24 * n.to_f32() }, period: "June", eligible: n, stages: $stages }
}

causes : U64 -> Plots.ParetoProps
causes = |n| {
	var $causes = []
	for i in 0.U64..<n {
		$causes = $causes.append({ key: i.to_str(), label: "Cause", count: 1 + (i * 53) % n })
	}
	{ frame: { title: "Delays", width: 104 + 12 * n.to_f32() }, causes: $causes }
}

questions : U64 -> Plots.SurveyProps
questions = |n| {
	var $questions = []
	for i in 0.U64..<n {
		$questions = $questions.append({ key: i.to_str(), label: "Service", eligible: 200, disagree: 20, neutral: 30, agree: 50 + i % 32 })
	}
	{ frame: { title: "Satisfaction", height: 36 + 28 * n.to_f32() }, period: "Q1", questions: $questions }
}

cohorts : U64 -> Plots.RetentionProps
cohorts = |n| {
	var $cohorts = []
	for i in 0.U64..<n {
		$cohorts = $cohorts.append({ key: i.to_str(), label: "Batch", eligible: 100, periods: [Count(80), Count(i % 80), Suppressed] })
	}
	{ frame: { title: "Retention", height: 30 + 24 * n.to_f32() }, periods: ["Day 1", "Day 7", "Day 14", "Day 21"], cohorts: $cohorts }
}

## Survey marks grow with responses. The future cohort period retains its column.
expect {
	responses = valid(Plots.survey(questions(64)))
	panel = valid(Plots.retention(cohorts(64)))
	responses.marks.keep_if(|m| !m.key.is_empty()).len() == 192 and panel.rows.len() == 64 and panel.rows.all(|row| row.cells.last() == Ok("Not yet observed"))
}

## The stage at the end has one survivor and cumulative shares end at 100%.
expect {
	funnel = valid(Plots.funnel(stages(128)))
	frequencies = valid(Plots.pareto(causes(128)))
	funnel.rows.last().map_ok(|r| r.cells.first()) == Ok(Ok("1")) and frequencies.rows.last().map_ok(|r| r.cells.last()) == Ok(Ok("100.0%"))
}

## Scale the number of indicators, panel count and sparkline length separately.
indicators : U64 -> Plots.KpiProps
indicators = |n| {
	var $indicators = []
	for i in 0.U64..<n {
		$indicators = $indicators.append({ key: i.to_str(), label: "Lost", unit: "hours", direction: LowerBetter, current: Value((i % 10).to_f64()), benchmark: Value(5) })
	}
	{ frame: { title: "Exceptions", width: 624, height: 24 * n.to_f32() }, indicators: $indicators }
}

panels : U64 -> Plots.MultipleProps
panels = |n| {
	var $panels = []
	for i in 0.U64..<n {
		key = i.to_str()
		periods = [
			{ key: "${key}a", label: "First", x: 1.0.F64, value: Observed((i % 7).to_f64()) },
			{ key: "${key}b", label: "Last", x: 2.0.F64, value: Observed((i % 17).to_f64()) },
		]
		$panels = $panels.append({ series: { key, label: "Sales", periods }, unit: "EUR", calendar: "Q1" })
	}
	{ frame: { title: "Sales", height: 62 + 90 * n.to_f32() }, panels: $panels }
}

history : U64 -> Plots.ScorecardProps
history = |n| {
	var $points = []
	for i in 0.U64..<n {
		$points = $points.append(if (i % 7 == 0) Suppressed else Value((i % 17).to_f64()))
	}
	{ frame: { title: "Service" }, measures: [{ key: "lag", label: "Delay", unit: "days", direction: LowerBetter, encoding: Sparkline }], participants: [{ key: "hub", label: "Hub", role: Peer, readings: [{ metric: "lag", value: History($points) }] }] }
}

## Each panel contributes two rows. One split sparkline has at most two marks per period plus its frame.
expect {
	pair = valid(Plots.small_multiples(panels(64)))
	kpi = valid(Plots.kpi_strip(indicators(64)))
	series = valid(Plots.scorecard(history(128)))
	pair.rows.len() == 128 and kpi.rows.len() == 64 and series.marks.len() <= 260
}

cases = [64, 128, 256, 512, 1024]

## Include small inputs to measure fixed setup costs. Keep doubling while
## all rows fit inside a 100,000-unit frame at the requested spacing.
extended_cases = [8, 16, 32].concat(cases)

target = Star.suite([
	Bench.workload({ name: "Forecast envelope", cases: [256, 512, 1024, 2048, 4096], setup: fan, run: |input| valid(Plots.trend(input)), max_growth: Linear }),
	Bench.workload({ name: "Packed ties", cases, setup: crowd, run: |input| valid(Plots.beeswarm(input)), max_growth: Linear }),
	Bench.workload({ name: "Density", cases, setup: sample, run: |input| valid(Plots.violin(input)), max_growth: Linear }),
	Bench.workload({ name: "Shipments", cases, setup: deliveries, run: |input| valid(Plots.sankey(input)), max_growth: Linear }),
	Bench.workload({ name: "Region emphasis", cases, setup: territories, run: |input| valid(Plots.choropleth(input)), max_growth: Linear }),
	Bench.workload({ name: "Market tiles", cases, setup: market, run: |input| valid(Plots.treemap(input)), max_growth: Linear }),
	Bench.workload({ name: "Ranked peers", cases: extended_cases.concat([2048, 4096]), setup: peers, run: |input| valid(Plots.scorecard(input)), max_growth: Linear }),
	Bench.workload({ name: "Reading lookup", cases, setup: metrics, run: |input| valid(Plots.scorecard(input)), max_growth: Linear }),
	Bench.workload({ name: "Strip positions", cases, setup: sample, run: |input| valid(Plots.strip(input)), max_growth: Linear }),
	Bench.workload({ name: "Cumulative shares", cases, setup: empirical, run: |input| valid(Plots.cumulative(input)), max_growth: Linear }),
	Bench.workload({ name: "Quantile steps", cases, setup: empirical, run: |input| valid(Plots.quantile(input)), max_growth: Linear }),
	Bench.workload({ name: "Calendar entries", cases, setup: days, run: |input| valid(Plots.calendar(input)), max_growth: Linear }),
	Bench.workload({ name: "Shared strata", cases, setup: deliveries, run: |input| valid(Plots.alluvial(input)), max_growth: Linear }),
	Bench.workload({ name: "Network routes", cases: extended_cases.append(2048), setup: routes, run: |input| valid(Plots.flow_map(input)), max_growth: Linear }),
	Bench.workload({ name: "Segment columns", cases, setup: market, run: |input| valid(Plots.marimekko(input)), max_growth: Linear }),
	Bench.workload({ name: "Nested strips", cases, setup: market, run: |input| valid(Plots.nested_shares(input)), max_growth: Linear }),
	Bench.workload({ name: "Signed costs", cases, setup: projects, run: |input| valid(Plots.cost_curve(input)), max_growth: Linear }),
	Bench.workload({ name: "Tornado ranks", cases, setup: scenarios, run: |input| valid(Plots.tornado(input)), max_growth: Linear }),
	Bench.workload({ name: "Scenario ranges", cases, setup: scenarios, run: |input| valid(Plots.scenario_ranges(input)), max_growth: Linear }),
	Bench.workload({ name: "Confidence intervals", cases, setup: studies, run: |input| valid(Plots.forest(input)), max_growth: Linear }),
	Bench.workload({ name: "Trading sessions", cases, setup: sessions, run: |input| valid(Plots.candles(input)), max_growth: Linear }),
	Bench.workload({ name: "Funnel conversion", cases, setup: stages, run: |input| valid(Plots.funnel(input)), max_growth: Linear }),
	Bench.workload({ name: "Retention cells", cases, setup: cohorts, run: |input| valid(Plots.retention(input)), max_growth: Linear }),
	Bench.workload({ name: "Survey responses", cases, setup: questions, run: |input| valid(Plots.survey(input)), max_growth: Linear }),
	Bench.workload({ name: "Pareto shares", cases, setup: causes, run: |input| valid(Plots.pareto(input)), max_growth: Linear }),
	Bench.workload({ name: "Indicator cards", cases, setup: indicators, run: |input| valid(Plots.kpi_strip(input)), max_growth: Linear }),
	Bench.workload({ name: "Shared domains", cases: extended_cases, setup: panels, run: |input| valid(Plots.small_multiples(input)), max_growth: Linear }),
	Bench.workload({ name: "Sparkline history", cases, setup: history, run: |input| valid(Plots.scorecard(input)), max_growth: Linear }),
])
