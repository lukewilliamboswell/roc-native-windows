app [target] {
	star: platform "https://github.com/lukewilliamboswell/roc-star/releases/download/0.10.0/HvZo5etN2kJru2755g1baLos2sRtLGWk4YAsX8k6Lokp.tar.zst",
	viz: "../../../build/star/platform/test.roc",
}

import viz.Plots
import viz.Viz
import viz.Radix
import star.Fuzz

## Vary the drawing area independently from the observation values.
frame : U64 -> Plots.Frame
frame = |seed| {
	title: "Operations",
	width: 510 + ((seed // 19) % 290).to_f32(),
	height: 290 + ((seed // 37) % 111).to_f32(),
	revision: seed,
}

## Catch dropped table entries and unrenderable geometry in every family.
checked : Try(Viz.Plan, Plots.Error), Plots.Frame -> Viz.Plan
checked = |result, expected| {
	plan = result ?? crash "valid plot rejected"
	if plan.revision != expected.revision or plan.title != expected.title or plan.width != expected.width or plan.height != expected.height {
		crash "plot returned a different frame"
	}
	if plan.rows.is_empty() or plan.marks.is_empty() or plan.columns.is_empty() {
		crash "missing drawing or backing table"
	}
	if Set.from_list(plan.rows.map(|row| row.key)).len() != plan.rows.len() {
		crash "duplicate row identity"
	}
	for row in plan.rows {
		if row.key.is_empty() or row.cells.len() != plan.columns.len() {
			crash "incomplete table row"
		}
	}
	within = |x, y| x >= -0.01 and x <= plan.width + 0.01 and y >= -0.01 and y <= plan.height + 0.01
	for mark in plan.marks {
		valid = match mark.shape {
			Box(b) => b.w >= 0 and b.h >= 0 and within(b.x, b.y) and within(b.x + b.w, b.y + b.h)
			Dot(dot) => dot.r > 0 and within(dot.x - dot.r, dot.y - dot.r) and within(dot.x + dot.r, dot.y + dot.r)
			Text(t) => within(t.x, t.y)
			Line(points) => points.len() >= 2 and points.all(|p| within(p.x, p.y))
			Polygon(points) => points.len() >= 3 and points.all(|p| within(p.x, p.y))
		}
		if !valid {
			crash "mark outside of drawing area"
		}
	}
	plan
}

rectangle : Viz.Plan, Str -> Viz.Rect
rectangle = |plan, key| {
	for mark in plan.marks {
		match mark.shape {
			Box(b) if mark.key == key => return b
			_ => {}
		}
	}
	crash "expected keyed rectangle"
}

dot : Viz.Plan, Str -> { x : F32, y : F32, r : F32 }
dot = |plan, key| {
	for mark in plan.marks {
		match mark.shape {
			Dot(center) if mark.key == key => return center
			_ => {}
		}
	}
	crash "expected keyed dot"
}

cells : Viz.Plan, Str -> List(Str)
cells = |plan, key| {
	row = plan.rows.find_first(|r| r.key == key) ?? crash "missing named row"
	row.cells
}

## A random split must preserve the gross area through all three partition strategies.
has_correct_areas : U64 -> Bool
has_correct_areas = |seed| {
	size = frame(seed)
	split = (seed % 99) + 1
	branch : Plots.Segment
	branch = {
		key: "north",
		label: "North",
		volume: 100,
		parts: [
			{ key: "home", label: "Home", volume: split.to_f64() },
			{ key: "locker", label: "Locker", volume: (100 - split).to_f64() },
			{ key: "store", label: "Store", volume: 0 },
		],
	}
	other = { key: "south", label: "South", volume: 100.0.F64, parts: [{ key: "other", label: "Home", volume: 100.0.F64 }] }
	props : Plots.MixProps
	props = { frame: size, segments: if (seed % 2 == 0) [branch, other] else [other, branch] }
	for result in [Plots.treemap(props), Plots.marimekko(props), Plots.nested_shares(props)] {
		plan = checked(result, size)
		area = |key| {
			rect = rectangle(plan, key)
			rect.w * rect.h
		}
		total = area("home") + area("locker") + area("other")
		if (area("home") * 200 / total - split.to_f32()).abs() > 0.001 or (area("other") * 2 / total - 1).abs() > 0.001 {
			return Bool.False
		}
		if plan.rows.len() != 4 or plan.marks.any(|m| m.key == "store") {
			return Bool.False
		}
	}
	invalid = { ..props, segments: [{ ..branch, volume: 101 }] }
	Plots.treemap(invalid) == Err(Unbalanced("north"))
}

## Compare signed blocks by width and test their common zero line.
has_correct_costs : U64 -> Bool
has_correct_costs = |seed| {
	size = frame(seed)
	units = seed % 40 + 1
	price = (seed // 41) % 10 + 1
	item : Plots.Cost
	item = { key: "reuse", label: "Reuse", volume: units.to_f64(), unit_cost: 0 - price.to_f64() }
	other = { ..item, key: "new", volume: 2, unit_cost: 3 }
	props : Plots.CostCurveProps
	props = { frame: size, items: [other, item], unit: "MWh", price: Price(1) }
	p = checked(Plots.cost_curve(props), size)
	left = rectangle(p, "reuse")
	right = rectangle(p, "new")
	if (left.w * 2 / right.w - units.to_f32()).abs() > 0.001 or (left.y - right.y - right.h).abs() > 0.001 {
		return Bool.False
	}
	expected = [units.to_str(), "-${price.to_str()}", "-${(units * price).to_str()}", units.to_str()]
	cells(p, "reuse") == expected and Plots.cost_curve({ ..props, items: [{ ..item, volume: 0 }] }) == Err(InvalidBase("reuse"))
}

## An integer contribution margin yields an exact crossing. The same
## crossing falls outside the drawing when capacity drops by one unit.
has_correct_sensitivity : U64 -> Bool
has_correct_sensitivity = |seed| {
	size = frame(seed)
	units = 2 + seed % 70
	margin = 1 + (seed // 71) % 8
	model : Plots.BreakEvenProps
	model = { frame: size, fixed_cost: (units * margin).to_f64(), unit_cost: 2, unit_price: (margin + 2).to_f64(), capacity: units.to_f64() }
	crossing = checked(Plots.break_even(model), size)
	if cells(crossing, "balance") != [units.to_str(), (units * (margin + 2)).to_str()] {
		return Bool.False
	}
	if Plots.break_even({ ..model, capacity: (units - 1).to_f64() }) != Err(NoIntersection) {
		return Bool.False
	}
	small : Plots.Scenario
	small = { key: "energy", label: "Tariff", low_case: 0, high_case: margin.to_f64() }
	large = { ..small, key: "demand", low_case: units.to_f64(), high_case: 0 - margin.to_f64() }
	props : Plots.SensitivityProps
	props = { frame: size, baseline: 0, scenarios: [small, large] }
	ranked = checked(Plots.tornado(props), size)
	provided = checked(Plots.scenario_ranges(props), size)
	ranked.rows.map(|r| r.key) == ["demand", "energy"] and provided.rows.map(|r| r.key) == ["energy", "demand"]
		and cells(ranked, "demand") == [units.to_str(), "-${margin.to_str()}", (units + margin).to_str()]
}

## Confidence marker areas track sample size. Opening and closing values
## may swap without changing the body of the candle.
has_valid_intervals : U64 -> Bool
has_valid_intervals = |seed| {
	size = frame(seed)
	ratio = 2 + seed % 14
	estimate = 20 + (seed // 17) % 40
	price = estimate.to_f64()
	study = { key: "a", label: "Group", estimate: price, n: 5.U64, low: price - 2, high: price + 1 }
	props : Plots.ForestProps
	props = { frame: size, estimator: "Mean", reference: 0, studies: [study, { ..study, key: "b", n: 5 * ratio }] }
	forest = checked(Plots.forest(props), size)
	radius = dot(forest, "b").r / dot(forest, "a").r
	if (radius * radius - ratio.to_f32()).abs() > 0.001 {
		return Bool.False
	}
	if Plots.forest({ ..props, studies: [{ ..study, low: price + 1 }] }) != Err(InvalidRange("a")) {
		return Bool.False
	}
	first = { key: "a", time: 1.I64, label: "Day 1", open: price, close: price + 4, low: price - 2, high: price + 7 }
	second = { ..first, key: "b", time: 2, label: "Day 2", open: price + 4, close: price }
	candles = checked(Plots.candles({ frame: size, periods: [first, second] }), size)
	a = rectangle(candles, "a")
	b = rectangle(candles, "b")
	a.y == b.y and a.h == b.h and a.x < b.x
		and Plots.candles({ frame: size, periods: [{ ..first, high: price }] }) == Err(InvalidRange("a"))
}

## Percentages have different denominators. A zero-sized funnel stage
## makes conversion from that stage undefined, while an empty cohort
## period may mean measured zero, withheld data or a future observation.
has_correct_population : U64 -> Bool
has_correct_population = |seed| {
	size = frame(seed)
	count = 1 + seed % 99
	percentage = "${count.to_str()}.0%"
	trial : Plots.Stage
	trial = { key: "trial", label: "Pilot", count }
	order = { ..trial, key: "orders", count: 0 }
	repeat = { ..order, key: "repeat" }
	props : Plots.FunnelProps
	props = { frame: size, eligible: 100, period: "Q1", stages: [trial, order, repeat] }
	funnel = checked(Plots.funnel(props), size)
	if cells(funnel, "trial") != [count.to_str(), percentage, percentage] or cells(funnel, "repeat") != ["0", "0.0%", "Undefined"] {
		return Bool.False
	}
	if Plots.funnel({ ..props, stages: [order, trial] }) != Err(InvalidCount("trial")) {
		return Bool.False
	}
	cohort : Plots.Cohort
	cohort = { key: "pilot", label: "Pilot", eligible: 100, periods: [Count(count), Count(0), Suppressed] }
	retention : Plots.RetentionProps
	retention = { frame: size, cohorts: [cohort], periods: ["Apr", "May", "Jun", "Jul"] }
	panel = checked(Plots.retention(retention), size)
	if cells(panel, "pilot") != ["100", "${count.to_str()} · ${percentage}", "0 · 0.0%", "Suppressed", "Not yet observed"] {
		return Bool.False
	}
	bad = { ..cohort, periods: [NotYetObserved, Count(count)] }
	Plots.retention({ ..retention, cohorts: [bad] }) == Err(InvalidOrder("pilot")) and !panel.marks.any(|m| m.part == "Jul")
}

## Neutral responses straddle the same midpoint regardless of nonresponses.
## Pareto ordering uses counts, with cumulative shares always ending at 100%.
has_correct_shares : U64 -> Bool
has_correct_shares = |seed| {
	size = frame(seed)
	count = 1 + seed % 45
	question : Plots.SurveyQuestion
	question = { key: "choice", label: "Easy", eligible: 200, disagree: 50 - count, neutral: count, agree: 50 }
	props : Plots.SurveyProps
	props = { frame: size, period: "June", questions: [question] }
	survey = checked(Plots.survey(props), size)
	segments = survey.marks.keep_if(|m| m.key == "choice")
	match segments.map(|m| m.shape) {
		[Box(left), Box(center), Box(right)] => {
			if (center.w * 50 / right.w - count.to_f32()).abs() > 0.001 or (left.w + center.w - right.w).abs() > 0.001 {
				return Bool.False
			}
		}
		_ => return Bool.False
	}
	if cells(survey, "choice").last() != Ok("50 · 50.0%") or Plots.survey({ ..props, questions: [{ ..question, eligible: 99 }] }) != Err(InvalidCount("choice")) {
		return Bool.False
	}
	small : Plots.Stage
	small = { key: "delay", label: "Delay", count }
	large = { ..small, key: "lost", count: 100 - count }
	pareto = checked(Plots.pareto({ frame: size, causes: [small, large] }), size)
	pareto.rows.map(|r| r.key) == ["lost", "delay"] and cells(pareto, "lost").last() == Ok("${large.count.to_str()}.0%") and cells(pareto, "delay").last() == Ok("100.0%")
}

## Ties consume their entire probability mass in the empirical CDF. Both
## members of a tie keep their own identities in the measurement views.
has_valid_distribution : U64 -> Bool
has_valid_distribution = |seed| {
	size = frame(seed)
	median = seed % 80 + 2
	low = median - 1
	high = median + 1 + (seed // 81) % 3
	sample : Plots.Sample
	sample = {
		key: "minutes",
		label: "Transit",
		observations: [
			{ key: "last", value: high.to_f64() },
			{ key: "tie-b", value: median.to_f64() },
			{ key: "first", value: low.to_f64() },
			{ key: "tie-a", value: median.to_f64() },
		],
	}
	input : Plots.EmpiricalProps
	input = { frame: size, sample }
	cdf = checked(Plots.cumulative(input), size)
	quantile = checked(Plots.quantile(input), size)
	expected = [median.to_str(), "75.0%"]
	if cells(cdf, "tie-a") != expected or cells(quantile, "tie-b") != expected or cdf.rows != quantile.rows {
		return Bool.False
	}
	match quantile.marks.last() {
		Ok(mark) => match mark.shape {
			Line([a, b, c, d, e, f, g, h]) => {
				step = b.x - a.x
				if (h.x - a.x - 4 * step).abs() > 0.001 or a.y != b.y or c.y != d.y or d.y != e.y or e.y != f.y or g.y != h.y or !(a.y > c.y and f.y > g.y) {
					return Bool.False
				}
			}
			_ => return Bool.False
		}
		_ => return Bool.False
	}
	props : Plots.SampleProps
	props = { frame: size, samples: [sample] }
	swarm = checked(Plots.beeswarm(props), size)
	strip = checked(Plots.strip(props), size)
	violin = checked(Plots.violin(props), size)
	a = dot(swarm, "tie-a")
	b = dot(swarm, "tie-b")
	if a.x != b.x or (a.y - b.y).abs() < a.r + b.r or a.x != dot(strip, "tie-a").x or a.x != dot(violin, "minutes").x {
		return Bool.False
	}
	Plots.violin({ ..props, bandwidth: Fixed(0) }) == Err(InvalidRange("minutes")) and Plots.strip({ ..props, samples: [{ ..sample, key: "last" }] }) == Err(DuplicateKey("last"))
}

## The same weekday one week later shifts exactly one column. Missing
## and suppressed dates have distinct semantic entries.
has_weekly_spacing : U64 -> Bool
has_weekly_spacing = |seed| {
	size = frame(seed)
	start = (seed % 40000).to_i64_wrap() - 20000
	first : Plots.CalendarDay
	first = { key: "first", unix_day: start, value: Value(0) }
	second = { ..first, key: "second", unix_day: start + 7, value: Missing("closed") }
	third = { ..first, key: "third", unix_day: start + 14, value: Suppressed }
	props : Plots.CalendarProps
	props = { frame: size, week_start: if (seed % 2 == 0) Sunday else Monday, days: [first, second, third] }
	plan = checked(Plots.calendar(props), size)
	a = rectangle(plan, "first")
	b = rectangle(plan, "second")
	c = rectangle(plan, "third")
	if a.y != b.y or b.y != c.y or b.x <= a.x or (2 * b.x - a.x - c.x).abs() > 0.001 {
		return Bool.False
	}
	cells(plan, "first") == ["0"] and cells(plan, "second") == ["No data · closed"] and cells(plan, "third") == ["Suppressed"]
		and Plots.calendar({ ..props, days: [second, first] }) == Err(InvalidOrder("first"))
}

## Doubling population and halving the count reduces the normalized rate
## to a quarter. A symbol's area must fall by four as well.
has_valid_map : U64 -> Bool
has_valid_map = |seed| {
	size = frame(seed)
	factor = (seed % 40 + 1).to_f64()
	offset = (seed // 41 % 40).to_f64()
	box = |left| [{ x: left, y: 0.0.F64 }, { x: left + 10, y: 0 }, { x: left + 10, y: 10 }, { x: left, y: 10 }]
	west : Plots.Region
	west = { key: "west", label: "West", polygon: box(offset), value: Value(4 * factor) }
	east = { ..west, key: "east", label: "East", polygon: box(offset + 10), value: Value(2 * factor) }
	island = { ..west, key: "island", label: "Ferry", value: Suppressed }
	bases = Dict.empty().insert("west", 10 * factor).insert("east", 20 * factor)
	props : Plots.ChoroplethProps
	props = {
		frame: size,
		regions: [island, east, west],
		breaks: [10, 20, 40],
		labels: CalloutRail,
		symbols: Proportional({ max_radius: 12 }),
		emphasis: ["east"],
		insets: Dict.empty().insert("island", Viz.Rect.{ x: 20, y: 20, w: 40, h: 40 }),
		normalize: Per({ basis: 100, unit: "homes", populations: bases }),
	}
	plan = checked(Plots.choropleth(props), size)
	if plan.rows.map(|r| r.key) != ["west", "east", "island"] or cells(plan, "east") != ["10", (20 * factor).to_str(), "2"] or cells(plan, "west").last() != Ok("4") {
		return Bool.False
	}
	if dot(plan, "west").r != 2 * dot(plan, "east").r or plan.marks.any(|m| m.part == "volume" and m.key == "island") {
		return Bool.False
	}
	no_population = { ..props, normalize: Per({ basis: 100, unit: "homes", populations: bases.insert("west", 0) }) }
	Plots.choropleth(no_population) == Err(InvalidBase("west")) and Plots.choropleth({ ..props, breaks: [20, 10] }) == Err(InvalidOrder("breaks"))
}

## Each transfer must balance before drawing. A shipment's share of the
## incoming load fixes the width of both its ribbon and its route.
has_balanced_flows : U64 -> Bool
has_balanced_flows = |seed| {
	size = frame(seed)
	split = 1 + seed % 99
	inbound : Plots.Transfer
	inbound = { key: "total", from: "depot", to: "hub", volume: 100 }
	door = { key: "door", from: "hub", to: "home", volume: split }
	pickup = { key: "pickup", from: "hub", to: "store", volume: 100 - split }
	props : Plots.FlowProps
	props = {
		frame: size,
		unit: "Orders",
		nodes: [
			{ key: "depot", label: "Depot", stage: 0, role: Source },
			{ key: "hub", label: "Hub", stage: 1, role: Transfer },
			{ key: "home", label: "Home", stage: 2, role: Sink },
			{ key: "store", label: "Store", stage: 2, role: Sink },
		],
		edges: [inbound, door, pickup],
	}
	for result in [Plots.sankey(props), Plots.alluvial(props)] {
		plan = checked(result, size)
		ribbon = plan.marks.find_first(|m| m.key == "door") ?? crash "missing ribbon"
		match ribbon.shape {
			Polygon(points) => {
				first = points.first() ?? crash "ribbon starts at hub"
				last = points.last() ?? crash "ribbon ends at hub"
				width = last.y - first.y
				if (100 * width / rectangle(plan, "hub").h - split.to_f32()).abs() > 0.001 or (width - rectangle(plan, "home").h).abs() > 0.001 {
					return Bool.False
				}
			}
			_ => return Bool.False
		}
		if plan.rows.map(|r| r.key) != ["total", "door", "pickup"] {
			return Bool.False
		}
	}
	positions = Dict.empty().insert("depot", { x: 0.0.F64, y: 0.0.F64 }).insert("home", { x: 2, y: 0 }).insert("store", { x: 2, y: 2 })
	if Plots.flow_map({ flow: props, positions }) != Err(MissingKey("hub")) {
		return Bool.False
	}
	routes = checked(Plots.flow_map({ flow: props, positions: positions.insert("hub", { x: 1, y: 1 }), max_width: 20 }), size)
	route = routes.marks.find_first(|m| m.key == "door") ?? crash "shipment has a route"
	short = { ..props, edges: [{ ..inbound, volume: 99 }, door, pickup] }
	(route.stroke * 5 - split.to_f32()).abs() < 0.001 and Plots.sankey(short) == Err(Unbalanced("hub"))
}

## A missing measurement breaks the line. The forecast starts at the next
## observed point. A second panel shares its time scale only with compatible units.
has_valid_forecast : U64 -> Bool
has_valid_forecast = |seed| {
	size = frame(seed)
	base = (seed % 100).to_f64() - 50
	first : Plots.Period
	first = { key: "day1", label: "Mon", x: 1, value: Observed(base - 4) }
	gap = { ..first, key: "day2", label: "Tue", x: 2, value: Missing("closed") }
	third = { ..first, key: "day3", label: "Wed", x: 3, value: Observed(base) }
	last = { ..first, key: "day4", label: "Thu", x: 4, value: Forecast({ estimate: base + 2, intervals: [{ low: base + 1, high: base + 3 }, { low: base, high: base + 4 }] }) }
	series : Plots.Series
	series = { key: "peak", label: "Peak", periods: [first, gap, third, last] }
	props : Plots.TrendProps
	props = { frame: size, unit: "MW", panels: [series], bands: Confidence, levels: [0.5, 0.9] }
	plan = checked(Plots.trend(props), size)
	if plan.columns.last() != Ok("90.0% confidence") or plan.rows.len() != 4 or plan.marks.keep_if(|m| m.key == "day3").len() != 1 {
		return Bool.False
	}
	var $lines = 0.U64
	var $bands = 0.U64
	for mark in plan.marks {
		match mark.shape {
			Line([start, end]) => {
				if mark.dash.is_empty() or start.x != dot(plan, "day3").x or end.x != dot(plan, "day4").x {
					return Bool.False
				}
				$lines = $lines + 1
			}
			Line(_) => return Bool.False
			Polygon(_) => {
				$bands = $bands + 1
			}
			_ => {}
		}
	}
	if $lines != 1 or $bands != 2 or Plots.trend({ ..props, levels: [0.9, 0.5] }) != Err(InvalidOrder("levels")) {
		return Bool.False
	}
	after = { ..first, key: "day5", x: 5 }
	if Plots.trend({ ..props, panels: [{ ..series, periods: series.periods.append(after) }] }) != Err(InvalidOrder("day5")) {
		return Bool.False
	}
	panel : Plots.Panel
	panel = { series, unit: "MW", calendar: "UTC" }
	other = { ..panel, series: { key: "off", label: "Off peak", periods: [{ ..third, key: "aligned" }, after] } }
	both : Plots.MultipleProps
	both = { frame: size, panels: [panel, other], levels: props.levels }
	plan_pair = checked(Plots.small_multiples(both), size)
	if dot(plan_pair, "day3").x != dot(plan_pair, "aligned").x {
		return Bool.False
	}
	Plots.small_multiples({ ..both, panels: [panel, { ..other, unit: "kW" }] }) == Err(IncompatibleUnit("off"))
		and Plots.small_multiples({ ..both, panels: [panel, { ..other, calendar: "Fiscal" }] }) == Err(IncompatibleCalendar("off"))
}

## Ties keep arrival order and consume two ranks. Benchmarks and suppressed
## cells cannot change the next rank. Ratings are integral quarters.
has_peer_ranks : U64 -> Bool
has_peer_ranks = |seed| {
	size = frame(seed)
	hours = seed % 75 + 1
	rating : Plots.Reading
	rating = { metric: "service", value: Value(3) }
	peer : Plots.Participant
	peer = { key: "B", label: "Beta", role: Peer, readings: [rating, { metric: "time", value: Value(hours.to_f64()) }] }
	goal = { ..peer, key: "target", role: Benchmark, readings: [rating, { metric: "time", value: Value(0) }] }
	other = { ..peer, key: "A" }
	slower = { ..peer, key: "C", readings: [rating, { metric: "time", value: Value(hours.to_f64() + 1) }] }
	held = { ..peer, key: "hold", readings: [rating, { metric: "time", value: Suppressed }] }
	props : Plots.ScorecardProps
	props = {
		frame: size,
		measures: [
			{ key: "time", label: "Wait", unit: "hours", encoding: RankHeatmap, direction: LowerBetter },
			{ key: "service", label: "Service", unit: "", encoding: Quarters, direction: HigherBetter },
		],
		participants: [slower, held, peer, goal, other],
		order: BestFirst("time"),
	}
	plan = checked(Plots.scorecard(props), size)
	if plan.rows.map(|row| row.key) != ["target", "B", "A", "C", "hold"] {
		return Bool.False
	}
	if cells(plan, "A") != ["${hours.to_str()} · #1", "3/4"] or cells(plan, "A") != cells(plan, "B") or cells(plan, "C").first() != Ok("${(hours + 1).to_str()} · #3") {
		return Bool.False
	}
	invalid = { ..peer, readings: [{ ..rating, value: Value(5) }, { metric: "time", value: Value(7) }] }
	if Plots.scorecard({ ..props, participants: [invalid] }) != Err(InvalidRating("service")) {
		return Bool.False
	}
	indicator : Plots.Kpi
	indicator = { key: "time", label: "Wait", unit: "hours", direction: LowerBetter, current: Value(hours.to_f64()), benchmark: Value(0) }
	kpi = checked(Plots.kpi_strip({ frame: size, indicators: [indicator] }), size)
	cells(kpi, "time") == [hours.to_str(), "0", hours.to_str(), "hours", "Behind"]
}

## Check order, identity and stability independently of the byte passes.
## Include the extremes and a repeated key in every generated input.
has_stable_order : U64 -> Bool
has_stable_order = |seed| {
	var $keys = [U64.highest, seed, 0, seed]
	for i in 1.U64..<32 {
		$keys = $keys.append(seed // i).append(U64.highest - seed // i)
	}
	entries = $keys.map_with_index(|key, i| { key, i })
	ordered = Radix.order(entries, |entry| entry.key)
	if Set.from_list(ordered.map(|entry| entry.i)).len() != entries.len() or ordered.len() != entries.len() {
		return Bool.False
	}
	var $previous = ordered.first() ?? crash "nonempty ranks"
	for entry in ordered {
		if entries.get(entry.i) != Ok(entry) or entry.key < $previous.key or (entry.key == $previous.key and entry.i < $previous.i) {
			return Bool.False
		}
		$previous = entry
	}
	Bool.True
}

## Partition areas add up to the segment volumes.
expect [0.U64, 37, 98, U64.highest].all(has_correct_areas)

## Signed costs share a zero line.
expect [0.U64, 37, 98, U64.highest].all(has_correct_costs)

## Crossings respect capacity and driver ranks use total swing.
expect [0.U64, 37, 98, U64.highest].all(has_correct_sensitivity)

## Areas and candle bodies follow their study and trade inputs.
expect [0.U64, 37, 98, U64.highest].all(has_valid_intervals)

## Funnel and cohort denominators exclude unavailable periods.
expect [0.U64, 37, 98, U64.highest].all(has_correct_population)

## Survey and Pareto shares use observed counts.
expect [0.U64, 37, 98, U64.highest].all(has_correct_shares)

## An empirical step includes all tied observations.
expect [0.U64, 37, 98, U64.highest].all(has_valid_distribution)

## Dates one week apart occupy adjacent columns.
expect [0.U64, 37, 98, U64.highest].all(has_weekly_spacing)

## Rates and symbol areas use each region's population.
expect [0.U64, 37, 98, U64.highest].all(has_valid_map)

## Route and ribbon widths conserve shipments.
expect [0.U64, 37, 98, U64.highest].all(has_balanced_flows)

## Forecast fans respect gaps and shared calendars.
expect [0.U64, 37, 98, U64.highest].all(has_valid_forecast)

## Peer competition ranks and targets use metric direction.
expect [0.U64, 37, 98, U64.highest].all(has_peer_ranks)

## Mixed byte values sort without losing tied identities.
expect [0.U64, 37, 98, U64.highest].all(has_stable_order)

test : U64 -> Fuzz.Outcome
test = |seed| {
	value = seed // 13
	ok = match seed % 13 {
		0 => has_correct_areas(value)
		1 => has_correct_costs(value)
		2 => has_correct_sensitivity(value)
		3 => has_valid_intervals(value)
		4 => has_correct_population(value)
		5 => has_correct_shares(value)
		6 => has_valid_distribution(value)
		7 => has_weekly_spacing(value)
		8 => has_valid_map(value)
		9 => has_balanced_flows(value)
		10 => has_valid_forecast(value)
		11 => has_peer_ranks(value)
		_ => has_stable_order(value)
	}
	if !ok {
		crash "plot disagrees with inputs"
	}
	Fuzz.keep
}

target = Fuzz.target_with({
	name: "plots",
	generator: Fuzz.u64,
	test,
	show: U64.to_str,
	examples: [
		Fuzz.example({ name: "areas", revision: "1", make: || 481 }),
		Fuzz.example({ name: "costs", revision: "1", make: || 482 }),
		Fuzz.example({ name: "sensitivity", revision: "1", make: || 483 }),
		Fuzz.example({ name: "intervals", revision: "1", make: || 484 }),
		Fuzz.example({ name: "population", revision: "1", make: || 485 }),
		Fuzz.example({ name: "shares", revision: "1", make: || 486 }),
		Fuzz.example({ name: "distribution", revision: "1", make: || 487 }),
		Fuzz.example({ name: "spacing", revision: "1", make: || 488 }),
		Fuzz.example({ name: "map", revision: "1", make: || 489 }),
		Fuzz.example({ name: "flows", revision: "1", make: || 490 }),
		Fuzz.example({ name: "forecast", revision: "1", make: || 491 }),
		Fuzz.example({ name: "ranks", revision: "1", make: || 492 }),
		Fuzz.example({ name: "order", revision: "1", make: || 493 }),
	],
})
